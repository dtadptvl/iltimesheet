# STATE.md — Current Project State

Last updated: 2027-01-02 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M67 — IL Timesheet **v2.12.2 — Build 59: Equipment Picker & Fixed-Shift Integrity Hotfix** (`D074`) — **COMPLETED, VERIFIED ACROSS BACKEND (`33/33`), WEB CORE (`34/34` + CLEAN `tsc --noEmit && vite build`), SWIFT CORE (`105/105`), REAL SWIFT `SelfHostedSyncEngine` → ISOLATED FASTIFY/SQLITE LIVE CASES A–E (`0.307s`), 46-MACHINE MOBILE WEB EQUIPMENT PICKER E2E (`390×844` DARK/LIGHT, `390×480` KEYBOARD, `1280×800` DESKTOP — ALL SCREENSHOTS INSPECTED), DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.12.2`, `schemaVersion: 4`) WITH UNTOUCHED JAN 2 MORNING CLASSIFICATIONS (`37/37`), ZERO FINANCIAL DELTA & TWO INDEPENDENTLY VERIFIED PRE/POST ENCRYPTED R2 BACKUPS, AND DELIVERED AS UNSIGNED ARM64 IPA VIA TELEGRAM (`#168`)**.
- **Completed & Verified in M67 (v2.12.2 — Build 59)**:
  - **Mobile Web Full-Height Equipment Picker & Checkout List (`SmartEquipmentPickerModal.tsx`, `AttendanceModals.tsx`)**:
    - Removed obsolete nested `max-h-56 overflow-y-auto` (`224px`) and `max-h-48 overflow-y-auto` (`192px`) caps from `SmartEquipmentPickerModal.tsx` and moved search into `Modal.stickySubheader` (`65px` pinned top), expanding immediately visible available rows on `390×844` from `6` to `16` across `730px` of unified single-scroll height (zero nested scroll traps, zero horizontal overflow, final 46th machine `IL47` + draft-reserved `IL01` + occupied `IL99` reachable and selectable, centered `sm:max-h-[92dvh]` desktop modal intact).
    - Removed the equivalent obsolete `max-h-64 overflow-y-auto` (`256px`) nested scroll cap from full-screen Mobile Web `BulkCheckoutModal` (`AttendanceModals.tsx`).
  - **P1 — Authoritative Fixed-Shift Validation Bypass Closure (`backend/server/src/sync.mjs`, `app.mjs`)**:
    - Closed all 4 Build 58 bypass paths: client-supplied `source: 'xlsx_import'`, client-supplied historical `createdAt < '2027-01-02T03:45:00Z'`, brand-new unclassified `incomplete` session creation, and `shift: null` stripping on classified-without-bounds sessions (protecting the 37 authorized Jan 2 morning sessions).
    - Preserved server-internal `trustedImport: true` for legitimate administrative imports; unverified pre-upgrade offline operations without shift return explicit Vietnamese reconciliation conflicts rather than being silently accepted or deleted.
  - **P1 — Immutable Shift Context When Site Config Changes (`sync.mjs`, `AttendanceModals.tsx`, `AttendanceSheets.swift`)**:
    - Added server-side `wasHistoricalSiteShiftWindow(db, siteId, shiftKey, startMin, endMin)` verifying client shift-window snapshots against authoritative `work_sites` / `change_log` history.
    - Under expanded shift windows (`07:00–11:00 → 07:00–12:00`), valid offline sessions recorded under a verified prior window are accepted while preserving their exact original `420..660` snapshot (never silently replaced with `420..720`). Under narrowed shift windows (`07:00–11:00 → 08:00–10:00`) or forged/unverified windows, the server rejects with an explicit Vietnamese reconciliation conflict while keeping existing committed sessions untouched.
    - Enforced required non-destructive operator review on unsubmitted check-in drafts when Site shift config changes on both Web and Native iOS (`Giữ giờ đã nhập & xác nhận` preserves manually entered hours; `Đặt lại giờ mặc định` resets to new defaults), and unified all `buildCheckInIntentFingerprint` / `bulkSubmissionIntentFingerprint` calls to include `selectedShift` and `draftShiftWindow`.
  - **Live Swift-to-Fastify Offline Lifecycle Cases A–E (`FixedShiftAndMondayPayrollTests.swift`)**:
    - Executed and passed `v2122LiveSwiftToFastifyOfflineCasesAToE` (`0.307s`) covering Case A (first sync after local scheduled completion + disk reload), Case B (first sync after midnight next day), Case C (expanded snapshot preservation & narrowed conflict rejection), Case D (lost HTTP response after server commit + disk reload + exact `operationId` replay), and Case E (intervening server custody conflict preserving active holder).

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Delivered unsigned ARM64 IPA (`Telegram #168`):
    - File: `ILTimesheet-unsigned.ipa` (`CFBundleShortVersionString = 2.12.2`, `CFBundleVersion = 59`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`).
    - Size: `3,965,457` bytes (`3.8M`).
    - SHA-256: `3a86ddc7f39c00f63e292746fb593de6b8944066093c39204d1488a1018f9af2`.
    - Binary verification: non-fat `Mach-O 64-bit executable arm64`, `code object is not signed at all`.
- **Production Audit, Deployment, Independent Pre/Post R2 Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.12.2","schemaVersion":4}` (`minipc-il-timesheet` healthy).
  - Live Web bundle verified: `assets/index-Dh7I-nK7.js` (`assets/index-7b9w1Y6L.css`); unauthenticated `/api/v1/sync/pull` returns `HTTP 401`; `/api/web/auth/session` returns `{"authenticated":false}`.
  - Production SQLite post-deploy audit (`integrity_check = ok`, `foreign_key_check = 0`, `orphanOpen = 0`, `activeCount = 0`, `openCustody = 0`, `latestSeq = 2612`):
    - Jan 2, 2027 morning sessions: **`37` `morning` `completed` (`withBounds = 0`)** — NOT rerun, NOT altered.
  - Exact financial parity verified pre- & post-deploy (`0 VND` delta):
    - **Dec 20–26 (7 days)**: Gross `13,919,000 VND`, Paid `12,915,000 VND`, Remaining `1,004,000 VND`.
    - **Dec 27–Jan 3 (8-day transitional, payday `2027-01-04`)**: Gross `41,645,000 VND`, Paid `0 VND`, Remaining `41,645,000 VND`.
  - **Pre-deploy encrypted R2 backup #1 (independently verified)**:
    - `runId`: `20270102T062641Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T062641Z.tar.gz.enc`
    - `encryptedSha256`: `d68bf139d420b15bbf252eb162a233460f6caee9fb48d54a8846b0d0615fba90`
    - `encryptedSizeBytes`: `580,736`
  - **Post-deploy encrypted R2 backup #2 (independently verified)**:
    - `runId`: `20270102T062724Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T062724Z.tar.gz.enc`
    - `encryptedSha256`: `bb52ad6fc6892c46b36aa52a7e9974c151dfe77951dd76ac74632c9bc88783c5`
    - `encryptedSizeBytes`: `580,720`
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.12.1/src`.

## 3. Actual Verification Results
- **Backend (`cd backend/server && npm test`)**: **33/33 PASS (`4.29s`)** — including Test #33 (`v2.12.2 Build 59`: all 4 validation bypass rejections, trustedImport administrative support, Jan 2 shift-strip protection, expanded immutable snapshot preservation, forged window rejection, narrowed conflict rejection).
- **Web Core & Build (`cd web && npm test && npm run build`)**: **34/34 PASS (`395ms`)** + clean `tsc --noEmit && vite build` (`assets/index-Dh7I-nK7.js`, `assets/index-7b9w1Y6L.css`).
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **105/105 PASS (`6.51s`)** across 10 suites + **REAL Swift `SelfHostedSyncEngine` → isolated Fastify/SQLite live Cases A–E PASS (`0.307s`)**.
- **Live Browser 46-Machine Equipment Picker E2E (`agent-browser`, Headless Chromium via CDP — NOT real iOS WebKit / NOT physical Mobile Safari; `390×844` Dark & Light, `390×480` simulated keyboard, `1280×800` Desktop)**: **`ALL_V2122_PICKER_E2E_PASSED`** — verified `6` visible rows before (`224px` cap) vs `16` visible rows after (`730px` unified scroll container, `listMaxHeight: none`), sticky search pinned at `65px`, scrolling to bottom exposing final 46th available machine `IL47` + draft-reserved `IL01` + occupied `IL99`, selecting `IL47` back into `Vào ca`, Light Mode & `390×480` search filtering, and centered `1280×800` desktop modal. Note: `ffmpeg` is not installed on this host, so sequential before/after and step-by-step scroll screenshots (`scroll_01_top.png` → `scroll_04_selected_il47.png`) were captured and visually inspected instead of an `.mp4`/`.webm` video recording. Physical iPhone 16 Pro Max (iOS 27.0) acceptance for both native IPA and real Mobile Safari remains owner-only.

## 4. Remaining Owner-Only Actions
1. Sign and sideload `ILTimesheet-unsigned.ipa` (**`v2.12.2 — Build 59`**, Telegram `#168`) onto iPhone 16 Pro Max (iOS 27.0) and confirm normal pairing, sync, and fixed-shift workflows.
2. Hard-refresh `https://il.esma.eu.org` (`assets/index-Dh7I-nK7.js`) on physical iPhone Mobile Safari, open `Vào ca` → `Chọn máy`, and verify full-height scrolling through all 46+ available machines with pinned search and selecting a machine near the bottom.
