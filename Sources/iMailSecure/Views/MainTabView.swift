// MainTabView.swift
import SwiftUI

struct MainTabView: View {
    @EnvironmentObject var mailStore: MailStore
    @EnvironmentObject var accountStore: AccountStore
    @State private var composeAccount: EmailAccount?
    @State private var showAccountPicker = false
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            InboxView()
                .tabItem { Label("Posteingang", systemImage: "tray.fill") }
                .badge(mailStore.unreadInboxCount)
                .tag(0)

            SettingsView()
                .tabItem { Label("Einstellungen", systemImage: "gearshape.fill") }
                .tag(1)
        }
        // Nur im Posteingang: In den Einstellungen würde der Knopf Formulare
        // und Fußnoten überdecken.
        .overlay(alignment: .bottomTrailing) {
            if selectedTab == 0 {
                composeButton
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsTab)) { _ in
            selectedTab = 1
        }
    }

    private var composeButton: some View {
        Button {
            if accountStore.accounts.count > 1 {
                showAccountPicker = true
            } else if let account = accountStore.accounts.first {
                composeAccount = account
            }
        } label: {
            Image(systemName: "square.and.pencil")
                .font(.title2.bold())
                .foregroundStyle(.white)
                .padding(16)
                .background(Color.accentColor, in: Circle())
                .shadow(radius: 4, y: 2)
        }
        .padding(.trailing, 20)
        .padding(.bottom, 80)
        // Bei mehreren Konten zuerst fragen, von welchem gesendet wird.
        .confirmationDialog(
            "Von welchem Konto senden?",
            isPresented: $showAccountPicker,
            titleVisibility: .visible
        ) {
            ForEach(accountStore.accounts) { account in
                Button(account.email) { composeAccount = account }
            }
            Button("Abbrechen", role: .cancel) { }
        }
        .sheet(item: $composeAccount) { account in
            ComposeSheetView(account: account)
        }
    }
}

/// Wrapper, damit `onSent` zuverlässig vor dem Rendern des Compose-Sheets gesetzt ist.
private struct ComposeSheetView: View {
    @EnvironmentObject var mailStore: MailStore
    @StateObject private var vm: ComposeViewModel
    private let account: EmailAccount

    init(account: EmailAccount) {
        self.account = account
        _vm = StateObject(wrappedValue: ComposeViewModel(account: account))
    }

    var body: some View {
        ComposeView(viewModel: vm)
            .onAppear {
                vm.onSent = { draft in
                    mailStore.removeFromOutbox(id: draft.id)
                    mailStore.saveSentMessage(draft: draft, account: account)
                }
                vm.onSaveDraft = { draft in
                    mailStore.saveDraft(draft, account: account)
                }
            }
    }
}
