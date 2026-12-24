# STATE.md — Current Project State

Last updated: 2026-12-24 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: **COMPLETED & DELIVERED (V1 Self-Hosted Release)**
- **Completed & Verified**:
  - **Cloudflare CLIs & Infrastructure**:
    - Installed & authenticated Node.js `v22.24.0`, `wrangler 4.177.0`, and official `cf v1.4.0` (478 OAuth scopes).
    - Configured Cloudflare Tunnel `5f46d0a2-573b-486f-8fe0-baea46333811` (version 13) preserving all 8 existing routes verbatim and adding `il.esma.eu.org -> http://127.0.0.1:3002`, plus proxied CNAME `il.esma.eu.org`.
    - Created dedicated private Cloudflare R2 bucket `il-timesheet-backups` and bucket-scoped R2 API credentials stored exclusively on `minipc` (`/etc/minipc-secrets/il-timesheet-r2.env`, `0600 root:root`) alongside AES-256 backup encryption passphrase (`/etc/minipc-secrets/il-timesheet-backup.passphrase`, `0600 root:root`).
  - **M1 (`Packages/ILTimesheetCore`)**:
    - Mandatory per-session equipment handover implemented (`startRealTimeSession` requires available equipment, `endRealTimeSession` always returns equipment immediately, bulk check-in supports per-worker equipment with conflict prevention, bulk check-out returns all equipment, historical edits validate equipment temporal overlaps without releasing active custody, comma-separated phantom equipment/site creation blocked).
    - Replaced `GoogleSheetsSyncEngine.swift` with `SelfHostedSyncEngine.swift` (3-phase non-destructive outbox push/pull preserving concurrent in-flight local edits via fresh per-edit `operationId`, skipping conflicted entities from auto-push, reinstall recovery via `since=0`).
    - Shared payroll parity fixture created at `backend/shared/payroll_fixtures.json`.
    - `swift test`: **19/19 tests PASS** locally (`0.317s`) and in CI.
  - **M2 (`backend/server/`)**:
    - Built Node.js 22 + Fastify + `better-sqlite3` (`WAL`, `synchronous=FULL`, `foreign_keys=ON`, partial unique indexes for active equipment and active worker sessions, SHA-256 hashed revocable device tokens, single-use pairing codes, rate limiting, CLI admin tool, non-root Dockerfile).
    - Removed obsolete `backend/google-sheets/`.
    - `npm test`: **3/3 integration test suites PASS** locally (`487ms`, `0 vulnerabilities`) and in CI.
  - **M3 (`App/ILTimesheet/`)**:
    - Removed `GoogleOAuthManager.swift` and all Google Sheets/OAuth/break-retention UI.
    - Added `SelfHostedAuthManager.swift` (Keychain storage, default `https://il.esma.eu.org`), fixed `AppStore.swift` P0-2 concurrency & rapid-mutation follow-up sync, updated `AttendanceTabView`, `WorkersTabView`, `ReportsTabView`, `MainTabView`, `SettingsAndSyncSheet`, `ILTimesheetApp`, `Info.plist`, `Config/Default.xcconfig`, and regenerated `ILTimesheet.xcodeproj` (`plutil -lint: OK`).
  - **M4 (MiniPC Live Deployment & Backups)**:
    - Deployed `minipc-il-timesheet` on `127.0.0.1:3002` (`18.53 MiB / 192 MiB RAM`, `0.00% CPU`, `healthy`).
    - Passed **9/9 live HTTPS E2E checks** from Mac to `https://il.esma.eu.org`: health/live/ready (200), root 404 (no web UI), unauthorized 401, single-use pairing + replay 401, transactional push (9 ops), lost-response retry idempotency (9/9 duplicate), optimistic concurrency conflict rejection, full reinstall pull (`since=0`), live hourly backup + AES-256 encryption + R2 upload, isolated restore directly from R2 (`SHA-256` verified, `PRAGMA integrity_check == ok`, exact row counts), and token revocation + post-revocation 401.
    - Reset production DB to clean empty state (`workers: 0, sessions: 0, payments: 0, activeDevices: 0`), took clean baseline R2 backup (`status.json` `ok: true`), enabled `il-timesheet-backup.timer` (`active`), updated `/srv/minipc/scripts/collect-host-metrics.py`, and verified zero disruption to `minipc-reunion-prod`, `minipc-reunion`, `minipc-server-monitor`, `cloudflared`, `minipc-cloudflare-ddns`, `tailscaled`, `ssh`, and `https://minipc.esma.eu.org`.
    - Preserved owner's local `~/Downloads/Cham_cong_tuan_21-27-12-2026_lam_tron_len.xlsx` untouched.
  - **M5 (CI ARM64 IPA Build, Verification & Telegram Delivery)**:
    - GitHub Actions Run **`51511922680`** on `macos-15` (Xcode 16.4, iOS 18.5 SDK) from exact implementation commit **`209aa23078df6850ef0ce5da6fed14839a0e633d`**: **SUCCESS** (Swift tests + Node/SQLite tests + Simulator Light/Dark screenshots + unsigned ARM64 IPA).
    - Verified IPA (`dist/ILTimesheet-unsigned.ipa`):
      - Display name: `IL Timesheet`
      - Bundle ID: `com.dtadptvl.iltimesheet`
      - Version: `1.0.0` (Build `1`), `MinimumOSVersion: 17.0`
      - `ILServerBaseURL`: `https://il.esma.eu.org` (zero embedded credentials or Google keys)
      - Architecture: `Mach-O 64-bit executable arm64` (non-fat)
      - Signing state: `code object is not signed at all` (unsigned)
      - Size: `1,244,173 bytes` (`1.2 MB`)
      - SHA-256: `34dcd3cb574ef0e9d25a5bda30d0252e19ee14c22da8d58881e19368beb33019`
    - Visually inspected Light & Dark Mode Simulator screenshots (`01_attendance_light.png`, `02_workers_light.png`, `03_payroll_light.png`, `04_reports_light.png`, `05_attendance_dark.png`).
    - Delivered `ILTimesheet-unsigned.ipa` directly to owner's Telegram chat via `telegram.env`: **`ok: true`, `message_id: 81`**, `file_size: 1244173`.

