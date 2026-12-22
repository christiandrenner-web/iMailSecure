// MailStore.swift
import Foundation
import Combine

/// Ein noch nicht versendeter Entwurf im lokalen Postausgang.
struct OutboxItem: Identifiable, Sendable {
    let id: UUID            // entspricht draft.id
    let accountID: UUID
    let accountEmail: String
    let accountName: String
    let draft: EmailDraft
    let createdAt: Date
}

@MainActor
final class MailStore: ObservableObject {
    @Published var messages: [EmailMessage] = []
    @Published var isSyncing: Bool = false
    @Published var lastSyncError: String?

    /// Lokaler Postausgang. Wird nie mit dem Server abgeglichen, sondern
    /// nur beim Speichern/Senden eines Entwurfs verändert.
    @Published private(set) var outboxItems: [OutboxItem] = []

    /// Ordner je Konto. Quelle ist die IMAP-LIST-Antwort des Servers.
    @Published private(set) var foldersByAccount: [UUID: [MailFolder]] = [:]

    /// Was die Nachrichtenliste zeigt. `nil` bis der erste Sync die
    /// Ordner geliefert hat — dann wird der Posteingang des ersten Kontos
    /// ausgewählt. Free-Nutzer landen dadurch nie im Pro-Postfach.
    @Published var selection: MailboxSelection?

    private var syncEngines: [UUID: MailSyncEngine] = [:]
    /// Konto-Stand, mit dem die jeweilige Engine gebaut wurde. Ändert sich
    /// das Konto (Host, Port, Aktivierung), wird die Engine neu erzeugt.
    private var engineAccounts: [UUID: EmailAccount] = [:]
    /// Zählt laufende Syncs. Ein boolesches Flag würde den Spinner zu früh
    /// ausblenden, wenn z. B. ein Kontowechsel und ein Refresh parallel laufen.
    private var activeSyncs = 0
    /// Verhindert parallele Sync-Läufe (Timer + Refresh + Auswahl).
    private var lastSyncCompletedAt: Date?
    private(set) var hasCompletedInitialLoad = false

    /// Lokaler Offline-Cache (Core Data). Optional, damit Unit-Tests isoliert bleiben.
    private let cache: CoreDataService?

    init(cache: CoreDataService? = nil) {
        self.cache = cache
        if let cache {
            let cached = cache.loadCachedMessages()
            if !cached.isEmpty {
                messages = cached
            }
        }
    }

    /// Gleicht die Sync-Engines mit den gespeicherten Konten ab.
    /// Idempotent: kann nach jedem Hinzufügen/Löschen/Deaktivieren erneut
    /// aufgerufen werden, ohne bestehende Engines zu verlieren.
    func loadAccounts(from store: AccountStore) {
        let activeAccounts = store.accounts.filter(\.isActive)
        let activeIDs = Set(activeAccounts.map(\.id))

        // Engines und Ordner für gelöschte oder deaktivierte Konten entfernen.
        syncEngines = syncEngines.filter { activeIDs.contains($0.key) }
        engineAccounts = engineAccounts.filter { activeIDs.contains($0.key) }
        let removedIDs = Set(foldersByAccount.keys).subtracting(activeIDs)
        for id in removedIDs {
            foldersByAccount[id] = nil
        }
        // Offline-Cache für entfernte Konten bereinigen.
        for id in removedIDs { cache?.removeMessages(for: id) }
        switch selection {
        case .folder(let id, _) where !activeIDs.contains(id):
            selection = nil
        case .outbox(let id?) where !activeIDs.contains(id):
            selection = nil
        default:
            break
        }
        // Postausgang nur für noch vorhandene Konten behalten.
        outboxItems = outboxItems.filter { activeIDs.contains($0.accountID) }

        for account in activeAccounts where engineAccounts[account.id] != account {
            syncEngines[account.id] = MailSyncEngine(account: account, mailStore: self)
            engineAccounts[account.id] = account
        }
    }

    // MARK: – Synchronisieren

    /// Vollständiger Abgleich aller Konten: Ordnerliste + Posteingang.
    func syncAll() async {
        guard WidgetSharedStore.syncEnabled, !isSyncing else { return }
        beginSync()
        defer { endSync() }

        let engines = Array(syncEngines.values)
        await withTaskGroup(of: Void.self) { group in
            for engine in engines {
                group.addTask { await engine.initialSync() }
            }
        }
    }

