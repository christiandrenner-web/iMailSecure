// WidgetSharedStore.swift
// Gemeinsamer, schlanker Datenaustausch zwischen App und Widget über eine
// App Group. Das Widget bekommt ausschließlich Zahlen/Timestamps – keine
// Mail-Inhalte, keine Kontopasswörter und keinen Zugriff auf Core Data.
import Foundation
import WidgetKit

struct WidgetMailSnapshot: Codable, Equatable, Sendable {
    /// Ungelesene Mails im Posteingang über alle aktiven Konten.
    var unreadCount: Int = 0
    /// Anzahl Konten mit mindestens einer ungelesenen Mail.
    var accountsWithNewMail: Int = 0
    /// Anzahl aktiver Konten insgesamt.
    var totalAccounts: Int = 0
    var syncEnabled: Bool = true
    var lastUpdated: Date = Date()
    var perAccount: [AccountUnread] = []

    struct AccountUnread: Codable, Equatable, Identifiable, Sendable {
        var id: String { accountID.uuidString }
        let accountID: UUID
        let email: String
        let unreadCount: Int
    }

    static let placeholder = WidgetMailSnapshot(
        unreadCount: 3,
        accountsWithNewMail: 2,
        totalAccounts: 2,
        syncEnabled: true,
        lastUpdated: Date(),
        perAccount: [
            AccountUnread(accountID: UUID(), email: "name@gmx.net", unreadCount: 2),
            AccountUnread(accountID: UUID(), email: "name@gmail.com", unreadCount: 1)
        ]
    )
}

enum WidgetSharedStore {
    static let appGroup = "group.io.imailsecure.shared"
    static let syncChangedNotification = Notification.Name("io.imailsecure.widgetSyncChanged")

    private static let snapshotKey = "imailsecure.widgetSnapshot"
    private static let syncEnabledKey = "imailsecure.syncEnabled"

    /// App-Group-UserDefaults; Fallback nur für isolierte Unit-Tests.
    static let defaults: UserDefaults = UserDefaults(suiteName: appGroup) ?? .standard

    static var syncEnabled: Bool {
        get { defaults.object(forKey: syncEnabledKey) as? Bool ?? true }
        set { setSyncEnabled(newValue) }
    }

    static func setSyncEnabled(_ enabled: Bool) {
        guard enabled != syncEnabled else { return }
        defaults.set(enabled, forKey: syncEnabledKey)
        defaults.synchronize()
        NotificationCenter.default.post(name: syncChangedNotification, object: nil)
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func loadSnapshot() -> WidgetMailSnapshot {
        guard let data = defaults.data(forKey: snapshotKey),
              let snapshot = try? JSONDecoder().decode(WidgetMailSnapshot.self, from: data)
        else {
            return WidgetMailSnapshot(syncEnabled: syncEnabled)
        }
        return snapshot
    }

    static func save(_ snapshot: WidgetMailSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: snapshotKey)
        defaults.synchronize()
        WidgetCenter.shared.reloadAllTimelines()
    }
}
