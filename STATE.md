# STATE.md — Current Project State

Last updated: 2027-01-02 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M65 — IL Timesheet **v2.12.0 — Build 57: Shift-Based Attendance, Mobile UX & Monday Payroll** (`D072`) — **COMPLETED, VERIFIED ACROSS BACKEND (`31/31`), WEB CORE (`33/33` + CLEAN `tsc --noEmit && vite build`), SWIFT CORE (`101/101`), DEBUG iOS SIMULATOR (`iPhone 17 Pro Max` LIGHT & DARK SCREENSHOTS), LIVE MOBILE (`390×844` / `390×480`) + DESKTOP (`1280×800`) CHROMIUM WEB E2E + 8-DAY PDF/XLSX EXPORT INSPECTION, DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.12.0`, `schemaVersion: 4`) WITH SQLITE INTEGRITY & INTACT DEC 20–26 / DEC 27–JAN 3 PAYROLL BASELINES AND TWO INDEPENDENTLY VERIFIED PRE/POST ENCRYPTED R2 BACKUPS, AND DELIVERED AS UNSIGNED ARM64 IPA VIA TELEGRAM (`#166`)**.
- **Completed & Verified in M65 (v2.12.0 — Build 57)**:
  - **Fixed Three-Shift Attendance & Per-Site Configuration (`WorkSite.shiftConfig`, `Giờ làm việc theo ca`)**:
    - Implemented three configurable fixed shifts per Site (`morning` `07:00–11:00`, `afternoon` `13:00–17:00`, `evening` `18:00–22:00`) across Swift Core, Native iOS, Web Core, Web UI, and Backend (`sync.mjs`).
    - Settings enforces 5-minute increments, same-day ordering (`<= 23:55`), and non-overlapping ranges; changing shift config NEVER retroactively alters existing recorded sessions or scheduled checkouts (`AttendanceSession.shiftWindowStartMinute` / `shiftWindowEndMinute` snapshotted at creation; legacy `shift == nil` sessions remain unclassified and editable).
    - Shift-based `Vào ca` defaults to shift start & concrete shift end (scheduling automatic end-of-shift checkout via existing Scheduled Checkout lifecycle), enforces non-mutating shift bounds on direct individual time editing (late arrivals & early departures), and supports early manual checkout via shift-scoped `Ra ca` (`clampedSuggestedCheckoutMinute`).
    - Backend `/api/v1/sync/push` and `/api/v1/sync/pull` require the `fixed_shifts` capability (`HTTP 426 Upgrade Required` for Build ≤56 clients, preserving pairing credentials and pending offline edits).
  - **Owner-Approved Layout A Main Attendance Screen (Native iOS & Web)**:
    - Removed standalone top-bar `+ Vào ca` / `■ Ra ca (N)` buttons (`DSAttendanceTopBar` simplified to utility bar: Site pill, Sync, Settings).
    - Hero Daily Summary shows whole-day totals (`Lương ngày tạm tính · cả ngày` / `Tổng lương ngày · cả ngày`) that never change when switching shifts.
    - Directly below Hero Summary, the 3-tab shift selector (`Sáng` / `Chiều` / `Tối` with configured hours & live counts) integrates shift-scoped `[+ Vào ca]` and `[■ Ra ca (N)]`, plus a `Chưa phân ca` legacy bar with its own `[■ Ra ca (M)]` preserving pre-upgrade/historical `shift == nil` sessions without bulk reassignment.
  - **Mobile Web UX Stability & Vietnamese Date Fix**:
    - Fixed Mobile Safari English `"Jan"` date pill bleed via transparent `<input type="date">` overlays over Vietnamese text + Lucide `<Calendar>` icons (`AttendanceView.tsx`, `PayrollView.tsx`, `AttendanceModals.tsx`).
    - Search-first `Vào ca` & `Ra ca` with collapsible 1-line shift context (`Ca sáng · 7h00–11h00 · DD/MM · Đổi`, auto-collapsing on search focus), opaque full-viewport canvas shield (`mobile-fullscreen-canvas-shield`) preventing underlying-page bleed below keyboard-flush footer, compact aligned `50px` (`51px` with border) Mobile Web bottom nav, while retaining Build 56 Native Option A `Vào ca` nav (`Hủy | + Thêm người mới | Xong (N)` with zero native footer), Web footer, contextual `Thêm <name>`, and Build 55 `128 → 138 → 128` equipment fixes.
  - **Monday–Sunday Regular Payroll & One-Time 8-Day Transitional Cycle**:
    - Transitioned regular payroll cycles to **Monday–Sunday** with payday on the following **Monday** (`start + 7`; opening Payroll on Monday defaults to the preceding completed cycle).
    - Implemented the **one-time 8-day transitional cycle (`2026-12-27`–`2027-01-03`, payday Monday `2027-01-04`, `Kỳ chuyển tiếp 8 ngày`)** across payroll math, oldest-day-first payment allocations, authoritative server payment validation, prev/next cycle stepping (`2026-12-20 ↔ 2026-12-27 ↔ 2027-01-04`), and print-ready A4 landscape 7- or 8-day PDF & XLSX Cash Payment Sheets on both iOS and Web without altering daily wage formulas or universal 1,000 VND rounding.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Implementation commit (`v2.12.0 — Build 57`): `360d4dbecc33c87f6c296dbc0292c03ae8777e11`.
  - Delivered unsigned ARM64 IPA (`Telegram #166`):
    - File: `ILTimesheet-unsigned.ipa` (`CFBundleShortVersionString = 2.12.0`, `CFBundleVersion = 57`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`).
    - Size: `3,925,622` bytes (`3.7M`).
    - SHA-256: `276c2c0913b9762593cc30d51dead8e81a31c21f28b558f74a437f66dd614f4d`.
    - Binary verification: non-fat `Mach-O 64-bit executable arm64`, `code object is not signed at all`.
- **Production Audit, Deployment, Independent Pre/Post R2 Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.12.0","schemaVersion":4}` (`minipc-il-timesheet` healthy).
  - Live Web bundle verified: `assets/index-C1JR2XBQ.js` (`assets/index-BDjchbNP.css`); unauthenticated `/api/web/sync/pull` returns `401`; `/api/web/auth/session` returns `{"authenticated":false}`.
  - Production SQLite read-only audits (`integrity_check = ok`, `foreign_key_check = 0`, `schemaVersion = 4`, `0` orphan open assignments):
    - Post-deploy: `71` worker records, `559` session records (`36` active pre-upgrade sessions preserved untouched), zero existing payments in Dec 27–Jan 3.
  - Read-only payroll baselines verified via production `paymentSheet.mjs` / `payroll.mjs`:
    - **Dec 20–26 (7 days)**: Gross `13,919,000 VND`, Paid `12,915,000 VND`, Remaining `1,004,000 VND` (exact match).
    - **Dec 27–Jan 3 (8-day transitional, payday `2027-01-04`)**: Gross `37,902,000 VND`, Paid `0 VND`, Remaining `37,902,000 VND` (exact match).
  - **Pre-deploy encrypted R2 backup (independently verified)**:
    - `runId`: `20270102T034428Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T034428Z.tar.gz.enc`
    - `encryptedSha256`: `eed426c7650361cc8ee0f33c14f644ce0fdf777cfbd4b8fcf18500d78279f636`
    - `encryptedSizeBytes`: `554,448`
  - **Post-deploy encrypted R2 backup (independently verified)**:
    - `runId`: `20270102T034706Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T034706Z.tar.gz.enc`
    - `encryptedSha256`: `4ebe19fe8e3e0ac2398213b64aeb6ebfd11d2643691409689ec4bc6620db91e8`
    - `encryptedSizeBytes`: `554,448`
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.11.11/src`.

## 3. Actual Verification Results
- **Backend (`cd backend/server && npm test`)**: **31/31 PASS (`4.52s`)** — including `v2.12.0 Build 57` three-shift config validation & non-retroactivity, authoritative shift boundaries, legacy `426` guard, Monday–Sunday payroll, 8-day Dec 27–Jan 3 transitional cycle, and PDF/XLSX export.
- **Web Core & Build (`cd web && npm test && npm run build`)**: **33/33 PASS** + clean `tsc --noEmit && vite build` (`assets/index-C1JR2XBQ.js`, `assets/index-BDjchbNP.css`).
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **101/101 PASS (`7.91s`)** across 10 suites — including new `FixedShiftAndMondayPayrollTests` covering shift config validation, non-retroactivity, all 7 Section 11 wage examples, 8-day transitional cycle & XLSX Cash Payment Sheet, `128 → 138 → 128` draft equipment release, and `clampedSuggestedCheckoutMinute`.
- **Live Browser Mobile & Desktop Web E2E (`agent-browser`, Headless Chromium via CDP — NOT real iOS WebKit / NOT physical Mobile Safari; `390×844`, `390×480` simulated keyboard viewport, `1280×800` desktop)**: **`ALL_V2120_WEB_E2E_PASSED`** — verified Layout A 3-tab shift selector, whole-day Hero Summary consistency (`81.000 đ` across `Sáng`/`Chiều`/`Tối`), zero `"Jan"` date bleed, `Chưa phân ca` legacy bar, compact `51px` mobile bottom nav, search-first `Vào ca` (`16px` input above 1-line shift context), `mobile-fullscreen-canvas-shield` + `390×480` keyboard-flush footer (`footerBottom: 472`) + contextual `[+ Thêm Đỗ Minh Khôi]`, `128 → 138 → 128` equipment availability regression, Settings `Giờ làm việc theo ca`, 8-day transitional Payroll (`27/12/2026–03/01/2027`, payday `04/01/2027`, `Kỳ chuyển tiếp 8 ngày`), and visual inspection of all screenshots plus the generated 8-day A4 landscape PDF (`sample_8day_payment_sheet.pdf`, 53,447 bytes) and XLSX (`3,709` bytes).
- **Native Verification & Environment Disclosures (D023)**: Verified full Swift Core (`101/101`), Debug iOS Simulator (`iPhone 17 Pro Max`) build/install/launch with visual inspection of Layout A in both Light and Dark modes (`sim_native_layoutA_light.png`, `sim_native_layoutA_dark.png`), Release ARM64 compilation, and unsigned IPA integrity (`v2.12.0 — Build 57`). Note: iOS Simulator Mobile Safari cold launch did not finish rendering within the 3.5s E2E window, so Mobile Web verification reflects Headless Chromium viewport emulation (not real iOS WebKit). Physical iPhone 16 Pro Max (iOS 27.0) acceptance for both native IPA and real Mobile Safari keyboard/date behavior remains owner-only.

## 4. Remaining Owner-Only Actions
1. Sign and sideload `ILTimesheet-unsigned.ipa` (**`v2.12.0 — Build 57`**, Telegram `#166`) onto iPhone 16 Pro Max (iOS 27.0) and verify:
   - Layout A main attendance screen: compact top bar, whole-day Hero Summary, 3-tab `Sáng`/`Chiều`/`Tối` shift selector with integrated `+ Vào ca` & `Ra ca (N)`, and `Chưa phân ca` bar for pre-upgrade active sessions.
   - `Vào ca` Option A top nav (`Hủy` | `[+ Thêm người mới]` | `Xong (N)`), shift-default times & automatic scheduled checkout, shift bounds on late arrival/early departure, and `Giờ làm việc theo ca` in Settings.
   - Payroll tab defaults to the 8-day transitional cycle (`27/12/2026–03/01/2027`, payday `04/01/2027`) and steps cleanly to Monday–Sunday (`04/01/2027–10/01/2027`).
2. Hard-refresh `https://il.esma.eu.org` (`assets/index-C1JR2XBQ.js`) on physical iPhone Mobile Safari to verify:
   - Zero `"Jan"` English bleed on date pills, search-first `Vào ca` / `Ra ca`, opaque canvas shield with zero underlying-page bleed below the keyboard footer, and compact aligned bottom navigation.
