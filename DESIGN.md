# IL Timesheet — Design System (`DESIGN.md`)

**Status**: Authoritative (v2.7.4 — Build 33, Gemini-Led Overhaul; supersedes Graphite / Industrial v2.7.0)  
**Direction**: **Architectural Ledger** — Mineral Stone Light & Obsidian Instrument Dark  
**Applies to**: Native iOS SwiftUI (`App/ILTimesheet/DesignSystem/DesignSystem.swift`) and Responsive Web (`web/src/index.css`, `https://il.esma.eu.org`)  
**Primary Authority**: Gemini Frontend Design + SwiftUI Pro + Apple Human Interface Guidelines (complementary Impeccable audit)

---

## 1. Visual Philosophy & Surface Craft

IL Timesheet is a high-frequency daily operational ledger for workforce attendance, equipment custody, and cash payroll. The interface prioritizes **scanability, calm precision, and low-friction data entry** over decorative chrome.

### Core Principles
1. **Mineral Stone Light & Obsidian Instrument Dark**: Warm-neutral architectural stone (`#F2F1EC`) paired with crisp white paper-ledger surfaces (`#FFFFFF`) in Light Mode; deep mineral obsidian (`#0D0F12`) paired with machined graphite surfaces (`#15181D`) in Dark Mode. Zero washed-out blue-tinted gray casts.
2. **Unified Ledger Strips Over Boxed KPI Grids**: Summarize daily attendance, payroll cycles, and reports inside **one composed horizontal bar divided by `1px` structural hairlines** (`DSLedgerMetricStrip` on iOS, hairline-divided grid on Web) so live worker rows appear immediately above the fold on both mobile and desktop.
3. **Connected Segmented Controls Over Pill Walls**: Use connected segmented rails (`.il-segmented`, native segmented strips) for status filters, directory sub-tabs, desktop navigation, and time-picker shortcuts. Hide empty `Chưa chốt (0)` filter segments so mobile filters never overflow horizontally.
4. **Zero Decorative Chrome & Nested Card Cages**: Separate sections inside cards and modals with whitespace and `1px` horizontal dividers rather than bordered cards nested inside cards. Reserve colored fills for primary actions and genuine operational state.
5. **Single-Line Desktop Masthead Navigation**: Desktop Web opens directly into live operational content beneath a single compact top bar (`IL Timesheet` masthead + Site selector, centered 4-tab segmented navigation, compact utility cluster) — maximizing horizontal table width for Attendance and Payroll.

---

## 2. Color Tokens (WCAG 2.1 AA Verified — All Pairs >= 5.2:1)

| Token | Light Mode (Mineral Stone) | Dark Mode (Obsidian Instrument) | Verified Contrast | Role |
|---|---|---|---|---|
| `canvas` | `#F2F1EC` | `#0D0F12` | — | App page / scroll background |
| `surface` | `#FFFFFF` | `#15181D` | — | Primary ledger card & table surface |
| `surfaceElevated` | `#FFFFFF` | `#1C2027` | — | Modals, sheets, docked action bar |
| `surfaceMuted` | `#E8E6DF` | `#1F242C` | — | Segmented rail wells, inputs, secondary icon buttons |
| `surfaceSubtle` | `#F8F7F4` | `#121519` | — | Table headers, modal footers |
| `border` | `rgba(19,21,24,0.09)` | `rgba(255,255,255,0.08)` | — | Hairline dividers & card edges |
| `borderStrong` | `rgba(19,21,24,0.16)` | `#2F3540` | — | Form inputs & elevated edges |
| `inkPrimary` | `#131518` | `#F2F4F7` | **18.29:1** / **16.15:1** | Worker names, primary metrics, headings |
| `inkSecondary` | `#474B55` | `#B2B8C4` | **8.73:1** / **8.94:1** | Section labels, secondary metadata |
| `inkMuted` | `#585D68` | `#9299A8` | **6.60:1** / **6.22:1** (**5.29:1** / **5.45:1** on muted) | Captions, placeholders, subtle indicators |
| `primary` | `#1E4ED8` | `#3D72DC` | **6.70:1** (white on Light fill) | Primary CTA (`Vào ca`, `Xong`, `Trả loạt`, `Thêm người`) |
| `primaryText` | `#1943B8` | `#7DB0FF` | **8.28:1** / **8.07:1** | Wages, equipment codes, interactive links |
| `contrastFill` / `contrastInk` | `#131518` / `#FFFFFF` | `#F2F4F7` / `#0D0F12` | **18.29:1** / **16.15:1** | High-contrast companion actions (`Xuất bảng ký nhận`, `Kiểm tra kết nối`, active filter segment) |
| `active` (success) | `#0A7852` | `#4CC59D` | **5.50:1** / **8.29:1** | Active session elapsed durations & paid badges |
| `duration` / `warning` | `#A45100` | `#F2B64D` | **5.59:1** / **9.81:1** | Completed session durations (`4h`), 8h `⚡` threshold, unpaid/warning highlights |
| `destructive` | `#C02E2E` | `#EA7878` | **5.72:1** / **6.32:1** | Checkout Stop icon, `Ra ca (N)`, validation errors |

