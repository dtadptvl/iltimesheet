# DESIGN.md — IL Timesheet Visual & Interaction Design System

> Authoritative design reference for **IL Timesheet** (native iOS SwiftUI + responsive React/Tailwind Web).
> Established in `v2.7.0 — Build 29` (`D039`), informed by **Impeccable** (Operate mode + Craft Floor + iOS HIG), **SwiftUI Pro**, and **Apple Human Interface Guidelines**.
> All future UI and styling work MUST comply with this document and reuse centralized tokens (`App/ILTimesheet/DesignSystem/DesignSystem.swift` and `web/src/index.css`) rather than scattering hardcoded colors or ad-hoc spacing across screens.

---

## 1. Product Design Direction — Graphite / Industrial

IL Timesheet is a high-frequency daily workforce operations tool used by a single operator managing live check-ins, equipment handovers, and cash payroll.

- **Aesthetic discipline:** Inspired by **Linear**, **Things 3**, and refined native iOS applications. The interface should disappear into the task: calm, precise, neutral, and effortless to scan under real field lighting.
- **Surfaces:** Pure neutral **graphite** in Dark Mode (`#111214` / `#1A1C20`) and crisp neutral off-white/white in Light Mode (`#F4F5F7` / `#FFFFFF`) — zero navy or blue-tinted backgrounds so native translucent iOS navigation bars and floating tab bars stay clean and untinted.
- **Restraint:** Strong typography and subtle surface separation replace card-outline clutter and neon badges. Color is reserved strictly for operational meaning and primary intent.

---

## 2. Approved Color Tokens & Verified WCAG 2.1 Contrast

Every foreground/background pair below is mathematically verified against **WCAG 2.1 AA (`>= 4.5:1` for normal text)** across `surface`, `canvas`, `surfaceMuted`, and tinted soft surfaces.

### 2.1 Surfaces, Borders & Ink

| Token | Light Mode | Dark Mode | Role & Verified Contrast |
|---|---|---|---|
| `canvas` | `#F4F5F7` | `#111214` | Root screen canvas; keeps native translucent bars neutral |
| `surface` | `#FFFFFF` | `#1A1C20` | Primary cards and list rows |
| `surfaceElevated` | `#FFFFFF` | `#22252A` | Floating attendance action bar, popovers, sheets |
| `surfaceMuted` | `#ECEEF2` | `#24272D` | Quiet inset metric wells, segmented tracks, search inputs, subtle controls |
| `border` | `#111318` @ `8%` | `#FFFFFF` @ `7%` | Hairline separation (`0.5pt`–`1pt`) used selectively — never heavy outlines around every card |
| `borderStrong` | `#111318` @ `14%` | `#32353C` | Focused inputs, floating container rim, secondary button outlines |
| `inkPrimary` | `#111318` | `#F1F2F4` | Primary headings, worker names, numeric values (`18.58:1` Light / `15.23:1` Dark on surface) |
| `inkSecondary` | `#4A505E` | `#B4BAC6` | Camera codes, timestamps, subtitles (`8.08:1` Light / `8.76:1` Dark on surface) |
| `inkMuted` | `#59606F` | `#98A0AE` | Captions, metadata, section headers (`6.31:1` Light / `6.48:1` Dark on surface; `>= 5.43:1` on `surfaceMuted`) |

### 2.2 Brand Accent & Operational Semantics

| Token | Light Mode | Dark Mode | Meaning & Verified Contrast |
|---|---|---|---|
| `primary` (fill) | `#2563EB` | `#3B6FD8` | Primary filled CTAs (`Vào ca`, `Đồng bộ ngay`, `Trả loạt`); white text `5.17:1` Light / `4.72:1` Dark |
| `primaryText` / `wage` | `#1E50B8` | `#7CA5E8` | **Wages** (`~123.000 đ`, `163.000 đ`), active links, selected tab tint (`7.25:1` Light / `6.83:1` Dark on surface) |
| `primarySoft` | `#2563EB` @ `10%` | `#7CA5E8` @ `14%` | Subtle action fills (`[Vào ca]` on inactive worker cards, `+` returning session); `primaryText` contrast `6.30:1` Light / `5.38:1` Dark |
| `primaryContrast` | `#111318` (text `#FFFFFF`) | `#F1F2F4` (text `#111214`) | High-contrast monochrome primary-level CTAs (`Kiểm tra kết nối`, `Xuất bảng ký nhận`, active filter tab; `18.58:1` Light / `16.73:1` Dark) |
| `success` / `active` | `#0E7A57` | `#53B996` | **Active durations** (Casio blink), live green indicator dot, healthy connection (`5.33:1` Light / `7.11:1` Dark on surface) |
| `successBg` | `#0E7A57` @ `10%` | `#53B996` @ `14%` | Healthy readiness result panel & subtle active status tags (`4.65:1` Light / `5.58:1` Dark) |
| `durationAccent` | `#A85600` | `#F0B44C` | **Completed-session durations** (`7h–11h • 4h`, static; `5.26:1` Light / `9.21:1` Dark on surface) |
| `warning` | `#A64B00` | `#EAB34B` | **8-hour lightning (`⚡`)**, incomplete attendance warnings, outstanding payroll highlight (`5.79:1` Light / `8.98:1` Dark) |
| `warningBg` | `#A64B00` @ `10%` | `#EAB34B` @ `14%` | Warning banners (`5.01:1` Light / `6.78:1` Dark) |
| `destructive` | `#C43232` | `#E47878` | **Checkout (`Stop`) & destructive actions** (`5.46:1` Light / `5.90:1` Dark on surface) |
| `destructiveBg` | `#C43232` @ `10%` | `#E47878` @ `14%` | Restrained tinted checkout Stop button & `Ra loạt` fill (`4.67:1` Light / `4.80:1` Dark — replaces oversaturated solid red blocks) |