    /// Nur die Ordnerlisten neu laden (z. B. nach dem Anlegen eines Ordners).
    func refreshFolders() async {
        guard WidgetSharedStore.syncEnabled else { return }
        let engines = Array(syncEngines.values)
        await withTaskGroup(of: Void.self) { group in
            for engine in engines {
                group.addTask { await engine.refreshFolders() }
            }
        }
    }

    /// Die aktuelle Auswahl aktualisieren. Ohne Auswahl wird alles geladen.
    func sync(_ selection: MailboxSelection?) async {
        guard WidgetSharedStore.syncEnabled, !isSyncing else { return }
        guard let selection else {
            await syncAll()
            return
        }

        beginSync()
        defer { endSync() }

        switch selection {
        case .unifiedInbox, .unifiedFolder(.inbox):
            let engines = Array(syncEngines.values)
            await withTaskGroup(of: Void.self) { group in
                for engine in engines {
                    group.addTask { await engine.syncInbox() }
                }
            }
        case .unifiedFolder(let role):
            let targets: [(UUID, String)] = syncEngines.keys.compactMap { accountID in
                guard let folder = folder(for: accountID, role: role) else { return nil }
                return (accountID, folder.name)
            }
            await withTaskGroup(of: Void.self) { group in
                for (accountID, name) in targets {
                    group.addTask { await self.syncEngines[accountID]?.sync(folderNamed: name) }
                }
            }
        case .folder(let accountID, let folder):
            await syncEngines[accountID]?.sync(folderNamed: folder.name)
        case .outbox:
            break // lokal – kein Netzwerkzugriff nötig
        }
    }

    private func beginSync() {
        activeSyncs += 1
        isSyncing = true
    }

    private func endSync() {
        activeSyncs = max(0, activeSyncs - 1)
        isSyncing = activeSyncs > 0
        if !isSyncing {
            lastSyncCompletedAt = Date()
            hasCompletedInitialLoad = true
        }
    }

    /// Manueller Refresh (Pull-to-Refresh). Darf auch laufen, wenn Auto-Sync aus ist.
    func refreshCurrentSelection() async {
        await sync(selection)
    }

    /// Optionaler Auto-Sync: nur wenn der Nutzer ein Intervall/Uhrzeit gewählt hat.
    func autoSyncIfDue() async {
        guard WidgetSharedStore.syncEnabled else { return }
        let schedule = SyncScheduleStore.schedule
        guard schedule != .onDemand else { return }
        guard !isSyncing else { return }

        let now = Date()
        switch schedule {
        case .onDemand:
            return
        case .every10Minutes, .everyHour, .every6Hours:
            guard let interval = schedule.intervalSeconds else { return }
            if let last = lastSyncCompletedAt, now.timeIntervalSince(last) < interval {
                return
            }
            await syncAll()
        case .fixedTimes:
            // Einmal pro fester Stunde: nur triggern, wenn die aktuelle Minute im Fenster liegt
            // und seit der letzten Ausführung nicht schon in derselben Stunde gesynct wurde.
            let cal = Calendar.current
            let hour = cal.component(.hour, from: now)
            guard SyncScheduleStore.fixedHours.contains(hour) else { return }
            if let last = lastSyncCompletedAt, cal.isDate(last, equalTo: now, toGranularity: .hour) {
                return
            }
            await syncAll()
        }
    }

    /// Ordner auswählen und im Hintergrund laden.
    func select(_ newSelection: MailboxSelection) {
        selection = newSelection
        Task { await sync(newSelection) }
    }

    /// Nach dem Ende eines Abos: Pro-Auswahl auf einen freien Systemordner
    /// zurückfallen lassen. Es wird nichts gelöscht — nur der Komfort endet.
    func fallBackToFreeSelection() {
        guard let selection else { return }
        switch selection {
        case .unifiedInbox, .unifiedFolder:
            self.selection = firstInboxSelection()
        case .folder(let accountID, let folder) where folder.requiresPro:
            self.selection = defaultSelection(for: accountID, in: folders(for: accountID))
        case .folder, .outbox:
            break
        }
    }

