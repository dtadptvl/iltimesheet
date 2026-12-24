# STATE.md — Current Project State

Last updated: 2026-12-24 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M13 — IL Timesheet V2 Shift Persistence, Checkout Safety & Overnight Integrity (**v2.0.0 Build 9**) — **COMPLETED, DEPLOYED TO MINIPC (SCHEMA v3), VISUALLY VERIFIED ON LOCAL SIMULATOR, BUILT LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M13 (Build 9)**:
  - **P1-1 Durable Synchronized Evening Shift Schedules (`ShiftScheduleConfig`)**:
    - Upgraded `backend/server` SQLite schema to **`SCHEMA_VERSION = 3`** adding `shift_schedules` (`work_date UNIQUE`, `evening_start_minute`, `evening_end_minute`, optimistic `revision`, `applied_operations` idempotency, cross-record `work_date` conflict detection, and Build 8 pull capability guard `?capabilities=shift_schedules` so un-upgraded Build 8 devices never fail JSON decoding).
    - Added `.shiftSchedule` across `SyncMutationEntity`, `AttendanceService.setEveningShiftSchedule`, `SelfHostedSyncEngine`, `AppStore`, and `LocalDatabaseStore` (schema `3 -> 4` auto-enqueues any pre-existing Build 8 device-local schedules on upgrade).
  - **P1-2 Future Checkout Prevention**:
    - Enforced minute-level `AttendanceService.isFutureMinute(_:relativeTo:)` (`Asia/Ho_Chi_Minh`) across `endRealTimeSession`, `bulkCheckOut` (isolating invalid overrides without corrupting valid workers), `upsertStructuredSession`, `saveDaySessionsFromText`, and `ShiftEngine.checkoutPreview`. Rejected future checkouts mutate zero sessions, release zero equipment, and enqueue zero sync mutations.
    - Updated `DSTimeChoiceControl` (`allowFuture: false`), `ShiftCheckOutSheet`, `BulkShiftCheckOutSheet`, and `EditSingleSessionSheet` to disable unavailable future standard checkout times, clamp custom pickers to `...now`, and explain the reason in plain Vietnamese.
  - **P1-3 Full 4-Hour Overnight Evening Shifts**:
    - Removed `min(1440, ...)` truncation in `ShiftScheduleConfig`, `AttendanceService.setEveningShiftSchedule`, and `EveningShiftConfigSheet` so evening shifts starting after 20:00 preserve their full 240-minute standard window (`20:30–00:30 (+1 ngày)`, `21:00–01:00 (+1 ngày)`).
    - Added backward-compatible `AttendanceSession.shiftDate` (`effectiveShiftDate = shiftDate ?? workDate`) and propagated `shift` + `shiftDate` across all midnight-split segments in `endRealTimeSession` and `upsertStructuredSession`.
    - Updated `ShiftEngine` and `ReportingEngine` to aggregate operational shifts by `effectiveShiftDate` (1 participating worker, 240m completed, 0 break across midnight, 0 net adjustment; never double-counted on next day) while preserving exact calendar-day `PayrollEngine` allocation (`210m` day 1 + `30m` day 2, including across Mon–Sun payroll week boundaries).

## 2. Repositories, Commits & Build Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous V2 (`2.0.0`, Build 8) implementation commit: `ce3691949cb0705140d59ef6be67be22f84eeb5e` (`STATE.md` commit `bd3c5c30339517f87f2038c7f47a9a934af8ac27`)
  - V2 (`2.0.0`, Build 9) implementation commit: `c3c7de5e5143e2bcb77289f9fa86f6c51e1a9c87`
- **Local Xcode 26.3 v2.0.0 (Build 9) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.0.0`** / **`9`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,005,188 bytes` (`1.91 MiB`)
  - SHA-256: `fe23d4fffa965e66768a4f32b37a04e758a629f192608601f98b39e508c88a7e`
