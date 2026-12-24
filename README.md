# IL Timesheet (V1)

Native iOS SwiftUI application for single-operator workforce attendance, equipment assignment, weekly payroll, and reporting — localized in Vietnamese (`Asia/Ho_Chi_Minh`), supporting Light & Dark Mode, offline-first durable persistence, and private bidirectional Google Sheets sync.

## Features
- **4 Primary Tabs**: `Chấm công`, `Nhân công`, `Trả lương`, `Báo cáo`.
- **Worker & Equipment Directories**: UUID-keyed workers (`Họ và tên · Năm sinh`), Vietnamese diacritic-insensitive search, duplicate warning without hard blocking, reusable equipment & site directories, active equipment conflict prevention, and temporary break equipment retention.
- **Real-Time & Manual Attendance**: Start/end/resume, bulk check-in/out, flexible text input (`6h-9h30, 10h-11h, 11h30-12h15`), structured session editor, overlap detection, midnight-crossing automatic split at `24:00`, recoverable edit history.
- **Exact Integer-Minute Payroll**: Weekly Monday–Sunday payroll, independent daily calculation (`<8h: 25,000 VND/h`, `≥8h: 30,000 VND/h` for the full day), upward rounding to nearest `5,000 VND`, partial & bulk payments, duplicate-payment protection, immutable payment ledger with post-payment correction adjustments, versioned rules.
- **Private Google Sheets Backend**: Direct Google Sheets API v4 + Drive API v3 over OAuth 2.0 PKCE (`ASWebAuthenticationSession` + Keychain), zero third-party SDKs, zero VPS, range-protected ledger & report tabs, bidirectional sheet-to-app editing with explicit conflict resolution, and reinstall recovery.
- **Reporting, Export & Backup**: Week/Month/Quarter/Year/Custom reports, worker & site filters (preserving full-day 8h threshold across multi-site days), native CSV & XLSX export, standalone read-only Google Sheets report export, private `.xlsx` weekly workbook importer, and SHA-256 verified JSON backup/restore.

## Repository Layout
- `Packages/ILTimesheetCore/` — Pure Swift 6 domain, payroll, parser, reporting, export/import, persistence, and sync engine + automated Swift Testing suite.
- `App/ILTimesheet/` — Native SwiftUI iOS application, OAuth 2.0 PKCE Keychain manager, and app icon asset catalog.
- `ILTimesheet.xcodeproj` — Reproducible Xcode project (generated via `scripts/generate_xcodeproj.py`).
- `scripts/build_unsigned_ipa.sh` — Reproducible unsigned ARM64 `.ipa` builder and verifier.
- `backend/google-sheets/` — Google Sheets backend schema, security model, and live verification script.
- `docs/OWNER_GUIDE.md` — Concise Vietnamese & English usage, sideloading, recovery guide, and physical-device checklist.

## Security & Privacy
This repository is **public**. No real worker records, private Spreadsheet IDs, OAuth tokens, or signing certificates are committed. All tests and previews use synthetic Vietnamese fixtures only.
