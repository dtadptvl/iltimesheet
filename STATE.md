# STATE.md — Current Project State

Last updated: 2026-12-24 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: V1 Implementation, Verification & Unsigned ARM64 IPA Delivery Complete (subject only to final owner-only iOS OAuth Client ID wizard click & physical iPhone sideloading).
- **Completed & Verified**:
  - **Environment Discovery**: Verified Intel Core i7-8750H (`x86_64`), 16 GB RAM, 185 GiB free disk, macOS 15.7.9 Sequoia (Build `24G830`), Command Line Tools 16.4 (`Swift 6.1.2`), no local `Xcode.app`.
  - **Core Package (`Packages/ILTimesheetCore`)**: Implemented full V1 domain models, exact integer-minute payroll engine, versioned payroll rules, flexible multi-session text parser, overlap & incomplete detection, Vietnamese diacritic-insensitive search (including `đ`/`Đ`), equipment directory + active custody conflict prevention + temporary break retention, real-time & bulk check-in/out + midnight split at `24:00 Asia/Ho_Chi_Minh`, weekly/partial/bulk payments with duplicate protection & post-payment correction adjustments, multi-period reporting (`Week`/`Month`/`Quarter`/`Year`/`Custom`) with multi-site same-day daily-threshold reconciliation, CSV & native pure-Swift OOXML `.xlsx` export, private `.xlsx` weekly workbook importer, SHA-256 verified JSON backup/restore, durable atomic `LocalDatabaseStore`, and bidirectional Google Sheets API v4 sync & conflict engine.
  - **Automated Unit Tests (`swift test`)**: **15 / 15 Swift Testing suites/tests PASSED** locally on macOS 15.7.9 (`0.251s`) and in GitHub Actions `macos-15` (Xcode 16.4), covering all 11 daily payroll examples, weekly example, parser edge cases, equipment conflicts, post-payment adjustments, multi-site reconciliation, backup/restore tamper detection, sync/conflict/reinstall recovery, unauthorized HTTP 401 rejection, and 300-worker × 7-day × 2-session scale workload (`2,100` attendance days).
  - **Native SwiftUI iOS App (`App/ILTimesheet/`)**: Implemented all 4 Vietnamese tabs (`Chấm công`, `Nhân công`, `Trả lương`, `Báo cáo`), native Light & Dark Mode, blue accent, flat minimal deep-navy clock + checkmark app icon (`AppIcon-1024.png`), native OAuth 2.0 PKCE + Keychain manager (`ASWebAuthenticationSession`, zero third-party SDKs), and Settings/Sync/Conflict/Backup/Import sheet.
  - **Reproducible Xcode Project & Build Pipeline**: Generated `ILTimesheet.xcodeproj` (`scripts/generate_xcodeproj.py`), `scripts/build_unsigned_ipa.sh`, and `.github/workflows/ios-build.yml` (`macos-15`, Xcode 16.4, iOS 18.5 SDK, deployment target iOS 17.0).
  - **iOS Simulator Visual Verification**: Booted iOS Simulator in CI, launched app with synthetic Vietnamese fixtures, and visually inspected 6 rendered Light & Dark Mode screenshots across all 4 tabs; caught and fixed a button icon/label wrap issue on the `Chấm công` tab.
  - **Unsigned ARM64 `.ipa` Delivery & Inspection**: Built and verified `dist/ILTimesheet-unsigned.ipa` (`1,162,106` bytes / 1.11 MB, SHA-256 `e251e4c1f25c9dbcb0a9dff524c48d96eca8fd9de8755d9843ccf6c387bbeb4c`): `CFBundleDisplayName = IL Timesheet`, `CFBundleIdentifier = com.dtadptvl.iltimesheet`, `1.0.0 (1)`, `MinimumOSVersion = 17.0`, `DTSDKName = iphoneos18.5`, `Mach-O 64-bit executable arm64` (`lipo -info: arm64`), `codesign -dv: code object is not signed at all`, compiled `AppIcon` & `Assets.car` present, no `_CodeSignature` or provisioning profile.
  - **Telegram Artifact Delivery**: Excluded `telegram.env` via `.gitignore` (`*.env`, `telegram.env`), verified bot auth (`@CodingAgentDTAbot`) and private chat accessibility, and delivered `ILTimesheet-unsigned.ipa` directly via Telegram Bot API `sendDocument` (`ok: true`, `message_id: 80`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 1162106` bytes, SHA-256 `e251e4c1f25c9dbcb0a9dff524c48d96eca8fd9de8755d9843ccf6c387bbeb4c`, commit `b8ea7369978e6e63930e0620f117d488969e8edb`, with accompanying version, status, checksum, and physical-device verification notes). Zero Telegram credentials committed or logged.
  - **Live Private Google Sheets Backend**: Provisioned owner's private Google Spreadsheet (`IL Timesheet — Chấm công & Lương`) with `vi_VN` locale, `Asia/Ho_Chi_Minh` (`Asia/Saigon`) timezone, all 10 tabs (8 hidden protected system tabs + `Chấm công tuần` with protected computed columns + `Báo cáo tuần`), default V1 payroll rule seeded, live write/read/cleanup round-trip verified, and unauthenticated access verified rejected with **HTTP 403**.
  - **Google Cloud Project**: Created `IL Timesheet` project in Google Cloud Console and enabled both **Google Sheets API** and **Google Drive API**; opened Google Auth Platform consent wizard and filled App Name (`IL Timesheet`).
  - **Security & Privacy Audit**: Verified zero real worker names, zero private Spreadsheet IDs, zero OAuth tokens, zero Telegram credentials, and both `Config/Local.xcconfig` and `telegram.env` strictly gitignored (`PRIVACY AUDIT PASSED: ZERO LEAKS!`).

## 2. Branch & Commits
- Repository: `https://github.com/dtadptvl/iltimesheet` (`main` branch).
- Key commits:
  - `52bc36d` — `chore: initialize repository`
  - `de54f38` — `feat: implement IL Timesheet V1 core engine, SwiftUI app, icon, Google Sheets backend, and CI`
  - `81593fe` — `fix: initialize AppStore before synthetic demo check and capture all 4 tabs in simulator CI`
  - `2c9594d` — `ci: use macos-15 runner (Xcode 16.4 Sequoia)`
  - `b8ea736` — `fix: disambiguate Color vs HierarchicalShapeStyle in SwiftUI foregroundStyle ternaries` (CI run `51499461826` PASSED)

## 3. Build & Deployment Status
- `Packages/ILTimesheetCore` (`swift test`): **PASSING (15/15)** locally and in CI.
- `ILTimesheet.xcodeproj` iOS Simulator & Release ARM64 build: **PASSING** in GitHub Actions `macos-15` (Xcode 16.4).
- Local `xcodebuild` on this Intel Mac: **Not run locally** because `Xcode.app` is not installed locally (owner-only Apple Developer download + `sudo`).
- Unsigned ARM64 IPA: Built, downloaded to `dist/ILTimesheet-unsigned.ipa`, and verified locally.
- Google Sheets master backend: Provisioned, formatted, range-protected, and live-verified.

## 4. Actual Test Results
- `swift test` (local macOS 15.7.9 Swift 6.1.2): **15 tests passed in 0.251s**.
- GitHub Actions `macos-15` (Xcode 16.4, run `51499461826`): **All 11 steps succeeded** (`swift test`, Simulator build, 6 Light/Dark Simulator screenshots, unsigned ARM64 IPA build & verification).
- Live Google Sheets backend (`verify_live_sheet.sh` + synthetic round-trip): **All checks passed** (10 tabs, `vi_VN`, `Asia/Saigon`, default rule present, write/read/cleanup passed, unauthenticated request rejected with `HTTP 403`).

## 5. Known Defects & Limitations
- Live interactive iOS `ASWebAuthenticationSession` OAuth PKCE sign-in on a physical iPhone 16 Pro Max (iOS 27.0) and sideloading/signing cannot be verified without the owner's physical device and the final OAuth Client ID click.
- iOS does not permit unrestricted background sync; automatic sync runs when the app is active or connectivity returns, alongside manual sync.

## 6. Blockers & Pending Human Actions
1. **Finish Google Auth Platform OAuth iOS Client ID (2 minutes in Chrome)**: The `IL Timesheet` Google Cloud project is created, Sheets & Drive APIs are enabled, and the OAuth wizard is already open with `App name = IL Timesheet` filled. Owner needs to select the `User support email` dropdown (blocked in headless `agent-desktop` mode), choose External / Testing, add their Google email(s) as Test Users, and create an **iOS** OAuth Client ID for Bundle ID `com.dtadptvl.iltimesheet`.
2. **Sideload & Verify on iPhone 16 Pro Max (iOS 27.0)**: Sign and install `dist/ILTimesheet-unsigned.ipa` onto the iPhone, enter the iOS OAuth Client ID and private Spreadsheet ID once in **Cài đặt & Đồng bộ**, sign in with Google, and run the short checklist in `docs/OWNER_GUIDE.md`.
3. **(Optional) Local Xcode Installation**: Only needed if the owner later wants to compile `.ipa` builds locally on this Intel Mac without GitHub Actions (download Xcode 26.3 or 16.4 from Apple Developer Downloads).

## 7. Artifact Locations
- Unsigned ARM64 IPA: `dist/ILTimesheet-unsigned.ipa` (gitignored, 1.1 MB)
- Verified iOS Simulator Light & Dark Mode screenshots: `artifacts/simulator-screenshots/*.png` (gitignored)
- Local private config template (untracked): `Config/Local.xcconfig` (gitignored; already pre-filled with the private Spreadsheet ID)
- Owner guide & physical-device checklist: `docs/OWNER_GUIDE.md`
