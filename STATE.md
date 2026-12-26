# STATE.md — Current Project State

Last updated: 2026-12-26 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M28 — IL Timesheet **v2.6.0 — Build 24**: Flexible 7-Day Payroll Cycles, 1,000 VND Daily Rounding & Print-Ready Cash Payment Sheets (`D034`) — **COMPLETED, TESTED ACROSS SWIFT / BACKEND / WEB, VISUALLY VERIFIED (MULTI-PAGE A4 LANDSCAPE PDF/XLSX & WEB UI), DEPLOYED LIVE AT `https://il.esma.eu.org`, PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M28 (v2.6.0 — Build 24)**:
  - **Flexible 7-Day Payroll Cycles (`Sunday–Saturday` Default + Custom Start Dates)**:
    - Default payroll cycle runs **Sunday–Saturday** (`Asia/Ho_Chi_Minh`) with payday on the following **Sunday** (`start + 7`). Opening Payroll on Sunday defaults to the cycle that ended yesterday (`today - 7`, e.g., Sunday `27/12/2026` → `20/12/2026–26/12/2026`); Mon–Sat defaults to the current Sunday cycle.
    - Operators can pick any custom calendar start date (always 7 consecutive days: `end = start + 6`, `payday = start + 7`), navigate ±7 days, or tap `Về kỳ mặc định` on both iOS ([PayrollTabView.swift](App/ILTimesheet/Views/PayrollTabView.swift)) and Web ([PayrollView.tsx](web/src/views/PayrollView.tsx)), with Monday-normalization removed from new/custom cycles while preserving historical Monday–Sunday payments untouched.
  - **Updated 1,000 VND Daily Wage Rounding (Effective `2026-12-20`)**:
    - Added versioned `PayrollRule.v2Default` (`effectiveFrom: 2026-12-20`, `thresholdMinutes: 480`, `<8h: 25,000 VND/h`, `>=8h: 30,000 VND/h`, `roundingStepVND: 1,000`) with exact integer arithmetic across Swift ([DomainModels.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Models/DomainModels.swift), [PayrollEngine.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/PayrollEngine.swift)), Backend ([payroll.mjs](backend/server/src/payroll.mjs), [db.mjs](backend/server/src/db.mjs)), and Web ([payroll.ts](web/src/core/payroll.ts)), while preserving `5,000 VND` rounding (`PayrollRule.v1Default`) for historical dates `< 2026-12-20`.
    - Verified all 8 owner acceptance examples (`4h=100k`, `4h05p=103k`, `4h30p=113k`, `7h59p=200k`, `8h=240k`, `8h01p=241k`, `8h05p=243k`, `8h30p=255k`) and shared [payroll_fixtures.json](backend/shared/payroll_fixtures.json) parity across all three runtimes.
  - **Overlap-Safe Duplicate-Payment Prevention & Server Guardrails**:
    - Added deterministic oldest-outstanding-day-first `PaymentRecord.allocations` (`PaymentDayAllocation { workDate, amountVND }`) + `cycleEnd` so overlapping custom cycles never double-pay already-settled days while preserving partial payments, voids, attendance edits, independent Site histories, and legacy unallocated Monday–Sunday payments.
    - Added client + server (`backend/server/src/sync.mjs`) authoritative outstanding validation and `expectedOutstandingVND` stale-amount guards (preventing concurrent iOS/Web duplicate payments and stale post-export payments).
    - Extended server `/api/v1/sync/push` and `/api/v1/sync/pull` capability gate to require `independent_sites` AND `flexible_payroll` (`HTTP 426 Upgrade Required`, never `401/403`, preserving pairing credentials and pending local edits).
  - **Print-Ready Cash Payment Sheets (`Xuất bảng ký nhận` — PDF & XLSX)**:
    - Implemented native iOS [CashPaymentSheet.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/CashPaymentSheet.swift) + [CashPaymentSheetPDFRenderer.swift](App/ILTimesheet/Services/CashPaymentSheetPDFRenderer.swift) (`UIGraphicsPDFRenderer`, Share Sheet) and backend/Web [paymentSheet.mjs](backend/server/src/paymentSheet.mjs) (`pdfkit` + Docker `fonts-dejavu-core` `DejaVuSans.ttf`, authenticated `GET /api/web/export/payment-sheet/{pdf,xlsx}`).
    - A4 landscape (`841.89 × 595.28 pt` PDF; `paperSize="9"`, `orientation="landscape"`, `fitToWidth="1"`, `_xlnm.Print_Titles` repeating headers, numeric `#,##0` currency, numeric Excel duration serials, live `<f>SUM(...)` formulas with cached values), 1 worker per row, Vietnamese personal-name sorting, duplicate-name disambiguation only where needed, zero full CCCD / equipment / session intervals, conditional `Tổng lương`/`Đã trả`/`Thực nhận` columns, wide empty `Ký nhận` column, repeated headers on multi-page sheets, totals reconciliation, confirmation sentence, and `Người lập bảng` / `Người chi tiền` signature blocks. Exporting NEVER records a payment.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.5.2`, Build `23`): `e075a12e97a7750b3f7dc67227139df1464f6bda`
  - **Current delivered release (`v2.6.0`, Build `24`) implementation commit**: `87582b64327e51f9579943733bd5cb624f24309a`
- **Local Xcode 26.3 v2.6.0 (Build 24) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release minor`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.6.0`** / **`24`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,443,726 bytes` (`2.33 MiB`)
  - SHA-256: `432152ba2b6455930f1e87fed8b6d775a29e87b831af8613bb9c28ec15655a0a`
