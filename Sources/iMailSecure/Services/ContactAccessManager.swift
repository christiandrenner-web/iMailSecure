import Foundation
import Contacts

struct ContactSuggestion: Identifiable, Hashable {
    let id: String
    let name: String
    let email: String

    var display: String {
        if name.isEmpty { return email }
        return "\(name) <\(email)>"
    }
}

enum ContactConsent: String {
    case unknown
    case denied
    case thisTime
    case always
}

enum ContactScope: String {
    case all
    case selected
}

@MainActor
final class ContactAccessManager: ObservableObject {
    static let shared = ContactAccessManager()

    @Published private(set) var suggestionsSource: [ContactSuggestion] = []
    @Published private(set) var hasLoaded = false

    private let defaults = UserDefaults.standard
    private let store = CNContactStore()

    var consent: ContactConsent {
        get { ContactConsent(rawValue: defaults.string(forKey: AppConstants.UserDefaultsKeys.contactsConsent) ?? "") ?? .unknown }
        set { defaults.set(newValue.rawValue, forKey: AppConstants.UserDefaultsKeys.contactsConsent) }
    }

    var scope: ContactScope {
        get { ContactScope(rawValue: defaults.string(forKey: AppConstants.UserDefaultsKeys.contactsScope) ?? "") ?? .all }
        set { defaults.set(newValue.rawValue, forKey: AppConstants.UserDefaultsKeys.contactsScope) }
    }

    private var allowedIDs: [String] {
        get { defaults.stringArray(forKey: AppConstants.UserDefaultsKeys.contactsAllowed) ?? [] }
        set { defaults.set(newValue, forKey: AppConstants.UserDefaultsKeys.contactsAllowed) }
    }

    func resetSessionConsent() {
        if consent == .thisTime {
            consent = .unknown
            suggestionsSource = []
            hasLoaded = false
        }
    }

    func deny() {
        consent = .denied
        suggestionsSource = []
        hasLoaded = false
    }

    func grantThisTime(scope: ContactScope, selected: [ContactSuggestion] = []) {
        consent = .thisTime
        self.scope = scope
        apply(scope: scope, selected: selected)
    }

    func grantAlways(scope: ContactScope, selected: [ContactSuggestion] = []) {
        consent = .always
        self.scope = scope
        apply(scope: scope, selected: selected)
    }

    private func apply(scope: ContactScope, selected: [ContactSuggestion]) {
        switch scope {
        case .selected:
            suggestionsSource = selected
            allowedIDs = selected.map(\.id)
            hasLoaded = true
        case .all:
            loadAllContacts()
        }
    }

    func loadAllContacts() {
        let keys: [CNKeyDescriptor] = [
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactIdentifierKey as CNKeyDescriptor
        ]
        let status = CNContactStore.authorizationStatus(for: .contacts)
        let proceed: () -> Void = { [weak self] in
            guard let self else { return }
            let request = CNContactFetchRequest(keysToFetch: keys)
            var result: [ContactSuggestion] = []
            do {
                try self.store.enumerateContacts(with: request) { contact, _ in
                    let name = [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                    for mail in contact.emailAddresses {
                        let email = String(mail.value).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !email.isEmpty else { continue }
                        result.append(ContactSuggestion(id: contact.identifier + "|" + email.lowercased(), name: name, email: email))
                    }
                }
                self.suggestionsSource = result.sorted { $0.display.localizedCaseInsensitiveCompare($1.display) == .orderedAscending }
                self.hasLoaded = true
            } catch {
                self.suggestionsSource = []
                self.hasLoaded = false
            }
        }

        switch status {
        case .authorized, .limited:
            proceed()
        case .notDetermined:
            store.requestAccess(for: .contacts) { granted, _ in
                DispatchQueue.main.async {
                    if granted { proceed() }
                    else {
                        self.suggestionsSource = []
                        self.hasLoaded = false
                    }
                }
            }
        default:
            suggestionsSource = []
            hasLoaded = false
        }
    }

    func suggestions(for query: String, excluding existing: [String] = []) -> [ContactSuggestion] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty, hasLoaded else { return [] }
        let existingSet = Set(existing.map { $0.lowercased() })
        return suggestionsSource.filter { s in
            !existingSet.contains(s.email.lowercased()) &&
            (s.name.lowercased().contains(q) || s.email.lowercased().contains(q))
        }.prefix(8).map { $0 }
    }

    /// For "selected contacts" flow: load all available to present picker list.
    func loadAllForSelection() async -> [ContactSuggestion] {
        let keys: [CNKeyDescriptor] = [
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactIdentifierKey as CNKeyDescriptor
        ]
        let status = CNContactStore.authorizationStatus(for: .contacts)
        if status == .notDetermined {
            let granted = (try? await store.requestAccess(for: .contacts)) ?? false
            if !granted { return [] }
        } else if status != .authorized && status != .limited {
            return []
        }
        let request = CNContactFetchRequest(keysToFetch: keys)
        var result: [ContactSuggestion] = []
        do {
            try store.enumerateContacts(with: request) { contact, _ in
                let name = [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                for mail in contact.emailAddresses {
                    let email = String(mail.value).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !email.isEmpty else { continue }
                    result.append(ContactSuggestion(id: contact.identifier + "|" + email.lowercased(), name: name, email: email))
                }
            }
        } catch { return [] }
        return result.sorted { $0.display.localizedCaseInsensitiveCompare($1.display) == .orderedAscending }
    }
}

extension Array where Element == ContactSuggestion {
    func dedupedByEmail() -> [ContactSuggestion] {
        var seen = Set<String>()
        var out: [ContactSuggestion] = []
        for item in self where seen.insert(item.email.lowercased()).inserted {
            out.append(item)
        }
        return out
    }
}
