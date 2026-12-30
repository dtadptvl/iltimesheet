# STATE.md — Current Project State

Last updated: 2026-12-30 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M57 — IL Timesheet **v2.11.4 — Build 50: Equipment Picker Context Hotfix & Checkout UX** (`D064`) — **COMPLETED, VERIFIED ACROSS SWIFT CORE (`117/117`), BACKEND (`29/29`), WEB (`28/28` + CLEAN `tsc && vite build` + LIVE CHROMIUM E2E `CASES A–D`), AND LIVE `iPhone 17 Pro Max` (iOS 26.2 SIMULATOR) UI TEST (`CASES A–D`), DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.11.4`, `schemaVersion: 4`) WITH PRE/POST ENCRYPTED R2 BACKUPS, AND DELIVERED VIA TELEGRAM (`#159`)**.
- **Completed & Verified in M57 (v2.11.4 — Build 50)**:
  - **P1 — Per-Worker Effective Equipment Picker Context & Execution-Path Transfer Guards (`EquipmentSuggestionEngine.swift`, `CheckInSubmissionCoordinator.swift`, `AttendanceSheets.swift`, `web/src/core/equipmentSuggestions.ts`, `web/src/components/AttendanceModals.tsx`)**:
    - Reproduced Build 49 P1 before fixing: inside a shared-active draft (`13h00–Đang làm`), a worker with completed individual hours (`8h00–12h00`) was treated as active (`allowTransferOccupied = true`, `allowSelectingOccupied = false`), and `CheckInSubmissionCoordinator.transferEquipmentInDraft` silently converted the worker to `.active` (`endMinute = nil`) while stripping occupied `IL04` from its live holder.
    - Implemented pure effective-context resolvers (`EquipmentPickerAttendanceContext.resolve` / `.resolveForDraftWorker` in Swift Core; `resolveEquipmentPickerContext` / `resolveDraftWorkerEquipmentPickerContext` in Web Core) resolving `isToday`, `isEffectiveActive`, `isEffectiveScheduledFuture`, `requiresLiveCustody`, `allowTransferOccupied`, and `allowSelectingOccupied` from each target worker's actual effective hours (distinguishing absent override keys vs explicit `nil` active overrides, completed historical sessions, active today sessions, and same-day future scheduled checkouts).
    - Wired effective context into `BulkShiftCheckInSheet`, `CheckInNewWorkerSheet`, and Web `BulkCheckInModal` (picker flags, `missingEquipmentCount`, live-custody-only `draftSelectedByEqId`, and occupied row indicators), and enforced execution-path transfer guards inside `CheckInSubmissionCoordinator.transferEquipmentInDraft`, `BulkShiftCheckInSheet.performEquipmentTransfer`, `AddSessionSheet.performTransfer`, `EditDayAttendanceSheet.performAddSessionTransfer`, Web `BulkCheckInModal.handleConfirmTransfer`, and Web `QuickAddSessionModal.handleSave`.
  - **Bulk Checkout — Two Sorting Options (`Theo tên` / `Theo mã máy` — Native iOS & Web)**:
    - Added `CheckOutSortOption` (`Theo tên`, `Theo mã máy`) + `VietnameseSearch.sortCheckOutRows` in Swift Core and `sortCheckOutItems` + local preference helpers (`il_bulk_checkout_sort_v1` / `il_bulk_checkout_sort_option_v1`) in Web Core & iOS `BulkShiftCheckOutSheet`.
    - `Theo tên` (default) preserves established Vietnamese personal-name collation; `Theo mã máy` applies natural ascending alphanumeric ordering (`EX02 < EX09 < EX12 < IL02 < IL09 < IL10 < IL36`, `IL2 < IL10`, leading zeros preserved), deterministic worker-name + `sessionId` tie-breakers, and places sessions without equipment last.
    - Strictly display-only and isolated from checkout drafts (zero idle draft writes; preserves selections, custom checkout overrides, scheduled intent, search filters, and unresolved operations).
  - **Bulk Checkout — Top Navigation Bar `Hủy` / `Ra ca` / `Xong (N)` & Bottom Button Removal (Native iOS & Web)**:
    - Moved checkout confirmation to the top navigation bar opposite `Hủy` as `Xong` / `Xong (N)` (including hidden selected sessions) in both native `BulkShiftCheckOutSheet` and Web `BulkCheckoutModal` (via responsive 3-column header support in `Modal.tsx`).
    - Completely removed the bottom primary submission button (`Ra ca & trả máy` / `Trả máy & ra`) and footer container/spacing while adding duplicate-tap protection (`isSubmitting` / `submittingRef`) and retaining all immediate, scheduled, mixed-batch, partial-failure, cancellation (`Xác nhận hủy`), and unresolved-recovery semantics.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Implementation commit (`v2.11.4 — Build 50`): `8dc9874afd25c6a95702b5dc04854531f5a456b2` (see `git log` on `main` for published commit hashes).
  - Delivered unsigned ARM64 IPA (`Telegram #159`):
    - File: `ILTimesheet-unsigned.ipa` (`CFBundleShortVersionString = 2.11.4`, `CFBundleVersion = 50`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`).
    - Size: `3,774,240` bytes (`3.6M`).
    - SHA-256: `bc0ced5952d33c126442c6b32567c522a5884b3a28d5eea068648c123df9cb57`.
    - Binary verification: non-fat `Mach-O 64-bit executable arm64`, `code object is not signed at all`.
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.11.4","schemaVersion":4}`.
  - Live Web bundle verified: `assets/index-CjAUirum.js` (`assets/index-C7nrBeEK.css`); unauthenticated `/api/web/sync/pull` and `/api/v1/sync/pull` return `401`.
  - Pre-deploy & post-deploy DB audits 100% identical: `integrity_check = ok`, `foreign_key_check = 0`, `schemaVersion = 4`, `1` active Site (`Trịnh Xá`), `57` active workers, `40` active equipment, `395` non-deleted sessions (`29` live active sessions on `2026-12-30`, `0` scheduled active), `29` matching open custody assignments (`0` orphans/inconsistencies), `22` payments (`12,915,000 VND` active sum), `33` `scheduled_checkout_audit` rows, `2` active paired devices, `changeLogSeq = 1808` (reflecting 5 legitimate checkouts since Build 49's `1798`) — zero unintended mutations.
  - Pre-deploy encrypted R2 backup: `hourly/il-timesheet-20261230T101320Z.tar.gz.enc` (`sha256=1e2af1c222f5b14ac33a518c63028ba43df8f67de8567f101515195315606656`, `408,848` bytes).
  - Post-deploy encrypted R2 backup: `hourly/il-timesheet-20261230T101418Z.tar.gz.enc` (`sha256=f27151638294b20019562a2a714cd222360c921b56a604645d4f7e2927117ffd`, `408,848` bytes).
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.11.3/src`.

## 3. Actual Verification Results
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **117/117 PASS** (`93/93` Swift Testing across 9 suites + `24/24` XCTest including all 5 new `V2114PickerContextAndCheckoutSortTests` covering Case A reproduction/closure, mixed shared/individual overrides, scheduled future, historical date, and Case B Vietnamese/natural equipment sorting).
- **Backend (`cd backend/server && npm test`)**: **29/29 PASS (`5.86s`)**.
- **Web Unit Tests & Build (`cd web && npm test && npm run build`)**: **28/28 PASS (`357ms`)** + clean `tsc --noEmit && vite build` (`assets/index-CjAUirum.js`, `assets/index-C7nrBeEK.css`).
- **Live Chromium Web E2E (`agent-browser` against isolated Fastify + SQLite)**: **PASS (`Cases A, B, C, D`)** — verified Case A forward (shared active + Worker A `08:00–12:00` selects occupied `IL04` without transfer & preserves live custody) and inverse (shared completed + Worker B explicit active override enforces live custody & `Chuyển máy`); Case B `Theo tên` vs `Theo mã máy` natural order (`EX02, EX09, EX12, IL02, IL04, IL09, IL10, IL36, NONE`) with `0` checkout draft writes on pristine sort switch and full selection/`22h30` override preservation across search + sort switches; Case C top bar `Hủy` / `Ra ca` / `Xong (3)` with `0` bottom buttons, rapid double-click idempotency, and mixed immediate (`11h30`) + scheduled (`22h30`) SQLite verification; visually inspected 3 Web screenshots (`v2114_web_caseA_completed_override_picker.png`, `v2114_web_checkout_sorted_equipment.png`, `v2114_web_checkout_top_xong_3.png`).
- **Native iOS Simulator Interactive Verification (`iPhone 17 Pro Max`, iOS 26.2 Simulator)**:
  - `testV2113AttendanceReliabilityAndUX` **PASSED (`0` failures)** covering Cases A–D: native `Ra ca` top nav bar (`Hủy` / `Ra ca` / `Xong` → `Xong (1)` → `Xong (5)`), `0` bottom `Ra ca & trả máy` button, `Theo tên` / `Theo mã máy` sort toggling preserving selection across search, direct top `Xong (5)` confirmation without scrolling, morning→afternoon `Đang làm · 3` + `Đã hoàn tất · 2` immediate update without restart, Case A shared active + individual completed (`07:00–08:00`) allowing direct occupied `IL01` selection without `Chuyển máy`, and Build 49 direct registration time + Universal Smart Equipment Picker checks; visually inspected native screenshots (`v2114_native_checkout_sort_top_xong.png`, `v2114_native_caseA_picker_completed_override.png`).
  - **Limitation / Disclosure**: Local Xcode Simulator runtime is iOS 26.2 (not physical iPhone iOS 27.0); final physical-device acceptance on iPhone 16 Pro Max (iOS 27.0) — including confirming Build 49's original two intermittent iOS 27 UI defects on real hardware — remains owner-only.

## 4. Remaining Owner-Only Actions
1. Sign and sideload `ILTimesheet-unsigned.ipa` (**`v2.11.4 — Build 50`**, Telegram `#159`) onto iPhone 16 Pro Max (iOS 27.0) and verify:
   - Mixed shared/individual check-in equipment selection (completed individual override selecting occupied equipment without affecting live custody).
   - `Ra ca` sorting (`Theo tên` vs `Theo mã máy`) with search & selections.
   - Top navigation `Hủy` / `Ra ca` / `Xong (N)` checkout confirmation without scrolling to a bottom button (plus confirming Build 49's iOS 27 status refresh & repeated `Chọn máy` taps on physical hardware).
2. Refresh `https://il.esma.eu.org` in browser to load Web `v2.11.4` (`assets/index-CjAUirum.js`).
