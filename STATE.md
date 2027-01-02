# STATE.md — Current Project State

Last updated: 2027-01-02 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M64 — IL Timesheet **v2.11.11 — Build 56: Native Navigation Refinement & Mobile Web Viewport Stability** (`D071`) — **COMPLETED, VERIFIED ACROSS WEB (`32/32` + CLEAN `tsc --noEmit && vite build` + LIVE MOBILE CHROMIUM `390×844` / KEYBOARD `390×480` / DESKTOP `1280×900` E2E WITH 5 INSPECTED SCREENSHOTS), BACKEND (`30/30`), SWIFT CORE (`V290WorkflowAndReliabilityTests` `5/5`), AND DEBUG iOS SIMULATOR BUILD/LAUNCH, DEPLOYED LIVE AT `https://il.esma.eu.org` (`v2.11.11`, `schemaVersion: 4`) WITH SQLITE INTEGRITY & INTACT DEC 20–26 PAYROLL BASELINE AND TWO INDEPENDENTLY VERIFIED PRE/POST ENCRYPTED R2 BACKUPS, AND DELIVERED AS UNSIGNED ARM64 IPA VIA TELEGRAM (`#165`)**.
- **Completed & Verified in M64 (v2.11.11 — Build 56)**:
  - **Native iOS Option A Navigation (`App/ILTimesheet/Views/AttendanceSheets.swift`)**:
    - Restored `Hủy` (leading) and `Xong` / `Xong (N)` (trailing) in `BulkShiftCheckInSheet` top toolbar, replaced the visible central `Vào ca` title with a tappable Marine Teal capsule `[+ Thêm người mới]` button (`ToolbarItem(placement: .principal)`, `accessibilityIdentifier("bulk-checkin-add-worker-btn")`), removed `bulkBottomActionFooter` / `.safeAreaInset(edge: .bottom)` completely (zero bottom footer, zero duplicate controls), kept semantic `"Vào ca"` navigation title, full-width search, and unchanged native `Ra ca`.
  - **Contextual `Thêm <name>` Search Restoration on Both Platforms (`AttendanceSheets.swift`, `AttendanceModals.tsx`)**:
    - Restored `Không tìm thấy "<name>"` + contextual `[+ Thêm <name>]` button (graceful multi-line wrapping for long names, zero horizontal overflow) strictly when worker search genuinely returns zero matches at the selected Site.
    - Prefills `<name>` into integrated registration without overwriting an unfinished registration draft and preserves active selections, equipment, times, and durable drafts.
    - When a matching worker already exists as active, future-start, or scheduled-checkout, both platforms render the worker's existing status card (`Đang làm từ ... · hẹn ra ...` / `Đang có ca`) and omit `[+ Thêm <name>]`.
  - **P1 — Full-Screen Mobile Web Operational Modals & Keyboard Viewport Stability (`web/src/components/Modal.tsx`, `web/src/index.css`, `AttendanceModals.tsx`, `SmartEquipmentPickerModal.tsx`)**:
    - Fixed Build 55 Mobile Web panel shrinking and downward displacement under keyboard opening / empty search by introducing `mobileFullScreen` (`<640px`: `h-full w-full rounded-none border-0`, anchored to `window.visualViewport` `offsetTop` + `height` on both `resize` and `scroll`, ref-counted `scrollY`-preserving body scroll lock) for `Vào ca`, `Ra ca`, `Chi tiết chấm công`, and `Chọn máy`, while keeping desktop centered modals (`>=640px`) and compact confirmation dialogs intact.
  - **Compact Web Modal Headers (`Modal.tsx`, `AttendanceModals.tsx`, `SmartEquipmentPickerModal.tsx`)**:
    - Added `compactHeader` and removed redundant subtitles from `Vào ca` (`Vào ca | ×`), `Ra ca` (`Hủy | Ra ca | Xong (N)`), `Chi tiết chấm công`, and `Chọn máy`, while retaining Build 55's Web footer `[+ Thêm người mới] | [Hủy] [Xong (N)]`, full-width search, `>= 16px` mobile inputs without disabling pinch zoom, and Build 55 equipment availability/custody protections.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Implementation commit (`v2.11.11 — Build 56`): `26760d55798a6ad292e4675c4b19e3e0dddac87d` (see `git log` on `main` for pushed commit SHAs).
  - Delivered unsigned ARM64 IPA (`Telegram #165`):
    - File: `ILTimesheet-unsigned.ipa` (`CFBundleShortVersionString = 2.11.11`, `CFBundleVersion = 56`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `ILServerBaseURL = https://il.esma.eu.org`, `MinimumOSVersion = 17.0`).
    - Size: `3,831,206` bytes (`3.7M`).
    - SHA-256: `4485fce6a54639dc6fbd668df9707f863167402652ecdd70cb3d6e2a18b32076`.
    - Binary verification: non-fat `Mach-O 64-bit executable arm64`, `code object is not signed at all`.
