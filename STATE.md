# STATE.md — Current Project State

Last updated: 2026-12-25 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M23 — IL Timesheet **v2.3.1 — Build 19** (+ Backend Integrity Hotfix): Web/iOS Compatibility & Data Integrity (`D029`) — **COMPLETED, VERIFIED, DEPLOYED LIVE AT `https://il.esma.eu.org`, PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in Backend Integrity Hotfix (post-Build 19, backend-only; iOS stays at `v2.3.1 — Build 19`)**:
  - **Strict Wire-Format Data Types ([sync.mjs](backend/server/src/sync.mjs))**: Added `parseStrictWorkDate()` and `parseStrictOptionalInteger()` enforcing canonical `YYYY-MM-DD` strings and strict JS integer-or-`null` minute fields unconditionally on `session` (including soft-deletes), plus strict canonical date/integer checks on `equipmentAssignment` and `shiftSchedule`, and persisting the canonical normalized values into `effectiveRecord` (`attendance_sessions`, `change_log`, and `pullSince` responses). Rejects string minutes (`"450"`/`"690"`), booleans, empty/whitespace strings, fractional numbers, and malformed/padded dates. Production audit confirmed **0 affected records** across all `103` `attendance_sessions` rows and `238` `change_log` session entries.
  - **Mandatory Atomic Web Mutations ([app.mjs](backend/server/src/app.mjs))**: Hardcoded `atomic: true` in `POST /api/web/sync/push`, removing the `body.atomic !== false` bypass while preserving independent per-worker atomic `groups`, server-side `workerDayBaseline` validation, and the untouched native iOS `/api/v1/sync/push` protocol (`atomic: false`).
