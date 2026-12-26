# STATE.md — Current Project State

Last updated: 2026-12-26 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M29 — IL Timesheet **v2.6.1 — Build 25**: Payroll Payment Integrity Hotfix (`D035`) — **COMPLETED, VERIFIED ACROSS SWIFT / LIVE SWIFT↔FASTIFY E2E / BACKEND / WEB, DEPLOYED LIVE AT `https://il.esma.eu.org`, PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M29 (v2.6.1 — Build 25)**:
  - **P1-1 Authoritative Server Daily Payment Allocations & Payment Immutability**:
    - Exposed per-day `remainingByDay` from `computeOldestDayFirstAllocations` in [payroll.mjs](backend/server/src/payroll.mjs) and made [sync.mjs](backend/server/src/sync.mjs) strictly authoritative for every new active payment: rejects out-of-cycle dates, duplicate dates, non-positive/non-integer amounts, sums `!= amountVND`, any day exceeding its remaining unpaid obligation (closing the `50k Web + stale 100k iOS on Dec 23` corruption bug), and any mismatch against deterministic oldest-outstanding-day-first allocations (never silently reinterpreting stale payment intent).
    - Removed the `totalWageVND > 0` and `allowOverpayment` escape hatches so zero-wage and overpayment submissions are unconditionally rejected.
    - Enforced mandatory `expectedOutstandingVND` on new active payment creations (blocking older Build ≤24 payment bypasses without blocking unrelated attendance operations on Build 24 devices).
    - Locked immutable accounting fields (`workerId`, `weekStart`, `cycleEnd`, `amountVND`, `idempotencyKey`, `allocations`) on existing payment updates and forbade un-voiding voided payments while preserving legitimate void workflows.
    - Updated partial-overlap attribution for legacy unallocated payments to conservative `min(amountVND, overlapWage)` consistently across Swift ([PayrollEngine.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/PayrollEngine.swift)), Backend ([payroll.mjs](backend/server/src/payroll.mjs)), and Web ([payroll.ts](web/src/core/payroll.ts)).
  - **P1-2 Durable iOS Confirmation Guards & Confirmed-vs-Live UI Consistency**:
    - Added transient `expectedOutstandingVND: Int?` onto `PendingMutation` ([DomainModels.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Models/DomainModels.swift)) persisted in the durable offline outbox (not permanent `PaymentRecord` history) for both single and bulk payments ([AttendanceService.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/AttendanceService.swift)).
    - Updated `WireEntityPayload` (`WirePaymentPushRecord`) and `prepareSyncBatch` in [SelfHostedSyncEngine.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Sync/SelfHostedSyncEngine.swift) to transmit the persisted `expectedOutstandingVND` verbatim on outbound sync JSON without recomputing before sync, enhanced `.payment` conflict cards with worker name, cycle dates, paid amount, and original confirmed expected balance for cash reconciliation, and fixed `entityOrder` to push `.workSite` (`0`) before `.worker`/`.equipment`/`.session`.
    - Updated single and bulk payment confirmation modals on both iOS ([PayrollTabView.swift](App/ILTimesheet/Views/PayrollTabView.swift)) and Web ([PayrollView.tsx](web/src/views/PayrollView.tsx)) to snapshot presented amounts on open, detect live balance drift (`old → new`) and pause confirmation until reviewed, and keep partial bulk failures clearly separated from succeeded workers.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.6.0`, Build `24`): `87582b64327e51f9579943733bd5cb624f24309a` (provenance `1f8eae989235dced9c93bb51ebaa07fb7c70ff8c`)
  - **Current delivered release (`v2.6.1`, Build `25`) implementation commit**: `90a8b9fed8fa53d55b8fef7401ceb4af52b1dcd6`
- **Local Xcode 26.3 v2.6.1 (Build 25) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.6.1`** / **`25`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,473,144 bytes` (`2.36 MiB`)
  - SHA-256: `d030d4a72dcdf2b9a3435a82207e66f82c4e63b4791b7d3c17562dcadab415f2`
- **Telegram Delivery**:
  - **v2.6.1 — Build 25 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 107`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2473144`).
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL: `https://il.esma.eu.org` (`index-C79r-nRX.js` / `v2.6.1 Web`, `index-CDy593Gd.css`; backend `GET /health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.6.1","schemaVersion":3}`).
  - Independent production audit (pre- and post-deploy): `integrity_check = ok`, `foreign_key_check = []`, `paymentsCount = 0` (zero existing payments before Sunday Dec 27 payroll), `127` attendance sessions & `latestSeq = 624` preserved untouched.
  - Pre-deployment encrypted R2 backup: `runId: 20261226T055529Z`, `r2ObjectKey: hourly/il-timesheet-20261226T055529Z.tar.gz.enc`, `encryptedSha256: 876269c165f24f8e477de46ff3c798db83122c570f521e240452c209251e3827` (`146,288 bytes`).
  - Post-deployment encrypted R2 backup: `runId: 20261226T055808Z`, `r2ObjectKey: hourly/il-timesheet-20261226T055808Z.tar.gz.enc`, `encryptedSha256: 1794bc7f55775794cd6413db1d7abac592cf0e7cd605c93722451d6d53120533` (`146,288 bytes`).
  - Rollback path: pre-v2.6.1 backend + Web bundle preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.6.0/`.
- **Passcode Rotation Procedure (No Rebuild Required)**:
  - Run on MiniPC: `printf '%s' '<new_passcode>' | docker exec -i minipc-il-timesheet node src/cli.mjs hash-passcode > /srv/minipc/il-timesheet/secrets/web_passcode.hash && chmod 600 /srv/minipc/il-timesheet/secrets/web_passcode.hash`.

## 3. Actual Verification Results
- **Backend Integration (`cd backend/server && npm test`)**: **15/15 PASS** (including `v2.6.1 Build 25` test verifying the exact `50k Web + stale 100k iOS on Dec 23` rejection, legitimate remaining 150k payment acceptance, out-of-period / duplicate / excessive / incomplete / out-of-order / missing allocations rejection, missing `expectedOutstandingVND` rejection, zero-wage & `allowOverpayment` bypass rejection, immutable existing-payment protection, concurrent iOS+Web payment serialization, idempotent retry, void + un-void rejection, and overlapping-cycle consistency).
- **Swift Core (`swift test --package-path Packages/ILTimesheetCore`)**: **62/62 PASS** across 5 suites (including actual Swift single & bulk `expectedOutstandingVND` outbox persistence across `LocalDatabaseStore` restart, wire JSON inspection verifying original value is transmitted even after offline edits, and visible Vietnamese `SyncConflict` preservation).
- **Live Swift `SelfHostedSyncEngine` ↔ Real Fastify+SQLite E2E (`liveSwiftToRealFastifyPaymentIntegrityE2E`)**: **PASS (`0.207s`)** against an isolated real Fastify+SQLite server over HTTP — real Swift Device A synced 50k partial payment + bulk 113k payment; outdated offline Swift Device B recorded 100k on Dec 23, restarted from disk, synced over real HTTP, and received a visible conflict preserving its original `100.000đ` / `200.000đ` evidence while server retained zero corrupted/duplicate payments.
- **Web Unit Tests & Production Build (`cd web && npm test && npm run build`)**: **7/7 PASS** + clean `tsc --noEmit && vite build` (`index-C79r-nRX.js` `109.54 kB` gzip, `index-CDy593Gd.css` `8.18 kB` gzip).
- **Intentionally Skipped (`D023`)**: Full XCUITest suites and GitHub Actions hosted runner waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.6.1 (Build 25)** (`ILTimesheet-unsigned.ipa`) directly over the existing paired app on **iPhone 16 Pro Max (iOS 27.0)** before Sunday December 27 cash payroll (no reinstall/re-pair required; preserves pairing credentials and offline attendance) and confirm:
  1. Single and bulk cash payment confirmations succeed cleanly and sync to `https://il.esma.eu.org` without creating duplicates.
  2. Exporting PDF/XLSX `Xuất bảng ký nhận` remains read-only and matches the confirmed payment totals.
