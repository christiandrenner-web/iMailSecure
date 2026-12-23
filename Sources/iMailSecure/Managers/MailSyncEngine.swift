// MailSyncEngine.swift
// N1/N2 GELÖST (2026-10-31):
//   IMAPServer(host:, port:, useTLS: true)
//   • Port 993 → implicitTLS   (BoringSSL, TLS ≥ 1.2, .fullVerification gegen System-Roots)
//   • Port 143 → startTLSIfAvailable(requireTLS: true)
//     Falls der Server STARTTLS nicht anbietet: IMAPError.connectionFailed → kein Fallback auf Klartext
//
// SMTP ist bereits sicher:
//   • Port 587 → STARTTLS erzwungen, bei Fehler: SMTPError.tlsFailed (fail-closed)
//   • Port 465 → SMTPS implizit (BoringSSL)
//   Kein useTLS-Parameter nötig – SwiftMail entscheidet per Port.
//
// Was bleibt (Audit N2 offen):
//   Fingerabdruck-Pinning (Trust On First Use) ist in der aktuellen SwiftMail-API nicht exponiert.
//   CertificateVerification ist in swift-nio-ssl vorhanden, aber IMAPServer/SMTPServer
//   nehmen keine TLSConfiguration entgegen. → SwiftMail-Feature-Request / eigener PR nötig.
import Foundation
import Logging
import SwiftMail

enum MailSyncError: LocalizedError {
    case missingPassword
    case syncDisabled

    var errorDescription: String? {
        switch self {
        case .missingPassword:
            return String(localized: "error.sync.missingPassword",
                          defaultValue: "Kein Passwort gespeichert.")
        case .syncDisabled:
            return String(localized: "error.sync.disabled",
                          defaultValue: "Mailsync ist ausgeschaltet.")
        }
    }
}

final class MailSyncEngine {
    let account: EmailAccount
    weak var mailStore: MailStore?
    private let logger = Logger(label: "io.imailsecure.sync")

    /// Wie viele Nachrichten pro Ordner beim Öffnen geladen werden.
    /// Bewusst klein: ein Ordner mit 10.000 Mails soll die App nicht
    /// minutenlang blockieren. Der Rest kommt über die Suche.
    private let pageSize = 50

    init(account: EmailAccount, mailStore: MailStore) {
        self.account   = account
        self.mailStore = mailStore
    }

    // MARK: – Sync

    /// Vollständiger Abgleich: Ordnerliste holen und den Posteingang laden.
    /// Wird beim App-Start und bei „Alle aktualisieren" aufgerufen.
    ///
    /// Beides läuft in einer einzigen IMAP-Verbindung: sonst baut jeder Sync
    /// zwei Verbindungen auf (mit je TLS-Probe und Login), was bei Konten mit
    /// fehlenden App-Passwörtern zu doppelten Fehlermeldungen führt.
    func initialSync() async {
        let result: (folders: [MailFolder], messages: [EmailMessage])
        do {
            result = try await withServer { server in
                let folders = try await self.listFolders(from: server)
                // Fallback „INBOX" nur für Server, die den Posteingang nicht als
                // auswählbaren Ordner melden. Das ist selten, aber billig abzufangen.
                let inbox = folders.first { $0.role == .inbox }?.name ?? "INBOX"
                let messages = try await self.fetchMessages(from: server, folder: inbox)
                return (folders, messages)
            }
        } catch {
            await report(error)
            return
        }

        await MainActor.run {
            mailStore?.setFolders(result.folders, for: account.id)
            mailStore?.merge(incoming: result.messages)
            mailStore?.lastSyncError = nil
        }
    }

    /// Nur die Ordnerliste neu laden. Wird nach dem Anlegen eines Ordners
    /// und beim Öffnen der Ordnerauswahl verwendet.
    func refreshFolders() async {
        do {
            let folders = try await fetchFolders()
            await MainActor.run {
                mailStore?.setFolders(folders, for: account.id)
                mailStore?.lastSyncError = nil
            }
        } catch {
            await report(error)
        }
    }

