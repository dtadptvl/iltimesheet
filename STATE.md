# STATE.md — Current Project State

Last updated: 2026-12-24 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M10 — Attendance Input UX & Integrity Repairs (**v1.0.0 Build 6**) — **COMPLETED, BUILT LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M10**:
  - **P1-1 Closure (Parser/Formatter Round-Trip)**:
    - Added canonical multi-line editable attendance formatting (`SessionTextParser.formatSessionsForEditing`, `13h-` for active sessions, `7h30-11h30\n13h-`), read-only display (`13h – Đang làm`), and preserved `13h-?` as explicit `.incomplete`.
    - Fixed `SessionTextParser.splitIntoChunks` to preserve two-word `"-đang làm"` / `"– Đang làm"` tokens across whitespace splitting so canonical, display, and legacy Build 5 active text all parse cleanly and saving unchanged text preserves IDs, times, equipment, sites, and active/completed states with **0** unnecessary pending mutations.
  - **P1-2 Closure (Active Equipment Correction vs Real SQLite)**:
    - Replaced fabricated return+recreate handovers in `AttendanceService` with unified in-place `syncEquipmentAssignment` updates across structured and text edits (`correct_equipment` audit event) and update-before-create batch ordering in `SelfHostedSyncEngine`.
    - Verified against **real SQLite** (`backend/server/test/server.test.mjs` + live Swift-to-SQLite HTTP E2E): correcting an active session from `IL-001` to `IL-020` and immediately assigning `IL-001` to another worker in one batch produces **0** conflicts, frees `IL-001`, updates `aA1` in-place to `IL-020`, keeps `PRAGMA foreign_key_check == []`, and converges identically across restart and fresh-install recovery (`since=0`).
    - Confirmed existing production backend (`https://il.esma.eu.org`, `schemaVersion = 2`) already supports in-place active assignment updates cleanly; no backend redeployment or production DB modification was required.
  - **Attendance Input UX Improvements**:
    - Explicit `Đang làm` / `Hoàn tất` session state selector in `EditSingleSessionSheet` and `EditDayAttendanceSheet` inline structured add (`endMinute: Int?` in `AttendanceService.upsertStructuredSession`), hiding end-time picker and overnight toggle when active, preserving active state and stable session ID on open without fabricating an end time, and allowing intentional completion in place.
    - Check-in time selection (`Giờ hiện tại` default vs earlier `Chọn giờ vào`, rejecting future times in `Asia/Ho_Chi_Minh`) across `QuickStartSessionSheet`, `AddAttendanceSheet` (real-time mode), and `BulkCheckInSheet`.
    - Uppercase equipment input normalization across all equipment fields (`WorkersTabView`, `QuickStartSessionSheet`, `AddAttendanceSheet`, `EditDayAttendanceSheet`, `EditSingleSessionSheet`, `BulkCheckInSheet`) via `.textInputAutocapitalization(.characters)`, paste normalization (`Equipment.uppercaseInput`), and domain-level `Equipment.normalize` (`il43 -> IL43`, `il-020 -> IL-020`, preserving digits/hyphens, preventing case-only duplicates).
    - Multi-line native quick attendance text input (`TextField(..., axis: .vertical)`) with live parse preview, full `h`/`g`/`:` Vietnamese time grammar (`7h30-11h30`, `7g30-11g30`, `7:30-11:30`, `13h`, `13h-`, `13g-`, `13:00-`, `7h30-11:30 / 13g`), guard against background sync overwriting unsaved text (`didLoadInitialFields`), and heterogeneous mixed known/unknown (`nil`) per-session metadata protection (`Set(sessions.map(\.equipmentId))`).

## 2. Repositories, Commits & Build Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous Build 5 commit: `4faafe0ffe5ef1170540b4adb439e205d96b966a`
  - Build 6 implementation commit: `830283ef36f6f64d360d45f796d1bb05358d0ee4`
- **Local Xcode 26.3 Build 6 Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: `1.0.0` / **`6`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `1,467,341 bytes` (`1.40 MiB`)
  - SHA-256: `fe00233073e8ca5c0a068797133b2f5c272ef2f170c9b98ace19b64f9f9cd227`
- **Telegram Delivery**: **SUCCESS** (`ok: true`, `message_id: 86`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 1467341`).
- **Production Backend (`https://il.esma.eu.org`)**: Verified healthy (`{"ok":true,"db":"ok","service":"il-timesheet","version":"1.0.0","schemaVersion":2}`); production data and paired device credentials untouched.
- **MiniPC Infrastructure Repo (`dtadptvl/minipc`, `main`)**: Unchanged at `30ef8398f5bd4a4734336428aeb93ee09d21b519`.

## 3. Actual Test Results
- `swift test` (`Packages/ILTimesheetCore`): **29/29 tests PASS** (`0.641s`, zero compiler warnings — including Build 6 flexible `h`/`g`/`:` parser & canonical/legacy round-trip, structured active create/edit/complete, custom single & bulk check-in times, uppercase equipment normalization & deduplication, mixed known+unknown metadata protection, and all 11 payroll boundaries).
- `npm test` (`backend/server`, real SQLite): **6/6 integration suites PASS** (`457ms`, including Build 6 P1-2 in-place active equipment correction + immediate old-code reuse + `PRAGMA foreign_key_check == []` + `pullSince(0)` snapshot verification).
- Live Swift-to-SQLite HTTP E2E (`liveSQLiteAssignmentIntegrityEndToEnd` against real Fastify + SQLite): **PASS** (`0.156s`, verifying Build 3 orphan prevention + Build 6 P1-2 active equipment correction `IL-001 -> IL-020` + immediate reuse of `IL-001` by Worker B + fresh-install recovery + SQLite `fkViolations: 0`).
- Local Xcode 26.3 `iphonesimulator` Debug build: **BUILD SUCCEEDED** (`1m32s`), **interactive iOS Simulator UI verification SKIPPED / UNVERIFIED** (Simulator boot stalled in `MCProfile.migrator` Data Migration; owner instructed to skip Simulator and verify UI directly on the physical iPhone).
- Local Xcode 26.3 Release ARM64 IPA build & verification (`scripts/build_unsigned_ipa.sh`): **BUILD SUCCEEDED** (`1m23s`, `CFBundleVersion = 6`, `arm64`, unsigned).

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v1.0.0 (Build 6)** (`ILTimesheet-unsigned.ipa`) over the existing paired installation on iPhone 16 Pro Max (iOS 27.0) without reinstalling or re-pairing.
- Interactive UI verification (skipped on Simulator) directly on the physical iPhone:
  1. Adding a new active session (`Đang làm`) without an end time and editing an existing active session's start time/equipment/site/notes without ending it.
  2. Completing an active session manually (`Hoàn tất`) and verifying no duplicate session is created.
  3. Single-worker (`Vào phiên mới` / `Thêm chấm công`) and bulk (`Vào hàng loạt`) check-in using both `Giờ hiện tại` and earlier `Chọn giờ vào`.
  4. Uppercase keyboard & paste normalization across equipment code fields (`il43 -> IL43`, `il-020 -> IL-020`).
  5. Multi-line quick attendance text editing (`7h30-11h30\n13h-`, `h`/`g`/`:` notations), unchanged save round-trip, and active equipment correction syncing cleanly to `https://il.esma.eu.org`.
