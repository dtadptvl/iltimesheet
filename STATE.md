# STATE.md — Current Project State

Last updated: 2026-12-28 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M49 — IL Timesheet **v2.10.0 — Build 43: Durable Checkout Recovery & Gemini-Led UI/UX Overhaul** (`D056`) — **COMPLETED, VERIFIED ACROSS SWIFT CORE (`88/88` SWIFT TESTING + ALL XCTEST SUITES INCLUDING `5/5` `CheckOutRecoveryTests`) + WEB (`23/23` + CLEAN BUILD) + BACKEND (`26/26`) + LIVE ISOLATED FASTIFY+SQLITE BROWSER E2E + FULL-RESOLUTION LIGHT/DARK/MOBILE WEB & NATIVE iOS SIMULATOR VISUAL INSPECTIONS, DEPLOYED LIVE AT `https://il.esma.eu.org` WITH PRE/POST ENCRYPTED R2 BACKUPS, AND DELIVERED VIA TELEGRAM (`#150`)**.
- **Completed & Verified in M49 (v2.10.0 — Build 43)**:
  - **Gemini Frontend Design Unrestricted Overhaul (`Gemini Mineral & Marine`)**:
    - Applied the official `gemini-frontend-design` skill (`google-gemini/demolab`, SHA `a9dbdc92e08e7ba7dfba3f5cc00b077bf662e357`) across native iOS (`DSColor`, `DSRadius`, `AccentColor`) and responsive Web (`web/src/tokens.css`, `web/src/index.css`, `web/index.html`, `DESIGN.md`, `AGENTS.md`).
    - Replaced Hallmark Cobalt with WCAG 2.1 AA verified (`5.05:1–17.84:1`) **Architectural Limestone Light** (`#F4F5F2`/`#FFFFFF`/`#EAECE7`) & **Deep Marine Obsidian Dark** (`#0B1214`/`#121C20`/`#070D0F`) palettes, **Deep Marine Teal** primary (`#0E6275`+`#FFFFFF` Light / `#2BB3C9`+`#061518` Dark), Botanical Emerald live status, Ochre Amber durations/8h/warnings, Terracotta Crimson checkout/destructive, and strict 2-font Vietnamese pairing (`Plus Jakarta Sans` + `Be Vietnam Pro` on Web; SF Pro Rounded + SF Pro Text on iOS).
    - Visually inspected full-resolution Light/Dark/Mobile Web and native iOS Simulator screenshots and fixed hero summary stacking/wrapping (`1 đang làm` / `1 đã xong`, `whitespace-nowrap` on currency) and `TimePickerControl` Vietnamese wall-clock labels (`Gợi ý 12h45`, `Hiện tại 12h57`).
  - **P1 — Durable Checkout Drafts & Crash-Safe Submission (Native iOS & Web)**:
    - Native Core & iOS: Added `CheckOutDraftStore` (`Drafts/checkout_draft_<siteId>.json`), `CheckOutSubmissionCoordinator` (pre-commit draft persistence gate, planned `sessionOperationId`/`assignmentOperationId`, deterministic fault injection, partial-success commit, post-commit cleanup failure safety returning `committedSnapshot`, and `reconcilePersistedDraft`), wired into `AppStore` and `BulkShiftCheckOutSheet`.
    - Web: Added `web/src/core/checkoutDraft.ts` (`il_checkout_draft_v2_<operatorScopeId>_<siteId>` + AES-256-GCM logout/expiry vault `il_web_unresolved_checkout_v1_<operatorScopeId>_<siteId>`, zero-loop fingerprinting, session-ID-keyed revalidation, logout & `401` expiry vaulting, post-login multi-Site reconciliation), wired into `App.tsx` and `BulkCheckoutModal`.
    - Strictly keyed by `sessionId` (never closing a worker's newer active session), independent from `Vào ca` drafts, preserving shared/custom times & original `operationId`s across crashes/reloads/network interruptions, handling no-overnight previous-day rollover without fabricating hours, and emitting `0` idle storage writes.
  - **Cancellation Confirmation (`Xác nhận hủy`) & Unified Dual-Workflow Recovery Dock**:
    - Unified 3-way meaningful-change cancellation confirmation (`Tiếp tục nhập`, `Lưu nháp và thoát`, **`Xác nhận hủy`**) on both `Vào ca` and `Ra ca` across iOS & Web (replacing `Xóa bản nháp` / `Xác nhận xóa`), clarifying committed attendance and directory records are never undone and hiding discard when unresolved submissions exist.
    - Built a Unified Operational Recovery Dock above daily stats on `Chấm công` (iOS & Web) displaying `Vào ca` only, `Ra ca` only, or BOTH simultaneously with independent resume & discard actions.
  - **Compact Expanded Worker Registration on Web (`Thêm người` & Selected Worker Details)**:
    - Replaced bulky worker-registration layout inside Web `BulkCheckInModal` with a compact inline expandable panel + Checkmark (`✓`) confirm-and-collapse action (and per-selected-worker Checkmark collapse into compact summary rows) that validates and durably creates the worker without submitting the check-in workflow.
  - **Wall-Clock Time vs. Elapsed Duration Visual Grammar**:
    - Standardized presentation across iOS & Web: **Clock icon** (`clock` / `Clock`) + Vietnamese `HhMM` (`7h30`, `11h45`, `12h00`, `7h30–12h00`) for wall-clock times vs. **Stopwatch/Timer icon** (`stopwatch` / `Timer`) + `H:MM` (`0:35`, `4:00`, `4:30`, `182:35`) for elapsed durations, preserving `1,000 ms ON / 500 ms OFF` Casio colon-only blinking, continuous digits & `~wage`, Reduce Motion compliance, stored minutes, quick-text syntax, payroll math, and PDF/XLSX cash payment sheets untouched.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Implementation commit (`v2.10.0 — Build 43`): `bc91403a89f3fcd6495a8441adc3926ee03726d7`.
  - Release metadata / `STATE.md` commit: see latest `git log` on `main`.
  - Delivered unsigned ARM64 IPA (`Telegram #150`):
    - File: `ILTimesheet-unsigned.ipa` (`CFBundleShortVersionString = 2.10.0`, `CFBundleVersion = 43`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`).
    - Size: `3,523,275` bytes (`3.4M`).
    - SHA-256: `c3a44559ca96467527369be90a46deaa0d1e328226448201ef68483d8e761b4e`.
    - Binary verification: non-fat `Mach-O 64-bit executable arm64`, `code object is not signed at all`.
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.10.0","schemaVersion":3}`.
  - Live Web bundle verified: `assets/index-D8f-7sjM.css`, `assets/index-eukDopOY.js`; unauthenticated `/api/web/auth/session` returns `{"authenticated":false}`.
  - Pre-deploy (12:59 VN) & post-deploy (13:00 VN) DB audits 100% identical: `integrity_check = ok`, `foreign_key_check = []`, `schemaVersion = 3`, `1` active Site, `39` active workers, `33` active equipment, `0` active sessions, `0` open locks, `21` active payments, `45,570` total completed minutes (`2026-12-23`: 14 / 1,485m, `2026-12-24`: 40 / 8,115m, `2026-12-25`: 45 / 10,110m, `2026-12-26`: 44 / 9,495m, `2026-12-27`: 52 / 10,785m, `2026-12-28`: 23 / 5,580m).
  - Pre-deploy encrypted R2 backup completed (`12:59 VN`) + post-deploy encrypted R2 backup: `hourly/il-timesheet-20261228T060029Z.tar.gz.enc` (`sha256=0ce0102dade2d54406d054f38779ca0d3004f3f91628d1f4021b75fb26157b11`, `260,416` bytes, `ok: true`).
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.9.4/src`.

## 3. Actual Verification Results
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**:
  - **Swift Testing**: **88/88 tests in 8 suites PASS**.
  - **XCTest**: **ALL suites PASS (0 failures)**, including `CheckOutRecoveryTests` (`5/5`: pre-commit & post-commit crash fault injection, exact `operationId` preservation in outbox, post-commit draft cleanup failure preserving `committedSnapshot`, independent coexistence of check-in & checkout drafts, session-ID protection against closing a worker's newer active session, previous-day rollover & discard preserving unresolved submissions, and wall-clock vs. elapsed duration formatting), `V290WorkflowAndReliabilityTests` (`4/4`), `V291DurableDraftCrashRecoveryTests`, and `V292DraftRecoveryReliabilityTests`.
- **Web Build & Unit Tests (`cd web && npm run build && npm test`)**: **23/23 PASS (`311.65ms`)** + clean `tsc --noEmit && vite build`, including `v2.10.0 Durable Checkout Recovery & Wall-Clock vs Elapsed Duration Formatting`.
- **Backend (`cd backend/server && npm test`)**: **26/26 PASS (`3.68s`)**.
- **Live Browser E2E (`agent-browser` against isolated Fastify + SQLite)**:
  - Verified compact inline worker registration (`inlinePanelCollapsed = true`, `checkInModalStillOpen = true`, `workerCreatedInSQLite = true`, `sessionsUnchangedNotSubmitted = true`), selected worker row Checkmark collapse (`true`), `Xác nhận hủy` wording on both `Vào ca` & `Ra ca`, `0` idle checkout `localStorage` writes, dual Recovery Dock before & after full page reload, and checkout network-fail retry applying exact original `operationId` (`7C1AD400-519A-4575-B8D5-9E7F38E93353`) in SQLite while clearing checkout draft and keeping check-in draft intact.
- **Visual Inspections (Full-Resolution Screenshots Inspected Directly)**:
  - Native iOS Simulator (`iPhone 17 Pro Max` Light & Dark): verified **Gemini Mineral & Marine** rendering, backward-compatible Build 41 draft recovery dock, Clock (`8h00`) vs. Stopwatch (`0:00`) iconography, and transparent-surround floating buttons above the native tab bar.
  - Responsive Web (Desktop Light, Desktop Dark, Mobile `390×844`, Compact Inline Worker Registration, Checkout 3-Way Cancel Confirmation): verified Light Limestone & Dark Marine Obsidian contrast, live Casio colon-only blinking frame (`5 26` / `5:24`), dual Recovery Dock, and compact registration panel.
- **Skipped Checks (per D023)**: Heavyweight XCUITest automation suites and GitHub Actions hosted macOS runner waits were intentionally skipped in favor of local Xcode 26.3 release builds and direct physical-iPhone acceptance by the owner.

## 4. Remaining Owner-Only Actions
1. Sign and sideload `ILTimesheet-unsigned.ipa` (**`v2.10.0 — Build 43`**, delivered via Telegram `#150`) onto iPhone 16 Pro Max (iOS 27.0) and verify physical-device rendering and workflows (Light/Dark appearance, dual `Vào ca` + `Ra ca` recovery dock, `Xác nhận hủy`, and Clock vs. Stopwatch presentation).
2. Refresh `https://il.esma.eu.org` in browser to load Web `v2.10.0` (`assets/index-eukDopOY.js`).
