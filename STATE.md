# STATE.md — Current Project State

Last updated: 2027-01-02 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M70 — IL Timesheet **v2.12.5 — Web Sync Recovery Hotfix** (`D077`, Web/Backend-Only PATCH Hotfix; Native iOS remains unchanged at **`v2.12.3 — Build 60`**, Telegram `#169`) — **COMPLETED, VERIFIED ACROSS REAL-HTTP REPRODUCTION OF BOTH v2.12.4 DEFECTS, BACKEND (`38/38` INCLUDING REAL-HTTP CASES A/B/C), WEB CORE (`37/37` + CLEAN `tsc --noEmit && vite build` → `assets/index-BY7MRSZ3.js`), AND LIVE SWIFT-TO-FASTIFY CASE D COMPATIBILITY (`0.192s`), DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.12.5`, `schemaVersion: 4`) WITH ZERO DATA MIGRATIONS RE-RUN, `0 VND` / `0 MIN` FINANCIAL DELTA, INTACT HISTORICAL & CCCD MIGRATIONS, AND TWO INDEPENDENTLY VERIFIED PRE/POST ENCRYPTED R2 BACKUPS**.
- **Completed & Verified in M70 (v2.12.5 Web/Backend Hotfix)**:
  - **Stateless Read-Only Server Recovery (`backend/server/src/app.mjs`, `repairSyncChangeLogAndClassify1581.mjs`)**:
    - Removed shared-session mutation (`markWebSessionReconciledRepairSeq`) from `GET /api/web/sync/pull`, eliminating both lost-response recovery loss and shared-cookie multi-tab interference.
    - Exported `buildWebSyncEpoch(reconcileWin)` (`repair:2691:3106:3119:416` on production) returned as `syncEpoch` on `/api/web/sync/pull`.
    - `v2.12.5+` tabs send `?since=<N>&epoch=<appliedEpoch>`: any `since >= minRepairedSeq` with missing/stale `epoch` (including `since > reconcileThroughSeq` or `latestSeq === reconcileThroughSeq`) receives an authoritative `fullSnapshot: true`, returning immediately to incremental polling once the tab echoes `serverEpoch` after applying the snapshot.
    - Pre-hotfix tabs (sending `?since=<N>` without `epoch`) recover statelessly within `[minRepairedSeq..reconcileThroughSeq]` (`2691..3119`), returning to incremental polling once they apply the snapshot and advance `since` to `latestSeq > reconcileThroughSeq` (`3120 > 3119`).
    - `/api/v1/sync/pull` (Native iOS Build 60) remains 100% untouched and strictly incremental.
  - **Per-Tab Client Cursor & Concurrency Integrity (`web/src/core/api.ts`, `web/src/core/types.ts`, `web/src/App.tsx`)**:
    - Added `WebSyncTabController` wired into `App.tsx`: updates `dataset`, `latestSeq`, and `syncEpoch` atomically ONLY AFTER `applyPullToDataset(...)` succeeds; validates `fullSnapshot` requires a non-null `snapshot` object (throwing before touching cursor/epoch on truncated payloads); discards out-of-order older responses from overlapping `refreshData()` calls via monotonic request IDs; preserves defensive `hasUnrecognizedPullEntity` full-pull fallback; and invalidates in-flight pulls on logout/expiry via `reset()`.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - `v2.12.5` implementation & test commit: `c522ca0e6b70cb10085ab46884de950d95e42c9b`.
  - **Delivered Native iOS IPA (Unchanged & Sufficient — No Build 61 Needed)**:
    - Release: **`v2.12.3 — Build 60`**, `Telegram #169` (`b1134ffe3c489091d443c305e2fbccedb67833c4`).
    - File: `ILTimesheet-unsigned.ipa` (`3,978,640` bytes, SHA-256 `6ba98bc25b29dea44ab052c5b3322d0d06e70e75e779fd8f6f6db2d67373293c`, non-fat ARM64, unsigned).
