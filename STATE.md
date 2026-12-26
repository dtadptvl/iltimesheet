# STATE.md — Current Project State

Last updated: 2026-12-27 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M42 — IL Timesheet **v2.8.2 — Build 38** (`D049`: Layout & Density Polish Across iOS & Responsive Web) — **COMPLETED, VERIFIED ACROSS SWIFT CORE (88/88) + BACKEND (24/24) + WEB (17/17) + REAL iOS SIMULATOR SEQUENTIAL SCROLL & LAYOUT RENDERS + LIVE INTERACTIVE WEB E2E (`agent-browser`), DEPLOYED LIVE AT `https://il.esma.eu.org`, UNSIGNED ARM64 IPA (`#127`) & FULL-RESOLUTION BEFORE/AFTER SCREENSHOTS (`#128–#132`) DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M42 (v2.8.2 — Build 38)**:
  - **Completed Attendance Rows (`AttendanceTabView.swift` & `web/src/views/AttendanceView.tsx`)**:
    - Reorganized `CompletedWorkerAttendanceRow` into 3 clean areas: (1) Left — inline-composed worker name + compact identity (`1957`, masked CCCD, or `1985 · ••••••••4821` wrapping without clipping) + stacked session details (`7h–11h • 4h · IL11`); (2) Right — official daily wage paired directly with total working duration and adjacent `⚡` (`>= 8h`); (3) Far right — independent soft-cobalt `+` quick-add button (`44pt`-tall hit target), removing the redundant detail chevron while keeping the row tappable to open attendance details.
  - **Worker Directory Row Actions (`WorkersTabView.swift` & `web/src/views/WorkersView.tsx`)**:
    - Unified worker name, identity, and `Gần đây: IL82` into one coherent left block vertically centered against lightweight blue `+ Vào ca` text action (no heavy filled capsule) and borderless `···` contextual menu (no circular fill), preserving detail navigation, preselected check-in, direct checkout for active workers, and contextual edit/delete actions.
  - **Equipment Directory Density & Section Spacing (`WorkersTabView.swift` & `web/src/views/WorkersView.tsx`)**:
    - Corrected missing vertical spacing from Build 37's `LazyVStack(spacing: 0)` conversion across equipment summary, section headers, occupied cards, and adjacent unassigned/deleted sections.
    - Omitted oversized empty-state card when 0 devices are occupied (the summary strip already reports `0`).
    - Removed repetitive `Sẵn sàng` pills and inline red trash icons; upgraded available equipment to a higher-density 3-column adaptive grid on iOS (`2–4` cols on Web) with safe contextual `···` / long-press deletion while keeping occupied cards distinct with holder, check-in time, and direct Stop checkout.
  - **Compact Attendance Action Bar — Owner-Approved Option A (`DesignSystem.swift` & `web/src/views/AttendanceView.tsx`)**:
    - Replaced the oversized enclosing `.ultraThinMaterial` glass capsule with two compact, centered, equally sized independent `44pt` capsule buttons (`+ Vào ca` & opaque-backed `■ Ra ca (N)`) over a slim `52pt` gradient scrim, significantly reducing vertical footprint above the native floating tab bar while keeping zero text bleed-through and full scroll clearance for the final worker row.
  - **Status Bar & Dynamic Island Overlap Fix (`DesignSystem.swift` & all 4 main tabs)**:
    - Added `DSTopStatusBarShield` (`.dsTopStatusBarShield()`, using `.safeAreaInset(edge: .top, spacing: 0)` opaque `DSColor.canvas` cap covering `y = 0 .. safeAreaTop` + `10pt` feather dissolve) to `AttendanceTabView`, `WorkersTabView`, `PayrollTabView`, and `ReportsTabView`.
    - Verified visually on booted iOS Simulator (iOS 26.3 runtime — iOS 27 Simulator runtime unavailable locally; physical iOS 27.0 checks documented below) across sequential Top, Mid-Scroll (Light & Dark), and Final-Row Bottom positions with zero text overlap behind the clock or Dynamic Island.
  - **Build 37 Lazy Virtualization Preserved**: Confirmed on 200w / 200eq / 3,010s (`5` initial materialized attendance rows, `66/200` after scroll, `16.67 ms` p50 frame time, `3` frames >20ms, `129.37 ms` search, `3.93 ms` live tick).

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.8.1`, Build `37`): `a4d27e329027b9994e4650a1e57414cdaaa21b8e` (provenance `1939e1b346e50deef966b355ce574492f3c523b1`)
  - **Current delivered release (`v2.8.2`, Build `38`) implementation commit**: `5e3e85575ccb16cf777ba4cc1604c86b13cc8217`
- **Telegram Delivery**:
  - **v2.8.2 — Build 38 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 127`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2995170`).
  - **Full-Resolution Before/After Screenshots (`sendDocument`)**: **SUCCESS** (`#128` BEFORE overlap/dock, `#129` AFTER final-row bottom scroll Light, `#130` AFTER mid-scroll Dark, `#131` AFTER Worker Directory Light, `#132` AFTER Equipment Directory Light).
