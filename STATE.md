# STATE.md — Current Project State

Last updated: 2026-12-26 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M31 — IL Timesheet **v2.6.3 — Build 27**: Gentler Blinking, Consistent Totals & Future Start Override (`D037`) — **COMPLETED, VERIFIED ACROSS SWIFT / LIVE SWIFT↔FASTIFY E2E / BACKEND / WEB / INTERACTIVE BROWSER / SIMULATOR (LIGHT & DARK), DEPLOYED LIVE AT `https://il.esma.eu.org` BEHIND ENCRYPTED R2 BACKUPS, PACKAGED LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M31 (v2.6.3 — Build 27)**:
  - **Gentler Casio-Style Binary Blinking (`1,500 ms` ON / `500 ms` OFF = `2,000 ms` cycle)**:
    - Updated `CasioBlinkText` ([AttendanceTabView.swift](App/ILTimesheet/Views/AttendanceTabView.swift)) to use a lightweight 2 Hz shared-epoch 4-step cycle (`phase < 3` visible / `phase == 3` invisible) with instant transitions, zero layout shift, and `accessibilityReduceMotion` static fallback.
    - Updated `.animate-casio-blink` ([index.css](web/src/index.css): `0%–74.999%` ON / `75%–100%` OFF, `2s steps(1, end) infinite`) and `CasioBlinkSpan` ([AttendanceView.tsx](web/src/views/AttendanceView.tsx): `anim.startTime = 0` Web Animations timeline sync) so all active durations and estimated wages — including dynamically added cards — stay phase-locked with `prefers-reduced-motion: reduce` support.
  - **Consistent Always-Visible Card Totals & `2h30p` Duration Formatting**:
    - Removed single-session duplicate-duration suppression and zero-wage hiding on both iOS ([AttendanceTabView.swift](App/ILTimesheet/Views/AttendanceTabView.swift)) and Web ([AttendanceView.tsx](web/src/views/AttendanceView.tsx)).
    - Standardized attendance-card total duration formatting to `2h30p` (`formatLiveElapsed`, never `2.5h`), always displaying the totals line for single active (`Tổng 54p · ~23.000 đ`), multi-session active (`Tổng 4h54p · ~123.000 đ`), newly started / future-start (`Tổng 0p · ~0 đ`), and completed (`Tổng 2h30p · 63.000 đ`) cards while keeping live wages strictly presentation-only.
  - **End-to-End One-Tap Same-Day Future-Start Approval (`Vẫn thêm` / `Vẫn lưu`)**:
    - Replaced the unconditional same-day future-start error on active sessions with an inline amber warning (`Giờ vào lớn hơn giờ hiện tại` + `Giờ vào: HH:mm — Hiện tại: HH:mm.`) and a directly actionable one-tap `Vẫn thêm` (create/bulk) or `Vẫn lưu` (edit/quick-text) button across all iOS ([AttendanceSheets.swift](App/ILTimesheet/Views/AttendanceSheets.swift), [AppStore.swift](App/ILTimesheet/State/AppStore.swift)) and Web ([AttendanceModals.tsx](web/src/components/AttendanceModals.tsx)) flows. Ordinary `Xong`/Checkmark stays disabled while the warning is active; override button disables whenever any other blocking error exists and never persists sticky approval across input edits.
    - Added durable transient `allowFutureStartToday: Bool?` on `PendingMutation` ([DomainModels.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Models/DomainModels.swift)), outbound wire-only `WireSessionPushRecord` serialization ([SelfHostedSyncEngine.swift](Packages/ILTimesheetCore/Sources/ILTimesheetCore/Sync/SelfHostedSyncEngine.swift)), matching Web wire push ([types.ts](web/src/core/types.ts), [operations.ts](web/src/core/operations.ts)), and strict boolean (`=== true`) active-only validation in [sync.mjs](backend/server/src/sync.mjs) (stripped before SQLite/`change_log` persistence; zero schema migration or global upgrade gate).
    - Preserved all safety invariants: immediate equipment custody (`assignedAt = min(effectiveStart, now)`), `0p / ~0 đ` clamping until start arrives, zero premature official payable wages, checkout `end > start` & rounding bounds, future calendar dates blocked, completed-session future starts blocked, missing equipment / worker overlap / custody / Build 25 payment safeguards unchanged.

## 2. Repositories, Commits & Release Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous delivered release (`v2.6.2`, Build `26`): `6a658da9b608cf305091c9ec21be26a17870288c` (provenance `605cb335ecc7d1e0390a4577334cdf4261494037`)
  - **Current delivered release (`v2.6.3`, Build `27`) implementation commit**: `d52f96ca5c2e943c111d748c98577fb79e17f8b5`
- **Local Xcode 26.3 v2.6.3 (Build 27) Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh --release patch`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: **`2.6.3`** / **`27`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `2,510,789 bytes` (`2.39 MiB`)
  - SHA-256: `212ec5866b4d1edc81362375643a299eb9d1bac27aee38024362443dc812c691`
- **Telegram Delivery**:
  - **v2.6.3 — Build 27 Unsigned IPA (`sendDocument`)**: **SUCCESS** (`ok: true`, `message_id: 109`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 2510789`).
