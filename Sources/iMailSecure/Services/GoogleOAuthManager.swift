// GoogleOAuthManager.swift
// OAuth 2.0 / PKCE für Gmail (IMAP/SMTP XOAUTH2).
//
// Datenschutz:
// - Kein Google-SDK, kein eigener Server, keine Analytics.
// - Anmeldung im System-Browser (ASWebAuthenticationSession, ephemeral).
// - Tokens nur lokal im iOS-Schlüsselbund (ThisDeviceOnly, kein iCloud-Backup).
// - Nur Scopes mail.google.com (IMAP/SMTP) + email (Kontozuordnung).
//
// Hinweis zu Google-Policy:
// - mail.google.com ist ein Restricted Scope. Für öffentliche Nutzung ist eine
//   Google-Verifikation nötig. Im Testmodus funktionieren nur Testnutzer und
//   Refresh-Tokens laufen nach 7 Tagen ab.
import AuthenticationServices
import CryptoKit
import Foundation
import Logging
import Security
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@MainActor
final class GoogleOAuthManager: NSObject {
    static let shared = GoogleOAuthManager()
    private let logger = Logger(label: "io.imailsecure.oauth")

    struct SignedInAccount: Sendable {
        let email: String
        let displayName: String
        let token: OAuthTokenBundle
    }

    enum OAuthError: LocalizedError {
        case notConfigured
        case cancelled
        case invalidCallback
        case stateMismatch
        case missingCode
        case missingRefreshToken
        case tokenExchangeFailed(String)
        case userInfoFailed
        case emailMismatch(expected: String, actual: String)
        case missingToken

        var errorDescription: String? {
            switch self {
            case .notConfigured:
                return String(localized: "oauth.error.notConfigured",
                              defaultValue: "Google-Anmeldung ist nicht konfiguriert (Client-ID fehlt).")
            case .cancelled:
                return String(localized: "oauth.error.cancelled",
                              defaultValue: "Anmeldung abgebrochen.")
            case .invalidCallback:
                return String(localized: "oauth.error.invalidCallback",
                              defaultValue: "Ungültige Antwort von Google.")
            case .stateMismatch:
                return String(localized: "oauth.error.stateMismatch",
                              defaultValue: "Sicherheitsprüfung fehlgeschlagen (state). Bitte erneut versuchen.")
            case .missingCode:
                return String(localized: "oauth.error.missingCode",
                              defaultValue: "Kein Autorisierungscode erhalten.")
            case .missingRefreshToken:
                return String(localized: "oauth.error.missingRefreshToken",
                              defaultValue: "Kein dauerhafter Zugriff erteilt. Bitte erneut anmelden und Zustimmung bestätigen.")
            case .tokenExchangeFailed(let msg):
                return String(format: String(localized: "oauth.error.tokenExchange",
                                             defaultValue: "Google-Token konnte nicht geholt werden: %@"), msg)
            case .userInfoFailed:
                return String(localized: "oauth.error.userInfo",
                              defaultValue: "Google-Konto konnte nicht gelesen werden.")
            case .emailMismatch(let expected, let actual):
                return String(format: String(localized: "oauth.error.emailMismatch",
                                             defaultValue: "Angemeldet als %@, erwartet wurde %@."), actual, expected)
            case .missingToken:
                return String(localized: "oauth.error.missingToken",
                              defaultValue: "Kein Google-Zugang vorhanden. Bitte Konto erneut verbinden.")
            }
        }
    }

    private var session: ASWebAuthenticationSession?
    private var refreshTasks: [UUID: Task<String, Error>] = [:]

    private override init() { super.init() }

    // MARK: – Anmeldung

