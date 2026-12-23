// EmailAccount.swift
import Foundation

// MARK: – Verbindungssicherheit

/// Erlaubte TLS-Modi für IMAP und SMTP.
/// Klartext ist bewusst ausgeschlossen – iMail Secure erlaubt niemals
/// unverschlüsselte Verbindungen.
enum ConnectionSecurity: String, Codable, CaseIterable {
    /// Implizites TLS (IMAP 993, SMTP 465) – Verbindung ist sofort verschlüsselt.
    case implicit   = "implicit_tls"
    /// STARTTLS erzwungen (IMAP 143, SMTP 587) – Upgrade wird vor Login verlangt.
    /// Schlägt das Upgrade fehl, wird die Verbindung abgebrochen.
    case startTLS   = "starttls"

    // Klartext absichtlich nicht vorhanden.

    var displayName: String {
        switch self {
        case .implicit:
            return String(localized: "security.implicit",
                          defaultValue: "SSL/TLS (empfohlen)")
        case .startTLS:
            return String(localized: "security.starttls",
                          defaultValue: "STARTTLS (erzwungen)")
        }
    }

    /// Standardport für IMAP
    var defaultIMAPPort: Int {
        switch self {
        case .implicit:  return 993
        case .startTLS:  return 143
        }
    }

    /// Standardport für SMTP
    var defaultSMTPPort: Int {
        switch self {
        case .implicit:  return 465
        case .startTLS:  return 587
        }
    }
}

// MARK: – Authentifizierung

/// Wie sich das Konto gegenüber IMAP/SMTP ausweist.
/// Passwort bleibt Default (Rückwärtskompatibilität zu bestehenden Konten).
enum AccountAuthMethod: String, Codable, CaseIterable, Sendable {
    case password
    case googleOAuth

    var displayName: String {
        switch self {
        case .password:
            return String(localized: "auth.password", defaultValue: "Passwort")
        case .googleOAuth:
            return String(localized: "auth.google", defaultValue: "Google (OAuth)")
        }
    }
}

// MARK: – Modell

struct EmailAccount: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var displayName: String
    var email: String

    // IMAP
    var imapHost: String
    var imapPort: Int
    var imapSecurity: ConnectionSecurity = .implicit

    // SMTP
    var smtpHost: String
    var smtpPort: Int
    var smtpSecurity: ConnectionSecurity = .implicit

    var username: String
    var isActive: Bool = true
    /// Standard: Passwort – damit bestehende gespeicherte Konten unverändert laden.
    var authMethod: AccountAuthMethod = .password

    private enum CodingKeys: String, CodingKey {
        case id, displayName, email
        case imapHost, imapPort, imapSecurity
        case smtpHost, smtpPort, smtpSecurity
        case username, isActive, authMethod
    }

    init(
        id: UUID = UUID(),
        displayName: String,
        email: String,
        imapHost: String,
        imapPort: Int,
        imapSecurity: ConnectionSecurity = .implicit,
        smtpHost: String,
        smtpPort: Int,
        smtpSecurity: ConnectionSecurity = .implicit,
        username: String,
        isActive: Bool = true,
        authMethod: AccountAuthMethod = .password
    ) {
        self.id = id
        self.displayName = displayName
        self.email = email
        self.imapHost = imapHost
        self.imapPort = imapPort
        self.imapSecurity = imapSecurity
        self.smtpHost = smtpHost
        self.smtpPort = smtpPort
        self.smtpSecurity = smtpSecurity
        self.username = username
        self.isActive = isActive
        self.authMethod = authMethod
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        displayName = try c.decode(String.self, forKey: .displayName)
        email = try c.decode(String.self, forKey: .email)
        imapHost = try c.decode(String.self, forKey: .imapHost)
        imapPort = try c.decode(Int.self, forKey: .imapPort)
        imapSecurity = try c.decodeIfPresent(ConnectionSecurity.self, forKey: .imapSecurity) ?? .implicit
        smtpHost = try c.decode(String.self, forKey: .smtpHost)
        smtpPort = try c.decode(Int.self, forKey: .smtpPort)
        smtpSecurity = try c.decodeIfPresent(ConnectionSecurity.self, forKey: .smtpSecurity) ?? .implicit
        username = try c.decode(String.self, forKey: .username)
        isActive = try c.decodeIfPresent(Bool.self, forKey: .isActive) ?? true
        authMethod = try c.decodeIfPresent(AccountAuthMethod.self, forKey: .authMethod) ?? .password
    }

    // MARK: – Port-Validierung

    /// Gibt einen Fehlertext zurück wenn Port und Sicherheitsmodus nicht passen.
    var imapPortWarning: String? {
        switch imapSecurity {
        case .implicit  where imapPort != 993:
            return String(localized: "security.imap.port.implicit",
                          defaultValue: "SSL/TLS verwendet üblicherweise Port 993.")
        case .startTLS  where imapPort != 143:
            return String(localized: "security.imap.port.starttls",
                          defaultValue: "STARTTLS verwendet üblicherweise Port 143.")
        default:
            return nil
        }
    }

    var smtpPortWarning: String? {
        switch smtpSecurity {
        case .implicit  where smtpPort != 465:
            return String(localized: "security.smtp.port.implicit",
                          defaultValue: "SSL/TLS verwendet üblicherweise Port 465.")
        case .startTLS  where smtpPort != 587 && smtpPort != 25:
            return String(localized: "security.smtp.port.starttls",
                          defaultValue: "STARTTLS verwendet üblicherweise Port 587.")
        default:
            return nil
        }
    }

    /// Google-Konten sind immer Gmail-IMAP/SMTP.
    static func gmail(displayName: String, email: String) -> EmailAccount {
        EmailAccount(
            displayName: displayName.isEmpty ? email : displayName,
            email: email,
            imapHost: "imap.gmail.com",
            imapPort: 993,
            imapSecurity: .implicit,
            smtpHost: "smtp.gmail.com",
            smtpPort: 465,
            smtpSecurity: .implicit,
            username: email,
            authMethod: .googleOAuth
        )
    }

    // MARK: – Passwort (Keychain)

    /// Passwort aus dem Keychain lesen
    var password: String? {
        KeychainManager.shared.getPassword(forAccount: id.uuidString)
    }

    /// Passwort sicher im Keychain ablegen
    func savePassword(_ pwd: String) throws {
        try KeychainManager.shared.savePassword(pwd, forAccount: id.uuidString)
    }

    /// Entfernt alle lokal gespeicherten Zugangsdaten (Passwort + OAuth-Token).
    func clearCredentials() {
        KeychainManager.shared.deletePassword(forAccount: id.uuidString)
        KeychainManager.shared.deleteOAuthToken(forAccount: id.uuidString)
    }
}
