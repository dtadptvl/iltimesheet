# STATE.md — Current Project State

Last updated: 2026-12-25 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M19 — IL Timesheet **v2.2.0 — Build 15**: Day-First Simplification (`D025`, under Fast Iteration `D023`) — **COMPLETED, PROPORTIONALLY VERIFIED (`swift test` 48/48 PASS), PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M19 (v2.2.0 — Build 15)**:
  - **Removed User-Facing Shift Workflows ([AttendanceTabView.swift](App/ILTimesheet/Views/AttendanceTabView.swift), [AttendanceSheets.swift](App/ILTimesheet/Views/AttendanceSheets.swift), [DesignSystem.swift](App/ILTimesheet/DesignSystem/DesignSystem.swift), [WorkersTabView.swift](App/ILTimesheet/Views/WorkersTabView.swift), [PayrollTabView.swift](App/ILTimesheet/Views/PayrollTabView.swift), [ReportsTabView.swift](App/ILTimesheet/Views/ReportsTabView.swift), [SettingsAndSyncSheet.swift](App/ILTimesheet/Views/SettingsAndSyncSheet.swift))**:
    - Removed `Ca sáng / Ca chiều / Ca tối / Cả ngày` scope selector, standard shift hours, early/late shift deltas, `Chuẩn ca` dropdown shortcuts, shift comparison cards, `EveningShiftConfigSheet`, and shift pickers across all tabs while preserving historical compatibility fields and SQLite schema v3 with zero backend migration or redeployment (`-1,292` net lines removed).
  - **Day-First Attendance Screen & Returning Worker Action ([AttendanceTabView.swift](App/ILTimesheet/Views/AttendanceTabView.swift), [AttendanceSheets.swift](App/ILTimesheet/Views/AttendanceSheets.swift))**:
    - Selected calendar date is the sole attendance scope, displaying one `DailyWorkerCard` per participating worker sorted by Vietnamese personal-name order (`Tên → Tên đệm → Họ`), showing chronological intervals (`07h30–11h30 · IL14`, `13h–Đang làm · IL20`), per-session equipment, status (`Đang làm` / `Hoàn tất` / `Chưa chốt giờ`), total completed hours, daily wage, and compact 44pt actions: Stop (`stop.fill`) for active checkout, direct `+` returning check-in preselecting worker & date for checked-out workers, and Pencil for unified `Hủy`/`Xong` draft editing.
    - Streamlined `Vào ca` to 6 fields (`Ngày`, `Nhân công`, `Mã máy`, `Giờ vào`, `Giờ ra`, `Site` defaulting to `Trịnh Xá`) with `Hủy` / `Xong`, searchable worker & equipment selection with inline creation, and retained bulk check-in/checkout.
  - **Worker-Friendly Default Time Rounding & Authorized Checkout ([WorkDate.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Models/WorkDate.swift), [AttendanceService.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/AttendanceService.swift), [ShiftEngine.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/ShiftEngine.swift))**:
    - Implemented `MinuteFormatter.suggestedRoundedStartMinute` (floors actual time down to 15-min boundary: `07:38→07:30`, `13:14→13:00`, `13:22→13:15`, `13:30→13:30`, `13:59→13:45`) and overlap-safe `AttendanceService.suggestedRoundedStartMinute(forWorker:on:in:now:)` so returning check-ins never double-count minutes.
    - Implemented `MinuteFormatter.suggestedRoundedEndMinute` (rounds actual checkout up to 15-min boundary with explicit `HH:45→(HH+1):00`: `11:26→11:30`, `16:42→16:45`, `16:45→17:00`, `16:53→17:00`, `17:00→17:00`, `17:15→17:15`) and `AttendanceService.isFuturePayableEnd` authorizing payable end through `maxAuthorizedPayableEndDate(relativeTo: now)` while continuing to reject arbitrary future times (`17:05` at `16:45`, `17:00` at `15:00`). Manual 5-minute, exact-minute, and `Giờ hiện tại` selections remain available and are never re-rounded.
  - **Immediate Equipment Release & Non-Blocking Equipment Attendance-Time Reuse ([AttendanceService.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/AttendanceService.swift), [AppStore.swift](App/ILTimesheet/State/AppStore.swift))**:
    - Checkout immediately releases physical custody (`EquipmentAssignment.returnedAt = now`), canonical uppercase codes prevent duplicates (`IL43` == `il43`), live custody (`equipmentOccupied` / `Máy đang bận`) still blocks two simultaneous active holders with explicit transfer confirmation, and non-active attendance-time overlaps between different workers (e.g., Worker A physically returns `IL43` at 11:25 with payable end 11:30 while Worker B receives `IL43` at 11:25) are permitted without blocking.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.1.2`, Build `14`): `92ec0bff1a8c2bf7b55451a4d6303883dd0096d2` (provenance `a8becacdcb6541cc81a379fbb9ac8557f35493ea`)
  - **Current delivered release (`v2.2.0`, Build `15`) implementation commit**: `9850d9f2c64f5b312615a553e04ed0c6b1500ab0`
- **Local Xcode 26.3 v2.2.0 (Build 15) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release minor`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.2.0`** / **`15`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,161,225 bytes` (`2.06 MiB`)
  - SHA-256: `1354da1f7f0978762c80e0e30af18174cf9aaee7906b87813841cca08a50de17`
