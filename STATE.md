# STATE.md — Current Project State

Last updated: 2026-12-25 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M21 — IL Timesheet **v2.2.2 — Build 17**: Quick-Text Safety & Equipment Uniqueness (`D027`, under Fast Iteration `D023`) — **COMPLETED, PROPORTIONALLY VERIFIED, BACKEND DEPLOYED, PRODUCTION RECONCILED, PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M21 (v2.2.2 — Build 17)**:
  - **Stale Quick-Text Overwrite Protection ([AttendanceService.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/AttendanceService.swift), [AppStore.swift](App/ILTimesheet/State/AppStore.swift), [AttendanceSheets.swift](App/ILTimesheet/Views/AttendanceSheets.swift))**:
    - Added optional `expectedBaselineRevisions: [UUID: Int]?` to `AttendanceService.saveDaySessionsFromText` and `AppStore.saveDaySessionsFromTextResult` so stale saves throw a clear Vietnamese `DomainError.invalidInput` before mutating local state or pending sync mutations.
    - `EditDayAttendanceSheet` snapshots the day's `(sessionId -> revision)` map when `Nhập nhanh` opens (`prepareQuickTextDefaults()`), refuses to wipe unsaved text when other edits or background sync arrive, shows a clear Vietnamese warning/error banner with a one-tap `"Tải lại giờ mới nhất"` button, and prevents silently overwriting or deleting newly synchronized sessions.
  - **End-to-End Equipment-Code Uniqueness ([db.mjs](backend/server/src/db.mjs), [sync.mjs](backend/server/src/sync.mjs), [AttendanceService.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/AttendanceService.swift), [SelfHostedSyncEngine.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Sync/SelfHostedSyncEngine.swift), [AppStore.swift](App/ILTimesheet/State/AppStore.swift))**:
    - Normalized equipment codes by trimming whitespace and uppercasing (`IL43` == `il43` == ` IL43 `; leading zeros preserved, e.g., `IL04`).
    - Enforced server-side SQLite database uniqueness via `CREATE UNIQUE INDEX IF NOT EXISTS idx_equipment_unique_canonical_code ON equipment(UPPER(TRIM(normalized_code)))` plus canonical normalization & `business_rule_cross_record` conflict detection in `sync.mjs`.
    - Enforced client-side uniqueness across `findOrCreateEquipment`, `restoreEquipment`, `SelfHostedSyncEngine.mergeSyncResults` (auto-remapping offline/concurrent duplicate creations — including creations matching a soft-deleted canonical server record — to the authoritative server UUID and refreshing dependent child mutations), and `SelfHostedSyncEngine.reconcileCanonicalEquipment` (startup + post-sync dedup).
    - Preserved Day-First workflow, two-column wheel time picker, local X/Checkmark controls, rounding rules, payroll rules, and non-blocking equipment attendance-time reuse between workers.
  - **Live Production Audit & Safe Reconciliation (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
    - Audited all 23 production equipment rows: confirmed **1 exact canonical duplicate** (`IL43` existed under two active UUIDs: 1 primary UUID with 7 sessions / 7 assignments including 1 active session + 1 open custody, and 1 duplicate UUID with only 1 soft-deleted Dec 24 session and 1 soft-deleted returned assignment, 0 active custody).
    - Verified pre-reconciliation encrypted R2 backup (`runId: 20261225T075005Z`, `hourly/il-timesheet-20261225T075005Z.tar.gz.enc`, SHA-256 `2bd6275850dc3eb8315aaf33af595f69d91cf2a9414140dc2ae32bb932a63253`).
    - Atomically remapped the 1 soft-deleted session and 1 soft-deleted assignment from the duplicate `IL43` UUID to the canonical `IL43` UUID, appended `change_log` entries (including a soft-delete tombstone for incremental-pulling paired devices), removed the duplicate equipment row, deployed updated `db.mjs` + `sync.mjs` (`idx_equipment_unique_canonical_code` active), verified `PRAGMA integrity_check = ok`, `PRAGMA foreign_key_check = []`, `equipment_count = 22`, `https://il.esma.eu.org/health/ready` OK, and captured a post-reconciliation encrypted R2 backup (`runId: 20261225T075116Z`, SHA-256 `40c86a4c6d6ff252db521d7333b5aa0763a7cec6ad55f6c550a3627ad9fdc2a2`).
    - Left 2 ambiguous soft-deleted numeric legacy codes (`116` vs `IL116`, `51` vs `IL51`; both soft-deleted with 0 session/assignment references) untouched and reported separately without guessing.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.2.1`, Build `16`): `a60e9ab8d4ec6b206022d3be52d10dbf78ca44b3` (provenance `9f804ea00837b57b45ac689548138b62570806c9`)
  - **Current delivered release (`v2.2.2`, Build `17`) implementation commit**: `e3f4d981a447ba30297ec80e6471ff8b405a0709`
- **Local Xcode 26.3 v2.2.2 (Build 17) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.2.2`** / **`17`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,253,680 bytes` (`2.15 MiB`)
  - SHA-256: `bbd431e89e1c646b441ecfd915d03ed4a452cdbc1749f129aaf957319389a271`
- **Telegram Delivery**:
  - **v2.2.2 — Build 17 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 99`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2253680`).
- **Production Backend (`https://il.esma.eu.org`)**:
  - Deployed & healthy (`minipc-il-timesheet`, `{"ok":true,"db":"ok","service":"il-timesheet","version":"1.0.0","schemaVersion":3}`), enforcing `idx_equipment_unique_canonical_code` on `equipment(UPPER(TRIM(normalized_code)))`.
- **MiniPC Infrastructure Repo (`dtadptvl/minipc`, `main`)**: Unchanged at `30ef8398f5bd4a4734336428aeb93ee09d21b519`.

## 3. Actual Verification Results (Proportional — D023)
- Focused Swift Core tests (`swift test --filter "staleQuickTextSaveProtection|equipmentCanonicalUniquenessAndRestoration|offlineAndConcurrentDuplicateEquipmentConvergesCleanly|offlineCreationMatchingSoftDeletedServerEquipmentRestoresCanonicalUUID|dayFirstRoundingPayrollAndImmediateEquipmentReuse"`): **5/5 tests PASS** (`0.082s`).
- Targeted Backend SQLite integration tests (`cd backend/server && npm test`): **9/9 tests PASS** (`0.810s`), including canonical case/whitespace uniqueness, leading-zero preservation (`IL04`), soft-delete restoration, and raw SQLite `UNIQUE` index enforcement.
- Live Production checks: `PRAGMA integrity_check = ok`, `PRAGMA foreign_key_check = []`, `remaining_canonical_dups = []`, `https://il.esma.eu.org/health/ready` HTTP 200 OK, pre/post encrypted R2 backups verified.
- Local Xcode 26.3 Release ARM64 IPA build (`scripts/build_unsigned_ipa.sh --release patch`): **BUILD SUCCEEDED** (`CFBundleShortVersionString = 2.2.2`, `CFBundleVersion = 17`, `Info.plist` & `Config/Default.xcconfig` parity PASS, `arm64`, unsigned, SHA-256 verified).
- Intentionally skipped per Permanent Fast-Iteration Policy (`D023`): XCUITest, Simulator recordings/screenshots, full E2E suites, and GitHub Actions waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.2.2 (Build 17)** (`ILTimesheet-unsigned.ipa`) over the existing paired installation on **iPhone 16 Pro Max (iOS 27.0)** without reinstalling or re-pairing, confirming existing paired credentials and production data remain intact and Settings displays `v2.2.2 (Build 17)`.
- Verify directly on iPhone: only one `IL43` appears in equipment lists/pickers after launch & sync; creating `il43` or ` IL43 ` reuses existing `IL43` without duplicating; and `Nhập nhanh` preserves unsaved text and warns rather than overwriting if attendance changes concurrently.
