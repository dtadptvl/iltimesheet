# STATE.md — Current Project State

Last updated: 2026-12-27 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M40 — IL Timesheet **v2.8.0 — Build 36** (`D047`: Application-Wide Native Design Overhaul Across iOS & Responsive Web) — **COMPLETED, VERIFIED ACROSS SWIFT CORE (87/87) + BACKEND (24/24) + WEB (16/16) + REAL iOS SIMULATOR & DESKTOP/MOBILE WEB VISUAL AUDITS + LIVE PRODUCTION PARITY, DEPLOYED LIVE AT `https://il.esma.eu.org`, UNSIGNED ARM64 IPA & REPRESENTATIVE REAL FULL-RESOLUTION LIGHT/DARK SCREENSHOTS DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M40 (v2.8.0 — Build 36)**:
  - **Approved Native Design System Rollout (Superseding Graphite/Industrial & Architectural Ledger)**:
    - Implemented the owner-approved reference-driven visual system (Things 3, Timery, Apple Health, Linear, Copilot Money) across **both** native iOS SwiftUI (`App/ILTimesheet/DesignSystem/DesignSystem.swift`, `MainTabView.swift`, `AttendanceTabView.swift`, `PayrollTabView.swift`, `WorkersTabView.swift`, `ReportsTabView.swift`) and responsive Web (`web/src/index.css`, `App.tsx`, `AttendanceView.tsx`, `PayrollView.tsx`, `WorkersView.tsx`, `ReportsView.tsx`, `LoginScreen.tsx`).
    - Unified Light (`#F2F3F6` canvas / `#FFFFFF` cards / `#13161D` ink) and OLED Dark (`#0B0D11` canvas / `#171A22` cards / `#F1F3F8` ink) palettes verified against WCAG 2.1 AA (`>= 4.7:1` Light, `>= 5.0:1` Dark).
    - Delivered Apple-Health SF Pro Rounded (`29pt` Bold / `1.875rem` Bold `tabular-nums`) hero summary cards with real-data proportion bars, Timery active worker cards (`3.5pt` emerald leading bar, circular coral-soft Stop button, quiet inline `📷 IL04`, balanced `Tổng` / `~wage` footer), Things 3 grouped containers (`DSGroupedCard` / `.il-grouped-card`) with inset hairlines, translucent floating glass action dock (`+ Vào ca` / `Ra ca (N)`), prominent monochrome `Xuất bảng ký nhận` & `Kiểm tra kết nối`, and 100% preserved Casio LCD `1,500/500 ms` binary blinking with Reduce Motion support.
    - Updated `DESIGN.md`, `AGENTS.md`, `DECISION.md` (`D047`), and `PLAN.md` (`M40`).
  - **Zero Business-Rule or Persistence Drift**:
    - Preserved 100% of Build 33/34/35 domain rules, `DurableSnapshotCoordinator`, universal `1,000 VND` rounding, checkout windows (`:00–:25→:00`, `:26–:55→:30`, `:56–:59→next :00`), `Vừa thêm`, 5-minute default pickers (`Phút lẻ`), D043 Web grouped retry, Site isolation, and existing PDF/XLSX Cash Payment Sheet document structure.
    - Bumped server health version to `2.8.0` (`schemaVersion: 3`, zero DB schema migrations).

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.7.6`, Build `35`): `865a77ca78dbe5769b9c580afb22c68450d3b168` (provenance `4aa6605dcd4e2b6cc938bd523f3678b6167f1d06`)
  - **Current delivered release (`v2.8.0`, Build `36`) implementation commit**: `3f76f23a92dc8fd5c47e3592a720221cb33ac912`
- **Telegram Delivery**:
  - **v2.8.0 — Build 36 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 120`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2953205`).
  - **Real Full-Resolution App Screenshots (`sendDocument`)**: Delivered uncompressed PNGs from actual running iOS Simulator (`ios_v280_attendance_light.png` `#121`, `ios_v280_attendance_dark.png` `#122`, `ios_v280_payroll_light.png` `#123`) and Web app (`web_v280_desktop_attendance_light.png` `#124`, `web_v280_desktop_attendance_dark.png` `#125`).
- **Local Xcode 26.3 v2.8.0 (Build 36) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release minor`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.8.0`** / **`36`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,953,205 bytes` (`2.82 MiB`)
  - SHA-256: `0031a89bbc7ff9abb2c33a8d18d4f3d460a6cafa347fb2f06af400d49c550778`
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.8.0","schemaVersion":3}`.
  - Live Web bundle verified: `assets/index-gWjPNuwP.js`, `assets/index-BH73eBEr.css`.
  - Live post-deploy SQLite integrity & Dec 20–26 payroll parity: `integrity_check = ok`, `foreign_key_check = []`, `1` Site (`Trịnh Xá`), `29` workers, `20` equipment, `144` non-deleted sessions (`0` active), `0` payments, both payroll rules `1000 VND`, Dec 20–26 cycle `28` workers, `30,665` minutes, **`14,648,000 VND`** gross & net payable (100% unchanged from pre-deploy baseline).
  - Pre-deploy & post-deploy encrypted R2 backups completed via `il-timesheet-backup.service`; rollback snapshot preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.7.6/`.

## 3. Actual Verification Results
- **Swift Core (`swift test` full suite)**: **87/87 PASS in 8 suites (`5.70s`)** including 220w/200eq/4,025s performance benchmark (`4.36 ms` daily summary, `41.50 ms` weekly payroll batch, `5.29 ms` equipment availability, `9.61 ms` Vietnamese search).
- **Backend (`cd backend/server && npm test`)**: **24/24 PASS (`2.90s`)**.
- **Web (`cd web && npm test && npm run build`)**: **16/16 PASS (`0.23s`)** + clean `tsc --noEmit && vite build`.
- **Real Rendered Visual & Interactive Audits**:
  - **iOS Simulator (`iPhone 17 Pro Max`, iOS 26.2, `1320 × 2868`)**: Captured & inspected real Light & Dark screenshots of `Chấm công`, `Bảng lương`, `Nhân công`, and `Báo cáo`; refined `DSBanner` to a clean surface card with `3.5pt` leading accent bar and unified `ReportsTabView` stepper circles.
  - **Web (`agent-browser`, Desktop `1440 × 900` & Mobile `390 × 844`, Light & Dark)**: Captured & inspected real Login, Attendance, Payroll, and `Vào ca` modal screenshots; verified PDF & XLSX Cash Payment Sheet export endpoints (`HTTP 200, 200`); caught & fixed `390px` mobile header title truncation (`Chấm cô...` → crisp full `Chấm công`) and moved mobile Light/Dark switch into Settings modal.
- **Intentionally Skipped (`D023`)**: XCUITest suites and GitHub Actions hosted runner waits.

## 4. Remaining Owner-Only Actions
1. **Install IL Timesheet `v2.8.0` (Build `36`)** (`ILTimesheet-unsigned.ipa`) on **iPhone 16 Pro Max (iOS 27.0)** over the existing paired app (preserving pairing credentials and local data) and refresh `https://il.esma.eu.org` on Desktop/Mobile browsers.