    /// Posteingang dieses Kontos laden, ohne die Ordnerliste erneut zu holen.
    func syncInbox() async {
        let name = await MainActor.run {
            mailStore?.folder(for: account.id, role: .inbox)?.name
        } ?? "INBOX"
        await sync(folderNamed: name)
    }

    /// Einen bestimmten Ordner laden.
    func sync(folderNamed name: String) async {
        do {
            let converted = try await withServer { server in
                try await self.fetchMessages(from: server, folder: name)
            }
            await MainActor.run {
                mailStore?.merge(incoming: converted)
                mailStore?.lastSyncError = nil
            }
        } catch {
            await report(error)
        }
    }

    // MARK: – Ordner anlegen, umbenennen, löschen

    /// Legt einen Ordner auf dem Server an und aktualisiert die lokale Liste.
    @discardableResult
    func createFolder(named rawName: String) async throws -> MailFolder? {
        let delimiter = await MainActor.run {
            mailStore?.folderDelimiter(for: account.id)
        }
        let name = try MailFolder.validatedName(rawName, delimiter: delimiter)
        // Der Nutzer tippt Klartext, der Server erwartet modified UTF-7.
        let serverName = ModifiedUTF7.encode(name)

        let existing = await MainActor.run {
            mailStore?.folders(for: account.id) ?? []
        }
        guard !existing.contains(where: {
            $0.name.caseInsensitiveCompare(serverName) == .orderedSame
                || $0.readableName.caseInsensitiveCompare(name) == .orderedSame
        }) else {
            throw MailFolderError.alreadyExists
        }

        let folders = try await withServer { server -> [MailFolder] in
            try await server.createMailbox(serverName)
            return try await self.listFolders(from: server)
        }

        await MainActor.run {
            mailStore?.setFolders(folders, for: account.id)
            mailStore?.lastSyncError = nil
        }
        return folders.first { $0.name == serverName }
    }

    /// Benennt einen eigenen Ordner auf dem Server um. Der neue Name gilt nur
    /// für das letzte Pfadsegment; der Elternordner bleibt erhalten, damit ein
    /// verschachtelter Ordner nicht versehentlich nach oben wandert.
    @discardableResult
    func renameFolder(_ folder: MailFolder, toLeaf leaf: String) async throws -> MailFolder? {
        let delimiter: String?
        if let known = folder.delimiter {
            delimiter = known
        } else {
            delimiter = await MainActor.run {
                mailStore?.folderDelimiter(for: account.id)
            }
        }
        let newName = try folder.renamedPath(to: leaf, delimiter: delimiter)
        guard newName != folder.name else { return folder }

        let existing = await MainActor.run {
            mailStore?.folders(for: account.id) ?? []
        }
        let readableNewName = ModifiedUTF7.decode(newName)
        guard !existing.contains(where: {
            $0.name.caseInsensitiveCompare(newName) == .orderedSame
                || $0.readableName.caseInsensitiveCompare(readableNewName) == .orderedSame
        }) else {
            throw MailFolderError.alreadyExists
        }

        let folders = try await withServer { server -> [MailFolder] in
            try await server.renameMailbox(folder.name, to: newName)
            return try await self.listFolders(from: server)
        }

        await MainActor.run {
            mailStore?.setFolders(folders, for: account.id)
            mailStore?.lastSyncError = nil
        }
        return folders.first { $0.name == newName }
    }

    /// Löscht einen eigenen Ordner samt Inhalt auf dem Server.
    func deleteFolder(_ folder: MailFolder) async throws {
        let folders = try await withServer { server -> [MailFolder] in
            try await server.deleteMailbox(folder.name)
            return try await self.listFolders(from: server)
        }

        await MainActor.run {
            mailStore?.setFolders(folders, for: account.id)
            mailStore?.lastSyncError = nil
        }
    }

