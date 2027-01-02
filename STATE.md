# STATE.md — Current Project State

Last updated: 2027-01-02 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M69 — IL Timesheet **v2.12.4 — Production Sync Integrity Hotfix** (`D076`, Web/Backend-Only PATCH Hotfix; Native iOS remains unchanged at **`v2.12.3 — Build 60`**, Telegram `#169`) — **COMPLETED, VERIFIED ACROSS BACKEND (`37/37`), WEB CORE (`36/36` + CLEAN `tsc --noEmit && vite build`), SWIFT CORE (`107/107`), REAL SWIFT `SelfHostedJSONCodec` + `SelfHostedSyncEngine` → ISOLATED FASTIFY/SQLITE LIVE CASES A–E (`pre_fix_original` REPRODUCED `DecodingError.dataCorrupted` ON `changes.Index 0.entity` + `post_fix` PASSED IN `0.114s`), DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.12.4`, `schemaVersion: 4`, `assets/index-CYFOK68X.js`) WITH ALL `416` MALFORMED `change_log` ROWS (`seq 2691..3106`) REPAIRED IN PLACE TO `'session'`, SESSION `1581B9B3` CLASSIFIED AS `'afternoon'` (`seq 3120`, NO RESTRICTIVE BOUNDS, `417/417` HISTORICAL COHORT COMPLETE, `0` AMBIGUOUS), `0 VND` / `0 MIN` FINANCIAL DELTA, ZERO LOSS OF NEWER PRODUCTION EDITS (`seq 3116..3119`), AND TWO INDEPENDENTLY VERIFIED PRE/POST ENCRYPTED R2 BACKUPS**.
- **Completed & Verified in M69 (v2.12.4 Web/Backend Hotfix)**:
  - **Root Cause & Canonical Entity Contract (`backend/server/src/sync.mjs`, `classifyHistoricalShifts.mjs`, `migrateNotesCccd.mjs`)**:
    - Fixed `classifyHistoricalShifts.mjs` writing `'attendance_session'` instead of canonical `'session'` into `change_log`.
    - Added `CANONICAL_SYNC_ENTITIES` and `appendCanonicalChangeLog(db, ...)` in `sync.mjs`, rejecting non-canonical entities across migrations.
    - Corrected the erroneous regression assertion in `backend/server/test/server.test.mjs` (`c.entity === 'session'`).
  - **In-Place Production `change_log` Repair & One-Shot Web Reconciliation (`repairSyncChangeLogAndClassify1581.mjs`, `db.mjs`, `webAuth.mjs`, `app.mjs`, `web/src/core/api.ts`, `web/src/App.tsx`)**:
    - Repaired **`416`** rows (`seq 2691..3106`, `device_id = 'system-historical-shift-migration'`) in place from `'attendance_session'` → `'session'`, preserving exact sequence numbers, entity UUIDs, revisions, wrapped `{ session }` payloads, provenance, and timestamps (`seqIntegrityOk: true`; idempotent re-run: `repairedCount: 0`; `0 VND` / `0 min` delta).
    - Preserved newer legitimate production activity (`seq 3116..3119`, `web-operator` worker CCCD edits) untouched; zero cursor resets and zero forced native snapshots (`/api/v1/sync/pull` remains strictly incremental).
    - Added one-shot authoritative Web recovery (`meta['web_sync_reconcile_window']`: `minRepairedSeq: 2691`, `maxRepairedSeq: 3106`, `reconcileThroughSeq: 3119` + `web_sessions.reconciled_repair_seq`) so already-open pre-repair Web tabs reconcile once via `fullSnapshot: true` and immediately return to incremental polling, plus defensive `hasUnrecognizedPullEntity` auto-fallback in `web/src/core/api.ts` / `web/src/App.tsx`.
  - **Owner-Authorized Afternoon Classification of `1581B9B3`**:
    - Classified `1581B9B3-A816-4A31-9107-BF1AC9179D50` (`2026-12-28`, `17:15–18:15` = `1035..1095`, `60 min`, `completed`) as `shift: 'afternoon'` (`revision: 3`, `change_log seq: 3120`, canonical `'session'`, zero restrictive `shiftWindowStartMinute`/`EndMinute` bounds attached, `0 VND` / `0 min` delta, idempotent re-run `updated: false, alreadyClassified: true`).
    - Cumulative historical classification cohort: **`151` morning + `173` afternoon + `93` evening = `417`** newly classified, **`0`** remaining ambiguous, all **`37`** Jan 2 morning sessions untouched.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - `v2.12.4` implementation & test commit: `2ea2df7f7b111bfc32437e17faf3096b521a3ed1`.
  - **Delivered Native iOS IPA (Unchanged & Sufficient — No Build 61 Needed)**:
    - Release: **`v2.12.3 — Build 60`**, `Telegram #169` (`b1134ffe3c489091d443c305e2fbccedb67833c4`).
    - File: `ILTimesheet-unsigned.ipa` (`3,978,640` bytes, SHA-256 `6ba98bc25b29dea44ab052c5b3322d0d06e70e75e779fd8f6f6db2d67373293c`, non-fat ARM64, unsigned).
