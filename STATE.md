# STATE.md — Current Project State

Last updated: 2026-12-26 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M25 — IL Timesheet **v2.5.0 — Build 21**: Independent Sites & Compact Live Attendance (`D031`) — **COMPLETED, VERIFIED, DEPLOYED LIVE AT `https://il.esma.eu.org`, PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M25 (v2.5.0 — Build 21)**:
  - **Independent Site Workspaces & Site-Local Uniqueness**:
    - Each Site is a completely independent attendance & payroll workspace sharing the single SQLite DB (independent Workers, Equipment, Attendance, Custody, Payroll, Payments, Reports).
    - Replaced global equipment/CCCD unique indexes with Site-local SQLite unique indexes ([db.mjs](backend/server/src/db.mjs): `idx_equipment_unique_site_code`, `idx_workers_unique_site_cccd`) and updated client/server uniqueness, restoration, and reconciliation ([AttendanceService.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/AttendanceService.swift), [SelfHostedSyncEngine.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Sync/SelfHostedSyncEngine.swift), [sync.mjs](backend/server/src/sync.mjs), [operations.ts](web/src/core/operations.ts)) so identical names, CCCDs, and camera codes can exist independently in different Sites while remaining unique and restoring soft-deleted records within the same Site. `SelfHostedSyncEngine.reconcileCanonicalEquipment` groups strictly by `(siteId, normalizedCode)` so it never merges cameras across Sites.
    - Removed all `Chuyển Site` transfer workflows, transfer menus, and cross-Site transfer alerts across iOS and Web.
  - **Independent Site Payroll & Reporting**:
    - Removed cross-Site 8-hour combining and `allocateDailyWageBySite` across Swift ([PayrollEngine.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/PayrollEngine.swift), [ReportingEngine.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/ReportingEngine.swift)), Backend ([export.mjs](backend/server/src/export.mjs)), and Web ([payroll.ts](web/src/core/payroll.ts), [ReportsView.tsx](web/src/views/ReportsView.tsx)).
    - Daily thresholds (`<8h` 25,000 VND/h, `>=8h` 30,000 VND/h, rounded up to 5,000 VND), weekly balances, and payments compute strictly independently per Site (`4h Site 1 + 4h Site 2 = 200,000 VND`, never `240,000 VND`).
  - **Automatic Build ≤20 Upgrade Ownership Recovery (`backfillSiteOwnership=1`)**:
    - Resolved the dual Build 20 upgrade defect where Build ≤19 clients pulled server migration entries without decoding `siteId` and advanced `lastSyncSeq` past them while leaving local workers/equipment `siteId == nil`, and active workers were blocked from manual Site assignment.
    - Added `SyncMetadata.didBackfillSiteOwnership` ([DomainModels.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Models/DomainModels.swift)) + `?backfillSiteOwnership=1` on `GET /api/v1/sync/pull` ([app.mjs](backend/server/src/app.mjs), [sync.mjs](backend/server/src/sync.mjs), [SelfHostedSyncEngine.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Sync/SelfHostedSyncEngine.swift), [AppStore.swift](App/ILTimesheet/State/AppStore.swift)), automatically recovering authoritative `Trịnh Xá` ownership on first foreground sync without resetting `lastSyncSeq`, losing offline pending mutations, or touching active sessions/custody.
  - **Live Active-Session Display, 8h Lightning Indicator, Adaptive Cards, Clear Site Bar & Docked Action Bar**:
    - Added pure local 1-minute timers (`TimelineView(.periodic(from: .now, by: 60))` + `scenePhase` on iOS; `setInterval(60_000)` + `visibilitychange` on Web) rendering active sessions as `● 07:00 · 3h05p` (static green indicator, zero API/DB/sync calls, no seconds/animations, safe future-timestamp clamping) and a small informational amber lightning icon (`⚡` / `bolt.fill` / `Zap`) when cumulative daily minutes in the selected Site reach `>= 8h` (never altering official payroll), eliminating misleading lone `Tổng 0h` totals on active workers.
    - Adaptive daily worker cards ([AttendanceTabView.swift](App/ILTimesheet/Views/AttendanceTabView.swift), [AttendanceView.tsx](web/src/views/AttendanceView.tsx)): 1-session cards place Stop/Plus and Pencil horizontally; multi-session cards stack them vertically; zero Site labels on ordinary daily cards (actual Site preserved in `Chi tiết chấm công`).
    - Replaced cramped toolbar Site pills with a full-width non-collapsing `DSActiveSiteBar` ([DesignSystem.swift](App/ILTimesheet/DesignSystem/DesignSystem.swift)) across all 4 iOS tabs (with 1-tap Site switching) and removed redundant Site selectors from ordinary entry forms (`Vào ca`, `Vào hàng loạt`, `Thêm phiên mới` popup).
    - Replaced bottom-right floating FAB overlays with docked bottom action bars (`.safeAreaInset(edge: .bottom)` `DSDockedAttendanceActionBar` on iOS; docked action bar above mobile tab nav on Web) so zero worker cards or action buttons are ever obscured while scrolling.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.4.0`, Build `20`): `6af560880d7dcd9c31b7f54a47163ef5571b45d4`
  - **Current delivered release (`v2.5.0`, Build `21`) implementation commit**: `10a6ed2a846b930f18082e41c09db60d81e985a5`
- **Local Xcode 26.3 v2.5.0 (Build 21) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release minor`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.5.0`** / **`21`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,348,307 bytes` (`2.24 MiB`)
  - SHA-256: `a3916ea8bf62d854c88002b97002f764de0b09a009365f6f83efa5c4c3d3e06c`