- **Completed & Verified in M23 (v2.3.1 — Build 19)**:
  - **P0 — Web/iOS `RecordSource` Wire Compatibility**:
    - Replaced `'web_app'` with already-supported wire value `'server'` in [types.ts](web/src/core/types.ts) and [operations.ts](web/src/core/operations.ts) (`buildRecordSessionOps`, `buildQuickTextSaveOps`) so Build 18 closed-enum iOS clients decode all web-created and web-modified sessions without upgrading.
    - Added `normalizeSessionSource(raw)` in [sync.mjs](backend/server/src/sync.mjs) normalizing unrecognized/legacy source strings (including `'web_app'`) to `'server'` on write (`upsertEntityRow`) and defensively during `pullSince`.
    - Added forward-compatible `RecordSource.init(from:)` in [DomainModels.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Models/DomainModels.swift) falling back to `.server` for unknown future source values.
    - Read-only production audit of `/app/data/il_timesheet.db` confirmed **0 incompatible records** (`attendance_sessions`: `ios_app: 55, server: 48`; `change_log`: `ios_app: 119, server: 119`; 0 `web_app` entries) — no production data repair was required.
  - **P1 — Atomic Web Attendance Mutations**:
    - Added single-transaction `atomic` mode (`AtomicRollbackError`) to `applyPushOperations` and per-worker atomic group runner `applyPushOperationGroups` in [sync.mjs](backend/server/src/sync.mjs).
    - Updated `POST /api/web/sync/push` in [app.mjs](backend/server/src/app.mjs) to default `atomic: true`, accept optional `workerDayBaseline`, and process per-worker atomic `groups` (each worker's attendance + equipment changes either commit together or roll back cleanly with zero partial state, while unrelated sibling workers in bulk actions can still succeed independently). Preserved native iOS `POST /api/v1/sync/push` protocol untouched (`atomic: false`).
    - Wired `workerDayBaseline` for web `Nhập nhanh` (`DayDetailModal`) and per-worker atomic `groups` for `BulkCheckInModal` & `BulkCheckoutModal` across [api.ts](web/src/core/api.ts), [App.tsx](web/src/App.tsx), [AttendanceView.tsx](web/src/views/AttendanceView.tsx), and [AttendanceModals.tsx](web/src/components/AttendanceModals.tsx).
  - **P1 — Backend Attendance Invariants & Server-Side Quick-Text Baseline Guard**:
    - Enforced authoritative server-side invariants inside the SQLite transaction in [sync.mjs](backend/server/src/sync.mjs): valid real calendar `workDate`, minute bounds (`0..1439` start, `1..1440` end), strict `end > start` ordering for completed sessions, non-future date/time guard preserving approved worker-friendly checkout rounding (including exact `HH:45 → (HH+1):00`) without retroactively rejecting unchanged historical fields, and same-worker same-day non-overlapping interval checks (`startA < endB && endA > startB`, active treated as `[start, 1440)` — preserving contiguous back-to-back sessions and cross-worker equipment reuse).
    - Enforced server-side `workerDayBaseline` conflict check (`validateWorkerDayBaseline`) inside the same atomic transaction so concurrent edits from another device prevent stale web `Nhập nhanh` saves from silently overwriting newly synced sessions.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.3.0`, Build `18`): `b38d21f07b97f6c02ef63ed806ec3ede765fb2fb` (provenance `a6dc65e2bbc83f7ad52dd7b00010cda676a6fdd8`)
  - **Current delivered release (`v2.3.1`, Build `19`) implementation commit**: `aca1f6895de2d7f01d58c621f7706c9900599b00`
- **Local Xcode 26.3 v2.3.1 (Build 19) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.3.1`** / **`19`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,271,297 bytes` (`2.17 MiB`)
  - SHA-256: `fd6f2b17cfeb17534efa6fb03dae996b38b53690c2784e01840cc27e3b2a5a88`
- **Telegram Delivery**:
  - **v2.3.1 — Build 19 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 101`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2271297`).
- **Production Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL: `https://il.esma.eu.org` (`{"ok":true,"db":"ok","service":"il-timesheet","version":"2.3.1","schemaVersion":3}`)
  - Production compatibility & wire-type audit: `bad_sources = 0`, `badSessions = []` (`103/103` valid), `badLogs = []` (`238/238` valid).
  - SQLite health: `integrity_check = ok`, `foreign_key_check = []`, baseline production records preserved verbatim (`workers: 23`, `equipment: 22`, `sessions: 103`, `payments: 0`, `activeDevices: 2`).
  - Hotfix pre-deployment encrypted R2 backup: `hourly/il-timesheet-20261225T152827Z.tar.gz.enc` (`120,048` bytes, SHA-256 `116426fb2249856d0bb866540c1b440ecc2cabbaf68cdb701374b5fe1fe5ae70`).
  - Hotfix post-deployment encrypted R2 backup: `hourly/il-timesheet-20261225T152856Z.tar.gz.enc` (`120,048` bytes, SHA-256 `1429f738aa4ecc7370ec4c4d5ac44a3f3f7b7c47e7647409005ddc263fbc6e44`).
  - Rollback path: pre-hotfix `v2.3.1` backend files preserved at `/home/home/il-timesheet-rollback-v2.3.1-pre-hotfix/` and `v2.3.0` bundle at `/home/home/il-timesheet-rollback-v2.3.0/` alongside encrypted SQLite backups on MiniPC & Cloudflare R2.
- **Passcode Rotation Procedure (No Rebuild Required)**:
  - Run on MiniPC: `printf '%s' '<new_passcode>' | docker exec -i minipc-il-timesheet node src/cli.mjs hash-passcode > /srv/minipc/il-timesheet/secrets/web_passcode.hash && chmod 600 /srv/minipc/il-timesheet/secrets/web_passcode.hash` (takes effect immediately on next login).

## 3. Actual Verification Results
- **Actual Swift Synchronization Decoding Verification** (`swift test --package-path Packages/ILTimesheetCore --filter "build19SwiftDecodingOfBackendWebPayloads|workerIdentifierCCCDAndBirthYear|staleQuickTextSaveProtection"`): **3/3 PASS** (`0.175s`). `build19SwiftDecodingOfBackendWebPayloads` executes real Node `db.mjs` + `sync.mjs`, asserts zero `"web_app"` and `"source":"server"` in raw wire JSON (proving strict Build 18 closed-enum compatibility), decodes both full snapshot and incremental `SyncPullResponse` payloads via `SelfHostedJSONCodec.makeDecoder()`, and verifies Build 19 forward-compatible `RecordSource` fallback on `"web_app"`.
- **Backend SQLite, Transaction Rollback & Invariant Integration Tests** (`cd backend/server && npm test`): **11/11 PASS** (`1.14s`) — covers `'web_app' → 'server'` normalization, idempotent retry, forced-failure checkout rollback (zero partial session, equipment assignment, or `change_log` seq changes), per-worker atomic bulk group rollback alongside independent sibling worker success, concurrent overlapping same-worker session rejection, contiguous `11:30–17:00` rounded-checkout acceptance at `16:45` VN time, arbitrary future `17:05` & future-date rejection, cross-worker equipment overlap acceptance, and server-side `workerDayBaseline` stale quick-text rejection.
- **Web TypeScript Core Tests & Production Build** (`cd web && npm test && npm run build`): **4/4 PASS** (`0.227s`) + `tsc --noEmit && vite build` clean (`index-CpA0OpH3.js` `102.51 kB` gzip, `index-BFxBkMnt.css` `7.53 kB` gzip, `sourcemap: false`).
- **Live Production HTTPS Verification (`https://il.esma.eu.org`, read-only)**: `/health/ready` → `200` (`version: "2.3.1"`), `GET /` → `200`, unauthenticated `/api/web/sync/pull` → `401`, unauthenticated `/api/v1/auth/me` → `401`.
- **Intentionally Skipped (D023)**: XCUITest, Simulator recordings/screenshots, comprehensive UI automation suites, and GitHub Actions waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.3.1 (Build 19)** (`ILTimesheet-unsigned.ipa`) over the existing paired installation on **iPhone 16 Pro Max (iOS 27.0)** without reinstalling or re-pairing, confirming paired credentials and production data remain intact, Settings displays `v2.3.1 (Build 19)`, and attendance created/edited on `https://il.esma.eu.org` synchronizes cleanly to iOS (and vice versa).