---

## 3. Typography & Spacing Discipline

- **Single Cohesive Font Family**: Native SF Pro on iOS; system neo-grotesk stack (`-apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", "Segoe UI", Roboto`) on Web. Never introduce a separate monospace font for equipment codes, times, or wages — always use `tabular-nums` / `.monospacedDigit()` on the body family.
- **3-Size Body Scale (Web)**:
  - `--text-heading`: `1.0625rem` (`17px`) — modal titles, ledger summary totals, mobile top bar
  - `--text-body`: `0.9375rem` (`15px`) — worker names, form inputs, primary actions
  - `--text-sm`: `0.8125rem` (`13px`) — table headers, metadata, filters, buttons (zero `< 13px` text above the fold)
- **Sentence-Case Labels Everywhere**: No tracked-out `ALL CAPS` section headers, table headers, or input placeholders (`DSSectionHeader` uses sentence case; Web table headers use sentence case).
- **Spacing & Radii**: `4 / 6 / 8 / 12 / 16 / 24 px` spacing rhythm; `8 px` inner control radius, `10 px` segmented/input/button radius, `12 px` card radius, `16 px` floating action dock radius. Minimum `44×44 pt` (`min-h-10`/`min-h-11`) touch targets on interactive controls.

---

## 4. Operational Semantics & Motion (Mandatory Preserved Rules)

- **Casio LCD Active Blinking**: Active-session elapsed durations, cumulative active daily duration, and live estimated daily wage (`~123.000 đ`) blink synchronously at **1,500 ms visible / 500 ms invisible** (`2,000 ms` total cycle, instant step transition, zero layout shift, shared clock phase). Respects iOS Reduce Motion and CSS `@media (prefers-reduced-motion: reduce)` by keeping values statically visible.
- **Static Elements**: Worker identity, status dots, session start/end times, completed durations (amber), 8h `⚡` icon (amber), equipment codes (cobalt blue), `Tổng`, `·`, `~`, and buttons NEVER blink.
- **Calibrated Transitions**: Interactive transitions use explicit properties (`transition-[background-color,border-color,color,opacity,transform]`, `160 ms`, `cubic-bezier(0.22, 1, 0.36, 1)`) — never `transition-all`.

---

## 5. Key Interaction Patterns

1. **Five-Minute Default Time Pickers (`DSTwoColumnTimePickerSheet` / `TimePickerControl`)**:
   - All new time selections default strictly to 5-minute increments (`00, 05, 10, ..., 55`).
   - `Phút lẻ` (`00..59`) is ALWAYS an explicit operator choice — never auto-enabled because the current clock or value is non-5-minute (resolving the `22:54` picker defect).
   - Historical exact-minute timestamps (`08:03`, `11:01`) and deliberate `Hiện tại` selections are preserved verbatim without silent rounding.
   - Connected shortcut rail offers `Đang làm`, `Gợi ý` (two 30-minute checkout windows: `:00–:25 → :00`, `:26–:55 → :30`, `:56–:59 → next :00`, with worker-safe fallback), and `Hiện tại`.
2. **Repeated Worker Creation Inside `Vào ca` (`Vừa thêm` Pinned Group)**:
   - Newly created workers are auto-selected and pinned newest-first in a visually distinct **`Vừa thêm (N)`** section at the top of the worker list (left cobalt accent bar, `Mới tạo` indicator, immediate equipment & `Giờ riêng` controls visible, right below `Thêm người`).
   - Excluded from the lower alphabetical list (zero duplicates); temporary order never alters global Vietnamese sorting (`Tên → Tên đệm → Họ`) or persisted metadata.
   - On iOS, tapping the equipment control opens a lightweight searchable `DSEquipmentQuickPickerSheet` instead of rendering 200 inline `Menu` items per selected row.
3. **Prominent High-Contrast Companion Actions**:
   - `Xuất bảng ký nhận` (Payroll) and `Kiểm tra kết nối` (Settings) use `contrastFill`/`contrastInk` (`18.29:1` Light / `16.15:1` Dark) so they are unmistakably discoverable without competing with `primary` cobalt CTAs.
4. **Docked Two-Button Attendance Action Bar**:
   - Equal-width `+ Vào ca` (cobalt primary) and `Ra ca (N)` (coral-tinted destructive soft) docked cleanly above the tab bar without obscuring worker cards.
