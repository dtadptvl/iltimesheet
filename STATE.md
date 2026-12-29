# STATE.md — Current Project State

Last updated: 2026-12-29 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M53 — IL Timesheet **v2.11.0 — Build 47: Scheduled Checkout** (`D060`) — **COMPLETED, VERIFIED ACROSS BACKEND (`27/27`), SWIFT CORE (`110/110`: `91/91` SWIFT TESTING + `19/19` XCTEST), WEB (`26/26` + CLEAN `tsc && vite build`), AND LIVE CHROMIUM E2E (`CASE G`), DEPLOYED LIVE AT `https://il.esma.eu.org` (`schemaVersion: 4`) WITH PRE/POST ENCRYPTED R2 BACKUPS, AND DELIVERED VIA TELEGRAM (`#156`)**.
- **Completed & Verified in M53 (v2.11.0 — Build 47)**:
  - **Unrestricted Same-Day Manual Checkout & Scheduled Checkout Semantics (iOS, Web & Backend)**:
    - Removed current-time upper-limit restrictions on manual checkout selection up to `23h55` (`1435`) across individual checkout, bulk `Ra ca`, check-in, and session detail/edit flows, preserving 5-minute manual increments (zero `Phút lẻ`), `end > start`, premature-checkout guard before `startMinute`, no overnight work, no worker overlap, and existing `:00`/`:30` checkout suggestion windows.
    - Selecting a checkout time `<= now` (or historical date) completes immediately and immediately returns equipment (`state = .completed`); selecting a future same-day checkout time (`> now`, up to `23h55`) durably saves a **Scheduled Checkout** (`scheduledEndMinute`, `scheduledCheckoutAt`), keeps the session `.active`, keeps equipment custody occupied (`Tự trả lúc HHhMM`), displays `Tự ra ca lúc HHhMM`, keeps live elapsed time & `~wage` ticking (clamped at `scheduledEndMinute`), and never credits future minutes to completed payroll before execution.
  - **Autonomous Backend Execution, Schema `v4`, Midnight Ordering & Compatibility (`backend/server/src/{db,sync,app}.mjs`)**:
    - Additive SQLite schema migration `v3 -> v4`: added `attendance_sessions.scheduled_end_minute`, partial index `idx_sessions_scheduled_due`, and `scheduled_checkout_audit` table.
    - Added transactional, idempotent `executeDueScheduledCheckouts()` executing on startup, every 15s via autonomous background timer, and before sync/pull/push/export handlers — always using the **exact authorized `scheduledEndMinute`** (never processing time), releasing ONLY open `EquipmentAssignment` rows strictly bound to that `sessionId` with `releaseReason = "auto_scheduled_checkout"`, emitting `change_log` entries, recording `scheduled_checkout_audit` rows, and executing valid overdue scheduled checkouts **BEFORE** previous-day `.incomplete` rollover.
    - Added modify/cancel/early checkout support, convergent local+server scheduled execution deduplication (`status: "duplicate"`), `scheduled_checkout` client capability negotiation, and legacy Build ≤46 protection blocking older clients from mutating scheduled active sessions.
  - **Build 46 Native Time-Picker Exact-Minute Preservation Fix (`WorkDate.swift` + `DesignSystem.swift`)**:
    - Eliminated the `.onAppear` hour-mutation snap bug in `DSTwoColumnTimePickerSheet` by computing initial `(selectedHour, selectedMinuteInHour)` synchronously in `init(...)` via pure `TimePickerWheelState` and guarding hour changes with `oldHour != newHour`, preserving untouched historical exact-minute timestamps (e.g. `08h03`, `11h17`) verbatim.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Local implementation build commit (`v2.11.0 — Build 47`): `e6c3a6ee6ca5e314abd9f4bcf22892495660f920` (see latest `git log` on `main` for published commit hashes sharing identical Git trees).
  - Delivered unsigned ARM64 IPA (`Telegram #156`):
    - File: `ILTimesheet-unsigned.ipa` (`CFBundleShortVersionString = 2.11.0`, `CFBundleVersion = 47`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`).
    - Size: `3,678,904` bytes (`3.5M`).
    - SHA-256: `72b15541309c06001bffbd59fd4b05b9f057b2d3c399c6b2d5fb826aea532e75`.
    - Binary verification: non-fat `Mach-O 64-bit executable arm64`, `code object is not signed at all`.
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.11.0","schemaVersion":4}`.
  - Live Web bundle verified: `assets/index-BvXvKxGz.css`, `assets/index-DpGf1hcI.js`; unauthenticated `/api/web/auth/session` returns `{"authenticated":false}`.
  - Pre-deploy & post-deploy DB audits 100% identical: `integrity_check = ok`, `foreign_key_check = 0`, `schemaVersion = 4`, `scheduled_end_minute` column present, `scheduled_checkout_audit` table present (`0` rows), `1` active Site, `46` active workers, `35` active equipment, `284` non-deleted sessions (`4` live active sessions on `2026-12-29`), `4` open assignments, `22` payments, `changeLogSeq = 1404`, `2` paired devices — zero unintended automatic checkouts.
  - Pre-deploy encrypted R2 backup: `hourly/il-timesheet-20261229T051435Z.tar.gz.enc` (`sha256=bda96e2f5d2081821093d51be3464c477870e3fe48f6788a33145153b6378681`, `312,240` bytes).
  - Post-deploy encrypted R2 backup: `hourly/il-timesheet-20261229T051601Z.tar.gz.enc` (`sha256=bc0b34dd450c92a41b8f373c0223c8dbf0e96a8512a93604b3be87d0e1a2673e`, `312,624` bytes).
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.10.3/src`.

## 3. Actual Verification Results
- **Backend (`cd backend/server && npm test`)**: **27/27 PASS (`3.82s`)** — including new `v2.11.0 Build 47: Scheduled Checkout (Cases A–F)` verifying future custody retention, autonomous background timer without clients, overdue restart recovery preserving exact `17:30`, modify/cancel/early checkout, midnight ordering (scheduled executes BEFORE `.incomplete` rollover), legacy Build ≤46 guard, convergent offline+server execution (`duplicate`), and `scheduled_checkout_audit` rows.
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **110/110 PASS (`91/91` Swift Testing across 9 suites + `19/19` XCTest)** — including new `ScheduledCheckoutTests` covering Cases A–F, offline durable persistence/restart, mixed immediate+scheduled bulk checkout, `scheduled_checkout` capability & wire JSON, live elapsed clamping, midnight ordering, and Build 46 exact-minute `TimePickerWheelState` preservation (`08:03`, `11:17`).
- **Web Build & Unit Tests (`cd web && npm test && npm run build`)**: **26/26 PASS (`306ms`)** + clean `tsc --noEmit && vite build` (`assets/index-DpGf1hcI.js`).
- **Live Browser E2E (`agent-browser` Chromium against isolated Fastify + SQLite)**: **PASS (`Case G`)** — verified single future checkout (`Đặt lịch tự ra ca lúc 23h50`), active `Tự ra ca lúc 23h50` badge, equipment `IL04` remaining occupied with `Tự trả lúc 23h50`, inline `Hủy lịch`, mixed bulk checkout (`Ra ca ngay 1 · Hẹn tự ra ca 1` completing worker 2 immediately while scheduling worker 1), autonomous backend completion transitioning worker 1 to `7h30–23h50`, and automatic release of `IL04` back to `Sẵn sàng giao máy`.
- **Skipped Checks (per D023)**: Heavyweight XCUITest automation suites and GitHub Actions hosted macOS runner waits were intentionally skipped in favor of focused domain/E2E verification, local Xcode 26.3 release builds, and direct physical-iPhone acceptance.

## 4. Remaining Owner-Only Actions
1. Sign and sideload `ILTimesheet-unsigned.ipa` (**`v2.11.0 — Build 47`**, delivered via Telegram `#156`) onto iPhone 16 Pro Max (iOS 27.0) and verify Scheduled Checkout (`Tự ra ca lúc ...`, `Hủy lịch`, mixed `Ra ca`) plus exact-minute historical time-picker preservation (`08h03`/`11h17`).
2. Refresh `https://il.esma.eu.org` in browser to load Web `v2.11.0` (`assets/index-DpGf1hcI.js`).
