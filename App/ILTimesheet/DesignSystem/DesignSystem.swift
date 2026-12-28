import SwiftUI
import UIKit
import ILTimesheetCore

// MARK: - Design Tokens (Gemini Mineral & Marine — Limestone Light + Marine Obsidian Dark, v2.10.0 DESIGN.md)

enum DSSpacing {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
}

enum DSRadius {
    static let xs: CGFloat = 7
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let hero: CGFloat = 14
    static let floating: CGFloat = 999
    static let lg: CGFloat = 12
    static let pill: CGFloat = 9
}

enum DSColor {
    static func adaptive(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1.0, darkAlpha: CGFloat = 1.0) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            let alpha = traits.userInterfaceStyle == .dark ? darkAlpha : lightAlpha
            let r = CGFloat((hex >> 16) & 0xFF) / 255.0
            let g = CGFloat((hex >> 8) & 0xFF) / 255.0
            let b = CGFloat(hex & 0xFF) / 255.0
            return UIColor(red: r, green: g, blue: b, alpha: alpha)
        })
    }

    // Gemini Mineral & Marine Surfaces — Architectural Limestone Light (#F4F5F2 / #FFFFFF / #EAECE7)
    // & Deep Marine Obsidian Dark (#0B1214 / #121C20 / #070D0F), WCAG 2.1 AA >= 5.23:1 verified
    static let primary = adaptive(light: 0x0E6275, dark: 0x2BB3C9)
    static let primaryInk = adaptive(light: 0xFFFFFF, dark: 0x061518)
    // Crisp Deep Marine Teal text for measured wages, links, selected states, and active tab highlights
    static let primaryText = adaptive(light: 0x0B5566, dark: 0x54CFE3)
    static let primarySoft = adaptive(light: 0x0E6275, dark: 0x2BB3C9, lightAlpha: 0.09, darkAlpha: 0.16)
    static let primaryBorder = adaptive(light: 0x0E6275, dark: 0x2BB3C9, lightAlpha: 0.28, darkAlpha: 0.36)

    // High-Contrast Monochrome Companion CTA (Kiểm tra kết nối, Xuất bảng ký nhận)
    static let contrastFill = adaptive(light: 0x10191B, dark: 0xEDF3F4)
    static let contrastInk = adaptive(light: 0xFFFFFF, dark: 0x0B1214)

    static let canvas = adaptive(light: 0xF4F5F2, dark: 0x0B1214)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x121C20)
    static let surfaceElevated = adaptive(light: 0xFFFFFF, dark: 0x18252A)
    static let surfaceMuted = adaptive(light: 0xEAECE7, dark: 0x070D0F)
    static let surfaceSubtle = adaptive(light: 0xF8F9F7, dark: 0x0F181B)

    // Crisp 1pt Mineral Stone / Marine Slate Hairlines (zero drop shadows)
    static let border = adaptive(light: 0xD9DDD5, dark: 0x24343B)
    static let borderStrong = adaptive(light: 0xBFC6BC, dark: 0x354A53)
    static let hairline = adaptive(light: 0xE3E6DF, dark: 0x1C2A30)

    // Calibrated Mineral Charcoal / Luminous Mist Ink Hierarchy (WCAG 2.1 AA >= 5.23:1)
    static let inkPrimary = adaptive(light: 0x10191B, dark: 0xEDF3F4)
    static let inkSecondary = adaptive(light: 0x3B4A4E, dark: 0xAFC0C5)
    static let inkMuted = adaptive(light: 0x59696E, dark: 0x84989E)

    // Semantic Signals (Botanical Emerald live / Ochre Amber duration & 8h & warnings / Terracotta Crimson checkout)
    static let success = adaptive(light: 0x0E7A4B, dark: 0x3FD17E)
    static let successBg = adaptive(light: 0x0E7A4B, dark: 0x3FD17E, lightAlpha: 0.10, darkAlpha: 0.14)

    static let warning = adaptive(light: 0xA6530A, dark: 0xF5A623)
    static let warningBg = adaptive(light: 0xA6530A, dark: 0xF5A623, lightAlpha: 0.10, darkAlpha: 0.15)
    /// Static ochre amber accent reserved for completed elapsed H:MM durations (`4:30`).
    static let durationAccent = adaptive(light: 0xA6530A, dark: 0xF5A623)

    static let destructive = adaptive(light: 0xC22D32, dark: 0xF87171)
    static let destructiveSolid = adaptive(light: 0xC22D32, dark: 0xC83238)
    static let destructiveBg = adaptive(light: 0xC22D32, dark: 0xF87171, lightAlpha: 0.10, darkAlpha: 0.15)
    static let destructiveBorder = adaptive(light: 0xC22D32, dark: 0xF87171, lightAlpha: 0.25, darkAlpha: 0.34)

    static let evening = adaptive(light: 0x0B5566, dark: 0x54CFE3)
    static let eveningBg = adaptive(light: 0x0E6275, dark: 0x2BB3C9, lightAlpha: 0.10, darkAlpha: 0.15)

    static let neutralBg = adaptive(light: 0xEAECE7, dark: 0x18252A)
}

enum DSStatusTone {
    case active
    case completed
    case warning
    case destructive
    case evening
    case neutral

    var foreground: Color {
        switch self {
        case .active: return DSColor.success
        case .completed: return DSColor.primaryText
        case .warning: return DSColor.warning
        case .destructive: return DSColor.destructive
        case .evening: return DSColor.evening
        case .neutral: return DSColor.inkSecondary
        }
    }

    var background: Color {
        switch self {
        case .active: return DSColor.successBg
        case .completed: return DSColor.primarySoft
        case .warning: return DSColor.warningBg
        case .destructive: return DSColor.destructiveBg
        case .evening: return DSColor.eveningBg
        case .neutral: return DSColor.neutralBg
        }
    }
}

enum DSHaptics {
    @MainActor static func selection() {
        UISelectionFeedbackGenerator().selectionChanged()
    }

    @MainActor static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    @MainActor static func warning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }

    @MainActor static func impactLight() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

// MARK: - Core Layout & Surface Components

struct DSCard<Content: View>: View {
    var padding: CGFloat = DSSpacing.lg
    var cornerRadius: CGFloat = DSRadius.md
    var borderColor: Color = DSColor.border
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DSColor.surface, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
    }
}

/// Hallmark Console hairline-divided grouped panel (1pt rules, zero drop shadows).
struct DSGroupedCard<Content: View>: View {
    var cornerRadius: CGFloat = DSRadius.md
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(DSColor.border, lineWidth: 1)
        )
    }
}

/// Inset hairline divider for rows inside `DSGroupedCard` or `DSGroupedLazyRow`.
struct DSGroupedDivider: View {
    var leadingInset: CGFloat = 16
    var body: some View {
        Rectangle()
            .fill(DSColor.hairline)
            .frame(height: 0.75)
            .padding(.leading, leadingInset)
    }
}

/// Position of a row inside a lazily virtualized Things-3 grouped surface (`LazyVStack(spacing: 0)`).
enum DSGroupedRowPosition {
    case single
    case first
    case middle
    case last

    static func forIndex(_ index: Int, count: Int) -> DSGroupedRowPosition {
        if count <= 1 { return .single }
        if index == 0 { return .first }
        if index == count - 1 { return .last }
        return .middle
    }
}

/// Draws ONLY the outer perimeter rim of a grouped row segment so consecutive rows inside a
/// `LazyVStack(spacing: 0)` fuse into one visually seamless Things-3 card without double seams.
private struct DSGroupedRowPerimeterShape: Shape {
    let position: DSGroupedRowPosition
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let minX = rect.minX + 0.375
        let maxX = rect.maxX - 0.375
        let minY = rect.minY + 0.375
        let maxY = rect.maxY - 0.375
        let r = min(radius, min(rect.width, rect.height) / 2)

        switch position {
        case .single:
            p.addRoundedRect(in: CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY)),
                             cornerSize: CGSize(width: r, height: r), style: .continuous)
        case .first:
            p.move(to: CGPoint(x: minX, y: rect.maxY))
            p.addLine(to: CGPoint(x: minX, y: minY + r))
            p.addArc(center: CGPoint(x: minX + r, y: minY + r), radius: r, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
            p.addLine(to: CGPoint(x: maxX - r, y: minY))
            p.addArc(center: CGPoint(x: maxX - r, y: minY + r), radius: r, startAngle: .degrees(270), endAngle: .degrees(0), clockwise: false)
            p.addLine(to: CGPoint(x: maxX, y: rect.maxY))
        case .middle:
            p.move(to: CGPoint(x: minX, y: rect.minY))
            p.addLine(to: CGPoint(x: minX, y: rect.maxY))
            p.move(to: CGPoint(x: maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: maxX, y: rect.maxY))
        case .last:
            p.move(to: CGPoint(x: minX, y: rect.minY))
            p.addLine(to: CGPoint(x: minX, y: maxY - r))
            p.addArc(center: CGPoint(x: minX + r, y: maxY - r), radius: r, startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
            p.addLine(to: CGPoint(x: maxX - r, y: maxY))
            p.addArc(center: CGPoint(x: maxX - r, y: maxY - r), radius: r, startAngle: .degrees(90), endAngle: .degrees(0), clockwise: true)
            p.addLine(to: CGPoint(x: maxX, y: rect.minY))
        }
        return p
    }
}