## 2. Branch & Commits
- `dtadptvl/iltimesheet` (`main`):
  - Core migration commit: `e323e193efce9d8a26457d3928223cbb645ca0c1`
  - Final IPA build commit: **`209aa23078df6850ef0ce5da6fed14839a0e633d`** (CI Run `51511922680`)
- `dtadptvl/minipc` (`main`): **`4b3584fa16d943e1ffc9f089f08c8644c75ea06c`**

## 3. Closure of Previous Review Findings
- **P0-1 (Destructive remote sync)**: Closed — Google Sheets clear-then-write removed; replaced by atomic per-op SQLite transactions + `change_log` + `applied_operations`.
- **P0-2 (Local edits lost during sync)**: Closed — `AppStore.syncNow` uses 3-phase prepare/network/merge onto live `db` using per-edit `operationId`; proven by delayed concurrent mutation test.
- **P1-1 (Conflicting records overwritten)**: Closed — conflicted entities skipped during push preparation and rejected by server `baseRevision` check without mutating; proven in Swift, Node, and live HTTPS tests.
- **P1-2 (Phantom equipment/site creation)**: Closed — stable UUID foreign keys only, comma/semicolon guard on code/site creation.
- **P1-3 (Google OAuth/Sheets dependency)**: Closed — 100% removed; replaced by revocable Keychain device tokens against `https://il.esma.eu.org`.

## 4. Remaining / Unverified Physical-Device Items
- Physical iPhone 16 Pro Max (iOS 27.0) signing, sideloading, cellular 4G/5G pairing against `https://il.esma.eu.org`, Airplane Mode offline persistence, and Share Sheet export remain **owner physical-device checks** (see `docs/OWNER_GUIDE.md`).

## 5. Artifact Locations
- Local IPA: `dist/ILTimesheet-unsigned.ipa` (`SHA-256: 34dcd3cb574ef0e9d25a5bda30d0252e19ee14c22da8d58881e19368beb33019`)
- Simulator screenshots: `artifacts/simulator-screenshots/`
- Owner usage & recovery guide: `docs/OWNER_GUIDE.md`
- MiniPC infra repo: `/Users/thienmacgaming/Documents/work/minipc`
