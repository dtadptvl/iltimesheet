# IL Timesheet — Google Sheets Backend

## Architecture Overview
IL Timesheet uses a **private Google Spreadsheet** owned by the product owner as its shared persistent backend and reporting destination — with **zero separate VPS/server** and **zero privileged credentials embedded in the app or IPA**.

- **Authentication**: Native iOS **OAuth 2.0 PKCE** (`ASWebAuthenticationSession` + `CryptoKit` SHA-256 + iOS Keychain) using an iOS OAuth Client ID (which has no client secret).
- **APIs Used**:
  - `Google Sheets API v4` (`https://www.googleapis.com/auth/spreadsheets`) for reading/writing structured ledger sheets and human-editable weekly views, plus applying range protections.
  - `Google Drive API v3` (`https://www.googleapis.com/auth/drive.file`) for creating standalone read-only weekly report copies that can be safely shared without exposing internal worker tables or write access to the master spreadsheet.
- **Privacy & Security**:
  - The master Google Spreadsheet remains strictly private to the owner's Google account.
  - Unauthenticated requests are rejected directly by Google with `HTTP 401/403`.
  - No real Spreadsheet IDs, OAuth tokens, or worker records are stored in Git.

## Spreadsheet Tabs & Protections

| Tab | Visibility | Purpose | Protection |
|---|---|---|---|
| `Chấm công tuần` | Visible | Human-friendly weekly timesheet (columns `E:K` editable Mon–Sun; computed hours/wages/payment/metadata in `L:AG`) | Header rows & columns `L:AG` range-protected |
| `Báo cáo tuần` | Visible | Clean printable/shareable weekly payroll summary | Whole sheet range-protected |
| `_Workers` | Hidden | Worker directory keyed by stable UUID | Whole sheet range-protected |
| `_Equipment` | Hidden | Reusable equipment code directory | Whole sheet range-protected |
| `_EquipmentAssignments` | Hidden | Equipment custody & return history | Whole sheet range-protected |
| `_Sites` | Hidden | Reusable work site directory | Whole sheet range-protected |
| `_Sessions` | Hidden | Canonical attendance sessions (integer minutes, states, split groups) | Whole sheet range-protected |
| `_Payments` | Hidden | Immutable weekly payment ledger (supports explicit voiding, never silent edits) | Whole sheet range-protected |
| `_Settings` | Hidden | Versioned payroll rules (`effectiveFrom`, threshold, rates, rounding step) | Whole sheet range-protected |
| `_AuditLog` | Hidden | Recoverable edit history | Whole sheet range-protected |

## Bidirectional Synchronization & Conflict Handling
1. **Offline-First**: All edits persist immediately to atomic local storage (`LocalDatabaseStore` with rolling backup) and append to `pendingMutations`.
2. **Sheet-to-App Edits**: When the owner edits any Mon–Sun cell (`E:K`) in `Chấm công tuần`, the next sync compares the cell text against its last-synced baseline (`_DaySnapshots`), parses & validates it with `SessionTextParser`, and imports valid changes (invalid or partial edits are preserved as `incomplete` with explicit warnings — never fabricating hours).
3. **Explicit Conflicts**: If both the offline iOS app and Google Sheets modified the same record/day since the last sync, the app surfaces a conflict in **Cài đặt & Đồng bộ → Xung đột đồng bộ** so the owner explicitly chooses **Giữ trên máy** or **Lấy từ Sheets**. Unsynced local changes are never silently overwritten.
4. **Idempotency & Reinstall Recovery**: All records use stable UUIDs so retries never create duplicates. Installing the app fresh and connecting to the master Spreadsheet ID recovers all workers, equipment, sites, sessions, payments, and rules automatically.

## Setup (New Google Cloud Project)
1. In Google Cloud Console, create a project (e.g., `IL Timesheet`).
2. Enable **Google Sheets API** and **Google Drive API**.
3. Configure **Google Auth Platform → Audience**: User type **External**, Publishing status **Testing**, and add the owner's Google account(s) as **Test users**.
4. Create an OAuth Client ID of type **iOS** with Bundle ID `com.dtadptvl.iltimesheet`.
5. Either paste the iOS Client ID and Spreadsheet ID directly in the app's **Cài đặt & Đồng bộ** screen, or place them in untracked `Config/Local.xcconfig` before running `scripts/build_unsigned_ipa.sh`.