    private func firstInboxSelection() -> MailboxSelection? {
        for (accountID, folders) in foldersByAccount {
            if let inbox = folders.first(where: { $0.role == .inbox }) {
                return .folder(accountID: accountID, folder: inbox)
            }
        }
        return nil
    }

    // MARK: – Ordner

    /// Übernimmt die Ordnerliste eines Kontos und wählt beim ersten Mal
    /// dessen Posteingang aus. Verschwindet der ausgewählte Ordner auf dem
    /// Server, fällt die Auswahl auf den Posteingang zurück.
    func setFolders(_ folders: [MailFolder], for accountID: UUID) {
        let cleaned = MailFolder.sorted(folders)
        foldersByAccount[accountID] = cleaned

        switch selection {
        case .none:
            selection = defaultSelection(for: accountID, in: cleaned)
        case .some(.folder(let id, let folder)):
            if id == accountID, !cleaned.contains(where: { $0.name == folder.name }) {
                selection = defaultSelection(for: accountID, in: cleaned)
            }
        case .some(.unifiedInbox), .some(.unifiedFolder), .some(.outbox):
            break
        }
    }

    private func defaultSelection(
        for accountID: UUID,
        in folders: [MailFolder]
    ) -> MailboxSelection? {
        guard let inbox = folders.first(where: { $0.role == .inbox }) else { return nil }
        return .folder(accountID: accountID, folder: inbox)
    }

    func folders(for accountID: UUID) -> [MailFolder] {
        foldersByAccount[accountID] ?? []
    }

    /// Bevorzugt den vom Server ausgezeichneten Ordner. GMX führt alte und
    /// neue Systemordner parallel („Trash" und „Gelöscht"); ohne diese Regel
    /// landet eine gelöschte Mail je nach Reihenfolge im falschen Papierkorb.
    func folder(for accountID: UUID, role: MailFolderRole) -> MailFolder? {
        MailFolder.preferred(role: role, in: foldersByAccount[accountID] ?? [])
    }

    func folder(for accountID: UUID, name: String) -> MailFolder? {
        foldersByAccount[accountID]?.first { $0.name == name }
    }

    func folderDelimiter(for accountID: UUID) -> String? {
        foldersByAccount[accountID]?.compactMap(\.delimiter).first
    }

    func createFolder(named name: String, for accountID: UUID) async throws {
        guard let engine = syncEngines[accountID] else {
            throw MailFolderError.noAccount
        }
        try await engine.createFolder(named: name)
    }

    /// Benennt einen eigenen Ordner um und zieht die lokale Auswahl mit.
    /// Systemordner sind gesperrt: Ein umbenannter Posteingang würde die
    /// Rollenerkennung und den Free/Pro-Fallback durcheinanderbringen.
    func renameFolder(
        named name: String,
        toLeaf leaf: String,
        for accountID: UUID
    ) async throws {
        guard let folder = folder(for: accountID, name: name) else {
            throw MailFolderError.folderNotFound
        }
        guard !folder.role.isSystem else {
            throw MailFolderError.systemFolder
        }
        guard let engine = syncEngines[accountID] else {
            throw MailFolderError.noAccount
        }

        // Vor dem Serveraufruf merken: `setFolders` in der Engine lässt eine
        // Auswahl auf den gelöschten/umbenannten Namen bereits zurückfallen.
        let wasSelected: Bool
        if case .folder(let id, let selected) = selection,
           id == accountID, selected.name == name {
            wasSelected = true
        } else {
            wasSelected = false
        }

        let renamed = try await engine.renameFolder(folder, toLeaf: leaf)
        guard let renamed else { return }

        for idx in messages.indices
        where messages[idx].accountID == accountID && messages[idx].folder == name {
            messages[idx].folder = renamed.name
        }
        cache?.renameFolder(accountID: accountID, from: name, to: renamed.name)
        if wasSelected {
            selection = .folder(accountID: accountID, folder: renamed)
        }
    }

    /// Löscht einen eigenen Ordner samt Inhalt auf dem Server und lokal.
    func deleteFolder(named name: String, for accountID: UUID) async throws {
        guard let folder = folder(for: accountID, name: name) else {
            throw MailFolderError.folderNotFound
        }
        guard !folder.role.isSystem else {
            throw MailFolderError.systemFolder
        }
        guard let engine = syncEngines[accountID] else {
            throw MailFolderError.noAccount
        }

        try await engine.deleteFolder(folder)

        // Der Server hat die Nachrichten mitgelöscht; die Auswahl hat
        // `setFolders` bereits auf einen Systemordner zurückgesetzt.
        messages.removeAll {
            $0.accountID == accountID && $0.folder == name
        }
        cache?.deleteFolder(accountID: accountID, folder: name)
    }

