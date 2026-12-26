# STATE.md — Current Project State

Last updated: 2026-12-26 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M34 — IL Timesheet **v2.7.1 — Build 30**: Site Lifecycle & Future-Start Sync Integrity Hotfix (`D040`) — **COMPLETED, VERIFIED ACROSS SWIFT / BACKEND / WEB + LIVE SWIFT-TO-FASTIFY+SQLITE E2E (ALL 10 FUTURE-START CASES), DEPLOYED LIVE AT `https://il.esma.eu.org` BEHIND ENCRYPTED R2 BACKUPS WITH EXACT DEC 20–26 PAYROLL PARITY, PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M34 (v2.7.1 — Build 30)**:
  - **P1-1 — Immutable Historical Site Identity (`db.mjs`, `sync.mjs`, `export.mjs`, `DomainModels.swift`, `AttendanceService.swift`, `web/src/core/operations.ts`)**:
    - Replaced mutable `"Trịnh Xá"` name-based fallback with immutable `WorkSite.isLegacyDefault: true` + server `meta['legacy_default_site_id']`, anchored in production onto original Site UUID `E0CD4645-529A-401D-BFDF-9CCDD06A0CF3` (replicated via `change_log` `seq 662` with zero mutations to historical sessions, timestamps, minutes, wages, or payments).
    - Renaming `Trịnh Xá` → `Trịnh Xá 1`, creating a new Site named `Trịnh Xá`, archiving, restoring, syncing, or reinstalling never detaches or hijacks historical `siteId == nil` records, payroll totals, payment allocations, deletion safeguards, or actual PDF/XLSX Cash Payment Sheet outputs.
  - **P1-2 — Complete Archived-Site Enforcement (`sync.mjs`, `AppStore.swift`, `AttendanceService.swift`, `web/src/core/operations.ts`, `web/src/App.tsx`)**:
    - Separated historical Site identity (`canonicalLegacyDefaultSiteId`) from operational workspace selection (`findDefaultSiteId` on Web, `resolvedDefaultSiteId` / `resolveInitialDefaultSiteId` on iOS): operational selection strictly requires `!deletedAt && isActive` and auto-switches, persists, and notifies the operator when the selected Site is archived/deleted without modifying records or outbox entries.
    - Hardened `backend/server/src/sync.mjs` unconditionally (independent of optional `record.siteId`): resolves effective Site from explicit `siteId`, existing ownership, linked worker/equipment/session `site_id`, and immutable legacy Site; rejects explicit archived `siteId`, omitted `siteId`, explicit `siteId: null`, cross-Site mismatches, archived-Site worker/equipment creation or soft-delete restoration, archived-Site active custody, and stale/conflict-retry implicit reactivation (requiring intentional transient `explicitRestore: true`, stripped before SQLite persistence).
  - **Future-Start Approval Sync Lifecycle & Safe Expired-Conflict Auto-Recovery (`DomainModels.swift`, `AttendanceService.swift`, `SelfHostedSyncEngine.swift`, `SyncScheduler.swift`, `AppStore.swift`)**:
    - Root-cause audit of the `2026-12-26` incident confirmed NTP-accurate MiniPC clock vs `+76s` iPhone clock offset (`B249C033` created at `16:00:11` iPhone / `15:58:55` server, rejected at `15:58:55` and stuck in `db.conflicts` until manual `Thử đồng bộ lại` at `16:02:52`) plus Swift defects dropping explicit approval across minute boundaries, clearing `allowFutureStartToday` during `recordMutation` coalescing, and omitting approval on conflict reconstruction.
    - Bound `PendingMutation.allowFutureStartToday` to exact `(approvedFutureStartWorkDate, approvedFutureStartMinute)` across creation, durable restart, non-material coalescing, equipment canonical remapping, bulk start-time overrides, and conflict retry; rejected unapproved changes to different future times; preserved Build 28 premature-checkout prohibitions; added narrowly scoped `SelfHostedSyncEngine.revalidateExpiredFutureStartConflicts` to auto-recover exclusively-expired future-start conflicts once `now >= startMinute` without auto-resolving revision, custody, Site, or payment conflicts.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.7.0`, Build `29`): `a402c7e59e6757d0aef359c7f0105ab85026f73b` (provenance `bac3d76e1e31a2a5d730ff0386f5dae84d1d5b37`)
  - **Current delivered release (`v2.7.1`, Build `30`) implementation commit**: `eef3fabf40a0dd226cc30a538923b406e3401431`
- **Telegram Delivery**:
  - **v2.7.1 — Build 30 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 112`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2737328`).
- **Local Xcode 26.3 v2.7.1 (Build 30) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.7.1`** / **`30`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,737,328 bytes` (`2.61 MiB`)
  - SHA-256: `17c171cd6830f670a2eed77f330dbc06e3d5c22f72bd2a51d972a3536d407da4`
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Original legacy Site UUID: `E0CD4645-529A-401D-BFDF-9CCDD06A0CF3` (`Trịnh Xá`, `isLegacyDefault: true`, `rev: 2`, `meta.legacy_default_site_id` anchored).
  - Pre-deploy `site_id IS NULL` legacy counts: `1` soft-deleted worker (of `25`), `2` soft-deleted equipment (`51`, `116` of `22`), `53` sessions (`47` live, `6` soft-deleted, of `144` — `52` on workers with `site_id = E0CD4645...`, `1` on the sole soft-deleted legacy worker; 100% unambiguous). Active sessions: `16`; active assignments: `16`; orphaned active assignments: `0`; payments: `0`.
  - Pre- and post-deploy Dec 20–26 payroll parity (`2026-12-20..2026-12-26`, Site `E0CD4645...`): **`23,375` completed minutes**, **`10,917,000 VND`** total wage, **`0 VND`** paid, **`10,917,000 VND`** outstanding (100% identical pre/post; `integrity_check = ok`, `foreign_key_check = []`, `latestSeq = 662`).
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.7.1","schemaVersion":3}`; Web serves `assets/index-jt2sBZkX.js` + `assets/index-D6lQRLpU.css` (`v2.7.1 Web`).
  - Pre-deployment encrypted R2 backup: `runId: 20261226T092522Z`, `r2ObjectKey: hourly/il-timesheet-20261226T092522Z.tar.gz.enc`, `encryptedSha256: 52b9205bb298ce42e2db7e230991010cb2ba9bb4ac613ba90003526f262ab411` (`153,968 bytes`).
  - Post-deployment encrypted R2 backup: `runId: 20261226T092644Z`, `r2ObjectKey: hourly/il-timesheet-20261226T092644Z.tar.gz.enc`, `encryptedSha256: c0fe0882675a58b7bbe051a26b28d5064e1ed6fb1c3c72a2e9e40b1f205fba3c` (`154,160 bytes`).
  - Rollback path: pre-v2.7.1 backend + Web bundle preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.7.0/`.

## 3. Actual Verification Results
- **Swift Core (`swift test --package-path Packages/ILTimesheetCore`)**: **71/71 PASS (`0.822s`)** across 5 suites — including Build 30 immutable legacy Site identity (`isLegacyDefault`), rename + former-name reuse + archive/restore + `explicitSiteRestore`, and unit lifecycle tests for future-start approval persistence, coalescing, restart, equipment remap, bulk overrides, minute-boundary retention, Build 28 premature checkout, and targeted expired-conflict revalidation.
- **Live Swift-to-Fastify+SQLite HTTP E2E (`build30LiveHTTPAll10FutureStartCases`)**: **PASS (`0.296s`)** — verified ALL 10 exact future-start regression cases with actual Swift-created sessions & wire JSON payloads over loopback HTTP against real Fastify + SQLite (`15:55` → `16:05 ICT` server clock): single check-in, `Thêm phiên mới`, bulk check-in with individual override, offline restart, non-material edit coalescing, duplicate equipment remap, interrupted sync + idempotent retry, unapproved rejection, changed future start rejection, Build 28 premature checkout rejection, owner's exact incident reproduction & automatic post-16:00 recovery without manual `Thử đồng bộ lại`, and post-16:00 convergence (`6` active sessions, `6` active assignments, `0` duplicates, `fk: []`, `integrity_check: ok`).
- **Backend Integration (`cd backend/server && npm test`)**: **20/20 PASS (`2.60s`)** — including Build 30 P1-1 (steps 1–9: rename `Trịnh Xá` → `Trịnh Xá 1`, create new `Trịnh Xá`, archive/restore, identical totals, actual unzipped XLSX XML contents & totals + PDF verification, deletion safeguard after rename) and Build 30 P1-2 (explicit, omitted, and `null` `siteId` archival rejection, inconsistent worker/equipment/Site rejection, worker/equipment restore rejection, active custody rejection, stale implicit reactivation rejection, historical edit preservation, and intentional `explicitRestore: true`).
- **Web Unit Tests & Production Build (`cd web && npm test && npm run build`)**: **12/12 PASS (`0.25s`)** + clean `tsc --noEmit && vite build` (`index-jt2sBZkX.js` `118.25 kB` gzip, `index-D6lQRLpU.css` `8.80 kB` gzip).
- **Intentionally Skipped (`D023`)**: Full XCUITest suites, unrelated visual regression campaigns, and GitHub Actions hosted runner waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.7.1 (Build 30)** (`ILTimesheet-unsigned.ipa`) over the existing paired app on **iPhone 16 Pro Max (iOS 27.0)** (preserves pairing credentials and all local/synced data).
- Note on iPhone clock: production `change_log` timestamps showed the iPhone clock was `+76 seconds` ahead of NTP server time on `2026-12-26`; enabling Settings → General → Date & Time → **Set Automatically** is recommended (though Build 30 now preserves approved future starts across minute boundaries and safely auto-recovers expired future-start conflicts regardless).
- Proceed with the scheduled **Sunday, December 27, 2026** cash payroll for the December 20–26 cycle (`23,375` completed minutes / `10,917,000 VND` baseline prior to Saturday afternoon checkouts).
