// WidgetSharedTests.swift
//
// Zahlen-Snapshot für das Widget und globaler Mailsync-Schalter.
// Es werden nur Zähler über die App-Group geteilt – keine Mail-Inhalte.

import XCTest
@testable import iMailSecure

final class WidgetSharedTests: XCTestCase {

    private var previousSyncEnabled: Bool!
    private var previousSnapshot: Data?

    override func setUp() {
        super.setUp()
        previousSyncEnabled = WidgetSharedStore.syncEnabled
        previousSnapshot = WidgetSharedStore.defaults.data(
            forKey: "imailsecure.widgetSnapshot"
        )
        WidgetSharedStore.setSyncEnabled(true)
    }

    override func tearDown() {
        WidgetSharedStore.setSyncEnabled(previousSyncEnabled)
        if let previousSnapshot {
            WidgetSharedStore.defaults.set(
                previousSnapshot, forKey: "imailsecure.widgetSnapshot"
            )
        } else {
            WidgetSharedStore.defaults.removeObject(
                forKey: "imailsecure.widgetSnapshot"
            )
        }
        super.tearDown()
    }

    func testSyncTogglePostsNotificationAndUpdatesDefaults() {
        var posted = false
        let observer = NotificationCenter.default.addObserver(
            forName: WidgetSharedStore.syncChangedNotification,
            object: nil,
            queue: nil
        ) { _ in posted = true }
        defer { NotificationCenter.default.removeObserver(observer) }

        WidgetSharedStore.setSyncEnabled(false)

        XCTAssertFalse(WidgetSharedStore.syncEnabled)
        XCTAssertTrue(posted)
        XCTAssertEqual(
            WidgetSharedStore.defaults.object(forKey: "imailsecure.syncEnabled") as? Bool,
            false
        )

        WidgetSharedStore.setSyncEnabled(true)
        XCTAssertTrue(WidgetSharedStore.syncEnabled)
    }

    @MainActor
    func testSnapshotCountsUnreadInboxMessagesPerActiveAccount() {
        let first = account(email: "a@example.com")
        let second = account(email: "b@example.com")
        let inactive = account(email: "c@example.com", isActive: false)
        let ids = [first.id, second.id, inactive.id]

        let store = MailStore()
        for id in ids {
            store.setFolders([
                MailFolder(name: "INBOX", role: .inbox),
                MailFolder(name: "Gesendet", role: .sent)
            ], for: id)
        }

        var read = message(id: "read", account: first.id, folder: "INBOX")
        read.isRead = true
        store.messages = [
            message(id: "a1", account: first.id, folder: "INBOX"),
            message(id: "a2", account: first.id, folder: "INBOX"),
            read,
            message(id: "sent", account: first.id, folder: "Gesendet"),
            message(id: "b1", account: second.id, folder: "INBOX"),
            message(id: "c1", account: inactive.id, folder: "INBOX")
        ]

        WidgetSharedStore.setSyncEnabled(false)
        store.publishWidgetSnapshot(accounts: [first, second, inactive])

        let snapshot = WidgetSharedStore.loadSnapshot()
        XCTAssertEqual(snapshot.unreadCount, 3)
        XCTAssertEqual(snapshot.accountsWithNewMail, 2)
        XCTAssertEqual(snapshot.totalAccounts, 2)
        XCTAssertFalse(snapshot.syncEnabled)
        XCTAssertEqual(
            snapshot.perAccount.map(\.email),
            ["a@example.com", "b@example.com"]
        )
        XCTAssertEqual(snapshot.perAccount.map(\.unreadCount), [2, 1])
    }

    @MainActor
    func testSnapshotReportsZeroWhenNoNewMailArrived() {
        let account = account(email: "a@example.com")
        let store = MailStore()
        store.setFolders([MailFolder(name: "INBOX", role: .inbox)], for: account.id)
        store.messages = []

        store.publishWidgetSnapshot(accounts: [account])

        let snapshot = WidgetSharedStore.loadSnapshot()
        XCTAssertEqual(snapshot.unreadCount, 0)
        XCTAssertEqual(snapshot.accountsWithNewMail, 0)
        XCTAssertEqual(snapshot.totalAccounts, 1)
        XCTAssertTrue(snapshot.perAccount.isEmpty)
    }

    // MARK: – Helfer

    private func account(email: String, isActive: Bool = true) -> EmailAccount {
        EmailAccount(
            displayName: email,
            email: email,
            imapHost: "imap.example.com",
            imapPort: 993,
            smtpHost: "smtp.example.com",
            smtpPort: 465,
            username: email,
            isActive: isActive
        )
    }

    private func message(id: String, account: UUID, folder: String) -> EmailMessage {
        EmailMessage(
            id: id,
            uid: 1,
            accountID: account,
            from: EmailAddress(name: nil, address: "sender@example.com"),
            to: [],
            subject: "Betreff",
            date: Date(),
            body: "Text",
            folder: folder
        )
    }
}
