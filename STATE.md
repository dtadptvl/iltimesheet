# STATE.md — Current Project State

Last updated: 2026-12-30 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M59 — IL Timesheet **v2.11.6 — Build 52: Universal Time Suggestions & Compact One-Tap Editing** (`D066`) — **COMPLETED, VERIFIED ACROSS SWIFT CORE (`107/107`), BACKEND (`29/29`), WEB (`28/28` + CLEAN `tsc && vite build` + LIVE CHROMIUM E2E AT `390×844` MOBILE & `1280×900` DESKTOP + H.264 WORKFLOW RECORDING), DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.11.6`, `schemaVersion: 4`) WITH ZERO-DELTA SQLITE VERIFICATION & PRE/POST ENCRYPTED R2 BACKUPS, AND DELIVERED VIA TELEGRAM (`#161`)**.
- **Completed & Verified in M59 (v2.11.6 — Build 52)**:
  - **Universal 15-Minute Automatic Time Suggestions (`WorkDate.swift`, `AttendanceService.swift`, `web/src/core/time.ts`, `backend/server/src/sync.mjs`)**:
    - Unified check-in and checkout automatic time suggestions under one canonical formula `min(floor((nowMinute + 4) / 15) * 15, 1440)` (`:00–:10 → :00`, `:11–:25 → :15`, `:26–:40 → :30`, `:41–:55 → :45`, `:56–:59 → next :00`), capped at `23:55` for same-day check-in start and safe checkout pickers so midnight boundaries (`23:56–23:59`) never invent `24:00` or overnight attendance.
    - Fixed owner-reported `23h28 → 23h15` issue: opening `Vào ca` at `23h28` now suggests `23h30`, while preserving explicit future-start approval (`allowFutureStartToday`), Scheduled Checkout custody retention (`17:42 → 17:45`), worker-safe recently-started fallbacks, 5-minute manual increments (`00..55`), and zero retroactive effect on historical records.
  - **Genuine Compact One-Tap Web Time Editing (`TimePickerControl.tsx`, `AttendanceModals.tsx`)**:
    - Completely deleted `DirectTimePickerModal` and eliminated every intermediate `Chọn giờ` / `Chọn giờ ra` modal/step across Web `Vào ca`, `Ra ca`, integrated `Thêm người`, `QuickAddSessionModal`, and `DayDetailModal`.
    - Compacted shared `Ngày` / `Giờ vào chung` / `Giờ ra chung` into a single hairline-divided panel (~100px vertical savings) and built pixel-aligned 2-row inline `CompactInlineTimeSelect` (`Vào` / `Ra`) for selected workers (`123px` selected-worker height, `35px` unselected height, `0px` horizontal overflow at `390×844` mobile Safari & `1280×900` desktop, 4 workers visible simultaneously on mobile) with immediate autosaved updates and `Về giờ chung` reset.
    - Preserved the owner-approved native iOS 1-tap time-picker UX unchanged.
  - **P1 — Non-Mutating Time Editing & Invalid-Interval Equipment-Picker Guards (`AttendanceSheets.swift`, `EquipmentSuggestionEngine.swift`, `AttendanceModals.tsx`, `web/src/core/equipmentSuggestions.ts`)**:
    - Removed all silent end-time mutations across both Native iOS (`BulkShiftCheckInSheet`, `CheckInNewWorkerSheet`, `AddSessionSheet`, `EditDayAttendanceSheet`, `EditSingleSessionSheet`) and Web (`BulkCheckInModal` worker rows + inline `Thêm người`) so changing start past end (e.g. `08h00–12h00` → start `13h00`) preserves `12h00` verbatim, shows inline validation, blocks submission, and never fabricates durations or clears to `Đang làm`.
    - Added `hasInvalidInterval` (`end <= start`) to `EquipmentPickerAttendanceContext` (Swift) and `resolveEquipmentPickerContext` (Web) so invalid intermediate intervals never claim live custody, never mimic Scheduled Checkout, and never authorize equipment transfer.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Implementation commit (`v2.11.6 — Build 52`): `268539f2195c8ac4ae0efd2a493316fde567c5a8` (see `git log` on `main` for published commit hashes).
  - Delivered unsigned ARM64 IPA (`Telegram #161`):
    - File: `ILTimesheet-unsigned.ipa` (`CFBundleShortVersionString = 2.11.6`, `CFBundleVersion = 52`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`).
    - Size: `3,794,175` bytes (`3.6M`).
    - SHA-256: `fbb37dc2941412386e50b06c9cb3ec4373b76fa2f2b0eead76fbfa64c48a858c`.
    - Binary verification: non-fat `Mach-O 64-bit executable arm64`, `code object is not signed at all`.
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.11.6","schemaVersion":4}` (`minipc-il-timesheet` healthy).
  - Live Web bundle verified: `assets/index-BoNo0_vB.js` (`assets/index-DgJfOex1.css`); unauthenticated `/api/web/sync/pull` and `/api/v1/sync/pull` return `401`.
  - Pre-deploy & post-deploy DB audits 100% identical (zero delta): `integrity_check = ok`, `foreign_key_check = 0`, `schemaVersion = 4`, `57` active workers, `40` active equipment, `395` non-deleted sessions (`0` active, `0` scheduled active), `0` open custody assignments, `2` active paired devices, `changeLogSeq = 1868`; Dec 20–26 totals untouched (`28` workers, `29,205` min, `13,919,000` gross, `12,915,000` paid, `1,004,000` net payable).
  - Pre-deploy encrypted R2 backup: `hourly/il-timesheet-20261230T165904Z.tar.gz.enc` (`sha256=a716f8b0378948514fafba746334300c57dbcc690d8699f85abcf43452cd9b85`, `420,704` bytes).
  - Post-deploy encrypted R2 backup: `hourly/il-timesheet-20261230T165940Z.tar.gz.enc` (`sha256=9cacb25cbb0c8df0dfbd6ef120b5da40e259a5a59646596a2d5bd547a89e6da4`, `420,704` bytes).
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.11.5/src`.

## 3. Actual Verification Results
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **107/107 PASS** (`93/93` Swift Testing across 9 suites + `14/14` XCTest including exhaustive 60-minute universal check-in + checkout windows, exact `23h28 → 23h30` reproduction + explicit future-start approval guard, midnight `23h56 → 23h55` cap, Case D `hasInvalidInterval` picker guard, and Case E `17:42 → 17:45` Scheduled Checkout lifecycle).
- **Backend (`cd backend/server && npm test`)**: **29/29 PASS (`4.84s`)** including exhaustive 60-minute universal suggestion windows, `23:28 → 23:30`, and `'2.11.6'` health assertions.
- **Web Unit Tests & Build (`cd web && npm test && npm run build`)**: **28/28 PASS (`320ms`)** + clean `tsc --noEmit && vite build` (`assets/index-BoNo0_vB.js`, `assets/index-DgJfOex1.css`).
- **Live Chromium Web E2E (`agent-browser`, Desktop `1280×900` + Mobile Safari `390×844`)**: **PASS (`Cases B, C, D, E`)** — verified zero `Giờ riêng`/`Đặt giờ riêng`/`Chọn giờ`/`Chọn giờ ra`/`Gợi ý`/`Hiện tại`/`Phút lẻ` controls; direct 1-tap editing across Worker A (`08h00–12h00`), Worker B (`09h30–Đang làm`), shared hours, inline `Thêm người`, and `Ra ca` (`23h30`); Case D P1 `08h00–12h00` → start `13h00` preserves `12h00` verbatim on both today, historical yesterday, and inline `Thêm người` while disabling submit and blocking occupied equipment transfer (`selectable: false, transferBtn: false`); independent shared-hour inheritance & durable draft reload; exact `390/390` zero horizontal overflow (`123px` selected-worker height, `35px` unselected height, `92px` mobile checkout row); visually inspected screenshots (`v2116_web_mobile_390_checkin.png`, `v2116_web_mobile_390_checkout.png`, `v2116_web_desktop_checkin.png`) and encoded H.264 interaction recording (`v2116_compact_one_tap_workflow.mp4`).
- **Native Verification & Disclosure (D023)**: Native Swift Core logic (universal `23h28 → 23h30`, future-start approval, invalid-interval picker guard) and Release ARM64 compilation/IPA packaging verified cleanly; XCUITest UI suite was intentionally skipped per D023 Fast Iteration since native time-picker UX was preserved unchanged. Final physical-device acceptance on iPhone 16 Pro Max (iOS 27.0) remains owner-only.

## 4. Remaining Owner-Only Actions
1. Sign and sideload `ILTimesheet-unsigned.ipa` (**`v2.11.6 — Build 52`**, Telegram `#161`) onto iPhone 16 Pro Max (iOS 27.0) and verify:
   - Universal 15-minute automatic time suggestion on both `Vào ca` and `Ra ca` (e.g., `:26–:40 → :30`, `:41–:55 → :45`, preserving future-start approval & Scheduled Checkout).
   - Editing start past end preserves end time verbatim with inline validation and blocks invalid submission.
2. Hard-refresh `https://il.esma.eu.org` on Desktop & Mobile Safari to test the compact one-tap 2-row inline Web time editing (`assets/index-BoNo0_vB.js`).