- **Telegram Delivery**:
  - **v2.6.0 — Build 24 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 106`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2443726`).
- **Production Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL: `https://il.esma.eu.org` (`index-Coay2i2O.js` / `v2.6.0 Web`, `index-CDy593Gd.css`; backend `GET /health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.6.0","schemaVersion":3}`).
  - Live SQLite integrity: `integrity_check = ok`, `foreign_key_check = []`, `payroll_rules` seeded with V1 (`5000`, `2020-01-01`) + V2 (`1000`, `2026-12-20`), `127` attendance sessions & `0` payments preserved untouched, `/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf` verified present in container.
  - Pre-deployment encrypted R2 backup: `runId: 20261226T053343Z`, `r2ObjectKey: hourly/il-timesheet-20261226T053343Z.tar.gz.enc`, `encryptedSha256: a1b09db610341860bffb57aee5ec5b0e124d218ed7af43bca72c171bab64f6cb` (`145,552 bytes`).
  - Post-deployment encrypted R2 backup: `runId: 20261226T053722Z`, `r2ObjectKey: hourly/il-timesheet-20261226T053722Z.tar.gz.enc`, `encryptedSha256: fac6ccb16ae24db835875a605239601b68a58f70f6bd4a8f94da12e3c9d2b1ed` (`145,840 bytes`).
  - Rollback path: pre-v2.6.0 backend + Web bundle preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.5.2/`.
- **Passcode Rotation Procedure (No Rebuild Required)**:
  - Run on MiniPC: `printf '%s' '<new_passcode>' | docker exec -i minipc-il-timesheet node src/cli.mjs hash-passcode > /srv/minipc/il-timesheet/secrets/web_passcode.hash && chmod 600 /srv/minipc/il-timesheet/secrets/web_passcode.hash`.

## 3. Actual Verification Results
- **Swift Core (`swift test --package-path Packages/ILTimesheetCore`)**: **60/60 PASS** across 5 suites (including new `FlexiblePayrollAndPaymentSheetTests` covering Sunday–Saturday/payday defaults, custom & year-end 7-day cycles, all 8 `1,000 VND` rounding examples, `< 2026-12-20` `5,000 VND` preservation, overlapping-cycle oldest-day-first allocations, partial payments, voids, stale-amount guard, legacy Monday–Sunday payment preservation, and Cash Payment Sheet builder/XLSX verification).
- **Backend Integration (`cd backend/server && npm test`)**: **14/14 PASS** (including `v2.6.0 Build 24` test verifying `v2DailyCases` parity, seeded V1+V2 rules, `HTTP 426` when `flexible_payroll` is missing without revoking token, server-side overlapping-cycle duplicate-payment rejection, stale `expectedOutstandingVND` rejection, and authenticated `GET /api/web/export/payment-sheet/{pdf,xlsx}` returning valid PDF/XLSX with zero payments recorded and zero full CCCD / equipment leakage).
- **Web Unit Tests & Production Build (`cd web && npm test && npm run build`)**: **6/6 PASS** + clean `tsc --noEmit && vite build` (`index-Coay2i2O.js` `108.71 kB` gzip, `index-CDy593Gd.css` `8.18 kB` gzip).
- **Visual Print-Layout & UI Inspection**:
  - Generated synthetic **26-worker multi-page Cash Payment Sheet** (long Vietnamese names, duplicate `Nguyễn Văn An` disambiguated by birth year & masked CCCD, partial payments, 7 attendance days) and visually inspected both rendered A4 landscape (`841.89 × 595.28 pt`) PDF pages: crisp Vietnamese diacritics, zero split/clipped rows, repeated title + column headers on Page 2, wide handwritten `Ký nhận` column, reconciled totals (`922h15p`, `25.886.000`, `350.000`, `25.536.000`), confirmation sentence, `Người lập bảng` / `Người chi tiền` signature blocks, and `Trang 1 / 2` – `Trang 2 / 2`.
  - Inspected generated XLSX XML confirming `paperSize="9"`, `orientation="landscape"`, `fitToWidth="1"`, `_xlnm.Print_Titles`, `<f>SUM(...)` formulas, and zero CCCD/equipment leakage.
  - Built Debug iOS Simulator app (`** BUILD SUCCEEDED **`) and visually inspected responsive Web Payroll UI (Desktop `1280×860` and Mobile `390×844` Dark Mode), fixing dark-mode hover contrast on export buttons before final deploy.
- **Intentionally Skipped (`D023`)**: Full XCUITest suites and GitHub Actions hosted runner waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.6.0 (Build 24)** (`ILTimesheet-unsigned.ipa`) directly over the existing paired app on **iPhone 16 Pro Max (iOS 27.0)** (no reinstall/re-pair required; required to continue syncing under the new `flexible_payroll` server capability gate) and confirm:
  1. Opening `Trả lương` defaults to `20/12 – 26/12/2026` (and on Sunday `27/12/2026` defaults to that same completed cycle), supports custom 7-day cycle selection + `Về kỳ mặc định`, and shows updated `1.000 đ` daily wage rounding.
  2. Tapping `Xuất bảng ký nhận` (PDF & Excel) opens the iOS Share Sheet / AirPrint preview cleanly in A4 landscape without creating any payment records.
  3. Matching behavior on desktop & mobile Web at `https://il.esma.eu.org` (`Tiền lương` → `Xuất bảng ký nhận (PDF)` / `Xuất Excel (.xlsx)` & `Trả hàng loạt`).
