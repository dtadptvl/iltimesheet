# STATE.md — Current Project State

Last updated: 2026-12-24 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M6 — Final Integrity Repairs & Release Candidate (Build 2) — All 4 P1 findings + minor improvements implemented, unit/integration tested, deployed to MiniPC, and verified independently off-MiniPC; pushing final commits for CI Build `2` IPA & Telegram delivery.
- **Completed & Verified in M6**:
  - **P1-A (Historical per-session editing & equipment history preservation)**:
    - Added `EditSingleSessionSheet` in `App/ILTimesheet/Views/AttendanceTabView.swift` for direct per-session editing (start/end time, overnight, equipment, site, notes).
    - Hardened `AttendanceService.saveDaySessionsFromText`, `upsertStructuredSession`, and `deleteSession` with `syncHistoricalEquipmentAssignment` and `DomainError.ambiguousMultiEquipmentTextEdit` so distinct historical equipment codes & sites are never overwritten by a single default, unaffected sessions retain stable IDs/revisions, and active custody held by another worker is never released.
  - **P1-B (Non-stalling foreground sync scheduler)**:
    - Implemented `SyncCoordinator` (`Packages/ILTimesheetCore/Sources/ILTimesheetCore/Sync/SyncScheduler.swift`) and wired `AppStore`, `ILTimesheetApp`, `MainTabView`, and `SettingsAndSyncSheet`.
    - Removes the 3-pass stall cap (verified across 5+ consecutive delayed sync passes), recovers automatically from transient MiniPC outages via bounded exponential backoff (`5s, 15s, 30s, 60s, 120s`) even without `NWPathMonitor` changes, prevents overlapping workers, and halts retries immediately on `401` revocation or unresolved conflicts.
  - **P1-C (Cross-record conflict resolution)**:
    - Updated `backend/server/src/sync.mjs`, `DomainModels.swift`, `SelfHostedSyncEngine.swift`, and `SettingsAndSyncSheet.swift` to classify `same_record_revision`, `business_rule_cross_record`, `rejected_local_creation`, and `invalid_remote_payload`.
    - Cross-record conflicts never borrow another record's revision, present only valid resolution choices, remove rejected local sessions/payments + orphaned `EquipmentAssignment` rows + pending mutations on discard, and record full discarded payloads in `auditLog`.
  - **P1-D (Independent off-MiniPC R2 disaster recovery) & Minor Improvements**:
    - Upgraded `backup-il-timesheet.sh` & `restore-il-timesheet.sh` to **AES-256-CBC (PBKDF2) + Encrypt-then-MAC HMAC-SHA256** (verified 1-byte ciphertext tamper rejected before decryption).
    - Stored independent recovery material in the owner's encrypted **macOS Login Keychain** (`com.dtadptvl.iltimesheet.dr.passphrase` & `com.dtadptvl.iltimesheet.dr.r2`) and proved zero-MiniPC-access restoration directly on macOS Sequoia for both the live production R2 backup and an isolated non-empty reconciliation fixture (`320 min`, `135,000 VND`, `["IL-001", "IL-008", "IL-015"]`, `integrity: ok`).
    - Verified R2 least-privilege: `il-timesheet-backups` returns `200 OK`; `mapdrawer-backups` and `reunion-fund-prod-media` return `403 Access Denied`.
    - Removed hardcoded `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` from `scripts/generate_xcodeproj.py` so `Config/Default.xcconfig` (`1.0.0`, Build `2`) is the single authoritative version source.
    - Deployed updated backend to `minipc-il-timesheet` (tagged `il-timesheet:rollback` first; production DB untouched; all existing MiniPC services verified healthy).

## 2. Actual Test Results
- `swift test` (`Packages/ILTimesheetCore`): **24/24 tests PASS** (`0.612s`, zero compiler warnings).
- `npm test` (`backend/server`): **3/3 integration suites PASS** (`532ms`, 0 vulnerabilities).
- Independent MacBook R2 DR restore + payroll reconciliation + HMAC tamper rejection + R2 least-privilege audit: **ALL PASS**.
- Live HTTPS production checks (`https://il.esma.eu.org/health/live: 200`, `/health/ready: 200`, `/: 404`, unauth pull: `401`) + deployed container cross-record conflict check + existing MiniPC services check: **ALL PASS**.

## 3. Remaining / Next Steps
- Push final commits to `dtadptvl/minipc` and `dtadptvl/iltimesheet`.
- Watch GitHub Actions `macos-15` CI build for Build `2` (`CFBundleVersion = 2`), verify IPA metadata/architecture/unsigned/SHA-256 + Simulator screenshots, and deliver Build `2` IPA via Telegram (`telegram.env`).
- Physical iPhone 16 Pro Max (iOS 27.0) on-device acceptance checks remain owner-only.
