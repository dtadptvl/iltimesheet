# STATE.md — Current Project State

Last updated: 2026-12-25 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M16 — IL Timesheet **v2.1.0 — Build 12**: Attendance Entry Simplification, Native Time Dropdowns, Historical Attendance Independence & Permanent Automatic Versioning — **COMPLETED, VERIFIED WITH UNIT, LIVE SQLITE E2E & LIVE INTERACTIVE XCUITEST, PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M16 (v2.1.0 — Build 12)**:
  - **Invisible Time Dropdowns Fixed ([DesignSystem.swift](App/ILTimesheet/DesignSystem/DesignSystem.swift))**:
    - Confirmed root cause: `FiveMinuteUIDatePicker` wrapped compact `UIDatePicker` in `UIViewRepresentable` without `sizeThatFits` under `.fixedSize()`, collapsing to `0x0` on physical iOS 27 hardware while leaving only the text label visible.
    - Replaced `FiveMinuteUIDatePicker` / `DSFiveMinuteTimePicker` / `DSTimeChoiceControl` with pure native SwiftUI `DSTimeMinuteDropdown` and `DSEndTimeDropdown` (guaranteed-visible 42pt+ bordered pill button + native `Menu` with 1-tap `Giờ hiện tại`/`Chuẩn ca` shortcuts and clean Hour → 5-minute `00..55` submenus).
    - Removed all `(5p)`, `(bước 5 phút)`, `Đổi (5p)`, and `Chọn giờ thực tế (bước 5 phút)` wording; exact untouched timestamps (`08:03`, `10:08`, `10:17`, legacy `24:00`) display and save verbatim until explicitly changed.
  - **Unified Start/End Interaction & Overnight UI Removal ([AttendanceSheets.swift](App/ILTimesheet/Views/AttendanceSheets.swift))**:
    - Removed separate `Đang làm` / `Hoàn tất` segmented controls and `Làm qua nửa đêm (+1 ngày)` toggles across `Vào ca`, `Vào ca hàng loạt`, `Thêm phiên mới`, `Sửa phiên`, `Ra ca`, and `Cấu hình Ca tối` while preserving existing historical overnight data, compatibility fields, and payroll rules in `ILTimesheetCore`.
    - In `DSEndTimeDropdown`, **`Đang làm`** is ALWAYS the first option, followed by valid same-day concrete end times (`> startMinute`, `<= maxAllowedMinute`); checkout sheets require a concrete end time via `DSTimeMinuteDropdown`.
  - **Editable Attendance Date, Compact Form & Historical Attendance Independence ([AttendanceSheets.swift](App/ILTimesheet/Views/AttendanceSheets.swift), [AttendanceService.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/AttendanceService.swift), [AppStore.swift](App/ILTimesheet/State/AppStore.swift))**:
    - Added `DSDateSelectorRow` (editable non-future date selector) in both single `Vào ca` and `BulkShiftCheckInSheet`, defaulting to the Attendance tab's date and updating shift schedules, worker eligibility, equipment availability, and untouched time defaults when changed.
    - Added `AttendanceService.bulkRecordAttendance` and `suggestedNonOverlappingStartMinute`: completed historical entries route directly through `upsertStructuredSession` so workers currently active today and equipment currently held today remain selectable for other dates without ever creating temporary active sessions or modifying today's live session/custody.
    - Compacted `Vào ca` into Date → Shift → compact 4-row searchable Worker (full expand on `Xem thêm`) → compact 8-chip Equipment (full expand on `Xem thêm`) → Start/End Time → Site (`Trịnh Xá`) → Confirm.
    - Fixed full-width `.contentShape(Rectangle())` tap target on `Thêm phiên mới` and auto-clearing of obsolete validation errors on field edits.
  - **Permanent Automatic Release Versioning Policy (D022 — [Config/releases.json](Config/releases.json), [scripts/release_version.py](scripts/release_version.py), [scripts/build_unsigned_ipa.sh](scripts/build_unsigned_ipa.sh))**:
    - Enforced SemVer (`MARKETING_VERSION`) + strictly monotonic integer build (`CURRENT_PROJECT_VERSION`) increments on every delivered release via `scripts/build_unsigned_ipa.sh --release <patch|minor|major|auto>`, with pre/post `Info.plist` parity verification, duplicate/stale release rejection, and `--ensure` idempotency so ordinary dev builds and retries do not consume release versions.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.0.0`, Build `11`): `bdce4d6a8f6267a1d7d8477b4c9e18af09d4b2e2`
  - **Current delivered release (`v2.1.0`, Build `12`) implementation commit**: `656d90277b6a875159c5e0427ee76a25ffd14ab6`
- **Local Xcode 26.3 v2.1.0 (Build 12) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release minor`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.1.0`** / **`12`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,334,064 bytes` (`2.23 MiB`)
  - SHA-256: `58367ecbd4f6ab685240a0431e8e41830c987df4095c45468fbcfcf87460c7fb`
