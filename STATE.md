# STATE.md — Current Project State

Last updated: 2026-12-28 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M50 — IL Timesheet **v2.10.1 — Build 44: Checkout Integrity & Attendance UX Refinement** (`D057`) — **COMPLETED, VERIFIED ACROSS SWIFT CORE (`88/88` SWIFT TESTING + `6/6` `CheckOutRecoveryTests` + ALL XCTEST SUITES) + WEB (`24/24` + CLEAN BUILD) + BACKEND (`26/26`) + `21/21` LIVE BROWSER E2E ASSERTIONS + FULL-RESOLUTION LIGHT/DARK/SCROLLED iOS & WEB SCREENSHOTS + NATIVE iOS H.264 SCROLL RECORDING, DEPLOYED LIVE AT `https://il.esma.eu.org` WITH PRE/POST ENCRYPTED R2 BACKUPS, AND DELIVERED VIA TELEGRAM (`#151`, PREVIEW VIDEO `#152`)**.
- **Completed & Verified in M50 (v2.10.1 — Build 44)**:
  - **P1 #1 — Immutable Checkout Intent & Operation Identity**:
    - Native `CheckOutSubmissionCoordinator.submitDraft` & `BulkShiftCheckOutSheet` and Web `planBulkCheckoutGroupRetry` & `BulkCheckoutModal` strictly separate replaying an existing unresolved checkout submission from intentionally creating a new checkout operation.
    - Passive clock progression (`useCurrentTime`) and reloads/restarts NEVER shift an already-submitted checkout's `targetEndMinute` or mutate its `operationId`s.
    - Explicitly changing checkout time while unresolved NEVER reuses the original `sessionOperationId`/`assignmentOperationId`: native requires explicit authoritative reconciliation (`reconciledIntentSessionIds` via `Đối chiếu lần gửi trước` / `syncNow()`) and Web requires an authoritative server refresh (`already_confirmed` vs. `reconcile_conflict` vs. `build_fresh` minting brand-new operation IDs ONLY when the session is confirmed active & untouched at `baseRevision`, `startMinute`, and `equipmentId`).
  - **P1 #2 — Preserve Original Session Context Until Revalidation**:
    - Stopped `buildCurrentDraft()` (iOS) and `buildSnapshotNow()` (Web) from overwriting preserved baseline `sessionContextBySessionId` / `retainedMetaRef` entries with newly fetched dataset state; enabled continuous live revalidation while the checkout sheet/modal stays open.
    - Extended revalidation (`CheckOutDraftStore.revalidate`, `revalidateWebCheckOutDraft`) and pre-commit submission checks to detect remote changes to `startMinute`, `equipmentId`, live `EquipmentAssignment` custody, and `revision` — blocking ONLY unreviewed changed sessions in a partial batch (requiring explicit `Đã kiểm tra — dùng dữ liệu mới` acknowledgment) while letting unaffected sessions succeed normally.
  - **P1 #3 — Never Dismiss Checkout on Draft-Storage Failure**:
    - Fixed native `BulkShiftCheckOutSheet.persistDraftIfNeeded()` to return `Bool` and guarded `Lưu nháp và thoát` (`onSaveAndExit`) so `dismiss()` executes ONLY when persistence succeeds; verified Web `BulkCheckoutModal` & `BulkCheckInModal` close only the confirmation popup on storage failure so the actionable `draftStorageError` banner is immediately visible at the top of the still-open form with all selections and custom times preserved.
  - **Attendance UX Refinements (Gemini Mineral & Marine)**:
    - **Top-Bar Attendance Actions (`DSAttendanceTopBar` on iOS; mobile sticky top bar on Web)**: Replaced the large scrolling `Chấm công` heading and removed the floating bottom dock completely; pinned compact 2-row sticky top bar (Site switcher + Sync + Settings; equal-width `44pt` `+ Vào ca` & `■ Ra ca (N)`) permanently visible while scrolling with unobstructed access to the last attendance row.
    - **Sticky Missing-Equipment Jump Bar (`BulkShiftCheckInSheet` `.safeAreaInset(edge: .top)` & Web `Modal` `stickySubheader`)**: Pinned Ochre Amber indicator (`Còn N người chưa chọn mã máy`) with circular chevron that cyclically jumps to and highlights the next unassigned selected worker, auto-clears blocking search filters without losing draft state, never mutates attendance/custody on navigation, and disappears with zero empty placeholder when count reaches `0`.
    - **Compact Active Attendance Rows**: Removed redundant `Đang làm` text from ordinary individual active session lines on iOS & Web (`🕐 13h00  ⏱ 1:06  📷 IL02`), preserving `Sắp vào`, `· Thiếu giờ`, section headers, filter chips, aggregate counts, and `1,000/500 ms` Casio colon-only blinking.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Local implementation build commit (`v2.10.1 — Build 44`): `e9faacb02e9d2fe4bdc9e11ebd1a8c3fca33722d` (see latest `git log` on `main` for published commit hash sharing identical Git tree).
  - Delivered unsigned ARM64 IPA (`Telegram #151`; native iOS scroll preview video `Telegram #152`):
    - File: `ILTimesheet-unsigned.ipa` (`CFBundleShortVersionString = 2.10.1`, `CFBundleVersion = 44`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`).
    - Size: `3,610,323` bytes (`3.4M`).
    - SHA-256: `2bfe4934ebd261204ebdbb8f9966ce5eedff0415545be2a08ce4b4f52f244abe`.
    - Binary verification: non-fat `Mach-O 64-bit executable arm64`, `code object is not signed at all`.
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.10.1","schemaVersion":3}`.
  - Live Web bundle verified: `assets/index-L5Eg2vSG.css`, `assets/index-BaIjWZsu.js`; unauthenticated `/api/web/auth/session` returns `{"authenticated":false}`.
  - Pre-deploy (14:09 VN) & post-deploy (14:13 VN) DB audits 100% identical (accounting for the owner's live afternoon check-ins since Build 43): `integrity_check = ok`, `foreign_key_check = []`, `schemaVersion = 3`, `1` active Site, `41` active workers, `35` active equipment, `25` live active sessions, `25` open locks, `21` active payments, `45,570` completed minutes (`2026-12-23`: 14 / 1,485m, `2026-12-24`: 40 / 8,115m, `2026-12-25`: 45 / 10,110m, `2026-12-26`: 44 / 9,495m, `2026-12-27`: 52 / 10,785m, `2026-12-28`: 48 total / 25 active / 23 completed / 5,580m).
  - Pre-deploy R2 backup: `hourly/il-timesheet-20261228T070913Z.tar.gz.enc` (`sha256=111579191360c1e5d625c7e8794822a8d925d8cfe62323771bd8c12e771ef516`, `273,216` bytes, `ok: true`).
  - Post-deploy R2 backup: `hourly/il-timesheet-20261228T071312Z.tar.gz.enc` (`sha256=05a7fc8888962ba0b82102b7ff9a2472b7ae5c0d0c2be19977ed71ea351e59c3`, `273,216` bytes, `ok: true`).
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.10.0/src`.

## 3. Actual Verification Results
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**:
  - **Swift Testing**: **88/88 tests across 8 suites PASS**.
  - **XCTest**: **ALL suites PASS (0 failures)**, including `CheckOutRecoveryTests` (`6/6`, adding `testV2101P1ExactIntentOperationIdentityAndRemoteContextProtection` covering immutable opId/intent, explicit changed-intent reconciliation gate, brand-new opId minting after reconciliation, remote start/equipment/revision baseline detection, partial batch blocking only changed session while unaffected session commits, explicit acknowledgment, and storage-failure rejection).
- **Web Build & Unit Tests (`cd web && npm run build && npm test`)**: **24/24 PASS (`302.9ms`)** + clean `tsc --noEmit && vite build`, including `v2.10.1 P1 Checkout Integrity`.
- **Backend (`cd backend/server && npm test`)**: **26/26 PASS (`3.66s`)**.
- **Live Browser E2E (`agent-browser` against isolated Fastify + SQLite)**: **21/21 assertions `true`** covering no redundant `Đang làm` text, mobile top bar visible while scrolled, zero floating bottom dock, sticky missing-equipment bar count (`3`) + chevron + visibility at modal bottom + cyclic jump + automatic search clear + zero mutation from navigation + auto-hide at `0` + reappear on remove, P1 #3 `QuotaExceededError` keeping `Ra ca` open with selections intact then saving/dismissing on recovery, P1 #2 remote edit detection + partial batch blocking only changed session while unaffected session commits + commit after explicit acknowledgment, and P1 #1 network-abort reload retry applying the exact original `operationId` in SQLite `applied_operations`.
- **Visual & Interaction Recordings Inspected Directly**:
  - Native iOS Simulator (`iPhone 17 Pro Max`): Light (`v2101_ios_active_light.png`), Dark (`v2101_ios_active_dark.png`), and real H.264 interaction recording (`v2101_ios_topbar_scroll.mp4`, `8.0 MB`, delivered via Telegram `#152`) proving sticky top bar (`+ Vào ca` / `■ Ra ca (4)`) stays pinned while scrolling to the last row (`Nguyễn Thị Thuần`) in both Light & Dark Mode with zero floating bottom dock and clean active rows without `Đang làm`.
  - Mobile Web (`390×844`): Light top (`v2101_web_mobile_top_light.png`), Dark scrolled (`v2101_web_mobile_scrolled_dark.png`), sticky missing-equipment bar scrolled (`v2101_web_sticky_missing_3.png`), chevron jump highlight (`v2101_web_sticky_missing_jumped.png`), and zero auto-hide (`v2101_web_sticky_missing_zero.png`).
- **Skipped Checks (per D023)**: Heavyweight XCUITest automation suites and GitHub Actions hosted macOS runner waits were intentionally skipped in favor of local Xcode 26.3 release builds and direct physical-iPhone acceptance.

## 4. Remaining Owner-Only Actions
1. Sign and sideload `ILTimesheet-unsigned.ipa` (**`v2.10.1 — Build 44`**, delivered via Telegram `#151`) onto iPhone 16 Pro Max (iOS 27.0) and confirm physical-device top-bar reachability, sticky missing-equipment chevron jump during `Vào ca`, and clean active rows.
2. Refresh `https://il.esma.eu.org` in browser to load Web `v2.10.1` (`assets/index-BaIjWZsu.js`).