    /// Startet den Google-OAuth-Flow. `expectedEmail` erzwingt optional, dass
    /// das gewählte Google-Konto zur eingegebenen Adresse passt.
    func signIn(expectedEmail: String? = nil) async throws -> SignedInAccount {
        let clientID = AppConstants.GoogleOAuth.clientID
        guard !clientID.isEmpty, clientID != "YOUR_IOS_CLIENT_ID.apps.googleusercontent.com" else {
            throw OAuthError.notConfigured
        }

        let verifier = Self.randomURLSafeString(bytes: 32)
        let challenge = Self.pkceChallenge(for: verifier)
        let state = Self.randomURLSafeString(bytes: 16)

        var components = URLComponents(string: AppConstants.GoogleOAuth.authorizationEndpoint)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: AppConstants.GoogleOAuth.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: AppConstants.GoogleOAuth.scope),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "select_account consent"),
            URLQueryItem(name: "include_granted_scopes", value: "true")
        ]
        if let expectedEmail, !expectedEmail.isEmpty {
            components.queryItems?.append(URLQueryItem(name: "login_hint", value: expectedEmail))
        }
        guard let url = components.url else { throw OAuthError.invalidCallback }

        let callbackURL = try await startSession(url: url)
        let code = try Self.authorizationCode(from: callbackURL, expectedState: state)
        let token = try await exchangeCode(code, verifier: verifier)
        let profile = try await fetchUserInfo(accessToken: token.accessToken ?? "")

        if let expectedEmail, !expectedEmail.isEmpty,
           profile.email.caseInsensitiveCompare(expectedEmail) != .orderedSame {
            throw OAuthError.emailMismatch(expected: expectedEmail, actual: profile.email)
        }

        return SignedInAccount(email: profile.email, displayName: profile.name ?? profile.email, token: token)
    }

    // MARK: – Token für IMAP/SMTP

    /// Liefert einen gültigen Access-Token (erneuert bei Bedarf).
    /// Serialisiert pro Konto, damit parallele IMAP+SMTP-Syncs nicht doppelt refreshen.
    func validAccessToken(for account: EmailAccount) async throws -> String {
        let key = account.id
        if let running = refreshTasks[key] {
            return try await running.value
        }
        let task = Task<String, Error> { [weak self] in
            guard let self else { throw OAuthError.missingToken }
            return try await self._validAccessToken(for: account)
        }
        refreshTasks[key] = task
        defer { refreshTasks[key] = nil }
        return try await task.value
    }

    private func _validAccessToken(for account: EmailAccount) async throws -> String {
        guard var bundle = KeychainManager.shared.getOAuthToken(forAccount: account.id.uuidString) else {
            throw OAuthError.missingToken
        }
        if let access = bundle.accessToken,
           let expiry = bundle.accessTokenExpiry,
           expiry.timeIntervalSinceNow > 60 {
            return access
        }
        guard !bundle.refreshToken.isEmpty else { throw OAuthError.missingToken }

        let refreshed = try await refreshAccessToken(refreshToken: bundle.refreshToken)
        bundle.accessToken = refreshed.accessToken
        bundle.accessTokenExpiry = refreshed.expiry
        // Google liefert bei Refresh meist keinen neuen refresh_token.
        if let newRefresh = refreshed.refreshToken, !newRefresh.isEmpty {
            bundle.refreshToken = newRefresh
        }
        if let scope = refreshed.scope { bundle.scope = scope }
        try KeychainManager.shared.saveOAuthToken(bundle, forAccount: account.id.uuidString)
        return refreshed.accessToken
    }

    /// Lokale Tokens löschen (z. B. beim Entfernen des Kontos).
    nonisolated func signOut(accountID: UUID) {
        let token = KeychainManager.shared.getOAuthToken(forAccount: accountID.uuidString)
        KeychainManager.shared.deleteOAuthToken(forAccount: accountID.uuidString)
        // Best-effort Widerruf; kein Blocker für die lokale Löschung.
        if let refresh = token?.refreshToken, !refresh.isEmpty {
            Task.detached { await self.revoke(token: refresh) }
        }
    }

    // MARK: – ASWebAuthenticationSession

    private func startSession(url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: AppConstants.GoogleOAuth.redirectScheme
            ) { [weak self] callbackURL, error in
                self?.session = nil
                if let callbackURL {
                    continuation.resume(returning: callbackURL)
                    return
                }
                if let error = error as? ASWebAuthenticationSessionError,
                   error.code == .canceledLogin {
                    continuation.resume(throwing: OAuthError.cancelled)
                } else {
                    continuation.resume(throwing: error ?? OAuthError.cancelled)
                }
            }
            session.presentationContextProvider = self
            // Keine Safari-Cookies teilen; jede Anmeldung ist ein bewusster Login.
            session.prefersEphemeralWebBrowserSession = true
            self.session = session
            if !session.start() {
                continuation.resume(throwing: OAuthError.invalidCallback)
            }
        }
    }

    // MARK: – Token-Endpunkte

    private struct TokenResponse: Decodable {
        let access_token: String?
        let refresh_token: String?
        let expires_in: Int?
        let scope: String?
        let token_type: String?
        let id_token: String?
        let error: String?
        let error_description: String?
    }

    private struct RefreshResult {
        let accessToken: String
        let refreshToken: String?
        let expiry: Date?
        let scope: String?
    }

    private func exchangeCode(_ code: String, verifier: String) async throws -> OAuthTokenBundle {
        let body = [
            "client_id": AppConstants.GoogleOAuth.clientID,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": AppConstants.GoogleOAuth.redirectURI
        ]
        let response = try await postToken(body: body)
        guard let access = response.access_token, !access.isEmpty else {
            throw OAuthError.tokenExchangeFailed(response.error_description ?? response.error ?? "unknown")
        }
        guard let refresh = response.refresh_token, !refresh.isEmpty else {
            // Ohne Refresh-Token kein dauerhafter IMAP-Zugang.
            throw OAuthError.missingRefreshToken
        }
        return OAuthTokenBundle(
            refreshToken: refresh,
            accessToken: access,
            accessTokenExpiry: expiry(from: response.expires_in),
            scope: response.scope
        )
    }

    private func refreshAccessToken(refreshToken: String) async throws -> RefreshResult {
        let body = [
            "client_id": AppConstants.GoogleOAuth.clientID,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token"
        ]
        let response = try await postToken(body: body)
        guard let access = response.access_token, !access.isEmpty else {
            throw OAuthError.tokenExchangeFailed(response.error_description ?? response.error ?? "unknown")
        }
        return RefreshResult(
            accessToken: access,
            refreshToken: response.refresh_token,
            expiry: expiry(from: response.expires_in),
            scope: response.scope
        )
    }

    private func postToken(body: [String: String]) async throws -> TokenResponse {
        guard let url = URL(string: AppConstants.GoogleOAuth.tokenEndpoint) else {
            throw OAuthError.invalidCallback
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formEncoded(body).data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        let decoded = (try? JSONDecoder().decode(TokenResponse.self, from: data)) ?? TokenResponse(access_token: nil, refresh_token: nil, expires_in: nil, scope: nil, token_type: nil, id_token: nil, error: nil, error_description: nil)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let msg = decoded.error_description ?? decoded.error ?? "HTTP \(http.statusCode)"
            throw OAuthError.tokenExchangeFailed(msg)
        }
        if let err = decoded.error {
            throw OAuthError.tokenExchangeFailed(decoded.error_description ?? err)
        }
        return decoded
    }

    private struct UserInfo: Decodable { let email: String; let name: String? }

    private func fetchUserInfo(accessToken: String) async throws -> UserInfo {
        guard !accessToken.isEmpty,
              let url = URL(string: AppConstants.GoogleOAuth.userInfoEndpoint) else {
            throw OAuthError.userInfoFailed
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw OAuthError.userInfoFailed
        }
        let info = try JSONDecoder().decode(UserInfo.self, from: data)
        guard info.email.contains("@") else { throw OAuthError.userInfoFailed }
        return info
    }

    nonisolated private func revoke(token: String) async {
        guard let url = URL(string: AppConstants.GoogleOAuth.revokeEndpoint) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formEncoded(["token": token]).data(using: .utf8)
        _ = try? await URLSession.shared.data(for: request)
    }

    // MARK: – Hilfen

    nonisolated private static func authorizationCode(from url: URL, expectedState: String) throws -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw OAuthError.invalidCallback
        }
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        if let error = items["error"] {
            if error == "access_denied" { throw OAuthError.cancelled }
            throw OAuthError.tokenExchangeFailed(items["error_description"] ?? error)
        }
        guard items["state"] == expectedState else { throw OAuthError.stateMismatch }
        guard let code = items["code"], !code.isEmpty else { throw OAuthError.missingCode }
        return code
    }

    nonisolated private static func formEncoded(_ params: [String: String]) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=?#/")
        return params.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
    }

    nonisolated private static func randomURLSafeString(bytes count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URLEncoded()
    }

    nonisolated private static func pkceChallenge(for verifier: String) -> String {
        let hash = SHA256.hash(data: Data(verifier.utf8))
        return Data(hash).base64URLEncoded()
    }

    private func expiry(from seconds: Int?) -> Date? {
        guard let seconds else { return nil }
        return Date().addingTimeInterval(TimeInterval(seconds))
    }
}

extension GoogleOAuthManager: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.flatMap(\.windows).first
        return window ?? ASPresentationAnchor()
        #else
        return NSApplication.shared.windows.first ?? ASPresentationAnchor()
        #endif
    }
}

private extension Data {
    func base64URLEncoded() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
