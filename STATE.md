# STATE.md — Current Project State

Last updated: 2026-12-28 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M48 — IL Timesheet **v2.9.4: Web Draft Migration Safety Hotfix** (`D055`, Web & Backend Version Metadata Only; Native iOS remains unchanged at approved **v2.9.2 — Build 42**) — **COMPLETED, VERIFIED ACROSS WEB (22/22 + CLEAN BUILD) + BACKEND (26/26) + LIVE ISOLATED FASTIFY+SQLITE BROWSER E2E, DEPLOYED LIVE AT `https://il.esma.eu.org` WITH PRE/POST ENCRYPTED R2 BACKUPS**.
- **Completed & Verified in M48 (v2.9.4 — Web Draft Migration Safety Hotfix)**:
  - **Defect Reproduced Before Fix**: Confirmed against unmodified `v2.9.3` (`4fb6313`) that when Build 42 stamped `il_checkin_draft_v1_S1` (containing committed `OP-A`) coexisted with `il_checkin_draft_v2_<scopeA>_S1` (containing `OP-A` + unreceived `OP-B`), `restoreAndReconcileVaultedUnresolvedOps()` double-counted `reconciledCount = 2` and called `clearWebCheckInDraft('S1', storage, scopeA)` on the `v1` entry, wiping out both keys and destroying `OP-B`.
  - **P1 — Safe Grouped Coexistence Across Legacy `v1` and Scoped `v2` Drafts (`web/src/core/checkInDraft.ts`)**:
    - Added `groupOwnedDraftEntriesBySite()` and `mergeCoexistingOwnedSiteDrafts()` so coexisting identity-stamped Build 42 `v1` and scoped `v2` drafts for the same `(operatorScopeId, siteId)` are always treated as related copies of one Site recovery state.
    - Preserves newer `v2` edits (selections, equipment, custom hours, nested forms, search query, timestamps) as authoritative, unions unique unresolved attendance & directory operations from either copy with exact original `operationId`s, and never resurrects stale `v1` ordinary unsent selections.
    - Reconciles `v2` plus only unique `v1`-only unresolved ops once per Site (eliminating double-counting), durably writes reconciled `v2` BEFORE attempting to delete obsolete `v1` (or deletes both only when zero work remains across both copies), surfaces `legacyCleanupFailed` accurately via `failedCleanupSites`, and stays idempotent across repeated logins/restarts.
    - Applied grouped per-Site handling consistently across `loadWebCheckInDraft`, `saveWebCheckInDraft`, `clearWebCheckInDraft`, `countUnresolvedDraftsAcrossSites`, `vaultUnresolvedWebOperationsOnLogout`, and `restoreAndReconcileVaultedUnresolvedOps` while preserving strict two-identity isolation, Build 42 vault compatibility, and untouched unowned Build 40–41 drafts.
  - **Native iOS Unchanged**: Approved native iOS **v2.9.2 — Build 42** (`Telegram #149`) is completely untouched (`Config/Default.xcconfig`, `Config/releases.json`, and all Swift files unchanged); no Build 43 IPA was built.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Approved Native iOS Release (**v2.9.2 — Build 42**, unchanged):
    - Published implementation commit: `7eabaf795d7f36b9b2cd3b8be590f2deef5d016d` (provenance commit `47031c49ed44827b2612057427d9399fd5d0beed`; local pre-push build commit `8287c14cffaad79a0fb68989afbc5ebcdbac77d1` shares identical Git tree `23c9230765f1d6abe32c26b6134dedae78b9ba3c`).
    - Delivered IPA (Telegram `#149`): `ILTimesheet-unsigned.ipa` (`2.9.2` / Build `42`, `3,358,343` bytes, SHA-256 `74007d1c979cc8fad01961a42323d8d5b8d6618582747d12cc2d008c4bdd8db3`).
  - **Previous Web/Backend Release (`v2.9.3`)**: `4fb6313d63cbefbb7dcfeb2853710a901684e950`.
  - **Current Web/Backend Release (`v2.9.4 — Web Draft Migration Safety Hotfix`)**: committed & pushed on `main` (see latest `git log`).
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.9.4","schemaVersion":3}`.
  - Live Web bundle verified: `assets/index-DRsPcG_X.css`, `assets/index-CPmGcvcV.js`; unauthenticated `/api/web/auth/session` returns `{"authenticated":false}` (zero recovery key leak).
  - Pre-deploy (12:17 VN) & post-deploy (12:18 VN) DB audits 100% identical: `integrity_check = ok`, `foreign_key_check = []`, `39` active workers, `33` active equipment, `0` active sessions, `0` open locks, `21` active payments totaling `12,915,000 VND`, completed minutes (`2026-12-23`: 14 sessions / 1,485m, `2026-12-24`: 40 / 8,115m, `2026-12-25`: 45 / 10,110m, `2026-12-26`: 44 / 9,495m, `2026-12-27`: 52 / 10,785m, `2026-12-28`: 23 / 5,580m).
  - Pre-deploy R2 backup: `hourly/il-timesheet-20261228T051745Z.tar.gz.enc` (`sha256=38c61fe4731e43e4f8b0d6f3be5a1a794b9ee3ba4ea0dce5a017674215225c3d`, `260,464` bytes).
  - Post-deploy R2 backup: `hourly/il-timesheet-20261228T051823Z.tar.gz.enc` (`sha256=132f00c34d1e5d65aca4bf3bde6a5af964e7685a591485a152c2be4c380c33de`, `260,416` bytes).
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.9.3/src`.

## 3. Actual Verification Results
- **Web Build & Unit Tests (`cd web && npm run build && npm test`)**: **22/22 PASS (`289.86ms`)** + clean `tsc --noEmit && vite build`, including `v2.9.4 Web Draft Migration Safety` covering Case A (both key enumeration orders + idempotency + exact retry plan), Case B (unique unresolved attendance & directory ops in both `v1` and `v2`, preserving newer `v2` edits and never resurrecting stale `v1` unsent selections, plus grouped logout vaulting), Case C (all storage-failure boundaries: `v2` write failure, `v1` remove failure, restart before cleanup, vault remove failure), and Case D (two-identity isolation on same Site + untouched Build 40–41 unowned drafts + Build 42 vault compatibility), plus all `v2.9.3`/`v2.9.2`/`v2.9.1` regression tests.
- **Backend (`cd backend/server && npm test`)**: **26/26 PASS (`3.70s`)**.
- **Live Browser E2E (`agent-browser` against isolated Fastify + SQLite)**:
  - Seeded coexisting Build 42 stamped `v1` (committed `OP-A` + stale unsent worker C) + newer `v2` (`OP-A` + unreceived `OP-B`) + Identity B's `v2` draft on same Site + unowned Build 40–41 `v1` draft on Site 2.
  - Verified on login: `bannerVisible = true`, `obsoleteV1Removed = true`, `v2Preserved = true`, `staleWCResurrected = false`, `opBIdPreserved = true`, `identityBDraftUntouched = true`, `unownedLegacyS2Untouched = true`.
  - Verified on resume & submit: `idleWritesAfterResume = 0` (zero-loop autosave preserved), `sessionsTotal = 2` (`sessionsForWA = 1`, `sessionsForWB = 1`, zero duplicate of A), `appliedExactOpBSess = true`, `appliedExactOpBAssign = true`, `draftAClearedAfterCommit = true`, `identityBStillUntouched = true`, `unownedLegacyS2StillUntouched = true`.
- **Skipped Checks (per D023 & Web-only hotfix scope)**: No native iOS Swift/Xcode build, Simulator run, or IPA packaging was executed because zero native files were modified and Build 42 (`Telegram #149`) remains the approved iOS release.

## 4. Remaining Owner-Only Actions
1. Refresh `https://il.esma.eu.org` in browser to pick up Web `v2.9.4` (`assets/index-CPmGcvcV.js`).
2. Continue using the already-delivered iOS **v2.9.2 — Build 42** IPA (`Telegram #149`) on iPhone 16 Pro Max (iOS 27.0) — no new iOS install is required.
