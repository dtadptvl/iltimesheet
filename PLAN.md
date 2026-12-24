# PLAN.md — IL Timesheet Self-Hosted Migration, Integrity Repairs & Equipment Handover Plan

## 1. Objective & Scope
Migrate IL Timesheet V1 from Google Sheets to a self-hosted **MiniPC Docker + SQLite** backend exposed via **Cloudflare Tunnel (`https://il.esma.eu.org`)**, close all independent review P0/P1 findings, and update the attendance/equipment workflow to mandatory per-session equipment handover — while preserving all working Vietnamese SwiftUI views, exact integer payroll engine, reporting, Excel/CSV exports, backup/restore, CI ARM64 IPA packaging, and Telegram delivery.

### Superseded Scope (Removed in this Migration)
- Google Sheets backend, bidirectional sheet editing, Google OAuth (`ASWebAuthenticationSession`), and Google Sheets/Drive API dependencies.
- Retaining equipment across breaks / optional equipment return on check-out.
- Tailscale Serve for iPhone application connectivity (replaced by Cloudflare Tunnel `https://il.esma.eu.org` so the iPhone app works on Wi-Fi/4G/5G without VPN/Tailscale; Tailscale retained for SSH/infra admin only).

## 2. Architecture & Target Environment
- **Server (`minipc`)**: Intel Core i3-7100, 7.7 GiB RAM, Debian 13, existing Docker stack (`minipc-server-monitor`, `minipc-reunion-prod`, `minipc-reunion`, `cloudflared`, `minipc-cloudflare-ddns`).
- **Backend Service (`backend/server/` in `dtadptvl/iltimesheet`)**:
  - Node.js 22 LTS + Fastify + `better-sqlite3` (`WAL`, `synchronous=FULL`, `foreign_keys=ON`, `busy_timeout=5000`).
  - Independent Docker container `minipc-il-timesheet` bound strictly to `127.0.0.1:3002`, persistent SQLite volume at `/srv/minipc/il-timesheet/data/il_timesheet.db`, non-root `node` user, `no-new-privileges`, `cpus: 0.5`, `mem_limit: 192m`, bounded `json-file` logging (`10m x 3`), healthcheck (`/health/ready`).
  - Public HTTPS via existing **Cloudflare Tunnel** (`5f46d0a2-573b-486f-8fe0-baea46333811`) at **`https://il.esma.eu.org`**.
  - Auth: Single-operator revocable per-device bearer tokens (SHA-256 hashed in SQLite, stored in iOS Keychain) paired via single-use short-lived pairing codes generated on the server CLI.
  - Sync Protocol: Transactional per-operation idempotent outbox (`POST /api/v1/sync/push` + `GET /api/v1/sync/pull?since=<seq>`) with `applied_operations(operation_id)` deduplication, optimistic `baseRevision` conflict detection, and SQLite partial unique indexes preventing active equipment or active worker double-booking.
- **Infrastructure (`dtadptvl/minipc`)**:
  - `il-timesheet/compose.prod.yaml`, `il-timesheet/README.md`, `scripts/r2-s3-client.py`, `scripts/backup-il-timesheet.sh`, `scripts/restore-il-timesheet.sh`, `systemd/il-timesheet-backup.{service,timer}`, AES-256-CBC encrypted **Cloudflare R2** (`il-timesheet-backups`) replication with bucket-scoped credentials, and additive monitoring in `scripts/collect-host-metrics.py`.
- **iOS Application (`Packages/ILTimesheetCore` + `App/ILTimesheet`)**:
  - Removed `GoogleOAuthManager` & `GoogleSheetsSyncEngine`; added `SelfHostedAuthManager` (Keychain) and `SelfHostedSyncEngine` (non-destructive 3-phase outbox sync preserving concurrent local edits made during in-flight sync and flushing rapid consecutive edits).
  - Updated `AttendanceService`, `AttendanceTabView`, `WorkersTabView`, `ReportsTabView`, and `SettingsAndSyncSheet` for mandatory per-session equipment handover and self-hosted pairing/sync.