- **Telegram Delivery**: **SUCCESS** (`ok: true`, `message_id: 89`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2005188`).
- **Production Backend (`https://il.esma.eu.org`)**:
  - Deployed `backend/server` schema v3 (`minipc-il-timesheet` healthy: `{"ok":true,"db":"ok","service":"il-timesheet","version":"1.0.0","schemaVersion":3}`; unauthorized `/api/v1/sync/pull` returns `401`).
  - Verified pre-deploy & post-deploy record parity (`workers: 17`, `sessions: 48`, `activeSessions: 15`, `equipment: 6`, `assignments: 16`, `payments: 0`, `shiftSchedules: 0`, `devicesActive: 1`, `latestSeq: 122`, `integrity: ok`, `fkViolations: 0`).
  - Pre-deploy encrypted R2 backup: `hourly/il-timesheet-20261224T130303Z.tar.gz.enc` (SHA-256 `e448deccc4c4229f525d0b95e9e0cd76b7e8c5b378dd5081b7c5c461c457582e`, `34,384 bytes`).
  - Post-deploy encrypted R2 backup: `hourly/il-timesheet-20261224T130416Z.tar.gz.enc` (SHA-256 `7d94edd8c30fa127874062715e0362ab747b1f3188738a3347aa6a58b95d7887`, `34,592 bytes`); isolated R2 download + HMAC-SHA256 + decrypt + SQLite v3 restore verified (`schemaVersion: 3`, `hasShiftSchedules: true`, `integrity: ok`, `fkViolations: 0`).
  - Rollback copy of v2 backend files preserved at `~/il-timesheet-rollback-v2/` on MiniPC. All unrelated MiniPC containers (`minipc-reunion-prod`, `minipc-reunion`, `minipc-server-monitor`, `cloudflared`, `minipc-cloudflare-ddns`) remained untouched and healthy.
- **MiniPC Infrastructure Repo (`dtadptvl/minipc`, `main`)**: Unchanged at `30ef8398f5bd4a4734336428aeb93ee09d21b519`.

## 3. Actual Test & Visual Verification Results
- `swift test` (`Packages/ILTimesheetCore`): **37/37 tests PASS across 4 suites** (`0.639s`, zero warnings — including Build 9 P1-1 `ShiftScheduleConfig` sync/conflict/idempotency/fresh-recovery, P1-2 future checkout rejection across single/bulk-override/preview/structured/quick-text, and P1-3 overnight `20:30–00:30 (+1 ngày)` & `21:00–01:00 (+1 ngày)` full 4h shifts, calendar payroll split across days and Mon–Sun week boundary, multi-session breaks across midnight, bulk checkout after midnight, and Build 8→9 upgrade migration).
- `npm test` (`backend/server`, real SQLite): **7/7 integration suites PASS** (`667ms`, including v2→v3 migration, `shift_schedules` CRUD/idempotency/revision & cross-date conflicts, Build 8 pull compatibility guard, Build 9 capability pull, and online backup/restore).
- Live Swift-to-SQLite HTTP E2E (`liveSQLiteAssignmentIntegrityEndToEnd`): **PASS** (`0.314s`, `schemaVersion: 3`, `sessions: 7`, `assignments: 6`, `shiftSchedules: 2` including overnight `1230..1470`, `fkViolations: 0`, `integrity: ok`).
- Local iOS Simulator Visual Verification (`iPhone 17 Pro Max`, `iOS 26.3`, synthetic demo data): **PASS** — rendered and visually inspected Light Mode `Cấu hình Ca tối` (`Ca tối · 20h30–00h30 (+1 ngày)`), Light Mode `Ra ca` (disabled future `Giờ chuẩn ca` + plain-Vietnamese warning banner), and Dark Mode `Ca tối` workspace.
- Local Xcode 26.3 Release ARM64 IPA build (`scripts/build_unsigned_ipa.sh`): **BUILD SUCCEEDED** (`CFBundleShortVersionString = 2.0.0`, `CFBundleVersion = 9`, `arm64`, unsigned).

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.0.0 (Build 9)** (`ILTimesheet-unsigned.ipa`) over the existing paired installation on iPhone 16 Pro Max (iOS 27.0) without reinstalling or re-pairing — confirming existing paired credentials and production attendance data load cleanly with zero loss.
- Interactively verify on-device flows against `https://il.esma.eu.org`: configuring an evening shift (including overnight `20:30–00:30 (+1 ngày)`), confirming sync completes cleanly, verifying future standard checkout times are disabled before shift end, and testing checkout & equipment return.
