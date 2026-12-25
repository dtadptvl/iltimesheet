# STATE.md — Current Project State

Last updated: 2026-12-25 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M17 — IL Timesheet **v2.1.1 — Build 13**: Attendance UX Simplification & Permanent Fast-Iteration Policy (`D023`) — **COMPLETED, PROPORTIONALLY VERIFIED (`swift test` 44/44 PASS), PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M17 (v2.1.1 — Build 13)**:
  - **Deterministic Alphabetical & Natural Sorting ([VietnameseSearch.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/VietnameseSearch.swift), [AttendanceService.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/AttendanceService.swift), [AttendanceTabView.swift](App/ILTimesheet/Views/AttendanceTabView.swift), [AttendanceSheets.swift](App/ILTimesheet/Views/AttendanceSheets.swift), [WorkersTabView.swift](App/ILTimesheet/Views/WorkersTabView.swift), [PayrollTabView.swift](App/ILTimesheet/Views/PayrollTabView.swift))**:
    - Sorted all worker lists alphabetically using Vietnamese (`vi_VN`) locale collation (`VietnameseSearch.compareWorkers`) with deterministic birth-year and ID tie-breakers.
    - Sorted all equipment lists in natural ascending alphanumeric order (`IL04, IL09, IL13, IL43, IL75, IL116, IL129, IL148` via `VietnameseSearch.compareEquipment` / `compareEquipmentCodes`), removing unpredictable recent-usage (`lastUsedAt` / `preferredEquipmentIds`) reshuffling and `"Gần đây"` chip highlighting.
  - **Full-Day Chronological Overlap-Aware Time Dropdowns & Removed Redundant External Shortcuts ([DesignSystem.swift](App/ILTimesheet/DesignSystem/DesignSystem.swift), [AttendanceSheets.swift](App/ILTimesheet/Views/AttendanceSheets.swift))**:
    - Deleted external `DSQuickTimeShortcutRow` controls across `ShiftCheckInSheet`, `ShiftCheckOutSheet`, `BulkShiftCheckInSheet`, and `BulkShiftCheckOutSheet`, keeping `Giờ hiện tại` and `Chuẩn ca` strictly inside the dropdown menus and leaving two straightforward rows (`Giờ vào`, `Giờ ra`) without obvious explanatory copy.
    - Fixed restricted time dropdowns (previously hiding afternoon/evening hours at 11:55): `DSTimeMinuteDropdown` and `DSEndTimeDropdown` now always show the full chronological same-day hour range (`00 giờ`..`23 giờ`, 5-minute steps, `Đang làm` first in `Giờ ra`), separating option visibility from attendance validation (clear Vietnamese pre-save validation errors + domain-level rejection of future actual attendance).
    - Added `DSBlockedTimeInterval` overlap filtering across `ShiftCheckInSheet`, `BulkShiftCheckInSheet`, `EditDayAttendanceSheet` (`Thêm phiên mới`), and `EditSingleSessionSheet` (excluding the session being edited and including unsaved draft sessions) so start times inside existing intervals (e.g. `10:00` during `07:00–11:00`) are unavailable while contiguous boundaries (`11:00`, `13:00`) remain selectable, and concrete end times cannot cross a subsequent session.
  - **Auto-Classified Add Session & Unified Draft Commit (`Hủy` / `Xong`) ([ShiftEngine.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/ShiftEngine.swift), [AttendanceService.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/AttendanceService.swift), [AppStore.swift](App/ILTimesheet/State/AppStore.swift), [AttendanceSheets.swift](App/ILTimesheet/Views/AttendanceSheets.swift))**:
    - Removed manual `Tự nhận / Sáng / Chiều / Tối` shift segmented control from `Thêm phiên mới`; new sessions auto-classify via `ShiftEngine.classifyShift(startMinute:endMinute:on:schedules:)` without splitting continuous multi-shift attendance and preserving existing shift classifications when times are unchanged.
    - Replaced fragmented `Lưu phiên mới` / `Lưu theo chuỗi giờ` buttons in `EditDayAttendanceSheet` with unified top-left **`Hủy`** (discards all unsaved drafts with zero DB/sync writes) and top-right **`Xong`** (reconciles dirty `quickText` via order-independent `applyQuickTextToDraft` and commits all adds/edits/deletes atomically via `AttendanceService.applyWorkerDayDraft` with concurrent background-sync revision guard, `Vẫn cấp máy` equipment-overlap confirmation, and zero partial persistence on validation failure). Opening `Thêm phiên mới` without adding creates zero records.
  - **Permanent Fast-Iteration Policy (`D023` — [AGENTS.md](AGENTS.md), [DECISION.md](DECISION.md), [PLAN.md](PLAN.md))**:
    - Adopted proportional verification permanently: routine UI/UX releases run focused Swift Core unit tests + incremental local Xcode 26.3 release builds (`build/DerivedData`) + IPA metadata/architecture/unsigned/SHA-256 verification + direct Telegram IPA delivery, without running heavyweight XCUITest suites, Simulator screen recordings, untouched backend/E2E suites, or waiting for GitHub Actions.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.1.0`, Build `12`): `656d90277b6a875159c5e0427ee76a25ffd14ab6` (provenance `31c641ae73edd21aa9d97e3431332971e42b1a3a`)
  - **Current delivered release (`v2.1.1`, Build `13`) implementation commit**: `250cea9f70fcd44d04622e1c41a35544b9958173`
- **Local Xcode 26.3 v2.1.1 (Build 13) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.1.1`** / **`13`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,350,764 bytes` (`2.24 MiB`)
  - SHA-256: `dde2533137f01827b43b6095a5afff048a45a1e27a6b94bb49e9068ed5a87c97`
- **Telegram Delivery**:
  - **v2.1.1 — Build 13 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 95`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2350764`).
- **Production Backend (`https://il.esma.eu.org`)**:
  - Unmodified and healthy on schema v3 (zero backend changes, zero redeployment, zero production data edits).
