# STATE.md — Current Project State

Last updated: 2026-12-25 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M14 — IL Timesheet V2 Operational UX Refinement, Flexible Attendance Management & Build 9 Review Closures (**v2.0.0 Build 10**) — **COMPLETED, DEPLOYED TO MINIPC, VISUALLY VERIFIED ON LOCAL SIMULATOR, BUILT LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M14 (Build 10)**:
  - **Compact Worker Cards & Unified Duration Notation (Sec 2 & 3)**:
    - Compacted `WorkerShiftCard` with accessible 44pt icon controls (`DSIconButton`: red `stop.fill` opening checkout sheet, `pencil` opening edit), concise active rows (`Vào: 7h`, `Đang làm: 1h08`), removed `(Đúng giờ)` and `Chuẩn ca: 4h00`, and camera icons (`camera.fill`) across all views.
    - Implemented shared `MinuteFormatter.formatDurationShortVietnamese` (`5p`, `15p`, `0.5h`, `40p`, `1h`, `1h20p`, `1.5h`, `2h`, `2h10p`, `2.5h`, `3h`, `3.5h`, `4h`, `4.5h`, `8h5p`, `8.5h`) and nonzero signed adjustments (`Sớm 0.5h`, `Muộn 15p`, `Về sớm 1.5h`, `Về muộn 2h10p`, `−2.5h`) as presentation-only without rounding actual minutes or clock times.
  - **Date Navigation, Unified All-Day View & Floating Action Controls (Sec 4, 5 & 6)**:
    - Historical date navigation automatically selects `Cả ngày` (`.allDay`); `Hôm nay` returns to the current operational shift without resetting on search/edit/sync.
    - Standardized `AllDayWorkerCard` to one consistent daily card per participating worker (`Hoàn tất` / `Đang làm` / `Chưa chốt giờ`), shift-grouped lines (`Sáng · 7h30–11h30 · IL129`), total duration, daily wage, and compact Stop/Pencil icons.
    - Replaced oversized inline action buttons with `DSFloatingActionCluster` (primary 56pt circular `+` above secondary 46pt circular group-action menu for `Vào hàng loạt` and date/shift-scoped `Ra hàng loạt (N)`), with 152pt bottom scroll inset.
  - **Cross-Date Independence, Equipment Overlap Override & Live Camera Transfer (Sec 7 & 8)**:
    - Added `ShiftEngine.isStalePreviousDayActive` (protecting genuine overnight evening shifts while automatically transitioning stale previous-day active sessions to `.incomplete` with `endMinute == nil` and releasing stale custody locks) plus a non-blocking banner on Today.
    - Added `allowEquipmentTimeOverlap` confirmation flow (`Vẫn cấp máy` / `Chọn máy khác` / `Hủy` + `equipment_overlap_override` audit event) with no arbitrary duration cap, and atomic `transferActiveEquipment` (detaching equipment from active holder without fabricating checkout time + `equipment_transfer` audit; backend `sync.mjs` accepts returned detached assignments cleanly).
  - **Worker & Equipment Soft-Deletion, Default Site (`Trịnh Xá`), 5-Minute Pickers, Wording & Check-In UX (Sec 9–14)**:
    - Added `softDeleteWorker`/`restoreWorker` (preserving deleted workers in historical payroll, reports, exports, and balance settlement) and `softDeleteEquipment`/`restoreEquipment` (occupied guard + canonical UUID restoration on re-add).
    - Replaced all visible `Công trình` → `Site`, `Giao mã máy` → `Giao máy`, and wrench icons → camera icons (`camera.fill`/`camera`); added persistent configurable default Site (`Trịnh Xá` auto-resolved without duplicates, editable in Settings & `Site` directory).
    - Implemented `DSFiveMinuteTimePicker` (`UIDatePicker` with `minuteInterval = 5`) preserving untouched exact timestamps (`08:03`, `10:17`, `16:12`) until the user explicitly taps `Đổi (5p)`.
    - Improved `ShiftCheckInSheet` UX with prominent selected-worker card, keyboard dismissal, actionable empty-search creation, inline checkout for active workers, and explicit missing-prerequisite banner above the submit CTA.
  - **Build 9 Independent Review Closures (Sec 15A, 15B, 15C)**:
    - **15A**: Scoped `ReportingEngine` shift breakdown by `effectiveShiftDate` (fixing single-day overnight reporting while keeping calendar-day payroll exact).
    - **15B**: Scoped `BulkShiftCheckOutSheet` & `AttendanceService.bulkCheckOut` strictly to `operationalDate` (`effectiveShiftDate == workDate`).
    - **15C**: Added backward-compatible `backfillShiftSchedules=1` incremental pull (`backend/server/src/sync.mjs`, `app.mjs`, `SyncMetadata.didBackfillShiftSchedules`, `SelfHostedSyncEngine`) so Build 8→10 upgrades recover missed `shift_schedules` without resetting `lastSyncSeq` or losing local mutations.

