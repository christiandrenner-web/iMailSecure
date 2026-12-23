// AccountSetupView.swift
// iOS 26 – Konto anlegen mit Passwort-Dialog und Keychain-Speicherung

import SwiftUI

struct AccountSetupView: View {
    @EnvironmentObject var accountStore: AccountStore
    @EnvironmentObject var mailStore: MailStore
    @EnvironmentObject var subscription: SubscriptionManager
    @Environment(\.dismiss) private var dismiss

    @State private var displayName  = ""
    @State private var email        = ""
    @State private var password     = ""
    @State private var imapHost     = ""
    @State private var imapPort     = "993"
    @State private var imapSecurity: ConnectionSecurity = .implicit
    @State private var smtpHost     = ""
    @State private var smtpPort     = "587"
    @State private var smtpSecurity: ConnectionSecurity = .startTLS
    @State private var errorMessage: String?
    @State private var successMessage: String?
    @State private var isSaving     = false
    @State private var showPassword = false
    @State private var isGoogleSigningIn = false
    @FocusState private var focusedField: Field?

    enum Field { case displayName, email, password, imapHost, smtpHost }

    // Bekannte Anbieter
    private let providers: [(String, String, String, String, String)] = [
        ("web.de",    "imap.web.de",              "993", "smtp.web.de",              "587"),
        ("GMX",       "imap.gmx.net",             "993", "mail.gmx.net",             "587"),
        ("Gmail",     "imap.gmail.com",            "993", "smtp.gmail.com",           "587"),
        ("iCloud",    "imap.mail.me.com",          "993", "smtp.mail.me.com",         "587"),
        ("Outlook",   "imap-mail.outlook.com",     "993", "smtp-mail.outlook.com",    "587"),
        ("T-Online",  "secureimap.t-online.de",    "993", "securesmtp.t-online.de",   "465"),
    ]

