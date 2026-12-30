# STATE.md — Current Project State

Last updated: 2026-12-30 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M58 — IL Timesheet **v2.11.5 — Build 51: Payroll Reconciliation & Universal Time Editing** (`D065`) — **COMPLETED, VERIFIED ACROSS FORENSIC PAYROLL AUDIT (ZERO SOFTWARE DEFECT), SWIFT CORE (`107/107`), BACKEND (`29/29`), WEB (`28/28` + CLEAN `tsc && vite build` + LIVE CHROMIUM E2E), AND LIVE `iPhone 17 Pro Max` (iOS 26.2 SIMULATOR) UI TEST, DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.11.5`, `schemaVersion: 4`) WITH PRE/POST ENCRYPTED R2 BACKUPS, AND DELIVERED VIA TELEGRAM (`#160`)**.
- **Completed & Verified in M58 (v2.11.5 — Build 51)**:
  - **P1 — Forensic Reconciliation of Dec 20–26, 2026 Payroll Discrepancy (`+40,000 VND`)**:
    - Performed read-only forensic reconciliation across live production SQLite and historical encrypted backups (`Dec 27–30, 2026`) after creating a pre-investigation encrypted R2 backup (`hourly/il-timesheet-20261230T155303Z.tar.gz.enc`).
    - Confirmed **zero software defects** across payroll math, rounding, payment allocations, and sync: the exact `+40,000 VND` delta (`13,879,000 → 13,919,000 VND`) came from a legitimate manual operator Web edit on Sunday Dec 27 (`10:50–10:51 VN`) moving 4 morning hours across days so one worker reached the 8-hour daily threshold (`30,000 VND/h` vs `25,000 VND/h`), followed 37 seconds later by the operator recording the updated cash payment.
    - Verified exact 3-way parity across Backend payroll, Payment Sheet export, and Web payroll (`Gross = 13,919,000 VND`, `Paid = 12,915,000 VND`, `Outstanding = 1,004,000 VND`, `29,205 min`, `28 workers`, `0` non-completed sessions). Preserved all production historical records untouched.
  - **Universal Direct Time Editing — Remove `Giờ riêng` / `Đặt giờ riêng` Activation Controls (`AttendanceSheets.swift`, `AttendanceModals.tsx`)**:
    - Replaced all `Giờ riêng` / `Đặt giờ riêng` activation toggles and expanded custom-hour cards in `BulkShiftCheckInSheet`, `BulkShiftCheckOutSheet` (iOS), `BulkCheckInModal`, and `BulkCheckoutModal` (Web) with directly visible, 1-tap editable start/end (`[13h00]` – `[17h00 / Đang làm]`) and checkout (`[17h15]`) pills initialized from shared hours.
    - Tapping any time pill opens the shared 5-minute time picker directly (`DSTwoColumnTimePickerSheet` via unified `.sheet(item:)` on iOS; `DirectTimePickerModal` on Web).
    - Preserved independent start/end shared-hour inheritance (editing only start keeps end inheriting shared end and vice versa; explicit `nil` active overrides remain preserved), compact `Về giờ chung` reset, continuous durable drafts, and Build 50 per-worker `EquipmentPickerAttendanceContext` updates.
  - **Universal Removal of `Giờ gợi ý` and `Hiện tại` Picker Shortcuts (`DesignSystem.swift`, `AttendanceSheets.swift`, `TimePickerControl.tsx`, `AttendanceModals.tsx`)**:
    - Removed `Gợi ý` / `Giờ gợi ý` and `Hiện tại` shortcut buttons across all shared iOS and Web time pickers while preserving 5-minute manual increments (`00..55`), `Đang làm` where applicable, historical exact-minute preservation (`08:03`, `11:17`), and quick-text entry.
  - **15-Minute Automatic Checkout Suggestions with 4-Minute Forward Tolerance (`WorkDate.swift`, `web/src/core/time.ts`, `backend/server/src/sync.mjs`)**:
    - Replaced 30-minute checkout suggestion windows with 15-minute intervals (`:00–:10 → :00`, `:11–:25 → :15`, `:26–:40 → :30`, `:41–:55 → :45`, `:56–:59 → next :00`; `min(floor((nowMinute + 4) / 15) * 15, 1440)`), preserving unchanged check-in floor-to-15-min default, worker-safe recently-started and `23h55` fallbacks, Scheduled Checkout (`17:42 → 17:45` retains active session & custody until `17:45`), and zero retroactive rerounding.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Implementation commit (`v2.11.5 — Build 51`): `cc9e8055a96dea1259b7812de79c07aeaf2eb1b8` (see `git log` on `main` for published commit hashes).
  - Delivered unsigned ARM64 IPA (`Telegram #160`):
    - File: `ILTimesheet-unsigned.ipa` (`CFBundleShortVersionString = 2.11.5`, `CFBundleVersion = 51`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`).
    - Size: `3,792,962` bytes (`3.6M`).
    - SHA-256: `826a4f28609c13abe1ee0b2b96b2a592c16ac1f3f9750e82d3ccb6a8ded84a99`.
    - Binary verification: non-fat `Mach-O 64-bit executable arm64`, `code object is not signed at all`.
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.11.5","schemaVersion":4}`.
  - Live Web bundle verified: `assets/index-DHdY3wqj.js` (`assets/index-DDAMji50.css`); unauthenticated `/api/web/sync/pull` and `/api/v1/sync/pull` return `401`.
  - Pre-deploy & post-deploy DB audits 100% identical (zero delta): `integrity_check = ok`, `foreign_key_check = 0`, `schemaVersion = 4`, `1` active Site (`Trịnh Xá`), `57` active workers, `40` active equipment, `395` non-deleted sessions (`0` active, `0` scheduled active), `0` open custody assignments, `22` payments (`21` active = `12,915,000 VND`, `1` voided), `2` active paired devices, `changeLogSeq = 1868`; Dec 20–26 totals unchanged (`28` workers, `29,205` min, `13,919,000` gross, `12,915,000` paid, `1,004,000` net payable).
  - Pre-investigation encrypted R2 backup: `hourly/il-timesheet-20261230T155303Z.tar.gz.enc` (`sha256=5a46a91c677de1bb992c8d9c75d4dd471581956ca43688db05e92c43c2e99e37`, `420,720` bytes).
  - Post-deploy encrypted R2 backup: `hourly/il-timesheet-20261230T161408Z.tar.gz.enc` (`sha256=0064d6d1c6dac2b15d8b8d9e39ed9e95a115c01cfdf3bff37b078686aa886766`, `420,720` bytes).
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.11.4/src`.

## 3. Actual Verification Results
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **107/107 PASS** (`93/93` Swift Testing across 9 suites + `14/14` XCTest including exhaustive 60-minute 15-min checkout suggestion windows, all 11 owner examples, unchanged check-in floor, midnight/recently-started fallbacks, and Case E controlled-clock `17:42 → 17:45` Scheduled Checkout lifecycle).
- **Backend (`cd backend/server && npm test`)**: **29/29 PASS (`4.30s`)** including exhaustive 60-minute 15-min suggestion verification and `'2.11.5'` health assertions.
- **Web Unit Tests & Build (`cd web && npm test && npm run build`)**: **28/28 PASS (`421ms`)** + clean `tsc --noEmit && vite build` (`assets/index-DHdY3wqj.js`, `assets/index-DDAMji50.css`).
- **Live Chromium Web E2E (`agent-browser` against isolated Fastify + SQLite)**: **PASS (`Cases B, C, D, F`)** — verified zero `Giờ riêng`/`Đặt giờ riêng`/`Gợi ý`/`Hiện tại`/`Phút lẻ` buttons across `Vào ca`, `Ra ca`, and `DirectTimePickerModal`; direct 1-tap start/end editing with independent shared-hour inheritance (Worker A `7h30–17h00`, Worker B `9h00–17h00`, explicit `Đang làm` override), Case F live `IL04` picker context switching (completed selectable vs active transfer), `Về giờ chung` reset, durable draft reload, and `Ra ca` 1-tap checkout pill (`23h30`) + `Theo mã máy` sort + top `Xong (2)`; visually inspected screenshots (`v2115_web_checkin_direct_time_pills.png`, `v2115_web_checkout_direct_time_pills.png`).
- **Native iOS Simulator Interactive Verification (`iPhone 17 Pro Max`, iOS 26.2 Simulator)**:
  - `testV2113AttendanceReliabilityAndUX` **PASSED (`0` failures)** verifying zero `Giờ riêng`/`Gợi ý`/`Hiện tại` controls, direct 1-tap individual start & end pills in `Vào ca`, `Về giờ chung` reset, Case F occupied `IL01` selection without `Chuyển máy`, morning→afternoon live status update, bulk checkout sorting + top `Xong`, and `Chi tiết chấm công` Universal Smart Equipment Picker; visually inspected native screenshot (`v2115_native_direct_time_checkin.png`).
  - **Limitation / Disclosure**: Local Xcode Simulator runtime is iOS 26.2 (not physical iPhone iOS 27.0); final physical-device acceptance on iPhone 16 Pro Max (iOS 27.0) remains owner-only.

## 4. Remaining Owner-Only Actions
1. Sign and sideload `ILTimesheet-unsigned.ipa` (**`v2.11.5 — Build 51`**, Telegram `#160`) onto iPhone 16 Pro Max (iOS 27.0) and verify:
   - Direct 1-tap individual start/end editing in `Vào ca` and checkout time editing in `Ra ca` with independent shared-hour inheritance and `Về giờ chung` reset.
   - Absence of `Giờ riêng`, `Đặt giờ riêng`, `Giờ gợi ý`, and `Hiện tại` buttons across all time pickers.
   - 15-minute automatic checkout suggestions (including 4-minute forward tolerance scheduling).
2. Refresh `https://il.esma.eu.org` in browser to load Web `v2.11.5` (`assets/index-DHdY3wqj.js`).
