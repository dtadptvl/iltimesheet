# STATE.md — Current Project State

Last updated: 2026-12-26 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M32 — IL Timesheet **v2.6.4 — Build 28**: Premature Checkout Hotfix (`D038`) — **COMPLETED, VERIFIED ACROSS SWIFT / BACKEND / WEB ON ALL 6 BOUNDARY CASES, DEPLOYED LIVE AT `https://il.esma.eu.org` BEHIND ENCRYPTED R2 BACKUPS, PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M32 (v2.6.4 — Build 28)**:
  - **Root-Cause Closure (`D038`)**:
    - Closed the P1 interaction between Build 27 `Vẫn thêm` future-start sessions and worker-friendly checkout rounding where checking out a `13:50` active session at `13:46` with rounded end `14:00` could prematurely create 10 payable minutes / 5,000 VND before `13:50` arrived.
    - **Swift Core & iOS UI**: Added `AttendanceService.hasSessionStartArrived(workDate:startMinute:relativeTo:)` ([AttendanceService.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/AttendanceService.swift)) and enforced it across `endRealTimeSession` (single + bulk checkout), `ShiftEngine.checkoutPreview` ([ShiftEngine.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/ShiftEngine.swift)), `upsertStructuredSession` (completed path), `saveDaySessionsFromText` (completed tokens), and `BulkShiftCheckOutSheet` ([AttendanceSheets.swift](App/ILTimesheet/Views/AttendanceSheets.swift)) with clear Vietnamese warning `Chưa đến giờ vào ca (HH:mm). Không thể ra ca trước giờ vào.`.
    - **Web Operations & UI**: Enforced the exact guard across `buildCheckoutSessionOps`, `buildRecordSessionOps`, `buildUpdateSessionOps`, and `buildQuickTextSaveOps` ([operations.ts](web/src/core/operations.ts)), plus immediate red warning & disabled confirm button in `CheckoutModal` and inline `Chưa đến giờ vào` indicator in `BulkCheckoutModal` ([AttendanceModals.tsx](web/src/components/AttendanceModals.tsx)).
    - **Backend Authoritative Validation**: Updated [sync.mjs](backend/server/src/sync.mjs) to reject every `completed` session whenever `workDate === vnNow.todayISO && startMin > vnNow.minuteOfDay` (strict `>`, closing BOTH the unchanged-`startMinute` `active -> completed` transition bypass AND the `+1` minute clock tolerance hole), while preserving Build 27 `Vẫn thêm` active future-start creation, normal checkout once actual time reaches `startMinute`, and valid offline checkout synchronization after start has arrived.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.6.3`, Build `27`): `d52f96ca5c2e943c111d748c98577fb79e17f8b5` (provenance `8ac13287b65fdb5ea55d07bf3bb524e41b76abcb`)
  - **Current delivered release (`v2.6.4`, Build `28`) implementation commit**: `18db6ec7bac90ae8419e9a81170e811ec6f09023`
- **Local Xcode 26.3 v2.6.4 (Build 28) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.6.4`** / **`28`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,511,995 bytes` (`2.40 MiB`)
  - SHA-256: `30e03c5447c50aa489940717da8e13a7f14ab3da5c0ebf40199b7e4d23a412b3`
- **Telegram Delivery**:
  - **v2.6.4 — Build 28 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 110`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2511995`).
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Read-only production audit (pre- and post-deploy): `integrity = ok`, `fkViolations = 0`, `workers = 23`, `sessions = 130` (`completedSessions = 116`), **`futureCompletedCount = 0`**, **`completedBeforeStartCount = 0`**, `payments = 0`, `latestSeq = 652` — zero prematurely completed sessions in production.
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.6.4","schemaVersion":3}`; Web serves `assets/index-Bu8Cc2WP.js` (`v2.6.4 Web`).
  - Pre-deployment encrypted R2 backup: `runId: 20261226T074159Z`, `r2ObjectKey: hourly/il-timesheet-20261226T074159Z.tar.gz.enc`, `encryptedSha256: 440adf5748e14cf10ac03bd50b4d13ce58957a7a2acd3e6eedcfbef3a67389ff` (`152,160 bytes`).
  - Post-deployment encrypted R2 backup: `runId: 20261226T074221Z`, `r2ObjectKey: hourly/il-timesheet-20261226T074221Z.tar.gz.enc`, `encryptedSha256: ff7ad5e59061423694b1eda53e41dd20c300a109f1e31dae0b87ae95d0d7a3f9` (`152,160 bytes`).
  - Rollback path: pre-v2.6.4 backend + Web bundle preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.6.3/`.
- **Passcode Rotation Procedure (No Rebuild Required)**:
  - Run on MiniPC: `printf '%s' '<new_passcode>' | docker exec -i minipc-il-timesheet node src/cli.mjs hash-passcode > /srv/minipc/il-timesheet/secrets/web_passcode.hash && chmod 600 /srv/minipc/il-timesheet/secrets/web_passcode.hash`.

## 3. Actual Verification Results
- **Swift Core (`swift test --package-path Packages/ILTimesheetCore`)**: **66/66 PASS (`0.752s`)** across 5 suites — including `prematureCheckoutRoundedEndHotfixAllBoundaryCases` verifying all 6 exact boundary cases (`13:46/13:50/14:00 Reject`, `13:49/13:50/14:00 Reject`, `13:50/13:50/14:00 Accept`, `13:51/13:50/14:00 Accept`, `13:51/13:50/13:50 Reject`, `13:51/13:50/14:15 Reject`), intact active session & custody & `0 VND` official wage after rejection, `ShiftEngine.checkoutPreview`, structured edit & quick-text guard, mixed bulk checkout (completing valid `08:00` worker while leaving `13:50` worker intact), immediate equipment return on valid checkout, plus all Build 25 & Build 27 tests.
- **Backend Integration (`cd backend/server && npm test`)**: **17/17 PASS (`2.14s`)** — including `v2.6.4 Build 28` test verifying all 6 exact boundary cases, active→completed transition rejection with unchanged `startMinute` and `allowFutureStartToday: true`, new completed session rejection at `13:49` (zero `+1` minute tolerance bypass), intact DB custody on rejection, valid checkout & immediate custody release at `13:50` and `13:51`, valid offline checkout sync at `14:20`, and all existing payment-integrity tests.
- **Web Unit Tests & Production Build (`cd web && npm test && npm run build`)**: **10/10 PASS (`0.35s`)** + clean `tsc --noEmit && vite build` (`index-Bu8Cc2WP.js` `111.45 kB` gzip, `index-Da9zH-iK.css` `8.21 kB` gzip) — verified all 6 boundary cases across `buildCheckoutSessionOps`, `buildUpdateSessionOps`, and `buildQuickTextSaveOps`.
- **Intentionally Skipped (`D023`)**: Full XCUITest suites, Simulator video recordings, and GitHub Actions hosted runner waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.6.4 (Build 28)** (`ILTimesheet-unsigned.ipa`) directly over the existing paired app on **iPhone 16 Pro Max (iOS 27.0)** (preserves pairing credentials and all local/synced data) and confirm:
  1. Creating a same-day future-start session via `Vẫn thêm` (e.g. `13:50` at `13:46`) continues to work and immediately holds equipment custody with `0p / ~0 đ`.
  2. Opening checkout before the start time displays `Chưa đến giờ vào ca (13:50). Không thể ra ca trước giờ vào.` and prevents premature completion; once the start time arrives, normal rounded checkout completes and immediately releases the camera.