- **Production Audit, Deployment, Independent Pre/Post R2 Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.12.5","schemaVersion":4}` (`minipc-il-timesheet` healthy).
  - Live Web bundle verified: `assets/index-BY7MRSZ3.js` (`assets/index-DWznB_gQ.css`); unauthenticated `/api/v1/sync/pull`, `/api/web/sync/pull`, `/api/web/export/payment-sheet/pdf`, and `/api/web/export/payment-sheet/xlsx` all return `HTTP 401`; `/api/web/auth/session` returns `{"authenticated":false}` (`HTTP 200`).
  - Production SQLite post-deploy audit (zero migrations re-run; `integrity_check = ok`, `foreign_key_check = 0`, `orphanOpen = 0`, `malformedCount = 0`, `otherNonCanonicalEntities = []`, `latestSeq = 3120`, `serverEpoch = "repair:2691:3106:3119:416"`, `1581B9B3 = afternoon rev 3 1035..1095 no bounds`, `activeSessions = 39`, `openCustody = 39`, `workersWithCccd = 13`):
    - Total non-deleted sessions (`581`): `morning: 221`, `afternoon: 260`, `evening: 100`, `nullShift: 0`.
    - **Dec 20–26 (7-day)**: `29,205` mins, Gross `13,919,000 VND`, Paid `12,915,000 VND`, Remaining `1,004,000 VND` — `0 VND` delta.
    - **Dec 27–Jan 3 (8-day transitional, payday `2027-01-04`)**: `87,915` mins, Gross `41,645,000 VND`, Paid `0 VND`, Remaining `41,645,000 VND` — `0 VND` delta.
  - **Pre-deploy encrypted R2 backup #1 (independently verified)**:
    - `runId`: `20270102T085441Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T085441Z.tar.gz.enc`
    - `encryptedSha256`: `94a6ff5b63d706c0f30409ee36502719c2d548e7f2b0a9d2ab2b8d73b55a6112`
    - `encryptedSizeBytes`: `640,496`
  - **Post-deploy encrypted R2 backup #2 (independently verified)**:
    - `runId`: `20270102T085530Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T085530Z.tar.gz.enc`
    - `encryptedSha256`: `49679bceddb89d82117d30668c790ba60ab05c34b2343b6ba93e1338579cd7cd`
    - `encryptedSizeBytes`: `640,496`
  - **Rollback Strategy**: Code-only rollback snapshot preserved at `/home/home/il-timesheet-rollback-v2.12.4/src`. Rollback must remain strictly code-only without touching SQLite or re-running any migrations.

## 3. Actual Verification Results
- **Pre-Fix Defect Reproduction (`scratch/repro_v2124_web_defects.mjs` over real HTTP against unmodified `v2.12.4`)**: Reproduced both Defect A (retry after dropped response returned `fullSnapshot: false`) and Defect B (Tab B sharing cookie received `fullSnapshot: false` after Tab A reconciled).
- **Backend (`cd backend/server && npm test`)**: **38/38 PASS (`5.29s`)** — including `v2.12.5` real-HTTP Cases A (lost response for pre-hotfix & `v2.12.5` tabs), B (two independent tabs sharing one cookie), and C (before-range incremental, within-range, boundary, beyond-boundary cursor without epoch, subsequent legitimate edits, and fresh sessions).
- **Web Core & Build (`cd web && npm test && npm run build`)**: **37/37 PASS (`348ms`)** + clean `tsc --noEmit && vite build` (`assets/index-BY7MRSZ3.js`, `assets/index-DWznB_gQ.css`), verifying `WebSyncTabController` lost/truncated response recovery, independent tabs, out-of-order concurrent response discarding, and unknown-entity fallback.
- **Native Compatibility (`verify_v2124_live.mjs post_fix` → Swift `SelfHostedSyncEngine` against live Fastify/SQLite)**: **PASS (`0.192s`)** — confirming Native Build 60 incremental sync remains 100% compatible.

## 4. Remaining Owner-Only Actions
1. No app reinstall or re-pairing needed: physical iPhone 16 Pro Max (iOS 27.0) running **Build 60 (`v2.12.3`, Telegram `#169`)** syncs normally against `https://il.esma.eu.org`.
2. Any already-open Web tabs on desktop/mobile Safari recover independently on next sync, and reloaded tabs run `assets/index-BY7MRSZ3.js` (`IL Timesheet v2.12.5 Web`).
