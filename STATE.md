# STATE.md — Current Project State

Last updated: 2027-01-02 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M72 — IL Timesheet **v2.12.7 — Build 61: Compact Desktop, CCCD Privacy & Contextual Checkout Search** (`D079`, Monotonic PATCH release across Native iOS `2.12.7 Build 61`, Web `2.12.7`, and Backend `2.12.7`) — **COMPLETED, VERIFIED ACROSS BACKEND (`38/38`), WEB CORE (`39/39` + CLEAN `tsc --noEmit && vite build` → `assets/index-C1jk7TZD.js`), SWIFT CORE (`108/108` + 9 XCTest + LIVE SWIFT-TO-FASTIFY SYNC PASS), BEFORE/AFTER HEADLESS CHROMIUM DESKTOP (`1280×800`, `1440×900`, `1920×1080`) & SMARTPHONE (`390×844`) E2E + VISUAL SCREENSHOT INSPECTION, AND LOCAL RELEASE ARM64 IPA (`v2.12.7 — Build 61`), DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.12.7`, `schemaVersion: 4`) WITH ZERO DB MIGRATIONS, ZERO DEPLOYMENT-ATTRIBUTABLE FINANCIAL/CUSTODY DELTA, TWO ENCRYPTED R2 BACKUPS, AND TELEGRAM IPA DELIVERY (`#170`)**.
- **Completed & Verified in M72 (v2.12.7 — Build 61)**:
  - **1. Desktop Web Adaptive Compact Grid & Independent Actions (`web/src/App.tsx`, `web/src/views/AttendanceView.tsx`)**:
    - Expanded Desktop container to `max-w-[1920px]`, added independent Desktop operational toolbar (`desktop-action-toolbar`) outside the compact `41px` single-row Daily Summary Strip (`desktop-summary-card`), upgraded Active/Incomplete/Completed Desktop grids to `2/3/4/5` adaptive columns with inline scheduled checkout (`→17h00`), and preserved Smartphone Web (`<768px`) layout unchanged.
    - Verified before→after visible 2-session cards: `1280×800` (`4 → 12`, 3 cols), `1440×900` (`4 → 12`, 3 cols), `1920×1080` (`6 → 24`, 4 cols), zero horizontal overflow.
  - **2. Universal CCCD Display Restricted to Payroll (`DomainModels.swift`, `WorkersTabView.swift`, `PayrollTabView.swift`, `vietnamese.ts`, `WorkersView.tsx`, `PayrollView.tsx`)**:
    - Removed CCCD display (including masked CCCD and detail reveal toggles) from Attendance, Worker directory (`Năm sinh`), ordinary Worker details, `Vào ca`, `Ra ca`, and ordinary Reports across Native iOS and Web while preserving editable `Số CCCD` forms, authorized CCCD search without leaking CCCD in results, Payroll (`Bảng lương`) CCCD display, and full 12-digit unmasked CCCD on official PDF/XLSX Cash Payment Sheets.
  - **3. Universal Context-Sensitive `Ra ca` Search (`VietnameseSearch.swift`, `AttendanceSheets.swift`, `vietnamese.ts`, `AttendanceModals.tsx`)**:
    - Strictly scoped bulk checkout search to `Theo tên` (name/birth year/CCCD only; placeholder `Tìm tên, năm sinh, CCCD...`) or `Theo mã máy` (equipment code only; placeholder `Tìm mã máy...`); switching modes clears `searchQuery` and updates the placeholder while preserving selections (including hidden ones in `Xong (N)`), individual overrides, shared time, unresolved ops, and durable drafts.
  - **4. Strict Web Sync Snapshot Validation (`web/src/core/api.ts`)**:
    - Required all 7 core collection arrays (`workers`, `equipment`, `equipmentAssignments`, `sites`, `sessions`, `payments`, `payrollRules`) on `fullSnapshot: true` (preserving optional `shiftSchedules` and empty arrays) and enforced `fullSnapshot: true` on full/recovery pulls without mutating existing dataset/cursor/epoch on failure.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - `v2.12.7 — Build 61` implementation & test commit: `b66d30198749b9ccca33d2fdfed16fcba29d6c2a`.
  - **Delivered Native iOS IPA (`Config/releases.json` recorded)**:
    - Release: **`v2.12.7 — Build 61`**, **`Telegram #170`** (`message_id: 170`).
    - File: `ILTimesheet-unsigned.ipa` (`3,974,712` bytes / `3.8 MB`, SHA-256 `2803c6e7f2c07e5ec4e1ec3b5d5b586658647c44bc878ba05b8af0d2c4d7ab46`, `CFBundleShortVersionString = 2.12.7`, `CFBundleVersion = 61`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`, non-fat `arm64`, unsigned).
- **Production Audit, Deployment, Encrypted R2 Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.12.7","schemaVersion":4}`.
  - Live Web bundle verified: `assets/index-C1jk7TZD.js` (`assets/index-D6o3Uid2.css`); unauthenticated `/api/v1/sync/pull`, `/api/web/sync/pull`, `/api/web/export/payment-sheet/pdf` all return `HTTP 401`.
  - Production SQLite parity (zero migrations re-run, zero deployment-attributable changes): `integrity_check = ok`, `foreign_key_check = 0`, `schemaVersion = 4`, `workersTotal = 68`, `workersWithCccd = 13`, `sessionsTotal = 581` (`morning: 221`, `afternoon: 260`, `evening: 100`, `null: 0`), `1581B9B3 = afternoon 1035..1095 completed`, canonical `change_log` entities only.
    - Note: During the 17:00 VN clock crossing between pre-deploy (`16:59 VN`, `latestSeq = 3134`) and post-deploy (`17:01 VN`, `latestSeq = 3198`), all 64 new `change_log` entries (`seqs 3135..3198`) were forensically verified as exclusively `device_id = 'system-scheduled-checkout'` (the 32 legitimate 17:00 afternoon scheduled checkouts: `32` sessions + `32` equipment assignments, transitioning `activeSessions: 32 → 0` and `openCustody: 32 → 0`, and updating Dec 27–Jan 3 from `89,325` mins / `42,430,000 VND` to `96,945` mins / `46,735,000 VND`). Deployment-attributable mutations and financial delta = **`0` / `0 VND`**.
    - **Dec 20–26 (7-day)**: `29,205` mins, Gross `13,919,000 VND`, Paid `12,915,000 VND`, Remaining `1,004,000 VND` (`0 VND` delta).
  - **Pre-deploy encrypted R2 backup #1**:
    - `local`: `/mnt/data/minipc-backups/il-timesheet/automated/hourly/il-timesheet-20270102T100042Z.tar.gz`
    - `r2`: `hourly/il-timesheet-20270102T100042Z.tar.gz.enc`, `sha256`: `54e34925ebfa973dea6e6abd380058733e84a309530f45dbce8722251fcd563c`, `bytes`: `654,384`.
  - **Post-deploy encrypted R2 backup #2**:
    - `local`: `/mnt/data/minipc-backups/il-timesheet/automated/hourly/il-timesheet-20270102T100149Z.tar.gz`
    - `r2`: `hourly/il-timesheet-20270102T100149Z.tar.gz.enc`, `sha256`: `e81c19a07cb01a59f8d8f3070d50f4ac5597dbb327d85fcecd0d64e1482f9293`, `bytes`: `654,400`.
  - **Rollback Strategy**: Code-only rollback snapshot preserved at `/home/home/il-timesheet-rollback-v2.12.6/src`.

## 3. Actual Verification Results
- **Backend (`cd backend/server && npm test`)**: **38/38 PASS (`5.09s`)**.
- **Web Core & Build (`cd web && npm test && npm run build`)**: **39/39 PASS (`389ms`)** + clean `tsc --noEmit && vite build` (`assets/index-C1jk7TZD.js`, `assets/index-D6o3Uid2.css`), including new `v2.12.7` Cases C, D, and E.
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **108/108 Swift Testing PASS + 9/9 XCTest PASS**, plus live Swift-to-Fastify sync pass (`verify_v2124_live.mjs post_fix`, `0.136s`).
- **Headless Chromium E2E (`scratch/verify_v2127_web.mjs before` & `after`)**: Verified before/after Desktop density across `1280×800`, `1440×900`, `1920×1080` (Light/Dark), Smartphone `390×844` layout preservation, zero CCCD display outside Payroll, Payroll CCCD preservation, and contextual `Ra ca` search & mode-switch behavior. (Browser E2E ran in Headless Chromium; real iOS WebKit / physical iPhone Safari visual confirmation remains owner-side.)
- **Native Release ARM64 IPA (`scripts/build_unsigned_ipa.sh --verify-release`)**: **BUILD SUCCEEDED**, verified `2.12.7` Build `61`, non-fat `arm64`, unsigned.

## 4. Remaining Owner-Only Actions
1. Sign and sideload **`ILTimesheet-unsigned.ipa`** (`v2.12.7 — Build 61`, Telegram `#170`) onto iPhone 16 Pro Max (iOS 27.0) and confirm:
   - Existing pairing & incremental sync continue seamlessly.
   - Zero CCCD appears in `Chấm công`, `Nhân công` list & detail view, `Vào ca`, `Ra ca`, and `Báo cáo`, while `Số CCCD` remains editable in Add/Edit Worker and CCCD remains visible in `Bảng lương` & official PDF/XLSX Cash Payment Sheets.
   - `Ra ca` search follows `Theo tên` vs `Theo mã máy` strictly and clears the search box on mode switch while keeping checked rows.
2. Reload `https://il.esma.eu.org` on Desktop (`1280+` / `1920×1080`) and Mobile Safari to verify the Desktop Adaptive Compact Grid, independent Desktop `Vào ca` / `Ra ca` toolbar, and unchanged Smartphone Web experience.
