# STATE.md — Current Project State

Last updated: 2026-12-31 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M62 — IL Timesheet **v2.11.9 — Web Quick Text Safety Hotfix** (`D069`, Web/Backend-only) — **COMPLETED, VERIFIED ACROSS WEB (`31/31` + CLEAN `tsc --noEmit && vite build`) AND BACKEND (`30/30`), AND DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.11.9`, `schemaVersion: 4`) WITH ZERO-DELTA SQLITE VERIFICATION, INTACT DEC 20–26 PAYROLL BASELINE & TWO INDEPENDENTLY VERIFIED PRE/POST ENCRYPTED R2 BACKUPS. NATIVE iOS REMAINS UNCHANGED AT `v2.11.8 — Build 54` (`Telegram #163`)**.
- **Completed & Verified in M62 (v2.11.9 — Web/Backend PATCH Hotfix)**:
  - **P1 — Scheduled Checkout Protection Parity (`web/src/core/operations.ts`, `web/src/components/AttendanceModals.tsx`)**:
    - Reproduced the `v2.11.8` Web Quick Text defect (`7h30-11h30, IL04` → `0h-1h\n7h30-12h` bypassing heterogeneous checks and emitting destructive delete+create operations).
    - Added the exact Swift-parity guard in `buildQuickTextSaveOps` (matching `AttendanceService.swift:2796–2802`): rejects any non-empty session-count-changing Quick Text edit when an active scheduled checkout exists, regardless of whether equipment and Site metadata are homogeneous, with Vietnamese guidance to use direct session add/edit/delete.
    - Guarded `DayDetailModal.handleQuickTextConfirmTap` so rejected session-count edits fail with the authoritative Vietnamese validation message directly rather than prompting a misleading future-start confirmation dialog first.
    - Preserved explicit whole-day clearing (empty text `""`), unchanged & reordered no-op saves (`0` ops), unrelated session edits preserving scheduled session UUID/end/notes/revision/custody, deliberate unambiguous schedule modification/cancellation in place, ordinary Quick Text workflows without scheduled sessions, and universal confirm-on-submit future-start dialogs across all 5 workflows.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Web/Backend hotfix (`v2.11.9`): see latest commits on `main` (`git log -n 2`).
  - Approved Native iOS Release (**unchanged — zero native files modified, no IPA rebuilt**):
    - `v2.11.8 — Build 54` (`Telegram #163`, commit `4ac31443d380aaf7279426aa36d31b36a31f00f7`).
    - File: `ILTimesheet-unsigned.ipa` (`3,816,718` bytes, SHA-256 `f6b1e3e255752ffa5c28527f5375f4d70bbf7fcd8b89f5c3d791e9d9f0dd84cc`).
    - Next required native iOS release will increment monotonically to Build `55`.
- **Production Audit, Deployment, Independent Pre/Post R2 Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.11.9","schemaVersion":4}` (`minipc-il-timesheet` healthy).
  - Live Web bundle verified: `assets/index-C8R-Okqt.js` (`assets/index-u0J15VKx.css`); unauthenticated `/api/v1/auth/me` and `/api/web/sync/pull` return `401`; `/api/web/auth/session` returns `{"authenticated":false}`.
  - Pre-deploy & post-deploy SQLite audits 100% identical (zero delta): `integrity_check = ok`, `foreign_key_check = 0`, `schemaVersion = 4`, `1` Site, `57` active workers, `40` active equipment, `395` non-deleted sessions (`0` active, `0` scheduled active), `0` open custody assignments, `21` non-voided payments, `latestSeq = 1868`.
  - Read-only Dec 20–26 payroll baseline verified via production `payroll.mjs`: `Gross = 13,919,000 VND`, `Paid = 12,915,000 VND`, `Remaining = 1,004,000 VND` (untouched).
  - **Pre-deploy encrypted R2 backup (independently verified)**:
    - `runId`: `20261230T184405Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20261230T184405Z.tar.gz.enc`
    - `encryptedSha256`: `0409645640497008da27c51ffc63dbed12ba1a5c2c69b3fea1fde238956d1725`
    - `encryptedSizeBytes`: `420,704`
  - **Post-deploy encrypted R2 backup (independently verified)**:
    - `runId`: `20261230T184439Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20261230T184439Z.tar.gz.enc`
    - `encryptedSha256`: `07041365efb0e8c6d271f623dafa1b42fa4c7f293dadd80914a054418e081345`
    - `encryptedSizeBytes`: `420,704`
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.11.8/src`.

## 3. Actual Verification Results
- **Before-Fix Reproduction**: Confirmed `v2.11.9` regression test failed on `v2.11.8` (`AssertionError: Missing expected exception` at `core.test.ts:3277`) when editing `7h30-11h30` (`IL04`) to `0h-1h\n7h30-12h`.
- **Web Unit Tests & Build (`cd web && npm test && npm run build`)**: **31/31 PASS (`298ms`)** + clean `tsc --noEmit && vite build` (`assets/index-C8R-Okqt.js`, `assets/index-u0J15VKx.css`). Verified adding/removing sessions with an active scheduled checkout is rejected for both homogeneous & heterogeneous equipment/Site, whole-day clear (`""`) remains supported, unchanged/reordered saves remain `0`-op no-ops, unrelated session edits leave scheduled session UUID/end/notes/revision/custody untouched, deliberate unambiguous schedule modification/cancellation work in place, and ordinary non-scheduled Quick Text workflows remain unaffected.
- **Backend (`cd backend/server && npm test`)**: **30/30 PASS (`4.21s`)**.
- **Skipped Checks (D023 Fast Iteration)**: No native Swift tests, Xcode build, or IPA packaging were re-run because zero native Swift/iOS files were modified; no redundant browser E2E UI campaign was run for this targeted core validation hotfix.

## 4. Remaining Owner-Only Actions
1. Hard-refresh `https://il.esma.eu.org` (`assets/index-C8R-Okqt.js`) on Desktop & Mobile Safari to pick up the `v2.11.9` Web Quick Text scheduled-checkout guard.
2. Continue using native iOS **`v2.11.8 — Build 54`** (`Telegram #163`) — no IPA reinstall required.
