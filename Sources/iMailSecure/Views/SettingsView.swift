// SettingsView.swift
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var accountStore: AccountStore
    @EnvironmentObject var subscription: SubscriptionManager
    @State private var showAddAccount = false
    @State private var showPaywall = false
    @State private var showRevokeAllConfirmation = false
    @AppStorage(AppConstants.UserDefaultsKeys.defaultRequestMDN) private var defaultRequestMDN = false
    @AppStorage(AppConstants.UserDefaultsKeys.syncSchedule) private var syncScheduleRaw = SyncSchedule.onDemand.rawValue
    @ObservedObject private var remotePolicy = RemoteContentPolicy.shared
    @State private var fixedHourMorning = 8
    @State private var fixedHourNoon = 12
    @State private var fixedHourEvening = 18

    private var canAddAccount: Bool {
        #if DEBUG
        // Entwickler-Tests: Kontoanlage nicht durch StoreKit-Limit blockieren.
        return true
        #else
        return subscription.canAddAccount(currentCount: accountStore.accounts.count)
        #endif
    }

    var body: some View {
        NavigationStack {
            Form {
                // Konten
                Section("E-Mail-Konten") {
                    ForEach(accountStore.accounts) { account in
                        NavigationLink {
                            AccountDetailView(account: account)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(account.displayName).font(.body)
                                    if account.authMethod == .googleOAuth {
                                        Image(systemName: "g.circle")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .accessibilityLabel("Google-Anmeldung")
                                    }
                                }
                                Text(account.email).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button {
                        if canAddAccount {
                            showAddAccount = true
                        } else {
                            showPaywall = true
                        }
                    } label: {
                        Label(
                            canAddAccount
                                ? String(localized: "account.add", defaultValue: "Konto hinzufügen")
                                : String(localized: "account.add.pro", defaultValue: "Weiteres Konto (Pro)"),
                            systemImage: canAddAccount ? "plus.circle.fill" : "lock.circle.fill"
                        )
                    }
                }

                // Abo
                Section {
                    if subscription.isPro {
                        Label("Pro aktiv", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    } else {
                        Button {
                            showPaywall = true
                        } label: {
                            Label("iMail Secure Pro", systemImage: "lock.shield.fill")
                        }
                    }
                    Button("Käufe wiederherstellen") {
                        Task { await subscription.restore() }
                    }
                    .font(.callout)
                } header: {
                    Text("Abo")
                } footer: {
                    Text(subscription.isPro
                         ? String(localized: "settings.pro.activeFooter",
                                  defaultValue: "Alle Pro-Funktionen sind freigeschaltet. Kündigung jederzeit in den App-Store-Einstellungen.")
                         : String(localized: "settings.free.footer",
                                  defaultValue: "Die kostenlose Version unterstützt ein Konto. Alle Datenschutzfunktionen sind darin enthalten."))
                }

                // Datenschutz
                Section {
                    Label("Mails werden als Text angezeigt", systemImage: "doc.plaintext")
                    Label("HTML nur auf Knopfdruck", systemImage: "chevron.left.forwardslash.chevron.right")
                    Label("Externe Inhalte blockiert", systemImage: "shield.lefthalf.filled")
                    Label("Links nur nach Bestätigung", systemImage: "hand.raised.fill")
                } header: {
                    Text("Datenschutz")
                } footer: {
                    Text("iMail Secure überträgt keine Daten an Dritte und enthält kein Tracking. Externe Bilder und Stylesheets werden blockiert, bis du sie für eine Mail oder einen Absender ausdrücklich freigibst.")
                }

                // OpenPGP
                Section {
                    NavigationLink {
                        PGPKeysView()
                    } label: {
                        Label("Öffentliche Schlüssel", systemImage: "key.horizontal.fill")
                    }
                    NavigationLink {
                        PGPPrivateKeysView()
                    } label: {
                        Label("Private Schlüssel", systemImage: "key.fill")
                    }
                } header: {
                    Text("OpenPGP")
                } footer: {
                    Text("Schlüssel werden nur auf diesem Gerät gespeichert. Es gibt keine automatische Keyserver-Abfrage.")
                }

                // D2 Stufe 3 – Freigaben widerrufen
                Section {
                    if remotePolicy.sortedTrustedSenders.isEmpty {
                        Text("Keine Absender freigegeben.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(remotePolicy.sortedTrustedSenders, id: \.self) { sender in
                            HStack {
                                Image(systemName: "photo")
                                    .foregroundStyle(.orange)
                                Text(sender)
                                    .font(.subheadline)
                            }
                        }
                        .onDelete { indexSet in
                            for index in indexSet {
                                remotePolicy.revoke(sender: remotePolicy.sortedTrustedSenders[index])
                            }
                        }

                        Button(role: .destructive) {
                            showRevokeAllConfirmation = true
                        } label: {
                            Label("Alle Freigaben widerrufen", systemImage: "shield.slash")
                        }
                    }
                } header: {
                    Text("Externe Inhalte")
                } footer: {
                    Text("Absender, für die Bilder und Stylesheets dauerhaft geladen werden. Wische einen Eintrag nach links, um die Freigabe zu widerrufen.")
                }

                // Nachrichtenoptionen
                Section("Nachrichtenoptionen") {
                    Toggle("Mailsync", isOn: Binding(
                        get: { WidgetSharedStore.syncEnabled },
                        set: { WidgetSharedStore.setSyncEnabled($0) }
                    ))
                    Text("Hauptschalter für den IMAP-Abruf; auch direkt im Widget umschaltbar. Bei „Aus“ wird nicht mit dem Server verbunden.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle("Lesebestätigung standardmäßig anfordern", isOn: $defaultRequestMDN)

                    Picker("Nachrichten automatisch laden", selection: $syncScheduleRaw) {
                        ForEach(SyncSchedule.allCases) { option in
                            Text(option.title).tag(option.rawValue)
                        }
                    }

                    if syncScheduleRaw == SyncSchedule.fixedTimes.rawValue {
                        Stepper("Morgens: \(fixedHourMorning):00", value: $fixedHourMorning, in: 0...23)
                        Stepper("Mittags: \(fixedHourNoon):00", value: $fixedHourNoon, in: 0...23)
                        Stepper("Abends: \(fixedHourEvening):00", value: $fixedHourEvening, in: 0...23)
                        Text("Die App prüft zu diesen Uhrzeiten (nur solange sie geöffnet oder im Vordergrund aktiv ist).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                #if DEBUG
                Section {
                    Picker("Stufe", selection: Binding(
                        get: { subscription.debugTierOverride ?? .free },
                        set: { subscription.setDebugTier($0) }
                    )) {
                        Text("Free erzwingen").tag(Tier.free)
                        Text("Pro erzwingen").tag(Tier.pro)
                        Text("Lifetime erzwingen").tag(Tier.lifetime)
                    }
                    Button("Debug-Override zurücksetzen") {
                        subscription.setDebugTier(nil)
                    }
                } header: {
                    Text("Entwickler")
                } footer: {
                    Text("Nur Debug-Build: schaltet Pro-Funktionen lokal frei, damit du mehrere Konten/Ordner auf dem Gerät testen kannst.")
                }
                #endif

                // Info
                Section("Über iMail Secure") {
                    LabeledContent("Version", value: AppConstants.appVersion)
                    LabeledContent("Lizenz", value: "PolyForm Noncommercial 1.0.0")
                    Text("Quellcode einsehbar, keine kommerzielle Nutzung durch Dritte.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let source = URL(string: AppConstants.sourceCodeURL) {
                        Link("Quellcode", destination: source)
                    }
                    if let privacy = URL(string: AppConstants.privacyPolicyURL) {
                        Link("Datenschutzerklärung", destination: privacy)
                    }
                }
            }
            .navigationTitle("Einstellungen")
            .onAppear {
                let hours = SyncScheduleStore.fixedHours
                fixedHourMorning = hours.indices.contains(0) ? hours[0] : 8
                fixedHourNoon = hours.indices.contains(1) ? hours[1] : 12
                fixedHourEvening = hours.indices.contains(2) ? hours[2] : 18
            }
            .onChange(of: fixedHourMorning) { _, _ in saveFixedHours() }
            .onChange(of: fixedHourNoon) { _, _ in saveFixedHours() }
            .onChange(of: fixedHourEvening) { _, _ in saveFixedHours() }
            .sheet(isPresented: $showAddAccount) {
                AccountSetupView()
            }
            .sheet(isPresented: $showPaywall) {
                PaywallView()
            }
            .confirmationDialog(
                "Alle Freigaben widerrufen?",
                isPresented: $showRevokeAllConfirmation,
                titleVisibility: .visible
            ) {
                Button("Alle widerrufen", role: .destructive) {
                    remotePolicy.revokeAll()
                }
                Button("Abbrechen", role: .cancel) { }
            } message: {
                Text("Externe Bilder und Stylesheets werden danach wieder für alle Absender blockiert.")
            }
        }
    }

    private func accountRow(_ account: EmailAccount) -> some View {
        HStack {
            Image(systemName: "envelope.circle.fill")
                .foregroundStyle(.blue)
                .font(.title2)
            VStack(alignment: .leading) {
                Text(account.displayName).font(.subheadline.bold())
                Text(account.email).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func saveFixedHours() {
        SyncScheduleStore.fixedHours = [fixedHourMorning, fixedHourNoon, fixedHourEvening]
    }
}
