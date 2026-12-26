# STATE.md — Current Project State

Last updated: 2026-12-27 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M41 — IL Timesheet **v2.8.1 — Build 37** (`D048`: UI Regression & Performance Polish Across iOS & Responsive Web) — **COMPLETED, VERIFIED ACROSS SWIFT CORE (88/88) + BACKEND (24/24) + WEB (17/17) + REAL 200-WORKER iOS SIMULATOR UI BENCHMARKS & MIXED-STATE SCREENSHOTS + LIVE INTERACTIVE WEB E2E (`agent-browser`), DEPLOYED LIVE AT `https://il.esma.eu.org`, UNSIGNED ARM64 IPA DELIVERED VIA TELEGRAM (`message_id: 126`)**.
- **Completed & Verified in M41 (v2.8.1 — Build 37)**:
  - **P1 — Preserve Correct Worker State Under Attendance Filters (iOS & Web Parity)**:
    - Updated `AttendanceTabView.swift` (`buildSnapshot`) and `web/src/core/payroll.ts` (`hasActiveSession`, `hasIncompleteSession`, `partitionAttendanceRows`) + `web/src/views/AttendanceView.tsx` so filtering changes ONLY visibility, never worker state or available actions.
    - Workers with BOTH an active session and an incomplete session (e.g., `07:30–?` IL06 + `13:00–Đang làm` IL07) remain discoverable under `Thiếu giờ` in `Đang làm · cần bổ sung giờ (N)` rendered as full active cards (emerald leading bar, live blinking elapsed duration, `~` estimated cumulative wage, direct Stop checkout button, equipment info, AND inline amber `· Thiếu giờ` cue + tap-to-edit), while incomplete-only and completed+incomplete workers render in `Chưa chốt giờ` with zero duplicate cards.
    - Caught & fixed a real Web checkout blocker during interactive E2E: `assertNoWorkerOverlap` in `web/src/core/operations.ts` previously treated incomplete sessions (`endMinute: null`) as open-ended `1440` (`24:00`) intervals, blocking checkout for active+incomplete workers — aligned with Swift `SessionTextParser.findOverlap` and backend `sync.mjs`.
  - **P2 — True Lazy Virtualization Across Large iOS Lists (`DesignSystem.swift`, `AttendanceTabView.swift`, `PayrollTabView.swift`, `WorkersTabView.swift`, `ReportsTabView.swift`)**:
    - Added `DSGroupedRowPosition`, outer-perimeter-only `DSGroupedRowPerimeterShape`, and `DSGroupedLazyRow` so consecutive rows directly inside an outer `LazyVStack(alignment: .leading, spacing: 0)` fuse into pixel-identical Build 36 Things-3 grouped cards with zero double seams.
    - Replaced eager outer `VStack` and `DSGroupedCard` wrappers across Attendance, Payroll, Workers, and Reports, and replaced `WorkersTabView`'s O(W × S) per-row `preferredEquipmentIds` scan with a single-pass O(S) `buildRecentEquipmentCodeMap()`.
    - Benchmarked Build 36 (eager) vs Build 37 (lazy) directly on booted `iPhone 17 Pro Max` Simulator with 200 workers / 200 equipment / 3,010 sessions:
      - Attendance initial materialized rows: `40 → 5` (`-87.5%`), initial settle: `1,122.08 ms → 378.52 ms` (`-66.3%`), filter switch: `2,284.75 ms → 23.05 ms` (`-99.0%`, `99×` faster), search: `1,713.61 ms → 183.47 ms` (`-89.3%`), live timer tick: `50.44 ms → 1.81 ms` (`-96.4%`), editor open/dismiss: `1,193.68 ms → 418.25 ms` (`-65.0%`), max scroll frame hitch: `691.26 ms → 469.23 ms` (`-32.1%`, `71/200` rows materialized during full jump scroll).
      - Payroll (200 workers): initial materialized rows `200 → 8` (`-96.0%`), initial settle `2,360.66 ms → 577.22 ms` (`-75.5%`, `4.1×` faster).
      - Workers (200 workers: 40 working + 160 resting): initial resting rows materialized `160 → 0` (`-100%`), initial settle `2,060.76 ms → 405.80 ms` (`-80.3%`, `5.1×` faster).
  - **P2 — Restore Web Quick Attendance Actions & Click-Propagation Audit (`web/src/views/AttendanceView.tsx`)**:
    - Restored direct `+` (`Thêm phiên mới`) button on incomplete-worker cards reusing `QuickAddSessionModal` alongside completed-session durations and official subtotal footer.
    - Removed `onClick={(e) => e.stopPropagation()}` from the action container wrapping `<ChevronRight />` on completed rows (keeping `e.stopPropagation()` strictly on individual `<button>` handlers) so clicking the chevron or duration cleanly opens `DayDetailModal` while `+` stays independent. Audited all `stopPropagation` occurrences across `web/src/`.
  - **Zero Visual Drift or Business-Rule Drift**: Preserved Build 36 approved Native iOS Craft design, schema `v3`, universal `1,000 VND` rounding, `DurableSnapshotCoordinator`, checkout windows, and PDF/XLSX Cash Payment Sheets.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.8.0`, Build `36`): `3f76f23a92dc8fd5c47e3592a720221cb33ac912` (provenance `418751d5dd14457aa08ba7b41035a7f2896afe78`)
  - **Current delivered release (`v2.8.1`, Build `37`) implementation commit**: `a4d27e329027b9994e4650a1e57414cdaaa21b8e`
- **Telegram Delivery**:
  - **v2.8.1 — Build 37 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 126`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2967708`).
- **Local Xcode 26.3 v2.8.1 (Build 37) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.8.1`** / **`37`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,967,708 bytes` (`2.83 MiB`)
  - SHA-256: `46f68a3e55bb59f4ba5b7438fd06d0f2d0d34f8d3654c6a1f2d6ca4b4e146c1c`
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.8.1","schemaVersion":3}`.
  - Live Web bundle verified: `assets/index-d2WTV9hu.js`, `assets/index-BH73eBEr.css`.
  - Live post-deploy SQLite integrity & Dec 20–26 payroll parity: `integrity_check = ok`, `foreign_key_check = []`, `1` Site (`Trịnh Xá`), `29` workers, `20` equipment, `144` non-deleted sessions (`0` active), `0` payments, Dec 20–26 cycle `28` workers, `30,665` minutes, **`14,648,000 VND`** gross & net payable (100% unchanged from pre-deploy baseline).
  - Pre-deploy & post-deploy encrypted R2 backups completed via `il-timesheet-backup.service` (`Result=success`); rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.8.0/`.

## 3. Actual Verification Results
- **Swift Core (`swift test` full suite)**: **88/88 PASS in 8 suites (`5.71s`)** including new 7-state mixed-attendance + transition test (`PayrollAndParserTests.swift`) and 220w/200eq/4,025s performance benchmark.
- **Backend (`cd backend/server && npm test`)**: **24/24 PASS (`3.02s`)**.
- **Web (`cd web && npm test && npm run build`)**: **17/17 PASS (`0.24s`)** including new 7-state mixed-attendance + checkout-overlap regression test (`core.test.ts`), plus clean `tsc --noEmit && vite build`.
- **Real Interactive iOS Simulator & Web E2E Verification**:
  - **iOS Simulator (`iPhone 17 Pro Max`, iOS 26.2)**: Captured & visually verified mixed-state filter screenshots (`ios_v281_mixed_all_light.png`, `ios_v281_mixed_incomplete_light.png`, `ios_v281_mixed_incomplete_dark.png`) and pixel-identical `DSGroupedLazyRow` Payroll screenshot (`ios_v281_lazy_payroll_light.png`), plus before/after 200-worker SwiftUI UI benchmarks (`build36_eager` vs `build37_lazy`).
  - **Web (`agent-browser`, Desktop `1440 × 900` & Mobile `390 × 844`)**: Verified all 7 mixed-state workers across all 4 filters, restored `+` quick-add modal on incomplete-worker cards, direct checkout of active+incomplete worker from `Thiếu giờ` filter transitioning cleanly to `Chưa chốt giờ`, direct `<ChevronRight />` SVG click opening `DayDetailModal` on completed rows (Desktop & Mobile), and independent `+` button opening only `QuickAddSessionModal`.
- **Intentionally Skipped (`D023`)**: XCUITest suites and GitHub Actions hosted runner waits.

## 4. Remaining Owner-Only Actions
1. **Install IL Timesheet `v2.8.1` (Build `37`)** (`ILTimesheet-unsigned.ipa`, Telegram `#126`) on **iPhone 16 Pro Max (iOS 27.0)** over the existing paired app (preserving pairing credentials and local data) and refresh `https://il.esma.eu.org` on Desktop/Mobile browsers.