/// Lazily virtualizable row container that preserves the exact visual appearance of `DSGroupedCard`
/// (continuous 18pt top/bottom corners, outer 0.75pt perimeter rim, inset 0.75pt hairline dividers)
/// while remaining a direct child of an outer `LazyVStack(spacing: 0)` for O(visible) rendering at 200+ workers.
struct DSGroupedLazyRow<Content: View>: View {
    let position: DSGroupedRowPosition
    var cornerRadius: CGFloat = DSRadius.md
    var dividerInset: CGFloat = 15
    @ViewBuilder let content: () -> Content

    private var topRadius: CGFloat {
        (position == .single || position == .first) ? cornerRadius : 0
    }

    private var bottomRadius: CGFloat {
        (position == .single || position == .last) ? cornerRadius : 0
    }

    var body: some View {
        VStack(spacing: 0) {
            content()
            if position == .first || position == .middle {
                DSGroupedDivider(leadingInset: dividerInset)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            DSColor.surface,
            in: UnevenRoundedRectangle(
                topLeadingRadius: topRadius,
                bottomLeadingRadius: bottomRadius,
                bottomTrailingRadius: bottomRadius,
                topTrailingRadius: topRadius,
                style: .continuous
            )
        )
        .overlay(
            DSGroupedRowPerimeterShape(position: position, radius: cornerRadius)
                .stroke(DSColor.border, lineWidth: 0.75)
        )
    }
}

struct DSSectionHeader: View {
    let title: String
    var trailingText: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DSColor.inkSecondary)
            Spacer(minLength: DSSpacing.sm)
            if let trailingText {
                Text(trailingText)
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundStyle(DSColor.inkMuted)
            }
        }
        .padding(.horizontal, DSSpacing.xxs)
    }
}

/// Compact architectural ledger metric item for unified horizontal summary strips (zero nested boxes).
struct DSLedgerMetric: Identifiable {
    let id: String
    let label: String
    let value: String
    var tone: DSStatusTone = .neutral
}

struct DSLedgerMetricStrip: View {
    let items: [DSLedgerMetric]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                if idx > 0 {
                    Rectangle()
                        .fill(DSColor.border)
                        .frame(width: 1, height: 28)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.label)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(DSColor.inkMuted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Text(item.value)
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(item.tone == .neutral ? DSColor.inkPrimary : item.tone.foreground)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, idx == 0 ? 0 : 10)
            }
        }
    }
}

struct DSStatusPill: View {
    let text: String
    var icon: String? = nil
    let tone: DSStatusTone

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tone.foreground)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(tone.background, in: RoundedRectangle(cornerRadius: DSRadius.xs))
    }
}

struct DSMetricTile: View {
    let title: String
    let value: String
    var subtitle: String? = nil
    var tone: DSStatusTone = .neutral
    var emphasizeValue: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(DSColor.inkSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(value)
                .font((emphasizeValue ? Font.title3 : Font.headline).weight(.bold).monospacedDigit())
                .foregroundStyle(tone == .neutral ? DSColor.inkPrimary : tone.foreground)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if let subtitle {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(DSColor.inkMuted)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, DSSpacing.md)
        .padding(.vertical, 10)
        .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
    }
}

struct DSFilterChip: View {
    let title: String
    var count: Int? = nil
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            DSHaptics.selection()
            action()
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let count {
                    Text("\(count)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .opacity(isSelected ? 0.78 : 0.85)
                }
            }
            .foregroundStyle(isSelected ? DSColor.contrastInk : DSColor.inkSecondary)
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(
                isSelected ? DSColor.contrastFill : DSColor.surface,
                in: RoundedRectangle(cornerRadius: DSRadius.sm)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DSRadius.sm)
                    .strokeBorder(isSelected ? Color.clear : DSColor.border, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
    }
}

enum DSButtonVariant {
    case primary
    case primaryContrast
    case secondary
    case destructive
    case destructiveSoft
    case subtle
    case compactPrimary
    case compactDestructive
    case compactSecondary
}

struct DSActionButtonStyle: ButtonStyle {
    let variant: DSButtonVariant
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(font)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: minHeight)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            )
            .opacity(isEnabled ? (configuration.isPressed ? 0.84 : 1.0) : 0.45)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }

    private var font: Font {
        switch variant {
        case .primary, .primaryContrast, .secondary, .destructive, .destructiveSoft, .subtle:
            return .subheadline.weight(.semibold)
        case .compactPrimary, .compactDestructive, .compactSecondary:
            return .footnote.weight(.semibold)
        }
    }

    private var minHeight: CGFloat {
        switch variant {
        case .primary, .primaryContrast, .secondary, .destructive, .destructiveSoft, .subtle: return 46
        case .compactPrimary, .compactDestructive, .compactSecondary: return 36
        }
    }

    private var horizontalPadding: CGFloat {
        switch variant {
        case .primary, .primaryContrast, .secondary, .destructive, .destructiveSoft, .subtle: return 14
        case .compactPrimary, .compactDestructive, .compactSecondary: return 13
        }
    }

    private var cornerRadius: CGFloat {
        switch variant {
        case .primary, .primaryContrast, .secondary, .destructive, .destructiveSoft, .subtle: return 8
        case .compactPrimary, .compactDestructive, .compactSecondary: return 6
        }
    }

    private var fillsWidth: Bool {
        switch variant {
        case .primary, .primaryContrast, .secondary, .destructive, .destructiveSoft, .subtle: return true
        case .compactPrimary, .compactDestructive, .compactSecondary: return false
        }
    }

    private var foregroundColor: Color {
        switch variant {
        case .primary, .compactPrimary: return DSColor.primaryInk
        case .destructive, .compactDestructive: return .white
        case .primaryContrast: return DSColor.contrastInk
        case .destructiveSoft: return DSColor.destructive
        case .secondary: return DSColor.inkPrimary
        case .compactSecondary: return DSColor.primaryText
        case .subtle: return DSColor.inkPrimary
        }
    }

    private var backgroundColor: Color {
        switch variant {
        case .primary, .compactPrimary: return DSColor.primary
        case .primaryContrast: return DSColor.contrastFill
        case .destructive, .compactDestructive: return DSColor.destructive
        case .destructiveSoft: return DSColor.destructiveBg
        case .secondary: return DSColor.surfaceMuted
        case .compactSecondary: return DSColor.primarySoft
        case .subtle: return DSColor.surfaceMuted
        }
    }

    private var borderColor: Color {
        switch variant {
        case .secondary, .subtle: return DSColor.borderStrong
        case .compactSecondary: return DSColor.primaryBorder
        case .destructiveSoft: return DSColor.destructiveBorder
        default: return .clear
        }
    }

    private var borderWidth: CGFloat {
        switch variant {
        case .secondary, .compactSecondary, .subtle, .destructiveSoft: return 0.5
        default: return 0
        }
    }
}

struct DSBanner: View {
    let icon: String
    let title: String
    var message: String? = nil
    let tone: DSStatusTone
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 0) {
            Capsule()
                .fill(tone.foreground)
                .frame(width: 3.5)
                .padding(.vertical, 10)
                .padding(.leading, 10)

            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(tone.foreground)
                    .padding(.top, 1)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DSColor.inkPrimary)
                    if let message {
                        Text(message)
                            .font(.system(size: 12.5))
                            .foregroundStyle(DSColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 6)

                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(tone.foreground)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(tone.background, in: Capsule())
                        .buttonStyle(.plain)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 13)
            .padding(.vertical, 11)
        }
        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(tone.foreground.opacity(0.24), lineWidth: 0.75)
        )
    }
}

struct DSEmptyState: View {
    let icon: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        DSCard(padding: DSSpacing.xl) {
            VStack(spacing: DSSpacing.md) {
                Image(systemName: icon)
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(DSColor.primaryText)
                    .frame(width: 60, height: 60)
                    .background(DSColor.primarySoft, in: Circle())
                    .accessibilityHidden(true)

                VStack(spacing: 4) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(DSColor.inkPrimary)
                        .multilineTextAlignment(.center)
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(DSColor.inkSecondary)
                        .multilineTextAlignment(.center)
                }

                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(DSActionButtonStyle(variant: .primary))
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Compact Accessible Icon Button (>=44x44pt Touch Target)

enum DSIconButtonTone {
    case stopDestructive
    case editSubtle
    case primarySoft

    var foreground: Color {
        switch self {
        case .stopDestructive: return DSColor.destructive
        case .editSubtle: return DSColor.inkSecondary
        case .primarySoft: return DSColor.primaryText
        }
    }

    var background: Color {
        switch self {
        case .stopDestructive: return DSColor.destructiveBg
        case .editSubtle: return DSColor.surfaceMuted
        case .primarySoft: return DSColor.primarySoft
        }
    }

    var border: Color {
        switch self {
        case .stopDestructive: return DSColor.destructiveBorder
        case .editSubtle: return .clear
        case .primarySoft: return DSColor.primaryBorder
        }
    }
}

struct DSIconButton: View {
    let systemName: String
    let accessibilityLabelText: String
    let tone: DSIconButtonTone
    var size: CGFloat = 34
    let action: () -> Void

    var body: some View {
        Button {
            DSHaptics.impactLight()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: size >= 40 ? 14 : 12, weight: .bold))
                .foregroundStyle(tone.foreground)
                .frame(width: size, height: size)
                .background(tone.background, in: Circle())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabelText)
    }
}

