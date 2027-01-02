# STATE.md — Current Project State

Last updated: 2027-01-02 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M71 — IL Timesheet **v2.12.6 — Final Web Sync Consistency Hotfix** (`D078`, Web/Backend-Only PATCH Hotfix; Native iOS remains unchanged at **`v2.12.3 — Build 60`**, Telegram `#169`) — **COMPLETED, VERIFIED ACROSS BEFORE-FIX REPRODUCTION OF BOTH P1s, BACKEND (`38/38` INCLUDING REAL-HTTP LEGACY BEYOND-BOUNDARY & MODERN EPOCH CASES A–B), WEB CORE (`38/38` + CLEAN `tsc --noEmit && vite build` → `assets/index-DYoUvdph.js`, INCLUDING REVERSE SERVER-PROCESSING ORDER & CONCURRENT POST-MUTATION/FAILURE/LOGOUT CASES C–D), AND LIVE SWIFT-TO-FASTIFY CASE E COMPATIBILITY (`0.173s`), DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.12.6`, `schemaVersion: 4`) WITH ZERO DATA MIGRATIONS RE-RUN, ZERO ATTRIBUTABLE FINANCIAL OR CUSTODY DELTA, INTACT COMPLETED MIGRATIONS, AND TWO INDEPENDENTLY VERIFIED PRE/POST ENCRYPTED R2 BACKUPS**.
- **Completed & Verified in M71 (v2.12.6 Web/Backend Hotfix)**:
  - **P1-1 — Legacy Beyond-Boundary Recovery (`backend/server/src/app.mjs`)**:
    - Unified the stateless `GET /api/web/sync/pull` rule: any Web client with `parsedSince >= reconcileWin.minRepairedSeq` (`2691`) MUST echo the matching `serverEpoch` (`repair:2691:3106:3119:416`) to receive incremental deltas. Both unreconciled modern tabs (missing/stale `epoch`) AND pre-hotfix legacy tabs (omitting `epoch`, including cursors beyond `reconcileThroughSeq = 3119`) statelessly receive an authoritative `fullSnapshot: true` (retryable after drops, independent across shared-cookie tabs, zero shared-session mutation). Reconciled modern tabs echoing `serverEpoch` resume efficient incremental polling; `/api/v1/sync/pull` (Native iOS Build 60) remains untouched.
  - **P1-2 — Single-Flight Serialization & Authoritative Sequence/Revision Monotonicity (`web/src/core/api.ts`, `web/src/App.tsx`)**:
    - Upgraded `WebSyncTabController` to single-flight serialization with one bounded coalesced follow-up slot: prevents overlapping server races, ensures post-mutation refreshes run strictly after older in-flight pulls finish, drains queued callers cleanly after in-flight failures without deadlocking, and invalidates both in-flight and queued pulls immediately on `reset()` (logout/401 expiry).
    - Enforced authoritative revision monotonicity in `upsertById` (never regresses higher `revision`), sequence monotonicity in `applyPullToDataset` and `WebSyncTabController` (`pull.latestSeq < prev.latestSeq` never regresses incremental or full-snapshot state), strict structural response validation before any state commit, and ref-counted `activeSyncCallsRef` in `App.tsx`.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - `v2.12.6` implementation & test commit: `2f133628f0dcb09cb4d1dee9217c3f7d33cb6f41`.
  - **Delivered Native iOS IPA (Unchanged & Sufficient — No Build 61 Needed)**:
    - Release: **`v2.12.3 — Build 60`**, `Telegram #169` (`b1134ffe3c489091d443c305e2fbccedb67833c4`).
    - File: `ILTimesheet-unsigned.ipa` (`3,978,640` bytes, SHA-256 `6ba98bc25b29dea44ab052c5b3322d0d06e70e75e779fd8f6f6db2d67373293c`, non-fat ARM64, unsigned).