    var body: some View {
        NavigationStack {
            Form {
                // Google-Anmeldung (OAuth, ohne App-Passwort)
                Section {
                    Button {
                        signInWithGoogle()
                    } label: {
                        HStack {
                            Label("Mit Google anmelden", systemImage: "person.crop.circle.badge.checkmark")
                            Spacer()
                            if isGoogleSigningIn {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(isGoogleSigningIn || isSaving)

                    Text("Öffnet den Google-Anmelde-Dialog im System-Browser. iMail Secure erhält nur einen Mail-Zugang (IMAP/SMTP) und speichert den Token lokal im iOS-Schlüsselbund. Kein Google-SDK, kein eigener Server. Für mehrere Gmail-Konten den Vorgang je Konto wiederholen.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Google Mail")
                }

                // Anbieter-Schnellauswahl
                Section("Anbieter") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(providers, id: \.0) { p in
                                Button(p.0) { applyProvider(p) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .tint(imapHost == p.1 ? .accentColor : .secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                // Benutzerdaten
                Section("Benutzerdaten") {
                    TextField("Anzeigename", text: $displayName)
                        .focused($focusedField, equals: .displayName)
                        .accessibilityIdentifier("account.displayName")
                        .submitLabel(.next)
                        .onSubmit { focusedField = .email }

                    TextField("E-Mail-Adresse", text: $email)
                        .focused($focusedField, equals: .email)
                        .accessibilityIdentifier("account.email")
                        .platformKeyboardType(.emailAddress)
                        .autocorrectionDisabled()
                        .platformNoAutocapitalization()
                        .submitLabel(.next)
                        .onSubmit { focusedField = .password }
                }

                // Passwort – eigener Bereich mit Keychain-Hinweis
                Section {
                    HStack {
                        Group {
                            if showPassword {
                                TextField("Passwort", text: $password)
                            } else {
                                SecureField("Passwort", text: $password)
                            }
                        }
                        .focused($focusedField, equals: .password)
                        .accessibilityIdentifier("account.password")
                        .autocorrectionDisabled()
                        .platformNoAutocapitalization()
                        .submitLabel(.next)
                        .onSubmit { focusedField = .imapHost }

                        Button {
                            showPassword.toggle()
                        } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Passwort")
                } footer: {
                    Label("Wird verschlüsselt im iOS-Schlüsselbund gespeichert.", systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // IMAP
                Section("IMAP (Empfang)") {
                    TextField("Server (z.B. imap.web.de)", text: $imapHost)
                        .focused($focusedField, equals: .imapHost)
                        .autocorrectionDisabled()
                        .platformNoAutocapitalization()
                        .submitLabel(.next)
                        .onSubmit { focusedField = .smtpHost }
                    HStack {
                        Text("Port")
                        Spacer()
                        TextField("993", text: $imapPort)
                            .multilineTextAlignment(.trailing)
                            .platformKeyboardType(.numberPad)
                            .frame(width: 80)
                    }
                    Picker("Sicherheit", selection: $imapSecurity) {
                        ForEach(ConnectionSecurity.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                }

                // SMTP
                Section("SMTP (Versand)") {
                    TextField("Server (z.B. smtp.web.de)", text: $smtpHost)
                        .focused($focusedField, equals: .smtpHost)
                        .autocorrectionDisabled()
                        .platformNoAutocapitalization()
                    HStack {
                        Text("Port")
                        Spacer()
                        TextField("587", text: $smtpPort)
                            .multilineTextAlignment(.trailing)
                            .platformKeyboardType(.numberPad)
                            .frame(width: 80)
                    }
                    Picker("Sicherheit", selection: $smtpSecurity) {
                        ForEach(ConnectionSecurity.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                }

                // Feedback
                if let error = errorMessage {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
                if let success = successMessage {
                    Section {
                        Label(success, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }

                Section {
                    Text("Gmail: am einfachsten oben über \"Mit Google anmelden\". Alternativ (ohne Google-Login) nur mit App-Passwort bei aktiviertem 2‑Faktor und IMAP. iCloud benötigt ein app-spezifisches Passwort.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Konto hinzufügen")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        saveAccount()
                    } label: {
                        if isSaving {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Speichern")
                        }
                    }
                    .disabled(isSaving || !isValid)
                    .accessibilityIdentifier("account.save")
                }
            }
            .onAppear {
                // Cursor direkt ins erste Feld
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    focusedField = .displayName
                }
            }
        }
    }

    private var isValid: Bool {
        !displayName.isEmpty && email.contains("@") && !password.isEmpty &&
        !imapHost.isEmpty && !smtpHost.isEmpty
    }

    private func applyProvider(_ p: (String, String, String, String, String)) {
        imapHost = p.1; imapPort = p.2; smtpHost = p.3; smtpPort = p.4
    }

    private func signInWithGoogle() {
        #if DEBUG
        let canAdd = true
        #else
        let canAdd = subscription.canAddAccount(currentCount: accountStore.accounts.count)
        #endif
        guard canAdd else {
            errorMessage = String(
                localized: "account.error.limit",
                defaultValue: "Die kostenlose Version unterstützt ein Konto. iMail Secure Pro hebt die Beschränkung auf."
            )
            return
        }
        isGoogleSigningIn = true
        errorMessage = nil
        successMessage = nil
        Task { @MainActor in
            do {
                let signedIn = try await GoogleOAuthManager.shared.signIn()
                let account = EmailAccount.gmail(
                    displayName: signedIn.displayName,
                    email: signedIn.email
                )
                if accountStore.accounts.contains(where: { $0.email.caseInsensitiveCompare(account.email) == .orderedSame }) {
                    GoogleOAuthManager.shared.signOut(accountID: account.id)
                    errorMessage = String(
                        format: String(localized: "account.error.exists",
                                       defaultValue: "Das Konto %@ ist bereits vorhanden."),
                        signedIn.email
                    )
                    isGoogleSigningIn = false
                    return
                }
                try KeychainManager.shared.saveOAuthToken(signedIn.token, forAccount: account.id.uuidString)
                accountStore.add(account)
                successMessage = String(localized: "account.success.google",
                                       defaultValue: "Google-Konto verbunden ✓ Zugriff lokal im Schlüsselbund gespeichert.")
                mailStore.loadAccounts(from: accountStore)
                await mailStore.syncAll()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { dismiss() }
            } catch {
                errorMessage = error.localizedDescription
            }
            isGoogleSigningIn = false
        }
    }

    private func saveAccount() {
        // Zweite Sicherung: Die Einstellungen zeigen bei Erreichen des
        // Limits direkt die Paywall. Falls das Sheet trotzdem offen ist,
        // wird hier abgebrochen — kein Konto ohne Berechtigung.
        #if DEBUG
        let canAdd = true
        #else
        let canAdd = subscription.canAddAccount(currentCount: accountStore.accounts.count)
        #endif
        guard canAdd else {
            errorMessage = String(
                localized: "account.error.limit",
                defaultValue: "Die kostenlose Version unterstützt ein Konto. iMail Secure Pro hebt die Beschränkung auf."
            )
            return
        }

        isSaving      = true
        errorMessage  = nil
        successMessage = nil

        let account = EmailAccount(
            displayName: displayName,
            email: email,
            imapHost: imapHost,
            imapPort: Int(imapPort) ?? imapSecurity.defaultIMAPPort,
            imapSecurity: imapSecurity,
            smtpHost: smtpHost,
            smtpPort: Int(smtpPort) ?? smtpSecurity.defaultSMTPPort,
            smtpSecurity: smtpSecurity,
            username: email
        )

        do {
            // Passwort sicher im Keychain ablegen
            try account.savePassword(password)
            accountStore.add(account)
            successMessage = String(localized: "account.success.saved",
                                   defaultValue: "Konto gespeichert ✓ Passwort im Schlüsselbund.")
            // Neues Konto sofort abgleichen, damit Ordner und Posteingang
            // ohne manuelles Aktualisieren erscheinen.
            Task {
                mailStore.loadAccounts(from: accountStore)
                await mailStore.syncAll()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { dismiss() }
        } catch {
            errorMessage = String(
                format: String(localized: "account.error.keychain",
                               defaultValue: "Keychain-Fehler: %@"),
                error.localizedDescription
            )
        }
        isSaving = false
    }
}
