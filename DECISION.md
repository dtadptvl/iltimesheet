# DECISION.md — Architecture & Product Decision Log

This log distinguishes **Owner-Approved Requirements**, **Engineering Decisions**, and **Superseded Decisions**.

---

## D001 — Confirmed Core Product Requirements (Owner-Approved)
- **Date**: 2026-12-23 (reaffirmed 2026-12-24)
- **Summary**:
  - App name: `IL Timesheet`, bundle ID `com.dtadptvl.iltimesheet`, Vietnamese UI, native iOS SwiftUI, Light & Dark Mode, blue accent, flat minimal deep-navy icon with white clock + checkmark (no text).
  - Single operator (owner); 4 tabs: `Chấm công`, `Nhân công`, `Trả lương`, `Báo cáo`.
  - Weekly payroll (Monday–Sunday), `Asia/Ho_Chi_Minh` timezone, daily independent calculation: `<8h -> 25,000 VND/h`, `>=8h -> 30,000 VND/h` for full day, always round daily wage UP to nearest `5,000 VND`. Weekly total = sum of rounded daily wages.
  - CSV and XLSX exports via native iOS Share Sheet (for sharing/opening in Excel or Google Sheets).
  - Deliverable: unsigned ARM64 `.ipa` for owner signing/sideloading on iPhone 16 Pro Max (iOS 27.0), delivered via Telegram (`telegram.env`).

## D002 — Compatible Xcode Toolchain & CI Packaging (Engineering Decision)
- **Date**: 2026-12-23 (updated 2026-12-24)
- **Decision**: Build unsigned ARM64 `.ipa` with deployment target **iOS 17.0** using reproducible `scripts/generate_xcodeproj.py` + `scripts/build_unsigned_ipa.sh` on GitHub Actions macOS Xcode 16.4 (`iphoneos18.5` SDK), verified forward-compatible with iOS 27.0 and reproducible locally if Xcode 16.4 or 26.3 is installed on this Intel Sequoia Mac.

## D003 — Google Sheets Backend & OAuth PKCE *(SUPERSEDED by D008)*
- **Original Date**: 2026-12-23
- **Superseded Date**: 2026-12-24
- **Superseded Items**:
  - Google Sheets as the authoritative backend.
  - Bidirectional Google Sheets editing.
  - Google OAuth and Google Sheets / Drive API integration in the iOS app.
- **Reason**: Independent review identified P0/P1 risks (non-transactional clear-then-write, sheet summary parsing hazards, fragile OAuth setup), and the owner confirmed a self-hosted MiniPC SQLite backend with all edits performed inside the iPhone app.

## D004 — Exact Integer-Minute Payroll Arithmetic (Engineering Decision)
- **Date**: 2026-12-23 (preserved)
- **Decision**: Represent all session start/end times and daily durations as exact integer minutes (`Int`), computing daily wage via exact integer ceiling division `((minutes * rate + (60 * step) - 1) / (60 * step)) * step` (`0 min -> 0 VND`). Shared JSON acceptance fixtures verify 100% parity between Swift (`ILTimesheetCore`) and backend (`backend/server`).

## D005 — Midnight-Crossing Attendance Session Policy (Engineering Decision)
- **Date**: 2026-12-23 (preserved)
- **Decision**: Sessions crossing `24:00` in `Asia/Ho_Chi_Minh` split automatically into linked day-bounded sessions (`splitGroupId`) at `24:00` / `00:00`. Manual single-day text entries with `end <= start` without explicit `+1` are rejected as validation errors rather than guessed overnight.

## D006 — Modular Swift Package Core (`ILTimesheetCore`) (Engineering Decision)
- **Date**: 2026-12-23 (preserved)
- **Decision**: Keep all domain logic, payroll, parser, validators, reporting, export/import, persistence, and sync protocol in `Packages/ILTimesheetCore` for fast `swift test` verification and shared app usage.

## D007 — Reproducible CI IPA & Simulator Pipeline (Engineering Decision)
- **Date**: 2026-12-24 (preserved)
- **Decision**: Use `.github/workflows/ios-build.yml` on macOS Xcode runner executing `swift test`, iOS Simulator build + Light/Dark screenshot capture, and `scripts/build_unsigned_ipa.sh` from the exact final commit.

## D008 — Self-Hosted MiniPC Backend (Node.js/Fastify + SQLite WAL + Docker + Cloudflare Tunnel) (Owner-Approved + Engineering Decision)
- **Date**: 2026-12-24
- **Supersedes**: D003 (Google Sheets backend, bidirectional sheet editing, Google OAuth/API) and the earlier Tailscale Serve connectivity proposal.
- **Decision**:
  - Run an isolated Docker container `minipc-il-timesheet` (Node.js 22 LTS + Fastify + `better-sqlite3` in WAL mode with `synchronous=FULL`, `foreign_keys=ON`) bound strictly to `127.0.0.1:3002`, matching the MiniPC's existing Reunion Fund & Server Monitor conventions (`non-root`, `no-new-privileges`, bounded JSON logs, healthcheck, resource limits, persistent `/srv/minipc/il-timesheet/data`).
  - Expose exclusively via the existing **Cloudflare Tunnel** (`5f46d0a2-573b-486f-8fe0-baea46333811`) at **`https://il.esma.eu.org`** with zero open router ports and private loopback origin — so the iPhone works natively over ordinary Wi-Fi, 4G, and 5G without Tailscale/VPN. Retain Tailscale for SSH & infrastructure administration only.
  - Authenticate every sensitive API endpoint with **revocable per-device bearer tokens** (`Authorization: Bearer <token>`, stored in iOS Keychain, only SHA-256 hash persisted in SQLite `device_tokens` table) paired via short-lived one-time pairing codes generated via CLI on the MiniPC (with rate limiting on pairing attempts and instant server-side revocation).
- **Tradeoffs**: Single-file SQLite WAL is fast, zero-maintenance, fits comfortably within the MiniPC's 7.7 GiB RAM (5.4 GiB free), and supports consistent online backups via `better-sqlite3` `db.backup()`. Public HTTPS ingress via Cloudflare Tunnel eliminates VPN friction on iPhone while relying on strong revocable bearer auth + rate limiting + HTTPS TLS.

