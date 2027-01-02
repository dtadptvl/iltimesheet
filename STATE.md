# STATE.md — Current Project State

Last updated: 2027-01-02 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M68 — IL Timesheet **v2.12.3 — Build 60: Daily Attendance Overview, Historical Classification & Worker Identity** (`D075`) — **COMPLETED, VERIFIED ACROSS BACKEND (`36/36`), WEB CORE (`35/35` + CLEAN `tsc --noEmit && vite build`), SWIFT CORE (`106/106`), REAL SWIFT `SelfHostedSyncEngine` → ISOLATED FASTIFY/SQLITE LIVE CASES A–E (`0.293s`), HEADLESS CHROMIUM WEB E2E (CASES A, B, C, E, G + VISUAL INSPECTION OF LIGHT/DARK MOBILE, CA POPOVER, DESKTOP, SEPARATE IDENTITY FIELDS & 8-DAY FULL-CCCD PDF), NATIVE iOS SIMULATOR LIGHT/DARK VISUAL INSPECTION, DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.12.3`, `schemaVersion: 4`) WITH BOTH AUTHORIZED PRODUCTION MIGRATIONS (`416/417` HISTORICAL SHIFTS CLASSIFIED, `1` AMBIGUOUS CONSERVATIVELY PRESERVED, `37` JAN 2 MORNING SESSIONS UNTOUCHED; `9/9` NOTES-TO-CCCD MIGRATED, `0` CONFLICTS), `0 VND` / `0 MIN` FINANCIAL DELTA & TWO INDEPENDENTLY VERIFIED PRE/POST ENCRYPTED R2 BACKUPS, AND DELIVERED AS UNSIGNED ARM64 IPA VIA TELEGRAM (`#169`)**.
- **Completed & Verified in M68 (v2.12.3 — Build 60)**:
  - **Whole-Day Main Attendance Screen & Unified Daily Cards (`AttendanceTabView.swift`, `AttendanceView.tsx`)**:
    - Removed the main-screen shift selector card (`Sáng`/`Chiều`/`Tối` tabs, shift hours, shift counts, shift-associated buttons, and oversized `Chưa phân ca` browsing card) completely on both iOS and Web.
    - Integrated side-by-side `[+ Vào ca]` and whole-day `[■ Ra ca (N)]` directly inside the **Daily Hero Summary Card** below the proportion bar; Hero Summary remains strictly whole-day unfiltered across search, status, and shift filters, and `Ra ca (N)` counts and opens bulk checkout across ALL eligible active workers for the selected date & Site regardless of shift.
    - Restored unified 1-card-per-worker daily cards displaying all daily sessions chronologically with compact Sunrise/Sun/Moon shift icons (`sunrise` / `sun.max` / `moon` on iOS; `Sunrise` / `Sun` / `Moon` on Web) and accessible Vietnamese labels (`Ca sáng` / `Ca chiều` / `Ca tối`), whole-day status & cumulative duration/wage, individual Stop targeting the worker's actual active session, and **birth-year-only card identity** (`Nguyễn Văn A · 1968`, or name alone when birth year is missing — ZERO CCCD substitution).
    - Added compact independent multi-select `[Ca ▾]` (`Ca (2)` / `Ca (1)`) popover filter beside status filters with `Lọc theo ca`, `Chọn tất cả`, 3 shift checkboxes with icons, non-empty selection guard, bottom `Áp dụng`, dismiss-without-applying preservation, and worker-level OR semantics retaining complete daily cards.
  - **One-Time Production Migration #1 — Historical Shift Classification (`backend/server/src/migrations/classifyHistoricalShifts.mjs`)**:
    - Classified **`416` of `417`** eligible historical `shift == null` sessions (`morning: 151`, `afternoon: 172`, `evening: 93`) for Site `Hưng Yên` (`E0CD4645-529A-401D-BFDF-9CCDD06A0CF3`) using configured Site shift windows (`07:00–11:00`, `13:00–17:00`, `19:00–22:00`), leaving `0` restrictive shift-window bounds added so legacy editability is preserved.
    - Conservatively left **`1`** genuinely ambiguous session (`sessionIdPrefix: 1581B9B3`, `2026-12-28`, `17:15–18:15` = `1035–1095`, `completed`, `outside_configured_shift_windows`) unclassified.
    - Left all **`37`** pre-classified Jan 2 morning sessions completely untouched; `0 VND` / `0 min` delta; `openCustody: 39 -> 39`; `scheduled: 39 -> 39`; idempotent second dry-run/run reported `updatedCount: 0`.
  - **Separate `Năm sinh` and `Số CCCD` Fields Universally (`DomainModels.swift`, `WorkersTabView.swift`, `AttendanceSheets.swift`, `CheckInDraftStore.swift`, `vietnamese.ts`, `operations.ts`, `WorkersView.tsx`, `AttendanceModals.tsx`, `checkInDraft.ts`, `sync.mjs`)**:
    - Replaced combined `Năm sinh / CCCD` input everywhere (worker creation, editing, nested check-in registration, durable drafts) with independent optional `Năm sinh` (4-digit integer) and `Số CCCD` (12-digit string preserving leading zeros), including backward-compatible draft migration and explicit JSON `null` clearing (`encode(birthYear, forKey: .birthYear)` in Swift + explicit key-presence handling in `sync.mjs`).
  - **One-Time Production Migration #2 — Notes-to-CCCD Migration (`backend/server/src/migrations/migrateNotesCccd.mjs`)**:
    - Audited all `71` workers (`9` with notes), atomically & idempotently migrated **`9` of `9`** valid 12-digit leading-zero CCCDs into `workers.cccd` and cleared the redundant pure-CCCD notes (`preservedNotesCount: 0`, `conflictExistingDifferingCount: 0`, `conflictDuplicateInSiteCount: 0`, `exceptions: []`, `0 VND` delta, zero raw CCCDs logged); idempotent re-run reported `updatedCount: 0`.
  - **Official Cash Payment Sheets — Dedicated Full `CCCD` Column (`CashPaymentSheet.swift`, `CashPaymentSheetPDFRenderer.swift`, `paymentSheet.mjs`)**:
    - Replaced `Năm sinh / CCCD` column with dedicated **`CCCD`** immediately after `Họ và tên` across native iOS PDF/XLSX and backend Web PDF/XLSX, rendering complete 12-digit CCCD preserving leading zeros (XLSX `t="inlineStr"` + `@` `numFmtId="49"` text style `18`), blank `""` when missing (never substituting birth year or dash), while keeping ordinary lists, attendance cards, and standard CSV/XLSX exports masked.
  - **Build 59 Integrity Closures (`sync.mjs`, `AttendanceService.swift`, `CheckInSubmissionCoordinator.swift`, `AttendanceSheets.swift`, `AttendanceModals.tsx`, `operations.ts`)**:
    - **10.1 Mixed unresolved + unsubmitted drafts**: Under Site shift-config changes, both iOS and Web require explicit operator review whenever ANY unsubmitted selected worker exists, preserving unresolved workers' exact original `operationId` and shift-window snapshot while aligning unsubmitted workers' canonical `reviewedWindow` across fingerprint, payload, and `nextUnresolved`.
    - **10.2 Shift-stripping bypass closure**: Backend `sync.mjs` now rejects `shift: ""`, whitespace, non-string/malformed `shift`, and `shift: null` stripping on classified sessions while preserving omitted-`shift` compatibility and classified-without-bounds legacy editability.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Implementation commit: `b1134ffe3c489091d443c305e2fbccedb67833c4`.
  - Delivered unsigned ARM64 IPA (`Telegram #169`):
    - File: `ILTimesheet-unsigned.ipa` (`CFBundleShortVersionString = 2.12.3`, `CFBundleVersion = 60`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`).
    - Size: `3,978,640` bytes (`3.8M`).
    - SHA-256: `6ba98bc25b29dea44ab052c5b3322d0d06e70e75e779fd8f6f6db2d67373293c`.
    - Binary verification: non-fat `Mach-O 64-bit executable arm64`, `code object is not signed at all`.
- **Production Audit, Deployment, Migrations, Independent Pre/Post R2 Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.12.3","schemaVersion":4}` (`minipc-il-timesheet` healthy).
  - Live Web bundle verified: `assets/index-Lfcsfk88.js` (`assets/index-DWznB_gQ.css`); unauthenticated `/api/v1/sync/pull`, `/api/web/sync/pull`, `/api/web/export/payment-sheet/pdf`, and `/api/web/export/payment-sheet/xlsx` all return `HTTP 401`; `/api/web/auth/session` returns `{"authenticated":false}` (`HTTP 200`).
  - Production SQLite post-migration audit (`integrity_check = ok`, `foreign_key_check = 0`, `orphanOpen = 0`, `change_log seq: 2690 -> 3115`, `deltaSeq: 425 = 416 sessions + 9 workers`, `PARITY_OK: true`):
    - **Dec 20–26 (7 days)**: `28` workers, `29,205` mins, Gross `13,919,000 VND`, Paid `12,915,000 VND`, Remaining `1,004,000 VND` (`cccdPopulatedRows: 5`, `cccdBlankRows: 23`) — `0 VND` delta.
    - **Dec 27–Jan 3 (8-day transitional, payday `2027-01-04`)**: `64` workers, `87,915` mins, Gross `41,645,000 VND`, Paid `0 VND`, Remaining `41,645,000 VND` (`cccdPopulatedRows: 9`, `cccdBlankRows: 55`) — `0 VND` delta.
  - **Pre-deploy encrypted R2 backup #1 (independently verified)**:
    - `runId`: `20270102T074206Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T074206Z.tar.gz.enc`
    - `encryptedSha256`: `a41d22b5b99eead9f5a0156b976f57fa9dde06a35a16fe488736b104d515c8f1`
    - `encryptedSizeBytes`: `604,864`
  - **Post-deploy & post-migration encrypted R2 backup #2 (independently verified)**:
    - `runId`: `20270102T074433Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T074433Z.tar.gz.enc`
    - `encryptedSha256`: `25c794fbddc97656670d1cfad2da8894b4019f960f8380e2160daee5b0843d66`
    - `encryptedSizeBytes`: `638,656`
  - Rollback snapshots preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.12.2/src` and `/home/home/il-timesheet-rollback-v2.12.2/il_timesheet_pre_v2123.db`.

## 3. Actual Verification Results
- **Backend (`cd backend/server && npm test`)**: **36/36 PASS (`4.54s`)** — including v2.12.3 Cases D (historical shift classification idempotency & ambiguous preservation), F (notes-to-CCCD migration, conflicts & idempotency), G (full-CCCD PDF/XLSX payment sheet + masked ordinary exports), and H.2 (`shift: ""` / whitespace / non-string / `null` stripping closure + independent `birthYear`/`cccd` clear semantics).
- **Web Core & Build (`cd web && npm test && npm run build`)**: **35/35 PASS (`350ms`)** + clean `tsc --noEmit && vite build` (`assets/index-Lfcsfk88.js`, `assets/index-DWznB_gQ.css`).
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **106/106 PASS** across 10 suites + **REAL Swift `SelfHostedSyncEngine` → isolated Fastify/SQLite live Cases A–E PASS (`0.293s`)**.
- **Live Browser Web E2E (`agent-browser`, Headless Chromium via CDP — NOT real iOS WebKit / NOT physical Mobile Safari)**: **`ALL WEB E2E CASES (A, B, C, E, G) PASSED`** — visually inspected Mobile Light/Dark Overview, `[Ca ▾]` multi-select popover, Desktop Light Overview, separate `Năm sinh` / `Số CCCD` worker form, and rendered 8-day `payment_sheet_8day_full_cccd.pdf` confirming crisp single-line leading-zero 12-digit CCCDs and blank missing cells (`ffmpeg` unavailable for `.webm` capture).
- **Native iOS Simulator Visual Verification (`iPhone 17 Pro Max` Simulator)**: Debug build succeeded and launched `com.dtadptvl.iltimesheet`, visually verifying Light & Dark whole-day overview layout. Physical iPhone 16 Pro Max (iOS 27.0) acceptance for both native IPA and real Mobile Safari remains owner-only.

## 4. Remaining Owner-Only Actions
1. Sign and sideload `ILTimesheet-unsigned.ipa` (**`v2.12.3 — Build 60`**, Telegram `#169`) onto iPhone 16 Pro Max (iOS 27.0), sync with `https://il.esma.eu.org`, and verify the whole-day overview, `[+ Vào ca]` / `[■ Ra ca (N)]` inside the Hero Card, compact Sunrise/Sun/Moon icons, `[Ca ▾]` multi-select filter, birth-year-only card identity, separate `Năm sinh` / `Số CCCD` fields, and exported full-CCCD Cash Payment Sheets.
2. Hard-refresh `https://il.esma.eu.org` (`assets/index-Lfcsfk88.js`) on physical iPhone Mobile Safari to verify the same whole-day layout, `[Ca ▾]` popover, separate identity inputs, and full-CCCD PDF/XLSX download on real iOS WebKit.
3. Optional manual review of the single conservatively preserved ambiguous historical session (`1581B9B3`, `2026-12-28`, `17:15–18:15`, outside Site shift windows) if the owner wishes to assign a shift manually.
