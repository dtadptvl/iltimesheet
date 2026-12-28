# STATE.md — Current Project State

Last updated: 2026-12-28 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M45 — IL Timesheet **v2.9.1 — Build 41** (`D052`: Durable Draft Integrity, Cancel UX, Hero Draft Recovery & Hallmark Cobalt Palette) — **COMPLETED, VERIFIED ACROSS SWIFT CORE (96/96) + BACKEND (25/25) + WEB (19/19) + HALLMARK SLOPLINT (0 FAIL / 0 REFLEX) + LIVE FAULT-INJECTION INTERACTIVE WEB E2E (`agent-browser`) + REAL iOS SIMULATOR LIGHT/DARK RENDERS, DEPLOYED LIVE AT `https://il.esma.eu.org`, UNSIGNED ARM64 IPA (`#143`) & VERIFICATION SCREENSHOTS (`#144–#148`) DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M45 (v2.9.1 — Build 41)**:
  - **P1 — Crash-Safe Native Check-In Submission (`CheckInSubmissionCoordinator.swift`, `AttendanceService.swift`, `CheckInDraftStore.swift`, `AppStore.swift`, `AttendanceSheets.swift`)**:
    - Added 3-phase crash-safe `CheckInSubmissionCoordinator` (`submitDraft`, `transferEquipmentInDraft`, `reconcilePersistedDraft`) with deterministic `CheckInSubmissionFaultPoint` test hooks.
    - Persists planned `sessionId` / `assignmentId` / `operationId` into `CheckInDraftStore` BEFORE invoking `DurableSnapshotCoordinator.commitIfChanged` (aborting cleanly without mutating live state if pre-commit draft persistence fails).
    - Reconciles persisted drafts automatically on app launch (`AppStore.init`), foreground (`setAppActive(true)`), sync merge (`applyMerge`), and draft load/refresh — distinguishing unsubmitted, locally committed pending-outbox, confirmed synced, sync-conflict, and interrupted pre-commit states across active, completed historical, partial-success, and equipment-transfer paths with zero duplicate records.
  - **P1 — Eliminated Web Draft Autosave Render Loop (`AttendanceModals.tsx`, `AttendanceView.tsx`, `checkInDraft.ts`)**:
    - Stabilized `onDraftChanged` via ref + memoized parent callbacks (`useCallback`) and fingerprinted content (`webDraftContentFingerprint`, excluding `updatedAt`) to eliminate continuous idle `localStorage.setItem` churn (`0` idle writes measured over 1.5s; `2` writes for 2 worker selections, `0` additional writes while idle).
  - **P1 — Full Unresolved Operation Durability Across All Web Registration Paths (`checkInDraft.ts`, `AttendanceModals.tsx`, `App.tsx`, `types.ts`)**:
    - Enforced `saveWebCheckInDraft` return value checks before EVERY network push (`handleSubmit`, `handleCreateNestedWorker`, `handleSmartCreateOrRestoreEquipment`, `handleConfirmTransfer`), blocking submission without server mutation if browser storage fails.
    - Preserved `unresolvedMap` independently of worker deselection (`toggleWorker`), date change, cancel, and logout (with explicit cross-Site unresolved logout guard `countUnresolvedDraftsAcrossSites()`).
    - Added `UnresolvedDirectoryOperation` (`unresolvedDirectoryOps`) covering `worker_create`, `equipment_create`, `equipment_restore`, and `equipment_transfer`, recovering server-committed records after dropped HTTP responses & page reloads with zero duplicates and exposing 1-tap `Đối chiếu ngay` / `Thử gửi lại` in `unresolved-ops-panel`.
  - **Redesigned Check-In Cancellation Confirmation & Untouched-Form Fix (`AttendanceSheets.swift`, `DesignSystem.swift`, `AttendanceModals.tsx`)**:
    - Replaced tall narrow floating iOS `.confirmationDialog` with compact native bottom sheet `CheckInCancelConfirmSheet` (`.presentationDetents`, drag indicator, 20pt corners, concise 3-way hierarchy: `Tiếp tục nhập`, `Lưu nháp và thoát`, `Xóa bản nháp`, hiding discard when unresolved operations exist) and matching compact Web modal.
    - Fixed false-positive untouched-form dirty state (`0 đã chọn`) by ensuring `DSTimeMinuteDropdown`, `DSEndTimeDropdown`, and Web time dropdowns only mark manual edits when the value genuinely changes from the initial default; untouched `Vào ca` closes immediately on `Hủy`.
  - **Prominent Cobalt Hero Draft Recovery Card Above Daily Stats (`AttendanceTabView.swift`, `AttendanceView.tsx`)**:
    - Moved Draft Recovery to a prominent Cobalt-tinted Hero Card positioned ABOVE the daily summary card on both iOS and Web with `Tiếp tục vào ca` primary CTA, confirmation-gated `Xóa nháp` (hidden whenever unresolved operations exist), and suppressed competing duplicate empty-day `Vào ca` CTAs.
  - **Hallmark Cobalt Palette Replacing Yellow/Amber Primary (`DesignSystem.swift`, `AccentColor.colorset`, `web/src/tokens.css`, `web/src/index.css`, `web/index.html`, `DESIGN.md`)**:
    - Replaced Build 40's rejected Console yellow/amber primary with **Hallmark Cobalt (`cobalt`, Paper Light `#F7F9FC`/`#FFFFFF` + Graphite Dark `#0F141D`/`#171E2B`, Cobalt Blue `#235FD6`/`#3474F0` primary with `#FFFFFF` `DSColor.primaryInk`/`--color-primary-ink`, `Familjen Grotesk` + `IBM Plex Sans` + `JetBrains Mono`)** while keeping amber strictly for selective semantic warnings, incomplete sessions, 8h `⚡`, and static completed `H:MM` durations. Verified `sloplint` **`0 FAIL, 0 REFLEX`** and WCAG 2.1 AA contrast (`>= 5.5:1`).

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.9.0`, Build `40`): `192ce1a9f0ed777d974319e3eef41a602b043bd5` (provenance `ea0c1adb93ab4415dcb7b06b492b8e7d1278995e`)
  - **Current delivered release (`v2.9.1`, Build `41`) implementation commit**: `5ea7cac3e2a4a19980c97f590c16b9f906423fd1`
- **Telegram Delivery**:
  - **v2.9.1 — Build 41 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 143`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 3306437`).
  - **Full-Resolution Verification Screenshots (`sendDocument`)**: **SUCCESS** (`#144` iOS Paper Light, `#145` iOS Graphite Dark, `#146` Web Paper Light Hero Draft Recovery, `#147` Web Graphite Dark Hero Draft Recovery, `#148` Web Compact Cancel Confirmation).
