# STATE.md — Current Project State

Last updated: 2026-12-26 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M24 — IL Timesheet **v2.4.0 — Build 20**: Compact Attendance UX & Site-Based Operational Management (`D030`) — **COMPLETED, VERIFIED, DEPLOYED LIVE AT `https://il.esma.eu.org`, PRODUCTION MIGRATED, PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M24 (v2.4.0 — Build 20)**:
  - **Compact Bulk Check-In (`Vào hàng loạt`)**:
    - Removed redundant bottom `Vào ca (n nhân công)` button on iOS ([AttendanceSheets.swift](App/ILTimesheet/Views/AttendanceSheets.swift)); kept only navigation-bar `Hủy` and `Xong` (disabled when invalid) with equivalent unambiguous `Hủy`/`Xong` on Web ([AttendanceModals.tsx](web/src/components/AttendanceModals.tsx)).
    - Compact unselected worker rows; when selected, replaced oversized picker with a guaranteed single-line equipment dropdown (`Chọn máy` or code + camera icon + chevron) paired on one row with `Giờ riêng`, removed redundant per-worker missing-equipment badges while keeping the aggregate missing-equipment warning banner, and updated search placeholders to include CCCD.
  - **Compact Bulk Checkout (`Ra hàng loạt`)**:
    - Every open starts with `0/N` selected by default (never preselecting workers) on both iOS and Web, preserving explicit `Chọn tất cả` / `Bỏ chọn hết`, normal blue selection treatment, compact 2-line worker cards (identity + check-in/camera), compact right-side clock icon (or compact actual custom time when set), and an unchanged shared checkout-time selector.
  - **Compact Daily Attendance Cards (`Chấm công`)**:
    - Redesigned iOS ([AttendanceTabView.swift](App/ILTimesheet/Views/AttendanceTabView.swift)) and mobile Web ([AttendanceView.tsx](web/src/views/AttendanceView.tsx)) daily worker cards into a compact two-column structure: small colored status indicator dot (`●`: green `Đang làm`, blue `Hoàn tất`, amber `Chưa chốt giờ`) + full wrapping worker identity, compact chronological intervals + camera code, single-line `Tổng Xh · Y đ`, and right-side vertical action buttons (Stop/Plus + Pencil).
    - Removed the Site label completely from ordinary daily attendance cards while preserving actual session Site labels inside `Chi tiết chấm công` (`EditDayAttendanceSheet` / `DayDetailModal`). Desktop Web retains compact tables.
  - **Site-Based Operational Management, Transfers & Cross-Site Payroll**:
    - Added persistent `siteId` ownership to `Worker` and `Equipment` across Swift ([DomainModels.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Models/DomainModels.swift), [AttendanceService.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/AttendanceService.swift), [VietnameseSearch.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/VietnameseSearch.swift)), Backend ([db.mjs](backend/server/src/db.mjs), [sync.mjs](backend/server/src/sync.mjs), [export.mjs](backend/server/src/export.mjs)), and Web ([types.ts](web/src/core/types.ts), [operations.ts](web/src/core/operations.ts), [payroll.ts](web/src/core/payroll.ts)).
    - Promoted Site to an app-wide operational scope switched locally per device/browser (`Cài đặt` on iOS via `UserDefaults`; sidebar/top bar on Web via `localStorage`), scoping Attendance, Workers, Equipment, Payroll, Reports (with explicit `Tất cả Site` consolidated option), searches, selections, and inline creation.
    - Enforced global cross-Site equipment-code & CCCD uniqueness with direct `Chuyển Site` prompts instead of creating duplicates; blocked active-worker and active-custody-equipment transfers and concurrent transfer-vs-check-in races; preserved Build ≤19 backward compatibility by protecting stored `siteId` whenever older clients omit the key.
    - Preserved historical session `siteId`s verbatim (handling legacy pre-v2.4.0 `siteId == nil` sessions under canonical `Trịnh Xá` without rewriting history, while newly created Sites start empty) and reconciled cross-Site daily/weekly payroll & CSV/XLSX exports using combined 8-hour daily thresholds + largest-remainder allocation + authoritative worker-level payments (zero duplicate rounding or payments).

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.3.1`, Build `19`): `aca1f6895de2d7f01d58c621f7706c9900599b00` (backend hotfix `1776843e6ff9eddac7fa379cea1d3935a7e1b8b0`)
  - **Current delivered release (`v2.4.0`, Build `20`) implementation commit**: `6af560880d7dcd9c31b7f54a47163ef5571b45d4`
- **Local Xcode 26.3 v2.4.0 (Build 20) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release minor`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.4.0`** / **`20`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,399,693 bytes` (`2.29 MiB`)
  - SHA-256: `117c46254e3901bb4bd3dce1d9707f0704e0471f594a9a452d0251559d02fb76`
