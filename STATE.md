# STATE.md — Current Project State

Last updated: 2026-12-27 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M43 — IL Timesheet **v2.8.3 — Build 39** (`D050`: Final Visual Polish — Transparent Attendance Action Surroundings & Unclipped Mobile Web Contextual Menus) — **COMPLETED, VERIFIED ACROSS WEB (17/17) + BACKEND (24/24) + REAL iOS SIMULATOR LIGHT/DARK RENDERS + LIVE MOBILE WEB E2E (`agent-browser`), DEPLOYED LIVE AT `https://il.esma.eu.org`, UNSIGNED ARM64 IPA (`#133`) & SCREENSHOTS (`#134–#136`) DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M43 (v2.8.3 — Build 39)**:
  - **Removed Background Scrim & Button Shadows (`App/ILTimesheet/DesignSystem/DesignSystem.swift`, `web/src/views/AttendanceView.tsx`)**:
    - Removed the 52pt `LinearGradient` scrim and drop shadows behind both `+ Vào ca` and `■ Ra ca (N)` in `DSDockedAttendanceActionBar` and the equivalent gradient + `shadow-md` in Mobile Web `AttendanceView.tsx`.
    - Surrounding area is now 100% visually transparent above the native tab bar while both individual `44pt` capsule buttons remain strictly opaque (zero bleed-through in active or disabled `Ra ca (0)` states), centered, equal-width, preserving safe-area scroll clearance for the final row and `DSTopStatusBarShield`.
  - **Fixed Clipped Mobile Web Contextual Menus (`web/src/views/WorkersView.tsx`)**:
    - Portaled both mobile Worker contextual menus (`Sửa thông tin`, `Xóa nhân công`) and Equipment contextual menus (`Xóa mã máy`) to `document.body` via `createPortal` with viewport-clamped `fixed` positioning (`computeFloatingMenuPos`), flipping cleanly upward above the trigger near the bottom tab bar and clamping within viewport edges while leaving `.il-grouped-card` `overflow: hidden` untouched.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.8.2`, Build `38`): `5e3e85575ccb16cf777ba4cc1604c86b13cc8217` (provenance `1ed376c5205e9c4ee3d187837b2db610ab9f6edf`)
  - **Current delivered release (`v2.8.3`, Build `39`) implementation commit**: `6ab77327444e7ce32240bc02d8b0716b44b8be3c`
- **Telegram Delivery**:
  - **v2.8.3 — Build 39 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 133`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2992513`).
  - **Full-Resolution Verification Screenshots (`sendDocument`)**: **SUCCESS** (`#134` iOS Light top, `#135` iOS Dark scrolled mid-list, `#136` Mobile Web unclipped final-worker portaled menu).
- **Local Xcode 26.3 v2.8.3 (Build 39) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.8.3`** / **`39`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,992,513 bytes` (`2.85 MiB`)
  - SHA-256: `8abde9697942f7fc7ea6684ec7b929cf2e1e61ebaa2dbf3348055610caa444fe`
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.8.3","schemaVersion":3}`.
  - Live Web bundle verified: `assets/index-D-sb6WUh.js`, `assets/index-ENPut6nA.css`.
  - Live post-deploy SQLite integrity & Dec 20–26 payroll parity: `integrity_check = ok`, `foreign_key_check = []`, `1` Site (`Trịnh Xá`), `29` workers, `20` equipment, `144` non-deleted sessions (`0` active), `0` payments, Dec 20–26 cycle `28` workers, `30,665` minutes, **`14,648,000 VND`** gross & net payable (100% identical pre/post deploy).
  - Pre-deploy & post-deploy encrypted R2 backups completed via `il-timesheet-backup.service` (`Result=success`); rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.8.2/`.

## 3. Actual Verification Results
- **Web (`cd web && npm test && npm run build`)**: **17/17 PASS (`0.32s`)** + clean `tsc --noEmit && vite build`.
- **Backend (`cd backend/server && npm test`)**: **24/24 PASS (`3.07s`)**.
- **iOS Simulator (`iPhone 17 Pro Max`, iOS 26.3 — no iOS 27 Simulator runtime installed locally)**:
  - Verified Light & Dark Mode initial and scrolled renders (`0`, `2`, and `40` active workers): zero surrounding gradient scrim, zero shadows, solid opaque individual buttons, intact top `DSTopStatusBarShield`, and reachable final row.
- **Live Mobile Web E2E (`agent-browser`, `390 × 844`)**:
  - Verified computed styles (`backgroundImage: "none"`, `backgroundColor: "rgba(0, 0, 0, 0)"`, `boxShadow: "none"`, opaque button fill, `44px` height).
  - Verified portaled Worker contextual menu (`document.body`) on middle worker (`Đặng Văn Giang`) and final worker near bottom of viewport (`Trịnh Thị Oanh` — flips upward cleanly to `top: 676, bottom: 766` above the `60px` tab bar; clicking `Sửa thông tin` opens `Sửa nhân công` modal) plus Equipment contextual menu on the last tile (`IL16` — `top: 716, bottom: 766`, `left: 20`).
- **Intentionally Skipped (`D023`)**: Unchanged Swift Core unit re-run (0 Core files modified), XCUITest suites, and GitHub Actions hosted runner waits.

## 4. Remaining Owner-Only Actions (iOS 27.0 Physical-Device Acceptance)
1. **Sign and install `ILTimesheet-unsigned.ipa` (`v2.8.3 — Build 39`, Telegram `#133`)** over the existing paired app on **iPhone 16 Pro Max (iOS 27.0)** and refresh `https://il.esma.eu.org`.
2. **Physical iOS 27.0 Check**: Confirm in Light and Dark Mode that `+ Vào ca` and `■ Ra ca (N)` float cleanly with transparent surroundings above iOS 27's native floating tab bar, zero dark band/shadow halo, solid opaque buttons, intact top status-bar shield, and full scroll reachability of the final row.
