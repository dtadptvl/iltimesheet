# STATE.md — Current Project State

Last updated: 2026-12-24 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M8 — Production Data Import & Worker Name Capitalization UX (**v1.0.0 Build 4**) — **COMPLETED, VERIFIED & DELIVERED**.
- **Completed & Verified in M8**:
  - **Production Attendance Import (Private, Non-Sensitive Summary)**:
    - Pre-import HMAC-SHA256 R2 backup (`20261224T073428Z`) and post-import HMAC-SHA256 R2 backup (`20261224T073625Z`) verified `ok: true`.
    - Imported via supported production sync API (`POST https://il.esma.eu.org/api/v1/sync/push`): reused 1 existing active worker profile unambiguously, created 15 new workers and 42 sessions (27 completed, 15 unresolved start-only `incomplete` sessions; zero fabricated equipment, assignments, sites, or payments; `seq` advanced `6 -> 63`).
    - Verified duplicate prevention (re-run matcher: `0` ops; raw replay: `57/57` `duplicate`, `latestSeq` unchanged at `63`), incremental pull from `seq = 6` (`57` changes ready for the already-paired iPhone without reinstall/re-pair), Swift `ILTimesheetCore` decoding + exact payroll reconciliation (`1,715 min` / `730,000 VND`, `2,715 min` / `1,145,000 VND` provisional, `4,430 min` / `1,875,000 VND` total), unresolved-session completion recalculation, SQLite `foreign_key_check = []` & `integrity_check = ok`, and immediate revocation (`401`) of the temporary import token.
  - **Worker Name Capitalization UX**:
    - Added `.textInputAutocapitalization(.words)` + IME-safe paste normalization (`VietnameseSearch.normalizePastedWorkerName`) to both `WorkerEditorSheet` (create & edit) and `AddAttendanceSheet` (inline worker creation), plus all-lowercase save normalization (`VietnameseSearch.normalizeWorkerNameOnSave`) in `AttendanceService.createWorker` / `updateWorker` while preserving Vietnamese diacritics, cursor stability, and intentional mixed-case edits.
    - Incremented `CURRENT_PROJECT_VERSION` to `4` in `Config/Default.xcconfig` (`MARKETING_VERSION = 1.0.0`, `com.dtadptvl.iltimesheet`).

## 2. Repositories, Commits & Build Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Build 4 implementation commit (built in CI): `6ac4f38393d3946093ac940521c5fc77a32e9536`
- **MiniPC Infrastructure Repo (`dtadptvl/minipc`, `main`)**:
  - Unchanged at verified DR commit: `30ef8398f5bd4a4734336428aeb93ee09d21b519`
- **GitHub Actions CI Run**: `51538195146` (`macos-15`, **SUCCESS** in 8m53s — 26 Swift Core tests, 5 Node/SQLite integration suites, iOS Simulator build & Light/Dark screenshots, unsigned ARM64 IPA packaging).
- **Verified Build 4 Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: `1.0.0` / **`4`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `1,325,160 bytes` (`1.26 MiB`)
  - SHA-256: `50cc6c66ec1f40829ee70261e5ef4c4437c18688e1b5d9b1d38911142f7c0929`
- **Telegram Delivery**: **SUCCESS** (`ok: true`, `message_id: 84`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 1325160`).

## 3. Actual Test Results
- `swift test` (`Packages/ILTimesheetCore`): **26/26 tests PASS** (`0.633s`, zero compiler warnings — including synthetic Vietnamese capitalization, paste, IME safety, intentional edit preservation, and search/duplicate regression tests).
- `npm test` (`backend/server`, real SQLite): **5/5 integration suites PASS** (`728ms`, 0 vulnerabilities).
- Production incremental sync + Swift `ILTimesheetCore` decode + payroll reconciliation + unresolved-session edit recalculation: **ALL PASS** (`ALL_SWIFT_PRECONDITIONS_PASSED=true`).
- Public-repo PII & secret audit: **ZERO_PII_OR_SECRET_MATCHES**.

## 4. Remaining Owner-Only Physical-Device Checks
- Open IL Timesheet on your already-paired iPhone and allow normal incremental sync (`seq 6 -> 63`) to pull the 16 workers and 42 sessions without reinstalling or re-pairing, then confirm unresolved `13h` sessions on 24/12/2026 are cleanly editable.
- Sign and install Build 4 (`ILTimesheet-unsigned.ipa`, Telegram message `#84`) over your existing installation and verify native Vietnamese keyboard auto-capitalization (first character, after each space, Telex/VNI IME typing, pasted lowercase names, and intentional edits) on both worker creation/editing and inline worker creation.
