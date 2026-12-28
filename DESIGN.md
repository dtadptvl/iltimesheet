# DESIGN.md — IL Timesheet v2.9.1 Authoritative Design System

> **Status**: Authoritative (approved for **IL Timesheet v2.9.1 — Build 41**, designed via **Hallmark v2.0.0** — superseding Console amber/yellow primary, Native iOS Craft, and earlier directions).
> **Platforms**: Native iOS SwiftUI (`App/ILTimesheet/DesignSystem/DesignSystem.swift`) and Responsive Web (`web/src/tokens.css`, `web/src/base.css`, `web/src/index.css`).
> **Visual Direction**: **Hallmark Cobalt (`cobalt`)** — dual colourway **Paper (Light)** + **Graphite (Dark)** operational ledger: cool near-white archival paper and deep blue-slate graphite surfaces, crisp `1px` blue-grey hairlines with zero drop shadows or glow, **refined Cobalt Blue primary actions & navigation tint** (replacing the rejected yellow/amber primary), emerald live attendance, crimson checkout/destructive actions, and selective semantic amber reserved strictly for warnings, incomplete sessions, 8-hour `⚡`, and static completed durations.

---

## 1. Visual Principles

1. **Hairline-Separated Flat Panels (Zero Shadows, Zero Glow)**:
   - **Paper (Light)**: Cool near-white canvas (`#F7F9FC`) with crisp white elevated panels (`#FFFFFF`), soft blue-grey segmented rails (`#EEF2F7`), blue-black ink (`#151D2E`), and `1px` rules (`#DCE3EE`).
   - **Graphite (Dark)**: Deep blue-slate graphite canvas (`#0F141D`) with stepped graphite panels (`#171E2B`), recessed rails (`#0B0F17`), luminous cool-white ink (`#EEF2FA`), and `1px` rules (`#283244`).
   - Zero decorative drop shadows, ambient glows, gradients behind floating actions, or nested cards-inside-cards.
2. **Typography & Measured Figures**:
   - **Web**: `Familjen Grotesk` (display/headings/controls) + `IBM Plex Sans` (body prose) + `JetBrains Mono` (`.il-measured` / `.il-font-rounded` with `tabular-nums slashed-zero`) for times, `H:MM` durations, equipment codes, and VND figures.
   - **iOS**: Native San Francisco body/display paired with `.monospacedDigit()` for all measured values, times, durations, and currency totals.
   - Sentence-case Vietnamese throughout; zero tracked uppercase eyebrows or internal technical jargon.
3. **Refined Non-Yellow Primary Palette (WCAG 2.1 AA Verified)**:
   - **Cobalt Primary (`#235FD6` Light / `#3474F0` Dark, always paired with `#FFFFFF` `DSColor.primaryInk` / `--color-primary-ink`)**: Primary CTAs (`+ Vào ca`, `Tiếp tục vào ca`, `Trả loạt`, `Thêm người`), selected navigation tab tint, focus rings, and hero draft-recovery accent.
   - **Cobalt Text & Measured Readings (`#1D55C4` Light / `#73A9FF` Dark)**: Official and estimated wages (`~wage`), links, selected badges.
   - **Emerald Live (`#0E7A4B` Light / `#3FD17E` Dark)**: Active worker `3.5pt` leading bar, `1,000/500 ms` colon-blinking `H:MM` live durations, paid progress bars.
   - **Crimson Checkout / Destructive (`#C42830` Light / `#F87171` Dark)**: Compact Stop buttons, `Ra ca (N)` capsule, delete/void actions.
   - **Selective Semantic Amber (`#B45309` Light / `#F59E0B` Dark)**: Reserved ONLY for genuine semantic warnings (`Chưa chốt giờ` incomplete sessions, unresolved reconciliation warnings, 8-hour `⚡` threshold indicator, and static completed `H:MM` durations) — NEVER used for primary buttons, navigation tabs, or brand accents.
   - **High-Contrast Secondary Outline (`Xuất bảng ký nhận`, `Kiểm tra kết nối`)**: Crisp `1px` strong-border surface action for critical operator tools.
