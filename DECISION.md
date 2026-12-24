# DECISION.md — Architecture & Product Decision Log

This log distinguishes **Owner-Approved Requirements** from **Engineering Decisions** and **Assumptions**.

---

## D001 — Confirmed Product Requirements (Owner-Approved)
- **Date**: 2026-12-23
- **Source**: Owner specification
- **Summary**:
  - App name: `IL Timesheet`, Vietnamese UI, native iOS SwiftUI, Light & Dark Mode, blue accent, flat minimal deep-navy icon with white clock + checkmark (no text).
  - Single operator (owner); 4 tabs: `Chấm công`, `Nhân công`, `Trả lương`, `Báo cáo`.
  - Weekly payroll (Monday–Sunday), `Asia/Ho_Chi_Minh` timezone, daily independent calculation: `<8h -> 25,000 VND/h`, `>=8h -> 30,000 VND/h` for full day, always round daily wage UP to nearest `5,000 VND`. Weekly total = sum of rounded daily wages.
  - Private Google Sheets backend with offline-first bidirectional editing, no VPS/server.
  - Deliverable: unsigned ARM64 `.ipa` for owner signing/sideloading on iPhone 16 Pro Max (iOS 27.0); no App Store publication.

## D002 — Compatible Xcode Toolchain for Intel Mac + macOS 15.7.9 Sequoia (Engineering Decision)
- **Date**: 2026-12-23
- **Decision**: Target **Xcode 26.3** (universal x86_64/arm64 binary, iOS 26 SDK) as primary toolchain, with **Xcode 16.4** (iOS 18.5 SDK) as a verified fallback. Set iOS deployment target to **iOS 17.0**.
- **Evidence**:
  - Verified host is Intel Core i7-8750H (`x86_64`) running macOS 15.7.9 Sequoia.
  - Verified Xcode 27+ drops Intel Macs and requires macOS Tahoe 26.6+; Xcode 26.4+ requires macOS Tahoe 26.2+.
  - Verified Mac App Store on Sequoia pushes Xcode 27, so manual download of Xcode 26.3 (or 16.4) from Apple Developer Downloads is required.
  - An ARM64 binary compiled with iOS 18.5 SDK or iOS 26 SDK and deployment target iOS 17.0 runs forward-compatibly on iPhone 16 Pro Max running iOS 27.0 without upgrading macOS.
- **Rejected Alternatives**:
  - Upgrading macOS to Tahoe: unsupported on Intel hardware and explicitly prohibited without authorization.
  - Building with Command Line Tools alone: CLT lacks the iOS SDK (`iphoneos`/`iphonesimulator`), `xcodebuild`, and `simctl`.

