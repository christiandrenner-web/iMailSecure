# Dead Code Review — iMail Secure

**Stand:** 2026-12-15  
**Commit:** `ddb910c` (nach iOS 26.0 + Doku)  
**Analyse:**  
- Graphify (1534 Nodes, 3235 Edges, 75 Communities)  
- **Periphery 3.8.0** — 38 Findings in 19 Dateien  
- Build-Warnings (sauber)  
- Statische grep-Prüfung

---

## 📋 Periphery Findings (38) — zur Prüfung

### 🔴 **Priority 1: Echte Dead Types / Types (unused)** — **löschen oder migrieren**

| Datei | Element | Typ | Begründung |
|-------|---------|-----|------------|
| `Sources/iMailSecure/Services/CoreDataService.swift` | `class CoreDataService` | `unused` | Singleton, nirgends referenziert — **Offline-Cache nie aktiviert** (S3 ✅ aber Code tot) |
| `Sources/iMailSecure/Utilities/RFC2822Formatter.swift` | `struct RFC2822Formatter` | `unused` | Komplett ungenutzt |
| `Sources/iMailSecure/Utilities/Constants.swift` | `enum Keychain` | `unused` | 11 Einträge: `Keychain`, `IMAP`, `SMTP`, `CoreData`, `Notifications`, `appName`, `bundleID`, `appBuild`, `supportEmail`, `accounts`, `lastSyncDate` — **Constants-File aufräumen** |
| `Sources/iMailSecure/Utilities/Extensions.swift` | 5 Einträge | `unused` | `isValidEmail`, `emailPreview`, `domainMismatch`, `cardShadow`, `iMailSecureBlue` — **Extensions aufräumen** |
| `Sources/iMailSecure/Crypto/PGP.swift` | `static var parseError` | `unused` | Nur gesetzt, nie gelesen |

### 🟡 **Priority 2: assignOnlyProperty** (nur geschrieben, nie gelesen) — **Prüfen: Absicht?**

| Datei | Properties | Verdacht |
|-------|------------|----------|
| `Sources/iMailSecure/Crypto/PGPKeyStore.swift` | `addedAt` | Timestamp für Key-Hinzufügen — **gelesen?** |
| `Sources/iMailSecure/Crypto/PGPPrivateKeyStore.swift` | `addedAt` | dito |
| `Sources/iMailSecure/Models/EmailDraft.swift` | `lastModified`, `dispositionModifier` | Draft-Metadaten — **UI zeigt sie nicht** |
| `Sources/iMailSecure/Models/EmailMessage.swift` | `bcc`, `isHTML`, `isFlagged`, `mdnSent` | **Kritisch**: `isHTML` für D2 (HTML-Rendering) gedacht? `mdnSent` für MDN-Tracking? |
| `Sources/iMailSecure/Views/PGPKeyLookupView.swift` | `initialEmail` | Init-Parameter — **wirklich ungenutzt?** |

### 🟢 **Priority 3: Unused Parameters / Delegate Methods / Private State**

| Datei | Element | Typ | Hinweis |
|-------|---------|-----|---------|
| `Sources/iMailSecure/Managers/SMTPManager.swift:168` | Parameter `password` | `unused` | In `sendEmail(to:from:password:subject:body:)` — **Password wird nicht übergeben?** |
| `Sources/iMailSecure/App/ContentView.swift` | `showAccountSetup` | `private State` `unused` | State nie gelesen |
| `Sources/iMailSecure/Services/WKDLookup.swift` | `urlSession(_:task:willPerformHTTPRedirection:...)` | Delegate `unused` | Delegate implementiert, aber nie gesetzt? |
| `Sources/iMailSecure/Managers/CertificatePinner.swift` | `urlSession(_:task:didCompleteWithError:)` | Delegate `unused` | dito |
| `Sources/iMailSecure/Managers/MailStore.swift` | `permanentlyDelete(_:)` | `unused` | Methode definiert, nie aufgerufen — **Intent: UI-Button fehlt?** |
| `Sources/iMailSecure/Models/Entitlement.swift` | `isKnown(_:)` static | `unused` | Helper für Product-IDs? |
| `Sources/iMailSecure/ViewModels/InboxViewModel.swift` | `unreadCount(from:)` | `unused` | Alternative zu `unreadCount()`? |
| `Sources/iMailSecure/Views/PGPPrivateKeysView.swift` | `dismiss` | `private` `unused` | Environment dismiss nie genutzt |
| `Tests/iMailSecureUITests/SnapshotHelper.swift` | `snapshot(_:waitForLoadingIndicator:)` | `unused` | Test-Helper ungenutzt |

---

## ℹ️ **Keine Aktion nötig (Fehlalarm / korrekt)**

| Fund | Klärung |
|------|---------|
| `Tools/IMAPProbe/*` im Graph | Stale Einträge (Symlinks). Graphify hat 10 source-less Nodes entfernt. |
| `ModifiedUTF7.swift` (2 Pfade) | Einmal `Sources/Utilities/`, einmal Symlink in `Tools/IMAPProbe/` → **ein File**. |
| `ShareSheet` (2 Definitionen) | `#if os(iOS)` / `#elseif os(macOS)` → plattformspezifisch, **korrekt**. |
| `Entitlement`, `MailFolderError`, `MailboxSelection`, `PinResetTarget`, PGP-Views | **Alle aktiv genutzt** (grep bestätigt). |

---

## ✅ **Nächster Schritt (für Reviewer)**

### 🔴 **Sofort prüfen (Priority 1):**
1. **`CoreDataService.swift`** → Löschen? Offline-Cache nicht geplant.
2. **`RFC2822Formatter.swift`** → Löschen? Oder für zukünftige RFC2822-Formatierung behalten?
3. **`Constants.swift`** → 11 tote Einträge entfernen (Datei stark aufräumen).
4. **`Extensions.swift`** → 5 tote Einträge entfernen.
5. **`PGP.swift`** → `parseError` entfernen.

### 🟡 **Semantik prüfen (Priority 2):**
6. **`EmailMessage.swift`** → `isHTML`, `isFlagged`, `mdnSent`, `bcc` **echt ungenutzt?** (D2/MDN-Features)
7. **`EmailDraft.swift`** → `dispositionModifier`, `lastModified` **für UI geplant?**
8. **`PGPKeyStore` / `PGPPrivateKeyStore`** → `addedAt` **für Anzeige/Ablauf geplant?**

### 🟢 **Kleinigkeiten (Priority 3):**
9. `SMTPManager.swift` → `password` Parameter: **Bug oder Absicht?** (Send-Logik prüfen)
10. `MailStore.permanentlyDelete` → **UI-Button fehlt?**
11. Delegate-Methoden in `WKDLookup` / `CertificatePinner` → **Delegate gesetzt?**
12. `ContentView.showAccountSetup` → Entfernen.
13. Test-Helper `SnapshotHelper.snapshot` → Entfernen.

---

## 📊 Build-Warnings (sauber)
- ✅ Keine `unused result` / `unused variable` in Production-Code
- ⚠️ AppIcon 1024×1024 fehlt (App Store)
- ⚠️ StoreKit-Script: Output-Dependency fehlt
- ⚠️ AppIntents: nicht genutzt

---

**Keine automatischen Löschungen** — dieser Report dient als Entscheidungsgrundlage für Code-Review.