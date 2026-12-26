# STATE.md — Current Project State

Last updated: 2026-12-26 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M36 — IL Timesheet **v2.7.3 — Build 32** (`D042`) + **Web-Only Hotfix: Reliable Grouped Attendance Retry (`D043`)** — **COMPLETED, VERIFIED ACROSS WEB UNIT TESTS / BACKEND REGRESSION / REAL POST-COMMIT RESPONSE-LOSS PROXY + LIVE BROWSER E2E (CHECKOUT & FUTURE-START CHECK-IN), DEPLOYED LIVE AT `https://il.esma.eu.org` WITH EXACT DEC 20–26 PAYROLL PARITY; NATIVE iOS v2.7.3 — BUILD 32 UNCHANGED**.
- **Completed & Verified in Web-Only Hotfix (`D043`, post-Build 32)**:
  - **P1 Checkout Retry After Ambiguous Network Failure (`Ra ca`)**: Preserved exact submitted checkout operations (`UnresolvedCheckoutGroup` with original `operationId`s, `sessionId`, `workerId`, `targetEnd`, `baseRevision`) independently of `activeItems` (`planBulkCheckoutGroupRetry` in `web/src/core/operations.ts`, `BulkCheckoutModal` in `web/src/components/AttendanceModals.tsx`). Even when best-effort refresh removes committed sessions from `activeItems`, unresolved items remain visible with `(Chưa rõ kết quả)` and `Thử lại / Đối soát (N)`, replay exact original `operationId`s to confirm `duplicate` (`ok: true`) vs genuine `conflict` (preserving concurrent edits by other devices without overwriting), and close cleanly once all entries are confirmed.
  - **Future-Start Check-In Retry Across Approved Start Time (`Vào ca`)**: Excluded `allowFutureStartToday` and clock time from `buildCheckInIntentFingerprint`, stored `UnresolvedCheckInGroup` preserving original `operationId`s and `approvedFutureStartToday`, allowed retrying an unchanged approved submission both before and after the approved start time without redundant `Vẫn thêm` prompts, guarded material edits on unresolved entries behind an authoritative `onRefresh()` pull (`App.tsx` `refreshData` returning `Promise<AppDataset | null>`), and hardened `pushWebOperations` (`web/src/core/api.ts`) against truncated HTTP 200 bodies.
