# STATE.md — Current Project State

Last updated: 2026-12-26 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M37 — IL Timesheet **v2.7.4 — Build 33** (`D044`: Gemini-Led Architectural Ledger Overhaul, Native iOS Performance Optimization, Exact-Minute Picker Fix, `Vừa thêm` Repeated Worker Pinning, Two 30-Minute Checkout Windows & Effective-Date Rounding Labels) — **COMPLETED, VERIFIED ACROSS SWIFT CORE + BENCHMARK + LIVE SWIFT-TO-FASTIFY E2E + BACKEND + WEB + LIVE 20-WORKER BROWSER E2E + NATIVE iOS SIMULATOR & WEB LIGHT/DARK VISUAL INSPECTION, DEPLOYED LIVE AT `https://il.esma.eu.org` WITH EXACT DEC 20–26 PAYROLL PARITY, UNSIGNED ARM64 IPA BUILT & DELIVERED**.
- **Completed & Verified in M37 (v2.7.4 — Build 33)**:
  - **Gemini-Led Architectural Ledger Overhaul (`DESIGN.md`, `AGENTS.md`, iOS & Web)**:
    - Verified `gemini-frontend-design` (`google-gemini/demolab`, SHA `a9dbdc92e08e7ba7dfba3f5cc00b077bf662e357`) and applied it alongside `swiftui-pro` and a complementary `impeccable` audit (without updating Impeccable or enabling hooks).
    - Deployed **Mineral Stone Light** (`#F2F1EC`/`#FFFFFF`/`#E8E6DF`) and **Obsidian Instrument Dark** (`#0D0F12`/`#15181D`/`#1F242C`) with deep cobalt-marine accent (`#1E4ED8`/`#3D72DC`), verified **WCAG 2.1 AA contrast `>= 5.29:1`** across all 18 measured token pairs.
    - Upgraded Web desktop to a **single-line architectural top navigation masthead**, replaced 4-box KPI grids across Attendance, Payroll, Reports, and Workers with **unified hairline-divided summary ledger strips**, replaced overflowing filter pill clusters with **connected segmented controls**, converted all remaining uppercase headers/labels to **sentence case**, refined Login & Modal surfaces, and preserved 1,500/500 ms Casio active blinking, Reduce Motion, and all operational semantics.
  - **Exact-Minute Picker Fix (`22:54` defect — iOS & Web)**:
    - `DSTwoColumnTimePickerSheet` (`DesignSystem.swift`) and `TimePickerControl.tsx` now default strictly to 5-minute increments (`00, 05, ..., 55`) with `Phút lẻ` always OFF by default (never auto-enabled from non-5-minute clock readings). New checkout selections initialize from `safeSuggestedCheckoutMinute`; existing historical exact-minute timestamps and explicit `Hiện tại` picks are preserved verbatim without silent rounding; explicit `Phút lẻ` toggle is offered whenever exact minutes are desired or no 5-minute value fits.
  - **Repeated Worker Creation Inside `Vào ca` (`Vừa thêm` — iOS & Web)**:
    - Newly created workers inside `Vào ca` (`BulkShiftCheckInSheet` & `BulkCheckInModal`) are auto-selected and temporarily pinned newest-first in a visually distinct **`Vừa thêm (N)`** section directly below `Thêm người` with immediate equipment and `Giờ riêng` controls visible, excluded from the alphabetical directory (zero duplicates), never affecting global Vietnamese sorting or persisted metadata.
  - **Native iOS & Web Performance Optimization (200w / 200eq / 4,025s / 4,025a Release Benchmark)**:
    - Replaced per-`Date` `ISO8601DateFormatter()` allocations in `SelfHostedJSONCodec` with zero-ICU POSIX UTC `gmtime_r`/`timegm` formatting & parsing: **`save(db)` `7,447.90 ms → 209.50 ms` (35.6x faster)**, **`load(db)` `9,175.78 ms → 363.88 ms` (25.2x faster)**, **20× `createWorker + save(db)` `~149,126 ms → 4,087.84 ms` (36.5x faster)**, plus coalescing serial background disk persistence in `AppStore.persist()` (keeping `commitTransaction` strictly synchronous atomic + `flushPersistenceSync()` on backgrounding).
    - Added O(S+P+W) batch `PayrollEngine.weeklyPayrolls(...)` + single-pass `PayrollTabView` (**`928.59 ms → 16.42 ms` per render, 56.6x faster**), single-pass `AttendanceTabView` daily grouping (**`7.25 ms → 1.15 ms`, 6.3x faster**), Schwartzian `VietnameseSearch.sortWorkers` (**`16.93 ms → 7.32 ms`, 2.3x faster**), and single-pass `BulkShiftCheckInSheet` + `LazyVStack` + searchable `DSEquipmentQuickPickerSheet` (eliminating 23× `equipmentAvailability` scans and 4,000 eager inline `Menu` items).
  - **Two 30-Minute Checkout Suggestion Windows Separated from Authorization (`WorkDate.swift`, `time.ts`, `sync.mjs`)**:
    - Added `suggestedCheckoutMinute` (`:00–:25 → :00`, `:26–:55 → :30`, `:56–:59 → next :00`) and worker-safe `safeSuggestedCheckoutMinute` (never `<= startMinute`, never inventing future payable time), strictly separated from `maxAuthorizedEndMinute` (15-min manual ceiling with `HH:45 → (HH+1):00`), preserving Build 28 premature-checkout guards and manual checkout flexibility.
  - **Effective-Date Wage-Rounding Labels**:
    - Fixed hardcoded `"Làm tròn lên 5.000 đ"` in `EditDayAttendanceSheet` (`AttendanceSheets.swift`) to use `PayrollEngine.rule(for: workDate, rules: store.db.payrollRules).roundingStepVND` (`5.000 đ` `< 2026-12-20`, `1.000 đ` `>= 2026-12-20`) and updated `SettingsAndSyncSheet.newRoundingStep` default to `"1000"`.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered native iOS release (`v2.7.3`, Build `32`): `e95c65da55334ae8058cd71bf625a9a9333c6b97` (provenance `48afb23a1479e8604b87d7c816910f3632152094`) + Web hotfix `D043` (`3438e2975659f8bf5bb5c0ecb4624a9fcae06d6f`, state `62991f741de936edef25f083031ac493083b82b5`)
  - **Current delivered release (`v2.7.4`, Build `33`) implementation commit**: `70ca01b1d67b60034020f35d018573efcbe6bc62`