    // MARK: – Löschen / Verschieben

    /// Verschiebt eine Nachricht in einen Zielordner (IMAP MOVE).
    func move(_ message: EmailMessage, to targetFolder: String) async {
        guard message.uid > 0, targetFolder != message.folder else { return }
        do {
            try await withServer { server in
                try await server.selectMailbox(message.folder)
                let uid = UID(message.uid)
                try await server.move(message: uid, to: targetFolder)
            }
            await MainActor.run { mailStore?.lastSyncError = nil }
        } catch {
            await report(error)
        }
    }

    /// Verschiebt eine Nachricht in den Papierkorb des Kontos. Kennt die App
    /// den Papierkorb (noch) nicht, wird wie bisher endgültig gelöscht.
    func moveToTrash(_ message: EmailMessage, trashFolder: String?) async {
        guard message.uid > 0 else { return }

        do {
            try await withServer { server in
                try await server.selectMailbox(message.folder)
                let uid = UID(message.uid)

                if let trashFolder, trashFolder != message.folder {
                    try await server.move(message: uid, to: trashFolder)
                } else {
                    // Schon im Papierkorb oder kein Papierkorb bekannt:
                    // endgültig löschen (bisheriges Verhalten).
                    let uidSet = UIDSet(uid)
                    try await server.store(flags: [.deleted], on: uidSet, operation: .add)
                    try await server.expunge()
                }
            }
            await MainActor.run { mailStore?.lastSyncError = nil }
        } catch {
            await report(error)
        }
    }

    /// Setzt oder entfernt das IMAP-Flag \\Flagged (Stern/Markierung).
    func setFlagged(_ flagged: Bool, for message: EmailMessage) async {
        guard message.uid > 0 else { return }
        do {
            try await withServer { server in
                try await server.selectMailbox(message.folder)
                let uidSet = UIDSet(UID(message.uid))
                try await server.store(flags: [.flagged], on: uidSet, operation: flagged ? .add : .remove)
            }
            await MainActor.run { mailStore?.lastSyncError = nil }
        } catch {
            await report(error)
        }
    }

    // MARK: – MDN-Bestätigung senden