// MARK: - Pure Native SwiftUI Time Dropdowns (Full-Day Chronological, Overlap-Aware, Exact-Minute Capable)

/// Occupied attendance interval used to filter unavailable overlapping start/end options.
/// - For completed sessions `[startMinute, endMinute]`, new start times strictly after `endMinute`
///   (`endMinute + 1`, with regular 5-minute grid starting at the next multiple of 5) are offered in dropdowns,
///   while existing contiguous sessions (`end == nextStart`) remain valid and preserved untouched.
/// - For active sessions `[startMinute, 1440)`, times from `startMinute` onward are blocked while
///   earlier gaps before `startMinute` remain fully available for completed sessions.
struct DSBlockedTimeInterval: Equatable {
    let startMinute: Int
    let endMinute: Int
    let isActive: Bool

    init(startMinute: Int, endMinute: Int, isActive: Bool = false) {
        self.startMinute = startMinute
        self.endMinute = endMinute
        self.isActive = isActive
    }

    static func from(sessions: [AttendanceSession], excludingSessionId: UUID? = nil) -> [DSBlockedTimeInterval] {
        sessions.compactMap { s in
            guard !s.isDeleted, s.id != excludingSessionId, let st = s.startMinute else { return nil }
            if s.state == .active {
                return DSBlockedTimeInterval(startMinute: st, endMinute: 1440, isActive: true)
            }
            if let en = s.endMinute, en > st {
                return DSBlockedTimeInterval(startMinute: st, endMinute: en, isActive: false)
            }
            return nil
        }.sorted { $0.startMinute < $1.startMinute }
    }
}

/// Shared 5-minute step catalog (`00, 05, 10, ..., 55`) and exact-minute availability helpers
/// grouped cleanly by hour in chronological order (`00h..23h`).
enum DSTimeMenuCatalog {
    static let fiveMinuteSteps = [0, 5, 10, 15, 20, 25, 30, 35, 40, 45, 50, 55]

    static func isStartAvailable(_ minute: Int, blocked: [DSBlockedTimeInterval]) -> Bool {
        guard minute >= 0 && minute <= 23 * 60 + 59 else { return false }
        for b in blocked {
            if b.isActive {
                if minute >= b.startMinute { return false }
            } else {
                // Completed session [start, end]: times inside or equal to end are blocked for new starts
                // so after 07:00–11:00, available starts begin at 11:01 (and 11:05 on the 5-minute grid).
                if minute >= b.startMinute && minute <= b.endMinute { return false }
            }
        }
        return true
    }

    static func nextBlockedStart(after startMinute: Int, blocked: [DSBlockedTimeInterval]) -> Int? {
        blocked.filter { $0.startMinute > startMinute }.map(\.startMinute).min()
    }

    static func maxEndBeforeNextSession(after startMinute: Int, blocked: [DSBlockedTimeInterval]) -> Int {
        if let nextStart = nextBlockedStart(after: startMinute, blocked: blocked) {
            return min(nextStart, 23 * 60 + 59)
        }
        return 23 * 60 + 59
    }

    static func validStartMinutes(forHour hour: Int, minMinute: Int, maxMinute: Int, blocked: [DSBlockedTimeInterval]) -> [Int] {
        fiveMinuteSteps.compactMap { m in
            let total = hour * 60 + m
            guard total >= minMinute && total <= maxMinute && total <= 23 * 60 + 55 else { return nil }
            guard isStartAvailable(total, blocked: blocked) else { return nil }
            return total
        }
    }

    static func validEndMinutes(forHour hour: Int, startMinute: Int, maxMinute: Int, blocked: [DSBlockedTimeInterval]) -> [Int] {
        let upper = min(maxMinute, maxEndBeforeNextSession(after: startMinute, blocked: blocked))
        return fiveMinuteSteps.compactMap { m in
            let total = hour * 60 + m
            guard total > startMinute && total <= upper && total <= 23 * 60 + 55 else { return nil }
            return total
        }
    }

    static func validStartHours(minMinute: Int, maxMinute: Int, blocked: [DSBlockedTimeInterval]) -> [Int] {
        (0...23).filter { !validStartMinutes(forHour: $0, minMinute: minMinute, maxMinute: maxMinute, blocked: blocked).isEmpty }
    }

    static func validEndHours(startMinute: Int, maxMinute: Int, blocked: [DSBlockedTimeInterval]) -> [Int] {
        (0...23).filter { !validEndMinutes(forHour: $0, startMinute: startMinute, maxMinute: maxMinute, blocked: blocked).isEmpty }
    }

    static func validExactStartMinutes(forHour hour: Int, minMinute: Int, maxMinute: Int, blocked: [DSBlockedTimeInterval]) -> [Int] {
        (0...59).compactMap { m in
            let total = hour * 60 + m
            guard total >= minMinute && total <= maxMinute && total <= 23 * 60 + 59 else { return nil }
            guard isStartAvailable(total, blocked: blocked) else { return nil }
            return total
        }
    }

    static func validExactEndMinutes(forHour hour: Int, startMinute: Int, maxMinute: Int, blocked: [DSBlockedTimeInterval]) -> [Int] {
        let upper = min(maxMinute, maxEndBeforeNextSession(after: startMinute, blocked: blocked))
        return (0...59).compactMap { m in
            let total = hour * 60 + m
            guard total > startMinute && total <= upper && total <= 23 * 60 + 59 else { return nil }
            return total
        }
    }
}

