# DESIGN.md — IL Timesheet v2.9.0 Authoritative Design System

> **Status**: Authoritative (approved for **IL Timesheet v2.9.0 — Build 40**, designed via **Hallmark v2.0.0** with unrestricted design authority, superseding Native iOS Craft, Graphite / Industrial, Architectural Ledger, and earlier concepts).
> **Platforms**: Native iOS SwiftUI (`App/ILTimesheet/DesignSystem/DesignSystem.swift`) and Responsive Web (`web/src/tokens.css`, `web/src/base.css`, `web/src/index.css`).
> **Visual Direction**: **Hallmark Console (`console`, deal 2/3)** — dual colourway **Paper (Light)** + **Graphite (Dark)** operational ledger inspired by precision instruments: panels cut from one calm surface by `1px` hairlines, zero drop shadows or glow, warm amber primary action, cool instrument-blue financial/equipment readings, emerald live attendance state, and crimson checkout/error actions.

---

## 1. Visual Principles

1. **Hairline-Separated Flat Panels (Zero Shadows, Zero Glow)**:
   - **Paper (Light)**: Warm archival paper canvas (`#F5F3EE`) with elevated crisp paper panels (`#FCFBF8`), soft warm tinted rails (`#ECE8E0`), and crisp `1px` structural hairlines (`rgba(22, 19, 15, 0.14)`).
   - **Graphite (Dark)**: Quiet graphite canvas (`#0E1114`) with stepped graphite panels (`#14191F`), recessed rails (`#1B212A`), luminous warm-paper ink (`#EDE9E1`), and `1px` hairlines (`rgba(255, 255, 255, 0.12)`).
   - No decorative drop shadows, ambient glows, gradients behind floating actions, or nested cards-inside-cards.
2. **Typography & Measured Figures**:
   - **Web**: `Host Grotesk` for body/display UI + `Atkinson Hyperlegible Mono` (`.il-measured` / `.il-font-rounded` with `tabular-nums slashed-zero`) for times, `H:MM` durations, equipment codes, and VND currency figures.
   - **iOS**: Native San Francisco body/display paired with `.monospacedDigit()` for all measured values, times, durations, and currency totals.
   - Sentence-case Vietnamese throughout; zero tracked uppercase eyebrows or internal technical jargon.
3. **Duration Presentation (`H:MM`) & Colon-Only Blinking**:
   - All in-app attendance, payroll, report, worker, and summary durations use uniform **`H:MM`** notation (`4:00`, `4:15`, `0:35`, `8:05`, `182:35`) while keeping stored integer minutes, payroll calculations, quick-text syntax/parser, and accepted PDF/XLSX cash payment sheets unchanged.
   - Active durations blink **ONLY the colon `:`** at a sharp Casio LCD binary cadence: **`1,000 ms` ON / `500 ms` OFF (`1,500 ms` cycle)**, phase-synchronized across every live reading on screen with zero horizontal layout shift (`CasioColonDurationText` on iOS; `CasioColonDuration` + `il-casio-colon-blink` with `startTime = 0` on Web).
   - Hours digits, minute digits, completed durations, equipment codes, and live estimated wages (`~123.000 đ`) stay **continuously visible without blinking**.
   - Honors `accessibilityReduceMotion` / `prefers-reduced-motion: reduce` by rendering the colon continuously static.
4. **Restrained Semantic Accents (WCAG 2.1 AA Verified)**:
   - **Warm Amber Primary (`#9A5B00` Light with `#FCFBF8` ink / `#F0B429` Dark with `#1E1606` ink)**: Primary CTAs (`+ Vào ca`, `Trả loạt`, `Lưu & thêm tiếp`). Always pair `DSColor.primary` / `--color-primary` with `DSColor.primaryInk` / `--color-primary-ink` (never hardcoded `.white` on Dark-Mode amber!).
   - **Cool Instrument Blue (`#1558B0` Light / `#6EA8FE` Dark)**: Official and estimated wages (`~wage`), instrument highlights, focus rings, active tab indicator.
   - **Emerald Live (`#116F3F` Light / `#3FD17E` Dark)**: Active worker `3.5pt` leading bar, active `H:MM` durations, paid progress bars.
   - **Amber Duration Accent (`#9A5B00` Light / `#F0B429` Dark)**: Static completed `H:MM` durations, 8-hour `⚡` badge, `Chưa chốt giờ` incomplete sessions, unpaid balances.
   - **Crimson Checkout / Destructive (`#B4232C` Light / `#F87171` Dark)**: Compact Stop buttons, `Ra ca (N)` capsule, delete/void actions.
   - **High-Contrast Secondary Outline (`Xuất bảng ký nhận`, `Kiểm tra kết nối`)**: Crisp `1px` strong-border surface action for critical operator tools.