    func sendMDN(for message: EmailMessage, to address: String) async {
        let smtpManager = SMTPManager(account: account)
        var draft = EmailDraft()
        draft.toText  = address
        draft.subject = "Read: \(message.subject)"
        draft.body    = """
        This is a Message Disposition Notification (MDN) receipt.
        The message was displayed on \(Date().formatted()).
        Original-Message-ID: \(message.id)
        Disposition: automatic-action/MDN-sent-automatically; displayed
        """
        do {
            try await smtpManager.sendEmail(draft: draft)
            logger.info("MDN erfolgreich gesendet")
        } catch {
            logger.error("MDN-Versand fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    // MARK: – PGP

    /// Lädt die Rohbytes einer Nachricht und prüft eine PGP/MIME-Signatur.
    ///
    /// `fetchRawMessage` setzt kein `\Seen`; die Mail bleibt ungelesen, bis
    /// der Nutzer sie wirklich liest. Es wird nichts zwischengespeichert: Die
    /// Prüfung gilt immer dem, was gerade auf dem Server liegt.
    func verifySignature(for message: EmailMessage) async -> PGPSignatureStatus {
        do {
            let raw = try await withServer { server -> Data in
                try await server.selectMailbox(message.folder)
                return try await server.fetchRawMessage(identifier: UID(message.uid))
            }
            return PGPSignatureVerifier.analyze(
                raw: raw,
                senderEmail: message.from.address,
                keys: PGPKeyStore.shared.keys()
            )
        } catch {
            logger.error("Signaturprüfung fehlgeschlagen: \(error.localizedDescription)")
            return .failed(error.localizedDescription)
        }
    }

    /// Lädt die Rohbytes und entschlüsselt `multipart/encrypted` mit den
    /// lokalen geheimen Schlüsseln. Es wird nichts gespeichert: Bei jedem
    /// Öffnen wird der aktuelle Stand auf dem Server benutzt. Die Rohbytes
    /// setzen kein `\Seen` — die Mail bleibt ungelesen, bis sie wirklich
    /// geöffnet wird.
    func decryptMessage(
        for message: EmailMessage
    ) async -> Result<PGPDecryptedContent, PGPDecryptError> {
        do {
            let raw = try await withServer { server -> Data in
                try await server.selectMailbox(message.folder)
                return try await server.fetchRawMessage(identifier: UID(message.uid))
            }
            let store = PGPPrivateKeyStore.shared
            var secrets: [PGPDecryptor.SecretCandidate] = []
            for record in store.keys() {
                guard let passphrase = try? store.passphrase(forEmail: record.email) else {
                    continue
                }
                secrets.append(PGPDecryptor.SecretCandidate(
                    key: Data(record.armored.utf8),
                    passphrase: passphrase,
                    fingerprint: record.fingerprint
                ))
            }
            return PGPDecryptor.decrypt(
                raw: raw,
                secrets: secrets,
                senderEmail: message.from.address,
                publicKeys: PGPKeyStore.shared.keys()
            )
        } catch {
            logger.error("Entschlüsselung fehlgeschlagen: \(error.localizedDescription)")
            return .failure(.failure(error.localizedDescription))
        }
    }

    // MARK: – Verbindung

    /// Eine Verbindung pro Operation. Konto-Passwort, TLS-Pinning und
    /// Abmelden liegen an genau einer Stelle — kein Pfad kann sie vergessen.
    private func withServer<T>(_ operation: @escaping (IMAPServer) async throws -> T) async throws -> T {
        // Globaler Schalter (Widget oder Einstellungen): keine IMAP-Verbindung,
        // kein Passwortzugriff, kein Fehlerbanner.
        guard WidgetSharedStore.syncEnabled else { throw MailSyncError.syncDisabled }
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await self._withServer(operation)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: 45 * 1_000_000_000)
                throw AsyncTimeoutError.timedOut(seconds: 45)
            }
            guard let result = try await group.next() else {
                throw AsyncTimeoutError.timedOut(seconds: 45)
            }
            group.cancelAll()
            return result
        }
    }

    private func _withServer<T>(_ operation: @escaping (IMAPServer) async throws -> T) async throws -> T {
        // N2: TOFU-Fingerabdruck-Pinning vor Verbindungsaufbau
        // (nur Port 993/465 – Implicit TLS; STARTTLS-Ports durch BoringSSL fullVerification)
        try await CertificatePinner.shared.verifyAndPin(
            host: account.imapHost, port: account.imapPort)

        // useTLS: true erzwingt TLS auf allen Ports (N1/N2).
        // Port 993 → implicitTLS | Port 143 → STARTTLS required
        // Explizite Policy statt Port-Heuristik: STARTTLS bleibt erzwungen,
        // auch wenn der Nutzer einen abweichenden Port einträgt.
        let server = IMAPServer(
            host:   account.imapHost,
            port:   account.imapPort,
            transportSecurity: account.imapSecurity.mailTransportSecurity
        )
        try await server.connect()

        do {
            switch account.authMethod {
            case .password:
                guard let password = account.password else {
                    throw MailSyncError.missingPassword
                }
                try await server.login(username: account.username, password: password)
            case .googleOAuth:
                let accessToken = try await GoogleOAuthManager.shared.validAccessToken(for: account)
                try await server.authenticateXOAUTH2(email: account.email, accessToken: accessToken)
                await server.setXOAUTH2AccessTokenProvider(email: account.email) { [account] in
                    try await GoogleOAuthManager.shared.validAccessToken(for: account)
                }
            }
            let result = try await operation(server)
            try? await server.logout()
            return result
        } catch {
            // Abbruch darf nicht am Logout scheitern.
            try? await server.logout()
            throw error
        }
    }

