# STATE.md — Current Project State

Last updated: 2026-12-26 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M30 — IL Timesheet **v2.6.2 — Build 26**: Casio-Style Blinking & Live Wage Accumulation (`D036`, Frontend-Only) — **COMPLETED, VERIFIED ACROSS SWIFT / WEB / SIMULATOR (LIGHT & DARK) / LIVE WEB, DEPLOYED TO `https://il.esma.eu.org`, PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M30 (v2.6.2 — Build 26)**:
  - **Casio-Style Sharp Binary Blinking (iOS & Web)**:
    - Replaced 24 FPS smooth cosine opacity pulsing with lightweight synchronized binary blinking (`500 ms` visible at `opacity: 1` / `500 ms` invisible at `opacity: 0`, instant transitions, zero fade/easing/scaling, zero layout shift): `CasioBlinkText` on iOS (`TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 0.5))` + `.transaction { $0.animation = nil }` in [AttendanceTabView.swift](App/ILTimesheet/Views/AttendanceTabView.swift)) and `.animate-casio-blink` (`@keyframes il-casio-blink`, `1s steps(1, end) infinite` in [index.css](web/src/index.css)) with mount-time wall-clock phase alignment (`CasioBlinkSpan` in [AttendanceView.tsx](web/src/views/AttendanceView.tsx)).
    - Blinking applies exclusively to active-session elapsed duration (green), cumulative daily duration (green), and estimated cumulative daily wage (blue), all synchronized in lockstep.
    - Kept strictly static: worker name/identity, green status dot beside worker name, start/end times, amber/gold completed durations, equipment codes, separators & labels (`Tổng`, `·`, `~`), amber 8-hour lightning icon (`⚡`), and action buttons.
    - Respects `accessibilityReduceMotion` on iOS and `prefers-reduced-motion: reduce` on Web by displaying dynamic values continuously without blinking.
  - **Presentation-Only Live Cumulative Wage Estimate (iOS & Web)**:
    - Added `PayrollEngine.liveDailyEstimate` ([PayrollEngine.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/PayrollEngine.swift)) and `computeLiveDailyEstimate` ([payroll.ts](web/src/core/payroll.ts), with `todayVN(date)` in [time.ts](web/src/core/time.ts)) reusing effective-date exact integer-minute rules (`<480m -> 25,000 VND/h`, `>=480m -> 30,000 VND/h`, upward rounding to `1,000 VND` effective `2026-12-20`, independent per Site & calendar day) and clamping invalid/future times to `0` and stale historical unclosed active sessions to `1440 - startMinute`.
    - Multi-session active workers show `Tổng` (static) + blinking green cumulative duration + static `⚡` (at `>= 8h`) + static `· ~` + blinking blue estimated wage (e.g. `Tổng 6h15p · ~157.000 đ`); single active session workers suppress duplicate duration while still displaying static `~` + blinking blue estimate (and `⚡` at `>= 8h`).
    - Updates every minute on the local timer; 500 ms blink ticks never recalculate wages, write to local storage/SQLite, or trigger network sync. Strictly presentation-only: official daily/weekly payroll, payments, cash payment sheets, and reports remain untouched; checking out immediately stops blinking, removes `~`, and returns to static official blue wage.
    - Zero backend, SQLite schema, or sync protocol changes (preserving all Build 25 payment-integrity safeguards).

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.6.1`, Build `25`): `90a8b9fed8fa53d55b8fef7401ceb4af52b1dcd6` (provenance `a7eb4cdc65d0930ec5f6b9e29f0a91a927ced345`)
  - **Current delivered release (`v2.6.2`, Build `26`) implementation commit**: `6a658da9b608cf305091c9ec21be26a17870288c`
- **Local Xcode 26.3 v2.6.2 (Build 26) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.6.2`** / **`26`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,478,260 bytes` (`2.36 MiB`)
  - SHA-256: `8143f02f867b40a054f0f11208999e2bff7e8592c312c666ebcfc8071ae36f9f`
- **Telegram Delivery**:
  - **v2.6.2 — Build 26 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 108`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2478260`).
- **Production Deployment (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Frontend-only Web bundle update (`backend/server/public/` only; Docker reused cached `COPY src ./src` layer; backend `2.6.1` & SQLite schema `v3` completely untouched).
  - Live URL verified: `https://il.esma.eu.org` serves `assets/index-BfY792fD.js` (`v2.6.2 Web`) & `assets/index-DSyqyQyj.css` (`il-casio-blink`, `steps(1, end)`); `GET /health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.6.1","schemaVersion":3}`.
  - Rollback path: pre-v2.6.2 static Web bundle preserved on MiniPC at `/home/home/il-timesheet-rollback-web-v2.6.1/`.
