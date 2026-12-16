// ComposeView.swift
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import Contacts
import ContactsUI
#endif

struct ComposeView: View {
    @ObservedObject var viewModel: ComposeViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var showFilePicker  = false
    @State private var showImagePicker = false

    // Kontakte
    @State private var showContactConsent = false
    @State private var showContactScope = false
    @State private var showContactPicker = false
    @State private var contactConsentThisSession = false
    @State private var contactAccessMode: ContactAccessMode = .none
    @State private var pendingContactGrant: ContactGrant = .thisTime
    @State private var toSuggestions: [ContactSuggestion] = []
    @State private var ccSuggestions: [ContactSuggestion] = []
    @State private var bccSuggestions: [ContactSuggestion] = []
    @FocusState private var focusedRecipient: RecipientField?

    enum RecipientField { case to, cc, bcc }
    enum ContactGrant { case thisTime, always }
    enum ContactAccessMode { case none, limited([ContactSuggestion]), all }


    var body: some View {
        NavigationStack {
            Form {
                // Empfänger
                Section("Empfänger") {
                    TextField("An", text: $viewModel.draft.toText)
                        .platformKeyboardType(.emailAddress)
                        .autocorrectionDisabled()
                        .platformNoAutocapitalization()
                        .focused($focusedRecipient, equals: .to)
                        .onChange(of: viewModel.draft.toText) { _, v in updateSuggestions(for: .to, text: v) }
                    suggestionList(toSuggestions) { pick($0, for: .to) }

                    TextField("CC", text: $viewModel.draft.ccText)
                        .platformKeyboardType(.emailAddress)
                        .autocorrectionDisabled()
                        .platformNoAutocapitalization()
                        .focused($focusedRecipient, equals: .cc)
                        .onChange(of: viewModel.draft.ccText) { _, v in updateSuggestions(for: .cc, text: v) }
                    suggestionList(ccSuggestions) { pick($0, for: .cc) }

                    TextField("BCC", text: $viewModel.draft.bccText)
                        .platformKeyboardType(.emailAddress)
                        .autocorrectionDisabled()
                        .platformNoAutocapitalization()
                        .focused($focusedRecipient, equals: .bcc)
                        .onChange(of: viewModel.draft.bccText) { _, v in updateSuggestions(for: .bcc, text: v) }
                    suggestionList(bccSuggestions) { pick($0, for: .bcc) }

                    #if os(iOS)
                    Button {
                        requestContactsAccess()
                    } label: {
                        Label("Aus Kontakten auswählen", systemImage: "person.crop.circle.badge.plus")
                    }
                    .font(.caption)
                    #endif
                }

                // Betreff
                Section("Betreff") {
                    TextField("Betreff", text: $viewModel.draft.subject)
                }

                // Nachricht
                Section("Nachricht") {
                    TextEditor(text: $viewModel.draft.body)
                        .frame(minHeight: 160)
                }

                // Anhänge
                if !viewModel.draft.attachments.isEmpty {
                    Section("Anhänge (\(viewModel.draft.attachments.count))") {
                        ForEach(viewModel.draft.attachments) { att in
                            HStack {
                                Image(systemName: mimeIcon(att.mimeType))
                                    .foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(att.filename).font(.subheadline)
                                    Text(ByteCountFormatter.string(
                                        fromByteCount: Int64(att.size), countStyle: .file))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                        .onDelete { viewModel.draft.attachments.remove(atOffsets: $0) }
                    }
                }

                // Anhang hinzufügen
                Section {
                    Button {
                        showFilePicker = true
                    } label: {
                        Label("Datei anfügen", systemImage: "paperclip")
                    }
                    Button {
                        showImagePicker = true
                    } label: {
                        Label("Foto anfügen", systemImage: "photo")
                    }
                }

                // Bestätigungsoptionen
                Section {
                    Toggle(isOn: $viewModel.draft.requestMDN) {
                        Label("Lesebestätigung anfordern", systemImage: "envelope.open.badge.clock")
                    }
                    .tint(.blue)
                    Toggle(isOn: $viewModel.draft.requestReceipt) {
                        Label("Empfangsbestätigung anfordern", systemImage: "clock.badge.checkmark")
                    }
                    .tint(.green)
                } header: {
                    Text("Bestätigungen")
                } footer: {
                    Text("MDN (RFC 8098): Benachrichtigung wenn die Mail geöffnet wird.")
                }

                // OpenPGP – nur anbieten, wenn wirklich Schlüssel da sind
                Section {
                    if viewModel.canSign {
                        Toggle(isOn: $viewModel.draft.pgpSign) {
                            Label("Digital signieren", systemImage: "signature")
                        }
                        .tint(.blue)
                    } else {
                        Text("Für dieses Konto ist kein privater Schlüssel hinterlegt. Die Mail wird unsigniert versendet.")
                            .foregroundStyle(.secondary)
                    }

                    if viewModel.canEncrypt {
                        Toggle(isOn: $viewModel.draft.pgpEncrypt) {
                            Label("Verschlüsseln", systemImage: "lock")
                        }
                        .tint(.green)
                    } else if !viewModel.missingEncryptionKeys.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(viewModel.missingEncryptionKeys, id: \.self) { address in
                                Label(
                                    String(
                                        format: String(localized: "Für %@ ist kein öffentlicher Schlüssel hinterlegt. Die Nachricht kann nicht verschlüsselt werden."),
                                        address
                                    ),
                                    systemImage: "key.slash"
                                )
                                .font(.caption)
                                .foregroundStyle(.orange)
                            }
                        }
                    }

                    if viewModel.draft.pgpSign && viewModel.draft.pgpEncrypt {
                        Text("Signiert und verschlüsselt: Die Nachricht wird zuerst digital signiert und dann verschlüsselt.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("OpenPGP")
                } footer: {
                    Text("Die Signatur umfasst Text und Anhänge. Sie wird mit deinem privaten Schlüssel erstellt, der nur auf diesem Gerät liegt.")
                }

                // Fehler / Erfolg
                if let error = viewModel.errorMessage {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
                if let success = viewModel.successMessage {
                    Section {
                        Label(success, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
            }
            .navigationTitle("Neue E-Mail")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { viewModel.sendDraft() } label: {
                        if viewModel.isLoading {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Senden", systemImage: "paperplane.fill")
                        }
                    }
                    .disabled(viewModel.isLoading)
                }
                ToolbarItem(placement: .platformTopBarLeading) {
                    Button { viewModel.saveDraft() } label: {
                        Image(systemName: "square.and.arrow.down")
                    }
                }
            }
            .onChange(of: viewModel.isSent) { _, sent in
                if sent { dismiss() }
            }
            .onDisappear {
                ContactAccessManager.shared.resetSessionConsent()
            }
            .onChange(of: focusedRecipient) { _, field in
                guard field != nil else { return }
                let consent = ContactAccessManager.shared.consent
                if consent == .unknown {
                    pendingContactGrant = .thisTime
                    showContactConsent = true
                } else if consent == .always || consent == .thisTime {
                    ensureContactsLoaded()
                }
                // .denied: nicht erneut nerven; Button "Aus Kontakten" bleibt verfügbar.
            }
            .confirmationDialog("Kontakte verwenden?", isPresented: $showContactConsent, titleVisibility: .visible) {
                Button("Ja, diesmal") {
                    pendingContactGrant = .thisTime
                    showContactScope = true
                }
                Button("Ja, immer") {
                    pendingContactGrant = .always
                    showContactScope = true
                }
                Button("Nein", role: .cancel) {
                    ContactAccessManager.shared.deny()
                }
            } message: {
                Text("Darf iMail Secure dein Adressbuch zum Vorschlagen von E-Mail-Adressen durchsuchen?")
            }
            .confirmationDialog("Welche Kontakte?", isPresented: $showContactScope, titleVisibility: .visible) {
                Button("Alle Kontakte") {
                    applyContactScope(all: true)
                }
                Button("Nur bestimmte Kontakte") {
                    applyContactScope(all: false)
                }
                Button("Abbrechen", role: .cancel) { }
            } message: {
                Text("Du kannst alle Kontakte freigeben oder nur bestimmte auswählen.")
            }
            .background(
                ContactPickerPresenter(isPresented: $showContactPicker) { emails in
                    appendPickedContacts(emails)
                }
            )
            // Datei-Picker
            .fileImporter(
                isPresented: $showFilePicker,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result {
                    for url in urls {
                        _ = url.startAccessingSecurityScopedResource()
                        defer { url.stopAccessingSecurityScopedResource() }
                        if let data = try? Data(contentsOf: url) {
                            let att = EmailAttachment(
                                filename: url.lastPathComponent,
                                mimeType: UTType(filenameExtension: url.pathExtension)?
                                    .preferredMIMEType ?? "application/octet-stream",
                                data: data
                            )
                            viewModel.draft.attachments.append(att)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Kontakte

    private func requestContactsAccess() {
        let consent = ContactAccessManager.shared.consent
        switch consent {
        case .denied, .unknown:
            pendingContactGrant = .thisTime
            showContactConsent = true
        case .thisTime, .always:
            ensureContactsLoaded()
            showContactPicker = true
        }
    }

    private func ensureContactsLoaded() {
        let manager = ContactAccessManager.shared
        if !manager.hasLoaded && manager.scope == .all {
            manager.loadAllContacts()
        }
    }

    private func applyContactScope(all: Bool) {
        let manager = ContactAccessManager.shared
        let scope: ContactScope = all ? .all : .selected
        if pendingContactGrant == .always {
            manager.grantAlways(scope: scope, selected: [])
        } else {
            manager.grantThisTime(scope: scope, selected: [])
        }
        if all {
            manager.loadAllContacts()
        } else {
            // System-Picker: Nutzer wählt konkrete Kontakte aus.
            showContactPicker = true
        }
    }

    private func appendPickedContacts(_ emails: [String]) {
        let cleaned = emails
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }

        // In das aktuell fokussierte Feld einfügen, sonst "An".
        let target: RecipientField = focusedRecipient ?? .to
        func merge(into text: inout String) {
            let existing = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let merged = existing + cleaned.filter { new in !existing.contains(where: { $0.caseInsensitiveCompare(new) == .orderedSame }) }
            text = merged.joined(separator: ", ") + (merged.isEmpty ? "" : ", ")
        }
        switch target {
        case .to: merge(into: &viewModel.draft.toText)
        case .cc: merge(into: &viewModel.draft.ccText)
        case .bcc: merge(into: &viewModel.draft.bccText)
        }

        // Bei "nur bestimmte Kontakte" die Auswahl als erlaubte Quelle merken.
        let manager = ContactAccessManager.shared
        if manager.scope == .selected {
            let selected = cleaned.map { ContactSuggestion(id: "picked|"+$0.lowercased(), name: "", email: $0) }
            if manager.consent == .always {
                manager.grantAlways(scope: .selected, selected: (manager.suggestionsSource + selected).dedupedByEmail())
            } else {
                manager.grantThisTime(scope: .selected, selected: (manager.suggestionsSource + selected).dedupedByEmail())
            }
        }
    }

    private func updateSuggestions(for field: RecipientField, text: String) {
        let manager = ContactAccessManager.shared
        guard manager.consent == .always || manager.consent == .thisTime else { return }
        ensureContactsLoaded()
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        let current = String(parts.last ?? "").trimmingCharacters(in: .whitespaces)
        let existing = text.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        let suggestions = manager.suggestions(for: current, excluding: existing)
        switch field {
        case .to: toSuggestions = suggestions
        case .cc: ccSuggestions = suggestions
        case .bcc: bccSuggestions = suggestions
        }
    }

    private func pick(_ suggestion: ContactSuggestion, for field: RecipientField) {
        func apply(to text: inout String) {
            var parts = text.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            if parts.isEmpty {
                text = suggestion.email
            } else {
                parts[parts.count - 1] = " " + suggestion.email
                let cleaned = parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                text = cleaned.joined(separator: ", ") + ", "
            }
        }
        switch field {
        case .to:
            apply(to: &viewModel.draft.toText); toSuggestions = []
        case .cc:
            apply(to: &viewModel.draft.ccText); ccSuggestions = []
        case .bcc:
            apply(to: &viewModel.draft.bccText); bccSuggestions = []
        }
    }

    @ViewBuilder
    private func suggestionList(_ suggestions: [ContactSuggestion], onPick: @escaping (ContactSuggestion) -> Void) -> some View {
        if !suggestions.isEmpty {
            ForEach(suggestions) { s in
                Button { onPick(s) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        if !s.name.isEmpty { Text(s.name).font(.caption).foregroundStyle(.primary) }
                        Text(s.email).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func mimeIcon(_ mime: String) -> String {
        if mime.hasPrefix("image")  { return "photo" }
        if mime.hasPrefix("video")  { return "film" }
        if mime.contains("pdf")     { return "doc.richtext" }
        if mime.contains("zip")     { return "archivebox" }
        return "doc"
    }
}

#if os(iOS)
/// Präsentiert CNContactPickerViewController direkt (kein SwiftUI-Sheet drumherum),
/// damit die Auswahl den Compose-View nicht dismissen kann.
private struct ContactPickerPresenter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let onPick: ([String]) -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        guard isPresented, uiViewController.presentedViewController == nil else { return }
        let picker = CNContactPickerViewController()
        picker.predicateForEnablingContact = NSPredicate(format: "emailAddresses.@count > 0")
        picker.delegate = context.coordinator
        uiViewController.present(picker, animated: true)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, CNContactPickerDelegate {
        let parent: ContactPickerPresenter
        init(_ parent: ContactPickerPresenter) { self.parent = parent }

        func contactPicker(_ picker: CNContactPickerViewController, didSelect contacts: [CNContact]) {
            let emails = contacts.flatMap { $0.emailAddresses.map { String($0.value) } }
            parent.onPick(emails)
            parent.isPresented = false
        }
        func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) {
            let emails = contact.emailAddresses.map { String($0.value) }
            parent.onPick(emails)
            parent.isPresented = false
        }
        func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
            parent.isPresented = false
        }
    }
}
#endif
