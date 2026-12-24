# STATE.md — Current Project State

Last updated: 2026-12-24 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M6 — Final Integrity Repairs & Release Candidate (**v1.0.0 Build 2**) — **COMPLETED & DELIVERED**.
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

## 2. Repositories, Commits & Build Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - P1 implementation commit: `9e4cfa2bcbf3dd0fda7542d97283aed1acd8e355`
  - Build 2 release candidate commit: `7c8958bf32baf158c92a511bfa024b3cd25f08b1` (`Make SyncRunOutcome.init public for AppStore module access`)
- **MiniPC Infrastructure Repo (`dtadptvl/minipc`, `main`)**:
  - HMAC-SHA256 DR & macOS restore commit: `30ef8398f5bd4a4734336428aeb93ee09d21b519`
- **GitHub Actions CI Run**: `51521988897` (`macos-15`, **SUCCESS** in 7m8s — Swift Core tests, Node/SQLite tests, iOS Simulator build & Light/Dark screenshots, unsigned ARM64 IPA packaging).
- **Verified Build 2 Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: `1.0.0` / **`2`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `1,319,985 bytes` (`1.26 MiB`)
  - SHA-256: `75ebe74c6e8abde616c108a2f9f7fa1e28647084bac7d8655ba3cf4f2a7d3037`
- **Telegram Delivery**: **SUCCESS** (`ok: true`, `message_id: 82`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 1319985`).

## 3. Actual Test Results
- `swift test` (`Packages/ILTimesheetCore`): **24/24 tests PASS** (`0.617s`, zero compiler warnings).
- `npm test` (`backend/server`): **3/3 integration suites PASS** (`514ms`, 0 vulnerabilities).
- iOS Simulator Light & Dark Mode rendering (`01_attendance_light.png`..`06_payroll_dark.png`): **VERIFIED** via CI run `51521988897`.
- Independent MacBook R2 DR restore + payroll reconciliation + HMAC tamper rejection + R2 least-privilege audit: **ALL PASS**.
- Live HTTPS production checks (`https://il.esma.eu.org/health/live: 200`, `/health/ready: 200`, `/: 404`, unauth pull: `401`) + deployed container cross-record conflict check + existing MiniPC services check: **ALL PASS**.

## 4. Remaining Owner-Only Actions (Unverified)
- Physical iPhone 16 Pro Max (iOS 27.0) signing/sideloading of `ILTimesheet-unsigned.ipa` (v1.0.0 Build 2), initial device pairing over Wi-Fi/4G/5G without VPN/Tailscale, offline edit + automatic sync recovery check, per-session edit UI check, Keychain persistence across restarts, and native Share Sheet CSV/XLSX export.
- Optional recommended operational hygiene: copy the recovery passphrase from macOS Keychain (`com.dtadptvl.iltimesheet.dr.passphrase`) into a physical offline backup or password manager so disaster recovery also survives simultaneous loss of both the MiniPC and MacBook Pro.
