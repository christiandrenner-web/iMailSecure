// ComposeViewModelTests.swift
//
// Der Schalter „Lesebestätigung standardmäßig anfordern" muss beim Öffnen
// eines neuen Entwurfs wirken — und nach dem Senden erneut, nicht nur beim
// ersten Mal. Beides läuft über `ComposeViewModel.makeDraft(defaults:)`.

import XCTest
@testable import iMailSecure

final class ComposeViewModelTests: XCTestCase {

    private var defaults: UserDefaults!
    private let suiteName = "io.imailsecure.tests.compose"

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    @MainActor
    func testDraftPicksUpEnabledDefault() {
        defaults.set(true, forKey: AppConstants.UserDefaultsKeys.defaultRequestMDN)

        let vm = ComposeViewModel(account: account(), defaults: defaults)

        XCTAssertTrue(vm.draft.requestMDN)
    }

    @MainActor
    func testDraftDefaultsToOffWhenUnset() {
        let vm = ComposeViewModel(account: account(), defaults: defaults)

        XCTAssertFalse(vm.draft.requestMDN)
    }

    @MainActor
    func testDraftFollowsChangedSetting() {
        defaults.set(true, forKey: AppConstants.UserDefaultsKeys.defaultRequestMDN)
        let vm = ComposeViewModel(account: account(), defaults: defaults)
        XCTAssertTrue(vm.draft.requestMDN)

        // Einstellung ändern, dann neuen Entwurf erzeugen (z. B. nach dem Senden).
        defaults.set(false, forKey: AppConstants.UserDefaultsKeys.defaultRequestMDN)
        let next = ComposeViewModel.makeDraft(defaults: defaults)

        XCTAssertFalse(next.requestMDN)
        XCTAssertEqual(next.toText, "")
        XCTAssertEqual(next.subject, "")
    }

    @MainActor
    func testDraftDoesNotLeakUserInput() {
        defaults.set(true, forKey: AppConstants.UserDefaultsKeys.defaultRequestMDN)
        let vm = ComposeViewModel(account: account(), defaults: defaults)
        vm.draft.toText = "empfaenger@example.com"
        vm.draft.subject = "Betreff"

        let fresh = ComposeViewModel.makeDraft(defaults: defaults)

        XCTAssertTrue(fresh.requestMDN)
        XCTAssertTrue(fresh.toText.isEmpty)
        XCTAssertTrue(fresh.subject.isEmpty)
    }

    @MainActor
    func testReplyAllExcludesOwnAddressAndDuplicates() {
        let ownAccount = account()
        let vm = ComposeViewModel(account: ownAccount, defaults: defaults)
        let message = EmailMessage(
            id: "<replyall@example.org>",
            uid: 1,
            accountID: ownAccount.id,
            from: EmailAddress(address: "sender@example.org"),
            to: [
                EmailAddress(address: ownAccount.email),
                EmailAddress(address: "friend@example.org"),
                EmailAddress(address: "SENDER@example.org")
            ],
            cc: [EmailAddress(address: "cc@example.net")],
            subject: "Runde",
            date: Date(timeIntervalSince1970: 1_700_000_000),
            body: "Originaltext"
        )

        vm.prepareReplyAll(to: message)

        XCTAssertEqual(
            vm.draft.to.map(\.address),
            ["sender@example.org", "friend@example.org", "cc@example.net"]
        )
        XCTAssertEqual(vm.draft.subject, "Re: Runde")
        XCTAssertTrue(vm.draft.body.contains("Originaltext"))
    }

    @MainActor
    func testForwardKeepsBodyAndAttachmentsWithoutRecipients() {
        let ownAccount = account()
        let vm = ComposeViewModel(account: ownAccount, defaults: defaults)
        let attachment = EmailAttachment(
            filename: "info.pdf",
            mimeType: "application/pdf",
            data: Data("pdf".utf8)
        )
        let message = EmailMessage(
            id: "<forward@example.org>",
            uid: 2,
            accountID: ownAccount.id,
            from: EmailAddress(name: "Alice", address: "alice@example.org"),
            to: [EmailAddress(address: ownAccount.email)],
            cc: [],
            subject: "Doku",
            date: Date(timeIntervalSince1970: 1_700_000_000),
            body: "Bitte weiterleiten",
            attachments: [attachment]
        )

        vm.prepareForward(to: message)

        XCTAssertEqual(vm.draft.subject, "Fwd: Doku")
        XCTAssertTrue(vm.draft.toText.isEmpty)
        XCTAssertTrue(vm.draft.ccText.isEmpty)
        XCTAssertTrue(vm.draft.body.contains("Bitte weiterleiten"))
        XCTAssertEqual(vm.draft.attachments.count, 1)
        XCTAssertEqual(vm.draft.attachments.first?.filename, "info.pdf")
    }

    // MARK: – Helfer

    private func account() -> EmailAccount {
        EmailAccount(
            displayName: "Test",
            email: "test@example.com",
            imapHost: "imap.example.com",
            imapPort: 993,
            smtpHost: "smtp.example.com",
            smtpPort: 465,
            username: "test@example.com"
        )
    }
}