- **Production Audit, Deployment, Independent Pre/Post R2 Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.11.11","schemaVersion":4}` (`minipc-il-timesheet` healthy).
  - Live Web bundle verified: `assets/index-BrZHmZM4.js` (`assets/index-DasKqM0Q.css`); unauthenticated `/api/v1/auth/me` and `/api/web/sync/pull` return `401`; `/api/web/auth/session` returns `{"authenticated":false}`.
  - Production SQLite read-only audits (`integrity_check = ok`, `foreign_key_check = 0`, `schemaVersion = 4`, `0` orphan open assignments):
    - Pre-deploy (`09:26 VN`) & post-deploy (`09:33 VN`): `1` Site, `68` active workers, `46` active equipment, `542` sessions (`37` active, `7` scheduled), `37` open assignments, `21` non-voided payments, `latestSeq = 2418`.
  - Read-only Dec 20–26 payroll baseline verified via production `payroll.mjs`: `Gross = 13,919,000 VND`, `Paid = 12,915,000 VND`, `Remaining = 1,004,000 VND` (untouched).
  - **Pre-deploy encrypted R2 backup (independently verified)**:
    - `runId`: `20270102T023103Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T023103Z.tar.gz.enc`
    - `encryptedSha256`: `97bf8ee549b5cdb30a67ad5aaafaf01e70602fac74110ac8521c7f152cf8b83c`
    - `encryptedSizeBytes`: `552,512`
  - **Post-deploy encrypted R2 backup (independently verified)**:
    - `runId`: `20270102T023256Z`
    - `r2ObjectKey`: `hourly/il-timesheet-20270102T023256Z.tar.gz.enc`
    - `encryptedSha256`: `58b9df5f61620a58a255da6e5030e03a2112f1d59c323fb986a975e93b4e4f25`
    - `encryptedSizeBytes`: `552,512`
  - Rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.11.10/src`.

## 3. Actual Verification Results
- **Web Unit Tests & Build (`cd web && npm test && npm run build`)**: **32/32 PASS (`447ms`)** + clean `tsc --noEmit && vite build` (`assets/index-BrZHmZM4.js`, `assets/index-DasKqM0Q.css`).
- **Backend (`cd backend/server && npm test`)**: **30/30 PASS (`5.17s`)**.
- **Swift Core (`cd Packages/ILTimesheetCore && swift test --filter V290WorkflowAndReliabilityTests`)**: **5/5 PASS**.
- **Live Browser Mobile & Desktop Web E2E (`agent-browser`, Headless Chromium via CDP — NOT real iOS WebKit / NOT physical Mobile Safari; `390×844`, `390×480` simulated keyboard viewport, `1280×900` desktop)**: **ALL PASS (`13s`)** — verified full-screen `Vào ca` (`top: 0, height: 844`), compact header (`height: 57`, `hasSubtitle: false`), full-screen `Chọn máy`, `390×480` keyboard-open empty search filling 100% of visible viewport with contextual `[+ Thêm Dương Tuấn Anh]` above pinned footer and zero background exposure, full `844px` height preserved on keyboard dismissal even with empty search results, long-name wrapping without horizontal overflow, contextual prefill preserving selections and protecting unfinished registration drafts, active/scheduled worker search displaying status card (`Đang có ca`) with zero duplicate add button, full-screen `Ra ca` compact top bar (`Hủy`/`Xong`), desktop centered modal (`width: 512`), and visual inspection of all 5 captured screenshots (`v21111_mobile_390_fullscreen_vaoca.png`, `v21111_mobile_390x480_keyboard_contextual_add.png`, `v21111_mobile_390_dismissed_full_height.png`, `v21111_mobile_390_active_worker_search.png`, `v21111_mobile_390_fullscreen_raca.png`).
- **Native Verification & Environment Disclosures (D023)**: Verified Swift Core (`5/5` targeted `V290WorkflowAndReliabilityTests`), Debug iOS Simulator (`iPhone 17 Pro Max`) build/install/launch (`sim_native_main.png`), Release ARM64 compilation, and unsigned IPA integrity (`v2.11.11 — Build 56`). Interactive tapping inside Simulator `BulkShiftCheckInSheet` was blocked in headless `agent-desktop` mode by an overlapping macOS window (no headed window focus override was used); XCUITest was skipped per D023. Browser automation ran in Headless Chromium mobile viewport emulation, not real WebKit or physical Mobile Safari. Physical-device acceptance on iPhone 16 Pro Max (iOS 27.0) for native Option A `Vào ca` navigation and real Mobile Safari keyboard behavior remain owner-only.

## 4. Remaining Owner-Only Actions
1. Sign and sideload `ILTimesheet-unsigned.ipa` (**`v2.11.11 — Build 56`**, Telegram `#165`) onto iPhone 16 Pro Max (iOS 27.0) and verify:
   - Native `Vào ca` top navigation bar shows `Hủy` (left), tappable `[+ Thêm người mới]` (center replacing `Vào ca` title), and `Xong` / `Xong (N)` (right) with no bottom footer and no duplicate controls.
   - Searching an unmatched worker name shows `Không tìm thấy "<tên>"` + `[+ Thêm <tên>]` (prefilling `<tên>` without overwriting unfinished drafts), while searching an already-active/scheduled worker displays their status card with no duplicate add button.
   - Native `Ra ca` top-bar layout and Build 55 equipment availability fixes remain intact.
2. Hard-refresh `https://il.esma.eu.org` (`assets/index-BrZHmZM4.js`) on physical iPhone Mobile Safari to verify:
   - `Vào ca`, `Ra ca`, `Chi tiết chấm công`, and `Chọn máy` open full-screen with compact 1-row headers, zero shrinking/displacement when the iOS keyboard opens or search becomes empty, full-height restoration when the keyboard closes, and contextual `[+ Thêm <tên>]` working cleanly alongside the `[+ Thêm người mới] | [Hủy] [Xong (N)]` Web footer.