- **Production Audit, Deployment, Independent Pre/Post R2 Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.12.6","schemaVersion":4}` (`minipc-il-timesheet` healthy).
  - Live Web bundle verified: `assets/index-DYoUvdph.js` (`assets/index-DWznB_gQ.css`); unauthenticated `/api/v1/sync/pull`, `/api/web/sync/pull`, `/api/web/export/payment-sheet/pdf`, and `/api/web/export/payment-sheet/xlsx` all return `HTTP 401`; `/api/web/auth/session` returns `{"authenticated":false}` (`HTTP 200`).
  - Production SQLite pre- & post-deploy parity (zero migrations re-run, zero attributable changes): `integrity_check = ok`, `foreign_key_check = 0`, `orphanOpen = 0`, `malformedCount = 0`, `otherNonCanonicalEntities = []`, `latestSeq = 3124`, `serverEpoch = "repair:2691:3106:3119:416"`, `1581B9B3 = afternoon rev 3 1035..1095 no bounds`, `shiftCounts = { total: 581, morning: 221, afternoon: 260, evening: 100, nullShift: 0 }`, `activeSessions = 37`, `openCustody = 37`, `workersWithCccd = 13`.
    - **Dec 20–26 (7-day)**: `29,205` mins, Gross `13,919,000 VND`, Paid `12,915,000 VND`, Remaining `1,004,000 VND` — `0 VND` attributable delta.
    - **Dec 27–Jan 3 (8-day transitional, payday `2027-01-04`)**: `88,275` mins, Gross `41,795,000 VND`, Paid `0 VND`, Remaining `41,795,000 VND` — `0 VND` attributable delta (reflecting legitimate ongoing Jan 2 checkouts prior to deploy).
  - **Pre-deploy encrypted R2 backup #1 (independently verified)**:
    - `runId`: `20270102T092836Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T092836Z.tar.gz.enc`
    - `encryptedSha256`: `341cb25652adaa341336c216e6840b5db7d971944c855d497c04d7143cd6a925`
    - `encryptedSizeBytes`: `641,776`
  - **Post-deploy encrypted R2 backup #2 (independently verified)**:
    - `runId`: `20270102T092931Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T092931Z.tar.gz.enc`
    - `encryptedSha256`: `3d92364da27b39427cc8cb409b7ab59f137c639b6b9feeab525ca4f25ec8b9d9`
    - `encryptedSizeBytes`: `641,792`
  - **Rollback Strategy**: Code-only rollback snapshot preserved at `/home/home/il-timesheet-rollback-v2.12.5/src`. Rollback must remain strictly code-only without touching SQLite or re-running any migrations.

## 3. Actual Verification Results
- **Pre-Fix Reproduction (`scratch/repro_v2125_p1s.mjs` against unmodified `v2.12.5`)**: Reproduced P1-1 (legacy client beyond `reconcileThroughSeq` got `fullSnapshot: false` without repaired historical session) and P1-2 (Request B returning older `seq 3121 / rev 3` overwrote `rev 4` while retaining `latestSeq = 3122`).
- **Backend (`cd backend/server && npm test`)**: **38/38 PASS (`5.32s`)** — verified legacy without `epoch` at all 5 cursor positions (before range incremental, inside, at boundary, immediately beyond, beyond after subsequent legitimate edits), lost-response retry, shared-cookie multi-tab recovery, and modern `syncEpoch` incremental return.
- **Web Core & Build (`cd web && npm test && npm run build`)**: **38/38 PASS (`373ms`)** + clean `tsc --noEmit && vite build` (`assets/index-DYoUvdph.js`, `assets/index-DWznB_gQ.css`) — verified Case C (reverse server-processing order, incremental & full-snapshot revision/sequence monotonicity) and Case D (concurrent background/visibility/post-mutation refresh coalescing, failed-pull recovery without deadlock, logout invalidation).
- **Native Compatibility (`verify_v2124_live.mjs post_fix` → Swift `SelfHostedSyncEngine` against live Fastify/SQLite)**: **PASS (`0.173s`)** — confirming Native Build 60 incremental sync remains 100% compatible.

## 4. Remaining Owner-Only Actions
1. Native iPhone 16 Pro Max (iOS 27.0) running **Build 60 (`v2.12.3`, Telegram `#169`)** continues synchronizing normally with zero reinstall or re-pairing.
2. Any already-open legacy Web tabs recover automatically on next sync regardless of cursor position; reloaded Web tabs run `assets/index-DYoUvdph.js` (`IL Timesheet v2.12.6 Web`) with single-flight coalesced incremental sync.
