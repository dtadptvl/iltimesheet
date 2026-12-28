# DESIGN.md — IL Timesheet v2.10.0 Authoritative Design System

> **Status**: Authoritative (approved for **IL Timesheet v2.10.0 — Build 43**, designed via **Gemini Frontend Design** (`google-gemini/demolab`, unrestricted application-wide authority) — superseding Hallmark Cobalt, Console amber, Native iOS Craft, and earlier directions).
> **Platforms**: Native iOS SwiftUI (`App/ILTimesheet/DesignSystem/DesignSystem.swift`, `AccentColor.colorset`) and Responsive Web (`web/index.html`, `web/src/tokens.css`, `web/src/index.css`).
> **Visual Direction**: **Gemini Mineral & Marine** — an outdoor-legible architectural limestone (Light) and deep marine obsidian (Dark) operational ledger paired with **Deep Marine Teal** primary actions, **Botanical Emerald** live work, **Ochre Amber** elapsed-duration & 8-hour `⚡` markers, and **Terracotta Crimson** checkout/destructive controls. Built around strict 2-font Vietnamese typography, zero decorative badge clutter, icon + format separation between wall-clock times and elapsed durations, and a unified dual-workflow Recovery Dock.

---

## 1. Visual & Interaction Principles

1. **Architectural Limestone (Light) & Deep Marine Obsidian (Dark)**:
   - **Light**: Glare-free cool mineral limestone canvas (`#F4F5F2`) paired with pure gallery-white panels (`#FFFFFF`), recessed mineral rails (`#EAECE7`), deep slate-charcoal ink (`#10191B`), and `1px` structural hairlines (`#D9DDD5`).
   - **Dark**: Deep marine obsidian canvas (`#0B1214`) paired with elevated marine-slate panels (`#121C20`), recessed wells (`#070D0F`), luminous cool-white ink (`#EDF3F4`), and crisp `1px` rules (`#24343B`).
   - Zero decorative drop shadows, ambient neon glows, gradients behind floating actions, or nested cards-inside-cards.
2. **Strict 2-Font Vietnamese Typography (Zero 3rd Monospace Font)**:
   - **Web**: **`Plus Jakarta Sans`** (headings, brand wordmark, hero financial figures, buttons, navigation) paired with **`Be Vietnam Pro`** (Vietnamese-native body copy, worker identities, session rows, and tabular data via `font-variant-numeric: tabular-nums`). Dropped `JetBrains Mono` so financial amounts and timers feel crafted and human-readable rather than terminal output.
   - **iOS**: Native San Francisco (`default` for Vietnamese body and controls; `.rounded` with `.monospacedDigit()` for hero financial totals and measured figures).
   - Sentence-case Vietnamese throughout; zero tracked `ALL CAPS` kickers, decorative numbering, or technical jargon.
3. **Four Distinct Semantic Color Channels (WCAG 2.1 AA 5.05:1–17.84:1 Verified)**:
   - **Deep Marine Teal Primary (`#0E6275` + `#FFFFFF` Light / `#2BB3C9` + `#061518` Dark)**: Primary CTAs (`+ Vào ca`, `Tiếp tục`, `Trả loạt`, `Thêm người`), active navigation accents, focus rings, and `Vào ca` recovery identity. Measured financial readings & wages use `#0B5566` Light / `#54CFE3` Dark.
   - **Botanical Emerald Live (`#0E7A4B` Light / `#3FD17E` Dark)**: Active worker leading rail, `Đang làm` live status, colon-blinking active `H:MM` elapsed durations, and paid progress bars.
   - **Ochre Amber Duration & Warning (`#A6530A` Light / `#F5A623` Dark)**: Static completed `H:MM` elapsed durations, 8-hour `⚡` threshold indicator, `Chưa chốt giờ` incomplete sessions, and unresolved reconciliation warnings.
   - **Terracotta Crimson Checkout & Destructive (`#C22D32` Light / `#F87171` Dark; solid `#C22D32` / `#C83238` with `#FFFFFF` ink)**: Compact Stop buttons, `Ra ca (N)` action, `Ra ca` recovery identity, `Xác nhận hủy`, and void/delete actions.
4. **Wall-Clock Times vs. Elapsed Durations (Dual Visual Grammar)**:
   - **Wall-clock times**: Always paired with a **Clock icon** (`clock` SF Symbol / `Clock` Lucide) and Vietnamese `h` notation with two-digit minutes (`7h30`, `11h45`, `13h00`, `7h30–12h00`, `13h00–17h00`).
   - **Elapsed durations**: Always paired with a **Stopwatch/Timer icon** (`stopwatch` SF Symbol / `Timer` Lucide) and compact `H:MM` notation (`0:35`, `4:00`, `4:15`, `8:30`, `182:35`).
   - **Active Casio Colon Blinking**: Only the `:` character in active & active-cumulative `H:MM` durations blinks at **exact `1,000 ms` ON / `500 ms` OFF (`1,500 ms` cycle)** in lockstep with zero layout shift; digits, completed durations, and live estimated `~wage` stay continuously visible; Reduce Motion renders static.
   - Presentation-only: stored integer minutes, quick-text syntax/parser, payroll calculations, and accepted PDF/XLSX payment-sheet document formats remain completely unchanged.