- **Passcode Rotation Procedure (No Rebuild Required)**:
  - Run on MiniPC: `printf '%s' '<new_passcode>' | docker exec -i minipc-il-timesheet node src/cli.mjs hash-passcode > /srv/minipc/il-timesheet/secrets/web_passcode.hash && chmod 600 /srv/minipc/il-timesheet/secrets/web_passcode.hash`.

## 3. Actual Verification Results
- **Swift Core Focused Test (`swift test --package-path Packages/ILTimesheetCore --filter liveCumulativeWageEstimateAndOfficialPayrollSeparation`)**: **PASS (`0.006s`)** — verified all 7 acceptance examples (`4h=100k`, `6h15p=157k`, `7h30p=188k`, `7h59p=200k`, `8h=240k`, `8h01p=241k`, `9h=270k`), invalid/future/historical clamping, and unchanged official completed-only payroll (`100,000 VND`).
- **Web Unit Tests & Production Build (`cd web && npm test && npm run build`)**: **8/8 PASS** + clean `tsc --noEmit && vite build` (`index-BfY792fD.js` `109.87 kB` gzip, `index-DSyqyQyj.css` `8.19 kB` gzip).
- **iOS Simulator Visual Multi-Frame Verification (`iPhone 17 Pro Max`)**:
  - **Light Mode**: Byte-identical ON frames (`d53c4f4f16`) and byte-identical OFF frames (`145fc60ece`) — verified synchronized binary Casio blink on active session duration (`2h26p`, `3h11p`, `3h41p`), cumulative total (`6h26p`, `10h11p`), and blue estimated wage (`161.000 đ`, `306.000 đ`) with zero layout shift while `Tổng`, `·`, `~`, amber `⚡`, completed amber/gold durations (`4h`, `7h`), camera codes, status dots, and header official payroll (`375.000 đ`) remained 100% static.
  - **Dark Mode**: `binaryUniformity = 1.000` (`0` or `10,114` changed pixels across 6 frames; byte-identical ON frames `664b570b6d`), crisp contrast, zero layout shift.
  - **Zero Persistence Side Effects**: `il_timesheet_db.json` `mtime` unchanged (`1798260737` before & after).
- **Web Desktop & Mobile Visual Verification**:
  - Desktop OFF frame & Mobile ON frame confirmed zero-layout-shift synchronized binary blinking (`opacity` strictly `0` or `1`, zero intermediate fade values), single-session duplicate-duration suppression with `~` estimate visible, and static official header total (`388.000 đ`).
- **Intentionally Skipped (`D023`)**: Backend/sync integration tests (backend/DB/sync untouched), full XCUITest suites, and GitHub Actions hosted runner waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.6.2 (Build 26)** (`ILTimesheet-unsigned.ipa`) directly over the existing paired app on **iPhone 16 Pro Max (iOS 27.0)** (preserves pairing credentials and all local/synced data) and confirm:
  1. Active session elapsed duration, cumulative daily duration, and `~` estimated cumulative wage blink in lockstep with sharp 500 ms Casio LCD on/off cadence and zero layout shift in both Light and Dark Mode (and remain static if iOS Reduce Motion is enabled).
  2. Single active session workers show `~` estimated wage without duplicating duration, and checking out immediately stops blinking, removes `~`, and displays the static official blue wage matching Payroll & Cash Payment Sheets.