### 2.3 Preserved Operational Color Semantics
1. **Active durations:** Green (`success`), blinking on the approved Casio cadence.
2. **Completed-session durations:** Static warm amber/gold (`durationAccent`).
3. **Wages (estimated & official):** Blue (`primaryText`).
4. **Checkout & destructive actions:** Coral-red (`destructive` on `destructiveBg` for inline controls; destructive confirmation role in dialogs).
5. **Eight-hour threshold indicator:** Static amber lightning (`⚡` / `bolt.fill`).
6. **Structural chrome & camera codes (`📷 IL44`):** Neutral graphite (`inkSecondary` / `inkPrimary`) so operational semantics stand out cleanly without blue-label saturation.

---

## 3. Typography Hierarchy

- **Font family:** Native system San Francisco (`SF Pro`) on iOS; system sans stack (`-apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", Roboto, sans-serif`) on Web.
- **Dynamic Type:** Always use semantic SwiftUI text styles (`.headline`, `.subheadline`, `.footnote`, `.caption`) and avoid `.caption2` for essential metadata. Support larger accessibility text sizes without clipping (`ViewThatFits` / wrapping rows).
- **Tabular numerals:** Always apply `.monospacedDigit()` (iOS) / `tabular-nums` (Web) to times, durations, equipment codes, counts, and VND currency figures so columns stay stable and blinking values never jitter.
- **Weight discipline:** Reserve `.bold()` / `font-semibold` for worker names, totals, primary wages, and CTA labels; keep timestamps and metadata medium/regular.

---

## 4. Spacing, Density & Corner-Radius Hierarchy

- **Spacing scale (`DSSpacing`):** `xxs = 4`, `xs = 6`, `sm = 8`, `md = 12`, `lg = 16`, `xl = 24`.
- **Card padding:** `10pt–12pt` for dense operational lists (daily attendance, compact worker directory); `14pt–16pt` for summary/settings containers.
- **Corner-radius hierarchy (`DSRadius`):**
  - `xs = 6pt` — Micro status tags & count badges (replaces excessive `999pt` capsules).
  - `sm = 10pt` — Buttons, inputs, metric wells, icon controls, filter tabs.
  - `md = 12pt` — Standard cards and list containers.
  - `floating = 16pt` — Floating attendance action bar outer container (paired with `6pt` inset padding around `10pt` inner buttons for clean concentric nesting).
  - `pill = 999pt` — Reserved strictly for native circular indicators, status dots, and toast notifications.

---

## 5. Components, Floating Surfaces & Native Materials

- **Cards (`DSCard`):** Subtle surface separation over `canvas` with a whisper-light `0.5pt` hairline (`border`) — never heavy 1pt colored outlines around every active or selected card.
- **Floating Attendance Action Bar (`DSFloatingAttendanceActionBar`):**
  - Attached via `.safeAreaInset(edge: .bottom)` on iOS (and a floating container above the mobile nav bar on Web) so it **never obscures the final worker card**.
  - Contains **three equal-width, equal-height (`minHeight: 44pt`)** buttons: `+ Vào ca` (primary blue), `Vào loạt` (neutral surfaceMuted), and `Ra loạt (N)` (coral-tinted red when `N > 0`, muted when `0`).
  - Horizontal margins (`14pt`), compact `6pt` inner padding, restrained native material/elevated surface (`surfaceElevated`), `0.5pt` `borderStrong` rim, subtle offset shadow — no heavy full-width bottom slab and no extra circular FAB.
