# STATE.md — Current Project State

Last updated: 2026-12-24 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M12 — IL Timesheet V2 Shift-First Workflow & Complete UI/UX Redesign (**v2.0.0 Build 8**) — **COMPLETED, VISUALLY VERIFIED ON LOCAL SIMULATOR, BUILT LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M12**:
  - **Design System (`ui-ux-pro-max` Workflow)**:
    - Executed `ui-ux-pro-max` CLI (`--design-system --density 7 --variance 3 --motion 2 --tokens dtcg --persist`, `--domain color`, `--domain ux`, `--stack swiftui`), persisted `design-system/il-timesheet/MASTER.md` and `design-system/il-timesheet/tokens.json`.
    - Implemented adaptive Light/Dark native iOS design system in `App/ILTimesheet/DesignSystem/DesignSystem.swift` (primary `#2563EB`/`#3B82F6`, calm slate canvas `#F8FAFC`/`#0B1120`, elevated cards `#FFFFFF`/`#151F32`, SF Pro Dynamic Type + `.monospacedDigit()`, 44pt+ touch targets, semantic status pills, `DSShiftSelectorBar`, `DSTimeChoiceControl`, subtle haptics, plain Vietnamese copy hiding internal technical terms from daily workflows).
  - **Shift-First Domain Model & Backward Compatibility (`Packages/ILTimesheetCore`)**:
    - Added `WorkShift` (`Ca sáng` 07:30–11:30, `Ca chiều` 13:00–17:00, `Ca tối` per-date configurable with +4h suggested end), per-date `ShiftScheduleConfig`, backward-compatible optional `AttendanceSession.shift`, `ShiftEngine` (reference 4h windows, automatic current-shift suggestion, conservative unambiguous derivation leaving ambiguous multi-shift spans unclassified as `nil`, exact shift adjustments without double-subtraction, provisional active elapsed separation, checkout preview), shift-aware `AttendanceService` single & bulk check-in/out with per-worker time overrides, and shift comparison breakdown in `ReportingEngine`.
    - Confirmed 100% backward compatibility with existing V1 JSON snapshots and unmodified live SQLite backend (`attendance_sessions.payload_json` stores `shift` verbatim — zero backend redeployment or production data migration needed).
  - **Complete 4-Tab + Sheets Redesign (`App/ILTimesheet/Views/`)**:
    - `AttendanceTabView.swift` & `AttendanceSheets.swift`: Shift-first daily workspace (`Sáng`/`Chiều`/`Tối`/`Cả ngày`), operational KPI strip (`Tham gia`, `Đang làm`, `Đã ra ca`, `Giờ xong`), 6-point worker shift cards, fast `ShiftCheckInSheet`, `ShiftCheckOutSheet` (live preview), `BulkShiftCheckInSheet` & `BulkShiftCheckOutSheet` (shared + per-worker time overrides), `EveningShiftConfigSheet`, and shift-grouped `EditDayAttendanceSheet` / `EditSingleSessionSheet` preserving Build 6 & Build 7 multi-line/order-independent quick text editing as a collapsible advanced tool.
    - `WorkersTabView.swift`: Redesigned directory cards (`Nhân công`/`Mã máy`/`Công trình`) with current shift status, recent equipment, quick check-in/out actions, and shift-grouped worker history.
    - `PayrollTabView.swift`: Redesigned weekly payroll hero card with payment progress bar, worker balance cards, and daily + shift-level breakdown preserving exact daily aggregated payroll rules.
    - `ReportsTabView.swift`: Redesigned period KPI cards, new `So sánh theo ca làm việc` card (participations, completed hours, adjustments/active status), time-series & worker cards, and Excel/CSV Share Sheet export.
    - `SettingsAndSyncSheet.swift`: Shift schedule settings (per-date `Ca tối` config), plain-Vietnamese sync card, and collapsible technical info & audit log.

## 2. Repositories, Commits & Build Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous Build 7 commit: `4f0d9699beea897b734d202b1189062e8af81b36` (`STATE.md` commit `85b3b37283250ec596364d1a394dbeedc71b0f5e`)
  - V2 (`2.0.0`, Build 8) implementation commit: `ce3691949cb0705140d59ef6be67be22f84eeb5e`
- **Local Xcode 26.3 v2.0.0 (Build 8) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.0.0`** / **`8`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `1,955,310 bytes` (`1.86 MiB`)
  - SHA-256: `7bc71cebcbe2ef27d71e949d102fb8ec9908e7a79c781e7a6a049d0f996777d3`
- **Telegram Delivery**: **SUCCESS** (`ok: true`, `message_id: 88`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 1955310`).
- **Production Backend (`https://il.esma.eu.org`)**: Verified healthy (`{"ok":true,"db":"ok","service":"il-timesheet","version":"1.0.0","schemaVersion":2}`); zero backend redeployment or production data modification required.
- **MiniPC Infrastructure Repo (`dtadptvl/minipc`, `main`)**: Unchanged at `30ef8398f5bd4a4734336428aeb93ee09d21b519`.

## 3. Actual Test & Visual Verification Results
- `swift test` (`Packages/ILTimesheetCore`): **34/34 tests PASS across 4 suites** (`0.622s`, zero warnings — including new `ShiftWorkflowTests` verifying all 6 shift adjustment examples, all 4 multi-shift payroll examples, evening per-date config, active extension past shift end, bulk check-in/out overrides, and V1 JSON backward compatibility).
- `npm test` (`backend/server`, real SQLite): **6/6 integration suites PASS** (`794ms`).
- Live Swift-to-SQLite HTTP E2E (`liveSQLiteAssignmentIntegrityEndToEnd`): **PASS** (`0.274s`, `sessions: 5`, `assignments: 5`, `eveningShiftPreserved: 1`, `fkViolations: 0`).
- Local iOS Simulator Visual Verification (`iPhone 17 Pro Max`, `iOS 26.3`, synthetic demo data): **PASS** — rendered and inspected Light & Dark Mode screenshots of all 4 redesigned tabs (`Chấm công` Light & Dark, `Nhân công` Light, `Trả lương` Light, `Báo cáo` Dark); caught & fixed 2 minor visual polish issues (`"Tham gia"` tile truncation and active-only evening shift adjustment label) and re-verified updated screenshots.
- Local Xcode 26.3 Release ARM64 IPA build (`scripts/build_unsigned_ipa.sh`): **BUILD SUCCEEDED** (`CFBundleShortVersionString = 2.0.0`, `CFBundleVersion = 8`, `arm64`, unsigned).

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.0.0 (Build 8)** (`ILTimesheet-unsigned.ipa`) over the existing paired installation on iPhone 16 Pro Max (iOS 27.0) without reinstalling or re-pairing — confirming existing paired credentials and production attendance data load cleanly with zero loss.
- Interactively verify on-device flows (keyboard handling, Dynamic Type scaling, haptic feel, check-in/checkout sheets, bulk check-in/checkout per-worker time overrides, evening shift configuration, and live sync against `https://il.esma.eu.org`).
