# PLAN.md — IL Timesheet V1 Implementation Plan

## 1. Objective & Scope
Deliver a production-usable native iOS SwiftUI attendance, equipment assignment, payroll, and reporting application (**IL Timesheet**) for a single operator (product owner), backed by a private Google Sheets workbook with offline-first bidirectional sync, plus an unsigned ARM64 `.ipa` deliverable.

### Core V1 Feature Set
1. **Four Primary Tabs (Vietnamese UI, Light/Dark Mode, Blue Accent)**:
   - `Chấm công` (Daily attendance: real-time check-in/out, bulk check-in/out, manual text entry + structured editor, equipment assignment/return/change, work-site selection, incomplete warnings, daily totals & pay).
   - `Nhân công` (Worker directory: `Họ và tên · Năm sinh`, UUID primary key, diacritic-insensitive search, duplicate warning without hard block, inline add/edit, worker attendance/equipment/payroll history, reusable equipment & site directories).
   - `Trả lương` (Weekly Mon–Sun payroll review, paid/unpaid/partial payments, bulk pay, duplicate-payment protection, incomplete attendance warnings, post-payment correction adjustments without mutating historical payment records).
   - `Báo cáo` (Weekly, Monthly, Quarterly, Annual, Custom range reports; worker & site filters; unique workers, total duration, attendance days, total payroll, paid, outstanding, incomplete warnings, time-series breakdowns; Google Sheets report link; native iOS Share Sheet; CSV and XLSX export).
2. **Mandatory Payroll Rules (`Asia/Ho_Chi_Minh`)**:
   - Independent daily calculation per worker, aggregating all sessions across equipment & sites on that calendar day before choosing the rate tier.
   - `< 480` minutes (`< 8h`): `25,000 VND/hour`.
   - `>= 480` minutes (`>= 8h`): `30,000 VND/hour` for the entire day.
   - Always round daily wage **upward** to nearest multiple of `5,000 VND` using exact integer arithmetic: `ceil(minutes * rate / (60 * 5000)) * 5000` (with `0 min -> 0 VND`).
   - Weekly wage = sum of rounded daily wages (Mon–Sun). Never apply daily 8h threshold to weekly hours; never round individual sessions.
   - Versioned payroll rules (`PayrollRule`) so future rate changes preserve historical calculations.
3. **Google Sheets Backend & Bidirectional Sync**:
   - Private Google Spreadsheet owned by the user (no VPS/server).
   - OAuth 2.0 PKCE (`ASWebAuthenticationSession` + `CryptoKit` + iOS Keychain) using Google Sheets API v4 & Google Drive API v3 (for read-only report snapshot sharing).
   - Durable local persistence (atomic SQLite/JSON journal + pending mutation queue + local backup/restore).
   - Human-readable editable `Chấm công tuần` tab + `Báo cáo tuần` tab + protected structured tabs (`_Workers`, `_Equipment`, `_Sites`, `_Sessions`, `_Payments`, `_Settings`, `_AuditLog`).
   - Bidirectional sync with validation of spreadsheet edits, explicit conflict resolution UI (never silent overwrite of unsynced edits), idempotent retries, and reinstall recovery.
4. **Data Protection, Backup & Optional Import**:
   - Private runtime importer for the owner's existing weekly `.xlsx` attendance file (never committed to Git), preserving incomplete sessions.
   - Local JSON backup/restore (including unsynced offline changes) via iOS Files / Share Sheet.
5. **Out of Scope for V1**:
   - Worker-facing app, multi-operator accounts, GPS/FaceID/QR attendance, subscriptions, ads, App Store publication.

## 2. Technical Approach & Toolchain
- **Host Build Machine**: Intel MacBook Pro (Core i7-8750H, 16 GB RAM, 185 GiB free), macOS 15.7.9 Sequoia (x86_64).
- **Target Device**: iPhone 16 Pro Max, iOS 27.0 (ARM64).
- **Selected Xcode Toolchain**: **Xcode 26.3** (latest universal x86_64/arm64 Xcode officially supporting macOS Sequoia 15.6–15.7.9, carrying iOS 26 SDK) or **Xcode 16.4** (iOS 18.5 SDK fallback). Deployment target: **iOS 17.0** (runs forward-compatibly on iOS 18, 26, and 27.0 while ensuring full SwiftUI stability and compatibility with either Xcode 16.4 or 26.3).
- **Project Structure**:
  - `Packages/ILTimesheetCore/` — Pure Swift 6 package (models, exact integer payroll engine, session text parser, Vietnamese diacritic search, overlap/equipment validators, reporting & reconciliation engine, sync/conflict engine, Google Sheets API v4 client, CSV/XLSX exporter, private XLSX importer, backup/restore).
  - `App/ILTimesheet/` — Native SwiftUI iOS application, asset catalog (deep navy + white clock/checkmark icon), Keychain OAuth PKCE manager, durable local store, 4-tab UI, sync & conflict resolution UI, settings & backup UI.
  - `ILTimesheet.xcodeproj` — Reproducible Xcode project referencing `ILTimesheetCore` and `App/ILTimesheet`.
  - `backend/google-sheets/` — Sheet schema specification, provisioning & live verification scripts, optional Apps Script helper, setup/recovery docs (zero secrets).
  - `scripts/` — Reproducible `build_unsigned_ipa.sh` and verification scripts.
  - `docs/` — Concise owner-facing usage, sideloading, and recovery guide (in Vietnamese & English).

