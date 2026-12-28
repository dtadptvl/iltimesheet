# STATE.md — Current Project State

Last updated: 2026-12-28 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M51 — IL Timesheet **v2.10.2 — Build 45: Checkout Integrity Hotfix** (`D058`) — **COMPLETED, VERIFIED ACROSS SWIFT CORE (`107/107`: `88/88` SWIFT TESTING + `19/19` XCTEST INCLUDING `9/9` `CheckOutRecoveryTests` CASES A–D) + WEB (`25/25` + CLEAN BUILD) + BACKEND (`26/26`) + LIVE CHROMIUM E2E (`LIVE_WEB_E2E_CASE_A_PASS`), DEPLOYED LIVE AT `https://il.esma.eu.org` WITH PRE/POST ENCRYPTED R2 BACKUPS, AND DELIVERED VIA TELEGRAM (`#153`)**.
- **Completed & Verified in M51 (v2.10.2 — Build 45)**:
  - **P1 #1 — Exact Reviewed-Context Remote-Change Acknowledgment (Native iOS & Web)**:
    - Completely eliminated permanent session-ID bypass sets (`acknowledgedContextSessionIds` on iOS; `acknowledgedContextIds` on Web).
    - Extended `CheckOutDraftSessionContext` and `WebCheckOutSessionContext` with backward-compatible optional `assignmentId` and `assignmentBaseRevision` (`decodeIfPresent` for Build 43/44 draft compatibility) and unified exact-context capture & validation (`CheckOutDraftStore.captureSessionContext`, `CheckOutDraftStore.materialChangeReasons`, `buildWebCheckOutSessionContext`, `detectWebCheckOutSessionContextMismatch`, `acknowledgeWebCheckOutMaterialChanges`).
    - Clicking `Đã kiểm tra — dùng dữ liệu mới` binds strictly to the exact currently reviewed `(sessionId, baseRevision, startMinute, equipmentId, assignmentId, assignmentBaseRevision)`. Any subsequent remote change (rev 1 `08:00` → rev 2 `08:30` acked → rev 3 `09:00`, equipment swap, or custody assignment ID/revision change) immediately blocks ONLY the affected session while allowing unaffected sessions in the same batch to commit cleanly.
  - **P1 #2 — Immutable Native Checkout Intent, Operation Identity & Authoritative Reconciliation Contract**:
    - Extended `UnresolvedCheckOutSubmission` (and Web `UnresolvedCheckoutGroup`) with optional `assignmentBaseRevision` and added `CheckOutSubmissionCoordinator.matchesOriginalUnresolvedContext(...)` strictly refusing to reuse `existing.sessionOperationId` or `existing.assignmentOperationId` whenever `targetEndMinute`, `liveSession.revision`, `startMinute`, `equipmentId`, `assignmentId`, or `assignmentBaseRevision` differs — even after reviewing updated live context.
    - Replaced `AppStore.syncNow() -> Void` with structured `@discardableResult func syncNow(silentOnSuccess:) async -> CheckOutAuthoritativeSyncResult` (also catching local merge-persistence errors) and introduced `CheckOutSubmissionCoordinator.reconcileUnresolvedForIntentChange(...)` (`verifiedWithServer`, `localOnlyUnpaired`, `offline`, `failed`) wired through `AppStore.reconcileCheckOutUnresolvedForIntentChange(...)` and `BulkShiftCheckOutSheet.reconcileUnresolvedBeforeIntentChange()`.
    - Paired offline/failed syncs NEVER authorize replacing an unresolved submission's intent, keep `unresolvedSubmissions` intact, and display a clear Vietnamese error banner; ordinary offline checkouts, unchanged-intent retries, and unpaired local-only devices remain fully supported offline; verified server reconciliation allows retiring an uncommitted unresolved submission and minting brand-new operation IDs once the operator has reviewed any updated live state.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Local implementation build commit (`v2.10.2 — Build 45`): `6f8094a431affb3245e272661fe0122bf2b2f231` (see latest `git log` on `main` for published commit hashes sharing identical Git trees).
  - Delivered unsigned ARM64 IPA (`Telegram #153`):
    - File: `ILTimesheet-unsigned.ipa` (`CFBundleShortVersionString = 2.10.2`, `CFBundleVersion = 45`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`).
    - Size: `3,620,552` bytes (`3.5M`).
    - SHA-256: `1bca9deb1cf733e83d11825b008a7dd0d328f85094382b4a5deab7f0cb64ed67`.
    - Binary verification: non-fat `Mach-O 64-bit executable arm64`, `code object is not signed at all`.
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.10.2","schemaVersion":3}`.
  - Live Web bundle verified: `assets/index-L5Eg2vSG.css`, `assets/index-5LoyiKXX.js`; unauthenticated `/api/web/auth/session` returns `{"authenticated":false}`.
  - Pre-deploy & post-deploy DB audits 100% identical: `integrity_check = ok`, `schemaVersion = 3`, `1` active Site, `41` active workers, `35` active equipment, `243` non-deleted sessions (`25` live active sessions), `21` non-voided payments, `changeLogSeq = 1220`, `2` paired devices.
  - Pre-deploy encrypted R2 backup completed cleanly via `il-timesheet-backup.service` before deployment.
  - Post-deploy encrypted R2 backup: `hourly/il-timesheet-20261228T075422Z.tar.gz.enc` (`sha256=1cbab150cdea08f42a38ca28e90092eedb30c936ac0f0744fde0bff79d591664`, `273,216` bytes, `ok: true`).
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.10.1/src`.

## 3. Actual Verification Results
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **107/107 PASS** (`88/88` Swift Testing across 8 suites + `19/19` XCTest across 4 suites, including `9/9` `CheckOutRecoveryTests` covering Cases A, B, C, D — verifying exact reviewed-context rev 1→rev 2 ack→rev 3/equipment/custody block, actual `PendingMutation` & `SelfHostedSyncEngine.prepareSyncBatch` wire payloads, Build 43/44 legacy draft JSON decoding, and real `reconcileUnresolvedForIntentChange` across offline / connection error / HTTP 500 / verifiedWithServer / localOnlyUnpaired).
- **Web Build & Unit Tests (`cd web && npm run build && npm test`)**: **25/25 PASS (`422.5ms`)** + clean `tsc --noEmit && vite build`, including `v2.10.2 Case A (Web)`.
- **Backend (`cd backend/server && npm test`)**: **26/26 PASS (`4.03s`)**.
- **Live Browser E2E (`agent-browser` against isolated Fastify + SQLite)**: **PASS** (`LIVE_WEB_E2E_CASE_A_PASS`: S1 rev 1 `08:00` → rev 2 `08:30` acked → rev 3 `09:00` blocked S1 at rev 3 while unaffected S2 completed → ack rev 3 → S1 completed at rev 4).
- **Skipped Checks (per D023)**: Heavyweight XCUITest automation suites, unrelated screenshot packs, and GitHub Actions hosted macOS runner waits were intentionally skipped in favor of focused domain/E2E verification, local Xcode 26.3 release builds, and direct physical-iPhone acceptance.

## 4. Remaining Owner-Only Actions
1. Sign and sideload `ILTimesheet-unsigned.ipa` (**`v2.10.2 — Build 45`**, delivered via Telegram `#153`) onto iPhone 16 Pro Max (iOS 27.0) and verify physical-device checkout behavior.
2. Refresh `https://il.esma.eu.org` in browser to load Web `v2.10.2` (`assets/index-5LoyiKXX.js`).