## D009 — Per-Session Equipment Handover Workflow (Owner-Approved)
- **Date**: 2026-12-24
- **Supersedes**: Previous V1 workflow allowing workers to retain equipment during temporary breaks and optionally keep equipment when ending a work session.
- **Decision**:
  - Every normal work session **requires** selecting an available equipment code (or creating a new code on the spot) when starting work, and **always returns that equipment immediately** when the session ends.
  - Workers are never permanently bound to an equipment code; returning to work creates a new independent session where any available equipment code can be chosen (the worker's previous code may be suggested only when currently available).
  - Historical equipment assignment is stored directly on each `AttendanceSession` (`equipmentId: UUID?`, with `equipmentAssignments` history derived/recorded cleanly per session). Legacy/imported records missing equipment remain explicitly marked `incomplete` without fabricating codes.
  - Temporal overlap validation prevents (a) two active or overlapping sessions for the same worker, and (b) two active or overlapping sessions using the same equipment code, while ensuring editing an old session never releases equipment actively assigned to another session.

## D010 — Transactional Idempotent Outbox Sync & Non-Destructive Merge (Engineering Decision)
- **Date**: 2026-12-24
- **Closes**: Review findings P0-1 (destructive remote clear-then-write), P0-2 (local edits lost during in-flight sync), P1-1 (conflicting records overwritten), P1-2 (phantom equipment/site creation).
- **Decision**:
  - Replace full-sheet wipe/rewrite with a **transactional operation outbox + monotonic server change-feed protocol**:
    - `POST /api/v1/sync/push`: submits an ordered batch of typed entity mutations, each carrying a deterministic `operationId` (UUID), `entityType`, `entityId`, `baseRevision`, and `payload`. The server executes each operation inside a SQLite transaction, deduplicates replays via `applied_operations(operation_id PRIMARY KEY)` (so lost HTTP responses or retries NEVER create duplicates!), checks optimistic concurrency (`server.revision != baseRevision` → returns explicit `conflict` result without mutating server data!), and returns per-op receipts (`applied`, `duplicate`, `conflict`, `rejected`).
    - `GET /api/v1/sync/pull?since=<seq>`: returns all committed server changes after `seq` (and `since=0` performs clean full reinstall recovery!).
  - On iOS (`AppStore`), synchronization **never** copies `db` before `await` and replaces `db` afterward. Instead, it snapshots only the outbound `pendingOperations` to push, awaits the network response while the user can keep recording attendance offline/online freely, and then merges ONLY the receipts + remote deltas onto the **live** `db`, preserving any new local mutations created while sync was in flight and automatically scheduling a follow-up sync pass!
  - Conflicting operations remain unresolved in `db.conflicts` (and are skipped from subsequent automatic pushes until the owner resolves `.keepLocal` or `.keepRemote`), guaranteeing zero silent overwrites.

## D011 — Hourly SQLite-Consistent Backups, Authenticated Encryption & Independent Off-MiniPC DR (Owner-Approved + Engineering Decision)
- **Date**: 2026-12-24
- **Decision**:
  - Run an hourly `systemd` timer (`il-timesheet-backup.timer`) on the MiniPC executing an online `better-sqlite3` `Database.backup()` snapshot + `PRAGMA integrity_check` + SHA-256 manifest, storing local copies under `/mnt/data/minipc-backups/il-timesheet/automated/` with hourly/daily/weekly retention and `status.json`.
  - Encrypt every off-site archive with **AES-256-CBC (PBKDF2-SHA256 200,000 iterations) + Encrypt-then-MAC HMAC-SHA256** (rejecting ciphertext tampering or wrong passphrase before decryption) before uploading to dedicated private **Cloudflare R2** bucket `il-timesheet-backups` using bucket-scoped R2 credentials (verified `403 Access Denied` on all other buckets).
  - Store backup decryption passphrase (`com.dtadptvl.iltimesheet.dr.passphrase`) and bucket-scoped R2 credentials (`com.dtadptvl.iltimesheet.dr.r2`) independently of the MiniPC in the owner's encrypted **macOS Login Keychain** on the MacBook Pro, and verify full restore + reconciliation directly from the MacBook without MiniPC filesystem access.
- **Existing Data Policy**: Start with a clean production SQLite database (previous Google Sheet confirmed empty: 0 workers, 0 sessions). Preserve `~/Downloads/Cham_cong_tuan_21-27-12-2026_lam_tron_len.xlsx` untouched and keep the private in-app `.xlsx` importer available.

## D012 — Final P1 Integrity Repairs (Per-Session Historical Editing, Non-Stalling Sync Scheduler, Cross-Record Conflict Semantics & Unified Build Versioning) (Engineering Decision)
- **Date**: 2026-12-24
- **Summary**:
  - **Per-session historical editing**: `EditDayAttendanceSheet` supports tapping any session to open `EditSingleSessionSheet` (direct edit of start/end time, equipment, site, and notes). `AttendanceService.saveDaySessionsFromText` preserves stable session IDs, equipment, and sites on 1-to-1 updates, refuses ambiguous session-count text changes on multi-equipment/multi-site days (`DomainError.ambiguousMultiEquipmentTextEdit`), and keeps `equipmentAssignments` synchronized with every create/edit/delete without affecting active custody held by other sessions.
  - **Non-stalling foreground sync scheduler (`SyncCoordinator`)**: Removes the 3-pass stall limit by scheduling unbounded continuation passes whenever forward progress is made and syncable mutations remain, adds bounded exponential backoff (`5s, 15s, 30s, 60s, 120s`) so transient MiniPC outages recover automatically while the app is active even without an `NWPathMonitor` path change, prevents overlapping workers, and halts retries immediately on permanent auth failures (`401/403`) or conflict-only queues.
  - **Typed cross-record conflict resolution**: Distinguishes `same_record_revision`, `business_rule_cross_record`, `rejected_local_creation`, and `invalid_remote_payload` on both server and client. Cross-record conflicts never borrow another record's revision as the rejected record's revision, expose only valid resolution actions (`.discardLocalAndAcceptServer` / `.discardLocal` / `.retryLocal`), clean up rejected local sessions/payments and orphaned `EquipmentAssignment` rows + pending mutations, and preserve the discarded local payload in `auditLog`.
  - **Single version source of truth**: Removed duplicate hardcoded `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` overrides from `scripts/generate_xcodeproj.py` so `Config/Default.xcconfig` (`1.0.0`, Build `3`) is authoritative.

## D013 — Equipment Assignment Referential & Sync Integrity (Schema v2, Server Custody Validation & Dependent Batch Rejection) (Engineering Decision)
- **Date**: 2026-12-24
- **Closes**: Build 2 independent review P1 finding (orphaned `equipment_assignments` rows committed on the server when their associated `attendance_sessions` creation was rejected in the same sync batch).
- **Decision**:
  - **SQLite Schema v2 (`backend/server/src/db.mjs`)**: Added `FOREIGN KEY (session_id) REFERENCES attendance_sessions(id)`, `idx_assignments_session`, and partial unique index `idx_active_equipment_assignment` (`equipment_id WHERE returned_at IS NULL AND deleted_at IS NULL`). Included an idempotent v1→v2 table-rebuild migration that preserves all valid historical assignments and safely quarantines any legacy orphaned rows into `orphaned_equipment_assignments_backup` while scrubbing them from `change_log`.
  - **Server Sync Validation (`backend/server/src/sync.mjs`)**: Every `equipmentAssignment` push operation must specify `sessionId`, reference an accepted `attendance_sessions` row, match `workerId`, and (when non-deleted) reference a non-deleted session with matching `equipmentId`; active unreturned custody requires an active session and zero competing active assignments. Rejected assignments are never committed to `equipment_assignments`, `change_log`, or `applied_operations`.
  - **Client Sync Coordination (`SelfHostedSyncEngine.swift`)**: Orders closing/returning/deleting mutations before active acquisitions within the same entity type (preventing same-millisecond handover collisions) and defers child `equipmentAssignment` rejections behind their already-conflicted parent session so resolving the session cleans up or unblocks both atomically.

## D014 — Vietnamese Worker Name Word Capitalization UX (Owner-Approved + Engineering Decision)
- **Date**: 2026-12-24
- **Decision**:
  - Enable native SwiftUI `.textInputAutocapitalization(.words)` on all worker full-name creation and editing `TextField`s (`WorkerEditorSheet` for create/edit and `AddAttendanceSheet` inline worker creation) so iOS activates uppercase input for the first character and after every space without disrupting Vietnamese Telex/VNI IME composition or cursor movement.
  - Complement native capitalization with minimal paste/save helpers in `VietnameseSearch` (`capitalizeWorkerNameWords`, `normalizePastedWorkerName`, `normalizeWorkerNameOnSave`) using `Locale(identifier: "vi_VN")` so pasted lowercase Vietnamese names capitalize cleanly while single-keystroke typing, mid-string edits, and intentional mixed-case user corrections are preserved intact.
  - Increment `CURRENT_PROJECT_VERSION` to `4` in `Config/Default.xcconfig` (`1.0.0`, Build `4`).

## D015 — Active Session Semantics & Local Xcode First Workflow (Owner-Approved)
- **Date**: 2026-12-24
- **Summary**:
  - **Active Session Semantics**: A supplied attendance start time without an end time for a currently working worker (e.g. `7h30–11h30, 13h`) represents an **`.active`** session (`Đang làm`), NOT `.incomplete` (`Thiếu giờ`).
    - Active workers display green `Đang làm`, actual start time, checkout action (`Trả máy & ra` or `Kết thúc phiên` with optional custom checkout time) instead of `Vào phiên mới`, appear in the `Đang làm` filter and bulk checkout (`Ra hàng loạt`), and never trigger missing-end-time warnings or attendance error counts.
    - Imported/legacy active sessions with unknown equipment (`equipmentId == nil`) can be completed via single checkout, custom checkout time, or bulk checkout without inventing equipment codes or assignments; unknown equipment remains visible as a separate secondary warning (`Thiếu mã máy`), while ordinary new real-time check-ins still strictly require selecting equipment.
    - Genuine historical/malformed incomplete records (e.g. past-date missing endpoints, missing start `-18h`, or `.xlsxImport` incomplete rows) remain `.incomplete` and are never automatically reinterpreted as `.active`.
    - Payroll calculates payable hours from completed sessions only, treats active sessions as provisional (not errors), and recalculates the entire day's wage (including 8h threshold & 5,000 VND upward rounding) upon checkout.
  - **Local Xcode First (Permanent Toolchain Policy)**: Use the locally installed **Xcode 26.3** (`xcodebuild`, `iphoneos26.2` / `iphonesimulator26.2`) and `scripts/build_unsigned_ipa.sh` (with persistent incremental `build/DerivedData`) as the primary development, Simulator, testing, and unsigned ARM64 IPA packaging toolchain. Retain GitHub Actions as CI and fallback only; never block build delivery on hosted macOS runner queues.
  - Increment `CURRENT_PROJECT_VERSION` to `5` in `Config/Default.xcconfig` (`1.0.0`, Build `5`).

## D016 — Attendance Input UX & Active Equipment Correction Integrity (Owner-Approved + Engineering Decision)
- **Date**: 2026-12-24
- **Closes**: Build 5 independent review P1-1 (parser splitting formatted `"13h-đang làm"` on whitespace) and P1-2 (editing active equipment fabricating a return+recreate assignment rejected by Build 3 SQLite consistency validation).
- **Decision**:
  - **Structured Session State (`Đang làm` vs `Hoàn tất`)**: `EditSingleSessionSheet` and `EditDayAttendanceSheet` expose an explicit `Đang làm` / `Hoàn tất` segmented selector (`endMinute: Int?` in `AttendanceService.upsertStructuredSession`), hiding end-time & overnight controls when active, preserving active state & stable session ID when opening the editor, preventing end-time fabrication, enforcing mandatory equipment on new active sessions while preserving the unknown-equipment exception for existing imported records.
  - **Custom Check-In Time (`Giờ hiện tại` / `Chọn giờ vào`)**: `QuickStartSessionSheet`, `AddAttendanceSheet` (real-time mode), and `BulkCheckInSheet` default to current time and optionally accept an earlier start time (`startTime: Date?`), anchored to `Asia/Ho_Chi_Minh`, rejecting future check-in times and overlapping sessions.
  - **Uppercase Equipment Normalization**: All equipment inputs use `.textInputAutocapitalization(.characters)` + paste normalization (`Equipment.uppercaseInput`) and domain-level canonical uppercase (`Equipment.normalize` preserving digits & hyphens, deduplicating case-insensitively without mutating existing IDs).
  - **Multi-Line Flexible Vietnamese Time Input & Round-Trip**: Quick attendance entry uses native multi-line `TextField(..., axis: .vertical)` seeded once on appear via `SessionTextParser.formatSessionsForEditing` (one session per line, `13h-` canonical active representation; read-only UI `13h – Đang làm`), accepting `h`, `g`, `:` and mixed separators, retaining backward compatibility for `13h-đang làm`, preserving `13h-?` as explicit incomplete, protecting mixed known+unknown (`nil`) per-session metadata (`Set(sessions.map(\.equipmentId))`), and never overwriting unsaved text during background sync.
  - **In-Place Active Equipment Correction**: Correcting an active session's equipment code updates its linked `EquipmentAssignment` **in place** (with `correct_equipment` audit entry) rather than fabricating a physical return + new assignment, keeping `equipment_assignments.equipment_id == attendance_sessions.equipment_id` on SQLite and immediately freeing the previously mis-entered equipment code.
  - Increment `CURRENT_PROJECT_VERSION` to `6` in `Config/Default.xcconfig` (`1.0.0`, Build `6`).

## D017 — Order-Independent Session Matching in Quick Text Editing (Engineering Decision)
- **Date**: 2026-12-24
- **Closes**: Build 6 independent review P1 finding (reordering quick attendance text lines could swap equipment/site metadata between sessions because `saveDaySessionsFromText` matched tokens to existing sessions by array index).
- **Decision**:
  - Match quick-text tokens to existing same-day sessions **independently of line order** in `AttendanceService.matchTokensOrderIndependently`:
    1. **Pass 1 (Exact normalized interval match)**: Symmetric 1-to-1 matching by normalized `(startMinute, endMinute)` and compatible open/completed/incomplete state — guarantees reordering lines or switching `h`/`g`/`:`/whitespace syntax preserves exact IDs, equipment, sites, notes, and active states with **0** mutations.
    2. **Pass 2a (Single edited session)**: When all other sessions matched verbatim, match the single remaining token only if it is the sole session on the day or shares a same-side endpoint, overlaps temporally, or updates an open start-only active session; otherwise reject as ambiguous.
    3. **Pass 2b (Multiple edited sessions)**: Allow only a strict 1-to-1 same-side endpoint bijection (with interval overlap for completed sessions); reject all ambiguous multi-interval rewrites (`DomainError.ambiguousSessionTextEdit`) before mutating sessions, `equipmentAssignments`, `pendingMutations`, or `auditLog`, directing the owner to per-session editing (`Sửa`).
  - Also treat distinct per-session `notes` alongside `equipmentId` and `siteId` (keeping `nil` distinct) as heterogeneous metadata, derive active-state preservation from matched session identity rather than array index, and return sessions sorted chronologically.
  - Increment `CURRENT_PROJECT_VERSION` to `7` in `Config/Default.xcconfig` (`1.0.0`, Build `7`).

## D018 — IL Timesheet V2 Shift-First Product Model & `ui-ux-pro-max` Visual Design System (Owner-Approved + Engineering Decision)
- **Date**: 2026-12-24
- **Summary**:
  - **Shift-First Model Built on Existing `AttendanceSession`s**:
    - Standard shifts: `Ca sáng` (`07:30–11:30`, 240m), `Ca chiều` (`13:00–17:00`, 240m), `Ca tối` (per-date configurable start via `ShiftScheduleConfig`, auto-suggesting end +4h, default `18:00–22:00`, never retroactively modifying historical dates or payroll).
    - Stored as optional `shift: WorkShift?` directly on `AttendanceSession` — 100% backward-compatible with existing production SQLite `payload_json` (verified live round-trip with zero backend schema change or production migration).
    - Legacy sessions with `shift == nil` derive shift only when unambiguous; ambiguous multi-shift spans stay `nil` (`Chưa phân ca`) until classified by the owner without ever altering actual times.
    - Reference 4-hour duration drives automatic arrival/departure/internal-break adjustments (`netAdjustmentMinutes = completedMinutes - 240`, zero double-subtraction, `nil` for non-participating workers and active sessions); daily payroll strictly continues aggregating completed minutes across all shifts/sites (`<8h` 25k/h, `>=8h` 30k/h, round up to 5k VND).
  - **Visual Design System (`ui-ux-pro-max`)**:
    - Persisted `design-system/il-timesheet/MASTER.md` and `tokens.json` via `ui-ux-pro-max` CLI (`--design-system --density 7 --variance 3 --motion 2 --tokens dtcg`) plus SwiftUI & mobile UX queries; adapted to native iOS Light & Dark Mode in `App/ILTimesheet/DesignSystem/DesignSystem.swift` (primary `#2563EB`/`#3B82F6`, calm slate canvas `#F8FAFC`/`#0B1120`, crisp elevated cards `#FFFFFF`/`#151F32`, SF Pro Dynamic Type + `.monospacedDigit()`, 44pt+ touch targets, semantic status pills, plain Vietnamese copy without internal implementation jargon).
  - Release versioned as **`2.0.0`, Build `8`** in `Config/Default.xcconfig`, retaining bundle ID `com.dtadptvl.iltimesheet` and production API `https://il.esma.eu.org`.

## D019 — Build 9 Shift Schedule Persistence, Future Checkout Guard & Full 4-Hour Overnight Evening Shifts (Owner-Approved + Engineering Decision)
- **Date**: 2026-12-24
- **Closes**: All three Build 8 independent review P1 findings (local-only `ShiftScheduleConfig`, future checkout acceptance, and midnight truncation / lost shift classification on overnight evening shifts).
- **Decision**:
  - **Durable Synchronized `ShiftScheduleConfig` (Backend Schema v3 + Build 8 Compatibility)**:
    - Added additive SQLite table `shift_schedules` (`SCHEMA_VERSION = 3`) in `backend/server/src/db.mjs` and full transactional push/pull/conflict/idempotency support in `backend/server/src/sync.mjs`.
    - Guarded incremental `GET /api/v1/sync/pull` with capability negotiation (`?capabilities=shift_schedules` / `X-IL-Capabilities: shift_schedules`) so un-upgraded Build 8 devices (whose `SyncMutationEntity` enum lacks `shiftSchedule`) never encounter JSON `DecodingError` on delta pulls, while `snapshot.shiftSchedules` on `since=0` is ignored safely by Build 8 and restored by Build 9.
    - Bumped local `DatabaseSnapshot.currentSchemaVersion` to `4` so `LocalDatabaseStore.load()` automatically enqueues any pre-existing Build 8 device-local `shiftSchedules` for upload on first launch after upgrade.
  - **Minute-Level Future Checkout Rejection**:
    - Enforced `AttendanceService.isFutureMinute(_:relativeTo:)` (`Asia/Ho_Chi_Minh`) across `endRealTimeSession`, `bulkCheckOut` (partial-failure safe per worker), `upsertStructuredSession`, `saveDaySessionsFromText`, and `ShiftEngine.checkoutPreview`. Rejected checkouts mutate zero sessions, release zero equipment, and enqueue zero sync mutations.
    - Updated `DSTimeChoiceControl` (`allowFuture: false`), `ShiftCheckOutSheet`, `BulkShiftCheckOutSheet`, and `EditSingleSessionSheet` to disable unavailable future standard checkout times, clamp custom pickers to `...now`, and explain the restriction in plain Vietnamese.
  - **Full 4-Hour Overnight Evening Shifts (`Operational Shift Date` vs `Calendar Payroll Date`)**:
    - Removed `min(1440, ...)` truncation in `ShiftScheduleConfig`, `AttendanceService.setEveningShiftSchedule`, and `EveningShiftConfigSheet` so evening shifts starting after 20:00 keep their full 240-minute standard window (`eveningEndMinute > 1440`, displayed clearly as e.g. `Ca tối · 20h30–00h30 (+1 ngày)`).
    - Added backward-compatible optional `AttendanceSession.shiftDate: WorkDate?` (`effectiveShiftDate = shiftDate ?? workDate`, stored verbatim in SQLite `payload_json`) and propagated both `shift` and `shiftDate` across every midnight-split segment in `endRealTimeSession` and `upsertStructuredSession`.
    - `ShiftEngine` and `ReportingEngine` aggregate operational shift participation, duration, adjustments, and elapsed time by `effectiveShiftDate` (1 worker, 240m, 0 break across midnight, 0 net adjustment; never double-counted on next day), while `PayrollEngine` strictly continues computing daily wages and weekly Mon–Sun totals by calendar `workDate` (`210m` day 1 + `30m` day 2).
  - Release versioned as **`2.0.0`, Build `9`** in `Config/Default.xcconfig`, preserving bundle ID `com.dtadptvl.iltimesheet` and production API `https://il.esma.eu.org`.

## D020 — Build 10 Operational UX Refinements, Flexible Cross-Date Attendance & Build 9 Review Closures (Owner-Approved + Engineering Decision)
- **Date**: 2026-12-25
- **Summary**:
  - **Compact Cards, Unified Duration Notation, All-Day Default & Floating Action Controls**:
    - Replaced oversized card action buttons with 44pt accessible icon controls (red `stop.fill` opening checkout sheet, `pencil` opening edit), compact active text (`Vào: 7h`, `Đang làm: 1h08`), removed `(Đúng giờ)` and `Chuẩn ca: 4h00`, and standardized unified `AllDayWorkerCard` (`Hoàn tất` / `Đang làm` / `Chưa chốt giờ`) automatically selected when navigating to any historical date.
    - Added `MinuteFormatter.formatDurationShortVietnamese` using decimal half-hours for all exact half-hour durations (`30m -> 0.5h`, `90m -> 1.5h`, `510m -> 8.5h`, `80m -> 1h20p`, `485m -> 8h5p`) strictly as presentation without rounding actual minutes or clock times.
    - Replaced inline check-in/bulk action buttons with a bottom-right floating `+` primary button and secondary circular group menu (`Vào hàng loạt` / `Ra hàng loạt (N)` scoped strictly to eligible active workers for the selected operational date & shift).
  - **Cross-Date Independence, Stale Active Transition, Equipment Overlap Override & Live Camera Transfer**:
    - `ShiftEngine.isStalePreviousDayActive` separates genuine overnight evening shifts from forgotten previous-day sessions; checking in on a new day transitions stale previous-day active sessions to `.incomplete` (never fabricating end times) and releases their stale custody lock.
    - Historical equipment-time overlaps throw `DomainError.equipmentTimeConflict` by default and support explicit operator confirmation (`Vẫn cấp máy` → `allowEquipmentTimeOverlap: true` + `equipment_overlap_override` audit event) with no arbitrary duration cap; active physical custody supports explicit `transferActiveEquipment` (detaching equipment from the prior active session without inventing checkout time, marking prior assignment returned, auditing `equipment_transfer`, and accepting returned detached assignments on `backend/server/src/sync.mjs`).
  - **Soft Deletion, Default Site (`Trịnh Xá`), 5-Minute Time Pickers & Wording/Icon Consistency**:
    - Added `softDeleteWorker` / `restoreWorker` (preserving deleted workers in historical payroll, reports, exports, and balance payments) and `softDeleteEquipment` / `restoreEquipment` (preventing deletion while occupied and restoring the original UUID if the canonical code is re-added).
    - Replaced all visible `Công trình` → `Site`, `Giao mã máy` → `Giao máy`, and wrench icons → camera icons (`camera.fill`/`camera`); persisted configurable default Site (`Trịnh Xá` default via `ensureDefaultSite` without duplication, applying to new check-ins/adds only).
    - Added `DSFiveMinuteTimePicker` (`UIDatePicker` with `minuteInterval = 5`) that preserves untouched exact minutes (`08:03`, `10:17`, `16:12`) until the user explicitly taps `Đổi (5p)`.
  - **Build 9 Review Closures (15A/15B/15C)**:
    - Scoped `ReportingEngine` shift breakdown by `effectiveShiftDate` (preserving calendar-day payroll), scoped bulk checkout strictly by `operationalDate` (`effectiveShiftDate == workDate`), and added backward-compatible `backfillShiftSchedules=1` incremental pull (`SyncMetadata.didBackfillShiftSchedules` + `backend/server/src/sync.mjs`) so Build 8→10 upgrades recover missed `shift_schedules` without resetting `lastSyncSeq` or losing local mutations.
  - Release versioned as **`2.0.0`, Build `10`** in `Config/Default.xcconfig`, preserving bundle ID `com.dtadptvl.iltimesheet` and production API `https://il.esma.eu.org`.

## D021 — Build 11 Attendance Rendering Integrity & Equipment-Overlap Override Lifecycle (Owner-Approved + Engineering Decision)
- **Date**: 2026-12-25
- **Closes**: Physical-device Build 10 screen recording defect (stale worker cards lingering across Today Morning ↔ Yesterday `Cả ngày` transitions) and Build 10 independent review P1 finding (checkout re-blocking equipment-overlap exceptions previously approved at check-in).
- **Decision**:
  - **Deterministic Attendance Card Identity & Snapshot Rendering (`AttendanceTabView.swift`)**:
    - Replaced `LazyVStack` (which reused realized card subtrees keyed solely by `worker.id` across `if/else` `WorkerShiftCard` / `AllDayWorkerCard` switches on iOS 26/27) with an eager `VStack` inside `ScrollViewReader` + `ScrollView` (optimal for 20–50 workers without lazy cell recycling hazards).
    - Computed header metrics, filter counts, banners, FAB checkout counts, and visible row models from a single per-render `AttendanceDisplaySnapshot`, keyed the list subtree by composite `.id(snapshot.listIdentity)` (`date|scope|filter|site`) with `.transaction { $0.animation = nil }`, keyed each row by composite `date|scope|workerId`, made `navigateToDate(_:)` atomic without animation while clearing transient sheet targets, and guarded Stop/Pencil closures with date-pinned `openCheckoutSafely` / `openEditSafely` (`AttendanceEditTarget`).
  - **Scoped Durable Equipment-Overlap Approvals (`DomainModels.swift`, `AttendanceService.swift`, `AttendanceSheets.swift`, `AppStore.swift`)**:
    - Added backward-compatible `EquipmentOverlapApproval(conflictingSessionId, equipmentId, approvedAt)` and `approvedEquipmentOverlaps: [EquipmentOverlapApproval]?` directly on `AttendanceSession` (stored verbatim inside SQLite `attendance_sessions.payload_json` with zero backend schema change or redeployment needed).
    - `startRealTimeSession(..., allowEquipmentTimeOverlap: true)` records exact approved conflicting session IDs + `equipment_overlap_override` audit; `endRealTimeSession` and `upsertStructuredSession` exclude ONLY previously approved conflicts for the same equipment ID so normal single and bulk checkouts succeed cleanly across restarts and fresh SQLite sync recovery without granting a blanket exemption.
    - Genuinely NEW unapproved conflicts still throw `DomainError.equipmentTimeConflict` and present explicit checkout confirmation (`Vẫn ra ca & trả máy` / `Hủy`) in `ShiftCheckOutSheet` and `BulkShiftCheckOutSheet` (tracking typed `BulkOperationResult.equipmentOverlapConflictWorkerIds` and retrying ONLY conflicting workers without repeating already-succeeded checkouts).
  - Release versioned as **`2.0.0`, Build `11`** in `Config/Default.xcconfig`, preserving bundle ID `com.dtadptvl.iltimesheet` and production API `https://il.esma.eu.org`.

## D022 — Attendance Entry Simplification, Pure SwiftUI Time Dropdowns, Historical Independence & Permanent Automatic Versioning (Owner-Approved + Engineering Decision)
- **Date**: 2026-12-25
- **Summary**:
  - **Replaced Broken `UIViewRepresentable` Time Pickers**: Removed `FiveMinuteUIDatePicker` / `DSFiveMinuteTimePicker` (whose compact `UIDatePicker` wrapped in `UIViewRepresentable` without `sizeThatFits` collapsed to 0x0 under `.fixedSize()` on physical iOS 27 hardware) and replaced them with pure native SwiftUI `DSTimeMinuteDropdown` and `DSEndTimeDropdown` (explicit 42pt+ bordered pill label + native `Menu` with 1-tap `Giờ hiện tại`/`Chuẩn ca` shortcuts and Hour → 5-minute submenus `00..55`). Preserves exact untouched timestamps (`08:03`, `10:08`) verbatim without rounding and removes all `(5p)` / `(bước 5 phút)` / `Đổi (5p)` copy.
  - **Unified `Giờ vào` / `Giờ ra` Interaction & Overnight UI Removal**: Removed separate `Đang làm` / `Hoàn tất` segmented controls and `Làm qua nửa đêm (+1 ngày)` toggles from ordinary attendance forms (`Vào ca`, `Vào ca hàng loạt`, `Thêm phiên mới`, `Sửa phiên`, `Ra ca`, `Cấu hình Ca tối`) while preserving existing historical overnight data, compatibility fields (`shiftDate`, `splitGroupId`), and payroll rules in `ILTimesheetCore`. In `DSEndTimeDropdown`, `Đang làm` (`nil`) is ALWAYS the first option, followed by valid concrete same-day end times (`> startMinute`, `<= maxAllowedMinute`).
  - **Editable Attendance Date & Historical Independence**: Added `DSDateSelectorRow` (non-future date selector) inside single `Vào ca` and `BulkShiftCheckInSheet`, plus `AttendanceService.bulkRecordAttendance` and `suggestedNonOverlappingStartMinute`. Completed historical attendance routes directly through `upsertStructuredSession` so workers actively working today and equipment currently held today remain selectable for other dates without ever creating temporary active sessions or modifying today's live session/custody. Compacted `Vào ca` into Date → Shift → compact searchable Worker → compact Equipment → Start/End Time → Site → Confirm.
  - **Permanent Automatic Release Versioning Policy (Owner-Approved)**:
    - Every newly delivered release MUST increment BOTH `MARKETING_VERSION` / `CFBundleShortVersionString` (Semantic Versioning: `PATCH` bug fixes/minor refinements, `MINOR` new features/backward-compatible workflow improvements, `MAJOR` substantial/breaking changes) AND `CURRENT_PROJECT_VERSION` / `CFBundleVersion` (strictly monotonic integer, NEVER reset on `MINOR` or `MAJOR`).
    - Authoritative config: `Config/Default.xcconfig`; delivered release registry: `Config/releases.json`; automation & guardrails: `scripts/release_version.py` integrated into `scripts/build_unsigned_ipa.sh` (`--release <patch|minor|major|auto>` / `--verify-release`). Rejects packaging/delivery on `xcconfig`/`pbxproj`/`Info.plist` mismatch or collision with already-delivered releases, while keeping ordinary dev builds and retries (`--ensure`) from consuming release versions.
  - First release under D022: **`v2.1.0`, Build `12`**, preserving bundle ID `com.dtadptvl.iltimesheet` and production endpoint `https://il.esma.eu.org`.

## D023 — Attendance UX Simplification & Permanent Fast-Iteration Policy (Owner-Approved)
- **Date**: 2026-12-25
- **Summary**:
  - **Deterministic Alphabetical & Natural Sorting**: Sorted workers alphabetically using Vietnamese (`vi_VN`) collation (`VietnameseSearch.compareWorkers`) and sorted equipment codes in deterministic natural ascending alphanumeric order (`IL04, IL09, IL13, IL43, IL75, IL116, IL129, IL148` via `VietnameseSearch.compareEquipment` / `compareEquipmentCodes`), removing recent-usage (`lastUsedAt` / `preferredEquipmentIds`) reshuffling across selection, search, bulk attendance, and management views.
  - **Full-Day Chronological Time Dropdowns & Overlap Filtering**: Removed external `DSQuickTimeShortcutRow` buttons (keeping `Giờ hiện tại` and `Chuẩn ca` strictly inside the dropdowns) and separated option visibility from attendance validation so `DSTimeMinuteDropdown` and `DSEndTimeDropdown` always present full same-day chronological hours (`00 giờ`..`23 giờ`, 5-minute increments, `Đang làm` first in `Giờ ra`) even before noon (e.g. at 11:55 for afternoon/evening shifts), while filtering out overlapping start/end minutes inside existing/draft same-day sessions (`DSBlockedTimeInterval`, keeping contiguous boundaries selectable) and clearly validating future times before save + in domain layer.
  - **Auto-Classified Add Session & Unified Draft Commit (`Hủy` / `Xong`)**: Removed manual `Tự nhận / Sáng / Chiều / Tối` shift picker from `Thêm phiên mới` (auto-classifying via `ShiftEngine.classifyShift` without splitting continuous sessions and preserving unchanged shift classifications). Refactored `EditDayAttendanceSheet` to a unified in-memory draft model with top-left `Hủy` (discards all unsaved drafts with zero DB/sync writes) and top-right `Xong` (reconciles quick-text if dirty and commits all adds/edits/deletes atomically via `AttendanceService.applyWorkerDayDraft` with concurrent background-sync revision guard, `Vẫn cấp máy` overlap retry, and zero partial persistence on error).
  - **Permanent Fast-Iteration & Proportional Verification Policy**: Because the owner tests UI/UX directly on their physical iPhone, routine UI/UX releases permanently skip heavyweight XCUITest runs, Simulator screen recordings/screenshots, untouched backend/E2E suites, and GitHub Actions waits — running focused unit tests for modified logic, incremental Xcode 26.3 release builds (`build/DerivedData`), IPA integrity inspection, and fast Telegram IPA delivery instead.
  - Delivered as **`v2.1.1`, Build `13`** via `--release patch`, preserving bundle ID `com.dtadptvl.iltimesheet` and production endpoint `https://il.esma.eu.org`.

## D024 — Vietnamese Given-Name-First Sorting, Gap-Aware Session Entry & Transactional Draft Persistence (Owner-Approved)
- **Date**: 2026-12-25
- **Summary**:
  - **Vietnamese Personal-Name Sorting (`VietnameseSearch.compareWorkers` + `vietnameseNameParts`)**: Sort workers by **Given name (Tên)** → **Middle name (Tên đệm)** → **Family name (Họ)** → full name → birth year → stable UUID using `vi_VN` Vietnamese collation (including diacritics and `Đ`) consistently across attendance, worker pickers, bulk workflows, management, payroll, reporting, and search results, without modifying stored names or worker IDs. Keep natural alphanumeric equipment sorting unchanged.
  - **Clean Add Session Form & Gap-Aware Time Selection**: Removed the visible `Phân ca tự động` row and badge from `Thêm phiên mới` (retaining internal `ShiftEngine.classifyShift` for reporting/navigation only). Fixed `DSBlockedTimeInterval` / `DSTimeMenuCatalog` / `DSEndTimeDropdown` (`allowActiveOption`) and `EditDayAttendanceSheet` suggested-default logic so times after an existing completed session (e.g., `07:00–11:00`) start from `11:01` (`11:05` on the 5-minute grid, with optional `"Chọn phút lẻ..."` exact-minute picker), inserting completed sessions into available gaps before a later active session (e.g., `11:05–12:30` between `07:00–11:00` and `12:40–Đang làm`) works smoothly without defaulting to `Đang làm`, and existing contiguous sessions remain valid and preserved untouched.
  - **Build 13 Defect Closures**: Guarded `completedIntervals.count >= 2` in `AttendanceService.applyWorkerDayDraft` (eliminating the `1..<0` crash on active-only or empty drafts) and introduced transactional `AttendanceService.commitWorkerDayDraft` used by `AppStore.applyWorkerDayDraftResult` so local persistence failures roll back completely without mutating `db`, payroll, or `pendingMutations`, keep the editor open with the draft intact, and surface a clear Vietnamese error.
  - Delivered as **`v2.1.2`, Build `14`** via `--release patch` under `D023` Fast Iteration, preserving bundle ID `com.dtadptvl.iltimesheet` and production endpoint `https://il.esma.eu.org`.

## D025 — Day-First Simplification, Worker-Friendly Rounding & Non-Blocking Equipment Reuse (Owner-Approved — Supersedes User-Facing Shift Workflow)
- **Date**: 2026-12-25
- **Summary**:
  - **Day-First UI Simplification**: Removed all user-facing shift concepts (`Ca sáng`, `Ca chiều`, `Ca tối`, `Cả ngày` scope bar, standard shift hours, early/late shift adjustments, shift comparison cards, and evening shift configuration) across Attendance, Check-In/Out, Edit Day/Session, Workers, Payroll, Reports, and Settings. The selected calendar date is the sole attendance scope. Historical compatibility fields (`shift`, `shiftDate`, `shift_schedules`) remain untouched in domain/SQLite with zero backend migration or redeployment.
  - **One Daily Card Per Worker & Returning Check-In**: Each participating worker renders as one card sorted by Vietnamese given name (`Tên → Tên đệm → Họ`) displaying chronological intervals (`07h30–11h30 · IL14`, `13h–Đang làm · IL20`), status, total completed duration, daily wage, and compact actions: Stop (`stop.fill`) for active checkout, direct `+` returning check-in preselecting that worker & date for checked-out workers, and Pencil for unified `Hủy`/`Xong` draft editing.
  - **Worker-Friendly Default Time Rounding (`MinuteFormatter` + `AttendanceService`)**:
    - Check-in start defaults round actual time downward to the preceding 15-minute boundary (`07:38→07:30`, `13:14→13:00`, `13:22→13:15`, `13:30→13:30`, `13:59→13:45`), advancing past any existing same-day session for the same worker so minutes are never double-counted.
    - Checkout end defaults round actual time upward to the next 15-minute boundary with the explicit rule `HH:45 → (HH+1):00` (`11:26→11:30`, `16:42→16:45`, `16:45→17:00`, `16:53→17:00`, `17:00→17:00`, `17:15→17:15`).
    - Domain validation (`isFuturePayableEnd`) authorizes payable checkout through `maxAuthorizedPayableEndDate(relativeTo: now)` while continuing to reject arbitrary future times (`17:05` at `16:45`, `17:00` at `15:00`). Manual 5-minute, exact-minute, and `Giờ hiện tại` selections remain available and are never re-rounded.
  - **Non-Blocking Equipment Attendance-Time Overlaps & Immediate Custody Release**: Checking out immediately releases equipment (`returnedAt = now`), allowing another worker to receive the same equipment immediately even when the previous worker's rounded payable end extends slightly past the physical return time (e.g., Worker A returns `IL43` at 11:25 with payable end 11:30; Worker B receives `IL43` at 11:25). Live physical custody (`equipmentOccupied` / `Máy đang bận`) continues preventing two simultaneous active holders with explicit transfer confirmation.
  - Delivered as **`v2.2.0`, Build `15`** via `--release minor` under `D023` Fast Iteration, preserving bundle ID `com.dtadptvl.iltimesheet` and production endpoint `https://il.esma.eu.org`.

## D026 — Compact UX Refinement: Dedicated Identity Row, Local Save/Discard, Direct Returning-Worker Popup & Two-Column Time Picker (Owner-Approved)
- **Date**: 2026-12-25
- **Summary**:
  - **Daily Worker Card Layout (`AttendanceTabView.swift`)**: Dedicated full-width wrapping row for worker full name and birth year (never truncated), status badges & Site positioned beneath identity, and compact Stop / Plus / Pencil action buttons aligned alongside daily totals (`Tổng` + daily wage).
  - **Local Save/Discard in Attendance Details (`AttendanceSheets.swift`, `AppStore.swift`)**: Removed global `Hủy` / `Xong` from `Chi tiết chấm công` (replaced by a simple non-saving `Đóng` dismiss button). `Thêm phiên mới` and `Nhập nhanh` (renamed from `Nhập nhanh dạng văn bản (nâng cao)`) each expose local **X** (discard & collapse) and **Checkmark** (validate & save immediately via transactional `AppStore.commitTransaction`, refreshing list/totals/payroll/sync immediately without partial persistence on failure) right in their expanded headers; removed `Thêm vào danh sách`.
  - **Direct Returning-Worker Popup (`QuickAddWorkerSessionSheet`)**: Pressing `+` on a daily worker card opens a compact `Thêm phiên mới` popup preselecting that worker & date with only `Giờ vào`, `Giờ ra`, `Mã máy`, `Site`, and top-bar `X` / `✓` instead of reopening full `Vào ca`.
  - **Two-Column Time Picker (`DesignSystem.swift`)**: Replaced nested Hour → Minute menus in `DSTimeMinuteDropdown` and `DSEndTimeDropdown` with `DSTwoColumnTimePickerSheet` — simultaneously visible, independently selectable native wheel columns (`00–23` hours and `00, 05, ..., 55` minutes, plus 1-tap `Đang làm`, `Hiện tại`, `Gợi ý`, and `Phút lẻ` exact-minute toggle) applied consistently across check-in, checkout, adding/editing sessions, and bulk overrides.
  - Delivered as **`v2.2.1`, Build `16`** via `--release patch` under `D023` Fast Iteration, preserving bundle ID `com.dtadptvl.iltimesheet` and production endpoint `https://il.esma.eu.org`.

## D027 — Quick-Text Stale Overwrite Protection & End-to-End Equipment-Code Uniqueness (Owner-Approved)
- **Date**: 2026-12-25
- **Summary**:
  - **Lightweight Revision Check for Local `Nhập nhanh` (`AttendanceService.swift`, `AppStore.swift`, `AttendanceSheets.swift`)**: Added optional `expectedBaselineRevisions: [UUID: Int]?` to `AttendanceService.saveDaySessionsFromText` and `AppStore.saveDaySessionsFromTextResult`. `EditDayAttendanceSheet` snapshots the day's `(sessionId -> revision)` map when `Nhập nhanh` opens (`prepareQuickTextDefaults()`), refuses to silently overwrite unsaved `quickText` when other local edits or background sync arrive, displays a clear Vietnamese warning/error with a one-tap `"Tải lại giờ mới nhất"` refresh action, and prevents stale quick-text saves from silently overwriting or deleting newly synchronized sessions.
  - **Client + Server Equipment-Code Uniqueness (`db.mjs`, `sync.mjs`, `AttendanceService.swift`, `SelfHostedSyncEngine.swift`, `AppStore.swift`)**:
    - Normalized equipment codes by trimming whitespace and uppercasing (`IL43` == `il43` == ` IL43 `; leading zeros preserved, e.g., `IL04`).
    - Enforced database-level uniqueness via `CREATE UNIQUE INDEX IF NOT EXISTS idx_equipment_unique_canonical_code ON equipment(UPPER(TRIM(normalized_code)))` and sync-push conflict detection (`business_rule_cross_record` carrying the authoritative server `Equipment` payload).
    - Added self-healing canonical deduplication (`SelfHostedSyncEngine.reconcileCanonicalEquipment` + push conflict remapping in `mergeSyncResults`) so offline/concurrent duplicate equipment creations (including creations matching a soft-deleted server equipment code) automatically converge to a single canonical UUID, restore soft-deleted canonical IDs in place, remap child sessions/assignments, and preserve non-blocking equipment attendance-time reuse between workers.
    - Audited and reconciled the single confirmed exact canonical duplicate in live production (`IL43`: removed duplicate UUID after remapping its 1 soft-deleted historical session & 1 soft-deleted assignment to the canonical active UUID behind verified pre- and post-reconciliation encrypted R2 backups) while leaving ambiguous soft-deleted numeric legacy codes (`116`, `51`, 0 references) untouched and reported separately.
  - Delivered as **`v2.2.2`, Build `17`** via `--release patch` under `D023` Fast Iteration, preserving bundle ID `com.dtadptvl.iltimesheet` and production endpoint `https://il.esma.eu.org`.

## D028 — Responsive Web Application & Unified Worker Identification (`Năm sinh / CCCD`) (Owner-Approved)
- **Date**: 2026-12-25
- **Supersedes**: The V1 "no web administration interface" restriction (`D012` / earlier `AGENTS.md`).
- **Summary**:
  - **Unified Worker Identification (`Năm sinh / CCCD`) Across iOS, Backend & Web**:
    - Kept `birthYear: Int?` unchanged and added optional `cccd: String?` (12-digit string preserving leading zeros, additive SQLite column `workers.cccd` + `CREATE UNIQUE INDEX idx_workers_unique_cccd ON workers(cccd) WHERE cccd IS NOT NULL`).
    - Replaced `Năm sinh` input labels with a single `Năm sinh / CCCD` input auto-detecting 4-digit birth year, 12-digit Vietnamese CCCD, or optional empty value, rejecting invalid lengths/characters with concise Vietnamese feedback.
    - Masked CCCD as `••••••••XXXX` (last 4 digits only) in cards, tables, audit logs, and routine CSV/XLSX exports, while allowing authorized full viewing/editing inside Worker Detail/Edit and explicit opt-in full export (`includeFullCccd=1`).
    - Enforced backward-compatible sync: Build 18+ iOS (`Worker.encode(to:)`) and Web explicitly serialize `"cccd": null` when absent/cleared; `backend/server/src/sync.mjs` preserves existing stored `cccd` whenever an older Build ≤17 iOS client pushes a worker update omitting the `cccd` key.
  - **Online-Only Responsive Web Application (`web/` → Fastify `backend/server/public/` at `https://il.esma.eu.org`)**:
    - Built with React 19, TypeScript, Vite 6, and Tailwind CSS 4 (no separate host, database, PWA, or Next.js; `sourcemap: false` in production).
    - Desktop layout uses a slim sidebar and compact tables for efficient mouse/keyboard operation; smartphone layout (`390px+`) uses compact Build-16-style worker cards, 44px touch targets, bottom tab bar with safe-area padding, floating check-in/out actions, and zero horizontal page overflow.
    - Full feature parity across `Chấm công` (Day-First, check-in/out, bulk check-in/out, returning `+` popup, local X/Checkmark detail & `Nhập nhanh` with Build 17 baseline revision guard, two-column time picker, occupied-camera transfer), `Nhân công` (Workers + Equipment + Sites), `Tiền lương` (Monday–Sunday weekly payroll, partial/full payments, void), and `Báo cáo` (date-range/Site/Worker filters, direct CSV/XLSX downloads).
    - All web mutations execute through `POST /api/web/sync/push` → `applyPushOperations(db, 'web-operator', ops)` into SQLite `change_log` so iOS and Web converge bidirectionally with identical payroll, rounding, equipment uniqueness, and custody invariants.
  - **Web Authentication & Hardening (`backend/server/src/webAuth.mjs`, `app.mjs`, `cli.mjs`)**:
    - Initial passcode stored ONLY as a salted `scrypt` hash in protected MiniPC server secret `/srv/minipc/il-timesheet/secrets/web_passcode.hash` (`chmod 600`, mounted `:ro` at `/app/secrets/web_passcode.hash`, rotatable without image rebuild via `node src/cli.mjs hash-passcode`). Never committed to Git or bundled into frontend assets.
    - Opaque 256-bit CSPRNG server-side sessions (`web_sessions` storing SHA-256 hash only), `HttpOnly; Secure; SameSite=Strict` host-only cookie (`il_session`), 4h idle / 12h absolute timeout, session rotation on login, full server-side revocation on logout.
    - Synchronizer CSRF token (`X-CSRF-Token`, constant-time verified) + `Origin`/`Sec-Fetch-Site` verification on all state-changing `/api/web/*` endpoints.
    - SQLite-backed sliding-window login brute-force protection enforcing BOTH per-IP (5 failures / 15 min) AND global across all IPs (15 failures / 15 min) limits + 200ms failure delay.
    - Strict CSP, `X-Frame-Options: DENY`, `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`, HSTS, and `Cache-Control: no-store, private` on all API/HTML responses. Native iOS `/api/v1/*` bearer-token endpoints remain untouched and isolated from browser cookies.
  - Delivered as **`v2.3.0`, Build `18`** via `--release minor` under `D022`/`D023`, preserving bundle ID `com.dtadptvl.iltimesheet` and production endpoint `https://il.esma.eu.org`.

## D029 — Web/iOS Wire Compatibility, Atomic Web Mutations & Backend Attendance Invariants (Owner-Approved)
- **Date**: 2026-12-25
- **Closes**: All three independent review findings from Build 18 (P0 `RecordSource` incompatibility, P1 partial web mutation commits, P1 missing backend attendance interval/future/quick-text-baseline enforcement).
- **Summary**:
  - **P0 — `RecordSource` Wire Compatibility (`web/src/core/operations.ts`, `backend/server/src/sync.mjs`, `DomainModels.swift`)**:
    - Web-created and web-edited attendance sessions now emit `source: "server"` (already supported by Build 1–18 closed Swift `RecordSource` enum); server defensively normalizes any unknown/legacy `source` (including `"web_app"`) to `"server"` on write and pull; Build 19 `RecordSource.init(from:)` falls back cleanly to `.server` for any future unknown source string. Audited live production SQLite (`attendance_sessions` and `change_log`): 0 incompatible source values found (only `"ios_app"` and `"server"`).
  - **P1 — Atomic Web Mutations (`backend/server/src/sync.mjs`, `app.mjs`, `web/src/core/api.ts`, `App.tsx`, `AttendanceModals.tsx`)**:
    - `POST /api/web/sync/push` executes single logical web actions atomically (`atomic: true` default) inside one SQLite `db.transaction` so any conflict or constraint error rolls back all sibling attendance, equipment assignment, `change_log`, and `applied_operations` rows cleanly. Bulk web actions send per-worker atomic `groups` (`applyPushOperationGroups`) so each worker's session + assignment commits or rolls back atomically with clear per-worker reporting. Native iOS `/api/v1/sync/push` remains untouched (`atomic: false`).
  - **P1 — Backend Attendance Invariants & Server Quick-Text Baseline (`backend/server/src/sync.mjs`, `app.mjs`, `AttendanceModals.tsx`)**:
    - Server validates real calendar `workDate`, minute bounds, start/end ordering, no arbitrary future dates/times (preserving approved worker-friendly rounding including exact `HH:45 → (HH+1):00`), and no overlapping intervals for the same worker on the same date inside the transaction, while preserving adjacent/contiguous sessions, overlapping payable equipment reuse between different workers, legacy incomplete records, and unchanged historical edits.
    - Web `Nhập nhanh` sends `workerDayBaseline: { workerId, workDate, expectedRevisions }` verified against live authoritative SQLite `attendance_sessions` inside the atomic transaction so concurrent edits cannot silently overwrite newer attendance even when the browser snapshot is stale.
  - Delivered as **`v2.3.1`, Build `19`** via `--release patch` under `D022`/`D023`, preserving bundle ID `com.dtadptvl.iltimesheet` and production endpoint `https://il.esma.eu.org` (followed by backend-only hotfix `1776843e` enforcing strict wire types & unconditional `atomic: true`).

## D030 — Compact Attendance UX & Site-Based Operational Management (Owner-Approved)
- **Date**: 2026-12-26
- **Summary**:
  - **Compact Attendance UX Across iOS & Web**:
    - **Bulk Check-In (`Vào hàng loạt`)**: Removed the redundant bottom `Vào ca (n nhân công)` button on iOS (keeping only navigation-bar `Hủy`/`Xong` disabled when invalid; equivalent unambiguous `Hủy`/`Xong` on Web), compact unselected cards, single-line equipment dropdown (`Chọn máy` or selected code with camera icon + chevron) paired on one row with `Giờ riêng`, removed per-worker missing-equipment badges while keeping the aggregate warning banner, and updated search placeholders to include CCCD.
    - **Bulk Checkout (`Ra hàng loạt`)**: Opens with `0/N` selected by default every time (never preselecting workers), explicit `Chọn tất cả`/`Bỏ chọn hết` toggle, normal blue selection treatment, compact 2-line worker cards (identity + check-in/camera), compact right-side clock icon (or compact actual custom time when set), and preserved shared checkout-time selector while toggling selections.
    - **Compact Daily Attendance Cards (`Chấm công`)**: Two-column layout (left: small colored status dot `●` + full wrapping worker identity, compact chronological intervals + camera code, single-line `Tổng Xh · Y đ`; right: compact vertical Stop/Plus and Pencil action buttons). Removed the Site label completely from ordinary daily attendance cards while continuing to show each session's recorded Site in `Chi tiết chấm công` and individual session details. Desktop web retains compact tables.
  - **Site-Based Operational Management & Transfers**:
    - Added persistent optional `siteId` ownership to `Worker` and `Equipment` (additive SQLite `site_id` columns + indexes in `db.mjs`, explicit JSON `"siteId"` serialization in Swift & Web, and Build ≤19 server omission protection preserving existing `siteId`).
    - Promoted Site to an application-wide operational scope switched in iOS `Cài đặt` (persisted locally via `UserDefaults`) and Web sidebar/top bar (persisted locally via `localStorage`), scoping Attendance, Workers, Equipment, Payroll, Reports (with explicit `Tất cả Site` consolidated option), searches, selections, and inline creation without affecting other devices.
    - Enforced global cross-Site uniqueness for equipment codes and CCCD numbers while offering direct `Chuyển Site` workflows instead of creating duplicates; blocked active-worker and active-custody-equipment transfers and prevented concurrent transfer-vs-check-in races on the server (allowing safe initial assignment from `null` to an active session's matching Site during live migration).
    - Preserved historical session `siteId`s verbatim (handling pre-v2.4.0 `siteId == nil` sessions under canonical `Trịnh Xá` without rewriting history, while newly created Sites start 100% empty) and reconciled cross-Site daily/weekly payroll & CSV/XLSX exports by computing the combined 8-hour daily threshold and 5,000 VND rounding once across all Sites, allocating per-Site wages via exact largest-remainder integer allocation, and preserving authoritative worker-level payments with zero duplication.
  - Delivered as **`v2.4.0`, Build `20`** via `--release minor` under `D022`/`D023`, preserving bundle ID `com.dtadptvl.iltimesheet` and production endpoint `https://il.esma.eu.org`.

## D031 — Independent Site Workspaces, Upgrade Backfill & Compact Live Attendance (Owner-Approved)
- **Date**: 2026-12-26
- **Supersedes (partial)**: `D030`'s global cross-Site equipment/CCCD uniqueness, `Chuyển Site` transfer workflows, and cross-Site combined 8-hour daily threshold & largest-remainder wage allocation.
- **Summary**:
  - **Independent Site Management & Site-Local Uniqueness**:
    - Each Site operates as an independent operational workspace sharing the single SQLite database (independent Workers, Equipment, Attendance, Custody, Payroll, Payments, Reports).
    - Replaced global unique indexes with Site-local unique indexes in `backend/server/src/db.mjs` (`idx_equipment_unique_site_code` on `(COALESCE(site_id, ''), UPPER(TRIM(normalized_code)))` and `idx_workers_unique_site_cccd` on `(COALESCE(site_id, ''), cccd) WHERE cccd IS NOT NULL`) and updated client (`AttendanceService.swift`, `SelfHostedSyncEngine.swift`, `operations.ts`) and server (`sync.mjs`) uniqueness/restoration/reconciliation logic so identical names, CCCDs, and equipment codes can coexist independently across Sites while remaining unique and restoring soft-deleted identities within the same Site. `SelfHostedSyncEngine.reconcileCanonicalEquipment` groups strictly by `(siteId, normalizedCode)` so it never merges equipment across Sites.
    - Removed all `Chuyển Site` UI, transfer dialogs, cross-Site ownership warnings, and cross-Site transfer endpoints/methods across iOS and Web.
  - **Independent Site Payroll & Reporting**:
    - Removed `allocateDailyWageBySite` and cross-Site 8-hour threshold combining across Swift (`PayrollEngine.swift`, `ReportingEngine.swift`), Backend (`export.mjs`), and Web (`payroll.ts`, `ReportsView.tsx`).
    - Daily thresholds (`<8h` 25k/h, `>=8h` 30k/h, rounded up to 5,000 VND) and weekly balances/payments are computed strictly per Site (`4h Site 1 + 4h Site 2 = 200,000 VND` combined report total, never `240,000 VND`).
  - **Automatic Build ≤20 Upgrade Site Ownership Backfill**:
    - Resolved the Build 20 upgrade defect where legacy Build ≤19 clients pulled server migration `change_log` entries without decoding `siteId` and advanced `lastSyncSeq` past them, leaving local workers/equipment unassigned (`siteId == nil`).
    - Added `SyncMetadata.didBackfillSiteOwnership` + `?backfillSiteOwnership=1` on `GET /api/v1/sync/pull` returning authoritative `siteOwnershipBackfill: { sites, workers, equipment }`, automatically applied non-destructively on first foreground sync without resetting `lastSyncSeq` or losing offline pending mutations/active sessions/custody.
  - **Live Active-Session Display, Adaptive Compact Cards, Clear Site Bar & Non-Obstructed Actions**:
    - Added pure local 1-minute timers (`TimelineView(.periodic(from: .now, by: 60))` + `scenePhase` on iOS; `setInterval(60_000)` + `visibilitychange` on Web) displaying active sessions as `● 07:00 · 3h05p` (static green indicator, no seconds/animations/API calls, future-safe clamping) and a small informational amber lightning icon (`⚡` / `bolt.fill` / `Zap`) when cumulative daily duration in the selected Site reaches `>= 8h` (without altering official completed-session payroll), eliminating misleading lone `Tổng 0h` totals on active workers.
    - Daily worker cards adapt action layout: 1-session cards place Stop/Plus and Pencil horizontally to eliminate wasted vertical height; multi-session cards stack them vertically.
    - Replaced cramped toolbar Site pills with a full-width non-collapsing `DSActiveSiteBar` across all 4 iOS tabs (with 1-tap Site switching) and removed redundant Site selectors from ordinary attendance-entry forms (`Vào ca`, `Vào hàng loạt`, `Thêm phiên mới` popup) while keeping recorded Site visible in `Chi tiết chấm công`.
    - Replaced bottom-right floating FAB overlays with docked bottom action bars (`.safeAreaInset(edge: .bottom)` `DSDockedAttendanceActionBar` on iOS; docked action strip above mobile bottom nav on Web) so zero worker cards or right-side action buttons are ever obscured at any scroll position.
  - Delivered as **`v2.5.0`, Build `21`** via `--release minor` under `D022`/`D023`, preserving bundle ID `com.dtadptvl.iltimesheet` and production endpoint `https://il.esma.eu.org`.

## D032 — Sync Safety (`independent_sites` 426 Gate & Pull-Before-Push Ownership Protection) & Refined Session Duration Display (Owner-Approved)
- **Date**: 2026-12-26
- **Supersedes (partial)**: `D031`'s static active-session format (`● 07:00 · 3h05p`, no animation) solely for the active session row display (replacing the redundant session green dot with compact `17h • 1h` where only the active duration pulses subtly in green with Reduce Motion support).
- **Summary**:
  - **P1 Legacy Client Capability Gate (`HTTP 426 Upgrade Required`)**:
    - Both `POST /api/v1/sync/push` and `GET /api/v1/sync/pull` in `backend/server/src/app.mjs` require the `independent_sites` capability (sent via `X-IL-Capabilities: shift_schedules,independent_sites` on push & pull and `capabilities=shift_schedules,independent_sites` on pull).
    - Clients lacking `independent_sites` (Build ≤20, which reconcile equipment globally by code) receive HTTP `426` (`error: "upgrade_required"`, clear Vietnamese upgrade prompt) rather than `401`/`403`, preventing cross-Site equipment merges while preserving pairing credentials, local records, and pending offline queues.
    - Added explicit `SyncError.upgradeRequired(String)` in `SelfHostedSyncEngine.swift` (`isPermanentAuthFailure == false`, `isTransientRetryable == false`).
  - **P1 Offline Site-Ownership Protection (Client Pull-Before-Push + Server Invariants)**:
    - In `SelfHostedSyncEngine.executeNetworkRoundTrip`, when `batch.backfillSiteOwnership == true`, pending pushes are deferred so a pull-only `backfillSiteOwnership=1` pass runs FIRST, applying authoritative `siteId` onto both unprotected and protected-pending local workers/equipment (preserving offline edits, active sessions, and equipment custody while refreshing pending mutation `operationId`s) before Pass 2 pushes the pending mutations with their recovered `siteId`s.
    - In `backend/server/src/sync.mjs`, existing assigned workers/equipment (`existingSiteId !== null`) NEVER lose their authoritative Site when a stale payload sends `siteId: null` or omits `siteId` (server preserves `existingSiteId`), and any attempt to move an established Site-local worker/equipment to a different Site is rejected with `conflict` (`business_rule_cross_record`), while genuinely unassigned legacy records (`existingSiteId === null`) continue to accept valid initial Site assignment.
  - **Refined Attendance Session Row Display (iOS & Web)**:
    - Completed session rows display `17h–20h • 3h` (`MinuteFormatter.formatClockVietnamese` / `formatClockVietnamese` in primary text + `•` + static `MinuteFormatter.formatLiveElapsed` / `formatLiveElapsed` in secondary color + camera code on the same row).
    - Active session rows display `17h • 1h` (static primary start time, redundant session green dot and `Đang làm` removed while keeping the worker-name status dot, and subtle opacity-only pulsing green animation applied solely to the live elapsed duration — respecting `@Environment(\.accessibilityReduceMotion)` on iOS and `prefers-reduced-motion: reduce` on Web, with zero layout shift and immediate stop on checkout).
  - Delivered as **`v2.5.1`, Build `22`** via `--release patch` under `D022`/`D023`, preserving bundle ID `com.dtadptvl.iltimesheet` and production endpoint `https://il.esma.eu.org`.

## D033 — Duration Readability Accent & iOS Pulsing Animation Fix (Owner-Approved Presentation Release)
- **Date**: 2026-12-26
- **Summary**:
  - **Completed Duration Amber/Gold Accent**: Replaced low-contrast secondary gray completed durations with a brighter amber/gold token (`DSColor.durationAccent = adaptive(light: 0xC26A00, dark: 0xFBBF24)` on iOS; `text-[#C26A00] dark:text-amber-400` on Web) while keeping completed durations static and preserving primary time-range text, blue camera codes, and blue wages.
  - **iOS Pulsing Animation Root Cause & Fix**: Identified that `contentSection(snapshot:liveNow:)` in `AttendanceTabView.swift` applied `.transaction { $0.animation = nil }` across the card subtree, stripping `Transaction.animation` from `PulsingLiveDurationText`'s `withAnimation(.repeatForever)` and leaving active durations static on physical iPhone. Replaced `.transaction { $0.animation = nil }` with `.animation(nil, value: snapshot.listIdentity)` (preserving instant date/filter/Site switches without suppressing descendant animations) and drove `PulsingLiveDurationText` directly via a leaf `TimelineView(.animation(minimumInterval: 1.0 / 24.0))` cosine opacity wave (`0.45 ↔ 1.0`, `2.2s` period, synchronized across rows/totals, bypassed with plain static `Text` when `accessibilityReduceMotion` is enabled, zero layout shift, zero DB/API calls, immediate stop upon checkout).
  - **Pulsing Cumulative Ongoing Total**: When a worker has an active session (multi-session or `>= 8h`), the daily total renders `Tổng` (static) + pulsing green cumulative duration (e.g. `Tổng 6h15p`, plus amber `⚡` at `>= 8h` and official completed wage if `> 0`) on both iOS and Web, returning to static presentation when all sessions complete without modifying official payroll.
  - Visually verified on iPhone 17 Pro Max Simulator across multi-frame pulse captures in Light Mode (`5` animated bands, `maxDelta = 114`), Dark Mode (`5` animated bands, `maxDelta = 94`), and Reduce Motion (`0` changed pixels), with `db_mtime_unchanged = true`.
  - Delivered as frontend-only **`v2.5.2`, Build `23`** via `--release patch` under `D022`/`D023` (zero backend/DB/sync/payroll changes; Web bundle deployed to `https://il.esma.eu.org`).

## D034 — Flexible 7-Day Payroll Cycles, 1,000 VND Daily Rounding, Overlap-Safe Payments & Print-Ready Cash Payment Sheets (Owner-Approved)
- **Date**: 2026-12-26
- **Supersedes (partial)**: Earlier Monday–Sunday fixed payroll week assumptions and `5,000 VND` upward daily wage rounding for payroll periods from `2026-12-20` onward (historical dates `< 2026-12-20` retain `5,000 VND` rounding via `PayrollRule.v1Default`, and legacy unallocated Monday–Sunday payments remain untouched).
- **Summary**:
  - **Seven-Day Payroll Cycles (`Sunday–Saturday` Default + Custom Start Dates)**:
    - Default cycle runs **Sunday–Saturday** (`Asia/Ho_Chi_Minh`) with scheduled payday on the following **Sunday** (`start + 7`). Opening the Payroll tab on Sunday defaults to the cycle that ended yesterday (`today - 7`, e.g. Sunday `27/12/2026` opens `20/12/2026–26/12/2026`); Mon–Sat defaults to the current Sunday cycle.
    - Operators can select any calendar date as custom cycle start (`end = start + 6`, `payday = start + 7`, strictly 7 consecutive days), navigate ±7 days, or jump `Về kỳ mặc định`. Removed Monday-normalization from `PaymentRecord.init`, `PayrollEngine.weeklyPayroll`, `AttendanceService`, `ExportImportEngine`, `ReportingEngine`, backend `export.mjs`/`sync.mjs`, and Web `payroll.ts`/`operations.ts`.
  - **1,000 VND Daily Wage Rounding (Effective `2026-12-20`)**:
    - Added versioned `PayrollRule.v2Default` (`effectiveFrom: 2026-12-20`, `thresholdMinutes: 480`, `25,000 / 30,000 VND/h`, `roundingStepVND: 1,000`) seeded in Swift, Web, and SQLite `payroll_rules`, using exact integer arithmetic (`ceil((minutes * rate) / (60 * 1000)) * 1000`). Verified all 8 owner acceptance examples (`4h=100k`, `4h05p=103k`, `4h30p=113k`, `7h59p=200k`, `8h=240k`, `8h01p=241k`, `8h05p=243k`, `8h30p=255k`) and historical `< 2026-12-20` `5,000 VND` preservation across iOS, Web, and Backend.
  - **Overlap-Safe Duplicate-Payment Prevention & Stale-Amount Guards**:
    - New payments store deterministic oldest-outstanding-day-first day-level allocations (`PaymentDayAllocation { workDate, amountVND }`) on `PaymentRecord.allocations` plus optional `cycleEnd`.
    - Overlapping custom cycles attribute paid amounts strictly per day (`paidAttribution`) so already-settled days cannot be double-paid across overlapping cycles, while partial payments, voids, attendance edits after payment, independent Site histories, and legacy unallocated Monday–Sunday payments remain accurate.
    - Both client (`AttendanceService`, `operations.ts`) and server (`backend/server/src/sync.mjs`) enforce authoritative outstanding validation and optional `expectedOutstandingVND` stale-export guards (stripped before DB persistence) so concurrent iOS/Web payments or post-export attendance changes cannot silently double-pay or overpay.
  - **Print-Ready Cash Payment Sheets (`Xuất bảng ký nhận` — PDF & XLSX)**:
    - Implemented native iOS `CashPaymentSheetBuilder` + `CashPaymentSheetXLSXExporter` + `CashPaymentSheetPDFRenderer` (`UIGraphicsPDFRenderer`, Share Sheet) and backend/Web `backend/server/src/paymentSheet.mjs` (`pdfkit` + embedded `fonts-dejavu-core` `DejaVuSans.ttf`, authenticated `GET /api/web/export/payment-sheet/{pdf,xlsx}`).
    - A4 landscape (`841.89 × 595.28 pt` PDF; `paperSize="9"`, `orientation="landscape"`, `fitToWidth="1"`, `_xlnm.Print_Titles` repeating header row, live `<f>SUM(...)` formulas with cached `<v>`, numeric currency `#,##0` & Excel duration serials in XLSX), 1 worker per row, Vietnamese personal-name sorting, duplicate-name disambiguation only where needed (birth year / masked CCCD), zero full CCCD / equipment codes / session intervals, conditional `Tổng lương`/`Đã trả`/`Thực nhận` columns (only `Thực nhận` when no prior/partial payments exist), wide empty `Ký nhận` column, repeated headers on multi-page sheets, totals reconciliation, confirmation sentence (`"Người ký nhận xác nhận đã nhận đủ số tiền tại cột Thực nhận."`), and `Người lập bảng` / `Người chi tiền` signature blocks. Exporting NEVER records a payment.
  - **Server Compatibility Gate (`flexible_payroll`)**:
    - Extended `/api/v1/sync/push` and `/api/v1/sync/pull` capability check to require both `independent_sites` and `flexible_payroll` (`HTTP 426 Upgrade Required`, never `401/403`, preserving pairing credentials and pending offline edits) so older Build ≤23 clients cannot sync conflicting 5,000 VND / Monday-only payment calculations.
  - Delivered as **`v2.6.0`, Build `24`** via `--release minor` under `D022`/`D023`, preserving bundle ID `com.dtadptvl.iltimesheet` and production endpoint `https://il.esma.eu.org`.

## D035 — Authoritative Daily Payment Allocations & Durable iOS Payment Confirmation Guards (Owner-Approved P1 Hotfix)
- **Date**: 2026-12-26
- **Summary**:
  - **P1-1 Authoritative Server Daily Allocations & Payment Immutability (`backend/server/src/sync.mjs`, `payroll.mjs`)**:
    - Exposed per-day `remainingByDay` from `computeOldestDayFirstAllocations` and made the server strictly authoritative for every new active payment: rejects allocations outside `[cycleStart, cycleEnd]`, duplicate dates, non-positive/non-integer amounts, sums not equal to `amountVND`, any day allocation exceeding that day's remaining unpaid obligation (closing the `50k Web + stale 100k iOS on Dec 23` corruption bug), and any mismatch against deterministic oldest-outstanding-day-first allocations (never silently reinterpreting stale payment intent).
    - Removed the `computed.totalWageVND > 0` and `allowOverpayment` bypasses on new payments so zero-wage or overpayment attempts are unconditionally rejected, and enforced mandatory `expectedOutstandingVND` on new active payment creations (blocking legacy Build ≤24 payment bypasses without blocking unrelated attendance operations).
    - Locked immutable accounting fields (`workerId`, `weekStart`, `cycleEnd`, `amountVND`, `idempotencyKey`, `allocations`) on existing payment updates and forbade un-voiding voided payments while preserving legitimate void/note workflows.
    - Updated partial-overlap attribution for legacy unallocated payments to conservative `min(amountVND, overlapWage)` across Swift, Backend, and Web to prevent duplicate payment without inventing historical allocations.
  - **P1-2 Durable Outbox Confirmation Guards & Confirmed-vs-Live UI Consistency (`DomainModels.swift`, `AttendanceService.swift`, `SelfHostedSyncEngine.swift`, `PayrollTabView.swift`, `PayrollView.tsx`)**:
    - Added transient `expectedOutstandingVND: Int?` onto `PendingMutation` (persisted across app restarts & offline periods in the durable outbox without polluting permanent `PaymentRecord` history) for both single and bulk payments, transmitted verbatim via `WireEntityPayload` (`WirePaymentPushRecord`) without recomputing before sync.
    - Enhanced `.payment` sync conflict descriptions with worker name, cycle dates, paid amount, and original confirmed expected balance so stale rejections surface visibly for cash reconciliation and are never silently marked synced. Also fixed `SelfHostedSyncEngine.entityOrder` to push `.workSite` (`0`) before `.worker`/`.equipment`/`.session`.
    - Snapshotted presented outstanding amounts when opening single and bulk payment modals on both iOS and Web: if live balances drift before confirmation, affected workers (`old → new`) are highlighted and confirmation is paused until explicitly refreshed; partial bulk failures remain clearly listed instead of blindly dismissing.
  - Delivered as **`v2.6.1`, Build `25`** via `--release patch` under `D022`/`D023`, preserving bundle ID `com.dtadptvl.iltimesheet` and production endpoint `https://il.esma.eu.org`.

## D036 — Casio-Style Binary Blinking & Live Cumulative Wage Accumulation (Owner-Approved Presentation Release)
- **Date**: 2026-12-26
- **Supersedes (partial)**: `D033`'s 24 FPS smooth cosine opacity pulsing (`PulsingLiveDurationText` / `.animate-live-pulse`), replacing it with lightweight sharp binary Casio LCD-style blinking while keeping `D033`'s amber/gold completed duration accent and static element hierarchy intact.
- **Summary**:
  - **Sharp 500 ms Casio LCD Binary Blinking (iOS & Web)**:
    - Replaced 24 FPS cosine pulsing with a shared-epoch 2 Hz binary blink (`500 ms` visible at `opacity: 1` / `500 ms` invisible at `opacity: 0`, instant transitions, zero fade/easing/scaling, zero layout shift): `CasioBlinkText` on iOS (`TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 0.5))` + `.transaction { $0.animation = nil }`) and `.animate-casio-blink` (`@keyframes il-casio-blink`, `1s steps(1, end) infinite`) with mount-time wall-clock phase offset (`CasioBlinkSpan`) on Web.
    - Applied exclusively to: active-session elapsed duration (green), cumulative daily working duration (green), and estimated cumulative daily wage (blue), all synchronized in the same phase.
    - Kept strictly static: worker name/identity, green status dot beside worker name, start/end times, completed durations (amber/gold), equipment codes, separators/labels (`Tổng`, `·`, `~`), amber 8-hour lightning icon (`⚡`), and action buttons.
    - Respects `accessibilityReduceMotion` on iOS and `prefers-reduced-motion: reduce` on Web by rendering continuously without blinking.
  - **Presentation-Only Live Cumulative Wage Estimate (`PayrollEngine.liveDailyEstimate` / `computeLiveDailyEstimate`)**:
    - Reuses effective-date exact integer-minute payroll rules (`<480m -> 25,000 VND/h`, `>=480m -> 30,000 VND/h`, ceil to `1,000 VND` from `2026-12-20`, independent per Site & calendar day) and clamps invalid/future timestamps to `0` and stale historical unclosed active sessions to `1440 - startMinute`.
    - Multi-session active workers show `Tổng` (static) + blinking green cumulative duration + static `⚡` (at `>= 8h`) + static `· ~` + blinking blue estimate (e.g. `Tổng 6h15p · ~157.000 đ`); single active session workers omit duplicate daily duration while still showing static `~` + blinking blue estimate (and `⚡` at `>= 8h`).
    - Updates every minute via the existing local timer; 500 ms blink ticks never recompute wages, mutate SQLite/local JSON, or trigger network sync. Strictly presentation-only: official daily/weekly payroll, payments, cash payment sheets, and reports remain untouched; checkout immediately stops blinking, removes `~`, and renders the static official blue wage.
  - Delivered as frontend-only **`v2.6.2`, Build `26`** via `--release patch` under `D022`/`D023` (zero backend/DB/sync protocol changes; Web static bundle deployed to `https://il.esma.eu.org` while backend remains `2.6.1` / schema `v3`).
