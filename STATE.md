# STATE.md — Current Project State

Last updated: 2026-12-26 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M27 — IL Timesheet **v2.5.2 — Build 23**: Duration Readability & Animation Fix (`D033`, Frontend-Only) — **COMPLETED, VISUALLY VERIFIED ON IOS SIMULATOR & WEB, DEPLOYED LIVE AT `https://il.esma.eu.org`, PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M27 (v2.5.2 — Build 23, Frontend-Only)**:
  - **Bright Amber/Gold Completed Duration Accent (iOS & Web)**:
    - Added semantic `DSColor.durationAccent = adaptive(light: 0xC26A00, dark: 0xFBBF24)` in [DesignSystem.swift](App/ILTimesheet/DesignSystem/DesignSystem.swift) and matching `text-[#C26A00] dark:text-amber-400` in [AttendanceView.tsx](web/src/views/AttendanceView.tsx) so static completed durations (`7h–11h • 4h`) stand out clearly in both Light and Dark Mode while preserving primary time-range text, blue camera codes, and blue wages with zero height increase.
  - **iOS Ongoing Duration Animation Root Cause & Fix**:
    - **Confirmed root cause**: `contentSection(snapshot:liveNow:)` in [AttendanceTabView.swift](App/ILTimesheet/Views/AttendanceTabView.swift) applied `.transaction { $0.animation = nil }` across the card list subtree, intercepting and stripping `Transaction.animation` from `PulsingLiveDurationText`'s `withAnimation(.repeatForever)` so ongoing durations stayed static on physical iPhone.
    - **Fix**: Replaced `.transaction { $0.animation = nil }` with `.animation(nil, value: snapshot.listIdentity)` (preserving instant date/filter/Site transitions without suppressing descendant animations) and reimplemented `PulsingLiveDurationText` using a leaf `TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: false))` driving a smooth synchronized cosine opacity wave (`0.45 ↔ 1.0`, `2.2s` period, bypassed with plain static `Text` when `@Environment(\.accessibilityReduceMotion)` is enabled, zero layout shift, zero DB/API calls, stopping immediately on checkout).
  - **Pulsing Cumulative Ongoing Total (iOS & Web)**:
    - Updated `totalsLine` in [AttendanceTabView.swift](App/ILTimesheet/Views/AttendanceTabView.swift) and desktop/mobile totals in [AttendanceView.tsx](web/src/views/AttendanceView.tsx) + [index.css](web/src/index.css) so active workers display `Tổng` (static) + pulsing green cumulative duration (e.g. `Tổng 6h15p`, plus amber `⚡` at `>= 8h` and official completed wage if `> 0`), returning to static presentation once all sessions complete without modifying official payroll.
  - **Zero Backend / Schema / Sync / Payroll Changes**: Backend `src/` on MiniPC remained completely untouched (Docker build layer `COPY src ./src` cached); only the Web frontend bundle (`backend/server/public/`) was rebuilt and deployed.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.5.1`, Build `22`): `d2a60a996de62fba82e67716ce7faef5e74487f9`
  - **Current delivered release (`v2.5.2`, Build `23`) implementation commit**: `e075a12e97a7750b3f7dc67227139df1464f6bda`
- **Local Xcode 26.3 v2.5.2 (Build 23) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.5.2`** / **`23`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,354,565 bytes` (`2.25 MiB`)
  - SHA-256: `9dfc9351ab09fec74d15f11aaeb9912fe4faa958ca84949eefc7449629d4fa5b`
- **Telegram Delivery**:
  - **v2.5.2 — Build 23 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 105`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2354565`).
- **Production Deployment & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL: `https://il.esma.eu.org` (`index-GQShu6tW.js` / `v2.5.2 Web`, `index-Dp0d6_1g.css`; backend `GET /health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.5.1","schemaVersion":3}`).
  - Rollback path: pre-v2.5.2 Web bundle preserved on MiniPC at `/home/home/il-timesheet-rollback-web-v2.5.1/` (alongside pre-v2.5.1 full backend copy at `/home/home/il-timesheet-rollback-v2.5.0/` and hourly encrypted Cloudflare R2 backups).
- **Passcode Rotation Procedure (No Rebuild Required)**:
  - Run on MiniPC: `printf '%s' '<new_passcode>' | docker exec -i minipc-il-timesheet node src/cli.mjs hash-passcode > /srv/minipc/il-timesheet/secrets/web_passcode.hash && chmod 600 /srv/minipc/il-timesheet/secrets/web_passcode.hash`.

## 3. Actual Verification Results
- **iOS Simulator Live Multi-Frame Visual & Pixel-Delta Verification (`iPhone 17 Pro Max`, synthetic active/completed workers)**:
  - **Light Mode (6 frames spaced `0.36s` across `2.2s` pulse cycle)**: `animatedBands = 5` (`35p`, `4h35p`, `1h20p`, `8h20p`, `1h50p`), `maxChannelDelta = 114` (`112–114` across all 5 active duration & cumulative total bands); **0 changed pixels** on completed amber/gold durations (`4h`, `7h`), start times, `Tổng`, `⚡`, camera codes, or wages.
  - **Dark Mode (6 frames spaced `0.36s`)**: `animatedBands = 5` (identical 5 pixel bands), `maxChannelDelta = 94` (`92–94`); **0 changed pixels** on static elements; bright gold `#FBBF24` completed durations clearly legible.
  - **Reduce Motion Enabled (4 frames spaced `0.45s`)**: `totalChangedPixels = 0`, `maxChannelDelta = 0`, `animatedBands = 0` (100% static).
  - **Zero DB / API side effects**: `il_timesheet_db.json` `mtime` verified unchanged across Light & Dark pulse captures.
- **Web Core Tests, Production Bundle & Live HTTPS Verification (`cd web && npm test && npm run build`)**:
  - **5/5 PASS** (`0.185s`) + clean `tsc --noEmit && vite build` (`index-GQShu6tW.js` `106.27 kB` gzip, `index-Dp0d6_1g.css` `8.05 kB` gzip).
  - Built bundle audit confirmed `il-live-pulse` (`2.2s`), `prefers-reduced-motion` static fallback, `#c26a00` / `amber-400` completed durations (`2` desktop+mobile occurrences), `animate-live-pulse` (`4` desktop+mobile session+total occurrences), and `v2.5.2 Web` served live at `https://il.esma.eu.org/`.
- **Intentionally Skipped (`D023`)**: Full XCUITest suites and unrelated backend/sync/payroll test runs (frontend-only release).

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.5.2 (Build 23)** (`ILTimesheet-unsigned.ipa`) directly over the existing paired app on **iPhone 16 Pro Max (iOS 27.0)** (no reinstall/re-pair required) and confirm:
  1. Completed session durations (`7h–11h • 4h`) render in bright static amber/gold in both Light and Dark Mode.
  2. Active session durations (`13h • 2h15p`) and active cumulative totals (`Tổng 6h15p`) pulse smoothly in sync in green while start times, `Tổng`, `⚡`, camera codes, and wages stay static, stopping immediately after checkout.
  3. Matching appearance on desktop & mobile Web at `https://il.esma.eu.org`.