/// Compact two-column native wheel time picker sheet (Hours 00–23 + Minutes 00..55 or explicit exact 00..59).
/// Defaults strictly to 5-minute increments (`00, 05, ..., 55`) for all new selections; `Phút lẻ` is ALWAYS
/// an explicit operator choice (never auto-enabled merely because the clock or current value is non-5-minute).
private struct DSTwoColumnTimePickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let initialMinute: Int
    let existingExactMinute: Int?
    let allowActive: Bool
    let isCurrentlyActive: Bool
    let quickCurrentMinute: Int?
    let quickSuggestedMinute: Int?
    let fiveMinuteProvider: (Int) -> [Int]
    let exactMinuteProvider: (Int) -> [Int]
    let onSelectActive: (() -> Void)?
    let onSelectCurrentTime: ((Int) -> Void)?
    let onCommitMinute: (Int) -> Void

    @State private var selectedHour: Int = 7
    @State private var selectedMinuteInHour: Int = 0
    @State private var useExactMinutes: Bool = false

    private var activeProvider: (Int) -> [Int] {
        useExactMinutes ? exactMinuteProvider : fiveMinuteProvider
    }

    private var availableHours: [Int] {
        (0...23).filter { !activeProvider($0).isEmpty }
    }

    private var hasExactOnlyFallback: Bool {
        !useExactMinutes && availableHours.isEmpty && (0...23).contains { !exactMinuteProvider($0).isEmpty }
    }

    private var availableMinutesInSelectedHour: [Int] {
        activeProvider(selectedHour).map { $0 % 60 }
    }

    private func snapMinuteToNearestValid(in hour: Int, preferredMinute: Int) -> Int {
        let valid = activeProvider(hour).map { $0 % 60 }
        if valid.contains(preferredMinute) { return preferredMinute }
        return valid.min(by: { abs($0 - preferredMinute) < abs($1 - preferredMinute) }) ?? (valid.first ?? 0)
    }

    private func enableExactModeExplicitly(focusMinute: Int? = nil) {
        useExactMinutes = true
        let exactHours = (0...23).filter { !exactMinuteProvider($0).isEmpty }
        let target = focusMinute ?? (selectedHour * 60 + selectedMinuteInHour)
        let targetH = min(max(target / 60, 0), 23)
        let targetM = min(max(target % 60, 0), 59)
        if exactHours.contains(targetH) {
            selectedHour = targetH
            selectedMinuteInHour = snapMinuteToNearestValid(in: targetH, preferredMinute: targetM)
        } else if let nearestH = exactHours.min(by: { abs($0 - targetH) < abs($1 - targetH) }) {
            selectedHour = nearestH
            selectedMinuteInHour = snapMinuteToNearestValid(in: nearestH, preferredMinute: targetM)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: DSSpacing.sm) {
                // Connected shortcut rail (Đang làm / Gợi ý / Hiện tại) + explicit Phút lẻ toggle
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if allowActive || quickSuggestedMinute != nil || quickCurrentMinute != nil {
                            HStack(spacing: 2) {
                                if allowActive, let onSelectActive {
                                    Button {
                                        DSHaptics.selection()
                                        onSelectActive()
                                        dismiss()
                                    } label: {
                                        Text("Đang làm")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(isCurrentlyActive ? Color.white : DSColor.success)
                                            .padding(.horizontal, 11)
                                            .frame(minHeight: 34)
                                            .background(isCurrentlyActive ? DSColor.success : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                                    }
                                    .buttonStyle(.plain)
                                }

                                if let sug = quickSuggestedMinute {
                                    Button {
                                        DSHaptics.selection()
                                        let h = sug / 60
                                        let m = sug % 60
                                        if availableHours.contains(h) {
                                            selectedHour = h
                                            selectedMinuteInHour = snapMinuteToNearestValid(in: h, preferredMinute: m)
                                        }
                                    } label: {
                                        Text("Gợi ý \(MinuteFormatter.formatClockColon(sug))")
                                            .font(.footnote.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(DSColor.inkPrimary)
                                            .padding(.horizontal, 11)
                                            .frame(minHeight: 34)
                                            .background(DSColor.surface, in: RoundedRectangle(cornerRadius: 8))
                                    }
                                    .buttonStyle(.plain)
                                }

                                if let cur = quickCurrentMinute, cur != quickSuggestedMinute {
                                    Button {
                                        DSHaptics.selection()
                                        if let onSelectCurrentTime {
                                            onSelectCurrentTime(cur)
                                        } else {
                                            onCommitMinute(cur)
                                        }
                                        dismiss()
                                    } label: {
                                        Text("Hiện tại \(MinuteFormatter.formatClockColon(cur))")
                                            .font(.footnote.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(DSColor.primaryText)
                                            .padding(.horizontal, 11)
                                            .frame(minHeight: 34)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(3)
                            .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 10))
                        }

                        Button {
                            DSHaptics.selection()
                            if useExactMinutes {
                                useExactMinutes = false
                                let hours = availableHours
                                if !hours.contains(selectedHour), let nearest = hours.min(by: { abs($0 - selectedHour) < abs($1 - selectedHour) }) {
                                    selectedHour = nearest
                                }
                                selectedMinuteInHour = snapMinuteToNearestValid(in: selectedHour, preferredMinute: selectedMinuteInHour)
                            } else {
                                enableExactModeExplicitly(focusMinute: existingExactMinute)
                            }
                        } label: {
                            Label("Phút lẻ", systemImage: useExactMinutes ? "checkmark.circle.fill" : "dial.low")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(useExactMinutes ? Color.white : DSColor.inkSecondary)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 36)
                                .background(useExactMinutes ? DSColor.primary : DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, DSSpacing.lg)
                    .padding(.top, 4)
                }

                if let preserved = existingExactMinute, preserved % 5 != 0, !useExactMinutes {
                    HStack(spacing: 8) {
                        Text("Đang giữ mốc phút lẻ \(MinuteFormatter.formatClockColon(preserved))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(DSColor.inkSecondary)
                        Spacer()
                        Button("Chỉnh phút lẻ") {
                            DSHaptics.selection()
                            enableExactModeExplicitly(focusMinute: preserved)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DSColor.primaryText)
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, DSSpacing.lg)
                }

                if availableHours.isEmpty {
                    VStack(spacing: DSSpacing.sm) {
                        Text(hasExactOnlyFallback
                             ? "Không còn mốc chia hết cho 5 phù hợp trong khung giờ này."
                             : "Không còn khung giờ trống phù hợp trong ngày.")
                            .font(.subheadline)
                            .foregroundStyle(DSColor.inkSecondary)
                            .multilineTextAlignment(.center)
                        if hasExactOnlyFallback {
                            Button("Bật Phút lẻ để chọn chính xác") {
                                DSHaptics.selection()
                                enableExactModeExplicitly(focusMinute: initialMinute)
                            }
                            .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                        }
                    }
                    .padding()
                } else {
                    HStack(spacing: 0) {
                        Picker("Giờ", selection: $selectedHour) {
                            ForEach(availableHours, id: \.self) { h in
                                Text(String(format: "%02d giờ", h))
                                    .monospacedDigit()
                                    .tag(h)
                            }
                        }
                        .pickerStyle(.wheel)
                        .onChange(of: selectedHour) { _, newHour in
                            selectedMinuteInHour = snapMinuteToNearestValid(in: newHour, preferredMinute: selectedMinuteInHour)
                        }

                        Picker("Phút", selection: $selectedMinuteInHour) {
                            ForEach(availableMinutesInSelectedHour, id: \.self) { m in
                                Text(String(format: "%02d phút", m))
                                    .monospacedDigit()
                                    .tag(m)
                            }
                        }
                        .pickerStyle(.wheel)
                    }
                    .frame(height: 192)
                    .padding(.horizontal, DSSpacing.md)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                    }
                    .accessibilityLabel("Hủy")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        DSHaptics.selection()
                        onCommitMinute(selectedHour * 60 + selectedMinuteInHour)
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.subheadline.weight(.bold))
                    }
                    .disabled(availableHours.isEmpty || !availableMinutesInSelectedHour.contains(selectedMinuteInHour))
                    .accessibilityLabel("Chọn giờ")
                }
            }
            .onAppear {
                // ALWAYS default to 5-minute increments (`00, 05, ..., 55`).
                // Never auto-enable `Phút lẻ` from clock time or non-5-minute initial value.
                useExactMinutes = false
                let initH = min(max(initialMinute / 60, 0), 23)
                let initM = min(max(initialMinute % 60, 0), 59)
                let hours = availableHours
                if hours.contains(initH) {
                    selectedHour = initH
                    selectedMinuteInHour = snapMinuteToNearestValid(in: initH, preferredMinute: initM)
                } else if let nearestH = hours.min(by: { abs($0 - initH) < abs($1 - initH) }) {
                    selectedHour = nearestH
                    selectedMinuteInHour = snapMinuteToNearestValid(in: nearestH, preferredMinute: initM)
                }
            }
        }
        .presentationDetents([.height(340)])
    }
}

/// Pure native SwiftUI tappable time selector opening a compact two-column wheel picker (Hours 00–23 + Minutes 00..55).
/// Preserves exact untouched timestamps (`08:03`, `10:08`) verbatim and supports 1-tap `Giờ hiện tại` & `Phút lẻ`.
struct DSTimeMinuteDropdown: View {
    let title: String
    @Binding var minute: Int
    var minMinute: Int = 0
    var maxMinute: Int = 23 * 60 + 55
    var blockedIntervals: [DSBlockedTimeInterval] = []
    var quickCurrentMinute: Int? = nil
    var quickSuggestedMinute: Int? = nil
    var isCurrentTimeLive: Bool = false
    var onSelectCurrentTime: (() -> Void)? = nil
    var onUserChanged: (() -> Void)? = nil

    @State private var showPicker = false

    private var clampedMax: Int { min(max(maxMinute, minMinute), 23 * 60 + 55) }
    private var exactClampedMax: Int { min(max(maxMinute, minMinute), 23 * 60 + 59) }

    private var validQuickCurrent: Int? {
        guard let cur = quickCurrentMinute, cur >= minMinute && cur <= 23 * 60 + 59 else { return nil }
        guard DSTimeMenuCatalog.isStartAvailable(cur, blocked: blockedIntervals) else { return nil }
        return cur
    }

    private var validQuickSuggested: Int? {
        guard let sug = quickSuggestedMinute, sug >= minMinute && sug <= exactClampedMax else { return nil }
        guard DSTimeMenuCatalog.isStartAvailable(sug, blocked: blockedIntervals) else { return nil }
        return sug
    }

    var body: some View {
        HStack(spacing: DSSpacing.sm) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(DSColor.inkPrimary)

            Spacer(minLength: 8)

            Button {
                DSHaptics.selection()
                showPicker = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "clock")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DSColor.primaryText)
                    Text(MinuteFormatter.formatClockColon(minute))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(DSColor.inkPrimary)
                    if isCurrentTimeLive {
                        Text("Hiện tại")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(DSColor.primaryText)
                    }
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(DSColor.inkSecondary)
                }
                .padding(.horizontal, 12)
                .frame(minWidth: 112, minHeight: 42)
                .background(DSColor.primarySoft.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(DSColor.primary.opacity(0.32), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title): \(MinuteFormatter.formatClockColon(minute))")
        }
        .sheet(isPresented: $showPicker) {
            DSTwoColumnTimePickerSheet(
                title: title,
                initialMinute: minute,
                existingExactMinute: (minute % 5 != 0 && !isCurrentTimeLive) ? minute : nil,
                allowActive: false,
                isCurrentlyActive: false,
                quickCurrentMinute: validQuickCurrent,
                quickSuggestedMinute: validQuickSuggested,
                fiveMinuteProvider: { hour in
                    DSTimeMenuCatalog.validStartMinutes(
                        forHour: hour,
                        minMinute: minMinute,
                        maxMinute: clampedMax,
                        blocked: blockedIntervals
                    )
                },
                exactMinuteProvider: { hour in
                    DSTimeMenuCatalog.validExactStartMinutes(
                        forHour: hour,
                        minMinute: minMinute,
                        maxMinute: exactClampedMax,
                        blocked: blockedIntervals
                    )
                },
                onSelectActive: nil,
                onSelectCurrentTime: { cur in
                    let changed = (cur != minute) || !isCurrentTimeLive
                    minute = cur
                    if changed {
                        if let onSelectCurrentTime {
                            onSelectCurrentTime()
                        } else {
                            onUserChanged?()
                        }
                    }
                },
                onCommitMinute: { picked in
                    if picked != minute {
                        minute = picked
                        onUserChanged?()
                    }
                }
            )
        }
    }
}