- **Telegram Delivery**:
  - **v2.4.0 — Build 20 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 102`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2399693`).
- **Production Deployment, Site Migration, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL: `https://il.esma.eu.org` (`{"ok":true,"db":"ok","service":"il-timesheet","version":"2.4.0","schemaVersion":3}`)
  - Production Site ownership migration (`change_log`-tracked via `applyPushOperations`, `latestSeq: 554`, `43` operations applied atomically):
    - Sole production Site: `Trịnh Xá` (`E0CD4645-529A-401D-BFDF-9CCDD06A0CF3`).
    - Workers: `23` active workers with unambiguous `Trịnh Xá` operational evidence assigned to `Trịnh Xá`; `1` soft-deleted 0-session worker skipped (`site_id = NULL`); `0` unassigned active workers.
    - Equipment: `20` active cameras with unambiguous `Trịnh Xá` evidence assigned to `Trịnh Xá`; `2` soft-deleted 0-session aliases (`51`, `116`) skipped (`site_id = NULL`); `0` unassigned active cameras.
    - Historical sessions untouched: `47` legacy `site_id = NULL` + `69` `Trịnh Xá` non-deleted sessions (`125` total rows including soft-deleted, `16` active on 2026-12-26 preserved intact).
  - SQLite health: `integrity_check = ok`, `foreign_key_check = []`, `activeDevices: 2`.
  - Pre-deployment encrypted R2 backup: `hourly/il-timesheet-20261226T025626Z.tar.gz.enc` (`130,128` bytes, SHA-256 `221c7a915e344a47de45df7e26cfba2f849a5f7d82b0cc0c49a1a48a6d6693ab`).
  - Post-deployment encrypted R2 backup: `hourly/il-timesheet-20261226T025650Z.tar.gz.enc` (`134,288` bytes, SHA-256 `46ad82bf69dad6a0c7f675f2f9125d4d20de35cbb76b8e9171196d21fd92dbe7`).
  - Rollback path: pre-v2.4.0 backend & web bundle preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.3.1/` alongside encrypted SQLite backups on MiniPC & Cloudflare R2.
- **Passcode Rotation Procedure (No Rebuild Required)**:
  - Run on MiniPC: `printf '%s' '<new_passcode>' | docker exec -i minipc-il-timesheet node src/cli.mjs hash-passcode > /srv/minipc/il-timesheet/secrets/web_passcode.hash && chmod 600 /srv/minipc/il-timesheet/secrets/web_passcode.hash`.

## 3. Actual Verification Results
- **Focused Swift Core Tests** (`swift test --package-path Packages/ILTimesheetCore --filter "build20SiteManagementTransferAndCrossSitePayroll|build19SwiftDecodingOfBackendWebPayloads|workerIdentifierCCCDAndBirthYear|staleQuickTextSaveProtection"`): **4/4 PASS** (`0.163s`).
- **Backend SQLite, Sync, Transfer & Export Tests** (`cd backend/server && npm test`): **12/12 PASS** (`1.31s`) — covers Site ownership, Build ≤19 `siteId` omission protection, active worker/equipment transfer blocking, concurrent transfer-vs-check-in race rejection, historical session-Site preservation, and cross-Site daily/weekly CSV export reconciliation.
- **Web TypeScript Core Tests & Production Vite Build** (`cd web && npm test && npm run build`): **5/5 PASS** (`0.257s`) + clean `tsc --noEmit && vite build` (`index-2NeU-wXN.js` `107.79 kB` gzip, `index-D4obgwAK.css` `8.00 kB` gzip, `sourcemap: false`).
- **Live Production HTTPS Verification (`https://il.esma.eu.org`, read-only)**: `/health/ready` → `200` (`version: "2.4.0"`), `GET /` → `200`, unauthenticated `/api/web/sync/pull` → `401`, unauthenticated `/api/v1/auth/me` → `401`.
- **Intentionally Skipped (D023)**: XCUITest, Simulator recordings/screenshots, comprehensive UI automation suites, and GitHub Actions waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.4.0 (Build 20)** (`ILTimesheet-unsigned.ipa`) over the existing paired installation on **iPhone 16 Pro Max (iOS 27.0)** without reinstalling or re-pairing; verify Settings shows `v2.4.0 (Build 20)`, compact daily cards (no Site label on cards, Site preserved in `Chi tiết chấm công`), compact `Vào hàng loạt` (Hủy/Xong + single-line equipment dropdown), `Ra hàng loạt` starting at `0/N`, and Site switching / `Chuyển Site` behavior on iOS and `https://il.esma.eu.org`.
