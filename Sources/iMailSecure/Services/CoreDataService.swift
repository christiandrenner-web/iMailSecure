// CoreDataService.swift
// Sicherheitsanforderungen (Audit S3):
//   – shouldMigrateStoreAutomatically VOR loadPersistentStores setzen
//   – kein fatalError in Production (App würde abstürzen statt sauber zu degradieren)
//   – .completeFileProtection und Backup-Ausschluss auf der Store-Datei
//   – Offline-Cache: synchronisierte Nachrichten/Ordner werden lokal gehalten,
//     damit der Posteingang auch ohne Netz startbar ist. Keychain/PGP-Keys
//     bleiben im Keychain; hier liegen nur Mail-Metadaten/-Inhalte.
import CoreData
import Foundation
import Logging

final class CoreDataService {
    static let shared = CoreDataService()
    private let logger = Logger(label: "io.imailsecure.coredata")

    /// Nil wenn der Store nicht geladen werden konnte (kein fatalError).
    private(set) var loadError: Error?

    lazy var persistentContainer: NSPersistentContainer = {
        let container = NSPersistentContainer(name: "iMailSecure")

        // Store-Beschreibung BEFORE loadPersistentStores konfigurieren
        if let description = container.persistentStoreDescriptions.first {
            // Migration automatisch durchführen
            description.shouldMigrateStoreAutomatically    = true
            description.shouldInferMappingModelAutomatically = true

            // Vollständiger Dateischutz: Store verschlüsselt wenn Gerät gesperrt.
            // macOS kennt keinen Dateischutz-Schlüssel; dort schützt FileVault.
            #if os(iOS)
            description.setOption(
                FileProtectionType.complete as NSObject,
                forKey: NSPersistentStoreFileProtectionKey)
            #endif
        }

        container.loadPersistentStores { [weak self] storeDescription, error in
            if let error {
                // Fehler loggen, nicht abstürzen – App degradiert gracefully
                self?.logger.error("CoreData-Ladefehler: \(error.localizedDescription)")
                self?.loadError = error
                return
            }

            // Backup-Ausschluss auf Store-Datei setzen
            if let storeURL = storeDescription.url {
                var rv = URLResourceValues()
                rv.isExcludedFromBackup = true
                var mutableURL = storeURL
                try? mutableURL.setResourceValues(rv)
            }
        }

        container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        container.viewContext.automaticallyMergesChangesFromParent = true
        return container
    }()

    var context: NSManagedObjectContext { persistentContainer.viewContext }

    /// Gibt an ob der Store verfügbar ist (nil = OK, non-nil = Fehler).
    var isAvailable: Bool { loadError == nil }

    func save() throws {
        guard context.hasChanges else { return }
        try context.save()
    }

    func newBackgroundContext() -> NSManagedObjectContext {
        persistentContainer.newBackgroundContext()
    }

    // MARK: – Nachrichten-Cache

    /// Lädt alle lokal gespeicherten Nachrichten (z. B. für Offline-Start).
    func loadCachedMessages() -> [EmailMessage] {
        guard isAvailable else { return [] }
        let request = NSFetchRequest<CDMessage>(entityName: "CDMessage")
        do {
            let rows = try context.fetch(request)
            return rows.compactMap(Self.message(from:))
        } catch {
            logger.error("CoreData-Lesen fehlgeschlagen: \(error.localizedDescription)")
            return []
        }
    }

