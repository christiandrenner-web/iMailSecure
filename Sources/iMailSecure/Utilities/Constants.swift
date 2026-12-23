// Constants.swift
import Foundation

enum AppConstants {
    static let appName          = "iMail Secure"
    static let bundleID         = "io.imailsecure.app"
    static let appVersion       = "1.0.0"
    static let appBuild         = "1"
    // Website: https://christiandrenner-web.github.io/imailsecure-site/
    // Kontaktadresse für Support und Datenschutz. Bewusst eine bestehende
    // Adresse statt einer unregistrierten Wunschdomain.
    static let supportEmail     = "chr.renner@mein.gmx"
    static let privacyPolicyURL = "https://christiandrenner-web.github.io/imailsecure-site/privacy.html"
    static let termsOfUseURL    = "https://christiandrenner-web.github.io/imailsecure-site/terms.html"
    static let sourceCodeURL    = "https://github.com/christiandrenner-web/iMailSecure"

    enum Keychain {
        static let service = "io.imailsecure.keychain"
        static let accessGroup = "io.imailsecure.shared"
    }

    enum GoogleOAuth {
        /// iOS-OAuth-Client-ID aus der Google Cloud Console (Anwendungstyp: iOS,
        /// Bundle-ID: io.imailsecure.app). Kein Geheimnis, kein Client-Secret.
        static let clientID = "613359970515-a0hvjl98jksiko2n0sn1q3rv02kqgs75.apps.googleusercontent.com"
        static let redirectScheme = "com.googleusercontent.apps.613359970515-a0hvjl98jksiko2n0sn1q3rv02kqgs75"
        static let redirectURI = "com.googleusercontent.apps.613359970515-a0hvjl98jksiko2n0sn1q3rv02kqgs75:/oauth2redirect/imailsecure"
        static let authorizationEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
        static let tokenEndpoint = "https://oauth2.googleapis.com/token"
        static let userInfoEndpoint = "https://openidconnect.googleapis.com/v1/userinfo"
        static let revokeEndpoint = "https://oauth2.googleapis.com/revoke"
        /// IMAP/SMTP-XOAUTH2 benötigt mail.google.com. "email" dient nur der
        /// sicheren Zuordnung des autorisierten Kontos (kein Kontakt-/Kalenderzugriff).
        static let scope = "https://mail.google.com/ email"
    }

    enum IMAP {
        static let defaultPort    = 993
        static let defaultPortAlt = 143
        static let fetchLimit     = 50
        static let idleTimeout    = 1740 // 29 Minuten
    }

    enum SMTP {
        static let defaultPort    = 587
        static let defaultPortSSL = 465
        static let timeout        = 30
    }

    enum CoreData {
        static let modelName = "iMailSecure"
    }

    enum UserDefaultsKeys {
        static let accounts             = "imailsecure.accounts"
        static let defaultRequestMDN    = "defaultRequestMDN"
        static let lastSyncDate         = "imailsecure.lastSync"
        static let syncSchedule         = "imailsecure.syncSchedule"
        static let syncFixedHours       = "imailsecure.syncFixedHours"
        static let contactsConsent       = "imailsecure.contactsConsent"
        static let contactsScope        = "imailsecure.contactsScope"
        static let contactsAllowed      = "imailsecure.contactsAllowed"
    }

    enum Notifications {
        static let newMailReceived = Notification.Name("io.imailsecure.newMail")
        static let mdnReceived     = Notification.Name("io.imailsecure.mdnReceived")
        static let syncCompleted   = Notification.Name("io.imailsecure.syncCompleted")
    }
}