/// Pure native SwiftUI unified `Giờ ra` selector opening a compact two-column wheel picker
/// with 1-tap `Đang làm` (when valid), `Giờ hiện tại`, and `Phút lẻ` support.
struct DSEndTimeDropdown: View {
    let title: String
    @Binding var endMinute: Int?
    let startMinute: Int
    var maxMinute: Int = 23 * 60 + 55
    var blockedIntervals: [DSBlockedTimeInterval] = []
    var allowActiveOption: Bool = true
    var quickCurrentMinute: Int? = nil
    var quickSuggestedMinute: Int? = nil
    var onUserChanged: (() -> Void)? = nil

    @State private var showPicker = false

    private var canSelectActive: Bool {
        allowActiveOption && DSTimeMenuCatalog.nextBlockedStart(after: startMinute, blocked: blockedIntervals) == nil
    }

    private var effectiveUpperBound: Int {
        min(min(maxMinute, 23 * 60 + 59), DSTimeMenuCatalog.maxEndBeforeNextSession(after: startMinute, blocked: blockedIntervals))
    }

    private var validQuickCurrent: Int? {
        guard let cur = quickCurrentMinute, cur > startMinute && cur <= effectiveUpperBound else { return nil }
        return cur
    }

    private var validQuickSuggested: Int? {
        guard let sug = quickSuggestedMinute, sug > startMinute && sug <= effectiveUpperBound else { return nil }
        return sug
    }

    private var isActive: Bool { endMinute == nil }

    var body: some View {
        HStack(spacing: DSSpacing.sm) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(DSColor.inkPrimary)

            Spacer(minLength: 8)

            Button {
                DSHaptics.selection()
                showPicker = true
            } label: {
                HStack(spacing: 6) {
                    if let concrete = endMinute {
                        Image(systemName: "clock.badge.checkmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DSColor.primaryText)
                        Text(MinuteFormatter.formatClockColon(concrete))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(DSColor.inkPrimary)
                    } else {
                        Circle()
                            .fill(DSColor.success)
                            .frame(width: 8, height: 8)
                        Text("Đang làm")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(DSColor.success)
                    }
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(isActive ? DSColor.success : DSColor.inkSecondary)
                }
                .padding(.horizontal, 12)
                .frame(minWidth: 112, minHeight: 42)
                .background(
                    isActive ? DSColor.successBg : DSColor.primarySoft.opacity(0.65),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isActive ? DSColor.success.opacity(0.42) : DSColor.primary.opacity(0.32), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title): \(endMinute.map { MinuteFormatter.formatClockColon($0) } ?? "Đang làm")")
        }
        .sheet(isPresented: $showPicker) {
            let safeFiveFallback: Int = {
                if let sug = validQuickSuggested { return sug }
                if let cur = validQuickCurrent {
                    return MinuteFormatter.safeSuggestedCheckoutMinute(
                        fromMinute: cur,
                        startMinute: startMinute,
                        maxAllowedMinute: min(effectiveUpperBound, 23 * 60 + 55)
                    )
                }
                let target = min(startMinute + 60, min(effectiveUpperBound, 23 * 60 + 55))
                return (target / 5) * 5
            }()
            let initialConcrete = endMinute ?? safeFiveFallback
            DSTwoColumnTimePickerSheet(
                title: title,
                initialMinute: initialConcrete,
                existingExactMinute: (endMinute.map { $0 % 5 != 0 } ?? false) ? endMinute : nil,
                allowActive: canSelectActive,
                isCurrentlyActive: isActive,
                quickCurrentMinute: validQuickCurrent,
                quickSuggestedMinute: validQuickSuggested,
                fiveMinuteProvider: { hour in
                    DSTimeMenuCatalog.validEndMinutes(
                        forHour: hour,
                        startMinute: startMinute,
                        maxMinute: maxMinute,
                        blocked: blockedIntervals
                    )
                },
                exactMinuteProvider: { hour in
                    DSTimeMenuCatalog.validExactEndMinutes(
                        forHour: hour,
                        startMinute: startMinute,
                        maxMinute: min(maxMinute, 23 * 60 + 59),
                        blocked: blockedIntervals
                    )
                },
                onSelectActive: {
                    if endMinute != nil {
                        endMinute = nil
                        onUserChanged?()
                    }
                },
                onSelectCurrentTime: { cur in
                    if endMinute != cur {
                        endMinute = cur
                        onUserChanged?()
                    }
                },
                onCommitMinute: { picked in
                    if endMinute != picked {
                        endMinute = picked
                        onUserChanged?()
                    }
                }
            )
        }
    }
}

/// Compact editable attendance date row preventing future dates and allowing 1-tap previous/next day or calendar selection.
struct DSDateSelectorRow: View {
    let title: String
    @Binding var workDate: WorkDate

    private var today: WorkDate { .today() }

    var body: some View {
        HStack(spacing: DSSpacing.sm) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DSColor.inkPrimary)

            Spacer(minLength: 4)

