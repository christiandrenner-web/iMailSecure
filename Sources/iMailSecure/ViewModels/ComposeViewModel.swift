// ComposeViewModel.swift
import SwiftUI
import Combine

@MainActor
final class ComposeViewModel: ObservableObject {
    @Published var draft: EmailDraft
    @Published var isLoading     = false
    @Published var errorMessage: String?
    @Published var successMessage: String?
    @Published var isSent        = false

    private let account: EmailAccount
    private let smtpManager: SMTPManager
    private let defaults: UserDefaults
    var onSent: ((EmailDraft) -> Void)?       // Callback → MailStore.saveSentMessage
    var onSaveDraft: ((EmailDraft) -> Void)?  // Callback → MailStore.saveDraft

    /// Signieren ist nur möglich, wenn für dieses Konto ein privater Schlüssel
    /// hinterlegt ist. Die Oberfläche zeigt den Schalter dann gar nicht erst
    /// an — ein sichtbarer, aber wirkungsloser Datenschutzschalter wäre
    /// schlimmer als kein Schalter.
    var canSign: Bool {
        PGPPrivateKeyStore.shared.hasKey(forEmail: account.email)
    }

    /// Empfänger, für die kein geprüfter öffentlicher Schlüssel vorliegt.
    /// Verschlüsseln darf nur angeboten werden, wenn diese Liste leer ist —
    /// sonst würde eine Mail an einen Empfänger unlesbar oder halb verschlüsselt.
    var missingEncryptionKeys: [String] {
        (draft.to + draft.cc + draft.bcc)
            .map(\.address)
            .filter { !PGPKeyStore.shared.hasKey(forEmail: $0) }
    }

    var canEncrypt: Bool {
        !draft.to.isEmpty && missingEncryptionKeys.isEmpty
    }

    init(account: EmailAccount, defaults: UserDefaults = .standard) {
        self.account     = account
        self.smtpManager = SMTPManager(account: account)
        self.defaults    = defaults
        self.draft       = Self.makeDraft(defaults: defaults)
    }

    /// Neuer Entwurf mit den Voreinstellungen aus den Einstellungen.
    /// Gilt beim Öffnen und nach dem Senden — sonst würde der Schalter
    /// „Lesebestätigung standardmäßig anfordern" nur beim ersten Mal wirken.
    static func makeDraft(defaults: UserDefaults = .standard) -> EmailDraft {
        var draft = EmailDraft()
        draft.requestMDN = defaults.bool(
            forKey: AppConstants.UserDefaultsKeys.defaultRequestMDN
        )
        return draft
    }

    func prepareReply(to message: EmailMessage) {
        draft.toText  = message.from.formatted
        draft.subject = replySubject(for: message.subject)
        draft.body    = quoteBody(for: message)
    }

    /// Antwort an alle: Absender, alle To- und alle Cc-Empfänger — ohne das
    /// eigene Konto und ohne doppelte Adressen. Das eigene Konto wird
    /// entfernt, weil man sonst eine zweite Kopie der Antwort erhält.
    func prepareReplyAll(to message: EmailMessage) {
        let ownAddress = account.email.lowercased()
        let recipients = ([message.from] + message.to + message.cc)
            .map(\.address)
            .filter { !$0.isEmpty && $0.lowercased() != ownAddress }

        var seen = Set<String>()
        let unique = recipients.filter { seen.insert($0.lowercased()).inserted }

        draft.toText  = unique.joined(separator: ", ")
        draft.ccText  = ""
        draft.bccText = ""
        draft.subject = replySubject(for: message.subject)
        draft.body    = quoteBody(for: message)
    }

    /// Weiterleiten: Empfänger bleibt leer, damit nicht versehentlich der
    /// Absender der Originalmail die Weiterleitung zurück erhält. Anhänge
    /// werden übernommen — eine Weiterleitung ohne Anhang wäre irreführend.
    func prepareForward(to message: EmailMessage) {
        let header = String(
            format: String(localized: "compose.forward.quote",
                           defaultValue: "Weitergeleitete Nachricht von %1$@ an %2$@, am %3$@:"),
            message.from.formatted,
            message.to.map(\.formatted).joined(separator: ", "),
            message.date.formatted()
        )

        draft.toText      = ""
        draft.ccText      = ""
        draft.bccText     = ""
        draft.subject     = message.subject.hasPrefix("Fwd:")
            ? message.subject
            : "Fwd: \(message.subject)"
        draft.body        = "\n\n---\n\(header)\n\(message.body)"
        draft.attachments = message.attachments
    }

    private func replySubject(for subject: String) -> String {
        subject.hasPrefix("Re:") ? subject : "Re: \(subject)"
    }

    private func quoteBody(for message: EmailMessage) -> String {
        let quoteHeader = String(
            format: String(localized: "compose.reply.quote",
                           defaultValue: "Am %1$@ schrieb %2$@:"),
            message.date.formatted(),
            message.from.formatted
        )
        return "\n\n---\n\(quoteHeader)\n\(message.body)"
    }

    func sendDraft() {
        guard !draft.to.isEmpty else {
            errorMessage = String(localized: "compose.error.recipient",
                                 defaultValue: "Bitte mindestens einen Empfänger angeben.")
            return
        }
        guard !draft.subject.isEmpty else {
            errorMessage = String(localized: "compose.error.subject",
                                 defaultValue: "Bitte einen Betreff angeben.")
            return
        }

        isLoading    = true
        errorMessage = nil

        Task {
            do {
                try await smtpManager.sendEmail(
                    draft: draft,
                    sign: draft.pgpSign && canSign,
                    encrypt: draft.pgpEncrypt && canEncrypt
                )
                let sentDraft = draft
                isLoading      = false
                successMessage = String(localized: "compose.success.sent",
                                        defaultValue: "E-Mail erfolgreich versendet!")
                isSent         = true
                onSent?(sentDraft)   // → in Gesendet speichern
                draft          = Self.makeDraft(defaults: defaults)
            } catch {
                isLoading    = false
                errorMessage = error.localizedDescription
            }
        }
    }

    func saveDraft() {
        draft.lastModified = Date()
        onSaveDraft?(draft)
        successMessage = String(localized: "compose.success.draft",
                                defaultValue: "Im Postausgang gespeichert")
    }
}
