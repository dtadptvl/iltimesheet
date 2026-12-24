# AGENTS.md — Working Contract for IL Timesheet

## 1. Product Context
- **Application**: **IL Timesheet** (V1) — native iOS SwiftUI application for single-operator workforce attendance, equipment assignment, weekly payroll, and reporting.
- **Language & Appearance**: Vietnamese UI throughout (`Asia/Ho_Chi_Minh` timezone), native Light Mode and Dark Mode, blue primary accent, flat minimal deep-navy app icon with a white clock + checkmark (no text).
- **Operator Model**: Single operator (the product owner). Workers do not install or log into the app.
- **Target Delivery**: Unsigned ARM64 `.ipa` built on the owner's Intel MacBook Pro (macOS 15.7.9 Sequoia) for subsequent owner signing/sideloading onto iPhone 16 Pro Max (iOS 27.0). No App Store publication required.
- **Backend**: Private Google Sheets spreadsheet (no separate VPS/server), accessed via Google Sheets API v4 (and Drive API v3 for read-only report sharing) using OAuth 2.0 PKCE (`ASWebAuthenticationSession` + iOS Keychain). Offline-first with bidirectional sync.

## 2. Mandatory Startup Protocol (Read Before Substantive Work)
Before making any substantive code, backend, or documentation changes in a fresh session, every agent MUST read:
1. `PLAN.md` — scope, architecture, milestones, acceptance criteria, and remaining work.
2. `STATE.md` — verified status, test results, current branch/commits, blockers, and exact next steps.
3. `DECISION.md` — confirmed product rules, material technical decisions, and tradeoffs.

## 3. Repository & Git Workflow
- Repository: `https://github.com/dtadptvl/iltimesheet` (public, default branch `main`).
- Make clean, atomic, meaningful commits. Never force-push or overwrite unrelated history.
- Update `STATE.md` after meaningful milestones and before ending or handing off a session.
- Update `PLAN.md` and `DECISION.md` whenever discoveries or architecture changes materially affect the plan or recorded decisions.
- Never mark unverified work as complete in `STATE.md`.

## 4. Security, Privacy & Data Protection Constraints
- **This repository is PUBLIC.**
- **NEVER commit**:
  - Real worker names, birth years, attendance records, equipment logs, or payroll data.
  - Real Google Spreadsheet IDs, OAuth client secrets, access/refresh tokens, Keychain exports, `.xlsx`/`.csv` production files, or `Config/Local.xcconfig`.
  - Signing certificates, provisioning profiles, or personal Apple IDs.
- Use **synthetic Vietnamese fixtures only** for automated tests, sample data, previews, and screenshots.
- Private configuration (`Config/Local.xcconfig`, local spreadsheet imports, backups) must stay strictly outside Git (enforced by `.gitignore`).
- Keep the Google Sheets backend strictly private to the owner's Google account. Never enable anonymous write access or embed privileged credentials in the IPA.

## 5. Architecture & Engineering Standards
- Keep core business logic (payroll engine, session parser, Vietnamese diacritic-insensitive search, equipment/session validators, sync & conflict engine, reporting reconciliation, CSV/XLSX export, backup/restore) inside a pure Swift package (`ILTimesheetCore`) so it can be exhaustively unit-tested with `swift test` and shared cleanly with the iOS SwiftUI app target.
- Use **exact integer-minute arithmetic** for all duration and payroll calculations. Never use floating-point math for wages or rounding.
- Prefer Apple-native frameworks (`SwiftUI`, `SwiftData`/SQLite/JSON durable store, `AuthenticationServices`, `CryptoKit`, `Security` Keychain, `Network` `NWPathMonitor`, `UniformTypeIdentifiers`) with zero unnecessary third-party dependencies.
- Support hundreds of workers smoothly (lazy lists, indexed lookups, fast bulk actions, clean SwiftUI state).

## 6. Build & Verification Expectations
- Core logic tests: `swift test` (in `Packages/ILTimesheetCore`) — must pass 100%, including all payroll boundary examples, parser cases, overlap detection, conflict handling, and 300-worker scale benchmarks.
- iOS app build & simulator tests: `xcodebuild` for iOS Simulator and generic iOS ARM64 (`CODE_SIGNING_ALLOWED=NO`).
- Visual inspection: launch and inspect rendered Vietnamese UI (Light & Dark modes) on an iOS Simulator.
- Backend verification: verify live Google Sheets provisioning, protected ranges, offline-to-online sync, bidirectional sheet-to-app editing, conflict handling, unauthorized access rejection (HTTP 401/403), and reinstall recovery.
- Final IPA verification: verify reproducible unsigned ARM64 IPA script, inspect `Info.plist` (`CFBundleDisplayName`, `CFBundleIdentifier`, version), binary architecture (`lipo -info` / `file` showing `arm64`), and unsigned status (`codesign`).

## 7. Resuming Work in a Fresh Session
1. Run `git status`, `git log -n 5`, and read `STATE.md`, `PLAN.md`, `DECISION.md`.
2. Verify toolchain readiness (`xcode-select -p`, `xcodebuild -version`, `swift --version`, auth status).
3. Check the **Blockers & Pending Human Actions** and **Exact Next Steps** sections of `STATE.md`.
4. Continue autonomous execution on unblocked milestones while keeping `STATE.md` accurate.
