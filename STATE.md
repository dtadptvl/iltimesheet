# STATE.md — Current Project State

Last updated: 2026-12-24 (Asia/Ho_Chi_Minh)

## 1. Current Implementation Status
- **Phase**: M11 — Order-Independent Session Identity Preservation in Quick Text Editing (**v1.0.0 Build 7**) — **COMPLETED, BUILT LOCALLY WITH XCODE 26.3 & DELIVERED VIA TELEGRAM**.
- **Completed & Verified in M11**:
  - **Build 6 Review P1 Closure (Order-Independent Session Matching in `saveDaySessionsFromText`)**:
    - Replaced positional array-index mapping in `Packages/ILTimesheetCore/Sources/ILTimesheetCore/Engines/AttendanceService.swift` with `matchTokensOrderIndependently(...)`:
      - **Pass 1**: Symmetric 1-to-1 exact normalized interval matching (independent of line order, spacing, or `h`/`g`/`:` notation) — preserves IDs, times, equipment, sites, notes, and `.active`/`.completed`/`.incomplete` states with **0** mutations when unchanged or reordered.
      - **Pass 2a**: Single unmatched edit matched only when it is the sole session on the day or shares a same-side endpoint, overlaps temporally, or updates an open start-only active session; rejects disjoint replacements safely.
      - **Pass 2b**: Multiple unmatched edits allowed only under a strict 1-to-1 same-side endpoint bijection (with interval overlap for completed sessions); rejects ambiguous multi-interval changes with `DomainError.ambiguousSessionTextEdit` before mutating sessions, `equipmentAssignments`, `pendingMutations`, or `auditLog`.
    - Included per-session `notes` alongside `equipmentId` and `siteId` (keeping `nil` distinct) in heterogeneous metadata detection, derived `.active` preservation from matched session identity rather than array index, sorted returned sessions chronologically, and updated `EditDayAttendanceSheet` guidance copy in `App/ILTimesheet/Views/AttendanceTabView.swift`.
  - **Preserved**: All Build 6 functionality (structured `Đang làm`/`Hoàn tất` editor, current/custom single & bulk check-in, uppercase equipment normalization, multi-line flexible `h`/`g`/`:` input, in-place active equipment correction, payroll boundaries, offline-first sync, production MiniPC backend, and paired device credentials).

## 2. Repositories, Commits & Build Provenance
- **Application & Backend Repo (`dtadptvl/iltimesheet`, `main`)**:
  - Previous Build 6 implementation commit: `830283ef36f6f64d360d45f796d1bb05358d0ee4` (docs commit `42f73077b0766682f4839896e4a302967d894ebf`)
  - Build 7 implementation commit: `4f0d9699beea897b734d202b1189062e8af81b36`
- **Local Xcode 26.3 Build 7 Unsigned ARM64 IPA**:
  - Local path: `dist/ILTimesheet-unsigned.ipa`
  - Toolchain: `Xcode 26.3 (17C529)`, `iphoneos26.2` SDK, persistent incremental `build/DerivedData` (`scripts/build_unsigned_ipa.sh`)
  - App name: `IL Timesheet` | Bundle ID: `com.dtadptvl.iltimesheet`
  - Version / Build: `1.0.0` / **`7`** (`MinimumOSVersion = 17.0`)
  - Default API URL: `https://il.esma.eu.org`
  - Architecture: `Mach-O 64-bit executable arm64` (non-fat) | Signing: unsigned (`code object is not signed at all`)
  - File size: `1,474,588 bytes` (`1.41 MiB`)
  - SHA-256: `a4c473600b12cb29be47c9a6c7de3a1fa9263d1d3d6b6624b968fe777ae72715`
- **Telegram Delivery**: **SUCCESS** (`ok: true`, `message_id: 87`, `file_name: ILTimesheet-unsigned.ipa`, `file_size: 1474588`).
- **Production Backend (`https://il.esma.eu.org`)**: Unchanged and untouched (`schemaVersion = 2`); no backend redeployment or production data migration required.
- **MiniPC Infrastructure Repo (`dtadptvl/minipc`, `main`)**: Unchanged at `30ef8398f5bd4a4734336428aeb93ee09d21b519`.

## 3. Actual Test Results
- `swift test` (`Packages/ILTimesheetCore`): **30/30 tests PASS** (`0.590s`, zero compiler warnings — including Build 7 Tests A–F: reordering completed sessions, equivalent `h`/`g`/`:`/whitespace syntax, reordering mixed completed+active sessions across date boundaries, known+unknown metadata preservation, unambiguous reversed time correction with payroll recalculation, and ambiguous multi-interval/disjoint edit rejection with zero partial mutation plus direct structured edit recovery).
- `npm test` (`backend/server`, real SQLite): **6/6 integration suites PASS** (`784ms`).
- Live Swift-to-SQLite HTTP E2E (`liveSQLiteAssignmentIntegrityEndToEnd` including Build 7 Test G against real Fastify + SQLite): **PASS** (`0.249s`, `sessions: 4`, `assignments: 4`, `fkViolations: 0` — verifying reordered + time-corrected quick text edits survive sync, `LocalDatabaseStore` restart, and fresh-install recovery `since=0` without swapping equipment/site/notes metadata).
- Local Xcode 26.3 Release ARM64 IPA build & verification (`scripts/build_unsigned_ipa.sh`): **BUILD SUCCEEDED** (`1m11s`, `CFBundleVersion = 7`, `arm64`, unsigned).
- Interactive iOS Simulator UI verification: **Not run** (explicitly skipped per owner instruction; UI acceptance to be performed on physical iPhone).

## 4. Remaining Owner-Only Physical-Device Checks
- Sign and install **IL Timesheet v1.0.0 (Build 7)** (`ILTimesheet-unsigned.ipa`) over the existing paired installation on iPhone 16 Pro Max (iOS 27.0) without reinstalling or re-pairing.
- Verify quick attendance text reordering, mixed completed+active line reordering, unambiguous time corrections, ambiguous edit rejection banner, and existing Build 6 attendance input flows directly on iPhone 16 Pro Max (iOS 27.0).