## 2. Repositories, Commits & Build Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous V2 (`2.0.0`, Build 9) implementation commit: `c3c7de5e5143e2bcb77289f9fa86f6c51e1a9c87`
  - **V2 (`2.0.0`, Build 10) implementation commit**: `d51739b8ce795bac4416801fe31b84f41766f24b`
- **Local Xcode 26.3 v2.0.0 (Build 10) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.0.0`** / **`10`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,243,941 bytes` (`2.14 MiB`)
  - SHA-256: `117c09ab9239166f0c39ebc97eb5eee4950b97c8f45c75b99cd69ffcdf71ece7`
- **Telegram Delivery**: **SUCCESS** (`ok: true`, `message_id: 90`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2243941`).
- **Production Backend (`https://il.esma.eu.org`)**:
  - Deployed Build 10 `backend/server` (`sync.mjs` + `app.mjs` via `compose.prod.yaml`); container `minipc-il-timesheet` healthy (`{"ok":true,"db":"ok","service":"il-timesheet","version":"1.0.0","schemaVersion":3}` on both loopback and public HTTPS).
  - Verified exact pre-deploy & post-deploy live DB parity (`schemaVersion: 3`, `latestSeq: 298`, `workers: 23`, `equipment: 23`, `sites: 1`, `sessions: 76`, `assignments: 74`, `payments: 0`, `shiftSchedules: 0`, `devicesActive: 2`, `integrity: ok`, `fkViolations: 0`).
  - Pre-deploy encrypted R2 backup: `hourly/il-timesheet-20261225T022209Z.tar.gz.enc` (SHA-256 `50a5917f77cfb2e844a044138bc3424af2d6e8e5609d3c6f7f76e5a027ca1350`, `77,920 bytes`).
  - Post-deploy encrypted R2 backup: `hourly/il-timesheet-20261225T022333Z.tar.gz.enc` (SHA-256 `628e67222068b53f5ac8f46ea998a277309d4ad8c7651815198539416e1bedb7`, `77,920 bytes`).
  - All sibling MiniPC services (`minipc-reunion-prod`, `minipc-reunion`, `minipc-server-monitor`, `cloudflared`, `minipc-cloudflare-ddns`) remained untouched and healthy.
- **MiniPC Infrastructure Repo (`dtadptvl/minipc`, `main`)**: Unchanged at `30ef8398f5bd4a4734336428aeb93ee09d21b519`.

## 3. Actual Test & Visual Verification Results
- `swift test` (`Packages/ILTimesheetCore`): **39/39 tests PASS across 4 suites** (`0.624s`, zero warnings — including all 16 compact duration examples, cross-date stale previous-day transition & overnight protection, equipment overlap override + audit, live active camera transfer, worker/equipment soft-delete + restore + historical payroll/payment preservation, `Trịnh Xá` default Site deduplication, overnight single-day reporting `effectiveShiftDate`, operational-date bulk checkout scope, and Build 8→10 `backfillShiftSchedules=1` recovery).
- `npm test` (`backend/server`, real SQLite): **8/8 integration suites PASS** (`775ms`, including Build 10 `backfillShiftSchedules=1`, stale previous-day transition, explicit camera transfer with returned detached assignment, and FK integrity).
- Live Swift-to-SQLite HTTP E2E (`liveSQLiteAssignmentIntegrityEndToEnd`): **PASS** (`0.401s`, `integrity: ok`, `fkViolationsCount: 0`, including Build 8→10 schedule backfill and live camera transfer + reinstall recovery).
- Local iOS Simulator Visual Verification (`iPhone 17 Pro Max`, `iOS 26.3`, 25 synthetic workers): **PASS** — rendered and visually inspected Light & Dark Mode compact cards (Stop/Pencil icons, camera icons, `Vào:` / `Đang làm:`, `1.5h`), unified All-Day historical view (`Hoàn tất` / `Chưa chốt giờ`), bottom-right FAB cluster (`224pt` compact bulk menu), `Vào ca` sheet with default `Trịnh Xá` Site, `Sửa phiên` preserving exact `08:18` beside `Đổi (5p)`, and `Cấu hình Ca tối` 5-minute wheel (`50/55/00/05/10`).
- Local Xcode 26.3 Release ARM64 IPA build (`scripts/build_unsigned_ipa.sh`): **BUILD SUCCEEDED** (`CFBundleShortVersionString = 2.0.0`, `CFBundleVersion = 10`, `arm64`, unsigned).

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.0.0 (Build 10)** (`ILTimesheet-unsigned.ipa`) over the existing paired installation on iPhone 16 Pro Max (iOS 27.0) without reinstalling or re-pairing — confirming existing paired credentials and production attendance data load cleanly with zero loss.
- Interactively verify on-device flows against `https://il.esma.eu.org`: compact cards (red Stop icon opening checkout sheet, Pencil edit icon), historical date auto-switching to unified `Cả ngày`, bottom-right `+` and bulk menu FABs, equipment overlap `Vẫn cấp máy` confirmation, worker/equipment soft-delete & restore, default Site `Trịnh Xá`, and 5-minute time pickers preserving untouched exact timestamps.