            Button {
                DSHaptics.selection()
                workDate = workDate.addingDays(-1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(DSColor.primaryText)
                    .frame(width: 34, height: 34)
                    .background(DSColor.primarySoft, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Ngày trước")

            DatePicker(
                title,
                selection: Binding(
                    get: { workDate.toStartOfDayDate() },
                    set: {
                        let picked = WorkDate(date: $0)
                        workDate = min(picked, today)
                    }
                ),
                in: ...Date(),
                displayedComponents: .date
            )
            .labelsHidden()
            .datePickerStyle(.compact)
            .environment(\.locale, Locale(identifier: "vi_VN"))

            Button {
                guard workDate < today else { return }
                DSHaptics.selection()
                workDate = min(workDate.addingDays(1), today)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(workDate < today ? DSColor.primaryText : DSColor.inkMuted.opacity(0.4))
                    .frame(width: 34, height: 34)
                    .background(workDate < today ? DSColor.primarySoft : DSColor.surfaceMuted, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(workDate >= today)
            .accessibilityLabel("Ngày sau")
        }
    }
}

/// Floors a `Date` to the nearest 5-minute increment in `Asia/Ho_Chi_Minh` (never advancing into the future).
func floorToFiveMinuteIncrement(_ date: Date) -> Date {
    let day = WorkDate(date: date)
    let min = MinuteFormatter.minuteOfDay(from: date)
    let floored = (min / 5) * 5
    return day.toStartOfDayDate().addingTimeInterval(TimeInterval(floored * 60))
}

func flooredFiveMinute(from date: Date = Date()) -> Int {
    (MinuteFormatter.minuteOfDay(from: date) / 5) * 5
}

// MARK: - Calm Native Header with Quiet Site Switcher & Translucent Floating Glass Dock

/// Calm, consumer-grade native iOS screen header matching the approved `Chấm công` prototype:
/// Bold left-aligned screen title + quiet `Trịnh Xá ▾` Site switcher capsule + sync & settings circles.
struct DSNativeScreenHeader<ExtraTrailing: View>: View {
    @EnvironmentObject private var store: AppStore
    let title: String
    let onOpenSettings: () -> Void
    @ViewBuilder let extraTrailing: () -> ExtraTrailing

    init(
        title: String,
        onOpenSettings: @escaping () -> Void,
        @ViewBuilder extraTrailing: @escaping () -> ExtraTrailing = { EmptyView() }
    ) {
        self.title = title
        self.onOpenSettings = onOpenSettings
        self.extraTrailing = extraTrailing
    }

    var body: some View {
        let sites = VietnameseSearch.searchSites(query: "", in: store.db.sites)
        HStack(alignment: .center, spacing: 8) {
            Text(title)
                .font(.system(size: 30, weight: .bold))
                .tracking(-0.6)
                .foregroundStyle(DSColor.inkPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Spacer(minLength: 6)

            extraTrailing()

            // Quiet Site selector capsule (1-tap switching across all active Sites)
            Menu {
                ForEach(sites) { site in
                    Button {
                        DSHaptics.selection()
                        store.setDefaultSite(id: site.id)
                        store.showToast("Đã chuyển sang Site: \(site.name)")
                    } label: {
                        if site.id == store.resolvedDefaultSiteId {
                            Label(site.name, systemImage: "checkmark")
                        } else {
                            Text(site.name)
                        }
                    }
                }
                Divider()
                Button {
                    onOpenSettings()
                } label: {
                    Label("Quản lý Site & Cài đặt", systemImage: "gearshape")
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DSColor.primary)
                        .accessibilityHidden(true)
                    Text(store.activeSiteName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(DSColor.inkPrimary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(DSColor.inkMuted)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 11)
                .frame(minHeight: 34)
                .background(DSColor.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(DSColor.border, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Site đang làm việc: \(store.activeSiteName). Chạm để đổi Site.")

            // Live Sync circular button
            Button {
                if store.auth.isPaired {
                    DSHaptics.impactLight()
                    Task { await store.syncNow() }
                } else {
                    onOpenSettings()
                }
            } label: {
                ZStack(alignment: .topTrailing) {
                    Group {
                        if store.isSyncing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: syncIconName)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(syncColor)
                        }
                    }
                    .frame(width: 34, height: 34)
                    .background(DSColor.surface, in: Circle())
                    .overlay(Circle().strokeBorder(DSColor.border, lineWidth: 0.75))

                    if store.unresolvedConflictsCount > 0 {
                        Text("\(store.unresolvedConflictsCount)")
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(DSColor.destructive, in: Capsule())
                            .offset(x: 3, y: -3)
                    } else if store.pendingChangesCount > 0 {
                        Text("\(store.pendingChangesCount)")
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(DSColor.warning, in: Capsule())
                            .offset(x: 3, y: -3)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(syncAccessibilityLabel)

            // Settings gear circular button
            Button {
                DSHaptics.impactLight()
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(DSColor.inkSecondary)
                    .frame(width: 34, height: 34)
                    .background(DSColor.surface, in: Circle())
                    .overlay(Circle().strokeBorder(DSColor.border, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cài đặt")
        }
    }

    private var syncAccessibilityLabel: String {
        if store.unresolvedConflictsCount > 0 {
            return "Có \(store.unresolvedConflictsCount) mục cần kiểm tra đồng bộ"
        }
        if store.pendingChangesCount > 0 {
            return "Đang chờ lưu lên máy chủ \(store.pendingChangesCount) thay đổi"
        }
        return store.auth.isPaired ? "Đồng bộ dữ liệu" : "Mở cài đặt kết nối"
    }

    private var syncIconName: String {
        switch store.syncState {
        case .offline: return "wifi.slash"
        case .conflicted, .unauthorized, .failedPermanent: return "exclamationmark.triangle.fill"
        case .failedRetryScheduled: return "arrow.clockwise.circle.fill"
        case .pending: return "arrow.triangle.2.circlepath.circle.fill"
        case .syncing: return "arrow.triangle.2.circlepath"
        case .idle:
            return store.auth.isPaired ? "checkmark.icloud.fill" : "icloud.slash"
        }
    }

    private var syncColor: Color {
        switch store.syncState {
        case .offline: return DSColor.inkMuted
        case .conflicted, .unauthorized, .failedPermanent: return DSColor.destructive
        case .failedRetryScheduled, .pending: return DSColor.warning
        case .syncing: return DSColor.primary
        case .idle:
            return store.auth.isPaired ? DSColor.success : DSColor.inkMuted
        }
    }
}

/// Sticky top command header for the Attendance screen (v2.10.1 — Gemini Mineral & Marine).
/// Replaces the oversized scrolling "Chấm công" title and bottom floating dock with a compact
/// 2-row sticky top bar: Row 1 holds Site switcher + Sync + Settings; Row 2 pins equal-width
/// 44pt `+ Vào ca` and `■ Ra ca (N)` controls permanently visible while scrolling without
/// ever overlapping the bottom tab bar or final attendance row.
struct DSAttendanceTopBar: View {
    @EnvironmentObject private var store: AppStore
    let activeCount: Int
    let canOpenCheckOut: Bool
    let onCheckIn: () -> Void
    let onCheckOut: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        let sites = VietnameseSearch.searchSites(query: "", in: store.db.sites)
        VStack(spacing: 8) {
            // Row 1: Site selector on left; Sync & Settings utility circles on right
            HStack(spacing: 8) {
                Menu {
                    ForEach(sites) { site in
                        Button {
                            DSHaptics.selection()
                            store.setDefaultSite(id: site.id)
                            store.showToast("Đã chuyển sang Site: \(site.name)")
                        } label: {
                            if site.id == store.resolvedDefaultSiteId {
                                Label(site.name, systemImage: "checkmark")
                            } else {
                                Text(site.name)
                            }
                        }
                    }
                    Divider()
                    Button {
                        onOpenSettings()
                    } label: {
                        Label("Quản lý Site & Cài đặt", systemImage: "gearshape")
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "mappin.and.ellipse")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DSColor.primaryText)
                            .accessibilityHidden(true)
                        Text(store.activeSiteName)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(DSColor.inkPrimary)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(DSColor.inkMuted)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 11)
                    .frame(minHeight: 34)
                    .background(DSColor.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(DSColor.border, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Site đang làm việc: \(store.activeSiteName). Chạm để đổi Site.")

                Spacer(minLength: 6)

                Button {
                    if store.auth.isPaired {
                        DSHaptics.impactLight()
                        Task { await store.syncNow() }
                    } else {
                        onOpenSettings()
                    }
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if store.isSyncing {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: syncIconName)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(syncColor)
                            }
                        }
                        .frame(width: 34, height: 34)
                        .background(DSColor.surface, in: Circle())
                        .overlay(Circle().strokeBorder(DSColor.border, lineWidth: 0.75))

                        if store.unresolvedConflictsCount > 0 {
                            Text("\(store.unresolvedConflictsCount)")
                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(DSColor.destructive, in: Capsule())
                                .offset(x: 3, y: -3)
                        } else if store.pendingChangesCount > 0 {
                            Text("\(store.pendingChangesCount)")
                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(DSColor.warning, in: Capsule())
                                .offset(x: 3, y: -3)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(syncAccessibilityLabel)

                Button {
                    DSHaptics.impactLight()
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(DSColor.inkSecondary)
                        .frame(width: 34, height: 34)
                        .background(DSColor.surface, in: Circle())
                        .overlay(Circle().strokeBorder(DSColor.border, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cài đặt")
            }

            // Row 2: Permanently accessible primary attendance actions (`+ Vào ca` & `■ Ra ca (N)`)
            HStack(spacing: 10) {
                Button {
                    DSHaptics.impactLight()
                    onCheckIn()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.system(size: 13.5, weight: .bold))
                        Text("Vào ca")
                            .font(.system(size: 14.5, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(DSColor.primaryInk)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(DSColor.primary, in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Vào ca")

                Button {
                    guard canOpenCheckOut else { return }
                    DSHaptics.selection()
                    onCheckOut()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10.5, weight: .bold))
                        Text("Ra ca (\(activeCount))")
                            .font(.system(size: 14.5, weight: .semibold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(canOpenCheckOut ? DSColor.destructive : DSColor.inkMuted)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
                            .fill(canOpenCheckOut ? DSColor.destructiveBg : DSColor.surfaceMuted)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
                            .strokeBorder(
                                canOpenCheckOut ? DSColor.destructiveBorder : DSColor.borderStrong,
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canOpenCheckOut)
                .accessibilityLabel("Ra ca (\(activeCount) người đang làm)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .background(DSColor.canvas.ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(DSColor.hairline)
                .frame(height: 1)
        }
    }

    private var syncAccessibilityLabel: String {
        if store.unresolvedConflictsCount > 0 {
            return "Có \(store.unresolvedConflictsCount) mục cần kiểm tra đồng bộ"
        }
        if store.pendingChangesCount > 0 {
            return "Đang chờ lưu lên máy chủ \(store.pendingChangesCount) thay đổi"
        }
        return store.auth.isPaired ? "Đồng bộ dữ liệu" : "Mở cài đặt kết nối"
    }

    private var syncIconName: String {
        switch store.syncState {
        case .offline: return "wifi.slash"
        case .conflicted, .unauthorized, .failedPermanent: return "exclamationmark.triangle.fill"
        case .failedRetryScheduled: return "arrow.clockwise.circle.fill"
        case .pending: return "arrow.triangle.2.circlepath.circle.fill"
        case .syncing: return "arrow.triangle.2.circlepath"
        case .idle:
            return store.auth.isPaired ? "checkmark.icloud.fill" : "icloud.slash"
        }
    }

    private var syncColor: Color {
        switch store.syncState {
        case .offline: return DSColor.inkMuted
        case .conflicted, .unauthorized, .failedPermanent: return DSColor.destructive
        case .failedRetryScheduled, .pending: return DSColor.warning
        case .syncing: return DSColor.primary
        case .idle:
            return store.auth.isPaired ? DSColor.success : DSColor.inkMuted
        }
    }
}

/// Sleek inline search capsule matching the approved native prototype (zero heavy navigation search bar bounce).
struct DSSearchFieldBar: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(DSColor.inkMuted)
                .accessibilityHidden(true)

            TextField(placeholder, text: $text)
                .font(.system(size: 14.5))
                .foregroundStyle(DSColor.inkPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)

            if !text.isEmpty {
                Button {
                    DSHaptics.selection()
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(DSColor.inkMuted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Xóa từ khóa tìm kiếm")
            }
        }
        .padding(.horizontal, 13)
        .frame(minHeight: 40)
        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
                .strokeBorder(DSColor.border, lineWidth: 0.75)
        )
    }
}

/// Prominent, full-width Site switcher bar (retained for modal/secondary contexts).
struct DSActiveSiteBar: View {
    let activeSiteName: String
    let sites: [WorkSite]
    let activeSiteId: UUID?
    let onSelectSite: (WorkSite) -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        Menu {
            ForEach(sites) { site in
                Button {
                    DSHaptics.selection()
                    onSelectSite(site)
                } label: {
                    if site.id == activeSiteId {
                        Label(site.name, systemImage: "checkmark")
                    } else {
                        Text(site.name)
                    }
                }
            }
            Divider()
            Button {
                onOpenSettings()
            } label: {
                Label("Quản lý Site & Cài đặt", systemImage: "gearshape")
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "mappin.and.ellipse")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DSColor.primary)
                    .accessibilityHidden(true)
                Text("Site")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(DSColor.inkMuted)
                Text(activeSiteName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DSColor.inkPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DSColor.inkMuted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 13)
            .frame(minHeight: 40)
            .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
                    .strokeBorder(DSColor.border, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Site đang làm việc: \(activeSiteName). Chạm để đổi Site.")
    }
}

/// Protective top safe-area shield for borderless scroll-first screens (`.toolbar(.hidden, for: .navigationBar)`).
/// Guarantees 100% opaque `DSColor.canvas` behind the system status bar, clock, and Dynamic Island across
/// iOS 17–27 (including iOS 27 Liquid Glass), plus a soft 10pt feather dissolve right below the safe area
/// so scrolling content never visibly collides with system status indicators in Light or Dark Mode.
struct DSTopStatusBarShield: ViewModifier {
    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    DSColor.canvas
                        .frame(height: 1)
                        .background(DSColor.canvas.ignoresSafeArea(edges: .top))
                    LinearGradient(
                        colors: [DSColor.canvas, DSColor.canvas.opacity(0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 10)
                }
                .allowsHitTesting(false)
            }
    }
}

extension View {
    func dsTopStatusBarShield() -> some View {
        modifier(DSTopStatusBarShield())
    }
}

/// Compact independent floating attendance controls (`+ Vào ca` & `■ Ra ca (N)` — Option A).
/// Completely transparent surrounding area (no enclosing glass capsule, background scrim, or decorative shadows)
/// so scrolling content remains unobstructed around the two opaque 44pt capsule buttons above the native tab bar.
struct DSDockedAttendanceActionBar: View {
    let bulkCheckOutCount: Int
    let onCheckIn: () -> Void
    let onCheckOut: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button {
                DSHaptics.impactLight()
                onCheckIn()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                        .font(.system(size: 13.5, weight: .bold))
                    Text("Vào ca")
                        .font(.system(size: 14.5, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundStyle(DSColor.primaryInk)
                .frame(maxWidth: 148)
                .frame(height: 44)
                .background(DSColor.primary, in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Vào ca")

            Button {
                guard bulkCheckOutCount > 0 else { return }
                DSHaptics.selection()
                onCheckOut()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10.5, weight: .bold))
                    Text("Ra ca (\(bulkCheckOutCount))")
                        .font(.system(size: 14.5, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundStyle(bulkCheckOutCount > 0 ? DSColor.destructive : DSColor.inkMuted)
                .frame(maxWidth: 148)
                .frame(height: 44)
                .background(
                    RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
                        .fill(bulkCheckOutCount > 0 ? DSColor.destructiveBg : DSColor.surfaceMuted)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
                        .strokeBorder(
                            bulkCheckOutCount > 0 ? DSColor.destructiveBorder : DSColor.borderStrong,
                            lineWidth: 1
                        )
                )
            }
            .buttonStyle(.plain)
            .disabled(bulkCheckOutCount == 0)
            .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
            .accessibilityLabel("Ra ca (\(bulkCheckOutCount) người đang làm)")
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }
}

// MARK: - Floating Action Button Cluster (Legacy Reference)

struct DSFloatingActionCluster: View {
    let bulkCheckOutCount: Int
    @Binding var isMenuExpanded: Bool
    let onSingleCheckIn: () -> Void
    let onBulkCheckIn: () -> Void
    let onBulkCheckOut: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            if isMenuExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        DSHaptics.selection()
                        isMenuExpanded = false
                        onBulkCheckIn()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "person.2.badge.plus")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DSColor.primaryText)
                                .frame(width: 22)
                            Text("Vào hàng loạt")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DSColor.inkPrimary)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .frame(minWidth: 196, alignment: .leading)
                        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Divider()

                    Button {
                        guard bulkCheckOutCount > 0 else { return }
                        DSHaptics.selection()
                        isMenuExpanded = false
                        onBulkCheckOut()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "stop.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(bulkCheckOutCount > 0 ? DSColor.destructive : DSColor.inkMuted)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Ra hàng loạt (\(bulkCheckOutCount))")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(bulkCheckOutCount > 0 ? DSColor.inkPrimary : DSColor.inkMuted)
                                if bulkCheckOutCount == 0 {
                                    Text("Chưa có người đang làm trong ca này")
                                        .font(.caption2)
                                        .foregroundStyle(DSColor.inkMuted)
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .frame(minWidth: 196, alignment: .leading)
                        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(bulkCheckOutCount == 0)
                }
                .frame(width: 224)
                .padding(8)
                .background(DSColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(DSColor.border, lineWidth: 1)
                )
                .transition(.scale(scale: 0.92, anchor: .bottomTrailing).combined(with: .opacity))
            }

            // Primary Floating Button: Large Circular `+`
            Button {
                DSHaptics.impactLight()
                isMenuExpanded = false
                onSingleCheckIn()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(DSColor.primaryInk)
                    .frame(width: 56, height: 56)
                    .background(DSColor.primary, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Vào ca mới")

            // Secondary Floating Button: Smaller Circular Group-Action Icon Below Primary
            Button {
                DSHaptics.selection()
                withAnimation(.easeOut(duration: 0.18)) {
                    isMenuExpanded.toggle()
                }
            } label: {
                Image(systemName: isMenuExpanded ? "xmark" : "person.2.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isMenuExpanded ? DSColor.contrastInk : DSColor.primaryText)
                    .frame(width: 46, height: 46)
                    .background(isMenuExpanded ? DSColor.contrastFill : DSColor.surface, in: Circle())
                    .overlay(
                        Circle()
                            .strokeBorder(isMenuExpanded ? Color.clear : DSColor.border, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isMenuExpanded ? "Đóng menu hàng loạt" : "Thao tác hàng loạt")
        }
    }
}

// MARK: - Smart Searchable Equipment Picker & Direct Registration Sheet (v2.9.0)

struct DSEquipmentQuickPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    let workerName: String
    let currentWorkerId: UUID?
    let currentEquipmentId: UUID?
    let siteEquipment: [Equipment]
    let occupiedTodayByEquipmentId: [UUID: (holderName: String, sessionId: UUID)]
    let draftSelectedByEquipmentId: [UUID: (workerId: UUID, workerName: String)]
    let allowTransferOccupied: Bool
    let initialSearchText: String
    let initialCustomCodeInput: String
    let initialCustomExpanded: Bool
    let onDraftInputChange: ((String, String, Bool) -> Void)?
    let onSelect: (UUID?) -> Void
    let onCreateOrRestoreCode: (String) -> Result<Equipment, Error>
    let onRequestTransfer: ((Equipment, String) -> Void)?

    @State private var searchText: String
    @State private var customCodeInput: String
    @State private var isCustomCodeExpanded: Bool
    @State private var actionError: String? = nil

    init(
        workerName: String,
        currentWorkerId: UUID? = nil,
        currentEquipmentId: UUID?,
        siteEquipment: [Equipment],
        occupiedTodayByEquipmentId: [UUID: (holderName: String, sessionId: UUID)] = [:],
        draftSelectedByEquipmentId: [UUID: (workerId: UUID, workerName: String)] = [:],
        allowTransferOccupied: Bool = true,
        initialSearchText: String = "",
        initialCustomCodeInput: String = "",
        initialCustomExpanded: Bool = false,
        onDraftInputChange: ((String, String, Bool) -> Void)? = nil,
        onSelect: @escaping (UUID?) -> Void,
        onCreateOrRestoreCode: @escaping (String) -> Result<Equipment, Error>,
        onRequestTransfer: ((Equipment, String) -> Void)? = nil
    ) {
        self.workerName = workerName
        self.currentWorkerId = currentWorkerId
        self.currentEquipmentId = currentEquipmentId
        self.siteEquipment = siteEquipment
        self.occupiedTodayByEquipmentId = occupiedTodayByEquipmentId
        self.draftSelectedByEquipmentId = draftSelectedByEquipmentId
        self.allowTransferOccupied = allowTransferOccupied
        self.initialSearchText = initialSearchText
        self.initialCustomCodeInput = initialCustomCodeInput
        self.initialCustomExpanded = initialCustomExpanded
        self.onDraftInputChange = onDraftInputChange
        self.onSelect = onSelect
        self.onCreateOrRestoreCode = onCreateOrRestoreCode
        self.onRequestTransfer = onRequestTransfer
        _searchText = State(initialValue: initialSearchText)
        _customCodeInput = State(initialValue: initialCustomCodeInput)
        _isCustomCodeExpanded = State(initialValue: initialCustomExpanded)
    }

    private var pickerResult: SmartEquipmentPickerResult {
        EquipmentSuggestionEngine.evaluatePicker(
            query: searchText,
            siteEquipment: siteEquipment,
            occupiedTodayByEquipmentId: occupiedTodayByEquipmentId,
            draftSelectedByEquipmentId: draftSelectedByEquipmentId,
            currentWorkerId: currentWorkerId,
            currentEquipmentId: currentEquipmentId
        )
    }

    private func notifyDraftChange() {
        onDraftInputChange?(searchText, customCodeInput, isCustomCodeExpanded)
    }

    private func commitCodeCreation(_ rawCode: String) {
        actionError = nil
        switch onCreateOrRestoreCode(rawCode) {
        case .success(let eq):
            DSHaptics.success()
            onDraftInputChange?("", "", false)
            onSelect(eq.id)
            dismiss()
        case .failure(let error):
            actionError = error.localizedDescription
        }
    }

    var body: some View {
        let result = pickerResult
        let availableMatches = result.matches.filter {
            switch $0.state {
            case .selectedForCurrentWorker, .available: return true
            default: return false
            }
        }
        let unavailableMatches = result.matches.filter {
            switch $0.state {
            case .selectedInDraftByOther, .occupiedToday, .archivedRestorable: return true
            default: return false
            }
        }

        NavigationStack {
            List {
                if let err = actionError {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(DSColor.destructive)
                    }
                }

                if currentEquipmentId != nil {
                    Section {
                        Button(role: .destructive) {
                            DSHaptics.selection()
                            onDraftInputChange?("", "", false)
                            onSelect(nil)
                            dismiss()
                        } label: {
                            Label("Bỏ chọn mã máy", systemImage: "xmark.circle")
                                .font(.subheadline.weight(.medium))
                        }
                    }
                }

                // 1. Smart Creation Suggestions + Always-Available Custom Code Action
                Section {
                    ForEach(result.creationSuggestions) { suggestion in
                        Button {
                            commitCodeCreation(suggestion.canonicalCode)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.body)
                                    .foregroundStyle(DSColor.primaryText)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(suggestion.displayTitle)
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(DSColor.primaryText)
                                    Text("Tạo mới & gán ngay cho \(workerName)")
                                        .font(.caption)
                                        .foregroundStyle(DSColor.inkSecondary)
                                }
                                Spacer()
                            }
                            .frame(minHeight: 40)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    if isCustomCodeExpanded {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Nhập mã máy tuỳ chỉnh")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DSColor.inkSecondary)
                            HStack(spacing: 8) {
                                TextField("VD: IL36, EX05, CAM12...", text: $customCodeInput)
                                    .textInputAutocapitalization(.characters)
                                    .autocorrectionDisabled()
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .padding(10)
                                    .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .onChange(of: customCodeInput) { _, newValue in
                                        let upper = Equipment.uppercaseInput(newValue)
                                        if upper != newValue { customCodeInput = upper }
                                        actionError = nil
                                        notifyDraftChange()
                                    }
                                Button("Tạo & chọn") {
                                    commitCodeCreation(customCodeInput)
                                }
                                .buttonStyle(DSActionButtonStyle(variant: .compactPrimary))
                                .disabled(customCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                        .padding(.vertical, 4)
                    } else {
                        Button {
                            DSHaptics.selection()
                            if customCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                customCodeInput = result.customCodePrefill
                            }
                            isCustomCodeExpanded = true
                            notifyDraftChange()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "square.and.pencil")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(DSColor.inkSecondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Thêm mã máy tuỳ chỉnh")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DSColor.inkPrimary)
                                    Text("Nhập tiền tố hoặc mã máy mới bất kỳ")
                                        .font(.caption)
                                        .foregroundStyle(DSColor.inkSecondary)
                                }
                                Spacer()
                            }
                            .frame(minHeight: 40)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text(result.creationSuggestions.isEmpty ? "Thêm mã máy mới" : "Gợi ý tạo nhanh & gán ngay")
                        .textCase(nil)
                }

                // 2. Available & Currently Selected Equipment
                Section {
                    if availableMatches.isEmpty {
                        Text(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                             ? "Không còn mã máy trống."
                             : "Không có mã máy trống khớp \"\(searchText.trimmingCharacters(in: .whitespacesAndNewlines))\".")
                            .font(.subheadline)
                            .foregroundStyle(DSColor.inkSecondary)
                    } else {
                        ForEach(availableMatches) { item in
                            let isChosen = item.state == .selectedForCurrentWorker
                            Button {
                                DSHaptics.selection()
                                onDraftInputChange?("", "", false)
                                onSelect(item.equipment.id)
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "camera.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(isChosen ? DSColor.primaryText : DSColor.inkSecondary)
                                    Text(item.equipment.code)
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(DSColor.inkPrimary)
                                    Spacer()
                                    if isChosen {
                                        Text("Đang chọn")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(DSColor.primaryText)
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(DSColor.primaryText)
                                    } else {
                                        Text("Sẵn sàng")
                                            .font(.caption)
                                            .foregroundStyle(DSColor.success)
                                    }
                                }
                                .frame(minHeight: 38)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    Text("Mã máy sẵn sàng (\(availableMatches.count))")
                        .textCase(nil)
                }

                // 3. Occupied Today, Selected in Draft by Another Worker, or Archived (Restorable)
                if !unavailableMatches.isEmpty {
                    Section {
                        ForEach(unavailableMatches) { item in
                            switch item.state {
                            case .selectedInDraftByOther(_, let otherWorkerName):
                                HStack(spacing: 10) {
                                    Image(systemName: "camera.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(DSColor.inkMuted)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.equipment.code)
                                            .font(.subheadline.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(DSColor.inkSecondary)
                                        Text("Đã chọn trong nháp cho \(otherWorkerName)")
                                            .font(.caption)
                                            .foregroundStyle(DSColor.warning)
                                    }
                                    Spacer()
                                }
                                .frame(minHeight: 40)

                            case .occupiedToday(let holderName, _):
                                HStack(spacing: 10) {
                                    Image(systemName: "camera.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(DSColor.warning)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.equipment.code)
                                            .font(.subheadline.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(DSColor.inkPrimary)
                                        Text("Đang bận · \(holderName) giữ hôm nay")
                                            .font(.caption)
                                            .foregroundStyle(DSColor.warning)
                                    }
                                    Spacer()
                                    if allowTransferOccupied, let onRequestTransfer {
                                        Button("Chuyển máy") {
                                            DSHaptics.selection()
                                            dismiss()
                                            onRequestTransfer(item.equipment, holderName)
                                        }
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(DSColor.warning)
                                        .buttonStyle(.bordered)
                                        .tint(DSColor.warning)
                                    }
                                }
                                .frame(minHeight: 42)

                            case .archivedRestorable:
                                HStack(spacing: 10) {
                                    Image(systemName: "arrow.uturn.backward.circle")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DSColor.primaryText)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.equipment.code)
                                            .font(.subheadline.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(DSColor.inkPrimary)
                                        Text("Mã máy đã xóa · Khôi phục & gán ngay")
                                            .font(.caption)
                                            .foregroundStyle(DSColor.inkSecondary)
                                    }
                                    Spacer()
                                    Button("Khôi phục") {
                                        commitCodeCreation(item.equipment.code)
                                    }
                                    .font(.caption.weight(.semibold))
                                    .buttonStyle(.borderedProminent)
                                    .tint(DSColor.primary)
                                }
                                .frame(minHeight: 42)

                            default:
                                EmptyView()
                            }
                        }
                    } header: {
                        Text("Đang sử dụng / đã chọn / đã xóa (\(unavailableMatches.count))")
                            .textCase(nil)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Tìm mã máy hoặc nhập số (VD: 36, IL98)...")
            .onChange(of: searchText) { _, _ in
                actionError = nil
                notifyDraftChange()
            }
            .navigationTitle("Chọn máy · \(workerName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}



