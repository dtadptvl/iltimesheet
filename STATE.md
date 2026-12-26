# STATE.md — Current Project State

Last updated: 2026-12-27 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M39 — IL Timesheet **v2.7.6 — Build 35** (`D046`: Universal `1,000 VND` Daily Wage Rounding Invariant Across Built-In & Custom Rules + Reference-Driven Native iOS `Chấm công` Design Proposal) — **COMPLETED, VERIFIED ACROSS SWIFT CORE (47/47 FOCUSED) + BACKEND (24/24) + WEB (16/16) + LIVE PRODUCTION PARITY & PAYMENT SHEET EXPORTS, DEPLOYED LIVE AT `https://il.esma.eu.org`, UNSIGNED ARM64 IPA DELIVERED VIA TELEGRAM, FULL-RES NATIVE iOS SIMULATOR LIGHT & DARK `Chấm công` DESIGN PREVIEWS DELIVERED VIA TELEGRAM FOR OWNER APPROVAL**.
- **Completed & Verified in M39 (v2.7.6 — Build 35)**:
  - **Universal `1,000 VND` Rounding Invariant Across All Rules (Built-In & Custom)**:
    - Defined `PayrollRule.universalRoundingStepVND = 1_000` (Swift) and `UNIVERSAL_ROUNDING_STEP_VND = 1000` (Backend & Web). `dailyWageVND` unconditionally enforces `1,000 VND` upward rounding regardless of any legacy or custom rule's serialized `roundingStepVND`, while preserving configurable hourly rates (`<8h` / `>=8h`) and daily thresholds.
    - Updated `PayrollRule.ensuringCurrentDefaults(in:)` (Swift) and `ensuringDefaultPayrollRules` (Backend/Web) to normalize **every** rule (built-in and custom) to `1,000 VND` across load, post-checksum backup restore (`BackupManager.restoreBackup`), and sync pulls.
    - Updated `SettingsAndSyncSheet.swift`, `AppStore.addPayrollRule`, and `AttendanceService.addPayrollRule` to remove the configurable rounding increment input and display `Làm tròn lên 1.000 đ (cố định)`.
    - Updated `backend/server/src/db.mjs` to idempotently upgrade **any** non-`1,000 VND` row in `payroll_rules` (built-in or custom) with bumped `revision` and `change_log` entry, and updated `backend/server/src/sync.mjs` to reject **any** incoming `payrollRule` push (built-in or custom UUID) whose `roundingStepVND !== 1000` (`status: 'conflict'`).
    - Updated `backend/shared/payroll_fixtures.json` to universal `1,000 VND` parity across Swift, Node, and TypeScript.
  - **Reference-Driven Native iOS `Chấm công` Design Proposal (Approval Gate — NOT in Build 35)**:
    - Owner rejected Concepts A, B, and C (and hybrids thereof). Zero unapproved design changes were included in `v2.7.6 — Build 35`.
    - Studied **Things 3**, **Timery**, **Apple Health**, **Linear**, and **Copilot Money** and built an isolated native SwiftUI `Chấm công` prototype rendered directly on the `iPhone 17 Pro Max` Simulator (`iOS 26.2`) at full native `@3x` resolution (`1320 × 2868`) in Light Mode and Dark Mode.
    - Delivered full-resolution Light and Dark Mode PNG previews directly via Telegram (`chamcong_proposal_light.png`, `chamcong_proposal_dark.png`) for owner inspection on iPhone before any application-wide UI redesign.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.7.5`, Build `34`): `fcba6bd138ee8f06c6d0d88b2b31f6e8a6ebd4a7` (provenance `79733445c253aa7063e6635f9d578c2d1a582206`)
  - **Current delivered release (`v2.7.6`, Build `35`) implementation commit**: `865a77ca78dbe5769b9c580afb22c68450d3b168`
- **Telegram Delivery**:
  - **v2.7.6 — Build 35 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 117`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2743718`).
  - **Native `Chấm công` Design Proposal Previews (`1320 × 2868`)**: Delivered directly as uncompressed PNG documents via Telegram (`chamcong_proposal_light.png` + `chamcong_proposal_dark.png`).
- **Local Xcode 26.3 v2.7.6 (Build 35) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.7.6`** / **`35`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,743,718 bytes` (`2.62 MiB`)
  - SHA-256: `0b1526737c83121f6849353804049439d9c59a8222d43247e18c830989fc40b7`
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Pre-deploy production audit: `2` payroll rules (both `1000 VND`, `0` custom non-1,000 rules), `1` Site (`Trịnh Xá`, `E0CD4645-529A-401D-BFDF-9CCDD06A0CF3`), `29` workers, `20` equipment, `144` non-deleted sessions (`0` active, `2026-12-23..2026-12-26`), `0` payments — zero operational changes since Build 34 audit.
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.7.6","schemaVersion":3}`.
  - Live post-deploy SQLite integrity & Dec 20–26 payment sheet parity: `integrity_check = ok`, `foreign_key_check = []`, `28` workers, `30,665` minutes, **`14,648,000 VND`** gross/net payable, XLSX `5,824 bytes`, PDF `33,593 bytes` (`%PDF-`).
  - Pre-deployment encrypted R2 backup: `hourly/il-timesheet-20261226T174826Z.tar.gz.enc` (`sha256: a7cb70c970b4ca9b9cfcee033c5faa7a54407ec26b52f25a280cb27356d20cc5`, `177,696 bytes`).
  - Post-deployment encrypted R2 backup: `hourly/il-timesheet-20261226T174952Z.tar.gz.enc` (`sha256: cf2c0247761c1ca4f7f4a5a734fdced3284b80813d86377365c7746bbe17950f`, `177,696 bytes`).
  - Rollback path: pre-v2.7.6 backend + Web source preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.7.5/`.

## 3. Actual Verification Results
- **Swift Core (`swift test` focused suites)**: **47/47 PASS (`0.58s`)** across `PayrollAndParserTests`, `FlexiblePayrollAndPaymentSheetTests`, `SyncAndConflictTests`, and `PersistenceDurabilityTests` (verifying custom 5k/2k rules forced to 1,000 VND, pre-v2.7.6 custom-rule backup SHA-256 restore + normalization, durable persistence, and sync parity).
- **Backend (`cd backend/server && npm test`)**: **24/24 PASS (`3.48s`)** (verifying custom non-1,000 rule sync rejection, valid custom 1,000 rule acceptance, all-rule SQLite startup migration + `change_log` emission, and payment integrity).
- **Web (`cd web && npm test && npm run build`)**: **16/16 PASS (`0.26s`)** + clean `tsc --noEmit && vite build` (`assets/index-yrwQT8wG.js`, `assets/index-gbCLN5Uy.css`).
- **Intentionally Skipped (`D023`)**: XCUITest suites and GitHub Actions hosted runner waits.

## 4. Remaining Owner-Only Actions & Design Approval Gate
1. **Install IL Timesheet `v2.7.6` (Build `35`)** (`ILTimesheet-unsigned.ipa`) on **iPhone 16 Pro Max (iOS 27.0)** over the existing paired app.
2. **Inspect the full-resolution Light & Dark Mode `Chấm công` native iOS previews** delivered via Telegram (`chamcong_proposal_light.png` & `chamcong_proposal_dark.png`) and confirm whether to approve this visual direction (or request targeted refinements) before rolling it out across iOS and Web in the next release.
