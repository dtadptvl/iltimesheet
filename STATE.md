# STATE.md — Current Project State

Last updated: 2026-12-25 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M20 — IL Timesheet **v2.2.1 — Build 16**: Compact UX Refinement (`D026`, under Fast Iteration `D023`) — **COMPLETED, PROPORTIONALLY VERIFIED, PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M20 (v2.2.1 — Build 16)**:
  - **Daily Worker Card Layout ([AttendanceTabView.swift](App/ILTimesheet/Views/AttendanceTabView.swift))**:
    - Dedicated full-width wrapping row for worker full name and birth year (`fixedSize(horizontal: false, vertical: true)` — never truncated to fit badges or actions).
    - Status badges (`Đang làm` / `Hoàn tất` / `Chưa chốt giờ`, `Thiếu mã máy`, `Đã xóa`) and Site positioned neatly beneath the identity row.
    - Compact Stop, Plus, and Pencil action buttons aligned alongside daily totals (`Tổng` + daily wage) in the card footer.
  - **Local Save/Discard in Attendance Details ([AttendanceSheets.swift](App/ILTimesheet/Views/AttendanceSheets.swift), [AppStore.swift](App/ILTimesheet/State/AppStore.swift))**:
    - Removed global `Hủy` and `Xong` buttons from `EditDayAttendanceSheet` (`Chi tiết chấm công`), replacing them with a plain non-saving `Đóng` dismiss button.
    - Removed `Thêm vào danh sách`; expanded `Thêm phiên mới` and `Nhập nhanh` (renamed from `Nhập nhanh dạng văn bản (nâng cao)`) each replace their collapse chevron with local **X** (discard unsaved input & collapse) and **Checkmark** (validate & save immediately via transactional `AppStore.commitTransaction`, refreshing session list, totals, payroll, and sync state immediately while preserving previously saved edits and preventing partial persistence on local disk errors).
  - **Direct Returning-Worker Popup ([AttendanceSheets.swift](App/ILTimesheet/Views/AttendanceSheets.swift), [AttendanceTabView.swift](App/ILTimesheet/Views/AttendanceTabView.swift))**:
    - Added compact `QuickAddWorkerSessionSheet` (`Thêm phiên mới`, `.presentationDetents([.medium, .large])`) opened directly when tapping `+` on a daily worker card, preselecting that worker & date and showing only `Giờ vào`, `Giờ ra`, `Mã máy`, `Site`, plus top-bar `X` (cancel) and `✓` (save immediately).
  - **Two-Column Time Picker ([DesignSystem.swift](App/ILTimesheet/DesignSystem/DesignSystem.swift))**:
    - Replaced nested Hour → Minute menus in `DSTimeMinuteDropdown` and `DSEndTimeDropdown` with `DSTwoColumnTimePickerSheet` — simultaneously visible, independently selectable native wheel columns (`00–23` hours + `00, 05, ..., 55` minutes) with 1-tap `Đang làm`, `Hiện tại`, `Gợi ý`, and `Phút lẻ` exact-minute toggle, applied consistently across check-in, checkout, adding/editing sessions, and bulk time overrides while preserving exact existing timestamps verbatim.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.2.0`, Build `15`): `9850d9f2c64f5b312615a553e04ed0c6b1500ab0` (provenance `cecc5eff283fc4071517318d87bcaa819f50d20d`)
  - **Current delivered release (`v2.2.1`, Build `16`) implementation commit**: `a60e9ab8d4ec6b206022d3be52d10dbf78ca44b3`
- **Local Xcode 26.3 v2.2.1 (Build 16) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.2.1`** / **`16`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,225,897 bytes` (`2.12 MiB`)
  - SHA-256: `cc4fcfbfb2b252d81a77d4c843a4310228015ac7b67a5e73b2abc4d0981b23ff`
- **Telegram Delivery**:
  - **v2.2.1 — Build 16 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 98`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2225897`).
- **Production Backend (`https://il.esma.eu.org`)**:
  - Unmodified and healthy on schema v3 (zero backend changes, zero redeployment, zero production data edits).
- **MiniPC Infrastructure Repo (`dtadptvl/minipc`, `main`)**: Unchanged at `30ef8398f5bd4a4734336428aeb93ee09d21b519`.

## 3. Actual Verification Results (Proportional — D023)
- Focused Swift Core tests (`swift test --filter "dayFirstRoundingPayrollAndImmediateEquipmentReuse|localPersistenceFailureRollsBackCleanly|emptyAndSingleCompletedIntervalDrafts"`): **3/3 tests PASS** (`0.053s`).
- Local Xcode 26.3 Release ARM64 IPA build (`scripts/build_unsigned_ipa.sh --release patch`): **BUILD SUCCEEDED** (`CFBundleShortVersionString = 2.2.1`, `CFBundleVersion = 16`, `Info.plist` & `Config/Default.xcconfig` parity PASS, `arm64`, unsigned, SHA-256 verified).
- Intentionally skipped per Permanent Fast-Iteration Policy (`D023`): XCUITest, Simulator recordings/screenshots, untouched backend `npm test` / E2E suites, and GitHub Actions waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.2.1 (Build 16)** (`ILTimesheet-unsigned.ipa`) over the existing paired installation on **iPhone 16 Pro Max (iOS 27.0)** without reinstalling or re-pairing, confirming existing paired credentials and production data remain intact and Settings displays `v2.2.1 (Build 16)`.
- Verify directly on iPhone: full-width worker card names without truncation, local X/Checkmark immediate save/discard for `Thêm phiên mới` and `Nhập nhanh` in `Chi tiết chấm công`, direct compact `+` popup for returning workers, and simultaneous two-column wheel time picker across all time selectors.