    // MARK: – Nachrichten

    /// Nachrichten für die aktuelle Auswahl, neueste zuerst.
    func messages(for selection: MailboxSelection) -> [EmailMessage] {
        let filtered: [EmailMessage]
        switch selection {
        case .unifiedInbox:
            filtered = messages.filter(isInbox)
        case .unifiedFolder(let role):
            filtered = messages.filter { message in
                if let folder = folder(for: message.accountID, name: message.folder) {
                    return folder.role == role
                }
                return role == .inbox && message.folder.uppercased() == "INBOX"
            }
        case .folder(let accountID, let folder):
            filtered = messages.filter {
                $0.accountID == accountID && $0.folder == folder.name
            }
        case .outbox(let accountID):
            let items = outboxItems.filter { item in
                guard let accountID else { return true }
                return item.accountID == accountID
            }
            filtered = items.map { Self.message(from: $0) }
        }
        var seen = Set<String>()
        let unique = filtered.filter { seen.insert($0.listID).inserted }
        return unique.sorted { $0.date > $1.date }
    }

    private static func message(from item: OutboxItem) -> EmailMessage {
        EmailMessage(
            id: "<outbox-\(item.id.uuidString)@imailsecure.local>",
            uid: 0,
            accountID: item.accountID,
            from: EmailAddress(name: item.accountName, address: item.accountEmail),
            to: item.draft.to,
            cc: item.draft.cc,
            bcc: item.draft.bcc,
            subject: item.draft.subject.isEmpty
                ? String(localized: "compose.noSubject", defaultValue: "(kein Betreff)")
                : item.draft.subject,
            date: item.createdAt,
            body: item.draft.body,
            isRead: true,
            folder: "Postausgang"
        )
    }

    // MARK: – Direkte Sprünge

    /// Öffnet den Posteingang eines Kontos – mit serverseitigem Ordner,
    /// wenn vorhanden, sonst mit dem Standardnamen INBOX.
    func selectInbox(for accountID: UUID) {
        let folder = folder(for: accountID, role: .inbox)
            ?? MailFolder(name: "INBOX", role: .inbox)
        select(.folder(accountID: accountID, folder: folder))
    }

    func selectFolder(_ role: MailFolderRole, for accountID: UUID) {
        let folder = folder(for: accountID, role: role)
            ?? MailFolder(name: role.serverFallbackName, role: role)
        select(.folder(accountID: accountID, folder: folder))
    }

    func selectOutbox(accountID: UUID? = nil) {
        select(.outbox(accountID: accountID))
    }

    /// Rolle statt Namensvergleich: Ein Konto kann seinen Posteingang anders
    /// nennen, und ein eigener Ordner darf nicht versehentlich als Inbox gelten.
    private func isInbox(_ message: EmailMessage) -> Bool {
        if let folder = folder(for: message.accountID, name: message.folder) {
            return folder.role == .inbox
        }
        return message.folder.uppercased() == "INBOX"
    }

    /// Ungelesene im gemeinsamen Posteingang — Grundlage für das Tab-Badge.
    var unreadInboxCount: Int {
        messages(for: .unifiedInbox).filter { !$0.isRead }.count
    }

    /// Schreibt nur Zähler (keine Mail-Inhalte) in den App-Group-Snapshot
    /// für das Widget. Wird nach jedem Sync und jeder Leseänderung aufgerufen.
    func publishWidgetSnapshot(accounts: [EmailAccount]) {
        let active = accounts.filter(\.isActive)
        let unreadByAccount = Dictionary(
            grouping: messages.filter { isInbox($0) && !$0.isRead },
            by: \.accountID
        ).mapValues(\.count)

        let perAccount = active.compactMap { account -> WidgetMailSnapshot.AccountUnread? in
            guard let count = unreadByAccount[account.id], count > 0 else { return nil }
            return WidgetMailSnapshot.AccountUnread(
                accountID: account.id,
                email: account.email,
                unreadCount: count
            )
        }

        let snapshot = WidgetMailSnapshot(
            unreadCount: perAccount.reduce(0) { $0 + $1.unreadCount },
            accountsWithNewMail: perAccount.count,
            totalAccounts: active.count,
            syncEnabled: WidgetSharedStore.syncEnabled,
            lastUpdated: Date(),
            perAccount: perAccount
        )
        WidgetSharedStore.save(snapshot)
    }