- **Local Xcode 26.3 v2.9.1 (Build 41) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.9.1`** / **`41`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `3,306,437 bytes` (`3.15 MiB`)
  - SHA-256: `ccc38ed2371106ef2da5627c531a13d0cdf9ce619abd1d8cf8ebad947ba790e1`
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.9.1","schemaVersion":3}`.
  - Live Web bundle verified: `assets/index-Q426G02s.css`, `assets/index-DSzfywxg.js`.
  - Pre-deploy & post-deploy DB audit 100% identical: `integrity_check = ok`, `foreign_key_check = []`, `29` active equipment (`0` open locks, `0` active sessions), completed minutes (`2026-12-23`: 1,485m, `2026-12-24`: 8,115m, `2026-12-25`: 10,110m, `2026-12-26`: 9,495m, `2026-12-27`: 10,785m), `21` active payments totaling `12,915,000 VND`.
  - Pre-deploy R2 backup: `hourly/il-timesheet-20261228T034937Z.tar.gz.enc` (`sha256=48a19f554b74a5ab6943d10bea332ae7c3f5cf03d8d4378c8f7f5e6143de3b59`, `238,624` bytes).
  - Post-deploy R2 backup: `hourly/il-timesheet-20261228T035044Z.tar.gz.enc` (`sha256=b306989010ea26a49b0ac5f05ad3ebd24663ba695441f1c5c78cbe5f09aa1860`, `238,608` bytes).
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.9.0/src`.

## 3. Actual Verification Results
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **96/96 PASS** (88 Swift Testing + 4 v2.9.0 + 4 new `V291DurableDraftCrashRecoveryTests` covering all 5 deterministic crash fault points, active + completed historical attendance, partial success, equipment transfer crash, sync/outbox/conflict states, and disk-full pre-commit abort).
- **Backend (`cd backend/server && npm test`)**: **25/25 PASS (`3.49s`)**.
- **Web (`cd web && npm run build && npm test`)**: **19/19 PASS (`0.32s`)** + clean `tsc --noEmit && vite build`.
- **Hallmark `sloplint`**: **`0 FAIL, 0 REFLEX`** (`oklch(46.5% 0.19 258)` Light / `oklch(53% 0.19 258)` Dark, WCAG AA contrast `>= 5.5:1`).
- **Live Browser Fault-Injection E2E (`agent-browser` against isolated Fastify+SQLite)**:
  - `IDLE_LS_WRITES = 0` over 1.5s; `WRITES_AFTER_2_SELECTS = 2`, `WRITES_AFTER_1500MS_IDLE = 2` (zero render loop).
  - `UNTOUCHED_CANCEL_CONFIRM = false`, `MODAL_OPEN = false` on untouched `Hủy`.
  - `DROPPED_RESPONSE_WORKER_RECOVERED = true` (server committed nested worker, HTTP response dropped, auto-recovered with zero duplicates).
  - `STORAGE_FAILURE_BLOCKED_SUBMIT = true` (`SQLITE_SESSIONS_AFTER_BLOCKED_SUBMIT = 0`).
  - `UNRESOLVED_SURVIVED_DESELECT = true` (`unresolved-ops-panel` preserved after deselecting worker).
  - `STALE_BANNER_AFTER_SERVER_RECONCILE = false` after full page reload; SQLite audit: `1` worker, `1` session, `1` assignment (zero duplicates).
- **iOS Simulator (`iPhone 17 Pro Max`, iOS 26.3 — no iOS 27.0 Simulator runtime installed locally)**:
  - Verified full-resolution Hallmark Cobalt Paper Light (`after_ios_v291_cobalt_light.png`) & Graphite Dark (`after_ios_v291_cobalt_dark.png`) renders showing Cobalt CTA, clean dark-mode hierarchy, and zero yellow primary.

## 4. Remaining Owner-Only Actions (iOS 27.0 Physical-Device Acceptance)
1. **Sign and install `ILTimesheet-unsigned.ipa` (`v2.9.1 — Build 41`, Telegram `#143`)** over the existing paired app on **iPhone 16 Pro Max (iOS 27.0)** and hard-refresh `https://il.esma.eu.org`.
2. **Physical iOS 27.0 Check**:
   - Confirm Hallmark Cobalt Paper Light & Graphite Dark appearance across all tabs (no yellow primary anywhere).
   - Open `Vào ca` and immediately tap `Hủy` (untouched) → confirm instant dismissal without confirmation sheet.
   - Select workers in `Vào ca`, tap `Hủy` → confirm compact native bottom cancel sheet (`Tiếp tục nhập`, `Lưu nháp và thoát`, `Xóa bản nháp`).
   - Tap `Lưu nháp và thoát` → confirm prominent Cobalt Hero Draft Recovery Card appears ABOVE daily stats on `Chấm công`, then resume & complete check-in.
   - Test force-killing the app mid-draft and reopening to confirm durable recovery without duplicate sessions.
