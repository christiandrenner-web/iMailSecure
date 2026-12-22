// InboxView.swift
import SwiftUI

struct InboxView: View {
    @EnvironmentObject var mailStore: MailStore
    @EnvironmentObject var accountStore: AccountStore
    @EnvironmentObject var subscription: SubscriptionManager
    @StateObject private var vm = InboxViewModel()
    @State private var showFolders = false
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var forwardCompose: ForwardCompose?

    var body: some View {
        NavigationStack {
            let displayed = vm.filteredMessages(from: mailStore)
            List(selection: $selectedIDs) {
                ForEach(displayed, id: \.listID) { message in
                    row(for: message, in: displayed)
                        .tag(message.listID)
                }
            }
            .listStyle(.plain)
            .environment(\.editMode, .constant(isSelecting ? .active : .inactive))
            .navigationTitle(isSelecting ? selectionTitle : vm.title(for: mailStore))
            .searchable(text: $vm.searchText, prompt: "E-Mails durchsuchen")
            .refreshable {
                await mailStore.refreshCurrentSelection()
            }
            .toolbar {
                ToolbarItem(placement: .platformTopBarLeading) {
                    if isSelecting {
                        Button(selectedIDs.count == displayed.count && !displayed.isEmpty ? "Keine" : "Alle") {
                            if selectedIDs.count == displayed.count {
                                selectedIDs.removeAll()
                            } else {
                                selectedIDs = Set(displayed.map(\.listID))
                            }
                        }
                        .accessibilityIdentifier("inbox.selectAll")
                    } else {
                        Button {
                            showFolders = true
                        } label: {
                            Label("Ordner", systemImage: "folder")
                        }
                        .accessibilityIdentifier("inbox.folders")
                    }
                }
                ToolbarItem(placement: .principal) {
                    if !isSelecting {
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
                }
                ToolbarItemGroup(placement: .platformTopBarTrailing) {
                    if isSelecting {
                        Button("Fertig") { endSelection() }
                            .fontWeight(.semibold)
                    } else {
                        Button {
                            isSelecting = true
                        } label: {
                            Label("Auswählen", systemImage: "checkmark.circle")
                        }
                        .disabled(displayed.isEmpty)
                        .accessibilityIdentifier("inbox.select")
                        refreshButton
                    }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    if isSelecting {
                        let selected = selectedMessages(from: displayed)
                        let role = currentRole

                        Button {
                            let allFlagged = !selected.isEmpty && selected.allSatisfy(\.isFlagged)
                            mailStore.setFlagged(!allFlagged, for: selected)
                        } label: {
                            Label("Markieren", systemImage: "flag")
                        }
                        .disabled(selected.isEmpty)

                        Menu {
                            moveMenu(for: selected)
                        } label: {
                            Label("Verschieben", systemImage: "folder")
                        }
                        .disabled(selected.isEmpty)

                        Spacer()

                        Menu {
                            Button {
                                let allRead = !selected.isEmpty && selected.allSatisfy(\.isRead)
                                if allRead { mailStore.markAsUnread(selected) } else { mailStore.markAsRead(selected) }
                            } label: {
                                Label("Gelesen/Ungelesen", systemImage: "envelope.badge")
                            }

                            Button {
                                prepareForward(selected: selected)
                            } label: {
                                Label("Weiterleiten", systemImage: "arrowshape.turn.up.right")
                            }
                            .disabled(selected.count != 1)

                            if role == .trash {
                                Button {
                                    restore(selected)
                                } label: {
                                    Label("Wiederherstellen", systemImage: "arrow.uturn.backward")
                                }
                            }

                            if canResend(role: role) {
                                Button {
                                    resend(selected: selected)
                                } label: {
                                    Label(resendLabel(for: role), systemImage: "paperplane")
                                }
                                .disabled(selected.count != 1)
                            }
                        } label: {
                            Label("Mehr", systemImage: "ellipsis.circle")
                        }
                        .disabled(selected.isEmpty)

                        Spacer()

                        Button(role: .destructive) {
                            if role == .trash {
                                mailStore.permanentlyDelete(selected)
                            } else {
                                mailStore.delete(selected)
                            }
                            endSelection()
                        } label: {
                            Label(role == .trash ? "Endgültig löschen" : "Löschen", systemImage: "trash")
                        }
                        .disabled(selected.isEmpty)
                    }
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
            .sheet(item: $forwardCompose) { item in
                ComposeView(viewModel: item.makeViewModel())
            }
        }
        .onChange(of: mailStore.selection) { _, _ in
            endSelection()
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

    @ViewBuilder
    private func row(for message: EmailMessage, in displayed: [EmailMessage]) -> some View {
        if isSelecting {
            MessageRowView(message: message)
                .contentShape(Rectangle())
        } else {
            NavigationLink {
                MessageDetailView(messages: displayed, currentIndex: displayed.firstIndex(where: { $0.listID == message.listID }) ?? 0)
            } label: {
                MessageRowView(message: message)
            }
            .swipeActions(edge: .leading) {
                Button {
                    if message.isRead { mailStore.markAsUnread(message) } else { mailStore.markAsRead(message) }
                } label: {
                    Label(message.isRead ? "Ungelesen" : "Gelesen",
                          systemImage: message.isRead ? "envelope.badge" : "envelope.open")
                }
                .tint(.blue)
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) {
                    if currentRole == .trash { mailStore.permanentlyDelete(message) } else { mailStore.delete(message) }
                } label: {
                    Label(currentRole == .trash ? "Endgültig löschen" : "Löschen", systemImage: "trash")
                }
            }
            .contextMenu {
                Button {
                    mailStore.toggleFlag(message)
                } label: {
                    Label(message.isFlagged ? "Markierung entfernen" : "Markieren",
                          systemImage: message.isFlagged ? "flag.slash" : "flag")
                }

                Button {
                    if message.isRead { mailStore.markAsUnread(message) } else { mailStore.markAsRead(message) }
                } label: {
                    Label(message.isRead ? "Als ungelesen" : "Als gelesen",
                          systemImage: message.isRead ? "envelope.badge" : "envelope.open")
                }

                Menu {
                    moveMenu(for: [message])
                } label: {
                    Label("Verschieben", systemImage: "folder")
                }

                Button {
                    prepareForward(selected: [message])
                } label: {
                    Label("Weiterleiten", systemImage: "arrowshape.turn.up.right")
                }

                if currentRole == .trash {
                    Button {
                        mailStore.restoreFromTrash(message)
                    } label: {
                        Label("Wiederherstellen", systemImage: "arrow.uturn.backward")
                    }
                }

                if canResend(role: currentRole) {
                    Button {
                        resend(selected: [message])
                    } label: {
                        Label(resendLabel(for: currentRole), systemImage: "paperplane")
                    }
                }

                Divider()

                Button(role: .destructive) {
                    if currentRole == .trash { mailStore.permanentlyDelete(message) } else { mailStore.delete(message) }
                } label: {
                    Label(currentRole == .trash ? "Endgültig löschen" : "Löschen", systemImage: "trash")
                }
            }
        }
    }

    private var selectionTitle: String {
        if selectedIDs.isEmpty {
            return String(localized: "inbox.selection.title", defaultValue: "Auswählen")
        }
        return String(format: String(localized: "inbox.selection.count", defaultValue: "%lld ausgewählt"), Int64(selectedIDs.count))
    }

    private func selectedMessages(from displayed: [EmailMessage]) -> [EmailMessage] {
        displayed.filter { selectedIDs.contains($0.listID) }
    }

    private func endSelection() {
        isSelecting = false
        selectedIDs.removeAll()
    }

    private func prepareForward(selected: [EmailMessage]) {
        guard let message = selected.first else { return }
        let account = accountStore.accounts.first(where: { $0.id == message.accountID }) ?? accountStore.accounts.first
        guard let account else { return }
        let vm = ComposeViewModel(account: account)
        vm.prepareForward(to: message)
        forwardCompose = ForwardCompose(account: account, draft: vm.draft)
        endSelection()
    }

    @ViewBuilder
    private func moveMenu(for selected: [EmailMessage]) -> some View {
        let accountIDs = Set(selected.map(\.accountID))
        if selected.isEmpty {
            Text("Keine Nachricht ausgewählt")
        } else if accountIDs.count != 1 {
            Text("Nur Nachrichten desselben Kontos gemeinsam verschieben")
        } else if let accountID = selected.first?.accountID {
            let folders = mailStore.folders(for: accountID)
            if folders.isEmpty {
                Text("Keine Ordner geladen")
            } else {
                ForEach(folders) { folder in
                    Button {
                        mailStore.move(selected, to: folder)
                        endSelection()
                    } label: {
                        Label(folder.displayName, systemImage: "folder")
                    }
                }
            }
        }
    }

    private var currentRole: MailFolderRole? {
        switch mailStore.selection {
        case .unifiedInbox:
            return .inbox
        case .unifiedFolder(let role):
            return role
        case .folder(_, let folder):
            return folder.role
        case .outbox:
            return nil
        case .none:
            return nil
        }
    }

    private var isOutboxSelection: Bool {
        if case .outbox = mailStore.selection { return true }
        return false
    }

    private func canResend(role: MailFolderRole?) -> Bool {
        role == .sent || role == .drafts || isOutboxSelection
    }

    private func resendLabel(for role: MailFolderRole?) -> String {
        if role == .drafts || isOutboxSelection {
            return String(localized: "inbox.action.editDraft", defaultValue: "Bearbeiten")
        }
        return String(localized: "inbox.action.resend", defaultValue: "Erneut senden")
    }

    private func restore(_ selected: [EmailMessage]) {
        for message in selected {
            mailStore.restoreFromTrash(message)
        }
        endSelection()
    }

    private func resend(selected: [EmailMessage]) {
        guard let message = selected.first else { return }
        let account = accountStore.accounts.first(where: { $0.id == message.accountID }) ?? accountStore.accounts.first
        guard let account else { return }
        let vm = ComposeViewModel(account: account)
        vm.draft = draft(from: message)
        forwardCompose = ForwardCompose(account: account, draft: vm.draft)
        endSelection()
    }

    private func draft(from message: EmailMessage) -> EmailDraft {
        var draft = EmailDraft()
        draft.toText = message.to.map(\.address).joined(separator: ", ")
        draft.ccText = message.cc.map(\.address).joined(separator: ", ")
        draft.bccText = message.bcc.map(\.address).joined(separator: ", ")
        draft.subject = message.subject
        draft.body = message.body
        draft.attachments = message.attachments
        return draft
    }
}

private struct ForwardCompose: Identifiable {
    let id = UUID()
    let account: EmailAccount
    let draft: EmailDraft

    @MainActor
    func makeViewModel() -> ComposeViewModel {
        let vm = ComposeViewModel(account: account)
        vm.draft = draft
        return vm
    }
}