- **Production Audit, Deployment, Repairs, Independent Pre/Post R2 Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.12.4","schemaVersion":4}` (`minipc-il-timesheet` healthy).
  - Live Web bundle verified: `assets/index-CYFOK68X.js` (`assets/index-DWznB_gQ.css`); unauthenticated `/api/v1/sync/pull`, `/api/web/sync/pull`, `/api/web/export/payment-sheet/pdf`, and `/api/web/export/payment-sheet/xlsx` all return `HTTP 401`; `/api/web/auth/session` returns `{"authenticated":false}` (`HTTP 200`).
  - Production SQLite post-repair audit (`integrity_check = ok`, `foreign_key_check = 0`, `orphanOpen = 0`, `malformedCount = 0`, `otherNonCanonicalEntities = []`, `latestSeq = 3120`, `activeSessions = 39`, `openCustody = 39`, `workersTotal = 68`, `workersWithCccd = 13`, `workersWithNotes = 0`):
    - Total non-deleted sessions (`581`): `morning: 221` (including `37` Jan 2 morning without bounds), `afternoon: 260`, `evening: 100`, `nullShift: 0`, `other: 0`.
    - **Dec 20–26 (7-day)**: `29,205` mins, Gross `13,919,000 VND`, Paid `12,915,000 VND`, Remaining `1,004,000 VND` — `0 VND` delta.
    - **Dec 27–Jan 3 (8-day transitional, payday `2027-01-04`)**: `87,915` mins, Gross `41,645,000 VND`, Paid `0 VND`, Remaining `41,645,000 VND` — `0 VND` delta.
  - **Pre-deploy encrypted R2 backup #1 (independently verified)**:
    - `runId`: `20270102T081650Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T081650Z.tar.gz.enc`
    - `encryptedSha256`: `b50b4b02d4a604558495368d296f3ff27d722af871704ac738d2795a641b3c58`
    - `encryptedSizeBytes`: `639,152`
  - **Post-deploy & post-repair encrypted R2 backup #2 (independently verified)**:
    - `runId`: `20270102T081800Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T081800Z.tar.gz.enc`
    - `encryptedSha256`: `a2b04541c125ccbb12e9d900cf24541005cd48c442582ded842fb4630bd01670`
    - `encryptedSizeBytes`: `640,512`
  - **Rollback Strategy**: Code-only rollback snapshot preserved at `/home/home/il-timesheet-rollback-v2.12.3/src` (plus read-only pre-hotfix SQLite forensic copy at `/home/home/il-timesheet-rollback-v2.12.3/il_timesheet_pre_v2124.db`). Any rollback MUST remain code-only or forward-only and MUST NEVER restore the pre-repair DB over legitimate newer production activity or reintroduce `'attendance_session'` rows.

## 3. Actual Verification Results
- **Backend (`cd backend/server && npm test`)**: **37/37 PASS** — including canonical entity guard, `change_log` repair preserving exact seq/revision/payload/provenance, repair idempotency, Web one-shot authoritative reconciliation, native incremental pull preservation, and `1581B9B3` afternoon classification + idempotency.
- **Web Core & Build (`cd web && npm test && npm run build`)**: **36/36 PASS (`332ms`)** + clean `tsc --noEmit && vite build` (`assets/index-CYFOK68X.js`, `assets/index-DWznB_gQ.css`).
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **107/107 PASS (`6.50s`)** across 10 suites.
- **Live Swift-to-Fastify Sync Integrity Cases A–E (`v2124LiveSwiftToFastifySyncIntegrityCasesAToE` via `verify_v2124_live.mjs`)**:
  - `pre_fix_original` (against original unpatched `classifyHistoricalShifts.mjs`): **PASS (`0.131s`)** — reproduced exact `DecodingError.dataCorrupted` at `changes.Index 0.entity` (`Cannot initialize SyncMutationEntity from invalid String value attendance_session`), verified in-place repair without cursor reset, `SelfHostedJSONCodec` decoding of `SyncPullResponse` (`fullSnapshot=false`), pending local mutation preservation, local disk reload across restart, `1581B9B3` afternoon sync, and fresh-client full-snapshot parity.
  - `post_fix` (against patched `classifyHistoricalShifts.mjs`): **PASS (`0.114s`)**.

## 4. Remaining Owner-Only Actions
1. On the physical iPhone 16 Pro Max (iOS 27.0) already running **Build 60 (`v2.12.3`, Telegram `#169`)** — **no reinstall or re-pairing needed**: tap Sync and confirm synchronization completes cleanly with zero format errors, all historical shift icons and migrated CCCDs appear, any pending local edits sync safely, and `2026-12-28` session `17h15–18h15` displays the afternoon sun icon and appears under `Ca chiều`.
2. On Web (`https://il.esma.eu.org`), verify either an already-open tab (reconciles automatically on next sync) or a reloaded tab (`assets/index-CYFOK68X.js`) displays all 417 classified historical shifts including `17h15–18h15` under `Ca chiều`.