## D003 — Google Backend Architecture: Direct Google Sheets API v4 + OAuth 2.0 PKCE (Engineering Decision)
- **Date**: 2026-12-23
- **Decision**: Connect the iOS app directly to **Google Sheets API v4** (and **Google Drive API v3** for read-only report snapshot creation/sharing) using native **OAuth 2.0 PKCE** (`ASWebAuthenticationSession` + `CryptoKit` + iOS Keychain) with zero external third-party SDKs.
- **Reasons & Tradeoffs**:
  - **Security**: No VPS, no anonymous write endpoint, no embedded client secret or privileged service-account key in the IPA or public Git repo. The spreadsheet stays strictly private to the owner's Google account; unauthorized requests fail with HTTP 401/403 from Google.
  - **Simplicity & Maintainability**: Native `URLSession` + `ASWebAuthenticationSession` avoids Cocoapods/SPM bloat (GoogleSignIn/AppAuth) and works reliably on both Xcode 16.4 and Xcode 26.3.
  - **Spreadsheet Usability**: Combine human-friendly formatted tabs (`Chấm công tuần` editable attendance sheet with native formulas matching the owner's existing workflow, and `Báo cáo tuần` printable/shareable weekly payroll report) with range-protected structured ledger tabs (`_Workers`, `_Equipment`, `_Sites`, `_Sessions`, `_Payments`, `_Settings`, `_AuditLog`) for deterministic sync, conflict detection, audit history, and reinstall recovery.
- **Rejected Alternatives**:
  - Publicly deployed Google Apps Script Web App with "Anyone" access: violates privacy/security requirement against anonymous write endpoints or shared static API keys embedded in the IPA.
  - Service account JSON key embedded in IPA: violates security requirement against embedding long-lived privileged credentials in the IPA.

## D004 — Exact Integer-Minute Payroll Arithmetic (Engineering Decision)
- **Date**: 2026-12-23
- **Decision**: Represent all session start/end times and daily durations as exact integer minutes (`Int`), and compute daily wages via integer ceiling division:
  - If `minutes == 0`: `0`
  - `rate = (minutes >= thresholdMinutes) ? rateAtOrAboveVND : rateBelowVND`
  - `denominator = 60 * roundingStepVND` (default `300_000`)
  - `wageVND = ((minutes * rate + denominator - 1) / denominator) * roundingStepVND`
- **Evidence**: Verified against all 11 owner acceptance examples (`0h00` through `9h00`) and matches the owner's existing spreadsheet formula `ROUNDUP(minutes * rate / 300000, 0) * 5000` with zero floating-point drift.

## D005 — Midnight-Crossing Attendance Session Policy (Engineering Decision)
- **Date**: 2026-12-23
- **Decision**: Attendance sessions are anchored to their calendar work date in `Asia/Ho_Chi_Minh`.
  - When a session crosses midnight (e.g., `22:00` to `02:00` next day, either recorded in real-time or entered manually as `22h-2h` / `22:00-02:00+1`), the system **automatically splits it at `24:00` (`00:00` `Asia/Ho_Chi_Minh`) into two linked day-bounded sessions**: `22:00–24:00` on Day 1 and `00:00–02:00` on Day 2 (sharing a `splitGroupId` for audit traceability).
  - For manual single-day text entry inside a single date cell (e.g., `17h-15h` where end < start without explicit overnight indicator), treat it as an **invalid time error** rather than silently guessing overnight, preventing typos from inflating hours to 22h! Overnight sessions can be entered explicitly via structured editor (selecting next-day end date) or explicit `+1` / `24h` notation, or created automatically when a real-time timer spans midnight.
- **Tradeoffs**: Splitting at midnight guarantees clean daily calendar boundaries for the `8h/day` threshold, daily rounding, and weekly Mon–Sun cutoffs (especially Sunday night into Monday morning), while preventing accidental end-before-start typos from silently counting as overnight shifts.

## D006 — Modular Swift Package Core (`ILTimesheetCore`) (Engineering Decision)
- **Date**: 2026-12-23
- **Decision**: Place all platform-independent business logic, models, parsers, payroll engine, reporting/reconciliation, exporters, importers, and Google Sheets sync engine inside a Swift Package (`Packages/ILTimesheetCore`) imported by the iOS SwiftUI app target.
- **Reasons**: Allows immediate, fast, deterministic `swift test` verification on macOS CLT (even before Xcode finishes downloading) and ensures 100% shared logic between automated tests and the iOS app.

## D007 — Reproducible Xcode 16.4 CI Build & Simulator Verification Alongside Local Build Script (Engineering Decision)
- **Date**: 2026-12-24
- **Decision**: Provide `.github/workflows/ios-build.yml` on GitHub Actions `macos-15` (Xcode 16.4, iOS 18.5 SDK, deployment target iOS 17.0) invoking the exact same `scripts/generate_xcodeproj.py` and `scripts/build_unsigned_ipa.sh` used locally.
- **Reasons**:
  - The host Intel MacBook Pro currently has only Command Line Tools 16.4 (no `Xcode.app` installed, and downloading Xcode requires owner Apple Account sign-in + `sudo`).
  - Running the reproducible build on `macos-15` delivers a real, verified, unsigned ARM64 `.ipa` (`dist/ILTimesheet-unsigned.ipa`) and real iOS Simulator Light/Dark screenshots immediately, with zero secrets in Git or CI (runtime OAuth Client ID and Spreadsheet ID are configured inside the app or via untracked local `Config/Local.xcconfig`).
- **Tradeoffs**: The CI-built IPA ships with blank default OAuth Client ID and Spreadsheet ID (entered once in-app under **Cài đặt & Đồng bộ**); local builds with `Config/Local.xcconfig` can pre-populate them if desired.