5. **Unified Operational Recovery Dock & `Xác nhận hủy` Confirmation**:
   - Positioned prominently above the Daily Ledger Header whenever unfinished `Vào ca` and/or `Ra ca` drafts exist. Supports simultaneous coexistence of both workflows in one crisp hairline-separated container with unmistakable workflow color rails (Marine Teal for `Vào ca`, Terracotta Crimson for `Ra ca`, Ochre Amber when unresolved reconciliation is pending), date, Site, count, shared time, and independent `Tiếp tục` actions.
   - Meaningful-change cancellation on both `Vào ca` and `Ra ca` uses consistent 3-way Vietnamese actions: **`Tiếp tục nhập`**, **`Lưu nháp và thoát`**, and **`Xác nhận hủy`** (replacing `Xóa bản nháp`), clearly stating that committed attendance and directory records remain untouched and hiding discard whenever unresolved submissions exist.
6. **Compact Inline Web Worker Registration & Checkmark Collapse**:
   - Inside Web `Vào ca`, `Thêm người` opens a compact inline panel with a clear **Checkmark (`✓`)** action that validates, durably creates & associates the worker, and collapses only after success into a compact summary row (without submitting the entire check-in workflow). Selected worker rows also support compact collapsed summaries with expand/confirm-checkmark editing for equipment and custom hours.
7. **Independent Floating Attendance Controls**:
   - `+ Vào ca` (Marine Teal) and `■ Ra ca (N)` (Terracotta Crimson soft) sit cleanly above the native tab bar with completely transparent surroundings (zero scrim, gradient, or drop shadow).

---

## 2. Authoritative Color Tokens (WCAG 2.1 AA Verified)

| Token | Mineral Light | Marine Obsidian Dark | Verified Contrast | Purpose |
|---|---|---|---|---|
| `canvas` / `--color-canvas` | `#F4F5F2` | `#0B1214` | — | Primary screen canvas |
| `surface` / `--color-surface` | `#FFFFFF` | `#121C20` | — | Panels, cards, grouped surfaces, inputs |
| `surfaceElevated` | `#FFFFFF` | `#18252A` | — | Active segmented pills, raised sheets |
| `surfaceMuted` / `--color-surface-muted` | `#EAECE7` | `#070D0F` | — | Segmented rails, recessed wells |
| `border` / `borderStrong` | `#D9DDD5` / `#BFC6BC` | `#24343B` / `#354A53` | — | `1px` panel rules & strong input borders |
| `hairline` / `--color-hairline` | `#E3E6DF` | `#1C2A30` | — | Inset row dividers |
| `inkPrimary` / `--color-ink-primary` | `#10191B` | `#EDF3F4` | `17.84:1` / `15.44:1` | Headings, worker names, hero figures |
| `inkSecondary` / `--color-ink-secondary` | `#3B4A4E` | `#AFC0C5` | `9.23:1` / `9.21:1` | Supporting labels, wall-clock times, equipment |
| `inkMuted` / `--color-ink-muted` | `#59696E` | `#84989E` | `5.72:1` / `5.74:1` | Birth years, masked CCCDs, subtle hints |
| `primary` / `primaryInk` | `#0E6275` / `#FFFFFF` | `#2BB3C9` / `#061518` | `6.95:1` / `7.44:1` | Primary CTAs, selected nav, `Vào ca` accent |
| `primaryText` / `--color-primary-text` | `#0B5566` | `#54CFE3` | `8.38:1` / `9.41:1` | Wages, financial figures, links |
| `contrastFill` / `contrastInk` | `#10191B` / `#FFFFFF` | `#EDF3F4` / `#0B1214` | `17.84:1` / `16.86:1` | `Xuất bảng ký nhận`, `Kiểm tra kết nối` |
| `success` / `--color-active` | `#0E7A4B` | `#3FD17E` | `5.38:1` / `8.77:1` | Active emerald rail, live `H:MM`, paid progress |
| `warning` / `durationAccent` | `#A6530A` | `#F5A623` | `5.44:1` / `8.54:1` | Completed `H:MM`, 8h `⚡`, incomplete/warnings |
| `destructive` / solid fill | `#C22D32` / `#C22D32` | `#F87171` / `#C83238` | `5.65:1` / `6.26:1` | Stop button, `Ra ca`, `Xác nhận hủy`, void/delete |


## 4. Attendance Structural Refinements (v2.10.1 — Build 44)
- **Sticky Top Attendance Command Bar (`DSAttendanceTopBar` on iOS; Mobile sticky top bar on Web)**: Replaces the oversized scrolling `Chấm công` title and removes the bottom floating action dock completely. Row 1 keeps Site switcher + Sync status + Settings utility circles (`34pt`); Row 2 pins equal-width `44pt` `+ Vào ca` (`primary` / `primaryInk`) and `■ Ra ca (N)` (`destructiveBg` + `destructiveBorder` + `destructive`) permanently visible while scrolling with a `1px` `hairline` bottom divider and unobstructed access to the last attendance row above the tab bar.
- **Sticky Missing-Equipment Jump Bar (`Vào ca`)**: Pinned via `.safeAreaInset(edge: .top)` on iOS and `Modal` `stickySubheader` on Web whenever `missingEquipmentCount > 0`. Uses `warningBg` + `warning` triangle icon + `Còn N người chưa chọn mã máy` + circular `chevron.down` jump affordance. Cyclically jumps to and highlights (`2px` `warning` ring) the next unassigned selected worker, auto-clears blocking search filters without losing draft selections/equipment/times, never mutates data on tap, and collapses to zero height immediately when count reaches `0`.
- **Uncluttered Active Attendance Rows**: Ordinary active session lines display `🕐 13h00  ⏱ 0:38  📷 IL128` without repeating `Đang làm` on every row, while preserving `Sắp vào` for future-start active sessions, `· Thiếu giờ` for incomplete sessions, section headings, filter tabs, aggregate hero counts, and `1,000 ms ON / 500 ms OFF` Casio colon-only blinking.
