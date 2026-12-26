# STATE.md — Current Project State

Last updated: 2026-12-27 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M38 — IL Timesheet **v2.7.5 — Build 34** (`D045`: Durable Coordinated Local Persistence, Universal 1,000 VND Daily Wage Rounding Across All Dates, Dec 20–26 67,000 VND Payroll Reconciliation & 3 Genuine Gemini Frontend Design Concepts Awaiting Owner Approval) — **COMPLETED, VERIFIED ACROSS FULL SWIFT CORE (87/87) + RELEASE BENCHMARK + BACKEND (24/24) + WEB (16/16) + ISOLATED PRODUCTION SNAPSHOT PARITY & ACTUAL PDF/XLSX INSPECTION, DEPLOYED LIVE AT `https://il.esma.eu.org`, UNSIGNED ARM64 IPA BUILT & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M38 (v2.7.5 — Build 34)**:
  - **P1 — Durable Coordinated Local Persistence (`LocalDatabaseStore.swift`, `AppStore.swift`)**:
    - Added internal `NSLock` I/O serialization, atomic `.bak.tmp` → `.bak` rolling-backup staging, and injectable `writeHandler` to `LocalDatabaseStore`, plus `DurableSnapshotCoordinator` with a monotonic generation counter (`commit`, `commitIfChanged`, `persist`, `persistIfNotStale`).
    - Replaced fire-and-forget async `AppStore.persist()` and uncoordinated direct `localStore.save(candidate)` calls across ALL mutation paths (`createWorkerResult`, `bulkRecordAttendance`, `bulkCheckIn`, `bulkCheckOut`, `applyWorkerDayDraftResult`, payments, Sites, equipment, conflict resolution, sync merges, backup restores, and XLSX imports). Every material mutation now durably persists domain records and the pending outbox BEFORE acknowledging success or mutating live `db`; disk-write failures leave live `db` and existing on-disk files untouched.
    - Preserved all Build 33 performance optimizations (zero-ICU `SelfHostedJSONCodec`, O(S+P+W) `PayrollEngine.weeklyPayrolls`, Schwartzian `VietnameseSearch.sortWorkers`, `LazyVStack`, `DSEquipmentQuickPickerSheet`, single-pass view snapshots).
  - **Universal 1,000 VND Upward Daily Wage Rounding Across All Dates**:
    - Upgraded built-in `PayrollRule.v1Default` (`00000000-0000-0000-0000-000000000001`) from `5,000 VND` to **`1,000 VND`** across Swift Core, Backend, Web, live estimates, reports, outstanding balances, payment validation, all 4 PDF/XLSX exporters, and visible labels (`Làm tròn lên 1.000 đ` for all dates).
    - Normalized legacy built-in `5,000 VND` rules in `ensuringCurrentDefaults` / `ensuringDefaultPayrollRules` and post-checksum in `BackupManager.restoreBackup` (so pre-v2.7.5 backups pass SHA-256 verification without reintroducing 5,000 VND rounding).
    - Deployed idempotent SQLite startup migration in `backend/server/src/db.mjs` upgrading `00000000-0000-0000-0000-000000000001` from `5000` → `1000` (`revision: 1 → 2`, `change_log` `seq: 784`, `device_id: "server-migration"`) so already-paired Build ≤33 clients automatically receive universal 1,000 VND rounding on their next sync pull, and blocked stale client downgrade pushes in `backend/server/src/sync.mjs`.
    - Historical attendance timestamps/minutes (`144` sessions / `30,665` min) and payment records remain untouched; historical overpayments (recalculated gross < paid) surface as `.overpaidAdjustment` without auto-deducting from subsequent cycles.
  - **67,000 VND Payroll Discrepancy Reconciled (Dec 20–26, 2026)**:
    - Proven 100% read-only on live production DB: Build 33's ad-hoc audit script grouped by `(worker_id, work_date, site_id || "legacy")`, erroneously splitting 4 workers on `2026-12-24` whose legacy morning sessions (`site_id IS NULL`) and explicit afternoon sessions (`site_id = E0CD4645-529A-401D-BFDF-9CCDD06A0CF3`) all belong to `Trịnh Xá` (`+42,000 + 10,000 + 15,000 + 0 = +67,000 VND`).
    - Confirmed authoritative Dec 20–26 payable total for `Trịnh Xá` across Backend Cash Payment Sheet, Backend Weekly Report, Web Engine, and actual generated XLSX (`<v>14648000</v>`) + PDF: **`14,648,000 VND`** (`28` workers, `74` worker-days, `144` completed sessions, `30,665` completed minutes, `0 VND` paid).
  - **Gemini Frontend Design Exploration (Approval Gate)**:
    - Created 3 genuinely distinct UI/UX design concepts with real rendered iOS + Desktop Web visual previews (`design_concepts_v275.md` — Concept A `Nhật Ký Sổ Công`, Concept B `Trạm Điều Hành`, Concept C `Bảng Công Nắng`); awaiting owner direction selection before implementing the next application-wide UI redesign (zero premature `DESIGN.md` changes in Build 34).

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.7.4`, Build `33`): `70ca01b1d67b60034020f35d018573efcbe6bc62` (provenance `5b850942f576fcf308f4902e4020d3544d05f58b`)
  - **Current delivered release (`v2.7.5`, Build `34`) implementation commit**: `fcba6bd138ee8f06c6d0d88b2b31f6e8a6ebd4a7`
- **Telegram Delivery**:
  - **v2.7.5 — Build 34 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 116`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2742191`).
- **Local Xcode 26.3 v2.7.5 (Build 34) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.7.5`** / **`34`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,742,191 bytes` (`2.62 MiB`)
  - SHA-256: `757ea5398e7814b33679cd9afae71aa9209d3e6f41a30aca7083ae1621cacc8a`
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Original legacy Site UUID: `E0CD4645-529A-401D-BFDF-9CCDD06A0CF3` (`Trịnh Xá`, `isLegacyDefault: true`).
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.7.5","schemaVersion":3}`.
  - Live SQLite integrity: `integrity_check = ok`, `foreign_key_check = []`, `144` non-deleted sessions, `30,665` completed minutes, `0` payments; built-in rule `00000000-0000-0000-0000-000000000001` migrated to `roundingStepVND: 1000` (`revision: 2`, `change_log` `seq: 784`).
  - Isolated production snapshot parity (Dec 20–26, `Trịnh Xá`): Backend Cash Payment Sheet, Backend Weekly Report, Web Engine, and actual generated XLSX (`5,824` bytes, `<v>14648000</v>`, `<f>SUM(...)</f>`, `Năm sinh / CCCD`) + PDF (`64,567` bytes, `%PDF-`, 2 pages) all agree 100%: **`28` workers, `74` worker-days, `30,665` minutes, `14,648,000 VND` gross/net payable**.
  - Pre-deployment encrypted R2 backup: `il-timesheet-backup.service` succeeded at `2026-12-27 00:19 +07`.
  - Post-deployment encrypted R2 backup: `hourly/il-timesheet-20261226T172005Z.tar.gz.enc` (`sha256: dd43fdbc85ec4f5fa6449005d78abadd950d0ce3f7904e4a6df7dcf6049f871d`, `177,696 bytes`).
  - Rollback path: pre-v2.7.5 backend + Web source preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.7.4/`.

## 3. Actual Verification Results
- **Swift Core FULL Suite (`swift test`)**: **87/87 PASS across all 8 suites (`5.99s`)**, including all 8 new `PersistenceDurabilityTests` (offline worker creation + immediate crash/restart, offline grouped check-in + crash/restart, grouped checkout + edit + crash/restart, 20 rapid consecutive worker creations, interleaved ordinary + transactional draft writes, sync alongside local mutations + stale-generation rejection, simulated `ENOSPC` disk-write failure preserving live `db` & disk, corrupted primary fallback to rolling `.bak`) and universal 1,000 VND rounding + pre-v2.7.5 backup SHA-256 restore tests.
- **Swift Release Benchmark (`swift test -c release --filter PerformanceBenchmarkTests`, 220w / 200eq / 4,025s / 4,025a, 3.38 MB JSON)**:
  - Durable `save(db)`: `214.05 ms` (~25x live production scale; ~7–8 ms on live 144-session scale), `20x createWorker + durable save`: `avg 201.58 ms/op`, `p95 217.85 ms/op`, `equipmentAvailability (1x)`: `1.54 ms`, `VietnameseSearch (220w)`: `4.02 ms`, `Payroll weekly batch (220w)`: `14.23 ms`, `Daily summary (200w day)`: `1.09 ms`.
- **Backend FULL Suite (`cd backend/server && npm test`)**: **24/24 PASS (`3.00s`)**.
- **Web FULL Suite & Production Build (`cd web && npm test && npm run build`)**: **16/16 PASS (`0.23s`)** + clean `tsc --noEmit && vite build` (`assets/index-CBmAVcRo.js`, `assets/index-gbCLN5Uy.css`).
- **Intentionally Skipped (`D023`)**: XCUITest suites and GitHub Actions hosted runner waits.

## 4. Remaining Owner-Only Actions & Design Approval Gate
1. **Sign and install IL Timesheet `v2.7.5` (Build `34`)** (`ILTimesheet-unsigned.ipa`) over the existing paired app on **iPhone 16 Pro Max (iOS 27.0)** — preserves pairing credentials and all local/synced data — and proceed confidently with Sunday, December 27, 2026 cash payroll (**`14,648,000 VND`** for `Trịnh Xá`, Dec 20–26).
2. **Choose a visual design direction** from the 3 rendered Gemini Frontend Design concepts (**Concept A — Nhật Ký Sổ Công**, **Concept B — Trạm Điều Hành**, **Concept C — Bảng Công Nắng**, or a hybrid) before we formalize `DESIGN.md` and implement the next UI redesign release.