- **Telegram Delivery**:
  - **v2.5.0 — Build 21 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 103`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2348307`).
- **Production Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL: `https://il.esma.eu.org` (`{"ok":true,"db":"ok","service":"il-timesheet","version":"2.5.0","schemaVersion":3}`)
  - SQLite health: `integrity_check = ok`, `foreign_key_check = []`, new Site-local unique indexes active (`idx_equipment_unique_site_code`, `idx_workers_unique_site_cccd`), `wActive: 23`, `eActive: 20`, `sActive: 13`, `latestSeq: 560` (all live production records & active sessions preserved verbatim).
  - Pre-deployment encrypted R2 backup: `hourly/il-timesheet-20261226T034835Z.tar.gz.enc` (`135,424` bytes, SHA-256 `8216b0b4dafccc072e1031b6a0ce849b0b162f174027a96e3c7c6ea041db8258`).
  - Post-deployment encrypted R2 backup: `hourly/il-timesheet-20261226T034926Z.tar.gz.enc` (`135,712` bytes, SHA-256 `69853d227df3e9c03eba46249884093477d4b8babd2ca7d9d1698594a77643d5`).
  - Rollback path: pre-v2.5.0 backend & web bundle preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.4.0/` alongside encrypted SQLite backups on MiniPC & Cloudflare R2.
- **Passcode Rotation Procedure (No Rebuild Required)**:
  - Run on MiniPC: `printf '%s' '<new_passcode>' | docker exec -i minipc-il-timesheet node src/cli.mjs hash-passcode > /srv/minipc/il-timesheet/secrets/web_passcode.hash && chmod 600 /srv/minipc/il-timesheet/secrets/web_passcode.hash`.

## 3. Actual Verification Results
- **Swift Core Tests** (`swift test --package-path Packages/ILTimesheetCore`): **55/55 PASS** (`0.737s`) — including `build21IndependentSitesUpgradeBackfillAndLiveElapsed` (Site-local uniqueness, soft-delete restore, non-merging cross-Site equipment reconciliation, independent `4h + 4h = 200,000 VND` payroll, Build ≤20 `backfillSiteOwnership` upgrade recovery preserving pending mutations & active sessions, and live elapsed helper), independent multi-site reporting (`225,000 VND`), and 300-worker scale (`451,500,000 VND`).
- **Backend SQLite, Sync & Export Tests** (`cd backend/server && npm test`): **12/12 PASS** (`1.34s`) — covers Site-local SQLite unique indexes, cross-Site duplicate code/CCCD independence, same-Site duplicate blocking, Build ≤19 `siteId` omission protection, `?backfillSiteOwnership=1`, and independent Site CSV exports (`100k + 100k = 200k`).
- **Web TypeScript Core Tests & Production Vite Build** (`cd web && npm test && npm run build`): **5/5 PASS** (`0.231s`) + clean `tsc --noEmit && vite build` (`index-Dca31z4q.js` `106.29 kB` gzip, `index-BuuuzJmb.css` `7.95 kB` gzip, `sourcemap: false`).
- **Live Production HTTPS Verification (`https://il.esma.eu.org`, read-only)**: `/health/ready` → `200` (`version: "2.5.0"`), `GET /` → `200`, unauthenticated `/api/web/sync/pull` → `401`, unauthenticated `/api/v1/auth/me` → `401`.
- **Intentionally Skipped (D023)**: XCUITest, Simulator recordings/screenshots, comprehensive UI automation suites, and GitHub Actions waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.5.0 (Build 21)** (`ILTimesheet-unsigned.ipa`) over the existing paired installation on **iPhone 16 Pro Max (iOS 27.0)** without reinstalling or re-pairing; verify:
  1. All existing `Trịnh Xá` workers & equipment appear automatically in `Trịnh Xá` on launch (no manual assignment, no reinstall/re-pair, active sessions preserved).
  2. Full-width `Site: Trịnh Xá ⌄` bar is clearly visible at the top of all 4 tabs and switches Sites cleanly without collapsing into an icon.
  3. Active sessions show `● HH:mm · XhYYp` updating locally each minute (plus amber `⚡` at `>= 8h`), 1-session cards use compact horizontal actions while multi-session cards use vertical actions, and the docked bottom action bar never obscures any card buttons while scrolling.
  4. Same behavior verified on desktop & mobile Web at `https://il.esma.eu.org`.
