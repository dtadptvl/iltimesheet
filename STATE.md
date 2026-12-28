# STATE.md — Current Project State

Last updated: 2026-12-28 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M47 — IL Timesheet **v2.9.3: Web Recovery Isolation Hotfix** (`D054`, Web & Backend Only; Native iOS remains unchanged at approved **v2.9.2 — Build 42**) — **COMPLETED, VERIFIED ACROSS BACKEND (26/26) + WEB (21/21 + CLEAN BUILD) + LIVE ISOLATED FASTIFY+SQLITE BROWSER FAILURE-INJECTION E2E ACROSS TWO IDENTITIES ON THE SAME SITE, DEPLOYED LIVE AT `https://il.esma.eu.org` WITH PRE/POST ENCRYPTED R2 BACKUPS**.
- **Completed & Verified in M47 (v2.9.3 — Web Recovery Isolation Hotfix)**:
  - **P1 — Strict Per-Identity Draft & Vault Ownership (`web/src/core/checkInDraft.ts`, `AttendanceView.tsx`, `AttendanceModals.tsx`)**:
    - Scoped live Web drafts under `il_checkin_draft_v2_<operatorScopeId>_<siteId>` so two identities sharing a browser and Site never collide, overwrite, read, vault, or delete each other's drafts or unresolved operations.
    - Scoped `loadWebCheckInDraft`, `saveWebCheckInDraft`, `clearWebCheckInDraft`, `clearAllWebCheckInDrafts`, `countUnresolvedDraftsAcrossSites`, `vaultUnresolvedWebOperationsOnLogout`, and `restoreAndReconcileVaultedUnresolvedOps` strictly to provably owned records (`v2_<scope>_*` and Build 42 identity-stamped `v1_*` where `operatorScopeId === scope`).
    - Never deletes the only recoverable copy of an unresolved operation before its replacement (encrypted vault or restored live draft) is durably persisted.
  - **Safe Authentication Expiration, Explicit Logout & Modal Cleanup (`web/src/App.tsx`, `web/src/components/LoginScreen.tsx`)**:
    - Explicit logout (`mode: 'explicit_logout'`) halts and reports an accurate error if vault persistence or cleanup fails.
    - Involuntary session expiration (`401`, `mode: 'session_expired'`) respects expiration immediately (clears auth state, CSRF token, in-memory recovery key, dataset, and open Settings modal/connection report), vaults every Site that can be encrypted, removes plaintext ONLY for safely vaulted or ordinary-only owned Sites, retains strictly `scope`-isolated plaintext for any failed Site, and displays a non-sensitive generic notice (`data-testid="login-session-notice"`, zero worker names/CCCD) on `LoginScreen`.
    - Post-login recovery reconciles BOTH encrypted `il_web_unresolved_recovery_v1_<scope>_*` vaults AND any `scope`-owned live drafts surviving prior vault/cleanup failures across all Sites.
  - **Build 40–42 Compatibility**:
    - Build 42 encrypted vaults remain 100% compatible; Build 42 identity-stamped `v1` drafts migrate safely to `v2` only when their matching `operatorScopeId` authenticates.
    - Legacy Build 40–41 unowned `v1` drafts (lacking `operatorScopeId`) are preserved untouched without exposing contents, silently adopting ownership, or enabling unsafe replay (read-only `countUnownedLegacyDrafts`).
  - **Native iOS Unchanged**: Approved native iOS **v2.9.2 — Build 42** (`Telegram #149`) is completely untouched; no Build 43 IPA was produced.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Approved Native iOS Release (**v2.9.2 — Build 42**, unchanged):
    - Published implementation commit: `7eabaf795d7f36b9b2cd3b8be590f2deef5d016d` (provenance commit `47031c49ed44827b2612057427d9399fd5d0beed`)
    - Build provenance clarification: Local pre-push commit `8287c14cffaad79a0fb68989afbc5ebcdbac77d1` (recorded in Build 42 IPA caption & `Config/releases.json`) and published commit `7eabaf795d7f36b9b2cd3b8be590f2deef5d016d` have **100% byte-identical Git tree `23c9230765f1d6abe32c26b6134dedae78b9ba3c`** and identical parent `e8dd376414a0f464ec676b1b22cef146e68c6bca`, author, and timestamp (differing solely by a trailing newline in the GitHub API-created commit message).
    - Delivered IPA (Telegram `#149`): `ILTimesheet-unsigned.ipa` (`2.9.2` / Build `42`, `3,358,343` bytes, SHA-256 `74007d1c979cc8fad01961a42323d8d5b8d6618582747d12cc2d008c4bdd8db3`).
  - **Current Web/Backend Release (`v2.9.3 — Web Recovery Isolation Hotfix`)**: committed & pushed on `main` (see latest `git log`).
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.9.3","schemaVersion":3}`.
  - Live Web bundle verified: `assets/index-DRsPcG_X.css`, `assets/index-DTVXZ-iG.js`; unauthenticated `/api/web/auth/session` returns `{"authenticated":false}` (zero recovery key leak).
  - Pre-deploy (11:50 VN) & post-deploy (11:54 VN) DB audits 100% identical: `integrity_check = ok`, `foreign_key_check = []`, `39` active workers, `33` active equipment, `3` active sessions with `3` matching open locks, `21` active payments totaling `12,915,000 VND`, completed minutes (`2026-12-23`: 1,485m, `2026-12-24`: 8,115m, `2026-12-25`: 10,110m, `2026-12-26`: 9,495m, `2026-12-27`: 10,785m, `2026-12-28`: 20 sessions / 4,770m).
  - Pre-deploy R2 backup: `hourly/il-timesheet-20261228T045046Z.tar.gz.enc` (`sha256=e6b6be7155203d9d26d032add435a750f2d53fee0c19813d4d969d0552252b56`, `258,768` bytes).
  - Post-deploy R2 backup: `hourly/il-timesheet-20261228T045450Z.tar.gz.enc` (`sha256=4030669bd2468ab9c455e033e3ca39a45f540a723581462fc5888a53c5ac63a9`, `258,768` bytes).
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.9.2/src`.

## 3. Actual Verification Results
- **Backend (`cd backend/server && npm test`)**: **26/26 PASS (`3.62s`)**.
- **Web Build & Unit Tests (`cd web && npm run build && npm test`)**: **21/21 PASS (`0.29s`)** + clean `tsc --noEmit && vite build`, including `v2.9.3 Web Recovery Isolation` covering Case A (session expiry + vault-write failure), Case B (same Site two identities), Case C (all 5 interrupted migration boundaries), and Build 40–42 compatibility.
- **Live Browser Failure-Injection E2E (`agent-browser` against isolated Fastify + SQLite across 2 identities sharing `Trịnh Xá`)**:
  - Preserved autosave: `idleWritesAfterOpen = 0`, `writesAfter2Selects = 2`, `writesAfter1500msIdle = 2`.
  - Case A (A submits op `651328DE-AA72-4784-A1B1-E532B1A15892`, vault write fails via `QuotaExceededError`, server expires A's session → `401`): `returnedToLoginImmediately = true`, `noticeShown = true`, `noticeLeaksWorkerName = false`, `scopedDraftAPreservedIntact = true`, `vaultANotWrittenDueToInjectedFail = true`.
  - Case B (B logs into same Site, creates unresolved op `74A18DBE-3ECA-4560-9242-24D7BD3D509B`, logs out & re-logs in): `bSeesNoBannerFromA = true`, `aDraftStillUntouchedByBLogout = true`, `bVaultCreated = true`, `bPlaintextCleared = true`, `bOnlyHasWorkerB = true`, `bOpIdMatches = true`.
  - Case A recovery (A logs back in & replays): `aBannerVisible = true`, `aOpIdPreserved = true`, `bVaultStillIntactDuringALogin = true`, `sessionsTotal = 1`, `assignmentsTotal = 1`, `appliedExactAOpId = true`, `bVaultStillUntouchedAfterAComplete = true`.
- **Skipped Checks (per D023 & Web-only hotfix scope)**: No native iOS Swift/Xcode build, Simulator run, or IPA packaging was executed because zero native files were modified and Build 42 (`Telegram #149`) remains the approved iOS release.

## 4. Remaining Owner-Only Actions
1. Refresh `https://il.esma.eu.org` in browser to pick up Web `v2.9.3` (`assets/index-DTVXZ-iG.js`).
2. Continue using the already-delivered iOS **v2.9.2 — Build 42** IPA (`Telegram #149`) on iPhone 16 Pro Max (iOS 27.0) — no new iOS install is required.
