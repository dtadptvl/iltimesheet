# STATE.md — Current Project State

Last updated: 2026-12-23 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M0 — Environment Discovery, Persistent Project Memory & Upfront Owner Preflight Checklist.
- **Completed & Verified**:
  - Verified local hardware & OS: Intel Core i7-8750H (x86_64), 16 GB RAM, 185 GiB available disk space, macOS 15.7.9 Sequoia (Build 24G830).
  - Verified installed developer tools: Apple Command Line Tools 16.4 (`Swift 6.1.2`, `git 2.39.5`, `python3 3.9.6`). **Xcode.app is NOT installed** (`xcodebuild` and `simctl` unavailable).
  - Verified Xcode compatibility for Intel Mac + macOS 15.7.9 Sequoia: **Xcode 26.3** (iOS 26 SDK, universal binary) or **Xcode 16.4** (iOS 18.5 SDK) are compatible; Xcode 26.4+ and Xcode 27+ are incompatible with Sequoia/Intel.
  - Verified GitHub repository `https://github.com/dtadptvl/iltimesheet`: exists, public, empty (`size: 0`), default branch `main`.
  - Verified local Git/GitHub/Google auth state: none configured locally (no `gh`, no SSH keys, no macOS Keychain GitHub credential, no `gcloud`/`clasp`, no Antigravity plugins connected).
  - Detected an existing local attendance spreadsheet in `~/Downloads/` (weekly `.xlsx` file; inspected schema/formulas only — zero real data stored in repo).
  - Confirmed no local reference app icon image found in workspace, Desktop, Downloads, Documents, or Pictures root.
  - Initialized local Git repository (`main` branch, `origin` set to `https://github.com/dtadptvl/iltimesheet.git`).
  - Created `.gitignore`, `AGENTS.md`, `PLAN.md`, `STATE.md`, `DECISION.md`.

## 2. Branch & Commits
- Local branch: `main` (uncommitted initial project memory files; waiting for git author identity / auth before pushing).
- Remote `origin/main`: empty.

## 3. Build & Deployment Status
- Pure Swift core (`swift test`): not yet created (ready to build immediately using installed Swift 6.1.2 CLT).
- iOS Xcode build & Simulator: **Blocked** pending Xcode installation (`Xcode 26.3` or `Xcode 16.4`) + `xcode-select` + license acceptance + iOS Simulator runtime.
- Google Sheets backend: **Blocked** pending owner Google account authorization & Google Cloud iOS OAuth Client ID setup.
- Unsigned ARM64 IPA: not yet built (requires Xcode iOS SDK).

## 4. Actual Test Results
- None executed yet (M0 discovery phase).

## 5. Known Defects & Limitations
- None yet.

## 6. Blockers & Pending Human Actions
1. **Xcode Installation (Required for iOS build, Simulator & IPA)**: Owner must download and install **Xcode 26.3** (recommended) or **Xcode 16.4** from Apple Developer Downloads (Mac App Store pushes Xcode 27, which cannot run on Sequoia/Intel), move to `/Applications/Xcode.app`, select it, accept license, and install the iOS Simulator runtime.
2. **GitHub Authentication**: Connect the Antigravity GitHub plugin (or sign in via `gh` / macOS Keychain / SSH) and confirm desired Git commit author name/email.
3. **Google Sheets, Drive & Cloud OAuth Authorization**: Connect Antigravity Google Sheets & Google Drive plugins (for private workbook provisioning/testing) and sign into Google Cloud Console to enable Sheets/Drive APIs and create an iOS OAuth 2.0 Client ID (Testing mode with owner's email).
4. **Confirmation on Existing Local Spreadsheet & App Icon**: Confirm whether to import the local weekly `.xlsx` attendance file into the private Google Sheet at runtime, and whether any local app icon reference image exists elsewhere (otherwise recreate from spec).
5. **Physical Device Actions (Final Stage Only)**: Sideloading, signing, and verifying the unsigned ARM64 IPA on the owner's iPhone 16 Pro Max (iOS 27.0).

## 7. Exact Next Steps
1. Present consolidated upfront human-action checklist and marketplace plugin cards to the owner.
2. Begin autonomous implementation of M1 (`ILTimesheetCore` models, exact payroll engine, parser, validators, reporting, XLSX/CSV export, private XLSX importer, unit tests via `swift test`) and M3 app icon & SwiftUI source files immediately once the owner confirms/starts their checklist items (does not need to wait for Xcode download to finish).
3. Provision & verify private Google Sheets backend once Google authorization is available.
4. Build, simulator-test, and package the unsigned ARM64 IPA once Xcode is installed.

## 8. Artifact Locations
- Repository root: `/Users/thienmacgaming/Documents/IL timesheet`
- Unsigned IPA output (planned): `dist/ILTimesheet-unsigned.ipa` (gitignored; final local delivery path reported upon build).