- **Compact Worker Directory Cards:**
  - **Inactive / non-working workers:** Compact two-line layout — Row 1: `Full Name · Year` (tapping opens detail view) + inline `[Vào ca]` + `[•••]` overflow menu (containing Edit & Delete with confirmation). Row 2: `📷 Gần đây: IL176` (omitted entirely when no recent equipment exists — zero empty rows).
  - **Active workers:** Clear green active dot, camera code & start time, and restrained coral-tinted Stop button.
- **Worker Detail Actions:** Equal-height, balanced-width **`Vào ca`** and **`Sửa hôm nay`** buttons that stay single-line at standard text sizes and stack gracefully via `ViewThatFits` at accessibility Dynamic Type sizes.
- **Native Controls & Materials:** Use native `TabView`, `NavigationStack`, `Menu`, `Picker`, `ConfirmationDialog`, `ShareSheet`, and `ContentUnavailableView` / system materials rather than bespoke chrome or hand-rolled glassmorphism.

---

## 6. Primary vs Secondary Action Hierarchy

1. **Primary operational CTA (`primary`):** Filled brand blue (`#2563EB` Light / `#3B6FD8` Dark, white text) — `Vào ca`, `Đồng bộ ngay`, `Trả loạt (N)`.
2. **Primary-level companion CTA (`primaryContrast`):** High-contrast monochrome (`#111318` Light / `#F1F2F4` Dark) — **`Kiểm tra kết nối`** (paired evenly with `Đồng bộ ngay` in Settings) and **`Xuất bảng ký nhận`** (paired evenly with `Trả loạt (N)` in Payroll). Gives unmistakable first-class discoverability without competing rainbow buttons.
3. **Secondary action (`secondary` / `subtle`):** Neutral `surfaceMuted` with `borderStrong` hairline (`Sửa hôm nay`, `Vào loạt`).
4. **Inline soft accent (`primarySoft`):** Subtle blue tint (`[Vào ca]` on compact worker cards, `+` returning session).
5. **Checkout / destructive (`destructiveSoft` / `.destructive`):** Restrained coral-tinted Stop buttons & `Ra loạt (N)`; explicit destructive role inside overflow menus and confirmation dialogs.

---

## 7. Accessibility & Approved Motion

- **Touch targets:** Minimum **44×44 pt** hit target for every interactive control (including icon-only Stop, Plus, Pencil, and `•••` buttons).
- **VoiceOver & labels:** Every icon-only button and `Menu` trigger provides an explicit Vietnamese text label (`accessibilityLabel` or `Button("...", systemImage:)` with `.labelStyle(.iconOnly)`). Prefer `Button` over `onTapGesture` for interactive triggers.
- **Approved Casio Blinking Animation:**
  - Strictly **1,500 ms visible / 500 ms invisible** (`2,000 ms` total cycle), instant binary opacity transitions (`0 ↔ 1`, zero fading/easing/layout shift), phase-synchronized across active session durations, cumulative active duration, and live estimated wage (`~... đ`).
  - Honors `accessibilityReduceMotion` (iOS) and `prefers-reduced-motion: reduce` (Web) by rendering dynamic values continuously static.
- **Standard UI transitions:** Fast (`150–200 ms`), state-driven only, zero decorative page-load choreography.

---

## 8. Visual Anti-Patterns to Avoid

- **No navy or blue-tinted dark canvases** (`#020617`, `#0B1120`, `#0F172A`, `#151F32`).
- **No heavy full-stroke outlines on every card** or colored outlines around every active worker card.
- **No pill-badge spam:** Avoid wrapping camera codes, recent equipment, or routine metadata inside capsule pills.
- **No oversaturated solid-red Stop blocks** (`#DC2626` / `#F87171` solid fills) next to every active row.
- **No scattered hardcoded hex values** inside individual views — always reference `DSColor` (iOS) or CSS custom properties in `web/src/index.css` (Web).
- **No decorative gradients, artificial glassmorphism, or obstructive FABs.**

---

## 9. Representative Approved Screens

- Verified `v2.7.0 — Build 29` native iOS Simulator (Light & Dark) and responsive Web captures cover:
  1. `Chấm công` (Daily Attendance + Equal-Sized Floating Action Bar)
  2. `Nhân công` (Compact 2-Line Inactive Worker Cards & Worker Detail `Vào ca` / `Sửa hôm nay`)
  3. `Cài đặt` (`Quản lý Site` + Prominent `Kiểm tra kết nối` with live readiness feedback)
  4. `Trả lương` (Prominent `Xuất bảng ký nhận` balanced with `Trả loạt`)
