# STATE.md — Current Project State

Last updated: 2026-12-29 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M55 — IL Timesheet **v2.11.2: Backend Rollover Hotfix** (`D062`, Backend-Only) — **COMPLETED, VERIFIED ACROSS BACKEND (`29/29`) AND LIVE UNMODIFIED BUILD 48 SWIFT-TO-FASTIFY/SQLITE E2E ACROSS ALL THREE REAL ROLLOVER PATHS (`timer`, `startup`, `request` — `5/5 PASS` EACH), AND DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.11.2`, `schemaVersion: 4`) WITH PRE/POST ENCRYPTED R2 BACKUPS. NATIVE iOS REMAINS UNCHANGED AT `v2.11.1 — Build 48` (`Telegram #157`)**.
- **Completed & Verified in M55 (v2.11.2 — Backend-Only Hotfix)**:
  - **P1 — Automatic Rollover Recognition Across All Production Execution Paths (`backend/server/src/sync.mjs`, `backend/server/src/app.mjs`)**:
    - Added shared `isAutomaticDayRolloverSessionProvenance` and `isAutomaticDayRolloverAssignmentProvenance` predicates recognizing all three production rollover execution paths (`system-day-rollover` from requests, `system-scheduled-checkout` from the autonomous 15s timer, and `system-startup-reconcile` from backend startup) and remaining compatible with existing Build 47/48 change-log entries without rewriting history.
    - Verified BOTH allowlisted rollover actor AND exact rollover payload semantics (`state === 'incomplete'`, `endMinute === null`, `validationIssue === AUTO_DAY_ROLLOVER_VALIDATION_ISSUE`, `scheduledEndMinute == null`, `scheduledCheckoutExecutedAt == null`, `!deletedAt`, strictly 1 post-`baseRevision` `change_log` entry, and prior `baseRevision` entry if present was `active` & unreturned for sessions; `releaseReason === 'auto_day_rollover'`, `returnedAt != null`, `!deletedAt`, prior entry unreturned, and matching `linkedParent.equipmentId` for companion equipment assignments), ensuring an actor ID alone can NEVER authorize an unrelated system overwrite (`auto_orphan_release`, autonomous `system-scheduled-checkout` completions, or synthetic system mutations).
    - Recorded exact rollover provenance actor (`[system-scheduled-checkout]` / `[system-startup-reconcile]` / `[system-day-rollover]`) in `scheduled_checkout_audit` (`reconciled_offline_after_rollover`).

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Backend hotfix (`v2.11.2`): see latest `git log` on `main` (backend-only diff in `backend/server/src/{sync,app}.mjs` and `backend/server/test/server.test.mjs`).
  - **Approved Native iOS Release (Unchanged)**: **`v2.11.1 — Build 48`** (`Telegram #157`, commit `85002261709dca9183d0ed5a18aceb6c8b5cdcca`, `ILTimesheet-unsigned.ipa`, `3,705,354` bytes, SHA-256 `7e3d0a94bc5922386a3911b405eb4422fc38c9e3a2665ca61129aad546206937`). No Build 49 was compiled, packaged, or distributed.
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.11.2","schemaVersion":4}`.
  - Live Web bundle verified: unchanged `assets/index-BvXvKxGz.css`, `assets/index-BgyxOwL9.js`; unauthenticated `/api/web/auth/session` returns `{"authenticated":false}`.
  - Pre-deploy & post-deploy DB audits 100% identical: `integrity_check = ok`, `foreign_key_check = 0`, `schemaVersion = 4`, `1` active Site, `50` active workers, `35` active equipment, `310` non-deleted sessions (`26` live active sessions on `2026-12-29`, `0` scheduled active), `26` open assignments, `0` inconsistent active sessions without open custody, `22` payments, `2` active paired devices, `changeLogSeq = 1468`, `0` `scheduled_checkout_audit` rows, `0` historical `system-%` change-log entries — zero unintended mutations.
  - Pre-deploy encrypted R2 backup: `hourly/il-timesheet-20261229T062709Z.tar.gz.enc` (`sha256=7752370f0343498ef7c509a8cf921944bf5500f7c898f6db0714182e638436c2`, `328,224` bytes).
  - Post-deploy encrypted R2 backup: `hourly/il-timesheet-20261229T062737Z.tar.gz.enc` (`sha256=ec1975550cf5c9e42c725bff47e2c116c4d8a52d47a10561537c91fabe9fd225`, `328,208` bytes).
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.11.1/src`.

## 3. Actual Verification Results
- **Pre-Fix Reproduction (against Build 48 baseline)**:
  - Real autonomous timer rollover (`device_id: "system-scheduled-checkout"`) and real backend startup rollover (`device_id: "system-startup-reconcile"`) both rejected valid offline scheduled-checkout pushes with `conflict` (`same_record_revision`) for both `session` and `equipmentAssignment`.
- **Backend Integration Suite (`cd backend/server && npm test`)**: **29/29 PASS (`4.06s`)** — including new `v2.11.2 Backend Rollover Hotfix` verifying real autonomous timer rollover (Case A, including untouched next-day assignment on same equipment + lost-response retry), real backend stop+restart startup rollover (Case B), request-triggered rollover (Case C), historical rollover provenance compatibility, and strict negative non-rollover system guards (Case D: non-rollover `incomplete`, `auto_orphan_release`, autonomous `system-scheduled-checkout` completion at `16:00` vs `17:00`, plus all Build 48 Case F guards).
- **Live Unmodified Build 48 Swift-to-Fastify/SQLite E2E (`swift test --filter ScheduledCheckoutTests` across `timer`, `startup`, and `request` server modes)**: **5/5 PASS in all 3 modes** (`timer: 0.198s`, `startup: 0.164s`, `request: 0.146s`) — verified pre-client rollover (`PRE_CLIENT_TIMER_ROLLOVER` / `PRE_CLIENT_STARTUP_ROLLOVER`), real Swift-generated wire payloads, restart + lost-response identical-`operationId` retry, exact `17:00` (`1020`) end time, `270,000 VND` payroll, stripped transient auth in SQLite, `auto_day_rollover` preserved at `rev 2`, and `reconciled_offline_after_rollover` audit rows distinguishing `[system-scheduled-checkout]`, `[system-startup-reconcile]`, and `[system-day-rollover]`.
- **Skipped Checks (per D023 & Backend-Only Policy)**: No native iOS build, IPA packaging, XCUITest suite, or Web rebuild was performed because zero native iOS or Web files were modified.

## 4. Remaining Owner-Only Actions
- None required for this backend hotfix (`https://il.esma.eu.org` is already live on `v2.11.2`; native iOS continues running approved **`v2.11.1 — Build 48`**, Telegram `#157`).
