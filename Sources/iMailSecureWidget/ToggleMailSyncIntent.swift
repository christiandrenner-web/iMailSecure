// ToggleMailSyncIntent.swift
// Interaktives Widget: schaltet den Mailsync ein/aus, ohne die App zu öffnen.
import AppIntents
import Foundation

struct ToggleMailSyncIntent: AppIntent {
    static var title: LocalizedStringResource = "Mailsync umschalten"
    static var description = IntentDescription(
        "Pausiert oder aktiviert den IMAP-Abruf von iMail Secure."
    )

    func perform() async throws -> some IntentResult {
        WidgetSharedStore.setSyncEnabled(!WidgetSharedStore.syncEnabled)
        return .result()
    }
}
