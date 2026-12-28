# STATE.md — Current Project State

Last updated: 2026-12-28 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M46 — IL Timesheet **v2.9.2 — Build 42** (`D053`: Draft Recovery Reliability & Owner-Approved Hallmark Cobalt) — **COMPLETED, VERIFIED ACROSS SWIFT CORE (102/102) + BACKEND (26/26) + WEB (20/20) + LIVE REAL-`AppStore` SIMULATOR SELF-TEST + REAL SIMULATOR SUDDEN-TERMINATION & RELAUNCH RECOVERY E2E + LIVE ISOLATED FASTIFY+SQLITE BROWSER LOGOUT/MULTI-SITE/IDENTITY-ISOLATION E2E, DEPLOYED LIVE AT `https://il.esma.eu.org`, UNSIGNED ARM64 IPA (`#149`) DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M46 (v2.9.2 — Build 42)**:
  - **P1 — Preserved Committed Database State on Equipment-Transfer Post-Commit Draft Cleanup Failures (`CheckInSubmissionCoordinator.swift`, `CheckInDraftStore.swift`, `AppStore.swift`, `AttendanceSheets.swift`)**:
    - Introduced `CheckInEquipmentTransferOutcome` carrying `committedSnapshot`, `session`, `remainingDraft`, `didClearDraft`, and `draftStorageError`, plus idempotent short-circuit when the planned transfer `sessionId` is already committed.
    - Wrapped post-commit `draftStore.save` / `draftStore.clear` in `do / catch` so cleanup failures NEVER discard `committedSnapshot`; `AppStore.transferEquipmentInDraft` ALWAYS updates `self.db`, syncs `activeCheckInDraft`, refreshes outbox/sync state, and surfaces an accurate Vietnamese warning explaining that the transfer succeeded while draft cleanup failed.
    - Added optional `clearHandler` to `CheckInDraftStore` and separate `draftWriteHandler`/`draftClearHandler` in `AppStore.init` for deterministic verification.
  - **P1 — Crash-Safe Native Nested Worker & Equipment Registration/Restoration (`CheckInDraftStore.swift`, `AttendanceService.swift`, `CheckInSubmissionCoordinator.swift`, `AppStore.swift`, `AttendanceSheets.swift`)**:
    - Added backward-compatible `PendingDraftDirectoryOperation` (`pendingDirectoryOperations` defaulting to `[]` for Build 40/41 drafts) and deterministic `plannedWorkerId`/`plannedEquipmentId`/`plannedOperationId` support in `AttendanceService.createWorker` and `findOrCreateEquipment`.
    - Added `CheckInSubmissionCoordinator.registerWorkerInDraft` and `registerOrRestoreEquipmentInDraft` (wired into `AppStore`, `BulkShiftCheckInSheet`, and `CheckInNewWorkerSheet`) persisting recovery intent BEFORE committing to disk DB, aborting cleanly if pre-commit draft persistence fails, preserving `committedSnapshot` on post-commit draft save error, and reconciling automatically on restart by exact UUID (safe without CCCD and with duplicate names — NEVER matching by name!) or Site-local canonical code / CCCD restoration while preserving equipment, custom hours, newest-first order, `Lưu & thêm tiếp`, and outbox mutations with zero duplicates and zero premature attendance/custody.
  - **Encrypted Per-Identity Web Logout Recovery Vault (`webAuth.mjs`, `app.mjs`, `api.ts`, `checkInDraft.ts`, `LoginScreen.tsx`, `App.tsx`, `AttendanceView.tsx`, `AttendanceModals.tsx`)**:
    - Backend derives non-reversible `operatorScopeId` (24-char hex) and 32-byte `recoveryKey` via HMAC-SHA256 from the server passcode hash, returning them ONLY on authenticated `/api/web/auth/session` and `/api/web/auth/login` responses (never when unauthenticated; held strictly in client memory, never written to browser storage/cookies).
    - On logout (and `401` session expiration), `vaultUnresolvedWebOperationsOnLogout` strips ALL ordinary unsent draft content (unsubmitted selections, nested forms, CCCD, search text), encrypts ONLY unresolved submitted operations (`unresolvedMap` + `unresolvedDirectoryOps`) using WebCrypto **AES-256-GCM** under `il_web_unresolved_recovery_v1_<operatorScopeId>_<siteId>`, and only afterward wipes ALL plaintext `il_checkin_draft_v1_*` entries.
    - On authorized re-login, `restoreAndReconcileVaultedUnresolvedOps` decrypts ONLY entries scoped to `operatorScopeId`, reconciles server-committed operations across ALL Sites cleanly (zero duplicates, zero fabricated unsent drafts), and restores only genuinely unreceived operations with their exact original `operationId`s for manual retry without auto-submitting.
  - **Owner-Approved Visual System**: Preserved Hallmark Cobalt (`Paper Light` `#F7F9FC`/`#FFFFFF`, `Graphite Dark` `#0F141D`/`#171E2B`, Cobalt `#235FD6`/`#3474F0` primary with `#FFFFFF` ink, selective semantic amber, compact native bottom cancel sheet, and Hero Draft Recovery Card) without visual regressions.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.9.1`, Build `41`): `066c25575917c8572fe62a697d0e315452f8756f` (provenance `e8dd376414a0f464ec676b1b22cef146e68c6bca`)
  - **Current delivered release (`v2.9.2`, Build `42`) implementation commit**: `8287c14cffaad79a0fb68989afbc5ebcdbac77d1` (pre-push local SHA recorded in IPA caption & `Config/releases.json`)
- **Telegram Delivery**:
  - **v2.9.2 — Build 42 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 149`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 3358343`).
- **Local Xcode 26.3 v2.9.2 (Build 42) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.9.2`** / **`42`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `3,358,343 bytes` (`3.20 MiB`)
  - SHA-256: `74007d1c979cc8fad01961a42323d8d5b8d6618582747d12cc2d008c4bdd8db3`
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.9.2","schemaVersion":3}`.
  - Live Web bundle verified: `assets/index-Q426G02s.css`, `assets/index-BaPqitq0.js`; unauthenticated `/api/web/auth/session` returns `{"authenticated":false}` (zero key leak).
  - Pre-deploy DB baseline (11:22 VN): `integrity_check = ok`, `foreign_key_check = []`, `38` active workers, `33` active equipment (`+4` legitimately added by owner since Build 41), `0` active sessions, `0` open locks, `21` active payments totaling `12,915,000 VND`, completed minutes (`2026-12-23`: 1,485m, `2026-12-24`: 8,115m, `2026-12-25`: 10,110m, `2026-12-26`: 9,495m, `2026-12-27`: 10,785m).
  - Post-deploy DB audit (11:24 VN): `integrity_check = ok`, `foreign_key_check = []`, `39` active workers, `33` active equipment, `21` active sessions with `21` matching open custody locks (owner's live `2026-12-28` shift check-in + `2` completed sessions = `360m` on `2026-12-28`), all historical completed days (`2026-12-23..27`) and all `21` active payments (`12,915,000 VND`) 100% preserved untouched.
  - Pre-deploy R2 backup: `hourly/il-timesheet-20261228T042259Z.tar.gz.enc` (`sha256=68348b77e1a2b0801db73b970ff8d775e5e9caccdae4d903244a6224b81efc12`, `240,608` bytes).
  - Post-deploy R2 backup: `hourly/il-timesheet-20261228T042443Z.tar.gz.enc` (`sha256=75a5b2872be5eb447145e2d2e56ff55c62c620547e5c86a2e23bbf1bc3dd7bde`, `251,168` bytes).
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.9.1/src`.

## 3. Actual Verification Results
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **102/102 PASS** (88 Swift Testing + 4 v2.9.0 + 4 v2.9.1 + **6 new `V292DraftReliabilityTests`** covering pre-commit transfer failure, post-commit transfer draft-save & draft-clear failures + immediate subsequent mutations + sync + restart + idempotent retry, nested worker without CCCD + duplicate name + `Lưu & thêm tiếp`, equipment create/restore/disk-full across both pickers, and Build 40/41 draft JSON backward compatibility).
- **Backend (`cd backend/server && npm test`)**: **26/26 PASS (`3.22s`)** including v2.9.2 authenticated-only `operatorScopeId`/`recoveryKey` & passcode rotation test.
- **Web (`cd web && npm run build && npm test`)**: **20/20 PASS (`0.28s`)** + clean `tsc --noEmit && vite build`, including AES-256-GCM logout vault multi-Site reconciliation & cross-identity isolation unit test.
- **Real iOS Simulator (`iPhone 17 Pro Max`, iOS 26.3 — no iOS 27.0 Simulator runtime installed locally)**:
  - **Live `AppStore` Integration Self-Test (`--verify-v292-appstore`)**: `allPassed: true` — verified in-memory `store.db` == disk DB after BOTH post-commit draft-save failure AND post-commit draft-clear failure, immediate unrelated `AppStore.createWorkerResult()` preserving the committed transfer without restart, and clean restart reconciliation with zero duplicates.
  - **Actual OS Sudden-Termination & Relaunch E2E (`--seed-v292-force-kill` → `Darwin._exit(9)` → brand-new OS process `--audit-v292-relaunch`)**: Verified worker without CCCD (`Phạm Minh Khang`, UUID `7155D96A-2B9D-472F-A190-F44EABA052C4`, outbox op `48913CC5-C3F2-4AC6-A044-D17986149E28`) recovered with `khangCount = 1`, exact UUID & operationId, `khangSelectedInDraft = true`, `khangFirstInRecentlyCreated = true`, `IL77` equipment, custom hours `495..705` (`08:15–11:45`), `nestedNewWorkerIsOpen = true` (`Lưu & thêm tiếp`), `draftSelectedCount = 2` (existing worker preserved), and `sessionCountBeforeSubmit = 0`.
- **Live Browser E2E (`agent-browser` against isolated Fastify + SQLite)**:
  - `idleWritesAfterOpen = 0`, `writesAfter2Selects = 2`, `writesAfter1500msIdle = 2` (Build 41 zero-loop autosave preserved).
  - `logoutConfirmShown = true`, `loggedOutState`: `loginInputVisible = true`, `plaintextDraftKeysRemaining = 0`, `encryptedVaultKeysPresent = 1`, `plaintextLeakInStorage = false`, `plaintextLeakInDOM = false`.
  - `otherIdentityIsolation` (rotated passcode `654321`): `heroDraftCardVisibleForOtherUser = false`, `plaintextDraftKeysForOtherUser = 0`, `vaultKeysStillIntactForUser1 = 1`.
  - `authorizedReLoginState` (`123456`): Site 1 & Site 2 reconciled automatically (`sessionsTotal = 1`, `assignmentsTotal = 1`, `site2ChiCount = 1`, zero duplicates, zero fabricated unsent selections), unreceived `OP-E2E-RESTORE-EX88` restored with exact `operationId`, visible in `unresolved-ops-panel`, and manual `Thử gửi lại` restored `EX88` (`deleted_at = null`, `is_active = 1`, `appliedExactOpId = true`).

## 4. Remaining Owner-Only Actions (iOS 27.0 Physical-Device Acceptance)
1. **Sign and install `ILTimesheet-unsigned.ipa` (`v2.9.2 — Build 42`, Telegram `#149`)** over the existing paired app on **iPhone 16 Pro Max (iOS 27.0)** and refresh `https://il.esma.eu.org`.
2. **Physical iOS 27.0 Check**: Confirm existing pairing credentials, live `2026-12-28` attendance records, Hallmark Cobalt appearance, nested `Thêm người` / equipment creation recovery across force-kill/relaunch, and safe Web logout/re-login behavior on your devices.
