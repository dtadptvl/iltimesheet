# STATE.md — Current Project State

Last updated: 2026-12-25 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M15 — IL Timesheet V2 Attendance Rendering Integrity & Equipment Override Lifecycle (**v2.0.0 Build 11**) — **COMPLETED, VERIFIED WITH AUTOMATED SWIFT/SQLITE TESTS & LIVE SIMULATOR RECORDING, BUILT LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M15 (Build 11)**:
  - **P1-1 — Stale Attendance Cards Across Date & Scope Transitions (`AttendanceTabView.swift`)**:
    - Confirmed root cause: `AttendanceTabView` previously placed `workspaceHeaderCard`, `bannersStack`, `filterStrip`, and `contentSection` inside a `LazyVStack`, switched between `WorkerShiftCard` and `AllDayWorkerCard` via `if/else` where both `ForEach` loops shared bare `worker.id` row identities, and mutated `store.selectedDate` and `@State scope` separately without invalidating list container identity — allowing iOS 26/27 lazy cell recycling to leave Dec 25 active cards visibly rendered under Dec 24 `Cả ngày` (and stale historical cards when returning to today) until scrolling.
    - Replaced `LazyVStack` with an eager `VStack` inside `ScrollViewReader` + `ScrollView` (smooth for 20–50 workers with zero lazy cell recycling hazards).
    - Computed header metrics, filter counts, banners, FAB checkout counts, and visible row models from a single per-render `AttendanceDisplaySnapshot`, attached composite `.id(snapshot.listIdentity)` (`date|scope|filter|site`) + `.transaction { $0.animation = nil }` to `contentSection`, keyed rows by composite `date|scope|workerId`, made `navigateToDate(_:)` atomic without animation while clearing transient sheet targets, and bound Stop/Pencil actions via date-pinned `openCheckoutSafely` / `openEditSafely` (`AttendanceEditTarget`).
  - **P1-2 — Equipment-Overlap Exception Lifecycle (`DomainModels.swift`, `AttendanceService.swift`, `AppStore.swift`, `AttendanceSheets.swift`)**:
    - Added backward-compatible `EquipmentOverlapApproval(conflictingSessionId, equipmentId, approvedAt)` and `approvedEquipmentOverlaps: [EquipmentOverlapApproval]?` on `AttendanceSession` (persisted verbatim in SQLite `attendance_sessions.payload_json`; zero backend schema change or MiniPC redeployment required).
    - `startRealTimeSession(..., allowEquipmentTimeOverlap: true)` persists exact approved conflicting session IDs + `equipment_overlap_override` audit; `endRealTimeSession` (same-day and midnight-crossing) and `upsertStructuredSession` exclude ONLY previously approved conflicts for the same `equipmentId`, allowing normal single and bulk checkouts to succeed cleanly across app restart and fresh SQLite sync recovery without re-blocking.
    - Genuinely NEW unapproved conflicts still reject with `DomainError.equipmentTimeConflict` (no blanket exemption) and present explicit confirmation (`Vẫn ra ca & trả máy` / `Hủy`) in `ShiftCheckOutSheet` and `BulkShiftCheckOutSheet` (tracking typed `BulkOperationResult.equipmentOverlapConflictWorkerIds` and retrying ONLY failed conflicting workers without repeating already-succeeded checkouts).
- **Previously Delivered & Live (M14 Build 10)**:
  - Compact worker cards, unified compact Vietnamese duration notation (`0.5h`, `1.5h`, `2h10p`, `8h5p`, `8.5h`), historical auto-`Cả ngày`, floating `+` / group-action FABs, stale previous-day active protection, explicit live camera transfer, worker & equipment soft-delete/restore, default Site `Trịnh Xá`, 5-minute time pickers preserving untouched exact timestamps, and Build 9 review closures (15A/15B/15C) remain intact and live on `https://il.esma.eu.org`.