    /// Speichert/aktualisiert Nachrichten. Es wird nur eingefügt/aktualisiert,
    /// nichts gelöscht: Der Sync lädt nur die neueste Seite, daher wäre
    /// "nicht gesehen = gelöscht" falsch und würde den Offline-Cache schrumpfen.
    /// Löschungen passieren explizit über remove/move/deleteFolder.
    func upsert(messages: [EmailMessage], for accountID: UUID, folder: String) {
        guard !messages.isEmpty else { return }
        performBackground { ctx in
            let request = NSFetchRequest<CDMessage>(entityName: "CDMessage")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND folder == %@",
                accountID as CVarArg, folder
            )
            let existing = (try? ctx.fetch(request)) ?? []
            var byKey: [String: CDMessage] = Dictionary(uniqueKeysWithValues: existing.compactMap { row in
                guard let key = Self.cacheKey(accountID: row.accountID, folder: row.folder, messageID: row.messageID) else { return nil }
                return (key, row)
            })

            for message in messages where message.accountID == accountID && message.folder == folder {
                let key = message.listID
                let row = byKey[key] ?? CDMessage(context: ctx)
                Self.apply(message, to: row)
            }

            do {
                if ctx.hasChanges { try ctx.save() }
            } catch {
                self.logger.error("CoreData-Speichern fehlgeschlagen: \(error.localizedDescription)")
            }
        }
    }

    func removeMessage(accountID: UUID, folder: String, messageID: String) {
        performBackground { ctx in
            let request = NSFetchRequest<CDMessage>(entityName: "CDMessage")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND folder == %@ AND messageID == %@",
                accountID as CVarArg, folder, messageID
            )
            if let rows = try? ctx.fetch(request) {
                rows.forEach(ctx.delete)
            }
            try? self.saveIfNeeded(ctx)
        }
    }

    func moveMessage(accountID: UUID, messageID: String, fromFolder: String, toFolder: String, markDeleted: Bool) {
        performBackground { ctx in
            let request = NSFetchRequest<CDMessage>(entityName: "CDMessage")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND folder == %@ AND messageID == %@",
                accountID as CVarArg, fromFolder, messageID
            )
            if let rows = try? ctx.fetch(request) {
                for row in rows {
                    row.folder = toFolder
                    row.isMarkedDeleted = markDeleted
                }
            }
            try? self.saveIfNeeded(ctx)
        }
    }

    func markRead(accountID: UUID, folder: String, messageID: String) {
        performBackground { ctx in
            let request = NSFetchRequest<CDMessage>(entityName: "CDMessage")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND folder == %@ AND messageID == %@",
                accountID as CVarArg, folder, messageID
            )
            if let rows = try? ctx.fetch(request) {
                rows.forEach { $0.isRead = true }
            }
            try? self.saveIfNeeded(ctx)
        }
    }

    func renameFolder(accountID: UUID, from oldName: String, to newName: String) {
        performBackground { ctx in
            let request = NSFetchRequest<CDMessage>(entityName: "CDMessage")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND folder == %@",
                accountID as CVarArg, oldName
            )
            if let rows = try? ctx.fetch(request) {
                rows.forEach { $0.folder = newName }
            }
            try? self.saveIfNeeded(ctx)
        }
    }

    func deleteFolder(accountID: UUID, folder: String) {
        performBackground { ctx in
            let request = NSFetchRequest<CDMessage>(entityName: "CDMessage")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND folder == %@",
                accountID as CVarArg, folder
            )
            if let rows = try? ctx.fetch(request) {
                rows.forEach(ctx.delete)
            }
            try? self.saveIfNeeded(ctx)
        }
    }

    func removeMessages(for accountID: UUID) {
        performBackground { ctx in
            let request = NSFetchRequest<CDMessage>(entityName: "CDMessage")
            request.predicate = NSPredicate(format: "accountID == %@", accountID as CVarArg)
            if let rows = try? ctx.fetch(request) {
                rows.forEach(ctx.delete)
            }
            try? self.saveIfNeeded(ctx)
        }
    }

    // MARK: – Mapping

    private static func apply(_ message: EmailMessage, to row: CDMessage) {
        row.accountID = message.accountID
        row.uid = Int32(bitPattern: message.uid)
        row.messageID = message.id
        row.folder = message.folder
        row.subject = message.subject
        row.body = message.body
        row.htmlBody = message.htmlBody
        row.isHTML = message.isHTML
        row.fromAddress = message.from.address
        row.fromName = message.from.name
        row.toAddresses = encodeAddresses(message.to)
        row.ccAddresses = encodeAddresses(message.cc)
        row.bccAddresses = encodeAddresses(message.bcc)
        row.date = message.date
        row.isRead = message.isRead
        row.isFlagged = message.isFlagged
        row.isMarkedDeleted = message.isMarkedDeleted
        row.mdnRequested = message.mdnRequested
        row.mdnSent = message.mdnSent
        row.receiptReceived = message.receiptReceived
        row.receiptDate = message.receiptDate
        row.pgpState = message.pgpState.rawValue
        row.autocryptHeader = message.autocryptHeader
    }

    private static func message(from row: CDMessage) -> EmailMessage? {
        guard let accountID = row.accountID,
              let messageID = row.messageID,
              let folder = row.folder else { return nil }
        let from = EmailAddress(name: row.fromName, address: row.fromAddress ?? "")
        let uid = UInt32(bitPattern: row.uid)
        let pgp = PGPMessageState(rawValue: row.pgpState ?? "") ?? .none
        return EmailMessage(
            id: messageID,
            uid: uid,
            accountID: accountID,
            from: from,
            to: decodeAddresses(row.toAddresses),
            cc: decodeAddresses(row.ccAddresses),
            bcc: decodeAddresses(row.bccAddresses),
            subject: row.subject ?? "",
            date: row.date ?? .distantPast,
            body: row.body ?? "",
            htmlBody: row.htmlBody,
            isHTML: row.isHTML,
            isRead: row.isRead,
            isFlagged: row.isFlagged,
            isMarkedDeleted: row.isMarkedDeleted,
            attachments: [],
            mdnRequested: row.mdnRequested,
            mdnSent: row.mdnSent,
            receiptReceived: row.receiptReceived,
            receiptDate: row.receiptDate,
            folder: folder,
            pgpState: pgp,
            autocryptHeader: row.autocryptHeader
        )
    }

    private static func cacheKey(accountID: UUID?, folder: String?, messageID: String?) -> String? {
        guard let accountID, let folder, let messageID else { return nil }
        return "\(accountID.uuidString)|\(folder)|\(messageID)"
    }

    private static func encodeAddresses(_ addresses: [EmailAddress]) -> String {
        let pairs = addresses.map { ["name": $0.name ?? "", "address": $0.address] }
        guard let data = try? JSONSerialization.data(withJSONObject: pairs),
              let string = String(data: data, encoding: .utf8) else { return "[]" }
        return string
    }

    private static func decodeAddresses(_ string: String?) -> [EmailAddress] {
        guard let string, let data = string.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] else {
            return []
        }
        return raw.compactMap { item in
            guard let address = item["address"], !address.isEmpty else { return nil }
            let name = item["name"]
            return EmailAddress(name: (name?.isEmpty == true ? nil : name), address: address)
        }
    }

    private func performBackground(_ work: @escaping (NSManagedObjectContext) throws -> Void) {
        guard isAvailable else { return }
        let ctx = newBackgroundContext()
        ctx.perform {
            do { try work(ctx) } catch {
                self.logger.error("CoreData-Hintergrundfehler: \(error.localizedDescription)")
            }
        }
    }

    private func saveIfNeeded(_ ctx: NSManagedObjectContext) throws {
        guard ctx.hasChanges else { return }
        try ctx.save()
    }
}
