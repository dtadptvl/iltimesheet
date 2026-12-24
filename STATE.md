# STATE.md — Current Project State

Last updated: 2026-12-24 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M8 — Production Data Import & Worker Name Capitalization UX (**v1.0.0 Build 4**) — Production import completed & verified (with zero PII stored in repo), worker name capitalization UX implemented and unit-tested; pushing Build 4 commit to trigger CI IPA build and Telegram delivery.
- **Completed & Verified in M8**:
  - **Production Attendance Import (Private, Non-Sensitive Summary)**:
    - Pre-import HMAC-SHA256 R2 backup (`20261224T073428Z`) and post-import HMAC-SHA256 R2 backup (`20261224T073625Z`) verified `ok: true`.
    - Imported via supported production sync API (`POST https://il.esma.eu.org/api/v1/sync/push`): reused 1 existing active worker profile unambiguously, created 15 new workers and 42 sessions (27 completed, 15 unresolved start-only `incomplete` sessions; zero fabricated equipment, assignments, sites, or payments; `seq` advanced `6 -> 63`).
    - Verified duplicate prevention (re-run matcher: `0` ops; raw replay: `57/57` `duplicate`, `latestSeq` unchanged at `63`), incremental pull from `seq = 6` (`57` changes ready for the already-paired iPhone without reinstall/re-pair), Swift `ILTimesheetCore` decoding + exact payroll reconciliation (`1,715 min` / `730,000 VND`, `2,715 min` / `1,145,000 VND` provisional, `4,430 min` / `1,875,000 VND` total), unresolved-session completion recalculation, SQLite `foreign_key_check = []` & `integrity_check = ok`, and immediate revocation (`401`) of the temporary import token.
  - **Worker Name Capitalization UX**:
    - Added `.textInputAutocapitalization(.words)` + IME-safe paste normalization (`VietnameseSearch.normalizePastedWorkerName`) to both `WorkerEditorSheet` (create & edit) and `AddAttendanceSheet` (inline worker creation), plus all-lowercase save normalization (`VietnameseSearch.normalizeWorkerNameOnSave`) in `AttendanceService.createWorker` / `updateWorker` while preserving Vietnamese diacritics, cursor stability, and intentional mixed-case edits.
    - Incremented `CURRENT_PROJECT_VERSION` to `4` in `Config/Default.xcconfig` (`MARKETING_VERSION = 1.0.0`, `com.dtadptvl.iltimesheet`).

## 2. Repositories, Commits & Build Provenance
- **Previous Build 3 Baseline**: `dtadptvl/iltimesheet@f839d25` (CI Run `51528524630`, Telegram `message_id: 83`), `dtadptvl/minipc@30ef839`.
- **Build 4 Release Candidate**: Pushing to `dtadptvl/iltimesheet` (`main`) now.

## 3. Actual Test Results
- `npm test` (`backend/server`, real SQLite): **5/5 integration suites PASS** (`659ms`, including Tests A, B, C, D, direct SQLite FK constraint check, and v1→v2 orphan quarantine migration).
- `swift test` (`Packages/ILTimesheetCore`): **25/25 tests PASS** (`0.603s`, zero warnings).
- Real Swift `SelfHostedSyncEngine` ↔ Real Node/Fastify/SQLite HTTP E2E (`liveSQLiteAssignmentIntegrityEndToEnd`): **PASS** (`0.104s`, post-test SQLite assertions: `sessionsCount: 1, assignmentsCount: 1, orphanAssignments: 0, fkCheck: [], integrityCheck: ok`).
- Live MiniPC deployed container Test A/B + HTTPS (`live:200, ready:200, root:404, unauth_pull:401, monitor:200`) + existing services check: **ALL PASS**.

## 4. Remaining Owner-Only Actions (Unverified)
- Physical iPhone 16 Pro Max (iOS 27.0) signing/sideloading of `ILTimesheet-unsigned.ipa` (v1.0.0 Build 3), initial device pairing over Wi-Fi/4G/5G without VPN/Tailscale, offline edit + automatic sync recovery check, per-session edit UI check, Keychain persistence across restarts, and native Share Sheet CSV/XLSX export.
- Optional recommended operational hygiene: copy the recovery passphrase from macOS Keychain (`com.dtadptvl.iltimesheet.dr.passphrase`) into a physical offline backup or password manager so disaster recovery also survives simultaneous loss of both the MiniPC and MacBook Pro.