- **Telegram Delivery**:
  - **v2.7.4 — Build 33 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 115`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2735649`).
- **Local Xcode 26.3 v2.7.4 (Build 33) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.7.4`** / **`33`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,735,649 bytes` (`2.61 MiB`)
  - SHA-256: `132598cca45dc19fd3bc3e8b15ac7aa3380e4ecac7af39cc6b3a53e56e65047a`
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Original legacy Site UUID: `E0CD4645-529A-401D-BFDF-9CCDD06A0CF3` (`Trịnh Xá`, `isLegacyDefault: true`).
  - Pre- and post-deploy Dec 20–26 parity: **`sites: 1`, `workers: 29`, `equipment: 20`, `sessions: 144`, `activeSessions: 0`, `payments: 0`, `devices: 2`**, **`78` worker-days**, **`30,665` completed minutes**, **`14,581,000 VND`** (`integrity_check = ok`, `foreign_key_check = []` — 100% identical pre/post).
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.7.4","schemaVersion":3}`.
  - Live read-only Cash Payment Sheet export verified (`28` workers, `14,648,000 VND` cycle total with effective-date rules, PDF `33,593 bytes` `%PDF-`, XLSX `5,824 bytes` `PK`, `payments = 0`).
  - Pre-deployment encrypted R2 backup: `hourly/il-timesheet-20261226T165053Z.tar.gz.enc` (`sha256: 2b07b4ab36c7a1a21dc3b4dbb5cc6463db9c064c13bff938e053372e58b8a966`, `176,704 bytes`).
  - Post-deployment encrypted R2 backup: `hourly/il-timesheet-20261226T165212Z.tar.gz.enc` (`sha256: cbde0eb8d2dea059587753ab9c12cdfef84201a66cd83112e0d1f6aba0f9169f`, `176,704 bytes`).
  - Rollback path: pre-v2.7.4 backend + Web source preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.7.3/`.

## 3. Actual Verification Results
- **Swift Core (`swift test`)**: **22/22 PASS** across `TimingAndWorkflowV274Tests`, `PayrollAndParserTests`, `FlexiblePayrollAndPaymentSheetTests` (all 60 minutes/hour, exact `:25/:26/:55/:56` & midnight boundaries, manual checkout flexibility, fast ISO-8601 codec parity, batch `weeklyPayrolls` bit-for-bit equivalence, 20 consecutive workers) + **Live Swift-to-Fastify+SQLite E2E** (`liveE2ESwiftToFastifyTimingValidation`, PASS in `0.082s`) + Release `-O` **Performance Benchmark** (`PerformanceBenchmarkTests`, PASS).
- **Backend Integration (`cd backend/server && npm test`)**: **23/23 PASS (`3.08s`)**.
- **Web Unit Tests & Build (`cd web && npm test && npm run build`)**: **15/15 PASS (`0.30s`)** + clean `tsc --noEmit && vite build` (`assets/index-DOqkk9Mc.js`, `assets/index-gbCLN5Uy.css`).
- **Interactive Web 20-Worker & Picker E2E (`agent-browser`)**: Confirmed `Giờ ra` defaults to 12 five-minute options (`allDivBy5: true`, `Phút lẻ` `aria-pressed: false`) and 20 consecutive worker creations pin newest-first in `Vừa thêm` with immediate equipment assignment, zero duplicates (`25` checkboxes = `20` recent + `5` existing), and clean submission.
- **Visual & WCAG Inspection**: Inspected actual rendered BEFORE/AFTER screenshots on native iOS Simulator (`iPhone 17 Pro Max` Light & Dark) and Web (`1440×900` Desktop Light/Dark + `390×844` Mobile Light), verified all 18 WCAG 2.1 AA contrast pairs (`>= 5.29:1`), and resolved two layout polish items found during review.
- **Intentionally Skipped (`D023`)**: Full XCUITest suites and GitHub Actions hosted runner waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.7.4 (Build 33)** (`ILTimesheet-unsigned.ipa`) over the existing paired app on **iPhone 16 Pro Max (iOS 27.0)** (preserves pairing credentials and all local/synced data).
- Confirm smooth responsiveness when creating multiple consecutive workers inside `Vào ca`, verify the 5-minute default `Giờ ra` wheel picker and new `:00`/`:30` checkout suggestions, and proceed with Sunday, December 27, 2026 cash payroll.
