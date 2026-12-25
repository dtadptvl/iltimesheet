# AGENTS.md — Working Contract for IL Timesheet

## 1. Product Context
- **Application**: **IL Timesheet V2** (`2.0.0`) — native iOS SwiftUI shift-first workforce attendance, per-session equipment handover, weekly payroll, and reporting application built with a cohesive `ui-ux-pro-max`-guided design system (`App/ILTimesheet/DesignSystem/DesignSystem.swift`, `design-system/il-timesheet/MASTER.md`, `tokens.json`).
- **Shift-First Model**: Primary operational unit is the shift (`Ca sáng` 07:30–11:30, `Ca chiều` 13:00–17:00, `Ca tối` durable per-date synchronized `ShiftScheduleConfig` with full +4h suggested end time including overnight schedules crossing midnight such as `20:30–00:30 (+1 ngày)`), backed by existing `AttendanceSession` records (`shift: WorkShift?`, `shiftDate: WorkDate?`) and SQLite `shift_schedules` (schema v3, backward-compatible with Build 8 via pull capability negotiation and Build 8→10 `backfillShiftSchedules=1` recovery) without introducing a competing attendance database. Standard 4-hour duration is a reference for automatic adjustments (early/late arrival, early/late departure, internal unpaid breaks across midnight, formatted with unified compact Vietnamese half-hour notation `0.5h`/`1.5h`/`2h10p` and omitted when zero) without double-subtraction or penalizing non-participating workers; daily payroll strictly remains exact completed minutes aggregated by calendar `workDate` across all shifts and Sites (`<8h` 25,000 VND/h, `>=8h` 30,000 VND/h, rounded up to 5,000 VND). Actual checkout times are strictly enforced `<= now` (minute-level in `Asia/Ho_Chi_Minh`) across domain and UI. Historical dates auto-select unified `Cả ngày` view (`Hoàn tất` / `Đang làm` / `Chưa chốt giờ`), stale previous-day active sessions never block today's check-ins (automatically transitioning to `.incomplete` without fabricating end times while protecting genuine overnight evening shifts), historical equipment-time overlaps support explicit operator confirmation (`Vẫn cấp máy`) with audit trail, active equipment supports explicit transfer without fabricating checkout times, worker & equipment deletion are soft-deletes preserving all historical payroll/reports, default Site is `Trịnh Xá` (configurable in Settings), UI wording uses `Site`, `Giao máy`, and camera icons (`camera.fill`), and time pickers use 5-minute increments (`DSFiveMinuteTimePicker`) without silently rounding untouched exact timestamps.
- **Language & Appearance**: Plain, non-technical Vietnamese UI throughout (`Asia/Ho_Chi_Minh` timezone — never exposing internal terms like SQLite/Revision/Mutation/Outbox in daily flows), native Light Mode and Dark Mode, single brand primary blue (`#2563EB` / `#3B82F6`), semantic status pills, flat minimal deep-navy app icon with a white clock + checkmark (no text).
- **Operator Model**: Single operator (the product owner). Workers do not install or log into the app. All attendance edits occur inside the iPhone app.
- **Backend**: Independent Dockerized **self-hosted backend on the owner's MiniPC** (`Node.js 22 / Fastify + better-sqlite3 WAL` as the authoritative database on `127.0.0.1:3002`), exposed via the existing **Cloudflare Tunnel** at **`https://il.esma.eu.org`** (works over ordinary Wi-Fi/4G/5G with no VPN/Tailscale needed on iPhone; Tailscale retained for SSH/infra admin only), with **revocable per-device bearer token authentication** stored in iOS Keychain. Zero Google Sheets / Google OAuth / Google Drive API runtime dependencies. CSV and XLSX exports remain available via iOS Share Sheet.
- **Off-Site Backups**: Hourly SQLite-consistent online backups (`better-sqlite3` `db.backup()`) stored locally under `/mnt/data/minipc-backups/il-timesheet/automated/` and encrypted before upload to a dedicated private **Cloudflare R2** bucket (`il-timesheet-backups`) using scoped R2 credentials.
- **Attendance & Equipment Semantics**: Every normal work session assigns an available equipment code on start and **immediately returns it** when the session ends so another worker can use it right away. Workers do NOT retain equipment during breaks and are NOT permanently tied to one equipment code. A start-only attendance entry for a currently working worker (e.g. `7h30–11h30, 13h`, `13h-`, `13g`, `13:00-`) represents an **`.active`** (`Đang làm`) session, NOT `.incomplete` (`Thiếu giờ`); genuine historical/malformed missing-endpoint entries (`13h-?`, `-18h`, legacy `.xlsxImport`) remain `.incomplete`. Imported active sessions with unknown equipment can be completed (single checkout, custom time, or bulk checkout) or edited in place without fabricating equipment while keeping unknown equipment as a separate secondary warning (`Thiếu mã máy`) and preserving mandatory equipment on ordinary new real-time check-ins. Structured editors explicitly separate `Đang làm` (start only) and `Hoàn tất` (start + end), check-in flows offer `Giờ hiện tại` (default) or earlier `Chọn giờ vào` (rejecting future times), quick attendance text is multi-line (`7h30-11h30\n13h-`) accepting `h`, `g`, `:` with lossless parser/formatter round-trip, equipment codes normalize to uppercase (`IL43`, `IL-020`) preserving hyphens/digits, and correcting an active session's equipment code updates its `EquipmentAssignment` in place without fabricating a physical handover.
- **Target Delivery (Local Xcode First — Permanent)**: Use the locally installed **Xcode 26.3** and `scripts/build_unsigned_ipa.sh` (incremental builds with persistent `build/DerivedData`) as the primary development, Simulator, testing, and unsigned ARM64 `.ipa` packaging toolchain for owner signing/sideloading onto iPhone 16 Pro Max (iOS 27.0), delivered directly to the owner's Telegram chat via `telegram.env`. Retain GitHub Actions as CI and fallback only; do NOT block delivery waiting for hosted macOS runners.

