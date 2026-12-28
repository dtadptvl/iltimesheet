# STATE.md — Current Project State

Last updated: 2026-12-28 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M44 — IL Timesheet **v2.9.0 — Build 40** (`D051`: Workflow Reliability, Smart Registration & Hallmark Console Design Overhaul) — **COMPLETED, VERIFIED ACROSS SWIFT CORE (92/92) + BACKEND (25/25) + WEB (18/18) + HALLMARK SLOPLINT (0 FAIL / 0 REFLEX) + LIVE 10-STEP INTERACTIVE WEB E2E (`agent-browser`) + REAL iOS SIMULATOR LIGHT/DARK RENDERS & 4.5s COLON-BLINKING MP4 RECORDING, DEPLOYED LIVE AT `https://il.esma.eu.org`, UNSIGNED ARM64 IPA (`#137`), COLON-BLINKING VIDEO (`#138`) & SCREENSHOTS (`#139–#142`) DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M44 (v2.9.0 — Build 40)**:
  - **P1 — Authoritative No-Overnight-Work Rollover & Stale Equipment Lock Elimination**:
    - Backend (`backend/server/src/sync.mjs`, `app.mjs`): Added transactional idempotent `reconcileStalePreviousDayActiveSessions` running on startup, sync pull, and sync push (converting `work_date < todayVN` `.active` sessions to `.incomplete` with `endMinute = null`, zero fabricated hours/wages, releasing open & orphaned custody with `releaseReason: "auto_day_rollover"` / `"auto_orphan_release"`, and rejecting stale offline pushes trying to resurrect previous-day active sessions or re-lock equipment while protecting genuine same-day active locks).
    - Swift Core & iOS (`DomainModels.swift`, `ShiftEngine.swift`, `AttendanceService.swift`, `AppStore.swift`): Removed legacy overnight evening-shift grace, added `EquipmentAssignment.releaseReason`, added `reconcileStalePreviousDaySessions` triggered durably on launch, foreground, 30s day-rollover monitor, sync, and check-in/picker entry, and filtered stale previous-day locks out of live availability.
    - Web (`types.ts`, `operations.ts`, `App.tsx`): Filtered live active session & custody lookups to `workDate >= todayVN`, blocked past-date `.active` writes, and added visibility/focus/day-rollover auto-refresh.
  - **P1 — Durable Check-In Drafts (`Vào ca`)**:
    - Continuous per-Site local durable persistence (`CheckInDraftStore.swift` atomic protected files on iOS; `web/src/core/checkInDraft.ts` `localStorage` on Web) covering selected workers, equipment assignments, shared/custom times, nested new-worker & custom-equipment inputs, and unresolved submissions preserving original `operationId`s across crash/force-kill/reload/restart.
    - 3-way accidental-exit confirmation (`Tiếp tục nhập`, `Lưu nháp và thoát`, `Xóa bản nháp`, hiding discard when unresolved submissions exist), prominent Draft Recovery Banner on `Chấm công`, resume revalidation without losing selections or creating stale active sessions, and retention of newly created directory workers/equipment on cancel.
  - **Smart Equipment Search, Dynamic Site-Prefix Creation & Direct Assignment**:
    - Removed standalone `Thêm nhanh mã máy mới` bar from top of `Vào ca`. Replaced each worker's assignment control with the unified Smart Equipment Picker (`EquipmentSuggestionEngine.swift` / `DSEquipmentQuickPickerSheet` on iOS; `equipmentSuggestions.ts` / `SmartEquipmentPickerModal.tsx` on Web) dynamically deriving prefixes from the selected Site's existing codes (zero hardcoded `IL`/`EX`), showing all 5 equipment states (selected, available, in-draft by other, occupied today with holder + transfer, archived restorable), never duplicating occupied/deleted codes, and always offering `Thêm mã máy tuỳ chỉnh` with 1-tap create-and-assign.
  - **Integrated New-Worker Registration Inside `Vào ca`**:
    - `Thêm người` inside `Vào ca` (`CheckInNewWorkerSheet` on iOS; `AttendanceModals.tsx` on Web) includes `Họ và tên` (auto-prefilled from unmatched search query), `Năm sinh / CCCD`, notes, smart equipment selection/creation, shared/custom start & end times (`Đang làm` supported), plus `Lưu & thêm tiếp` + `Lưu`, while keeping ordinary Worker Directory creation free of attendance fields.
  - **Uniform `H:MM` Duration Formatting & `1,000 ms ON / 500 ms OFF` Colon-Only Blinking**:
    - Added `formatDurationHMM` / `formatDurationHMMParts` across iOS & Web UI (`4:00`, `4:15`, `0:35`, `8:05`, `182:35`) while keeping stored minutes, payroll math, quick-text syntax/parser, and accepted PDF/XLSX cash payment sheets (`formatLiveElapsed`) completely untouched.
    - Replaced full-value blinking with phase-locked **colon-only** Casio LCD blinking (`1,000 ms ON / 500 ms OFF`, `1,500 ms` cycle, zero layout shift, Reduce Motion static) while hours digits, minute digits, completed durations, and live estimated `~wage` stay continuously visible.
  - **Hallmark Unrestricted Application-Wide UI/UX Overhaul (Console — `paper` Light + `graphite` Dark)**:
    - Dealt & selected Hallmark v2.0.0 **Console** (`console`, deal 2/3, dual colourway `paper` Light + `graphite` Dark), drove `sloplint` from `38 FAIL, 3 REFLEX` down to **`0 FAIL, 0 REFLEX`** (`kept: links 2/2, handlers 212/212, test hooks 36/36`), logged in `.hallmark/log.json`, ported flat hairline panels + warm amber `DSColor.primary` / `DSColor.primaryInk` + cool instrument blue readings + zero card shadows across Web & native iOS, and updated `DESIGN.md` and `AGENTS.md`.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.8.3`, Build `39`): `6ab77327444e7ce32240bc02d8b716b44b8be3c` (provenance `e1cd79164001c58b33eab7ad27ccb1809fcdd586`)
  - **Current delivered release (`v2.9.0`, Build `40`) implementation commit**: `192ce1a9f0ed777d974319e3eef41a602b043bd5`
- **Telegram Delivery**:
  - **v2.9.0 — Build 40 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 137`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 3194938`).
  - **Colon-Only Blinking Recording (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 138`, `file_name: after_ios_v290_colon_blink.mp4`, `file_size: 253191`).
  - **Full-Resolution Verification Screenshots (`sendDocument`)**: **SUCCESS** (`#139` iOS Paper Light, `#140` iOS Graphite Dark, `#141` Web Paper Light + Draft Recovery Banner, `#142` Smart Equipment Picker).
