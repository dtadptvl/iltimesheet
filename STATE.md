# STATE.md — Current Project State

Last updated: 2026-12-29 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M54 — IL Timesheet **v2.11.1 — Build 48: Scheduled Checkout Integrity Hotfix** (`D061`) — **COMPLETED, VERIFIED ACROSS BACKEND (`28/28`), SWIFT CORE (`112/112`: `93/93` SWIFT TESTING + `19/19` XCTEST), LIVE SWIFT-TO-FASTIFY/SQLITE E2E (`5/5` `ScheduledCheckoutTests` AGAINST REAL ISOLATED SERVER), AND WEB (`26/26` + CLEAN `tsc && vite build`), DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.11.1`, `schemaVersion: 4`) WITH PRE/POST ENCRYPTED R2 BACKUPS, AND DELIVERED VIA TELEGRAM (`#157`)**.
- **Completed & Verified in M54 (v2.11.1 — Build 48)**:
  - **P1-1 — Protect Equipment Custody Against Legacy & Stale Client Mutations (`backend/server/src/sync.mjs`, `web/src/core/operations.ts`, `SelfHostedSyncEngine.swift`)**:
    - Enforced server-authoritative parent-session custody coherence on `equipmentAssignment` pushes: rejects returning (`returnedAt != null`) or soft-deleting (`deletedAt != null`) an assignment whenever its parent `attendance_sessions` row is still live `.active` holding that equipment — closing the Build 47 gap for legacy Build ≤46 batches, stale modern batches, standalone return/delete ops, partial batches, and retries.
    - Blocked legacy Build ≤46 clients (missing `scheduled_checkout` capability) from mutating `equipmentAssignment` rows linked to scheduled active sessions, blocked mutating `sessionId` on existing assignments, reordered Web `buildDeleteSessionOps` to soft-delete `session` before `equipmentAssignment`, and deferred companion `equipmentAssignment` `businessRuleCrossRecord` rejections behind an already-conflicted parent session in native `SelfHostedSyncEngine`.
  - **P1-2 — Safe Automatic-Rollover-Only Offline Scheduled Checkout Reconciliation (`DomainModels.swift`, `AttendanceService.swift`, `SelfHostedSyncEngine.swift`, `backend/server/src/sync.mjs`)**:
    - Added durable `OfflineScheduledCheckoutAuthorization` (`authorizationId`, `workDate`, `scheduledEndMinute`, `authorizedAt`) on `PendingMutation` (backward-compatible optional field): attached on `scheduleCheckout(...)`, preserved across outbox coalescing ONLY when `reconcileDueScheduledCheckouts(...)` locally executes the matching scheduled checkout, and cleared unconditionally on cancel, early/manual checkout, edit, or delete.
    - Emitted transient `offlineScheduledCheckoutAuthorization` on `WireSessionPushRecord` (stripped before SQLite storage so schema `v4` records remain clean). Server strictly verifies `change_log` proves `system-day-rollover` was the SOLE mutation between `baseRevision` and `currentRev` (`currentRev === baseRevision + 1`), immutable fields (`workerId`, `workDate`, `startMinute`, `equipmentId`) match, and temporal authorization proof is valid; records `reconciled_offline_after_rollover` in `scheduled_checkout_audit` and converges companion `auto_scheduled_checkout` equipment assignments as `duplicate` when already released by `auto_day_rollover`, while strictly returning `conflict` for all operator-modified or unproven scenarios.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Local implementation commit (`v2.11.1 — Build 48`): `b83e84d9d09e244291e855bcd2c2a990c6096de3` (see latest `git log` on `main` for published commit hashes sharing identical Git trees).
  - Delivered unsigned ARM64 IPA (`Telegram #157`):
    - File: `ILTimesheet-unsigned.ipa` (`CFBundleShortVersionString = 2.11.1`, `CFBundleVersion = 48`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`).
    - Size: `3,705,354` bytes (`3.5M`).
    - SHA-256: `7e3d0a94bc5922386a3911b405eb4422fc38c9e3a2665ca61129aad546206937`.
    - Binary verification: non-fat `Mach-O 64-bit executable arm64`, `code object is not signed at all`.
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.11.1","schemaVersion":4}`.
  - Live Web bundle verified: `assets/index-BvXvKxGz.css`, `assets/index-BgyxOwL9.js`; unauthenticated `/api/web/auth/session` returns `{"authenticated":false}`.
  - Pre-deploy & post-deploy DB audits 100% identical: `integrity_check = ok`, `foreign_key_check = 0`, `schemaVersion = 4`, `1` active Site, `46` active workers, `35` active equipment, `284` non-deleted sessions (`0` active, `0` scheduled active), `0` open assignments, `0` inconsistent active sessions lacking open custody, `22` payments, `2` active paired devices, `changeLogSeq = 1412`, `0` `scheduled_checkout_audit` rows — zero unintended mutations.
  - Pre-deploy encrypted R2 backup: `hourly/il-timesheet-20261229T054805Z.tar.gz.enc` (`sha256=20272a4c4c11eb52cb8272b31f4e1965d5440b206f3f3ba089d8419d35a6337f`, `315,424` bytes).
  - Post-deploy encrypted R2 backup: `hourly/il-timesheet-20261229T054918Z.tar.gz.enc` (`sha256=2dd859f12b551fab5f3bd9dd8b5c2e0a40aafce1a5cc93632d487aaa5ba92f2c`, `315,424` bytes).
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.11.0/src`.

## 3. Actual Verification Results
- **Pre-Fix Reproduction (against Build 47 baseline)**:
  - `REPRO_P1_1`: Legacy Build 46 batch `[complete s1, return a1]` returned `session: conflict` while `equipmentAssignment: applied` prematurely returned `a1`.
  - `REPRO_P1_2`: Offline executed `17:00` schedule pushed after server midnight rollover returned `conflict` (`same_record_revision`), leaving `s2` stuck at `incomplete (rev 2)`.
- **Backend (`cd backend/server && npm test`)**: **28/28 PASS (`4.37s`)** — including `v2.11.1 Build 48 P1-1 & P1-2` covering Cases A (legacy batch, standalone return, soft-delete, autonomous 17:00 completion), B (stale modern batch + authorized early checkout), E (automatic rollover reconciliation, companion duplicate convergence, lost-response retry), and F (all 6 operator-modified/unproven conflict scenarios).
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **112/112 PASS (`93/93` Swift Testing across 9 suites + `19/19` XCTest)** — including `ScheduledCheckoutTests` covering authorization lifecycle, outbox coalescing/clearing, wire JSON omission/emission, and dependent assignment conflict deferral.
- **Live Swift-to-Fastify/SQLite E2E (`IL_LIVE_V2111_SERVER_URL=... swift test --filter ScheduledCheckoutTests`)**: **5/5 PASS (`0.146s`)** — exercised real production `SelfHostedSyncEngine` + `SelfHostedAPIClient` + `AttendanceService` + `LocalDatabaseStore` against real isolated Fastify + SQLite across Cases C (reconnect before 17:00 -> server executes), D (offline local execution -> reconnect same day 18:30), and E (offline schedule -> local execution -> app restart from disk -> server midnight rollover -> lost-response push + identical-opId retry -> converged `endMinute = 1020`, `270,000 VND`, stripped transient auth in SQLite, `auto_day_rollover` preserved, and `reconciled_offline_after_rollover` audit row).
- **Web Build & Unit Tests (`cd web && npm test && npm run build`)**: **26/26 PASS (`369ms`)** + clean `tsc --noEmit && vite build` (`assets/index-BgyxOwL9.js`).
- **Skipped Checks (per D023)**: Heavyweight XCUITest suites, Simulator screen recordings, and GitHub Actions hosted macOS runner waits were intentionally skipped (UI/UX unchanged from accepted Build 47; hotfix strictly scoped to backend/sync/custody integrity).

## 4. Remaining Owner-Only Actions
1. Sign and sideload `ILTimesheet-unsigned.ipa` (**`v2.11.1 — Build 48`**, delivered via Telegram `#157`) onto iPhone 16 Pro Max (iOS 27.0) and verify pairing credentials, existing local data, and sync against `https://il.esma.eu.org`.
2. Refresh `https://il.esma.eu.org` in browser to load Web `v2.11.1` (`assets/index-BgyxOwL9.js`).