## 2. Mandatory Startup Protocol (Read Before Substantive Work)
Before making any substantive code, backend, infrastructure, or documentation changes in a fresh session, every agent MUST read:
1. `PLAN.md` — scope, architecture, milestones, acceptance criteria, and remaining work.
2. `STATE.md` — verified status, test results, current branch/commits, MiniPC deployment state, blockers, and exact next steps.
3. `DECISION.md` — confirmed product rules, material technical decisions, and superseded decisions.

## 3. Repository & Git Workflow
- Application & backend repository: `https://github.com/dtadptvl/iltimesheet` (PUBLIC, default branch `main`).
- MiniPC infrastructure repository: `https://github.com/dtadptvl/minipc` (PRIVATE, default branch `main`, cloned locally at `/Users/thienmacgaming/Documents/work/minipc`).
- Keep app & backend source in `dtadptvl/iltimesheet`; keep MiniPC deployment compose, systemd backup units, monitoring hooks, and server ops docs in `dtadptvl/minipc`.
- Make clean, atomic, meaningful commits. Never force-push or overwrite unrelated history.
- Update `STATE.md` after meaningful milestones and before ending or handing off a session.
- Never mark unverified work as complete in `STATE.md`.

## 4. Security, Privacy & Data Protection Constraints
- **`dtadptvl/iltimesheet` is PUBLIC.**
- **NEVER commit**:
  - Real worker names, birth years, attendance records, equipment logs, or payroll data.
  - API tokens, pairing secrets, backup encryption passphrases, `telegram.env`, `Config/Local.xcconfig`, `.xlsx`/`.csv` production files, or SQLite `.db` backups.
  - Signing certificates, provisioning profiles, SSH private keys, or personal Apple IDs.
- Use **synthetic Vietnamese fixtures only** for automated tests, CI, previews, and screenshots.
- Never embed privileged backend credentials in the IPA or print `telegram.env` / API tokens in logs or reports.
- Never send unencrypted payroll databases through Telegram.

## 5. Architecture & Engineering Standards
- Keep core business logic inside `Packages/ILTimesheetCore` (exact integer-minute payroll, session parser, Vietnamese diacritic-insensitive search, per-session equipment handover & temporal conflict validators, delta/outbox sync & conflict engine, reporting reconciliation, CSV/XLSX export, private XLSX importer, SHA-256 backup/restore).
- Keep the self-hosted MiniPC backend in `backend/server/` (Node.js + Fastify + `better-sqlite3` with WAL, `FOREIGN KEY` enforcement, transactional per-operation idempotent mutation log, SHA-256 hashed revocable device tokens, and parity-tested payroll/validation fixtures).
- Never use destructive clear-then-write sync or overwrite in-flight local edits during sync.

## 6. Build & Verification Expectations
- Core Swift tests: `swift test` in `Packages/ILTimesheetCore` (100% pass, including concurrent sync mutations, lost-response retries, equipment handover & reuse, payroll boundaries, and 300-worker scale).
- Backend tests: automated Node/Fastify + SQLite integration tests (transactional durability, idempotency, conflict 409, token revocation, equipment double-assignment prevention, payroll fixture parity).
- Live MiniPC verification: health checks, real API communication from Mac to MiniPC over HTTPS, unauthorized & revoked token rejection, SQLite online backup + encrypted off-site copy + isolated restore verification, and pre/post regression checks on existing MiniPC services (Reunion Fund, Server Monitor, `cloudflared`, DDNS, Tailscale, SSH).
- iOS Build & IPA verification: Local Xcode 26.3 (`scripts/build_unsigned_ipa.sh` with persistent `build/DerivedData`) as primary packaging & Simulator toolchain, IPA metadata/architecture/unsigned/SHA-256 inspection, verified Telegram document delivery, and GitHub Actions retained as automated CI / fallback.

## 7. Resuming Work in a Fresh Session
1. Run `git status`, `git log -n 5`, and read `STATE.md`, `PLAN.md`, `DECISION.md`.
2. Check MiniPC SSH connectivity (`ssh minipc`), existing service health, and `dtadptvl/minipc` status.
3. Review **Blockers & Pending Human Actions** and **Exact Next Steps** in `STATE.md` and continue autonomously.
