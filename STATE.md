# STATE.md — Current Project State

Last updated: 2026-12-30 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M56 — IL Timesheet **v2.11.3 — Build 49: Attendance Reliability & Workflow UX** (`D063`) — **COMPLETED, VERIFIED ACROSS SWIFT CORE (`112/112`), BACKEND (`29/29`), WEB (`26/26` + CLEAN `tsc && vite build` + LIVE CHROMIUM E2E `CASES C, D, E`), AND LIVE `iPhone 17 Pro Max` (iOS 26.2 SIMULATOR) INTERACTION RECORDING (`v2113_native_simulator_cases_ab.mp4`), DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.11.3`, `schemaVersion: 4`) WITH PRE/POST ENCRYPTED R2 BACKUPS, AND DELIVERED VIA TELEGRAM (`#158`)**.
- **Completed & Verified in M56 (v2.11.3 — Build 49)**:
  - **P1-1 — Native Stale Main-Screen Attendance Status After Subsequent Same-Day Check-In (`AttendanceTabView.swift`)**:
    - Scoped `DailyWorkerRowItem.id` by section (`active|`, `incomplete|`, `completed|`), eliminated redundant `.id(entry.id)` and `.id("active|...")` / `.id("completed|...")` wrappers on `ForEach` blocks inside `LazyVStack`, precomputed `DSGroupedRowPosition` rows, and extracted 1-minute `TimelineView` tickers out of the outer `ScrollView` + `LazyVStack` into the active hero summary and `LiveActiveWorkerAttendanceCard`. Morning→afternoon re-check-in immediately moves returning workers to `Đang làm` without restart while preserving lazy rendering and scroll position.
  - **P1-2 — Native Intermittently Unresponsive `Chọn máy` in Bulk Check-In (`AttendanceSheets.swift`)**:
    - Flattened `BulkShiftCheckInSheet` from nested `VStack { LazyVStack }` into a single top-level `LazyVStack` directly inside `ScrollView`, consolidated 4 stacked `.sheet(...)` modifiers into a single `.sheet(item: $activeSheet)` enum (`BulkCheckInActiveSheet`) with unique per-tap `UUID` tokens, expanded `Chọn máy` & `Giờ riêng` hit targets to `minHeight: 44` with `.contentShape(Rectangle())`, cleared search keyboard focus on tap, and guarded `reconcileStaleSessionsIfNeeded()` with a read-only check.
  - **Bulk Checkout Search (`Ra ca` — Native iOS & Web)**:
    - Added accent-insensitive worker/birth-year/CCCD/equipment search changing visibility only (zero idle draft writes, preserving hidden selections, overrides, scheduled intent, and unresolved operations), filtered `Chọn kết quả (M)` / `Bỏ chọn kết quả`, hidden-selected counters, and 1-tap `Xem tất cả` banner when unresolved submissions are hidden by the query.
  - **Direct Time Editing in Integrated Worker Registration (`Vào ca → Thêm người vào ca` — Native iOS & Web)**:
    - Removed `Giờ riêng cho người này` / `Giờ riêng` activation toggles; `Giờ vào` and `Giờ ra` are immediately visible and editable from shared check-in hours (preserving restored custom overrides verbatim, retaining shared-hour semantics when unchanged, showing `Về giờ chung` when customized, and resetting cleanly to shared defaults on `Lưu & thêm tiếp`).
  - **Universal Smart Equipment Picker (`DesignSystem.swift`, `AttendanceSheets.swift`, `SmartEquipmentPickerModal.tsx`, `AttendanceModals.tsx`)**:
    - Replaced all legacy `<select>`/`Picker` + inline `Thêm mã máy mới (VD: IL20)` controls in `QuickAddWorkerSessionSheet`, `EditDayAttendanceSheet` (`Thêm phiên mới`, `Nhập nhanh`), `EditSingleSessionSheet`, `QuickAddSessionModal`, and `DayDetailModal` (`Sửa phiên`, `Thêm phiên mới`) with the unified Smart Equipment Picker.
    - Added `allowSelectingOccupied` for historical/completed sessions (displaying contextual live holder info while allowing direct historical selection without altering live custody or triggering transfers) while preserving live custody, explicit transfer confirmation, Scheduled Checkout custody, and target-session Site isolation on active sessions.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Local IPA build implementation commit (`v2.11.3 — Build 49`): `89fdf2be243f15116301cd4920fdee69cc83deed` (see latest `git log` on `main` for published commit hashes sharing identical Git trees).
  - Delivered unsigned ARM64 IPA (`Telegram #158`):
    - File: `ILTimesheet-unsigned.ipa` (`CFBundleShortVersionString = 2.11.3`, `CFBundleVersion = 49`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`).
    - Size: `3,741,085` bytes (`3.6M`).
    - SHA-256: `cd9f3f30027fafa29ae2a619c498142ca28f8b95cf67f2d1ad8a09c818b7d3c7`.
    - Binary verification: non-fat `Mach-O 64-bit executable arm64`, `code object is not signed at all`.
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.11.3","schemaVersion":4}`.
  - Live Web bundle verified: `assets/index-CgW4OX9S.css`, `assets/index-CjOhnzfZ.js`; unauthenticated `/api/web/auth/session` returns `{"authenticated":false}`.
  - Pre-deploy & post-deploy DB audits 100% identical: `integrity_check = ok`, `foreign_key_check = 0`, `schemaVersion = 4`, `1` active Site, `57` active workers, `40` active equipment, `395` non-deleted sessions (`34` live active sessions on `2026-12-30`, `0` scheduled active), `34` open custody assignments, `0` inconsistent active sessions without open custody, `22` payments, `2` active paired devices, `changeLogSeq = 1798`, `33` `scheduled_checkout_audit` rows — zero unintended mutations.
  - Pre-deploy encrypted R2 backup: `hourly/il-timesheet-20261230T085101Z.tar.gz.enc` (`sha256=91513d3017cef941cbded644ec5cf46d0d4d0b1dcb06936e561d0c57ee8a1e8d`, `407,504` bytes).
  - Post-deploy encrypted R2 backup: `hourly/il-timesheet-20261230T085119Z.tar.gz.enc` (`sha256=fdbb30a87e52602fe102d1aebb1c416e00c87f1c3ebc558a3cd9942018304cde`, `407,504` bytes).
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.11.2/src`.

## 3. Actual Verification Results
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **112/112 PASS** (`93/93` Swift Testing across 9 suites + `19/19` XCTest).
- **Backend (`cd backend/server && npm test`)**: **29/29 PASS (`4.56s`)**.
- **Web Unit Tests & Build (`cd web && npm test && npm run build`)**: **26/26 PASS (`476ms`)** + clean `tsc --noEmit && vite build` (`assets/index-CjOhnzfZ.js`, `assets/index-CgW4OX9S.css`).
- **Live Chromium Web E2E (`agent-browser` against isolated Fastify + SQLite)**: **PASS (`Cases C, D, E`)** — verified accent-insensitive `Ra ca` search (`hang`), equipment-code search (`IL02`), hidden-selection count (`Khớp 1/3 · Đã chọn 1 (1 đang ẩn)`), filtered select-all, `0` idle `localStorage` writes on search typing, `0` old custom-time toggles in `Thêm người`, historical selection of live-occupied `IL01` inside `Chi tiết chấm công → Sửa phiên` with live today custody (`3` open assignments) 100% preserved, plus visual inspection of 3 Web screenshots (catching & fixing 2-column wrapping inside Web `Thêm người` direct time controls).
- **Native iOS Simulator Interactive Verification & H.264 Recording (`iPhone 17 Pro Max`, iOS 26.2 Simulator)**:
  - Exercised real SwiftUI taps across 30 workers (`--v2113-empty-30`) recorded to `v2113_native_simulator_cases_ab.mp4` (`81M`): verified empty state, `Vào ca → Thêm người` direct `Giờ vào`/`Giờ ra` without toggle, 5+3 consecutive single-tap `Chọn máy` picker openings with zero scroll-to-unstick, morning check-in (`Đang làm · 5`), `Ra ca` search + filtered select + `12:00` morning checkout (`Đã hoàn tất · 5`), afternoon re-check-in of 3 completed workers immediately displaying `Đang làm · 3`, `Đã hoàn tất · 2`, and `Ra ca (3 người đang làm)` without app restart, and `Chi tiết chấm công → Thêm phiên mới` opening `DSEquipmentQuickPickerSheet` (`Chọn máy · Nguyễn Văn An`) with zero legacy inline equipment input.
  - Note: Local Xcode Simulator runtime is iOS 26.2 (not physical iPhone iOS 27.0); final physical-device acceptance on iPhone 16 Pro Max (iOS 27.0) remains owner-only.

## 4. Remaining Owner-Only Actions
1. Sign and sideload `ILTimesheet-unsigned.ipa` (**`v2.11.3 — Build 49`**, Telegram `#158`) onto iPhone 16 Pro Max (iOS 27.0) and verify morning→afternoon status transitions, repeated `Chọn máy` taps across a long list, `Ra ca` search, direct time editing in `Thêm người vào ca`, and the unified equipment picker inside `Chi tiết chấm công`.
2. Refresh `https://il.esma.eu.org` in browser to load Web `v2.11.3` (`assets/index-CjOhnzfZ.js`).
