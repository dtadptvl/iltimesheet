# STATE.md — Current Project State

Last updated: 2026-12-26 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M35 — IL Timesheet **v2.7.2 — Build 31**: Unified Check-In & Site Ownership Hotfix (`D041`) — **COMPLETED, VERIFIED ACROSS BACKEND / SWIFT CORE / WEB / LIVE SWIFT-TO-FASTIFY+SQLITE E2E + VISUAL ACCEPTANCE CAPTURES, DEPLOYED LIVE AT `https://il.esma.eu.org` BEHIND ENCRYPTED R2 BACKUPS WITH EXACT DEC 20–26 PAYROLL PARITY, PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M35 (v2.7.2 — Build 31)**:
  - **P1 — Persist Authoritative Site Ownership (`backend/server/src/sync.mjs`)**:
    - Persisted resolved `effectiveSessionSiteId` into `effectiveRecord.siteId` for new operational sessions (including when `siteId` is omitted or `null`), preserved immutable `existingSessionSiteId` on updates and soft-deletes (never silently clearing or reassigning between Sites), rejected cross-Site moves, preserved genuine pre-existing legacy `site_id IS NULL` records without unnecessary historical backfill, and enforced equivalent Site ownership persistence on linked `equipmentAssignment` records (`effectiveRecord.siteId`).
    - Verified across actual SQLite columns, stored `payload_json`, `change_log`, incremental/full sync pulls, and Site-scoped payroll / Cash Payment Sheets (`server.test.mjs` Test 21).
  - **Unified Check-In (`Vào ca`) & Two-Button Floating Action Bar (iOS & Web)**:
    - Replaced the 3-button attendance action bar (`Vào ca`, `Vào loạt`, `Ra loạt (N)`) with **two equal-width, equal-height actions**: `Vào ca` (primary blue) and `Ra ca (N)` (coral-tinted red / muted when `0`, displaying live active count) in `DesignSystem.swift`, `AttendanceTabView.swift`, and `AttendanceView.tsx`.
    - Consolidated single and bulk check-in into one unified **`Vào ca`** workflow (`BulkShiftCheckInSheet` on iOS, `BulkCheckInModal` on Web) supporting 1 or many workers seamlessly (`Xong (N)`, compact unselected rows, selected rows with compact equipment dropdown + `Giờ riêng`, quick equipment creation, collapsible `Máy đang bận (N)` with explicit transfer confirmation, mixed normal + future-start `Vẫn thêm`, partial-failure isolation without duplicates); renamed `Ra hàng loạt` → **`Ra ca`** (retaining `0/N` initial selection).
    - Added **`Thêm người`** directly inside `Vào ca` opening the existing worker creation form (`WorkerEditorSheet` on iOS, nested `Modal` with duplicate detection on Web): saves only the worker profile in the active operational Site, automatically selects the new worker, and preserves the entire existing check-in draft; cancelling leaves the draft untouched.
    - Routed worker-specific `Vào ca` shortcuts (Workers tab & Worker Detail) into unified `Vào ca` with `preselectedWorker` / `preselectedWorkerId`; preserved returning-worker `+` (`QuickAddWorkerSessionSheet` / `QuickAddSessionModal`), contextual checkout, and historical editing; retired obsolete standalone `ShiftCheckInSheet` and `CheckInModal`.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.7.1`, Build `30`): `eef3fabf40a0dd226cc30a538923b406e3401431` (provenance `8cd208c38136ac789ef362a26114d50bf1423edc`)
  - **Current delivered release (`v2.7.2`, Build `31`) implementation commit**: `88cfca28a1418e536a8d7204ad9fd546b3e9288c`
- **Telegram Delivery**:
  - **v2.7.2 — Build 31 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 113`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2668343`).
- **Local Xcode 26.3 v2.7.2 (Build 31) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.7.2`** / **`31`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,668,343 bytes` (`2.54 MiB`)
  - SHA-256: `0f727bb9139f46ca393f369dd6f162d01b1a1820dfc0ebdd8201f66e2f4d82a0`
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Original legacy Site UUID: `E0CD4645-529A-401D-BFDF-9CCDD06A0CF3` (`Trịnh Xá`, `isLegacyDefault: true`, `rev: 2`, `meta.legacy_default_site_id` anchored).
  - Pre- and post-deploy Dec 20–26 payroll parity (`2026-12-20..2026-12-26`, Site `E0CD4645...`): **`24` workers**, **`26,255` completed minutes**, **`12,488,000 VND`** total wage, **`0 VND`** paid, **`12,488,000 VND`** outstanding (`integrity_check = ok`, `foreign_key_check = []`, `latestSeq = 695`, `encryptedSizeBytes = 158,416` — 100% identical pre/post).
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.7.2","schemaVersion":3}`; Web serves `assets/index-C3pqKh7s.js` + `assets/index-tYa1B0Y0.css` (`v2.7.2 Web`).
  - Pre-deployment encrypted R2 backup: `runId: 20261226T102612Z`, `r2ObjectKey: hourly/il-timesheet-20261226T102612Z.tar.gz.enc`, `encryptedSha256: 5e6a8f22ef597404fcf26b6a01a52b5c791494bd5ab734db9037feb41be3637e` (`158,416 bytes`).
  - Post-deployment encrypted R2 backup: `runId: 20261226T102850Z`, `r2ObjectKey: hourly/il-timesheet-20261226T102850Z.tar.gz.enc`, `encryptedSha256: c3ccc10a5c3d934e0f89b435521efc17943c3afea9bbec4300c804f19e93dd51` (`158,416 bytes`).
  - Rollback path: pre-v2.7.2 backend + Web bundle preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.7.1/`.

## 3. Actual Verification Results
- **Backend Integration (`cd backend/server && npm test`)**: **21/21 PASS (`2.91s`)** — including Build 31 Test 21 verifying all 9 Site ownership persistence & immutability cases across SQLite columns, JSON payloads, `change_log`, incremental/full sync pulls, linked `equipmentAssignment`, cross-Site move rejection, genuine legacy preservation, and Site-scoped payroll.
- **Swift Core (`swift test --package-path Packages/ILTimesheetCore`)**: **72/72 PASS (`0.756s`)** across 5 suites — including `build31UnifiedCheckInAndCheckOutWorkflow` and all Build 25/27/28/29/30 regression coverage.
- **Live Swift-to-Fastify+SQLite HTTP E2E (`build30LiveHTTPAll10FutureStartCases`)**: **PASS (`0.291s`)** against live `v2.7.2` Fastify + SQLite server (`nowProvider` controlled clock).
- **Web Unit Tests & Production Build (`cd web && npm test && npm run build`)**: **12/12 PASS (`0.22s`)** + clean `tsc --noEmit && vite build` (`assets/index-C3pqKh7s.js`, `assets/index-tYa1B0Y0.css`).
- **Visual Acceptance Captures**: Inspected iOS Simulator (`iPhone 17 Pro Max`, Light & Dark Mode) showing the equal-width 2-button docked floating bar (`+ Vào ca`, `Ra ca (4)`) and Web (`390×844` mobile) showing the 2-button floating bar (`+ Vào ca`, `Ra ca (2)`), unified `Vào ca` with selected + unselected rows & `Thêm người`, preserved populated draft after adding a new worker (`Đỗ Thị Lan`), and `Ra ca` selection modal (`0/2` initial selection).
- **Intentionally Skipped (`D023`)**: Full XCUITest suites and GitHub Actions hosted runner waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.7.2 (Build 31)** (`ILTimesheet-unsigned.ipa`) over the existing paired app on **iPhone 16 Pro Max (iOS 27.0)** (preserves pairing credentials and all local/synced data).
- Proceed with the scheduled **Sunday, December 27, 2026** cash payroll for the December 20–26 cycle.