    func markAsRead(_ message: EmailMessage) {
        if let idx = messages.firstIndex(where: { $0.listID == message.listID }) {
            messages[idx].isRead = true
            let updated = messages[idx]
            cache?.upsert(messages: [updated], for: updated.accountID, folder: updated.folder)
        }
    }

    func markAsUnread(_ message: EmailMessage) {
        if let idx = messages.firstIndex(where: { $0.listID == message.listID }) {
            messages[idx].isRead = false
            let updated = messages[idx]
            cache?.upsert(messages: [updated], for: updated.accountID, folder: updated.folder)
        }
    }

    func markAsRead(_ messagesToMark: [EmailMessage]) {
        for message in messagesToMark { markAsRead(message) }
    }

    func markAsUnread(_ messagesToMark: [EmailMessage]) {
        for message in messagesToMark { markAsUnread(message) }
    }

    func toggleFlag(_ message: EmailMessage) {
        setFlagged(!message.isFlagged, for: message)
    }

    func setFlagged(_ flagged: Bool, for message: EmailMessage) {
        if let idx = messages.firstIndex(where: { $0.listID == message.listID }) {
            messages[idx].isFlagged = flagged
            let updated = messages[idx]
            cache?.upsert(messages: [updated], for: updated.accountID, folder: updated.folder)
        }
        if message.uid > 0, let engine = syncEngines[message.accountID] {
            Task { await engine.setFlagged(flagged, for: message) }
        }
    }

    func setFlagged(_ flagged: Bool, for messagesToFlag: [EmailMessage]) {
        for message in messagesToFlag { setFlagged(flagged, for: message) }
    }

    func delete(_ messagesToDelete: [EmailMessage]) {
        for message in messagesToDelete { delete(message) }
    }

    /// Verschiebt eine Nachricht lokal und auf dem Server in einen Zielordner.
    func move(_ message: EmailMessage, to target: MailFolder) {
        let source = message.folder
        guard source != target.name else { return }

        if let idx = messages.firstIndex(where: { $0.listID == message.listID }) {
            messages[idx].folder = target.name
            let moved = messages[idx]
            cache?.removeMessage(accountID: moved.accountID, folder: source, messageID: moved.id)
            cache?.upsert(messages: [moved], for: moved.accountID, folder: moved.folder)
        }

        if message.uid > 0, let engine = syncEngines[message.accountID] {
            Task { await engine.move(message, to: target.name) }
        }
    }

    func move(_ messagesToMove: [EmailMessage], to target: MailFolder) {
        for message in messagesToMove { move(message, to: target) }
    }

    // Lokal in den Papierkorb verschieben + auf dem Server dorthin bewegen.
    func delete(_ message: EmailMessage) {
        // Entwürfe im lokalen Postausgang werden nur lokal entfernt.
        if let outboxID = Self.outboxID(from: message.id) {
            removeFromOutbox(id: outboxID)
            return
        }

        let trashName = folder(for: message.accountID, role: .trash)?.name
        let targetFolder = trashName ?? "Papierkorb"

        if let idx = messages.firstIndex(where: { $0.listID == message.listID }) {
            let oldFolder = messages[idx].folder
            messages[idx].folder = targetFolder
            messages[idx].isMarkedDeleted = true
            let moved = messages[idx]
            cache?.removeMessage(accountID: moved.accountID, folder: oldFolder, messageID: moved.id)
            cache?.upsert(messages: [moved], for: moved.accountID, folder: moved.folder)
        }

        // Nur wenn die UID gültig ist (> 0): verhindert den Absturz
        // "arithmetic overflow" in der NIOIMAP-Library.
        if message.uid > 0, let engine = syncEngines[message.accountID] {
            Task { await engine.moveToTrash(message, trashFolder: trashName) }
        }
    }