- **Local Xcode 26.3 v2.8.2 (Build 38) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.8.2`** / **`38`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,995,170 bytes` (`2.86 MiB`)
  - SHA-256: `fd05010c55c7fa35f35eccbb3eef4d6edf053296683f2f8384d215323e7b55bd`
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.8.2","schemaVersion":3}`.
  - Live Web bundle verified: `assets/index-VWL_x4K3.js`, `assets/index-BAW0UBei.css`.
  - Live post-deploy SQLite integrity & Dec 20–26 payroll parity: `integrity_check = ok`, `foreign_key_check = []`, `1` Site (`Trịnh Xá`), `29` workers, `20` equipment, `144` non-deleted sessions (`0` active), `0` payments, Dec 20–26 cycle `28` workers, `30,665` minutes, **`14,648,000 VND`** gross & net payable (100% identical pre/post deploy).
  - Pre-deploy & post-deploy encrypted R2 backups completed via `il-timesheet-backup.service` (`Result=success`); rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.8.1/`.

## 3. Actual Verification Results
- **Swift Core (`swift test` full suite)**: **88/88 PASS in 8 suites (`5.71s`)**.
- **Backend (`cd backend/server && npm test`)**: **24/24 PASS (`3.0s`)**.
- **Web (`cd web && npm test && npm run build`)**: **17/17 PASS (`0.24s`)** + clean `tsc --noEmit && vite build`.
- **Real Interactive iOS Simulator (iOS 26.3) & Web E2E Verification**:
  - **iOS Simulator (`iPhone 17 Pro Max`, iOS 26.3)**: Verified BEFORE vs AFTER sequential Top, Mid-Scroll (Light & Dark), and Final-Row Bottom renders, `Ra ca (0)` disabled opaque state, Worker Directory (Light & Dark), Equipment Directory (occupied + 0-occupied, Light & Dark), and 200-worker lazy perf (`5` initial materialized rows, `16.67 ms` p50).
  - **Web (`agent-browser`, Desktop `1440 × 900` & Mobile `390 × 844`)**: Verified 3-area completed rows (1/2/3 sessions, long name + masked CCCD, `8h` lightning, zero chevrons, independent row detail vs `+` quick-add), compact Option A mobile dock, Mobile Worker Directory (`+ Vào ca` & `···`), and Equipment Directory (summary strip, occupied card, dense grid, zero inline trash, contextual `···` → `Xóa mã máy`).
- **Intentionally Skipped (`D023`)**: XCUITest suites and GitHub Actions hosted runner waits.

## 4. Remaining Owner-Only Actions (iOS 27.0 Physical-Device Acceptance)
1. **Sign and install `ILTimesheet-unsigned.ipa` (`v2.8.2 — Build 38`, Telegram `#127`)** over the existing paired app on **iPhone 16 Pro Max (iOS 27.0)** (preserving pairing credentials and local data) and refresh `https://il.esma.eu.org`.
2. **Physical iOS 27.0 Checks (since local Simulator only has iOS 26.3 runtime)**:
   - Scroll `Chấm công`, `Nhân công`, `Bảng lương`, and `Báo cáo` smoothly in Light & Dark Mode to confirm the `DSTopStatusBarShield` keeps the iOS 27 clock & Dynamic Island completely unobstructed.
   - Scroll to the final worker row in `Chấm công` to confirm the compact `+ Vào ca` / `■ Ra ca (N)` buttons pair cleanly above iOS 27's floating tab bar without obscuring the final row or keyboard/sheets.
