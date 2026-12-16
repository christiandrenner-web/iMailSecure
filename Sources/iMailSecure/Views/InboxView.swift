// InboxView.swift
import SwiftUI

struct InboxView: View {
    @EnvironmentObject var mailStore: MailStore
    @EnvironmentObject var accountStore: AccountStore
    @EnvironmentObject var subscription: SubscriptionManager
    @StateObject private var vm = InboxViewModel()
    @State private var showFolders = false

    var body: some View {
        NavigationStack {
            List {
                let displayed = vm.filteredMessages(from: mailStore)
                ForEach(displayed.indices, id: \.self) { index in
                    let message = displayed[index]
                    NavigationLink {
                        MessageDetailView(messages: displayed, currentIndex: index)
                    } label: {
                        MessageRowView(message: message)
                    }
                    .swipeActions(edge: .leading) {
                        Button {
                            mailStore.markAsRead(message)
                        } label: {
                            Label("Gelesen", systemImage: "envelope.open")
                        }
                        .tint(.blue)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            mailStore.delete(message)
                        } label: {
                            Label("Löschen", systemImage: "trash")
                        }
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle(vm.title(for: mailStore))
            .searchable(text: $vm.searchText, prompt: "E-Mails durchsuchen")
            .refreshable {
                await mailStore.refreshCurrentSelection()
            }
            .toolbar {
                ToolbarItem(placement: .platformTopBarLeading) {
                    Button {
                        showFolders = true
                    } label: {
                        Label("Ordner", systemImage: "folder")
                    }
                    .accessibilityIdentifier("inbox.folders")
                }
                ToolbarItem(placement: .principal) {
                    Menu {
                        Button {
                            mailStore.selection = .unifiedInbox
                        } label: {
                            Label("Gemeinsamer Posteingang", systemImage: "tray.2.fill")
                        }
                        if !accountStore.accounts.isEmpty {
                            Divider()
                            ForEach(accountStore.accounts) { account in
                                Button {
                                    mailStore.selectInbox(for: account.id)
                                } label: {
                                    Label("Posteingang: \(account.email)", systemImage: "tray.fill")
                                }
                            }
                            Divider()
                            Button {
                                mailStore.selection = .unifiedFolder(.sent)
                            } label: {
                                Label("Alle Gesendet", systemImage: "paperplane.fill")
                            }
                            Button {
                                mailStore.selection = .unifiedFolder(.drafts)
                            } label: {
                                Label("Alle Entwürfe", systemImage: "doc.text.fill")
                            }
                            Button {
                                mailStore.selectOutbox()
                            } label: {
                                Label("Postausgang (alle)", systemImage: "tray.and.arrow.up.fill")
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(vm.title(for: mailStore))
                                .font(.subheadline.weight(.semibold))
                            Image(systemName: "chevron.down")
                                .font(.caption2)
                        }
                    }
                    .accessibilityIdentifier("inbox.selection")
                }
                ToolbarItem(placement: .platformTopBarTrailing) {
                    refreshButton
                }
            }
            .overlay {
                if vm.filteredMessages(from: mailStore).isEmpty && !mailStore.isSyncing {
                    emptyStateView
                }
                if mailStore.isSyncing {
                    ProgressView("Synchronisiere…")
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .safeAreaInset(edge: .top) {
                if let error = mailStore.lastSyncError, !error.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                            Spacer()
                            Button {
                                mailStore.lastSyncError = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Fehlermeldung schließen")
                        }
                        HStack(spacing: 12) {
                            Text("Tipp: Konto öffnen und Server/Passwort prüfen.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Einstellungen") {
                                NotificationCenter.default.post(name: .openSettingsTab, object: nil)
                            }
                            .font(.caption2.bold())
                        }
                    }
                    .padding(10)
                    .background(.thinMaterial)
                }
            }
            .sheet(isPresented: $showFolders) {
                FolderListView()
            }
        }
        .task(id: mailStore.selection) {
            if !subscription.isPro {
                mailStore.fallBackToFreeSelection()
            }
            if SyncScheduleStore.schedule == .onDemand {
                // On Demand: nur beim ersten Start einmal laden, wenn noch nichts da ist
                // (leerer Cache + kein Fehler). Danach nur per Pull-to-Refresh.
                if !mailStore.hasCompletedInitialLoad && mailStore.messages.isEmpty && mailStore.lastSyncError == nil {
                    await mailStore.refreshCurrentSelection()
                }
            } else {
                await mailStore.autoSyncIfDue()
            }
        }
        .onChange(of: subscription.isPro) { _, isPro in
            if !isPro {
                mailStore.fallBackToFreeSelection()
            }
        }
    }

    private var refreshButton: some View {
        Button {
            Task { await mailStore.refreshCurrentSelection() }
        } label: {
            Image(systemName: "arrow.clockwise")
        }
    }

    private var emptyStateView: some View {
        ContentUnavailableView(
            "Keine E-Mails",
            systemImage: "tray",
            description: Text(
                vm.searchText.isEmpty
                    ? String(localized: "inbox.empty.folder",
                             defaultValue: "In diesem Ordner liegen keine E-Mails.")
                    : String(
                        format: String(localized: "inbox.empty.search",
                                       defaultValue: "Keine Treffer für „%@“."),
                        vm.searchText
                      )
            )
        )
    }
}