    private func listFolders(from server: IMAPServer) async throws -> [MailFolder] {
        // `listSpecialUseMailboxes()` ruft intern bereits die vollständige
        // Liste ab und ergänzt die RFC-6154-Attribute. Damit werden auch
        // lokalisierte Systemordner erkannt, deren Namen wir nicht kennen.
        let infos: [Mailbox.Info]
        if let special = try? await server.listSpecialUseMailboxes() {
            let attributesByName = Dictionary(
                special.map { ($0.name, $0.attributes) },
                uniquingKeysWith: { $0.union($1) }
            )
            infos = await server.mailboxes.map { info in
                guard let extra = attributesByName[info.name] else { return info }
                return Mailbox.Info(
                    name: info.name,
                    attributes: info.attributes.union(extra),
                    hierarchyDelimiter: info.hierarchyDelimiter
                )
            }
        } else {
            infos = try await server.listMailboxes()
        }
        return MailFolder.sorted(infos.map(MailFolder.init(info:)))
    }

    private func fetchFolders() async throws -> [MailFolder] {
        try await withServer { server in
            try await self.listFolders(from: server)
        }
    }

    private func fetchMessages(from server: IMAPServer, folder: String) async throws -> [EmailMessage] {
        let mailboxInfo = try await server.selectMailbox(folder)
        let total = mailboxInfo.messageCount
        #if DEBUG
        logger.debug("\(folder): \(total) Nachrichten")
        #endif

        guard total > 0, let set = mailboxInfo.latest(min(total, pageSize)) else {
            return []
        }

        var fetched: [Message] = []
        for try await message in server.fetchMessages(using: set) {
            fetched.append(message)
        }
        return fetched.compactMap { convert($0, folder: folder) }
    }

    private func report(_ error: Error) async {
        if case MailSyncError.syncDisabled = error { return }
        let message = Self.userFacingMessage(for: error, account: account)
        logger.error("Sync-Fehler: \(message)")
        await MainActor.run {
            mailStore?.lastSyncError = message
        }
    }

    /// Macht technische/englische Fehler für die UI verständlich.
    static func userFacingMessage(for error: Error, account: EmailAccount) -> String {
        if let mailError = error as? MailSyncError {
            return mailError.errorDescription ?? String(describing: mailError)
        }
        if let pinning = error as? PinningError {
            return pinning.errorDescription ?? String(describing: pinning)
        }

        let raw = String(describing: error)
        let lower = raw.lowercased()
        let host = account.imapHost.lowercased()

        let looksLikeAuth = lower.contains("auth") || lower.contains("login")
            || lower.contains("credential") || lower.contains("password")
            || lower.contains("no ") && lower.contains("authenticate")
            || lower.contains("bad") && (lower.contains("user") || lower.contains("pass"))
            || lower.contains("not permitted")

        if looksLikeAuth {
            let isGmail = host.contains("gmail") || host.contains("googlemail")
            if isGmail {
                return "Anmeldung bei \(account.email) fehlgeschlagen (\(account.imapHost)). "
                    + "Gmail benötigt meist ein App-Passwort (Google-Konto → Sicherheit → 2-Faktor → App-Passwörter). "
                    + "Normales Google-Passwort oder OAuth werden von iMail Secure nicht unterstützt. "
                    + "Prüfe auch, ob IMAP in Gmail aktiviert ist. (\(error.localizedDescription))"
            }
            return "Anmeldung bei \(account.email) fehlgeschlagen (\(account.imapHost)). "
                + "Bitte Benutzername/Passwort prüfen. Bei Anbietern mit 2-Faktor ist oft ein separates App-Passwort nötig. "
                + "(\(error.localizedDescription))"
        }

        let looksLikeTLS = lower.contains("tls") || lower.contains("ssl")
            || lower.contains("certificate") || lower.contains("handshake")
            || lower.contains("trust")
        if looksLikeTLS {
            return "Sichere Verbindung zu \(account.imapHost):\(account.imapPort) fehlgeschlagen. "
                + "Bitte Sicherheitsmodus/Port prüfen (IMAP meist 993 SSL/TLS). (\(error.localizedDescription))"
        }

        let looksLikeNetwork = lower.contains("timed out") || lower.contains("timeout")
            || lower.contains("unreachable") || lower.contains("connection")
            || lower.contains("network") || lower.contains("dns")
            || lower.contains("host")
        if looksLikeNetwork {
            return "Verbindung zu \(account.imapHost):\(account.imapPort) fehlgeschlagen. "
                + "Bitte Server, Port, Internetverbindung und Sicherheitsmodus prüfen. (\(error.localizedDescription))"
        }

        return "Sync-Fehler für \(account.email): \(error.localizedDescription)"
    }

