# DESIGN.md — IL Timesheet v2.8.0 Authoritative Design System

> **Status**: Authoritative (approved for **IL Timesheet v2.8.0 — Build 36**, superseding Graphite / Industrial, Architectural Ledger, and rejected Concepts A/B/C).
> **Platforms**: Native iOS SwiftUI (`App/ILTimesheet/DesignSystem/DesignSystem.swift`) and Responsive Web (`web/src/index.css`).
> **Visual Direction**: **Native iOS Craft** — calm, reference-driven consumer-grade clarity inspired by **Things 3, Timery, Apple Health, Linear, and Copilot Money**.

---

## 1. Visual Principles

1. **Calm Layered Surfaces**: Light mode uses soft iOS grouped canvas (`#F2F3F6`) beneath crisp pure-white elevated squircle surfaces (`#FFFFFF`) with ultra-light borders (`5.5%` black) and subtle elevation shadows. Dark mode uses deep OLED-ready obsidian-slate (`#0B0D11` canvas, `#171A22` surface, `#1E222D` elevated) with luminous eye-friendly off-white ink (`#F1F3F8`, ~94% luminance) and `7.5%` white hairlines.
2. **Hero Metric First (Apple Health + Copilot Money)**: Operational dashboards open immediately into live data with a rounded hero summary card containing the date/cycle scrubber, a prominent **SF Pro Rounded** (`29pt` Bold `.monospacedDigit()` on iOS; `.il-font-rounded` `1.875rem` Bold `tabular-nums` on Web) financial figure, live workforce stats on the right, and a sleek `4.5pt`–`5px` proportion bar.
3. **Timery Active Focus vs Things 3 Grouped Calm**:
   - **Active workers (`Đang làm`)** stand out as individual continuous-corner squircle cards (`18pt`/`18px` radius) with a delicate `3.5pt` emerald leading capsule bar, soft rose-tinted circular Stop button (`44pt` touch target), clean session lines with quiet right-aligned inline `📷 IL04` text (zero redundant gray pill boxes), hairline separator, and a balanced Copilot-Money footer (`Tổng 5h32p [⚡]` left | `~139.000 đ` right).
   - **Completed workers (`Đã hoàn tất`)**, payroll lists, non-active worker directories, and report breakdowns sit inside unified **Things 3 grouped containers** (`DSGroupedCard` / `.il-grouped-card`) separated by `0.75pt`–`1px` inset hairlines, maximizing scanability and breathing room.
4. **Restrained Semantic Accents**: Color carries strict operational meaning — never decorative badge overload:
   - **Cobalt Primary** (`#1D61EB` Light / `#4F90FF` Dark; text `#1852CC` / `#6AA3FF`): primary CTAs (`+ Vào ca`, `Trả loạt`), wages, selected navigation.
   - **Emerald Live** (`#0A8B63` Light / `#34D399` Dark): active-session leading bar, Casio-blinking active elapsed duration & cumulative duration, paid progress.
   - **Warm Amber** (`#C26805` Light / `#FBBF24` Dark): static completed-session durations (`7h30–11h30 • 4h`), 8-hour lightning (`⚡`), incomplete-session leading bar, unpaid balances.
   - **Soft Coral-Rose** (`#D82E38` Light / `#FB7185` Dark on `10%`/`16%` soft fill): compact circular Stop button and `Ra ca (N)` checkout capsule.
   - **High-Contrast Monochrome Companion CTA** (`#13161D`/`#FFFFFF` Light, `#F1F3F8`/`#0B0D11` Dark): reserved for `Xuất bảng ký nhận` and `Kiểm tra kết nối` so critical operator actions remain unmistakable.
5. **Translucent Floating Glass Action Dock**: On iOS (`DSDockedAttendanceActionBar`) and Mobile Web, `+ Vào ca` and `Ra ca (N)` sit inside a frosted translucent capsule dock floating over a smooth canvas gradient fade so scrolling cards dissolve softly underneath without obstructing the final row.
6. **Preserved Operational Motion & Accessibility**:
   - Gentler Casio LCD binary blinking (`1,500 ms` visible / `500 ms` invisible = `2,000 ms` cycle, instant step transition, phase-locked across all active durations and `~` estimated wages, zero layout shift, honoring `accessibilityReduceMotion` / `prefers-reduced-motion`).
   - All foreground/background token pairs verified against **WCAG 2.1 AA** (`>= 4.7:1` Light, `>= 5.0:1` Dark).
   - Plain, sentence-case Vietnamese UI throughout; zero technical jargon; zero decorative eyebrows/kickers.

---

## 2. Authoritative Color Tokens (WCAG 2.1 AA Verified)

| Token | Light Mode | Dark Mode | Purpose |
|---|---|---|---|
| `canvas` | `#F2F3F6` | `#0B0D11` | Screen background canvas |
| `surface` | `#FFFFFF` | `#171A22` | Cards, grouped containers, search field |
| `surfaceElevated` | `#FFFFFF` | `#1E222D` | Active segmented pill, elevated modals |
| `surfaceMuted` | `#ECEEF2` | `#222631` | Segmented rails, circular stepper buttons |
| `border` / `hairline` | `rgba(0,0,0,0.055–0.065)` | `rgba(255,255,255,0.075–0.08)` | Card rims & inset row dividers |
| `inkPrimary` | `#13161D` | `#F1F3F8` | Primary titles, worker names, hero figures |
| `inkSecondary` | `#525866` | `#9FA8BA` | Supporting labels, session times, equipment |
| `inkMuted` | `#626A79` | `#8992A4` | Birth years, masked CCCDs, subtle hints |
| `primary` / `primaryText` | `#1D61EB` / `#1852CC` | `#4F90FF` / `#6AA3FF` | Primary actions, official & estimated wages |
| `contrastFill` / `contrastInk` | `#13161D` / `#FFFFFF` | `#F1F3F8` / `#0B0D11` | `Xuất bảng ký nhận`, `Kiểm tra kết nối` |
| `success` (`liveGreen`) | `#0A8B63` | `#34D399` | Active emerald bar, live elapsed, paid progress |
| `warning` (`durationAccent`) | `#C26805` | `#FBBF24` | Completed duration, 8h `⚡`, unpaid/incomplete |
| `destructive` / `destructiveBg` | `#D82E38` / `10%` | `#FB7185` / `16%` | Circular Stop checkout & `Ra ca (N)` capsule |

---

## 3. Shared Component Architecture

- **iOS (`App/ILTimesheet/DesignSystem/DesignSystem.swift`)**: `DSNativeScreenHeader`, `DSCard`, `DSGroupedCard`, `DSGroupedDivider`, `DSSearchFieldBar`, `DSBanner` (3.5pt leading semantic bar), `DSIconButton` (circular with 44pt minimum hit target), `DSDockedAttendanceActionBar` (`.ultraThinMaterial` glass capsule over gradient fade), `DSActionButtonStyle`.
- **Web (`web/src/index.css`)**: `.il-canvas`, `.il-hero-card`, `.il-card`, `.il-grouped-card`, `.il-segmented` + `.il-segmented-active`, `.il-font-rounded`, `.il-btn-primary`, `.il-btn-contrast`, `.il-btn-soft-primary`, `.il-btn-destructive-soft`, `.animate-casio-blink`.
- **Mandatory Rule**: All future UI changes across iOS and Web MUST reuse centralized tokens and components from `DesignSystem.swift` and `web/src/index.css` rather than introducing ad-hoc colors or card shells.
