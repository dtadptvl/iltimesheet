# STATE.md — Current Project State

Last updated: 2027-01-02 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M63 — IL Timesheet **v2.11.10 — Build 55: Mobile Usability & Equipment Selection Hotfix** (`D070`) — **COMPLETED, VERIFIED ACROSS WEB (`32/32` + CLEAN `tsc --noEmit && vite build` + LIVE MOBILE CHROMIUM `390×844` E2E CASES A–E), BACKEND (`30/30`), AND SWIFT CORE (`126/126`), DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.11.10`, `schemaVersion: 4`) WITH SQLITE INTEGRITY & INTACT DEC 20–26 PAYROLL BASELINE AND TWO INDEPENDENTLY VERIFIED PRE/POST ENCRYPTED R2 BACKUPS, AND DELIVERED AS UNSIGNED ARM64 IPA VIA TELEGRAM (`#164`)**.
- **Completed & Verified in M63 (v2.11.10 — Build 55)**:
  - **P1 — Equipment Availability, Scheduled-Entry Filtering & Draft/Custody Distinction (`equipmentSuggestions.ts`, `checkInDraft.ts`, `AttendanceModals.tsx`, `SmartEquipmentPickerModal.tsx`, `EquipmentSuggestionEngine.swift`, `CheckInDraftStore.swift`, `AttendanceSheets.swift`, `DesignSystem.swift`)**:
    - Audited production SQLite (`2027-01-02` morning activity) and source code: identified that both Web (`AttendanceModals.tsx:2037`) and Native iOS (`AttendanceSheets.swift:391`) treated same-day future Scheduled Checkout entries (`endMinute > nowMin`) as non-active completed entries — leaving already-active committed workers selectable in `Vào ca` without an active warning, while both Web & Swift draft revalidation missed scheduled-checkout active-worker and occupied-equipment conflicts (`checkInDraft.ts` also passed `today` as `excludingSessionId`).
    - Added pure `buildEffectiveDraftEquipmentMap(...)` across Web Core and Swift Core so `128 → 138 → 128` draft reassignment, removal, and deselection immediately release old draft reservations while preserving authoritative committed custody (`Đang do [worker] sử dụng`), open inline `Thêm người mới` draft selections, and unresolved submitted operations (`Thao tác chưa đối chiếu của [worker]`).
    - Fixed `isSharedLiveEntry` / `isActiveEntry` and draft revalidation on both platforms, added `key={pickerTargetWorker.id}` on Web `SmartEquipmentPickerModal`, and standardized distinct Vietnamese draft vs custody labels.
  - **Universal Mobile Web Input Anti-Zoom & Keyboard Viewport Stability (`web/src/index.css`, `web/src/components/Modal.tsx`, `web/src/components/SmartEquipmentPickerModal.tsx`)**:
    - Enforced computed `font-size: max(1rem, 16px) !important` across all editable inputs, textareas, and selects under `@media (pointer: coarse), (max-width: 767px)` without disabling user pinch zoom (`width=device-width, initial-scale=1.0, viewport-fit=cover` preserved; desktop & non-input text untouched).
    - Added `touch-action: manipulation`, ref-counted `document.body.style.overflow = 'hidden'` modal scroll lock, `min-h-0 overscroll-contain` scroll body with mobile `visualViewport` max-height sync in `Modal.tsx`, removed double-nested worker-list scroll clipping, and restricted `SmartEquipmentPickerModal` search `autoFocus` to desktop fine pointers.
  - **Universal `Vào ca` Footer Arrangement — Web & Native iOS (`AttendanceModals.tsx`, `AttendanceSheets.swift`)**:
    - Full-width worker search bar on its own row; single compact footer `[+ Thêm người mới]` (left, secondary) | `[Hủy]` `[Xong (N)]` (right, primary Marine Teal CTA) on both Web and Native iOS (`.safeAreaInset(edge: .bottom)` replacing top-toolbar `Hủy`/`Xong` with zero duplicate buttons).
    - Removed redundant creation buttons beside search and inside empty search results while preserving automatic no-results name prefilling (guarded against prefilling when an already-active worker matched), Web auto-scroll into view for the inline registration panel, durable drafts, universal confirm-on-submit future-start dialogs, and `Ra ca` top-bar `Hủy` / `Ra ca` / `Xong (N)` untouched.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Implementation commit (`v2.11.10 — Build 55`): `91f686b9ec8d29db11a921d0ebd06f20e9659f25` (see `git log` on `main` for pushed commit SHAs).
  - Delivered unsigned ARM64 IPA (`Telegram #164`):
    - File: `ILTimesheet-unsigned.ipa` (`CFBundleShortVersionString = 2.11.10`, `CFBundleVersion = 55`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`).
    - Size: `3,825,527` bytes (`3.6M`).
    - SHA-256: `67fada35e65d301f442f9177f99ee38dacc17c4382a7ca6c0b4ca26867c6b1df`.
    - Binary verification: non-fat `Mach-O 64-bit executable arm64`, `code object is not signed at all`.
- **Production Audit, Deployment, Independent Pre/Post R2 Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.11.10","schemaVersion":4}` (`minipc-il-timesheet` healthy).
  - Live Web bundle verified: `assets/index-DbTXMduF.js` (`assets/index-DjNH_tE6.css`); unauthenticated `/api/v1/auth/me` and `/api/web/sync/pull` return `401`; `/api/web/auth/session` returns `{"authenticated":false}`.
  - Production SQLite read-only audits (`integrity_check = ok`, `foreign_key_check = 0`, `schemaVersion = 4`, `0` orphan open assignments):
    - Pre-deploy (`08:30 VN`): `1` Site, `68` active workers, `46` active equipment, `527` sessions (`37` active, `7` scheduled), `36` open assignments, `21` non-voided payments, `latestSeq = 2387`.
    - Post-deploy (`08:47 VN`, reflecting legitimate live morning check-ins): `1` Site, `68` active workers, `46` active equipment, `542` sessions (`37` active, `7` scheduled), `37` open assignments, `21` non-voided payments, `latestSeq = 2418`.
  - Read-only Dec 20–26 payroll baseline verified via production `payroll.mjs`: `Gross = 13,919,000 VND`, `Paid = 12,915,000 VND`, `Remaining = 1,004,000 VND` (untouched).
  - **Pre-deploy encrypted R2 backup (independently verified)**:
    - `runId`: `20270102T014702Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T014702Z.tar.gz.enc`
    - `encryptedSha256`: `82f34f35d7d2881c03e5e4089657bf3a98631014a64c5a9cbc6f3fb1476d9d27`
    - `encryptedSizeBytes`: `547,408`
  - **Post-deploy encrypted R2 backup (independently verified)**:
    - `runId`: `20270102T014744Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T014744Z.tar.gz.enc`
    - `encryptedSha256`: `e5f02ced1ecc0b0609153e38110f3870242a0d62a6ddba2185352e32ac4e39f1`
    - `encryptedSizeBytes`: `552,512`
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.11.9/src`.

## 3. Actual Verification Results
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **126/126 PASS** (`97/97` Swift Testing across 9 suites + `29/29` XCTest including new `testV21110_CasesA_and_B_EquipmentReassignmentAndCustodyPrecedence`).
- **Web Unit Tests & Build (`cd web && npm test && npm run build`)**: **32/32 PASS (`488ms`)** + clean `tsc --noEmit && vite build` (`assets/index-DbTXMduF.js`, `assets/index-DjNH_tE6.css`).
- **Backend (`cd backend/server && npm test`)**: **30/30 PASS (`4.75s`)**.
- **Live Browser Mobile Web E2E (`agent-browser`, Headless Chromium via CDP — NOT WebKit / NOT physical Mobile Safari; `390×844` Light & Dark)**: **PASS (`Cases A–E`)** — verified `16px` computed font size on all mobile inputs (login password, worker search, date, equipment search, custom code, inline worker name & ID, checkout search), viewport allows pinch zoom (`disablesZoom: false`), no forced mobile keyboard autofocus on equipment picker, `body.style.overflow === 'hidden'` & `0px` horizontal overflow, full-width search (`searchWidthRatio: 1`), single-row footer `[+ Thêm người mới] | [Hủy] [Xong (N)]` with zero truncation, 18th worker reachable above footer, exact `128 → 138 → 128` live reassignment without refresh/restart, durable draft & real SQLite commit, authoritative `Đang do ... sử dụng` custody protection, empty-search no-results message with zero redundant creation buttons + footer prefill preserving selections, `Ra ca` top-bar `Hủy`/`Xong` untouched, and visual inspection of all 3 captured screenshots (`v21110_mobile_390_light_footer_and_reassigned.png`, `v21110_mobile_390_dark_footer.png`, `v21110_mobile_390_picker_custody_distinction.png`).
- **Native Verification & Environment Disclosures (D023)**: Verified Swift Core (`126/126`), Release ARM64 compilation, and unsigned IPA integrity locally; XCUITest / Simulator UI automation was skipped per D023 Fast Iteration policy. Web browser automation ran in Headless Chromium (`390×844`), not real WebKit or physical Mobile Safari. Physical-device acceptance on iPhone 16 Pro Max (iOS 27.0) and real Mobile Safari remain owner-only.

## 4. Remaining Owner-Only Actions
1. Sign and sideload `ILTimesheet-unsigned.ipa` (**`v2.11.10 — Build 55`**, Telegram `#164`) onto iPhone 16 Pro Max (iOS 27.0) and verify:
   - `Vào ca` displays full-width worker search and the single-row bottom footer `[+ Thêm người mới]` (left) | `[Hủy]` `[Xong (N)]` (right) with no duplicate top-bar buttons and final worker reachable.
   - Reassigning an unsubmitted draft equipment code (`128 → 138 → 128`) immediately frees `128` for another worker while genuine active/scheduled custody remains protected (`Đang do ... sử dụng`).
   - `Ra ca` retains its top-bar `Hủy` / `Ra ca` / `Xong (N)` layout unchanged.
2. Hard-refresh `https://il.esma.eu.org` (`assets/index-DbTXMduF.js`) on physical iPhone Mobile Safari to verify zero automatic input-focus zoom while typing across search, equipment picker, inline registration, and login, stable keyboard appearance/dismissal, intact pinch zoom, and the new `Vào ca` footer layout.