- **Completed & Verified in M36 (v2.7.3 — Build 32)**:
  - **Dedicated `Năm sinh / CCCD` Column Across All 4 Exporters (`CashPaymentSheet.swift`, `CashPaymentSheetPDFRenderer.swift`, `backend/server/src/paymentSheet.mjs`)**:
    - Replaced conditional duplicate-name suffixes inside `Họ và tên` with a dedicated **`Năm sinh / CCCD`** column immediately beside `Họ và tên` across native iOS PDF, native iOS XLSX, Backend/Web PDF, and Backend/Web XLSX (`STT | Họ và tên | Năm sinh / CCCD | 7 daily columns | Tổng giờ | [Tổng lương | Đã trả] | Thực nhận | Ký nhận`).
    - Identity display rules: birth year only (`1958`), privacy-masked CCCD (`••••••••1234`, last 4 digits only — never raw 12-digit CCCD anywhere in cells, formulas, XML, or PDF metadata), both (`1985 · ••••••••5678`), or neither (`—`); `Họ và tên` displays ONLY the worker's full name.
    - Preserved crisp A4 landscape print quality (`marginX = 24 pt` / `793.89 pt` content width), dynamic row heights measuring both `displayName` and `identityDisplay`, wide handwritten `Ký nhận` column (`115.89 pt` ordinary / `101.89 pt` prior-payments), repeated multi-page table headers, shifted Excel formulas (`=SUM(D{r}:J{r})`, `=SUM(K...)`, `=SUM(L...)`, `=SUM(M...)`, `=SUM(N...)`), `A{tot}:J{tot}` totals merges, explicit `_xlnm.Print_Area` + `_xlnm.Print_Titles`, and read-only zero-side-effect export semantics.
  - **P1 — Authoritative Web Grouped Partial-Success Handling (`web/src/core/types.ts`, `web/src/core/operations.ts`, `web/src/App.tsx`, `web/src/components/AttendanceModals.tsx`)**:
    - Upgraded `handleCommit` (`CommitOptions.onGroupOutcome`) to propagate authoritative server `groupResults` (and network errors with best-effort refresh) into `BulkCheckInModal` (`Vào ca`) and `BulkCheckoutModal` (`Ra ca`).
    - Added pure reconcilers `reconcileBulkCheckInDraft` and `reconcileBulkCheckoutDraft` plus per-worker/per-session idempotent operation caches across network retries.
    - Partial failures (e.g. 4/5 succeed, 1 fails) immediately remove committed entries, keep failed entries with equipment (visibly labeled `(Đang bận)` if concurrently taken), individual time overrides, date, and common hours intact alongside an actionable summary (`Đã lưu 4/5 nhân công. Còn 1 nhân công cần xử lý.`), and close the modal only when all intended entries commit.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.7.2`, Build `31`): `88cfca28a1418e536a8d7204ad9fd546b3e9288c` (provenance `a1d110c47987a9e37c222395938426bd4e5915e8`)
  - **Current delivered native iOS release (`v2.7.3`, Build `32`) implementation commit**: `e95c65da55334ae8058cd71bf625a9a9333c6b97` (provenance `48afb23a1479e8604b87d7c816910f3632152094` — unchanged)
  - **Web-only hotfix (`D043` Reliable Grouped Attendance Retry) commit**: `3438e2975659f8bf5bb5c0ecb4624a9fcae06d6f`
- **Telegram Delivery**:
  - **v2.7.3 — Build 32 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 114`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2667539`).
- **Local Xcode 26.3 v2.7.3 (Build 32) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.7.3`** / **`32`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,667,539 bytes` (`2.54 MiB`)
  - SHA-256: `fb1d5f3a2db01348bf309fa1c79d09d5fdc17e9c8777efa85db941d2154b6e75`
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Original legacy Site UUID: `E0CD4645-529A-401D-BFDF-9CCDD06A0CF3` (`Trịnh Xá`, `isLegacyDefault: true`, `rev: 2`, `meta.legacy_default_site_id` anchored).
  - Pre- and post-deploy Dec 20–26 payroll parity (`2026-12-20..2026-12-26`, Site `E0CD4645...`): **`24` workers**, **`26,865` completed minutes**, **`12,793,000 VND`** total wage, **`0 VND`** paid, **`12,793,000 VND`** net payable (`integrity_check = ok`, `foreign_key_check = []`, `latestSeq = 737`, `payments = 0` — 100% bit-for-bit identical pre/post and unchanged by live PDF/XLSX export).
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.7.3","schemaVersion":3}`; Web serves `assets/index-DlT4Hq3k.js` + `assets/index-B1VtmiaD.css` (`v2.7.3 Web` + grouped-retry hotfix `D043`).
  - Web hotfix rollback path: pre-hotfix `v2.7.3` Web bundle preserved on MiniPC at `/home/home/il-timesheet-rollback-web-v2.7.3-prehotfix/public`.
  - Live read-only PDF & XLSX export checks on production DB: PDF (`32,632 bytes`, `%PDF-`), XLSX (`5,547 bytes`, `Năm sinh / CCCD`, `<f>SUM(D6:J6)</f>`, `_xlnm.Print_Area`, `_xlnm.Print_Titles`, zero CCCD leakage, `seq 737 -> 737`, `payments 0 -> 0`).
  - Pre-deployment encrypted R2 backup: `runId: 20261226T110138Z`, `r2ObjectKey: hourly/il-timesheet-20261226T110138Z.tar.gz.enc`, `encryptedSha256: 4940a83bda4443e0bfeceecc41571a403d3bd28139a1bca2ac596e1bb8f99b60` (`167,760 bytes`).
  - Post-deployment encrypted R2 backup: `runId: 20261226T110256Z`, `r2ObjectKey: hourly/il-timesheet-20261226T110256Z.tar.gz.enc`, `encryptedSha256: 03509dd447dac1cf38104ec055f29ea2b84c43b5f29093ef9c830ba76b5abc48` (`167,760 bytes`).
  - Rollback path: pre-v2.7.3 backend + Web bundle preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.7.2/`.

## 3. Actual Verification Results
- **Swift Core (`swift test --package-path Packages/ILTimesheetCore`)**: **72/72 PASS (`0.778s`)** across 5 suites — including updated `cashPaymentSheetBuilderAndXLSXPrintReadyVerification` covering all 5 identity cases, duplicate full names, long Vietnamese names, ordinary (13-col) & prior-payment (15-col) XLSX XML structure, shifted `=SUM(D6:J6)` / `=SUM(K..N)` formulas, `A11:J11` merge, `_xlnm.Print_Area`, `_xlnm.Print_Titles`, and zero unmasked CCCD leakage.
- **Backend Integration (`cd backend/server && npm test`)**: **22/22 PASS (`2.99s`)** — including Test 22 verifying both ordinary (13-col) and prior-payment (15-col) XLSX & PDF exports, zero CCCD leakage, read-only export semantics, and real grouped partial-success (`5 -> 4+1`, idempotent network replay returning `duplicate`, retry remaining 1 -> 0 duplicates).
- **Web Unit Tests & Production Build (`cd web && npm test && npm run build`)**: **13/13 PASS (`0.28s`)** + clean `tsc --noEmit && vite build` (`assets/index-B-3AJy3e.js`, `assets/index-B1VtmiaD.css`).
- **Rendered Synthetic Multi-Page PDF & XLSX Inspection**: Visually inspected rendered 2-page A4 landscape PDFs and parsed XLSX data/formulas for 23 synthetic workers (both ordinary 13-col and prior-payment 15-col), confirming Vietnamese diacritics, zero clipping/overlap, dynamic row height for long names & combined identifiers, wide signature column, repeated headers on Page 2, and exact shifted formulas.
- **Actual Live Browser Partial-Success & Retry Verification (`agent-browser`)**: Executed full 5-worker check-in with concurrent `IL14` conflict on isolated Fastify+SQLite server: confirmed modal stayed open with `Đã lưu 4/5 nhân công. Còn 1 nhân công cần xử lý.`, 4 succeeded workers removed, failed worker (`Hoàng Văn Em`) retained with `IL14 (Đang bận)` and preserved `Giờ riêng`, switched `IL14 (Đang bận)` → `IL15`, clicked `Xong (1)` → modal closed cleanly with `{"activeSessions":6,"activeCustody":6,"uniqueWorkers":6}` (zero duplicates).
- **Intentionally Skipped (`D023`)**: Full XCUITest suites and GitHub Actions hosted runner waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.7.3 (Build 32)** (`ILTimesheet-unsigned.ipa`) over the existing paired app on **iPhone 16 Pro Max (iOS 27.0)** (preserves pairing credentials and all local/synced data).
- Ready for Sunday, December 27, 2026 cash payroll (`Xuất bảng ký nhận` PDF/XLSX with dedicated `Năm sinh / CCCD` column; `24` workers, `26,865` completed minutes, `12,793,000 VND` baseline prior to any further Saturday evening attendance).