- **Telegram Delivery**:
  - **v2.2.0 — Build 15 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 97`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2161225`).
- **Production Backend (`https://il.esma.eu.org`)**:
  - Unmodified and healthy on schema v3 (zero backend changes, zero redeployment, zero production data edits).
- **MiniPC Infrastructure Repo (`dtadptvl/minipc`, `main`)**: Unchanged at `30ef8398f5bd4a4734336428aeb93ee09d21b519`.

## 3. Actual Verification Results (Proportional — D023)
- Swift Core (`swift test` in `Packages/ILTimesheetCore`): **48/48 tests PASS across 4 suites** (`0.663s`, zero warnings — including focused `v2.2.0` test verifying all 5 start-time rounding examples, all 6 end-time rounding examples including explicit `16:45 → 17:00`, the exact 8-hour payroll boundary `07:38→07:30`–`11:30` + `13:14→13:00`–`16:45→17:00` = `480m` / `240,000 VND`, arbitrary future rejection `17:05` at `16:45`, overlap-safe rounded start suggestion, immediate physical equipment return at `11:25` with payable end `11:30`, non-blocking immediate reuse by Worker B at `11:25`, live `equipmentOccupied` protection against Worker C, and canonical `IL43`/`il43` deduplication).
- Local Xcode 26.3 Release ARM64 IPA build (`scripts/build_unsigned_ipa.sh --release minor`): **BUILD SUCCEEDED** (`CFBundleShortVersionString = 2.2.0`, `CFBundleVersion = 15`, `Info.plist` & `Config/Default.xcconfig` parity PASS, `arm64`, unsigned, SHA-256 verified).
- Intentionally skipped per Permanent Fast-Iteration Policy (`D023`): XCUITest / UI automation, Simulator recordings/screenshots, untouched backend `npm test` / E2E suites, and GitHub Actions waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.2.0 (Build 15)** (`ILTimesheet-unsigned.ipa`) over the existing paired installation on **iPhone 16 Pro Max (iOS 27.0)** without reinstalling or re-pairing, confirming existing paired credentials and production attendance remain intact and Settings displays `v2.2.0 (Build 15)`.
- Verify directly on iPhone: simplified Day-First Attendance screen with zero shift controls, direct `+` returning check-in on checked-out worker cards, streamlined 6-field `Vào ca`, worker-friendly start/end rounding defaults (including `16:45 → 17:00`), immediate equipment return and reuse, and clean daily summaries across Workers, Payroll, Reports, and Settings.
