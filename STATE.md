# STATE.md — Current Project State

Last updated: 2026-12-25 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M22 — IL Timesheet **v2.3.0 — Build 18**: Responsive Web Application & Worker Identification (`Năm sinh / CCCD`, `D028`) — **COMPLETED, VERIFIED, DEPLOYED LIVE AT `https://il.esma.eu.org`, PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M22 (v2.3.0 — Build 18)**:
  - **Unified Worker Identification (`Năm sinh / CCCD`)**:
    - Kept `birthYear: Int?` unchanged and added optional `cccd: String?` (12-digit string preserving leading zeros) across Swift ([DomainModels.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Models/DomainModels.swift), [AttendanceService.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/AttendanceService.swift), [VietnameseSearch.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/VietnameseSearch.swift), [ExportImportEngine.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/ExportImportEngine.swift)), iOS UI ([WorkersTabView.swift](App/ILTimesheet/Views/WorkersTabView.swift), [AttendanceSheets.swift](App/ILTimesheet/Views/AttendanceSheets.swift), [AttendanceTabView.swift](App/ILTimesheet/Views/AttendanceTabView.swift), [PayrollTabView.swift](App/ILTimesheet/Views/PayrollTabView.swift)), Backend ([db.mjs](backend/server/src/db.mjs), [sync.mjs](backend/server/src/sync.mjs), [export.mjs](backend/server/src/export.mjs)), and Web ([vietnamese.ts](web/src/core/vietnamese.ts), [WorkersView.tsx](web/src/views/WorkersView.tsx)).
    - Single `Năm sinh / CCCD` input recognizes 4-digit birth year, 12-digit CCCD, or empty optional value, rejecting invalid input with concise Vietnamese messages.
    - Enforced uniqueness via SQLite `idx_workers_unique_cccd` (`WHERE cccd IS NOT NULL`) + client/server validation; masked CCCD (`••••••••XXXX`) in all ordinary cards, tables, audit summaries, and routine CSV/XLSX exports, with authorized full reveal & edit inside Worker Detail/Edit and explicit opt-in full export (`includeFullCccd=1`).
    - Backward-compatible sync: Build 18+ iOS (`Worker.encode(to:)`) and Web explicitly serialize `"cccd": null` when cleared; server preserves existing `cccd` when an older Build ≤17 client pushes a worker edit omitting the `cccd` key.
  - **Online-Only Responsive Web Application (`web/` → Fastify `backend/server/public/` at `https://il.esma.eu.org`)**:
    - React 19 + TypeScript + Vite 6 + Tailwind CSS 4 (`sourcemap: false` in production), served directly by Fastify on `minipc-il-timesheet` through existing Cloudflare Tunnel (zero extra DB/host/PWA).
    - Responsive desktop layout (slim sidebar + compact tables) and smartphone layout (`390px+`, compact Build-16-style worker cards, 44px touch targets, bottom tab bar with safe-area padding, floating check-in/out actions, zero horizontal page overflow).
    - Complete operational parity across `Chấm công` (Day-First, check-in/out, bulk check-in/out, direct `+` returning popup, local X/Checkmark detail & `Nhập nhanh` with Build 17 baseline revision guard, two-column time picker, occupied-camera transfer), `Nhân công` (Workers + Equipment + Sites), `Tiền lương` (Monday–Sunday weekly payroll, partial/full payments, void), and `Báo cáo` (date-range/Site/Worker filters, direct authenticated CSV & XLSX downloads).
    - All web writes execute through `POST /api/web/sync/push` → `applyPushOperations(db, 'web-operator', ops)` into SQLite `change_log` so iOS and Web converge bidirectionally with identical payroll, rounding, equipment uniqueness, and custody rules.
  - **Web Authentication & Security Hardening ([webAuth.mjs](backend/server/src/webAuth.mjs), [app.mjs](backend/server/src/app.mjs), [cli.mjs](backend/server/src/cli.mjs))**:
    - Salted `scrypt` passcode hash stored exclusively in protected MiniPC secret file `/srv/minipc/il-timesheet/secrets/web_passcode.hash` (`chmod 600`, mounted `:ro` at `/app/secrets/web_passcode.hash`), rotatable without rebuilding via `printf '%s' '<new_passcode>' | node src/cli.mjs hash-passcode`. Never committed to Git or bundled into frontend assets.
    - Opaque 256-bit CSPRNG server-side sessions (`web_sessions` storing SHA-256 hash only), `HttpOnly; Secure; SameSite=Strict` host-only cookie (`il_session`), 4h idle / 12h absolute timeout, session rotation on login, server-side revocation on logout.
    - Synchronizer CSRF token (`X-CSRF-Token`, constant-time verified) + `Origin`/`Sec-Fetch-Site` checks on all state-changing `/api/web/*` endpoints.
    - SQLite-backed sliding-window login brute-force protection enforcing both per-IP (5 failures / 15 min) and global across all IPs (15 failures / 15 min) limits + 200ms failure delay.
    - Strict CSP, `X-Frame-Options: DENY`, `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`, HSTS, and `Cache-Control: no-store, private` on API/HTML responses. Native iOS `/api/v1/*` bearer-token endpoints remain untouched and isolated from browser cookies.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.2.2`, Build `17`): `e3f4d981a447ba30297ec80e6471ff8b405a0709` (provenance `2c0317bdf4622bf4bf346dd94daac460d62f1d18`)
  - **Current delivered release (`v2.3.0`, Build `18`) implementation commit**: `b38d21f07b97f6c02ef63ed806ec3ede765fb2fb`
- **Local Xcode 26.3 v2.3.0 (Build 18) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release minor`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.3.0`** / **`18`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,271,218 bytes` (`2.17 MiB`)
  - SHA-256: `3b562a40e333b3e5752cb329a2925408563d0f0f4c1d251ce85c9b1b5ed895ae`