- **Local Xcode 26.3 v2.9.0 (Build 40) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release minor`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.9.0`** / **`40`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `3,194,938 bytes` (`3.05 MiB`)
  - SHA-256: `2d71cbd84b2dc45e075ef6c2db7a3189e1d58b7d7e2cb81974325c76b960a6dd`
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.9.0","schemaVersion":3}`.
  - Live Web bundle verified: `assets/index-C7Xv9mhI.css`, `assets/index-CMslk9g3.js`.
  - Live production audit note: At 09:05 VN, 12 evening sessions from `2026-12-27` (`IL90, IL11, IL176, IL98, IL99, IL140, IL12, IL71, IL73, IL51, IL75, IL128`) were active; by pre-deploy re-audit at 09:58 VN, the owner had already manually checked out all 12 sessions (`2026-12-27`: 52 completed sessions / 10,785 mins; 0 active; 0 open locks). Post-deploy DB verified identical to the minute: `integrity_check = ok`, `foreign_key_check = []`, completed minutes (`2026-12-23`: 1,485m, `2026-12-24`: 8,115m, `2026-12-25`: 10,110m, `2026-12-26`: 9,495m, `2026-12-27`: 10,785m), `20` active payments totaling `12,562,000 VND`, `28/28` equipment free, and permanent v2.9.0 rollover protection now active on server.
  - Pre-deploy R2 backup: `hourly/il-timesheet-20261228T025805Z.tar.gz.enc` (`sha256=cefa70fb...`, `238,048` bytes).
  - Post-deploy R2 backup: `hourly/il-timesheet-20261228T030304Z.tar.gz.enc` (`sha256=a4b509f6...`, `238,048` bytes).
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.8.3/src`.

## 3. Actual Verification Results
- **Swift Core (`cd Packages/ILTimesheetCore && swift test`)**: **92/92 PASS** (88 existing Swift Testing + 4 new `V290WorkflowAndReliabilityTests` XCTest suites covering rollover/IL98, dynamic Site prefixes, durable drafts + revalidation + 25-write latency benchmark, and `H:MM` formatting).
- **Backend (`cd backend/server && npm test`)**: **25/25 PASS (`3.69s`)** including v2.9.0 startup/pull/push auto-rollover, `releaseReason`, stale offline push rejection, and same-day custody enforcement.
- **Web (`cd web && npm run build && npm test`)**: **18/18 PASS (`0.27s`)** + clean `tsc --noEmit && vite build`.
- **Hallmark `sloplint`**: **`0 FAIL, 0 REFLEX`** (down from `38 FAIL, 3 REFLEX`; kept `2/2` links, `212/212` handlers, `36/36` test hooks).
- **Live Interactive Web E2E (`agent-browser`, Desktop `1280×860` & Mobile `390×844`)**: Verified all 10 interactive workflows (occupied `IL36` + dynamic `Thêm EX36` creation & assignment, `EX36` draft conflict, custom `IL55` creation & assignment, unmatched-search `Tuấn Anh` prefill + `Lưu & thêm tiếp`, 3-way cancel confirmation, `Lưu nháp và thoát`, full browser reload draft survival & prominent Draft Recovery Banner, full restoration, and 3-worker check-in completion clearing the draft).
- **iOS Simulator (`iPhone 17 Pro Max`, iOS 26.3 — no iOS 27.0 Simulator runtime installed locally)**:
  - Verified full-resolution Hallmark Console Paper Light (`#F4F3EE` pixel-verified) & Graphite Dark renders.
  - Verified 4.5s MP4 recording (`after_ios_v290_colon_blink.mp4`) sampled at 2 FPS (`0.0s` ON, `0.5s` OFF, `1.0s` ON, `1.5s` ON, `2.0s` OFF, `2.5s` ON, `3.0s` ON): exact `1,000 ms ON / 500 ms OFF` colon-only blinking across all active cards in lockstep while digits, `~wage`, and completed `H:MM` durations stay static with zero layout shift.

## 4. Remaining Owner-Only Actions (iOS 27.0 Physical-Device Acceptance)
1. **Sign and install `ILTimesheet-unsigned.ipa` (`v2.9.0 — Build 40`, Telegram `#137`)** over the existing paired app on **iPhone 16 Pro Max (iOS 27.0)** and refresh `https://il.esma.eu.org`.
2. **Physical iOS 27.0 Check**: Confirm Hallmark Console Paper Light & Graphite Dark appearance, `H:MM` durations with `1,000/500 ms` colon-only blinking and static `~wage`, Smart Equipment Picker inside `Vào ca`, integrated `Thêm người` (`Lưu & thêm tiếp`), and durable draft survival across force-kill/relaunch on iOS 27.0.