- **Production Audit, Deployment, Backups & Rollback (`minipc-il-timesheet`, `https://il.esma.eu.org`)**:
  - Live URL verified: `https://il.esma.eu.org` serves `assets/index-BfJ85G4s.js` (`v2.6.3 Web`) & `assets/index-Da9zH-iK.css` (`il-casio-blink`, `74.999%`); `GET /health/ready` → `{"ok":true,"db":"ok","service":"il-timesheet","version":"2.6.3","schemaVersion":3}`.
  - Production SQLite audit (pre- and post-deploy): `integrity = ok`, `fkViolations = 0`, `workers = 23`, `sessions = 130`, `payments = 0`, `latestSeq = 652` preserved untouched.
  - Pre-deployment encrypted R2 backup: `runId: 20261226T072925Z`, `hourly/il-timesheet-20261226T072925Z.tar.gz.enc` (`152,143 bytes` archive).
  - Post-deployment encrypted R2 backup: `runId: 20261226T072947Z`, `r2ObjectKey: hourly/il-timesheet-20261226T072947Z.tar.gz.enc`, `encryptedSha256: bb3a4288bfad0e301bac499ede40e71feff2008b2de44bc2a459e47e852f4713` (`152,160 bytes`).
  - Rollback path: pre-v2.6.3 backend + Web bundle preserved on MiniPC at `/home/home/il-timesheet-rollback-v2.6.2/`.
- **Passcode Rotation Procedure (No Rebuild Required)**:
  - Run on MiniPC: `printf '%s' '<new_passcode>' | docker exec -i minipc-il-timesheet node src/cli.mjs hash-passcode > /srv/minipc/il-timesheet/secrets/web_passcode.hash && chmod 600 /srv/minipc/il-timesheet/secrets/web_passcode.hash`.

## 3. Actual Verification Results
- **Swift Core (`swift test --package-path Packages/ILTimesheetCore`)**: **65/65 PASS** across 5 suites (`0.766s`) — including `futureStartOverrideDomainPersistenceAndWireSafety` (all 4 future-start progression examples, `2h30p`/`0p`/`54p`/`4h54p` formatting, unapproved rejection, approved immediate custody, offline restart persistence & wire JSON `"allowFutureStartToday":true`, bulk check-in, existing-session edit, checkout negative-interval block & valid checkout custody release, future date / completed future start / missing equipment / worker overlap rejections, and Build 25 payment safeguards).
- **Live Swift `SelfHostedSyncEngine` ↔ Real Fastify+SQLite E2E (`liveSwiftToRealFastifyFutureStartOverrideE2E`)**: **PASS (`0.176s`)** against an isolated real Fastify+SQLite server over HTTP — offline-persisted, restarted Swift device synced approved future-start active session cleanly and a fresh device recovered the exact session and active equipment custody.
- **Backend Integration (`cd backend/server && npm test`)**: **16/16 PASS (`2.29s`)** — verified `/health/ready` `2.6.3`, unapproved & non-boolean `"true"` rejection, strict boolean `allowFutureStartToday: true` acceptance with field stripped from stored `payload_json`, idempotent retry, custody/checkout/future-date/completed-future rejections, and all existing Build 25 payment-integrity tests.
- **Web Unit Tests & Production Build (`cd web && npm test && npm run build`)**: **9/9 PASS (`0.27s`)** + clean `tsc --noEmit && vite build` (`index-BfJ85G4s.js` `111.24 kB` gzip, `index-Da9zH-iK.css` `8.21 kB` gzip).
- **Interactive Web Browser Verification (`agent-browser` against isolated Fastify+SQLite)**:
  - Confirmed `1,500 ms` ON / `500 ms` OFF duty cycle (`14` ON / `8` OFF frames across 2.2s, `0` intermediate fade frames, `0` desync), always-visible single-session (`Tổng 54p · ~23.000 đ`) and completed `2h30p` (`Tổng 2h30p · 63.000 đ`) totals.
  - Verified actual **one-tap `Vẫn thêm`** interaction in `Vào ca`: warning `Giờ vào lớn hơn giờ hiện tại` + `Giờ vào: 14:45 — Hiện tại: 14:27.`, `Xong` disabled, single click on `Vẫn thêm` immediately saved & closed modal with zero second dialog and rendered `Lê Văn Cường · 1992` (`14h45 • 0p 📷 IL75` / `Tổng 0p · ~0 đ`) while official daily payroll stayed `163.000 đ`.
- **iOS Simulator Visual Verification (`iPhone 17 Pro Max`)**:
  - Confirmed Light Mode & Dark Mode cards for all 4 states (`55p / ~23.000 đ`, `4h55p / ~123.000 đ`, `0p / ~0 đ`, completed `2h30p / 63.000 đ`), strict binary ON/OFF cadence (`ON, ON, OFF` pattern across 250 ms+capture intervals, only 2 byte-identical Dark screen hashes `11370be647` / `94a75c3f61`), phase-locked across all 3 active cards, zero layout shift, and `il_timesheet_db.json` `mtime` unchanged (`1798270067`).
- **Intentionally Skipped (`D023`)**: Full XCUITest suites and GitHub Actions hosted runner waits.

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v2.6.3 (Build 27)** (`ILTimesheet-unsigned.ipa`) directly over the existing paired app on **iPhone 16 Pro Max (iOS 27.0)** (preserves pairing credentials and all local/synced data) and confirm:
  1. Gentler `1,500 ms` visible / `500 ms` invisible Casio blink cadence on active durations and `~` estimated wages, plus always-visible `Tổng` lines (including single active session and `0p / ~0 đ`) with `2h30p` formatting.
  2. Selecting a same-day future start time (e.g. `14:00` at `13:59`) in `Vào ca`, `Thêm phiên mới`, `Vào hàng loạt`, or `Sửa phiên` shows the amber warning and saves + closes in one tap on `Vẫn thêm` / `Vẫn lưu`, syncing cleanly to `https://il.esma.eu.org`.