4. **Prominent Operational Draft Recovery & Compact Cancel Sheet**:
   - When an unfinished check-in draft exists, a Cobalt-accented **Draft Recovery Hero Card** sits **ABOVE** the daily summary card on `Chấm công` (immediately visible without scrolling), showing date, Site, selected workers, assigned equipment, nested registration status, unresolved submission status, a prominent **`Tiếp tục vào ca`** primary button, and a confirmation-gated **`Xóa nháp`** button (hidden whenever unresolved submissions exist). When a draft exists on an empty attendance day, competing duplicate `Vào ca` buttons inside the empty state are suppressed.
   - Accidental-exit cancellation inside `Vào ca` presents a clean, compact native bottom sheet (`CheckInCancelConfirmSheet` on iOS; compact dialog on Web) with single-line title `"Chưa hoàn tất vào ca"`, concise context subtitle, clear 3-way hierarchy (`Tiếp tục nhập`, `Lưu nháp và thoát`, `Xóa bản nháp`), and zero confirmation when closing an untouched form.
5. **Duration Presentation (`H:MM`) & Colon-Only Blinking**:
   - Uniform `H:MM` durations (`4:00`, `4:15`, `0:35`, `8:05`, `182:35`) across all in-app UI (preserving stored integer minutes, payroll math, quick-text syntax/parser, and accepted PDF/XLSX cash payment sheets unchanged).
   - Active durations blink **ONLY the colon `:`** at **`1,000 ms` ON / `500 ms` OFF (`1,500 ms` cycle)** in lockstep with zero layout shift; hours digits, minute digits, completed durations, and live estimated `~wage` stay continuously visible; Reduce Motion renders static.
6. **Independent Floating Attendance Controls**:
   - `+ Vào ca` (Cobalt) and `■ Ra ca (N)` (Crimson-soft opaque) render as two independent, equally sized buttons with completely transparent surroundings (zero scrim, gradient, or drop shadow).

---

## 2. Authoritative Color Tokens (WCAG 2.1 AA Verified)

| Token | Paper (Light) | Graphite (Dark) | Purpose |
|---|---|---|---|
| `canvas` / `--color-canvas` | `#F7F9FC` | `#0F141D` | Primary screen canvas |
| `surface` / `--color-surface` | `#FFFFFF` | `#171E2B` | Panels, cards, grouped containers, inputs |
| `surfaceMuted` / `--color-surface-muted` | `#EEF2F7` | `#0B0F17` | Segmented rails, recessed controls |
| `border` / `hairline` | `#DCE3EE` / `#E6ECF4` | `#283244` / `#222B3B` | `1px` panel rules & inset dividers |
| `inkPrimary` / `--color-ink-primary` | `#151D2E` | `#EEF2FA` | Headings, worker names, hero totals |
| `inkSecondary` / `--color-ink-secondary` | `#424E66` | `#B4C0D4` | Supporting labels, session times, equipment |
| `inkMuted` / `--color-ink-muted` | `#64728A` | `#8390A8` | Birth years, masked CCCDs, subtle hints |
| `primary` / `primaryInk` | `#235FD6` / `#FFFFFF` | `#3474F0` / `#FFFFFF` | Primary CTAs, selected nav, draft recovery |
| `primaryText` / `--color-primary-text` | `#1D55C4` | `#73A9FF` | Wages, instrument highlights, links |
| `contrastFill` / `contrastInk` | `#151D2E` / `#FFFFFF` | `#EEF2FA` / `#0F141D` | `Xuất bảng ký nhận`, `Kiểm tra kết nối` |
| `success` / `--color-active` | `#0E7A4B` | `#3FD17E` | Active emerald bar, live `H:MM`, paid progress |
| `warning` / `durationAccent` | `#B45309` | `#F59E0B` | Selective warnings, incomplete, 8h `⚡`, completed `H:MM` |
| `destructive` / `--color-destructive` | `#C42830` | `#F87171` | Circular Stop checkout, `Ra ca (N)`, void/delete |