## 3. Implementation Milestones
- **M0 — Environment Discovery, Preflight Checklist & Project Memory** *(In Progress)*
  - Verify hardware, macOS, Xcode/SDK availability, GitHub repo, Google auth, local assets.
  - Create `AGENTS.md`, `PLAN.md`, `STATE.md`, `DECISION.md`, `.gitignore`.
  - Present consolidated owner-only action checklist upfront.
- **M1 — Core Domain & Business Rules (`ILTimesheetCore`)**
  - Models (`Worker`, `Equipment`, `WorkSite`, `AttendanceSession`, `PaymentRecord`, `PayrollRule`, `AuditEvent`, `SyncConflict`).
  - Exact integer payroll engine + all 11 acceptance boundary tests + weekly tests + versioned rules.
  - Flexible multi-session parser (`6h-9h30, 10h-11h, 11h30-12h15`, colons, slashes, spaces, incomplete single-time detection, midnight-crossing policy).
  - Overlap validation, equipment conflict prevention, Vietnamese diacritic-insensitive search, duplicate worker detection.
  - Reporting engine (Week/Month/Quarter/Year/Custom, worker & site filters, multi-site same-day daily-threshold reconciliation) + CSV & native XLSX exporter + private `.xlsx` importer + backup/restore.
  - Scale test with 300 workers & thousands of sessions.
- **M2 — Persistence, Offline Queue & Google Sheets Bidirectional Sync Engine**
  - Durable local store (atomic persistence + schema migration safety across upgrades + edit history log).
  - Google Sheets API v4 & Drive API v3 REST client + OAuth 2.0 PKCE + Keychain token storage.
  - Bidirectional sync engine: push local mutations idempotently, pull structured + human-editable `Chấm công tuần` edits, validate sheet edits, surface explicit conflicts, recover cleanly after reinstall.
  - Comprehensive mock + live integration tests (including unauthorized 401/403 rejection).
- **M3 — App Icon & Native SwiftUI iOS Application**
  - Generate deep navy flat minimal clock + checkmark app icon (`1024x1024` + full `AppIcon.appiconset`).
  - Implement all 4 tabs (`Chấm công`, `Nhân công`, `Trả lương`, `Báo cáo`) + Settings/Sync/Backup/Import/Conflict sheets in clean Vietnamese SwiftUI (Light & Dark modes, blue accent, one-handed speed, bulk actions).
- **M4 — Google Backend Provisioning & Live Verification**
  - Configure Google Cloud OAuth iOS Client ID (Testing mode for owner) and provision the private Google Spreadsheet with tabs, formulas, formatting, and range protections.
  - Optionally import owner's existing local `.xlsx` file privately at runtime (if confirmed).
  - Verify live bidirectional sync, conflict handling, unauthorized rejection, and read-only report sharing.
- **M5 — Xcode Build, Simulator UI Verification & Unsigned ARM64 IPA Packaging**
  - Generate & verify `ILTimesheet.xcodeproj`.
  - Run full XCTest suite and build for iOS Simulator; launch simulator and inspect Light/Dark UI across all 4 tabs.
  - Build unsigned ARM64 `.ipa` via `scripts/build_unsigned_ipa.sh` and inspect bundle metadata, architecture (`arm64`), and unsigned state.
- **M6 — Documentation, Git Push & Final Report**
  - Write concise owner-facing usage/sideloading/recovery guide and physical-device acceptance checklist.
  - Update `STATE.md`, `DECISION.md`, `PLAN.md`, commit cleanly, push to `https://github.com/dtadptvl/iltimesheet`, and deliver final report.

## 4. Acceptance Criteria
- All 11 daily payroll examples + weekly example pass with exact integer math.
- Parser accurately parses `6h-9h30, 10h-11h, 11h30-12h15` → 3 sessions, `5h15`, and flags invalid/incomplete times without inventing times.
- Duplicate worker names distinguished via `Họ và tên · Năm sinh` and UUID primary keys; diacritic-insensitive search works.
- Equipment assignment prevents concurrent active conflicts, supports temporary breaks while retaining equipment, and preserves history.
- Post-payment attendance corrections preserve historical payment records and display exact adjustments/balances.
- Multi-site same-day attendance aggregates before applying the 8h threshold; report totals reconcile with underlying records.
- Live private Google Sheets backend supports offline capture, automatic/manual sync, bidirectional spreadsheet editing, protected computed/ledger fields, conflict UI, idempotent retries, unauthorized access rejection, and reinstall recovery.
- Unsigned ARM64 `.ipa` builds reproducibly, verified for display name (`IL Timesheet`), architecture (`arm64`), version, bundle ID, and unsigned state.
- Zero real personal data or secrets in Git, docs, logs, or IPA.

## 5. Verification Strategy
1. Automated `swift test` suite covering every business rule, edge case, sync conflict scenario, and 300-worker performance workload.
2. Live Google Sheets API integration verification against the owner's private spreadsheet (and negative auth tests).
3. Xcode build + iOS Simulator launch & screenshot/UI inspection in Light & Dark modes.
4. IPA inspection (`unzip`, `plutil`, `lipo -info` / `file`, `codesign -dv`).
5. Explicit owner-executable physical-device checklist for iPhone 16 Pro Max (iOS 27.0) signing, sideloading, and on-device OAuth verification.
