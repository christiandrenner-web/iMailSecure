// iMailSecureApp.swift
// iMail Secure – Datenschutzfreundlicher E-Mail-Client für iOS 18+
// Lizenz: PolyForm Noncommercial 1.0.0 (source-available, nicht kommerziell)

import SwiftUI

@main
struct iMailSecureApp: App {
    @StateObject private var accountStore = AccountStore()
    @StateObject private var mailStore   = MailStore(cache: .shared)
    @StateObject private var subscription = SubscriptionManager()

    /// Sichtschutz: true wenn App in den Hintergrund wechselt
    /// → verhindert dass Mail-Inhalte im App-Umschalter sichtbar sind
    @State private var isObscured = false

    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppConstants.UserDefaultsKeys.syncSchedule) private var syncScheduleRaw = SyncSchedule.onDemand.rawValue

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(accountStore)
                .environmentObject(mailStore)
                .environmentObject(subscription)
                .task {
                    mailStore.loadAccounts(from: accountStore)
                    mailStore.publishWidgetSnapshot(accounts: accountStore.accounts)
                    // Kein Auto-Sync beim Start: Standard ist On Demand.
                    await mailStore.autoSyncIfDue()
                }
                // Konto hinzugefügt/entfernt/deaktiviert → Sync-Engines
                // nachziehen. Ohne das wirkt ein neues Konto erst nach
                // einem App-Neustart.
                .onReceive(accountStore.$accounts) { accounts in
                    mailStore.loadAccounts(from: accountStore)
                    mailStore.publishWidgetSnapshot(accounts: accounts)
                }
                // Jede Nachrichtenänderung (Sync, Gelesen, Löschen) aktualisiert
                // den Zahlen-Snapshot des Widgets.
                .onReceive(mailStore.$messages) { _ in
                    mailStore.publishWidgetSnapshot(accounts: accountStore.accounts)
                }
                // Widget-Schalter kann auch im laufenden App-Prozess umgestellt werden.
                .onReceive(NotificationCenter.default.publisher(
                    for: WidgetSharedStore.syncChangedNotification
                )) { _ in
                    mailStore.publishWidgetSnapshot(accounts: accountStore.accounts)
                }
                // Optionaler Auto-Sync-Timer (nur wenn in Einstellungen aktiviert).
                .task(id: syncScheduleRaw) {
                    let schedule = SyncSchedule(rawValue: syncScheduleRaw) ?? .onDemand
                    guard schedule != .onDemand else { return }
                    // Minütlicher Tick: deckt Intervalle und feste Uhrzeiten ab.
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
                        await mailStore.autoSyncIfDue()
                    }
                }
                // Sichtschutz-Overlay
                .overlay(privacyOverlay)
                // Szene wechselt (Hintergrund, inaktiv, aktiv) → Inhalt
                // verbergen bzw. wieder zeigen. scenePhase gibt es auf iOS
                // und macOS gleichermaßen.
                .onChange(of: scenePhase) { _, newPhase in
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isObscured = newPhase != .active
                    }
                    if newPhase == .active {
                        mailStore.publishWidgetSnapshot(accounts: accountStore.accounts)
                        Task { await mailStore.autoSyncIfDue() }
                    }
                }
        }
    }

    // MARK: – Privacy Overlay

    @ViewBuilder
    private var privacyOverlay: some View {
        if isObscured {
            ZStack {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()

                VStack(spacing: 16) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(.secondary)
                    Text("iMail Secure")
                        .font(.title2.bold())
                        .foregroundStyle(.secondary)
                }
            }
            .transition(.opacity)
        }
    }
}
