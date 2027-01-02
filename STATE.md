# STATE.md — Current Project State

Last updated: 2027-01-02 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M66 — IL Timesheet **v2.12.1 — Build 58: Fixed-Shift Integrity & Transition Hotfix** (`D073`) — **COMPLETED, VERIFIED ACROSS BACKEND (`32/32`), WEB CORE (`34/34` + CLEAN `tsc --noEmit && vite build`), SWIFT CORE (`104/104` + LIVE SWIFT `SelfHostedSyncEngine` → ISOLATED FASTIFY/SQLITE CASE D), DEBUG iOS SIMULATOR BUILD (`iPhone 17 Pro Max`), LIVE CHROMIUM MOBILE WEB E2E (CASE C & F SCREENSHOTS INSPECTED) + REAL iOS 26.3 SIMULATOR MOBILE SAFARI DIAGNOSTICS, DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.12.1`, `schemaVersion: 4`) WITH AUTHORIZED JAN 2 MORNING CLASSIFICATION (`37/37` SESSIONS, IDEMPOTENT RE-RUN `0`, ZERO VND DELTA), SQLITE INTEGRITY & TWO INDEPENDENTLY VERIFIED PRE/POST ENCRYPTED R2 BACKUPS, AND DELIVERED AS UNSIGNED ARM64 IPA VIA TELEGRAM (`#167`)**.
- **Completed & Verified in M66 (v2.12.1 — Build 58)**:
  - **P1 — Universal Fixed-Shift Attendance Integrity (Backend, Web, Swift Core & Native iOS)**:
    - Enforced fixed-shift assignment (`morning` / `afternoon` / `evening`) and concrete shift-bounded end times across all new ordinary attendance entry paths (`Vào ca`, `QuickAdd`, `DayDetail` Add, Quick Text enclosing-shift inference, fixed-shift equipment transfers, and `/api/v1/sync/push` / `/api/web/sync/push`), while preserving genuine `xlsx_import` and pre-Build-57 (`< 2027-01-02T03:45:00Z`) records.
    - Blocked stripping `shift`, stripping snapshotted shift bounds, or cancelling `scheduledEndMinute` while remaining `.active` on existing shift-bound sessions (`Hủy lịch` hidden in UI and rejected in domain/server layers).
    - Preserved editability without retroactive clamping for legacy unclassified (`shift == nil`) and legacy classified-without-bounds sessions (including the authorized Jan 2 morning cohort).
  - **P1 — Owner-Authorized One-Time Jan 2, 2027 Morning Attendance Classification (`classifyJan2Morning.mjs`)**:
    - Dry-run audit verified `37/37` eligible pre-Build-57 morning sessions on `2027-01-02` at Site `Hưng Yên` (`E0CD4645-529A-401D-BFDF-9CCDD06A0CF3`), `0` already classified, `0` ambiguous.
    - Atomic execution updated `37` sessions to `shift: 'morning'` ONLY (omitting restrictive `shiftWindowStartMinute`/`EndMinute`, preserving exact `07:00–11:30` / `07:30–11:30` times, UUIDs, custody, and notes) and emitted `37` wrapped `{ session: ... }` `change_log` entries (`seq 2566 → 2603`).
    - Idempotent second execution updated `0` rows; exact `0 VND` delta confirmed across both `Dec 20–26` and `Dec 27–Jan 3` payroll cycles.
  - **P1 — Shift-Scoped Attendance Lists, Statuses & Actions (Native iOS & Web)**:
    - Hero Daily Summary (`Lương ngày tạm tính · cả ngày` / `Tổng lương ngày · cả ngày`) derives strictly from whole-day unfiltered sessions (unchanged by shift tab switches AND search queries).
    - Selected-shift worker rows, status filter badges (`Tất cả`/`Đang làm`/`Đã xong`/`Thiếu giờ`), timers, and Stop buttons derive strictly from the selected shift's sessions only.
    - Legacy unclassified sessions (`shift == nil`) are cleanly accessible via a dedicated `Xem (N)` toggle + `Ra ca (M)` bar without mixing into `Sáng` / `Chiều` / `Tối`.
  - **P1 — Immutable Shift Context in Drafts, Fingerprints, Transfers & Offline Sync**:
    - Added `shift`, `shiftWindowStartMinute`, and `shiftWindowEndMinute` to check-in intent fingerprints, future-start confirmation fingerprints, `UnresolvedCheckInSubmission` / `UnresolvedCheckInGroup`, and fixed-shift equipment transfers (`transferActiveEquipment` / `transferEquipmentInDraft`).
    - Verified real Swift `SelfHostedSyncEngine` wire payloads against an isolated Fastify/SQLite server (`v2121LiveSwiftToFastifyOfflineSync` PASS in `0.059s`).
  - **Payroll Compatibility Safeguard**:
    - Legacy payment records lacking explicit `cycleEnd` fall back strictly to `weekStart + 6 days` (`DomainModels.swift`, `web/src/core/payroll.ts`, `backend/server/src/payroll.mjs`, `backend/server/src/sync.mjs`), preserving original 7-day semantics while new Dec 27 transitional payments store `cycleEnd = '2027-01-03'`.
  - **Mobile Safari Bottom Navigation Polish (`web/src/App.tsx`)**:
    - Replaced semi-transparent `bg/95 backdrop-blur` with 100% opaque `bg-[var(--color-surface)]`, tightened nav height to `48px` (`pt-[5px] pb-[4px]`), tightened `<main>` mobile bottom padding, and dynamically synced `<meta name="theme-color">` (`#FFFFFF` Light / `#121C20` Dark). Real iOS 26.3 Simulator Safari confirmed `env(safe-area-inset-bottom) = 0px` when Safari's toolbar is expanded (`innerHeight = vvHeight = 796`); remaining ~14–16pt gap below `innerHeight` is Safari 26/27 Liquid Glass browser-owned chrome.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Implementation commit (`v2.12.1 — Build 58`): `a547944c8aa7cebe2c3f01c2b91b1cb9f365aa1c`.
  - Delivered unsigned ARM64 IPA (`Telegram #167`):
    - File: `ILTimesheet-unsigned.ipa` (`CFBundleShortVersionString = 2.12.1`, `CFBundleVersion = 58`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`).
    - Size: `3,956,768` bytes (`3.8M`).
    - SHA-256: `730b34a6ba2528fe428e77d094fdcdaadbd2b409359936e4c2ddbf9d336fcfa9`.
    - Binary verification: non-fat `Mach-O 64-bit executable arm64`, `code object is not signed at all`.
- **Production Audit, Deployment, Jan 2 Classification, Independent Pre/Post R2 Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.12.1","schemaVersion":4}` (`minipc-il-timesheet` healthy).
  - Live Web bundle verified: `assets/index-D-utv0sY.js` (`assets/index-DHogsPmr.css`); unauthenticated `/api/v1/sync/pull` returns `HTTP 401`; `/api/web/auth/session` returns `{"authenticated":false}`.
  - Production SQLite post-classification audit (`integrity_check = ok`, `foreign_key_check = 0`, `orphanOpen = 0`, `latestSeq = 2603`):
    - Jan 2, 2027 sessions: `37` classified `morning`, `0` with restrictive `shiftWindowStartMinute`/`EndMinute`, `0` unclassified remaining.
    - Payments: `22` total, `0` legacy-without-`cycleEnd` or Dec 27 payments.
  - Exact financial parity verified before & after Jan 2 classification (ZERO VND delta):
    - **Dec 20–26 (7 days)**: Gross `13,919,000 VND`, Paid `12,915,000 VND`, Remaining `1,004,000 VND`.
    - **Dec 27–Jan 3 (8-day transitional, payday `2027-01-04`)**: Gross `41,645,000 VND`, Paid `0 VND`, Remaining `41,645,000 VND`.
  - **Pre-deploy encrypted R2 backup #1 (independently verified)**:
    - `runId`: `20270102T051720Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T051720Z.tar.gz.enc`
    - `encryptedSha256`: `4d0320af312c69cdbf034d4bf4a7041ba31f064ca8aeb700dda7788a4c03ac45`
    - `encryptedSizeBytes`: `575,456`
  - **Post-deploy & post-classification encrypted R2 backup #2 (independently verified)**:
    - `runId`: `20270102T051809Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T051809Z.tar.gz.enc`
    - `encryptedSha256`: `be52a674a18ac04498c8d52c8eae8be0420086797119cb12d27eefd629b540c4`
    - `encryptedSizeBytes`: `578,896`
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.12.0/src`.

## 3. Actual Verification Results
- **Backend (`cd backend/server && npm test`)**: **32/32 PASS (`4.12s`)** — including Test #32 (`v2.12.1 Build 58`: universal fixed-shift sync enforcement, cancel-schedule/shift-strip rejection, legacy classified-without-bounds editability, Jan 2 morning classification idempotency & financial parity, and legacy Dec 27 7-day payment `cycleEnd` fallback).
- **Web Core & Build (`cd web && npm test && npm run build`)**: **34/34 PASS (`327ms`)** + clean `tsc --noEmit && vite build` (`assets/index-D-utv0sY.js`, `assets/index-DHogsPmr.css`).
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **104/104 PASS (`6.83s`)** across 10 suites + **live Swift `SelfHostedSyncEngine` → isolated Fastify/SQLite server test (`v2121LiveSwiftToFastifyOfflineSync`) PASS (`0.059s`)**.
- **Native iOS Simulator Build**: `xcodebuild -scheme ILTimesheet -configuration Debug -destination 'id=31B25133-6242-45AE-944B-602E006E7A70'` — **`** BUILD SUCCEEDED **`**.
- **Live Browser Mobile Web E2E (`agent-browser`, Headless Chromium via CDP — NOT real iOS WebKit / NOT physical Mobile Safari; `390×844`)**: Verified Case C (multi-shift worker `Lê Văn Hai Ca` shown as Completed under `Sáng` with no Afternoon Stop and Active under `Chiều` with Stop targeting Afternoon; Hero Summary `175.000 đ` 100% stable across all shifts; legacy unclassified worker `Phạm Văn Cũ` cleanly isolated behind `Xem (1)` toggle) and Case F (`#121C20` dark `theme-color`, opaque `48px` bottom nav); all 3 mobile screenshots visually inspected.
- **Real iOS 26.3 Simulator Mobile Safari (`iPhone 17 Pro Max`)**: Probed live DOM viewport geometry (`innerHeight = vvHeight = 796`, `env(safe-area-inset-bottom) = 0px`) and captured real Simulator Mobile Safari Light & Dark screenshots (`sim_safari_probe_before.png`, `sim_safari_v2121_light.png`, `sim_safari_v2121_dark.png`). Physical iPhone 16 Pro Max (iOS 27.0) acceptance for both native IPA and real Mobile Safari remains owner-only.

## 4. Remaining Owner-Only Actions
1. Sign and sideload `ILTimesheet-unsigned.ipa` (**`v2.12.1 — Build 58`**, Telegram `#167`) onto iPhone 16 Pro Max (iOS 27.0) and verify:
   - Jan 2, 2027 morning sessions now appear cleanly under `Ca sáng` with `0` unclassified sessions left and unchanged daily/transitional payroll totals.
   - Switching between `Sáng`, `Chiều`, `Tối` keeps the whole-day Hero Summary unchanged while strictly scoping the worker list, filter counts, and Stop buttons to the selected shift.
   - Quick Add (`+`), Day Detail Add/Edit, and Quick Text enforce fixed-shift selection and shift bounds.
2. Hard-refresh `https://il.esma.eu.org` (`assets/index-D-utv0sY.js`) on physical iPhone Mobile Safari to verify the opaque `48px` bottom nav + Light/Dark `theme-color` matching alongside Safari's floating Liquid Glass toolbar chrome.
