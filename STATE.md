# STATE.md — Current Project State

Last updated: 2026-12-29 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M52 — IL Timesheet **v2.10.3 — Build 46: Seamless Custom Hours & Universal Time Picker Cleanup** (`D059`) — **COMPLETED, VERIFIED ACROSS SWIFT CORE (`9/9` `CheckOutRecoveryTests` + `6/6` `TimingAndWorkflowV274Tests`) + WEB (`25/25` + CLEAN BUILD) + BACKEND (`26/26`) + LIVE CHROMIUM E2E (`V2103_ALL_CASES_A_TO_E_PASS`, `0` IDLE STORAGE WRITES, H.264 INTERACTION RECORDING `v2103_seamless_custom_hours.mp4`), DEPLOYED LIVE AT `https://il.esma.eu.org` WITH PRE/POST ENCRYPTED R2 BACKUPS, AND DELIVERED VIA TELEGRAM (`#154`, RECORDING `#155`)**.
- **Completed & Verified in M52 (v2.10.3 — Build 46)**:
  - **Web Seamless One-Click Custom Hours, Automatic Preservation & Auto-Collapse (`web/src/components/AttendanceModals.tsx`)**:
    - Clicking `Giờ riêng` on a selected worker in Web `Vào ca` immediately expands ONLY that worker's editor (`expandedWorkerId: string | null`) with editable `Giờ vào riêng` & `Giờ ra riêng` controls initialized from current shared hours (or preserving existing overrides verbatim); removed the redundant `Đặt giờ riêng` step completely while retaining `Về giờ chung` as the explicit reset action.
    - Individual time changes immediately update `customStartMap` / `customEndMap` and durably autosave via the existing fingerprint-based zero-loop draft persistence without waiting for `✓ Xong` (`✓ Xong` is now purely an optional explicit collapse button).
    - Expanded worker editors automatically collapse (retaining selection, equipment, and custom hours intact without premature submission) on search query entry/change/clear, selecting/toggling another worker, opening another worker's custom hours or equipment picker, jumping to another unassigned worker, or opening `Thêm người`, while staying open during edits to the expanded worker's own time/equipment controls. Main `Xong` submits all selected workers' latest hours including any still-expanded editor.
  - **Universal Removal of `Phút lẻ` (`App/ILTimesheet/DesignSystem/DesignSystem.swift`, `web/src/components/TimePickerControl.tsx`)**:
    - Removed the `Phút lẻ` toggle/mode and manual 1-minute selection UI universally across shared native iOS (`DSTwoColumnTimePickerSheet`, `DSTimeMenuCatalog`) and Web (`TimePickerControl`) time pickers, standardizing manual selection on 5-minute increments (`00..55`).
    - Strictly preserved existing historical/draft exact-minute timestamps (e.g. `08:03`, `11:17`) verbatim when opened/collapsed without silent rounding, preserved exact-time `Hiện tại` shortcuts, preserved quick-text parsing, and preserved all checkout suggestion windows (`:00`/`:30`) and payroll/sync rules unchanged.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Local implementation build commit (`v2.10.3 — Build 46`): `a3497e07c1be35660bda43c0d8ceec62f8ca0fdb` (see latest `git log` on `main` for published commit hashes sharing identical Git trees).
  - Delivered unsigned ARM64 IPA (`Telegram #154`; live Chromium interaction recording `Telegram #155`):
    - File: `ILTimesheet-unsigned.ipa` (`CFBundleShortVersionString = 2.10.3`, `CFBundleVersion = 46`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`).
    - Size: `3,611,372` bytes (`3.4M`).
    - SHA-256: `e8e0f166cc759f7aa3af350b2ca6e49303073db2cebb158c6c8911d60bed4c21`.
    - Binary verification: non-fat `Mach-O 64-bit executable arm64`, `code object is not signed at all`.
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.10.3","schemaVersion":3}`.
  - Live Web bundle verified: `assets/index-9wd_rXVF.css`, `assets/index-CXTAF5Sg.js`; unauthenticated `/api/web/auth/session` returns `{"authenticated":false}`.
  - Pre-deploy & post-deploy DB audits 100% identical: `integrity_check = ok`, `schemaVersion = 3`, `1` active Site, `46` active workers, `35` active equipment, `284` non-deleted sessions (`25` live active sessions), `21` non-voided payments, `changeLogSeq = 1362`, `2` paired devices.
  - Pre-deploy encrypted R2 backup completed cleanly via `il-timesheet-backup.service` before deployment.
  - Post-deploy encrypted R2 backup: `hourly/il-timesheet-20261229T033945Z.tar.gz.enc` (`sha256=6dcdc7ef94087d9f0f6d30cb3338f3a770e9e23a7d27f2ce8a10ec78ef5ad814`, `305,120` bytes, `ok: true`).
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.10.2/src`.

## 3. Actual Verification Results
- **Swift Core (`cd Packages/ILTimesheetCore && swift test --filter "CheckOutRecoveryTests|TimingAndWorkflowV274Tests"`)**: **15/15 PASS** (`9/9` `CheckOutRecoveryTests` + `6/6` `TimingAndWorkflowV274Tests`).
- **Web Build & Unit Tests (`cd web && npm run build && npm test`)**: **25/25 PASS (`422.4ms`)** + clean `tsc --noEmit && vite build`.
- **Backend (`cd backend/server && npm test`)**: **26/26 PASS (`3.75s`)**.
- **Live Browser E2E (`agent-browser` Chromium against isolated Fastify + SQLite)**: **PASS (`V2103_ALL_CASES_A_TO_E_PASS`)**:
  - **Case A**: 1-click `Giờ riêng` immediately opens `18:00–22:00` pickers with zero `Đặt giờ riêng` and zero `Phút lẻ`, strict 5-minute options `[0..55]`, optional `✓ Xong` collapse retaining `18h30–21h45`, reopen preserves override, `Về giờ chung` explicitly resets.
  - **Case B**: Editing Worker A (`18h30–21h45`) without pressing `✓ Xong` and immediately searching `"Bình"` auto-collapses Worker A, durably persists `1110–1305` + `IL04` in `localStorage` with `0` premature DB writes, and restores cleanly when search clears.
  - **Case C**: Consecutive 3-worker configuration (`18h30–21h45` `IL04`, `19h00–21h30` `IL09`, `17h30–21h00` `IL13`) without ever pressing `✓ Xong`, at most 1 expanded row, changing shared hours (`16:00–20:00`) leaves all overrides intact, main `Xong (3)` commits all 3 exact rows in SQLite while Worker C is still expanded; captured in `v2103_seamless_custom_hours.mp4` (`285,718` bytes, Telegram `#155`).
  - **Case D**: `0` idle `localStorage` writes over `1.8s`; browser reload recovers draft (`8h15–11h45` + `IL04`) with `0` premature DB writes; `QuotaExceededError` during edit displays actionable storage error banner while keeping in-memory edit (`30`) intact.
  - **Case E**: Zero `Phút lẻ` controls in `Vào ca`, `Ra ca`, and `Chi tiết chấm công` session editor; `Hiện tại` retained; historical exact-minute session (`08:03–11:17`) opens with `startH=8, startM=3, endH=11, endM=17` untouched.
- **Skipped Checks (per D023)**: Heavyweight XCUITest automation suites and GitHub Actions hosted macOS runner waits were intentionally skipped in favor of focused domain/E2E verification, local Xcode 26.3 release builds, and direct physical-iPhone acceptance.

## 4. Remaining Owner-Only Actions
1. Sign and sideload `ILTimesheet-unsigned.ipa` (**`v2.10.3 — Build 46`**, delivered via Telegram `#154`) onto iPhone 16 Pro Max (iOS 27.0) and verify physical-device time pickers (5-minute wheel, zero `Phút lẻ`).
2. Refresh `https://il.esma.eu.org` in browser to load Web `v2.10.3` (`assets/index-CXTAF5Sg.js`) and verify seamless consecutive worker custom-hour entry.
