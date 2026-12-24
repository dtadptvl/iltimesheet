# STATE.md — Current Project State

Last updated: 2026-12-24 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M7 — Final Equipment Assignment Integrity Fix (**v1.0.0 Build 3**) — Backend deployed & verified on MiniPC, all unit/integration/live-SQLite E2E tests passing; pushing Build 3 commit to trigger CI IPA packaging and Telegram delivery.
- **Completed & Verified in M7**:
  - **Server SQLite Schema v2 (`backend/server/src/db.mjs`)**: Enforced `FOREIGN KEY (session_id) REFERENCES attendance_sessions(id)`, added `idx_assignments_session` and partial unique `idx_active_equipment_assignment`, and implemented idempotent v1→v2 rebuild migration quarantining any legacy orphans into `orphaned_equipment_assignments_backup`.
  - **Server Sync Validation (`backend/server/src/sync.mjs`)**: Rejects `equipmentAssignment` pushes whose `sessionId` is missing or not accepted in `attendance_sessions`, whose `workerId`/`equipmentId` disagree with the parent session, whose parent session is deleted (for non-deleted assignments), or whose active custody conflicts with session state or another active assignment — writing zero rows to `equipment_assignments`, `change_log`, or `applied_operations`.
  - **Client Sync Coordination (`Packages/ILTimesheetCore/Sources/ILTimesheetCore/Sync/SelfHostedSyncEngine.swift`)**: Orders closing/returning/deleting mutations before active acquisitions within the same entity type and defers rejected child assignments behind their conflicted parent session so resolving the parent cleanly removes or unblocks both.
  - **Live MiniPC Deployment**: Pre-deploy HMAC-SHA256 R2 backup (`20261224T063701Z`), rollback image tagged (`il-timesheet:rollback` & `il-timesheet:rollback-build2`), `minipc-il-timesheet` rebuilt & healthy (`schemaVersion: 2`, `hasSessionFk: true`, `fkCheck: []`, `integrityCheck: ok`, production DB clean with `0` rows).
  - **Build Number**: Incremented `CURRENT_PROJECT_VERSION` to `3` in `Config/Default.xcconfig` (`MARKETING_VERSION = 1.0.0`, bundle ID `com.dtadptvl.iltimesheet`).

## 2. Repositories, Commits & Build Provenance
- **Previous Build 2 Baseline**: `dtadptvl/iltimesheet@7c8958b` (CI Run `51521988897`, Telegram `message_id: 82`), `dtadptvl/minipc@30ef839`.
- **Build 3 Release Candidate**: Pushing to `dtadptvl/iltimesheet` (`main`) now.

## 3. Actual Test Results
- `npm test` (`backend/server`, real SQLite): **5/5 integration suites PASS** (`659ms`, including Tests A, B, C, D, direct SQLite FK constraint check, and v1→v2 orphan quarantine migration).
- `swift test` (`Packages/ILTimesheetCore`): **25/25 tests PASS** (`0.603s`, zero warnings).
- Real Swift `SelfHostedSyncEngine` ↔ Real Node/Fastify/SQLite HTTP E2E (`liveSQLiteAssignmentIntegrityEndToEnd`): **PASS** (`0.104s`, post-test SQLite assertions: `sessionsCount: 1, assignmentsCount: 1, orphanAssignments: 0, fkCheck: [], integrityCheck: ok`).
- Live MiniPC deployed container Test A/B + HTTPS (`live:200, ready:200, root:404, unauth_pull:401, monitor:200`) + existing services check: **ALL PASS**.

## 4. Remaining Owner-Only Actions (Unverified)
- Physical iPhone 16 Pro Max (iOS 27.0) signing/sideloading of `ILTimesheet-unsigned.ipa` (v1.0.0 Build 3), initial device pairing over Wi-Fi/4G/5G without VPN/Tailscale, offline edit + automatic sync recovery check, per-session edit UI check, Keychain persistence across restarts, and native Share Sheet CSV/XLSX export.
- Optional recommended operational hygiene: copy the recovery passphrase from macOS Keychain (`com.dtadptvl.iltimesheet.dr.passphrase`) into a physical offline backup or password manager so disaster recovery also survives simultaneous loss of both the MiniPC and MacBook Pro.