## 2. Repositories, Commits & Build Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous V2 (`2.0.0`, Build 10) implementation commit: `d51739b8ce795bac4416801fe31b84f41766f24b`
  - **V2 (`2.0.0`, Build 11) implementation commit**: `bdce4d6a8f6267a1d7d8477b4c9e18af09d4b2e2`
- **Local Xcode 26.3 v2.0.0 (Build 11) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.0.0`** / **`11`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,282,452 bytes` (`2.18 MiB`)
  - SHA-256: `24fa3a2a4fdd34628fef31fa3074fe81ae938e14f591b3231904ad929b4a3da2`
- **Telegram Delivery**:
  - **Build 11 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 91`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2282452`).
  - **Synthetic Simulator Verification Video (`sendVideo`)**: **SUCCESS** (`ok: true`, `message_id: 92`, `file_name: ILTimesheet_Build11_Simulator_Transitions.mp4`, `file_size: 6173401`, `duration: 22s`).
- **Production Backend (`https://il.esma.eu.org`)**:
  - Unmodified and healthy on Build 10 `backend/server` (schema v3 — `attendance_sessions.payload_json` already stores `approvedEquipmentOverlaps` verbatim with zero schema migration or redeployment required; live production records untouched).
- **MiniPC Infrastructure Repo (`dtadptvl/minipc`, `main`)**: Unchanged at `30ef8398f5bd4a4734336428aeb93ee09d21b519`.

## 3. Actual Test & Visual Verification Results
- `swift test` (`Packages/ILTimesheetCore`): **40/40 tests PASS across 4 suites** (`0.637s`, zero warnings — including Build 11 P1-2 full lifecycle: approved check-in overlap persisted across `LocalDatabaseStore` restart, future checkout still rejected, normal single checkout `allowEquipmentTimeOverlap: false` succeeds & returns equipment, genuinely new unapproved conflict still rejected in bulk checkout with typed `equipmentOverlapConflictWorkerIds`, selective retry completes only conflicting worker, and bulk checkout succeeds cleanly for previously approved overlap).
- `npm test` (`backend/server`, real SQLite): **8/8 integration suites PASS** (`775ms`).
- Live Swift-to-SQLite HTTP E2E (`liveSQLiteAssignmentIntegrityEndToEnd`): **PASS** (`0.461s`, `integrity: ok`, `fkViolationsCount: 0` — verifying `approvedEquipmentOverlaps` round-trips verbatim through real Fastify + SQLite `payload_json`, survives fresh-install recovery `since=0`, and allows normal checkout without re-blocking on the recovered client).
- Local iOS Simulator Live Transition Recording (`iPhone 17 Pro Max`, `iOS 26.3`, 19 overlapping synthetic workers: 18 active + 1 completed Today Morning vs 18 completed Yesterday `Cả ngày` with distinct equipment codes & Sites, zero relaunches): **PASS** — 22-second MP4 captured and inspected frame-by-frame (21 frames at 1 FPS) across Today Morning scroll → Yesterday `Cả ngày` scroll down/up → Today Morning → Evening → Today `Cả ngày` → Morning → `Đã ra ca` filter → `Tất cả` → Yesterday `Cả ngày` → Today Morning, confirming zero stale cards, zero mixed statuses, and coherent header/row updates on every transition.
- Local Xcode 26.3 Release ARM64 IPA build (`scripts/build_unsigned_ipa.sh`): **BUILD SUCCEEDED** (`CFBundleShortVersionString = 2.0.0`, `CFBundleVersion = 11`, `arm64`, unsigned).

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.0.0 (Build 11)** (`ILTimesheet-unsigned.ipa`) over the existing paired installation on iPhone 16 Pro Max (iOS 27.0) without reinstalling or re-pairing — confirming existing paired credentials and live production attendance load cleanly.
- On-device verification: navigate repeatedly between Today (`Ca sáng`) and historical dates (`24/12`, `23/12`, auto-`Cả ngày`) while scrolling up/down and switching shifts/filters to confirm zero stale cards; also test checking in a worker with an approved equipment-overlap override (`Vẫn cấp máy`) and later checking them out normally via the red Stop button and via `Ra hàng loạt`.