    // MARK: – Message → EmailMessage

    func convert(_ msg: Message, folder: String = "INBOX") -> EmailMessage? {
        let senderAddress = msg.from ?? "unknown@unknown"
        let toRecipients  = msg.to.map  { EmailAddress(name: nil, address: $0) }
        let ccRecipients  = msg.cc.map  { EmailAddress(name: nil, address: $0) }
        let uidValue      = msg.uid.map { UInt32("\($0)") ?? 0 } ?? 0
        let msgID         = msg.header.messageId.map { "\($0)" } ?? UUID().uuidString
        let isRead        = msg.flags.contains(.seen)
        let isFlagged     = msg.flags.contains(.flagged)

        let mdnRequested  = msg.header.additionalFields?["disposition-notification-to"] != nil
        // Autocrypt wird nur mitgenommen, damit die Oberfläche ihn auf
        // ausdrücklichen Wunsch anzeigen kann — nie still importieren.
        let autocrypt     = msg.header.additionalFields?["autocrypt"]
        // Klartext bleibt die Standardansicht. Die HTML-Fassung wird
        // mitgeführt, aber erst nach Knopfdruck gerendert (D2).
        let htmlBody      = msg.htmlBody?.isEmpty == false ? msg.htmlBody : nil
        let body          = msg.textBody ?? htmlBody?.strippedHTML ?? ""

        let attachments: [EmailAttachment] = msg.attachments.map { att in
            EmailAttachment(
                filename: att.filename ?? "Anhang",
                mimeType: att.contentType,
                data: att.data ?? Data()
            )
        }

        // PGP am MIME erkennen, nicht raten: `multipart/encrypted` und
        // `application/pgp-encrypted` bedeuten verschlüsselt, eine
        // Signaturteil `application/pgp-signature` bedeutet signiert.
        // Nur dann lohnt der zusätzliche Rohabruf beim Öffnen.
        let contentTypes = msg.parts.map { $0.contentType.lowercased() }
        let pgpState: PGPMessageState
        if contentTypes.contains(where: {
            $0.hasPrefix("multipart/encrypted") || $0.hasPrefix("application/pgp-encrypted")
        }) {
            pgpState = .encrypted
        } else if contentTypes.contains(where: {
            $0.hasPrefix("multipart/signed") || $0.hasPrefix("application/pgp-signature")
        }) {
            pgpState = .signed
        } else {
            pgpState = .none
        }

        return EmailMessage(
            id: msgID,
            uid: uidValue,
            accountID: account.id,
            from: EmailAddress(name: nil, address: senderAddress),
            to: toRecipients,
            cc: ccRecipients,
            subject: msg.subject ?? String(localized: "message.noSubject",
                                           defaultValue: "(kein Betreff)"),
            date: msg.date ?? Date(),
            body: body,
            htmlBody: htmlBody,
            isHTML: htmlBody != nil,
            isRead: isRead,
            isFlagged: isFlagged,
            attachments: attachments,
            mdnRequested: mdnRequested,
            folder: folder,
            pgpState: pgpState,
            autocryptHeader: autocrypt
        )
    }
}
