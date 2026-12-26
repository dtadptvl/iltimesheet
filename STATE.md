# STATE.md — Current Project State

Last updated: 2026-12-26 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M33 — IL Timesheet **v2.7.0 — Build 29**: Product Polish, Graphite / Industrial Design System & Site Management (`D039`) — **COMPLETED, VISUALLY VERIFIED ON NATIVE IOS SIMULATOR & WEB, VERIFIED ACROSS SWIFT / BACKEND / WEB, DEPLOYED LIVE AT `https://il.esma.eu.org` BEHIND ENCRYPTED R2 BACKUPS, PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M33 (v2.7.0 — Build 29)**:
  - **Authoritative Graphite / Industrial Design System (`DESIGN.md`, `AGENTS.md`, `DesignSystem.swift`, `web/src/index.css`)**:
    - Replaced navy/blue-tinted dark surfaces (`#0B1120`/`#151F32`/`#020617`/`#0F172A`) and heavy card outlines with neutral Graphite surfaces (`#111214` canvas, `#1A1C20` cards, `#24272D` inset wells) and clean Light Mode (`#F4F5F7` canvas, `#FFFFFF` cards).
    - Mathematically verified **66/66** foreground/background contrast combinations pass **WCAG 2.1 AA (`>= 4.5:1`)** across `surface`, `canvas`, `surfaceMuted`, `surfaceElevated`, and tinted fills — including upgraded `inkMuted` (`#59606F` Light / `#98A0AE` Dark).
    - Preserved operational color semantics (green active durations with `1,500/500 ms` Casio blink, amber completed durations & 8h `⚡`, blue wages, coral-tinted red checkout buttons) while quieting structural chrome & camera codes; updated `AGENTS.md` to mandate `DESIGN.md` compliance.
  - **Operational UI Polish (iOS & Web)**:
    - Compact 2-line inactive worker cards (`Name · Year   [Vào ca] [•••]` + conditional `📷 Gần đây: ...`; edit & destructive delete moved into `[•••]` overflow menu with confirmation).
    - Equal-height, balanced-width **`Vào ca`** and **`Sửa hôm nay`** Worker Detail actions (`ViewThatFits` responsive for accessibility Dynamic Type).
    - Equal-sized 3-button floating attendance action bar (`Vào ca`, `Vào loạt`, `Ra loạt (N)`) floating cleanly above the tab bar with horizontal margins, subtle elevation, and zero obstruction over the final worker card.
    - Prominent high-contrast **`Kiểm tra kết nối`** (paired evenly with `Đồng bộ ngay`) performing strictly read-only `/health/ready` (DB readiness) + `/api/v1/auth/me` (or `/api/web/auth/session`) verification with loading state, overlap lock, distinct Vietnamese success/error feedback, and iOS haptics.
    - Prominent high-contrast **`Xuất bảng ký nhận`** in Payroll (paired evenly with `Trả loạt (N)`), preserving read-only PDF & XLSX format choice with loading, success, and error feedback.
  - **Authoritative Site Management (`Quản lý Site`)**:
    - Added dedicated `SiteManagementView` (iOS Settings & Workers > Site) and equivalent Web Site Management: Create, Rename (preserving immutable UUID & all linked records), Select working Site, Worker & Equipment counts, Archive historical Sites (blocking active sessions/custody & last active Site), Restore archived Sites, Read-only archived Site historical attendance/payroll viewer, and Empty-only Delete (never cascade-deleting, checking all historical & soft-deleted references).
    - Safe cross-device current-Site fallback when another device archives or deletes the selected Site; authoritative server enforcement in `backend/server/src/sync.mjs` rejecting stale offline resurrection of deleted Sites or new attendance/worker/equipment creation on archived/deleted Sites.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.6.4`, Build `28`): `18db6ec7bac90ae8419e9a81170e811ec6f09023` (provenance `c099491d545a113726bcc4522989a8405c4c7048`)
  - **Current delivered release (`v2.7.0`, Build `29`) implementation commit**: `a402c7e59e6757d0aef359c7f0105ab85026f73b`
- **Telegram Delivery**:
  - **v2.7.0 — Build 29 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 111`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2691025`).
- **Local Xcode 26.3 v2.7.0 (Build 29) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release minor`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.7.0`** / **`29`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,691,025 bytes` (`2.57 MiB`)
  - SHA-256: `5e04b78c868c5b7a96fab6b6941346607235cb95a0b3e93aa67ae51de9b3b569`
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Pre- and post-deploy SQLite audit: `integrity = ok`, `fkViolations = 0`, `sites = 1` (`Trịnh Xá`), `workers = 24`, `equipment = 22`, `sessions = 142`, `payments = 0`, `latestSeq = 656` (zero data drift).
  - Live URL verified: `GET https://il.esma.eu.org/health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.7.0","schemaVersion":3}`; Web serves `assets/index-Df5v-ANk.js` + `assets/index-D6lQRLpU.css` (`v2.7.0 Web`).
  - Pre-deployment encrypted R2 backup: `runId: 20261226T084232Z`, `r2ObjectKey: hourly/il-timesheet-20261226T084232Z.tar.gz.enc`, `encryptedSha256: 32050d4dd51167b67eddbce925e34ba1873cdcbfae6759e884ec5f66196fdd86` (`152,800 bytes`).
  - Post-deployment encrypted R2 backup: `runId: 20261226T084425Z`, `r2ObjectKey: hourly/il-timesheet-20261226T084425Z.tar.gz.enc`, `encryptedSha256: 40aa857433aa99fdbe8757f8fcb1b7a52a99599622e5fb8702d1ef7d9a0ad038` (`152,800 bytes`).
  - Rollback path: pre-v2.7.0 backend + Web bundle preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.6.4/`.

## 3. Actual Verification Results
- **Swift Core (`swift test --package-path Packages/ILTimesheetCore`)**: **68/68 PASS (`0.773s`)** across 5 suites — including Site lifecycle management (`create`, `rename`, empty-only `delete`, non-empty & soft-deleted ref rejection, active-blocker archival rejection, archive + read-only historical payroll + operational check-in block, `restore`) and read-only connection readiness verification (`healthy`, `networkUnavailable`, `databaseNotReady` 503, `serverError` 500, `authenticationInvalid` 401), plus all Build 25/27/28 safeguards.
- **Backend Integration (`cd backend/server && npm test`)**: **18/18 PASS (`2.35s`)** — including authoritative Site management (`create`, `rename`, duplicate name rejection, empty-only delete, non-empty & soft-deleted worker ref rejection, deleted tombstone resurrection rejection, active-session/custody archive block, archive & stale offline check-in rejection, restore, cross-device sync convergence) and read-only PDF/XLSX payment sheet exports + `/health/ready` & `/api/v1/auth/me` verification.
- **Web Unit Tests & Production Build (`cd web && npm test && npm run build`)**: **11/11 PASS (`0.23s`)** + clean `tsc --noEmit && vite build` (`index-Df5v-ANk.js` `118.08 kB` gzip, `index-D6lQRLpU.css` `8.80 kB` gzip).
- **Visual Verification**: Verified actual native SwiftUI rendering on `iPhone 17 Pro Max` Simulator (Light & Dark Mode across `Chấm công`, `Nhân công`, `Trả lương`, and `Cài đặt`) and responsive Web rendering.
- **Intentionally Skipped (`D023`)**: Full XCUITest suites, Simulator video recordings, and GitHub Actions hosted runner waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.7.0 (Build 29)** (`ILTimesheet-unsigned.ipa`) directly over the existing paired app on **iPhone 16 Pro Max (iOS 27.0)** (preserves pairing credentials and all local/synced data) and confirm:
  1. Neutral Graphite / Industrial Light & Dark appearance on OLED hardware (clean native translucent navigation & tab bars, readable captions/metadata, `1,500/500 ms` blinking green durations & blue estimated wages).
  2. Equal-sized 3-button floating attendance action bar clears the final worker card on scroll; compact 2-line inactive worker cards (`[Vào ca] [•••]`) and equal-height `Vào ca` / `Sửa hôm nay` detail buttons feel natural.
  3. Prominent `Kiểm tra kết nối` in Settings shows live readiness feedback with haptics; `Quản lý Site` lists Sites & counts; prominent `Xuất bảng ký nhận` in Payroll opens PDF/XLSX export via Share Sheet without recording payments.
