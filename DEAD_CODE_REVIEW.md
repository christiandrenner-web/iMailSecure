# Dead Code Review — iMail Secure

**Stand:** 2026-12-15  
**Commit:** 17c05cc (iOS 26.0)  
**Analyse:** graphify (1534 Nodes) + Build-Warnings + statische grep-Prüfung

---

## 📋 Funde zur Prüfung

### 1. `Sources/iMailSecure/Services/EmailHeaderBuilder.swift`
**Typ:** `struct EmailHeaderBuilder`  
**Verdacht:** **Dead Code in Production**  
**Begründung:**
- Nur in Tests referenziert: `Tests/iMailSecureTests/iMailSecureTests.swift` (6× in `EmailHeaderBuilderTests`)
- **Kein Import / keine Verwendung** in `Sources/` (geprüft via `grep -r "EmailHeaderBuilder" Sources`)
- Liefert Header-Building für MIME-Mails – Funktion ev. in `ComposeViewModel` / `EmailDraft` dupliziert?

**Empfehlung:** Nach `Tests/` verschieben (als Test-Utility) oder löschen, falls Funktionalität anderswo abgedeckt.

---

### 2. `Sources/iMailSecure/Services/CoreDataService.swift`
**Typ:** `final class CoreDataService` (Singleton)  
**Verdacht:** **Dead Code**  
**Begründung:**
- `static let shared = CoreDataService()` definiert
- **Kein Aufruf** von `CoreDataService.shared` in `Sources/` (grep + Graph)
- AUDIT_NOTES.md: S3 „Core-Data verschlüsselt“ als ✅ erledigt markiert, aber **Offline-Cache nie aktiviert**
- Graph: Avg. Connectivity 3.1 (niedrig)

**Empfehlung:** Löschen, solange Offline-Cache nicht geplant. Bei Bedarf neu implementieren.

---

### 3. `Sources/iMailSecure/Utilities/Constants.swift:45`
**Typ:** `enum Notifications`  
**Verdacht:** **Dead Code**  
**Begründung:**
- Definiert in `Constants.swift` Zeile 45
- **Keine Referenz** im gesamten Source-Tree (`grep -r "\.Notifications\|Notifications\." Sources` → leer)
- Keine `NotificationCenter` Posts/Observes mit diesen Keys

**Empfehlung:** Enum entfernen.

---

## ℹ️ Keine Aktion nötig (Fehlalarm / korrekt)

| Fund | Klärung |
|------|---------|
| `Tools/IMAPProbe/*` im Graph | Stale Einträge (Symlinks auf `Sources/...`). Graphify hat 10 source-less Nodes entfernt. Kein Duplikat. |
| `ModifiedUTF7.swift` (2 Pfade) | Einmal `Sources/Utilities/`, einmal Symlink in `Tools/IMAPProbe/` → **ein File**. |
| `ShareSheet` (2 Definitionen in `MessageDetailView`) | `#if os(iOS)` / `#elseif os(macOS)` → plattformspezifisch, **korrekt**. |
| `Entitlement`, `MailFolderError`, `MailboxSelection`, `PinResetTarget`, PGP-Views | **Alle aktiv genutzt** (grep bestätigt). |

---

## 📊 Build-Warnings (sauber)
- ✅ Keine `unused result` / `unused variable` Warnings in Production-Code
- ⚠️ AppIcon 1024×1024 fehlt (App Store)
- ⚠️ StoreKit-Script: Output-Dependency fehlt
- ⚠️ AppIntents: nicht genutzt (Metadata-Warning)

---

## ✅ Nächster Schritt (für Reviewer)

1. **EmailHeaderBuilder** → Prüfen: Wird Header-Building in `ComposeViewModel` / `EmailDraft` abgedeckt?
2. **CoreDataService** → Prüfen: Ist Offline-Cache (S3) noch geplant? Wenn nein → löschen.
3. **Constants.Notifications** → Prüfen: War für Push/Local-Notifications gedacht? Wenn nicht → entfernen.

**Keine automatischen Löschungen** – dieser Report dient als Entscheidungsgrundlage.