- **MiniPC Infrastructure Repo (`dtadptvl/minipc`, `main`)**: Unchanged at `30ef8398f5bd4a4734336428aeb93ee09d21b519`.

## 3. Actual Verification Results (Proportional — D023)
- Swift Core (`swift test` in `Packages/ILTimesheetCore`): **44/44 tests PASS across 4 suites** (`0.740s`, zero warnings — including 3 new Build 13 tests covering Vietnamese alphabetical worker sorting & natural equipment sorting without recent-usage shuffling, `ShiftEngine.classifyShift` auto-classification without splitting continuous sessions, and unified `applyWorkerDayDraft` atomic commit / zero-partial-persistence rollback on overlap & equipment conflicts / concurrent background-sync revision guard / order-independent `applyQuickTextToDraft` reconciliation / historical independence).
- Local Xcode 26.3 Release ARM64 IPA build (`scripts/build_unsigned_ipa.sh --release patch`): **BUILD SUCCEEDED** (`CFBundleShortVersionString = 2.1.1`, `CFBundleVersion = 13`, `Info.plist` & `Config/Default.xcconfig` parity PASS, `arm64`, unsigned, SHA-256 verified).
- Intentionally skipped per Permanent Fast-Iteration Policy (`D023`): XCUITest / UI automation, Simulator video recordings/screenshots, untouched backend `npm test` / E2E suites, and GitHub Actions waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.1.1 (Build 13)** (`ILTimesheet-unsigned.ipa`) over the existing paired installation on **iPhone 16 Pro Max (iOS 27.0)** without reinstalling or re-pairing, confirming existing paired credentials and production attendance remain intact and Settings displays `v2.1.1 (Build 13)`.
- Verify directly on iPhone: Vietnamese A→Z worker sorting and natural equipment sorting (`IL04, IL09, IL13, ..., IL148`), full `00h–23h` time dropdowns without external shortcut buttons, blocked overlapping hours on same-day sessions, auto-classified `Thêm phiên mới`, and unified `Hủy` / `Xong` draft saving in `Chi tiết chấm công`.
