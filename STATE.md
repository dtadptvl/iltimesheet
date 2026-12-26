# STATE.md — Current Project State

Last updated: 2026-12-26 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M26 — IL Timesheet **v2.5.1 — Build 22**: Sync Safety & Session Duration Refinement (`D032`) — **COMPLETED, VERIFIED, DEPLOYED LIVE AT `https://il.esma.eu.org`, PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M26 (v2.5.1 — Build 22)**:
  - **P1 — Prevent Legacy Clients (Build ≤20) From Merging Cross-Site Equipment (`HTTP 426 Upgrade Required`)**:
    - Enforced the `independent_sites` capability on BOTH `POST /api/v1/sync/push` and `GET /api/v1/sync/pull` in [app.mjs](backend/server/src/app.mjs) (checked via `X-IL-Capabilities`, `query.capabilities`, or `body.capabilities`).
    - Incompatible clients without `independent_sites` receive HTTP `426` (`error: "upgrade_required"`, clear Vietnamese upgrade prompt) rather than `401`/`403`, preventing legacy global-code reconciliation from merging cross-Site cameras while preserving pairing credentials, local records, and pending offline mutations.
    - Updated [SelfHostedSyncEngine.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Sync/SelfHostedSyncEngine.swift) to advertise `X-IL-Capabilities: shift_schedules,independent_sites` on every authorized request (and `capabilities=shift_schedules,independent_sites` on pull) and handle `426` via `SyncError.upgradeRequired(String)` (`isPermanentAuthFailure == false`, `isTransientRetryable == false`).
  - **P1 — Protect Site Ownership During Offline Synchronization**:
    - Fixed [SelfHostedSyncEngine.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Sync/SelfHostedSyncEngine.swift) `executeNetworkRoundTrip` so upgraded legacy snapshots requiring `backfillSiteOwnership=1` run a **pull-only** backfill pass FIRST (deferring pending pushes until authoritative `siteId`s are applied onto both unprotected and protected-pending local workers/equipment while preserving offline edits, active sessions, and equipment custody, and refreshing pending `operationId`s), then automatically push those mutations with recovered `siteId`s on Pass 2 via `SyncCoordinator` / `synchronize`.
    - Hardened [sync.mjs](backend/server/src/sync.mjs) with server-side Site-ownership invariants for `worker` and `equipment`: existing assigned records (`existingSiteId !== null`) never lose their authoritative Site when a stale payload sends `siteId: null` or omits `siteId` (server preserves `existingSiteId`), attempts to move an established Site-local record to a different Site are rejected with `conflict` (`business_rule_cross_record`), and genuinely unassigned legacy records (`existingSiteId === null`) still allow valid initial Site assignment.
  - **Refined Attendance Session Display (iOS & Web)**:
    - Updated [AttendanceTabView.swift](App/ILTimesheet/Views/AttendanceTabView.swift), [AttendanceView.tsx](web/src/views/AttendanceView.tsx), [index.css](web/src/index.css), and [App.tsx](web/src/App.tsx):
      - **Completed session rows**: `17h–20h • 3h` (primary time range + `•` + static secondary duration in compact Vietnamese format `3h`, `3h05p`, `45p` + camera code on the same row).
      - **Active session rows**: `17h • 1h` (static primary start time, redundant green dot before the session time and redundant `Đang làm` label removed while keeping the worker-name status dot, and subtle opacity-only pulsing green treatment applied solely to the live elapsed duration — respecting `@Environment(\.accessibilityReduceMotion)` on iOS and `prefers-reduced-motion: reduce` on Web, zero layout shift, stopping immediately upon checkout).
      - Preserved adaptive 1-session horizontal vs multi-session vertical actions, wrapping worker identity, totals/wages, amber 8h lightning indicator (`⚡`), docked bottom action bars, and zero Site labels on ordinary daily cards.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.5.0`, Build `21`): `10a6ed2a846b930f18082e41c09db60d81e985a5`
  - **Current delivered release (`v2.5.1`, Build `22`) implementation commit**: `d2a60a996de62fba82e67716ce7faef5e74487f9`
- **Local Xcode 26.3 v2.5.1 (Build 22) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.5.1`** / **`22`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,356,837 bytes` (`2.25 MiB`)
  - SHA-256: `64fc17b70b21c29aeb64e35c296203fec2d8ba9682a4c9ce2943b32b7d9b4622`
- **Telegram Delivery**:
  - **v2.5.1 — Build 22 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 104`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2356837`).
- **Production Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL: `https://il.esma.eu.org` (`{"ok":true,"db":"ok","service":"il-timesheet","version":"2.5.1","schemaVersion":3}`)
  - SQLite health: `integrity_check = ok`, `foreign_key_check = []`, `sites: 1`, `workers: 23`, `equipment: 20`, `activeSessions: 5`, `latestSeq: 600` (all live production records & active sessions preserved verbatim).
  - Pre-deployment encrypted R2 backup: `hourly/il-timesheet-20261226T042728Z.tar.gz.enc` (`142,224` bytes, SHA-256 `369a33aa8ecf6c123d74e1b8f7dcdf9952f92a885b1460bc03ba5fc8fc07fa9c`).
  - Post-deployment encrypted R2 backup: `hourly/il-timesheet-20261226T042826Z.tar.gz.enc` (`142,224` bytes, SHA-256 `2814033a6badc61721e1da5f39ba057042b72f13866332bc1f92049f1252eb93`).
  - Rollback path: pre-v2.5.1 backend & web bundle preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.5.0/` alongside encrypted SQLite backups on MiniPC & Cloudflare R2.
- **Passcode Rotation Procedure (No Rebuild Required)**:
  - Run on MiniPC: `printf '%s' '<new_passcode>' | docker exec -i minipc-il-timesheet node src/cli.mjs hash-passcode > /srv/minipc/il-timesheet/secrets/web_passcode.hash && chmod 600 /srv/minipc/il-timesheet/secrets/web_passcode.hash`.

## 3. Actual Verification Results
- **Backend SQLite, Sync & Capability Tests** (`cd backend/server && npm test`): **13/13 PASS** (`1.32s`) — including `v2.5.1 Build 22: Legacy client 426 capability gate & server-side Site-ownership protection` (verifying `426` on push & pull without `independent_sites`, valid token preservation via `/api/v1/auth/me`, preservation of authoritative `siteId` against `siteId: null`, conflict rejection on cross-Site move attempts, and valid initial assignment for genuinely unassigned legacy records).
- **Swift Core Tests** (`swift test --package-path Packages/ILTimesheetCore`): **56/56 PASS** (`0.730s`) — including `v2.5.1 Build 22: Pull-before-push Site ownership backfill preserves offline edits & active custody, 426 upgrade error preserves credentials, and session duration formatting` (verifying Pass 1 pull-only `backfillSiteOwnership=1` before Pass 2 push with recovered `siteId` and `X-IL-Capabilities`, non-auth `SyncError.upgradeRequired` preserving pairing & pending queue, and session display formatting).
- **Web TypeScript Core Tests & Production Vite Build** (`cd web && npm test && npm run build`): **5/5 PASS** (`0.203s`) + clean `tsc --noEmit && vite build` (`index-VEv67PRo.js` `106.39 kB` gzip, `index-DT-3km77.css` `8.03 kB` gzip, `sourcemap: false`).
- **Live Production HTTPS Verification (`https://il.esma.eu.org`, read-only)**: `/health/ready` → `200` (`version: "2.5.1"`, `db: "ok"`, `schemaVersion: 3`), `GET /` → `200`.
- **Intentionally Skipped (D023)**: XCUITest, Simulator recordings/screenshots, comprehensive UI automation suites, and GitHub Actions waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.5.1 (Build 22)** (`ILTimesheet-unsigned.ipa`) over the existing paired installation on **iPhone 16 Pro Max (iOS 27.0)** without reinstalling or re-pairing; verify:
  1. Existing pairing, local records, active sessions, and `Trịnh Xá` Site ownership sync cleanly immediately on launch.
  2. Completed session rows display `17h–20h • 3h` (primary range, static secondary duration, camera code) and active session rows display `17h • 1h` (static start time, no redundant session green dot, subtle pulsing green duration only, stopping immediately upon checkout).
  3. Same session row display verified on desktop & mobile Web at `https://il.esma.eu.org`.