- **Telegram Delivery**:
  - **v2.3.0 — Build 18 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 100`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2271218`).
- **Production Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL: `https://il.esma.eu.org` (`{"ok":true,"db":"ok","service":"il-timesheet","version":"2.3.0","schemaVersion":3}`)
  - SQLite health: `integrity_check = ok`, `foreign_key_check = []`, indexes `idx_workers_unique_cccd` & `idx_equipment_unique_canonical_code` active, baseline production records preserved verbatim (`workers: 23`, `equipment: 22`, `sessions: 103`, `payments: 0`, `activeDevices: 2`).
  - Pre-deployment encrypted R2 backup: `hourly/il-timesheet-20261225T143445Z.tar.gz.enc` (`118,816` bytes, SHA-256 `19d06b8c2713fc5c1472d087945e6d328036f1a21f8ea0a1ecf7f05748908237`).
  - Post-deployment encrypted R2 backup: `hourly/il-timesheet-20261225T143551Z.tar.gz.enc` (`119,712` bytes, SHA-256 `c720b8edd94dd51a98fce4453b2c7af92134f0410e7ac5cf8a1375f09052fd67`).
  - Rollback path: previous `v2.2.2` backend source & `compose.prod.yaml` preserved at `/home/home/il-timesheet-rollback-v2.2.2/` alongside encrypted SQLite backups on MiniPC & Cloudflare R2.
- **Passcode Rotation Procedure (No Rebuild Required)**:
  - Run on MiniPC: `printf '%s' '<new_passcode>' | docker exec -i minipc-il-timesheet node src/cli.mjs hash-passcode > /srv/minipc/il-timesheet/secrets/web_passcode.hash && chmod 600 /srv/minipc/il-timesheet/secrets/web_passcode.hash` (takes effect immediately on next login).

## 3. Actual Verification Results
- **Focused Swift Core Unit Tests** (`swift test --filter "workerIdentifierCCCDAndBirthYear|staleQuickTextSaveProtection|equipmentCanonicalUniquenessAndRestoration|offlineAndConcurrentDuplicateEquipmentConvergesCleanly"`): **4/4 PASS** (`0.078s`).
- **Backend SQLite & Web Security Integration Tests** (`cd backend/server && npm test`): **10/10 PASS** (`1.08s`) — unauthenticated 401 rejection, per-IP + global brute-force 429 rate limiting, `HttpOnly; SameSite=Strict; Secure` cookie, CSRF & cross-origin 403 rejection, CCCD leading-zero storage & duplicate rejection, Build ≤17 backward-compatible CCCD preservation, bidirectional iOS ↔ Web check-in/checkout sync, CSV/XLSX downloads (masked default + explicit full opt-in), and logout revocation.
- **Web TypeScript Core Parity Tests & Build** (`cd web && npm test && npm run build`): **4/4 PASS** (`0.246s`) + `tsc --noEmit && vite build` clean (`102 kB` gzip JS, `7.5 kB` gzip CSS, zero source maps).
- **Responsive Browser Check** (isolated synthetic instance via `agent-browser` at `1280×800` desktop & `390×844` smartphone): unauthenticated login-only verified, zero horizontal overflow on both viewports, desktop table & mobile cards + bottom nav verified, masked CCCD (`••••••••2345`) displayed with zero raw CCCD leakage.
- **Live Production HTTPS Verification (`https://il.esma.eu.org`, read-only)**: `GET /` HTTP 200 HTML with strict CSP/HSTS/X-Frame-Options/no-store headers, `GET /api/web/sync/pull` unauthenticated 401, `GET /api/v1/auth/me` unauthenticated 401, live login → authenticated pull 200 → CSRF logout 200 → post-logout pull 401.
- **Intentionally Skipped (D023)**: XCUITest, Simulator recordings/screenshots, comprehensive UI automation suites, and GitHub Actions waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.3.0 (Build 18)** (`ILTimesheet-unsigned.ipa`) over the existing paired installation on **iPhone 16 Pro Max (iOS 27.0)** without reinstalling or re-pairing, confirming paired credentials and production data remain intact and Settings displays `v2.3.0 (Build 18)`.
- Open **`https://il.esma.eu.org`** on desktop browser and smartphone Safari/Chrome, sign in with the configured passcode, verify daily attendance/workers/payroll/reports/exports, and optionally rotate the 6-digit passcode when convenient.