5. **Independent Floating Attendance Controls**:
   - `+ Vào ca` and `Ra ca (N)` render as two independent, equally sized opaque capsule buttons with completely transparent surroundings (zero background scrim, gradient, or drop shadow) docked above the bottom navigation bar.
6. **Durable Check-In Drafts & Smart Registration UI**:
   - Prominent Console info banner at the top of `Chấm công` whenever a saved check-in draft exists (`Tiếp tục nhập` / `Xóa nháp`).
   - Unified Smart Equipment Picker inside each worker's assignment control (search, dynamic Site-prefix suggestions, always-available `Thêm mã máy tuỳ chỉnh`, occupied holder + transfer, draft-selected indicator, archived restore — no standalone top quick-add bar).
   - Integrated `Thêm người` inside `Vào ca` with unmatched-search name prefill, smart equipment assignment, shared/individual times, and `Lưu & thêm tiếp` loop.

---

## 2. Authoritative Color Tokens (WCAG 2.1 AA Verified)

| Token | Paper (Light) | Graphite (Dark) | Purpose |
|---|---|---|---|
| `canvas` / `--bg` | `#F5F3EE` | `#0E1114` | Primary screen canvas |
| `surface` / `--surface` | `#FCFBF8` | `#14191F` | Panels, cards, grouped containers, inputs |
| `surfaceMuted` / `--surface-2` | `#ECE8E0` | `#1B212A` | Segmented rails, recessed controls, headers |
| `border` / `hairline` | `rgba(22,19,15,0.14 / 0.08)` | `rgba(255,255,255,0.12 / 0.07)` | `1px` panel rules & inset row dividers |
| `inkPrimary` / `--ink` | `#16130F` | `#EDE9E1` | Primary headings, worker names, hero totals |
| `inkSecondary` / `--ink-2` | `#4E473D` | `#A7B0BC` | Supporting labels, session times, equipment |
| `inkMuted` / `--ink-3` | `#696154` | `#7F8896` | Birth years, masked CCCDs, subtle hints |
| `primary` / `primaryInk` | `#9A5B00` / `#FCFBF8` | `#F0B429` / `#1E1606` | Primary CTAs (`+ Vào ca`, `Trả loạt`, `Thêm người`) |
| `primaryText` / `--cool` | `#1558B0` | `#6EA8FE` | Wages, instrument links, selected tab accent |
| `contrastFill` / `contrastInk` | `#16130F` / `#FCFBF8` | `#EDE9E1` / `#0E1114` | High-contrast utility CTAs (`Xuất bảng ký nhận`, `Kiểm tra kết nối`) |
| `success` / `--ok` | `#116F3F` | `#3FD17E` | Active emerald bar, live `H:MM`, paid progress |
| `warning` / `durationAccent` | `#9A5B00` | `#F0B429` | Completed `H:MM`, 8h `⚡`, incomplete/unpaid |
| `destructive` / `--bad` | `#B4232C` | `#F87171` | Circular Stop checkout, `Ra ca (N)`, void/delete |

---

## 3. Shared Component Architecture

- **iOS (`App/ILTimesheet/DesignSystem/DesignSystem.swift`)**: `DSNativeScreenHeader`, `DSCard`, `DSGroupedCard`, `DSGroupedLazyRow`, `DSSearchFieldBar`, `DSBanner`, `DSIconButton`, `DSDockedAttendanceActionBar`, `DSEquipmentQuickPickerSheet` (smart picker), `DSActionButtonStyle`, `CasioColonDurationText`.
- **Web (`web/src/tokens.css`, `web/src/base.css`, `web/src/index.css`)**: Hallmark stamp on line 1, `.il-canvas`, `.il-hero-card`, `.il-card`, `.il-grouped-card`, `.il-segmented`, `.il-measured`, `.il-btn-primary`, `.il-btn-contrast`, `.il-btn-soft-primary`, `.il-btn-destructive-soft`, `.animate-casio-colon`, `CasioColonDuration`, `SmartEquipmentPickerModal`.
- **Mandatory Rule**: All future UI changes across iOS and Web MUST comply with this Hallmark Console design system (`sloplint` 0 FAIL / 0 REFLEX) and reuse centralized tokens (`DSColor`/`DSColor.primaryInk`/`DSSpacing`/`DSRadius` on iOS; `web/src/tokens.css` & `web/src/index.css` on Web).
