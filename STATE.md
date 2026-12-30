# STATE.md — Current Project State

Last updated: 2026-12-31 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M61 — IL Timesheet **v2.11.8 — Build 54: Scheduled Shift Integrity & Future-Start Confirmation UX** (`D068`) — **COMPLETED, VERIFIED ACROSS SWIFT CORE (`125/125`), REAL LIVE SWIFT-TO-FASTIFY/SQLITE CASE D E2E (`0.201s`), BACKEND (`30/30`), WEB (`30/30` + CLEAN `tsc && vite build` + LIVE CHROMIUM E2E AT `390×844` MOBILE), DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.11.8`, `schemaVersion: 4`) WITH ZERO-DELTA SQLITE VERIFICATION, INTACT DEC 20–26 PAYROLL BASELINE & TWO INDEPENDENTLY VERIFIED PRE/POST ENCRYPTED R2 BACKUPS, AND DELIVERED VIA TELEGRAM (`#163`)**.
- **Completed & Verified in M61 (v2.11.8 — Build 54)**:
  - **P1 — Quick Text Scheduled Checkout Preservation (`DomainModels.swift`, `AttendanceService.swift`, `web/src/core/time.ts`, `web/src/core/operations.ts`)**:
    - Serialized active scheduled sessions in Quick Text with `scheduledEndMinute` (`7h30-11h30`, never dropping to `7h30-`).
    - Upgraded order-independent Quick Text matching on both Swift Core and Web Core so unchanged saves (`0` mutations), line reorders, equivalent notations (`07:30-11:30`), and unrelated session edits (`0h-1h → 0h-1h05`) preserve the scheduled session's UUID, `scheduledEndMinute`, `scheduledCheckoutAt`, active equipment custody, Site, notes, and authorization untouched, while keeping deliberate schedule modifications (`7h30-11h30 → 7h30-12h`) and cancellations (`7h30-11h30 → 7h30-`) supported and rejecting ambiguous multi-session or count changes when an active scheduled session is present.
  - **Confirm-On-Submit Future-Start Dialog — Removed Persistent Inline Warning Cards Universally (`AttendanceSheets.swift`, `AttendanceModals.tsx`)**:
    - Deleted `DSFutureStartWarningCard` (iOS) and `FutureStartWarningCard` (Web) across all 5 entry/edit workflows on each platform (`BulkCheckIn`, `QuickAdd`, `DayDetail` Add Session, `DayDetail` Edit Session, `DayDetail` Quick Text).
    - Valid future starts no longer disable `Xong (N)` / `Lưu` while configuring attendance (ordinary missing-equipment, `end <= start`, future-date, previous-day active, and stale quick-text guards remain strictly enforced).
    - Tapping `Xong` / `Lưu` validates ordinary rules first and, when an unapproved valid same-day future start is present, displays a compact platform-native confirmation dialog (`Giờ vào lớn hơn giờ hiện tại`) with `Vẫn thêm` / `Vẫn lưu` and `Quay lại sửa giờ`, verified against an exact reviewed-intent fingerprint with synchronous double-tap guards. Confirming submits immediately in one pass (one dialog for an entire bulk batch); cancelling submits nothing, grants zero approval, and preserves all form state, draft, and scroll position.
  - **Offline Future-Shift First-Sync Verification (`ScheduledCheckoutTests.swift` Case D + `v2118_live_swift_e2e.mjs`)**:
    - Verified real Swift wire payloads (`SelfHostedSyncEngine` + `LocalDatabaseStore`) against isolated Fastify + SQLite for an entire future shift (`07:30–11:30`) created offline at `00:06`, completed locally at `11:30`, persisted/reloaded from disk, and synced for the first time after scheduled end (`12:30`) AND after midnight (`2027-01-01 08:00`), including lost-response retries, intervening server equipment custody, and legitimate overlap rejection (`conflict`), confirming zero backend/sync code changes were needed.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Implementation commit (`v2.11.8 — Build 54`): `035d5e92006fce5ff71777fb007ac8b011ff2d8e` (see `git log` on `main` for docs commit).
  - Delivered unsigned ARM64 IPA (`Telegram #163`):
    - File: `ILTimesheet-unsigned.ipa` (`CFBundleShortVersionString = 2.11.8`, `CFBundleVersion = 54`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`).
    - Size: `3,816,718` bytes (`3.6M`).
    - SHA-256: `f6b1e3e255752ffa5c28527f5375f4d70bbf7fcd8b89f5c3d791e9d9f0dd84cc`.
    - Binary verification: non-fat `Mach-O 64-bit executable arm64`, `code object is not signed at all`.
- **Production Audit, Deployment, Independent Pre/Post R2 Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.11.8","schemaVersion":4}` (`minipc-il-timesheet` healthy).
  - Live Web bundle verified: `assets/index-DYgcmSIK.js` (`assets/index-u0J15VKx.css`); unauthenticated `/api/v1/auth/me` and `/api/web/sync/pull` return `401`; `/api/web/auth/session` returns `{"authenticated":false}`.
  - Pre-deploy & post-deploy SQLite audits 100% identical (zero delta): `integrity_check = ok`, `foreign_key_check = 0`, `schemaVersion = 4`, `1` Site, `57` active workers, `40` active equipment, `395` non-deleted sessions (`0` active, `0` scheduled active), `0` open custody assignments, `21` non-voided payments, `latestSeq = 1868`.
  - Read-only Dec 20–26 payroll baseline verified via production `payroll.mjs`: `Gross = 13,919,000 VND`, `Paid = 12,915,000 VND`, `Remaining = 1,004,000 VND` (untouched).
  - **Pre-deploy encrypted R2 backup (independently verified)**:
    - `runId`: `20261230T182615Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20261230T182615Z.tar.gz.enc`
    - `encryptedSha256`: `1f8778431fc10623dc31f4de497de0aa6889891977f6c4830f5aa572f79b891d`
    - `encryptedSizeBytes`: `420,704`
  - **Post-deploy encrypted R2 backup (independently verified)**:
    - `runId`: `20261230T182723Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20261230T182723Z.tar.gz.enc`
    - `encryptedSha256`: `b6a431d55cb51e7fe7297219ed06912e95f0b741c9b40b667e4f558bca957dbc`
    - `encryptedSizeBytes`: `420,704`
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.11.7/src`.

## 3. Actual Verification Results
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **125/125 PASS** (`97/97` Swift Testing across 9 suites + `28/28` XCTest), including new `testV2118_CaseA_QuickTextPreservesScheduledCheckout` and `ScheduledCheckoutTests` (`9/9` re-verified right before release commit).
- **Live Swift-to-Fastify/SQLite Case D E2E (`v2118_live_swift_e2e.mjs`)**: **PASS (`0.201s`)** — verified brand-new offline future shifts (`07:30–11:30` created at `00:06`, completed locally at `11:30`, persisted/reloaded from disk) syncing for the very first time at `12:30` (post-end) and `2027-01-01 08:00` (post-midnight) with lost-response retries, intervening server equipment custody preserved untouched, `0` duplicates/conflicts, and legitimate `08:00–10:00` overlap rejected with `conflict`.
- **Backend (`cd backend/server && npm test`)**: **30/30 PASS (`4.25s`)**.
- **Web Unit Tests & Build (`cd web && npm test && npm run build`)**: **30/30 PASS (`355ms`)** + clean `tsc --noEmit && vite build` (`assets/index-DYgcmSIK.js`, `assets/index-u0J15VKx.css`).
- **Live Chromium Web E2E (`agent-browser`, Headless Chromium via CDP — NOT WebKit / NOT physical Mobile Safari; Mobile `390×844`)**: **PASS** — verified zero persistent inline future-start warning cards (`hasInlineWarningCard: false`), `Xong (1)` enabled immediately, compact 2-row card preserved (`87px` height, `0px` right-edge delta, `0px` horizontal overflow), concise confirmation dialog on `Xong` (`Giờ vào lớn hơn giờ hiện tại` → `Vẫn thêm` / `Quay lại sửa giờ`), `Quay lại sửa giờ` cancelling cleanly with all inputs preserved & `0` rows committed, single confirmation pass committing a mixed future + ordinary batch together, ordinary past check-in submitting with zero dialog, Quick Text displaying `"0h-1h\n7h30-11h30"` and preserving the active scheduled session (`state: 'active', scheduled_end_minute: 690, revision: 1`, open custody intact) when editing `0h-1h → 0h-0h30`, visual inspection of all 3 screenshots, and H.264 workflow recording (`v2118_future_start_dialog_workflow.mp4`).
- **Native Verification & Disclosure (D023)**: Verified Swift Core domain/sync/Quick Text/rollover logic (`125/125` + live Swift-to-Fastify Case D), Release ARM64 compilation, and unsigned IPA integrity locally; XCUITest / Simulator UI automation was skipped per permanent D023 Fast Iteration policy. Physical-device acceptance on iPhone 16 Pro Max (iOS 27.0) and real WebKit/Mobile Safari remain owner-only.

## 4. Remaining Owner-Only Actions
1. Sign and sideload `ILTimesheet-unsigned.ipa` (**`v2.11.8 — Build 54`**, Telegram `#163`) onto iPhone 16 Pro Max (iOS 27.0) and verify:
   - Selecting a future same-day shift (e.g. `07h30–11h30`) shows NO persistent inline warning card while configuring, leaves `Xong (N)` / `Lưu` enabled, and displays the native confirmation alert (`Giờ vào lớn hơn giờ hiện tại` → `Vẫn thêm` / `Quay lại sửa giờ`) only when tapping `Xong` / `Lưu`.
   - Opening `Nhập nhanh` for a worker with an active scheduled session displays `7h30-11h30` and preserves the scheduled checkout & equipment custody when saving unchanged or editing another session.
2. Hard-refresh `https://il.esma.eu.org` on Desktop & Mobile Safari (`assets/index-DYgcmSIK.js`) to confirm the confirm-on-submit dialog and Quick Text schedule preservation on real WebKit.
