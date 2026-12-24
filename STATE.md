# STATE.md — Current Project State

Last updated: 2026-12-24 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M9 — Active Session Semantics Correction & Local Xcode First Workflow (**v1.0.0 Build 5**) — **COMPLETED, BUILT LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M9**:
  - **Live Production Data Correction (Non-Sensitive Summary)**:
    - Pre-change HMAC-SHA256 R2 backup (`20261224T085031Z`) and post-change backup (`20261224T085042Z`) verified `ok: true`.
    - Live audit confirmed 1 of the 15 previously imported Dec 24 start-only sessions had already been completed by the owner (`16` completed, `14` remaining `incomplete`). Converted ONLY those **14** remaining Dec 24 start-only sessions to `state = "active"` (preserving exact IDs, worker IDs, dates, `startMinute = 780`, rev `1 -> 2`, zero invented equipment/assignments) via `POST https://il.esma.eu.org/api/v1/sync/push` (`seq 71 -> 85`).
    - Verified idempotency (`secondRunOpsNeeded: 0`, `rawReplayDuplicates: 14/14`, `latestSeq: 85`), incremental pull for paired iPhone (`14` session changes from `seq 71`), SQLite `fkCheck: []`, `integrity: ok`, and immediate revocation (`401`) of the temporary token.
  - **Active Session Semantics & UI**:
    - `SessionTextParser` + `AttendanceService.saveDaySessionsFromText`: deliberately entered start-only sessions (`7h30–11h30, 13h`, `13h-`, `13h-?`, `13h-đang làm`) for today's active work become `.active`, while historical/past-date or `.xlsxImport` incomplete records remain `.incomplete`, and overlapping active sessions for the same worker are prohibited.
    - `PayrollEngine` + `ReportingEngine` + `AttendanceTabView` + `WorkersTabView` + `PayrollTabView`: active workers display green `Đang làm`, actual start time, checkout (`Trả máy & ra` / `Kết thúc phiên` + `Chọn giờ ra cụ thể...` custom checkout time) instead of `Vào phiên mới`, appear in `Đang làm` filter and bulk checkout (`Ra hàng loạt`) even when `equipmentId == nil`, and never emit `"Thiếu giờ"` or missing-end-time error warnings; `Thiếu mã máy` remains a separate secondary warning and ordinary new real-time check-ins still strictly require equipment.
  - **Local Xcode First Toolchain**:
    - Verified local **Xcode 26.3 (`Build 17C529`)** (`iphoneos26.2`, `iphonesimulator26.2`, `iOS 26.3` Simulator runtime).
    - Updated `scripts/build_unsigned_ipa.sh` for incremental builds with persistent `build/DerivedData` (and `--clean` option), bumped `CURRENT_PROJECT_VERSION = 5`, and built verified Build `5` unsigned ARM64 IPA locally.

## 2. Repositories, Commits & Build Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Build 5 implementation commit: `b110367635d1cfb6f48257c948abfe8ab6ae3321`
- **Local Xcode 26.3 Build 5 Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData`
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: `1.0.0` / **`5`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `1,406,116 bytes` (`1.34 MiB`)
  - SHA-256: `ae4925af97accb0a2840ce6a3d539826d348abff1daaafdf5b4f4b0a59fcd921`
- **Telegram Delivery**: **SUCCESS** (`ok: true`, `message_id: 85`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 1406116`).
- **MiniPC Infrastructure Repo (`dtadptvl/minipc`, `main`)**: Unchanged at `30ef8398f5bd4a4734336428aeb93ee09d21b519`.

## 3. Actual Test Results
- `swift test` (`Packages/ILTimesheetCore`): **27/27 tests PASS** (`0.602s`, zero compiler warnings — including Build 5 active-session semantics, checkout/bulk-checkout without equipment, mandatory equipment on new check-ins, historical `.incomplete` preservation, and overlap rejection).
- `npm test` (`backend/server`, real SQLite): **5/5 integration suites PASS** (`601ms`).
- Local Xcode 26.3 Release ARM64 build & IPA verification (`scripts/build_unsigned_ipa.sh`): **BUILD SUCCEEDED** (`CFBundleVersion = 5`, `arm64`, unsigned).

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v1.0.0 (Build 5)** (`ILTimesheet-unsigned.ipa`) over your existing paired installation on iPhone 16 Pro Max (iOS 27.0) without reinstalling or re-pairing.
- Allow normal sync (`seq 71 -> 85`) to pull the 14 active Dec 24 sessions and verify green `Đang làm` badges, actual `13h` start times, zero missing-end-time warnings, single checkout + custom checkout time + bulk checkout (`Ra hàng loạt`) on imported active sessions, and wage recalculation after checkout.