## 3. Milestones & Completion Status
- **M0 — Discovery, SSH & Cloudflare CLI Auth, Project Memory**: **Completed & Verified**.
- **M1 — Revised Equipment Workflow & Outbox Sync Engine (`Packages/ILTimesheetCore`)**: **Completed & Verified** (19/19 Swift Testing tests passing, including shared payroll parity fixture, Worker A handover acceptance scenario, concurrent delayed-sync test, lost-response idempotency test, P1-1 conflict skip test, reinstall recovery, 401 revocation, and 300-worker scale).
- **M2 — Self-Hosted MiniPC Backend (`backend/server/`)**: **Completed & Verified** (3/3 Node/Fastify + SQLite integration suites passing with 0 vulnerabilities).
- **M3 — Native SwiftUI App Updates (`App/ILTimesheet/`)**: **Completed & Verified** (zero Google OAuth/Sheets or break-retention references remaining; `ILTimesheet.xcodeproj` regenerated and linted).
- **M4 — MiniPC Production Deployment, Cloudflare Tunnel, R2 Encrypted Backups & Live Verification**: **Completed & Verified** (9/9 live HTTPS E2E checks against `https://il.esma.eu.org`, live hourly encrypted R2 backup & isolated R2 restore verified, clean production DB initialized, Server Monitor collector updated, pre/post regression checks green across all existing services).
- **M5 — Git Push Both Repos, Final CI ARM64 IPA Build & Telegram Delivery**: **Completed & Verified** (`dtadptvl/minipc@4b3584f`, `dtadptvl/iltimesheet@209aa23`, CI Run `51511922680` SUCCESS, Telegram `message_id: 81`).
- **M6 — Final Integrity Repairs & Release Candidate (Build 2)**: **Completed & Verified** (`dtadptvl/minipc@30ef839`, `dtadptvl/iltimesheet@7c8958b`, CI Run `51521988897` SUCCESS, Build `2` IPA SHA-256 `75ebe74c6e8abde616c108a2f9f7fa1e28647084bac7d8655ba3cf4f2a7d3037`, Telegram `message_id: 82`).
  - P1-A: Direct per-session historical editor (`EditSingleSessionSheet`) + multi-equipment preservation & ambiguity guard in `saveDaySessionsFromText` + consistent `EquipmentAssignment` history sync.
  - P1-B: Non-stalling `SyncCoordinator` removing 3-pass stall limit, adding bounded exponential backoff (`5s–120s`) for backend outage recovery without `NWPathMonitor` changes, single-worker serialization, and permanent stop on 401/conflicts.
  - P1-C: Typed cross-record conflict model (`same_record_revision`, `business_rule_cross_record`, `rejected_local_creation`, `invalid_remote_payload`) on backend + client, valid-only resolution choices, orphan assignment cleanup, and audit preservation.
  - P1-D: Independent off-MiniPC disaster recovery via macOS Login Keychain + Encrypt-then-MAC HMAC-SHA256 verification + bucket-scoped R2 least-privilege verification + Build `2` unified versioning (`Config/Default.xcconfig`).
- **M7 — Final Equipment Assignment Integrity Fix (Build 3)**: **Completed & Verified** (`dtadptvl/iltimesheet@f839d25`, `dtadptvl/minipc@30ef839`, CI Run `51528524630` SUCCESS, Build `3` IPA SHA-256 `8a72ecea0b03e100575f1df7a7bb924daa54ad9acaa325dfe3959c801c5f173b`, Telegram `message_id: 83`).
  - Enforced SQLite v2 `FOREIGN KEY (session_id) REFERENCES attendance_sessions(id)` + partial unique active custody index + safe v1→v2 orphan quarantine migration in `backend/server/src/db.mjs`.
  - Added strict parent-session & semantic consistency validation for `equipmentAssignment` pushes in `backend/server/src/sync.mjs`.
  - Added release-before-acquisition handover batch ordering and dependent child assignment rejection handling in `SelfHostedSyncEngine.swift`.
  - Verified Tests A, B, C, D + real Swift-to-SQLite live E2E + live MiniPC schema v2 deployment + Build `3` unsigned ARM64 IPA delivered via Telegram.
- **M8 — Production Data Import & Worker Name Capitalization UX (Build 4)**: **Completed & Verified** (`dtadptvl/iltimesheet@6ac4f38`, CI Run `51538195146` SUCCESS, Build `4` IPA SHA-256 `50cc6c66ec1f40829ee70261e5ef4c4437c18688e1b5d9b1d38911142f7c0929`, Telegram `message_id: 84`).
  - Imported owner's production December 2026 attendance dataset via the supported HTTPS sync API (`POST /api/v1/sync/push`) with pre- and post-import HMAC-SHA256 encrypted R2 backups, reusing existing unambiguous worker profile, preventing duplicates, preserving unresolved start-only sessions (`incomplete`, no fabricated equipment/sites/payments), verifying exact payroll reconciliation and incremental sync delivery, and immediately revoking the temporary import token.
  - Added native `.textInputAutocapitalization(.words)` + Vietnamese paste/save normalization across all worker full-name fields (`WorkerEditorSheet` and `AddAttendanceSheet` inline creation) with synthetic regression coverage, bumping `CURRENT_PROJECT_VERSION` to `4`.
- **M9 — Active Session Semantics Correction & Local Xcode First Workflow (Build 5)**: **Completed & Verified (Local Xcode 26.3)**
  - Audited live production DB and converted ONLY the 14 remaining still-unresolved Dec 24 start-only sessions to `.active` via `POST https://il.esma.eu.org/api/v1/sync/push` (`seq 71 -> 85`, preserving the 1 session already completed by the owner, pre/post HMAC-SHA256 R2 backups `20261224T085031Z` and `20261224T085042Z`, idempotent replay verified, temporary token revoked).
  - Updated `SessionTextParser`, `AttendanceService`, `PayrollEngine`, `ReportingEngine`, `AttendanceTabView`, `WorkersTabView`, and `PayrollTabView` so active start-only sessions show green `Đang làm`, actual start time, checkout + custom checkout time + bulk checkout (including unknown-equipment imported sessions), zero missing-end-time error warnings, and strict preservation of mandatory equipment on new real-time check-ins and historical `.incomplete` semantics.
  - Adopted permanent **Local Xcode First** workflow (Xcode 26.3, incremental `build/DerivedData` in `scripts/build_unsigned_ipa.sh`, GitHub Actions as CI/fallback only) and built Build `5` unsigned ARM64 IPA locally.