    func permanentlyDelete(_ message: EmailMessage) {
        messages.removeAll { $0.listID == message.listID }
        cache?.removeMessage(accountID: message.accountID, folder: message.folder, messageID: message.id)
    }

    func permanentlyDelete(_ messagesToDelete: [EmailMessage]) {
        for message in messagesToDelete { permanentlyDelete(message) }
    }

    /// Stellt eine Mail aus dem Papierkorb im Posteingang wieder her.
    func restoreFromTrash(_ message: EmailMessage) {
        let inbox = folder(for: message.accountID, role: .inbox)
        let target = inbox?.name ?? "INBOX"
        let source = message.folder
        guard source != target else { return }

        if let idx = messages.firstIndex(where: { $0.listID == message.listID }) {
            messages[idx].folder = target
            messages[idx].isMarkedDeleted = false
            let moved = messages[idx]
            cache?.removeMessage(accountID: moved.accountID, folder: source, messageID: moved.id)
            cache?.upsert(messages: [moved], for: moved.accountID, folder: moved.folder)
        }

        if message.uid > 0, let engine = syncEngines[message.accountID] {
            Task { await engine.move(message, to: target) }
        }
    }

    private static func outboxID(from messageID: String) -> UUID? {
        let prefix = "<outbox-"
        guard messageID.hasPrefix(prefix), messageID.hasSuffix("@imailsecure.local>") else { return nil }
        let start = messageID.index(messageID.startIndex, offsetBy: prefix.count)
        let end = messageID.index(messageID.endIndex, offsetBy: "@imailsecure.local>".count)
        return UUID(uuidString: String(messageID[start..<end]))
    }

    /// Entwurf im lokalen Postausgang ablegen (oder aktualisieren).
    func saveDraft(_ draft: EmailDraft, account: EmailAccount) {
        let item = OutboxItem(
            id: draft.id,
            accountID: account.id,
            accountEmail: account.email,
            accountName: account.displayName,
            draft: draft,
            createdAt: Date()
        )
        if let idx = outboxItems.firstIndex(where: { $0.id == draft.id }) {
            outboxItems[idx] = item
        } else {
            outboxItems.append(item)
        }
    }

    func removeFromOutbox(id: UUID) {
        outboxItems.removeAll { $0.id == id }
    }

    // Gesendete Mail im Gesendet-Ordner des Kontos ablegen
    func saveSentMessage(draft: EmailDraft, account: EmailAccount) {
        let folderName = folder(for: account.id, role: .sent)?.name ?? "Gesendet"

        let sent = EmailMessage(
            id: "<sent-\(UUID().uuidString)@imailsecure.local>",
            uid: 0,
            accountID: account.id,
            from: EmailAddress(name: account.displayName, address: account.email),
            to: draft.to,
            cc: draft.cc,
            subject: draft.subject,
            date: Date(),
            body: draft.body,
            isRead: true,
            mdnRequested: draft.requestMDN,
            folder: folderName
        )
        messages.append(sent)
        cache?.upsert(messages: [sent], for: sent.accountID, folder: sent.folder)
    }

    // MDN-Benachrichtigungen verarbeiten
    func merge(incoming: [EmailMessage]) {
        var seen = Set(messages.map(\.listID))
        let new = incoming.filter { seen.insert($0.listID).inserted }
        messages.append(contentsOf: new)
        for msg in new {
            if let mdn = MDNProcessor.processMDN(message: msg) {
                applyMDN(mdn)
            }
        }
        // Offline-Cache aktualisieren (pro Ordner-Snapshot).
        let grouped = Dictionary(grouping: incoming, by: { "\($0.accountID.uuidString)|\($0.folder)" })
        for (_, group) in grouped {
            guard let first = group.first else { continue }
            cache?.upsert(messages: group, for: first.accountID, folder: first.folder)
        }
    }

    private func applyMDN(_ mdn: MDNNotification) {
        // Eine MDN gilt für die Message-ID, also für alle Ordner-Kopien.
        var changed: [EmailMessage] = []
        for idx in messages.indices where messages[idx].id == mdn.originalMessageID {
            messages[idx].receiptReceived = true
            messages[idx].receiptDate = mdn.receivedAt
            changed.append(messages[idx])
        }
        for msg in changed {
            cache?.upsert(messages: [msg], for: msg.accountID, folder: msg.folder)
        }
    }
}
