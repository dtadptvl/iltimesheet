# STATE.md — Current Project State

Last updated: 2026-12-25 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M18 — IL Timesheet **v2.1.2 — Build 14**: Vietnamese Given-Name-First Sorting, Gap-Aware Session Entry & Save Reliability (`D024`, under Fast Iteration `D023`) — **COMPLETED, PROPORTIONALLY VERIFIED (`swift test` 47/47 PASS), PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M18 (v2.1.2 — Build 14)**:
  - **Vietnamese Personal-Name Sorting ([VietnameseSearch.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/VietnameseSearch.swift), [ReportingEngine.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/ReportingEngine.swift))**:
    - Implemented `VietnameseSearch.vietnameseNameParts(_:)` and updated `VietnameseSearch.compareWorkers(_:_:)` to sort workers by **Given name (Tên)** → **Middle name (Tên đệm)** → **Family name (Họ)** → full name → birth year → stable UUID using `vi_VN` Vietnamese collation (including diacritics and `Đ`).
    - Removed surname-prefix override in `VietnameseSearch.searchWorkers` and updated `ReportingEngine` worker/equipment sorting so given-name-first worker sorting and natural alphanumeric equipment sorting (`IL04, IL09, IL13, ..., IL148`) apply consistently across attendance, worker selection, bulk workflows, management, payroll, reports, and search results without altering stored names or IDs.
  - **Removed Automatic Shift Classification UI ([AttendanceSheets.swift](App/ILTimesheet/Views/AttendanceSheets.swift))**:
    - Removed the entire `Phân ca tự động` row and shift badge from `Thêm phiên mới`, leaving only `Giờ vào`, `Giờ ra`, `Mã máy` (with inline add), and `Site`, while preserving internal `ShiftEngine.classifyShift` classification for reporting and shift-based navigation.
  - **Gap-Aware Add Session Time Selection & Exact-Minute Support ([DesignSystem.swift](App/ILTimesheet/DesignSystem/DesignSystem.swift), [AttendanceSheets.swift](App/ILTimesheet/Views/AttendanceSheets.swift))**:
    - Updated `DSBlockedTimeInterval` / `DSTimeMenuCatalog` / `DSTimeMinuteDropdown` / `DSEndTimeDropdown` (`allowActiveOption`) and `EditDayAttendanceSheet` suggested-default logic so available times after an existing completed session (e.g. `07:00–11:00`) start from `11:01` (`11:05` on the regular 5-minute dropdown grid, with optional `"Chọn phút lẻ..."` exact-minute wheel picker), while preserving valid existing contiguous sessions untouched in the domain.
    - Inserting a completed session into a gap before a later active session (e.g. `11:05–12:30` between `07:00–11:00` and `12:40–Đang làm`) now automatically defaults to a valid concrete gap interval (`11:05–12:30`), hides `Đang làm` when an active or subsequent session disallows it, and never restricts available hours by automatic shift classification.
  - **Build 13 Crash & Persistence Integrity Fixes ([AttendanceService.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/AttendanceService.swift), [AppStore.swift](App/ILTimesheet/State/AppStore.swift))**:
    - Guarded `if completedIntervals.count >= 2` before `for i in 1..<completedIntervals.count` in `AttendanceService.applyWorkerDayDraft`, eliminating the `1..<0` runtime crash on active-only days, adding the first active session, or saving an empty draft after deleting all sessions.
    - Added transactional `AttendanceService.commitWorkerDayDraft` and updated `AppStore.applyWorkerDayDraftResult` so `localStore.save(candidate)` runs BEFORE mutating live `db`; any persistence failure rolls back completely, leaves live records, payroll, and sync outbox untouched, keeps the editor open with the editable draft intact, and surfaces a clear Vietnamese error instead of false success.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.1.1`, Build `13`): `250cea9f70fcd44d04622e1c41a35544b9958173` (provenance `07dc2505ac1b241e09bc702d489b96c1df9b80d4`)
  - **Current delivered release (`v2.1.2`, Build `14`) implementation commit**: `92ec0bff1a8c2bf7b55451a4d6303883dd0096d2`
- **Local Xcode 26.3 v2.1.2 (Build 14) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.1.2`** / **`14`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,374,712 bytes` (`2.26 MiB`)
  - SHA-256: `f89e91baf22875063f93592d532c997616ee05449f22691c55d30328187e7a24`
- **Telegram Delivery**:
  - **v2.1.2 — Build 14 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 96`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2374712`).
- **Production Backend (`https://il.esma.eu.org`)**:
  - Unmodified and healthy on schema v3 (zero backend changes, zero redeployment, zero production data edits).
- **MiniPC Infrastructure Repo (`dtadptvl/minipc`, `main`)**: Unchanged at `30ef8398f5bd4a4734336428aeb93ee09d21b519`.

## 3. Actual Verification Results (Proportional — D023)
- Swift Core (`swift test` in `Packages/ILTimesheetCore`): **47/47 tests PASS across 4 suites** (`0.662s`, zero warnings — including focused Build 14 tests for Vietnamese given-name-first sorting `Tên → Tên đệm → Họ → năm sinh` + diacritics/`Đ` + search order, gap insertion `11:05–12:30` between `07:00–11:00` completed and `12:40–Đang làm` active + overlap rejection, empty/active-only/single-completed draft handling without `1..<0` crash, and transactional `commitWorkerDayDraft` persistence failure rollback + disk reload verification).
- Local Xcode 26.3 Release ARM64 IPA build (`scripts/build_unsigned_ipa.sh --release patch`): **BUILD SUCCEEDED** (`CFBundleShortVersionString = 2.1.2`, `CFBundleVersion = 14`, `Info.plist` & `Config/Default.xcconfig` parity PASS, `arm64`, unsigned, SHA-256 verified).
- Intentionally skipped per Permanent Fast-Iteration Policy (`D023`): XCUITest / UI automation, Simulator video recordings/screenshots, untouched backend `npm test` / E2E suites, and GitHub Actions waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.1.2 (Build 14)** (`ILTimesheet-unsigned.ipa`) over the existing paired installation on **iPhone 16 Pro Max (iOS 27.0)** without reinstalling or re-pairing, confirming existing paired credentials and production attendance remain intact and Settings displays `v2.1.2 (Build 14)`.
- Verify directly on iPhone: Vietnamese given-name-first worker sorting (`Tên → Tên đệm → Họ`), removal of `Phân ca tự động` in `Thêm phiên mới`, inserting a completed session in the gap between `07:00–11:00` and `12:40–Đang làm` (e.g. `11:05–12:30`), optional `Chọn phút lẻ...`, and saving active-only or emptied day drafts via `Xong`.