- **Telegram Delivery**:
  - **v2.1.0 — Build 12 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 93`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2334064`).
  - **Interactive Simulator Verification Recording (`sendVideo`)**: **SUCCESS** (`ok: true`, `message_id: 94`, `file_name: ILTimesheet_v2.1.0_Build12_Interactive.mp4`, `file_size: 9794988`, `duration: 174s`).
- **Production Backend (`https://il.esma.eu.org`)**:
  - Unmodified and healthy on schema v3 (zero backend deployment or production data migration required; live production records untouched).
- **MiniPC Infrastructure Repo (`dtadptvl/minipc`, `main`)**: Unchanged at `30ef8398f5bd4a4734336428aeb93ee09d21b519`.

## 3. Actual Test & Interactive Verification Results
- Release Versioning Regression Suite (`python3 scripts/test_release_version.py`): **7/7 assertions PASS** (`2.0.0/11 -> 2.1.0/12 -> 2.1.1/13 -> 2.1.2/14 -> 2.2.0/15 -> 3.0.0/16`, `--ensure` dev/retry protection, stale/duplicate rejection, `pbxproj` override rejection).
- Swift Core (`swift test` in `Packages/ILTimesheetCore`): **41/41 tests PASS across 4 suites** (`0.654s`, zero warnings — including Build 12 single & bulk historical attendance independence for active-today workers/equipment, future-date rejection, non-overlapping `10:10` suggestion after `07:00–10:08`, `10:00` overlap rejection vs `10:30` active creation, active start edit without completion, concrete end completion & return, and exact-minute `07:00–10:08` preservation).
- Backend SQLite Integration (`npm test` in `backend/server`): **8/8 suites PASS** (`735ms`).
- Live Swift-to-SQLite HTTP E2E (`liveSQLiteAssignmentIntegrityEndToEnd`): **PASS** (`0.561s`, `integrity: ok`, `fkViolationsCount: 0` — verifying bulk historical completed attendance for an active worker syncs cleanly and survives fresh-install recovery without altering live active custody).
- Live Interactive XCUITest (`ILTimesheetUITests` on `iPhone 17 Pro Max`, `iOS 26.3`, zero mocks, real taps): **PASS** (`140.8s`) + frame-by-frame video inspection confirming:
  - Opening `Vào ca`, switching editable Date (`25/12 -> 23/12`), selecting `Ca chiều`, selecting active-today worker (`Lê Văn Cường · 1990`) + live-held equipment (`IL03`).
  - Actually tapping `Giờ vào: 13:00` → `13 giờ` → `13:15` (pill visibly updated to `13:15`) and tapping `Giờ ra: 17:00` → verifying **`Đang làm`** as FIRST option → `17 giờ` → `17:15` (pill visibly updated to `17:15`), saving `23/12` (`4h`, `100.000 đ`), and confirming Today (`25/12`) remained active & untouched.
  - Opening `Sửa phiên` on `07:00–10:08` confirming exact `07:00` & `10:08` preserved with zero `(5p)` lock and zero overnight toggle; expanding `Thêm phiên mới` confirming automatic non-overlapping `10:10` + `Giờ ra: Đang làm`; tapping `10 giờ` → `10:30` & saving active session; editing active `10:30` → `10:25` while keeping `Giờ ra: Đang làm`.
- Local Xcode 26.3 Release ARM64 IPA build (`scripts/build_unsigned_ipa.sh --release minor`): **BUILD SUCCEEDED** (`CFBundleShortVersionString = 2.1.0`, `CFBundleVersion = 12`, `arm64`, unsigned).

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.1.0 (Build 12)** (`ILTimesheet-unsigned.ipa`) over the existing paired installation on **iPhone 16 Pro Max (iOS 27.0)** without reinstalling or re-pairing, confirming existing paired credentials and production attendance remain intact and Settings displays `v2.1.0 (Build 12)`.
- Verify on hardware: visible tappable `Giờ vào` / `Giờ ra` dropdowns (with `Đang làm` first in `Giờ ra`), editable Date inside single & bulk `Vào ca` adding completed historical attendance for an active-today worker, exact-minute preservation on existing records, and live sync against `https://il.esma.eu.org`.
