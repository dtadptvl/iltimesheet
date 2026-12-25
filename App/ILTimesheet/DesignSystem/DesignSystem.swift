import SwiftUI
import UIKit
import ILTimesheetCore

// MARK: - Design Tokens (Guided by ui-ux-pro-max MASTER.md + tokens.json)

enum DSSpacing {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 6
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
}

enum DSRadius {
    static let sm: CGFloat = 10
    static let md: CGFloat = 14
    static let lg: CGFloat = 18
    static let pill: CGFloat = 999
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

    // Core Surfaces & Brand
    static let primary = adaptive(light: 0x2563EB, dark: 0x3B82F6)
    static let primaryText = adaptive(light: 0x1D4ED8, dark: 0x60A5FA)
    static let primarySoft = adaptive(light: 0x2563EB, dark: 0x60A5FA, lightAlpha: 0.11, darkAlpha: 0.18)

    static let canvas = adaptive(light: 0xF8FAFC, dark: 0x0B1120)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x151F32)
    static let surfaceMuted = adaptive(light: 0xEFF4FA, dark: 0x1E2B42)
    static let border = adaptive(light: 0xE2E8F0, dark: 0x2A3B54)

    // Ink
    static let inkPrimary = adaptive(light: 0x0F172A, dark: 0xF8FAFC)
    static let inkSecondary = adaptive(light: 0x475569, dark: 0x94A3B8)
    static let inkMuted = adaptive(light: 0x64748B, dark: 0x7C8DA6)

    // Semantic Status
    static let success = adaptive(light: 0x059669, dark: 0x34D399)
    static let successBg = adaptive(light: 0xECFDF5, dark: 0x064E3B, lightAlpha: 1.0, darkAlpha: 0.55)

    static let warning = adaptive(light: 0xB45309, dark: 0xFBBF24)
    static let warningBg = adaptive(light: 0xFFFBEB, dark: 0x78350F, lightAlpha: 1.0, darkAlpha: 0.48)

    static let destructive = adaptive(light: 0xDC2626, dark: 0xF87171)
    static let destructiveBg = adaptive(light: 0xFEF2F2, dark: 0x7F1D1D, lightAlpha: 1.0, darkAlpha: 0.52)

    static let evening = adaptive(light: 0x4338CA, dark: 0xA5B4FC)
    static let eveningBg = adaptive(light: 0xEEF2FF, dark: 0x312E81, lightAlpha: 1.0, darkAlpha: 0.52)

    static let neutralBg = adaptive(light: 0xF1F5F9, dark: 0x1E293B)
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
    var borderColor: Color = DSColor.border
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
    }
}

struct DSSectionHeader: View {
    let title: String
    var trailingText: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(DSColor.inkSecondary)
                .textCase(.uppercase)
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

struct DSStatusPill: View {
    let text: String
    var icon: String? = nil
    let tone: DSStatusTone

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.caption2.weight(.bold))
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tone.foreground)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(tone.background, in: Capsule())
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
            HStack(spacing: 5) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let count {
                    Text("\(count)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(
                            isSelected ? Color.white.opacity(0.22) : DSColor.border.opacity(0.7),
                            in: Capsule()
                        )
                }
            }
            .foregroundStyle(isSelected ? Color.white : DSColor.inkPrimary)
            .padding(.horizontal, 14)
            .frame(minHeight: 38)
            .background(
                isSelected ? DSColor.primary : DSColor.surface,
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(isSelected ? Color.clear : DSColor.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .contentShape(Capsule())
    }
}

enum DSButtonVariant {
    case primary
    case secondary
    case destructive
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
            .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1.0) : 0.45)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }

    private var font: Font {
        switch variant {
        case .primary, .secondary, .destructive, .subtle:
            return .subheadline.weight(.semibold)
        case .compactPrimary, .compactDestructive, .compactSecondary:
            return .footnote.weight(.semibold)
        }
    }

    private var minHeight: CGFloat {
        switch variant {
        case .primary, .secondary, .destructive, .subtle: return 46
        case .compactPrimary, .compactDestructive, .compactSecondary: return 36
        }
    }

    private var horizontalPadding: CGFloat {
        switch variant {
        case .primary, .secondary, .destructive, .subtle: return 16
        case .compactPrimary, .compactDestructive, .compactSecondary: return 12
        }
    }

    private var cornerRadius: CGFloat {
        switch variant {
        case .primary, .secondary, .destructive, .subtle: return DSRadius.sm
        case .compactPrimary, .compactDestructive, .compactSecondary: return 9
        }
    }

    private var fillsWidth: Bool {
        switch variant {
        case .primary, .secondary, .destructive, .subtle: return true
        case .compactPrimary, .compactDestructive, .compactSecondary: return false
        }
    }

    private var foregroundColor: Color {
        switch variant {
        case .primary, .compactPrimary, .destructive, .compactDestructive: return .white
        case .secondary, .compactSecondary: return DSColor.primaryText
        case .subtle: return DSColor.inkPrimary
        }
    }

    private var backgroundColor: Color {
        switch variant {
        case .primary, .compactPrimary: return DSColor.primary
        case .destructive, .compactDestructive: return DSColor.destructive
        case .secondary, .compactSecondary: return DSColor.primarySoft
        case .subtle: return DSColor.surfaceMuted
        }
    }

    private var borderColor: Color {
        switch variant {
        case .secondary, .compactSecondary: return DSColor.primary.opacity(0.24)
        case .subtle: return DSColor.border
        default: return .clear
        }
    }

    private var borderWidth: CGFloat {
        switch variant {
        case .secondary, .compactSecondary, .subtle: return 1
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
        HStack(alignment: .top, spacing: DSSpacing.md) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tone.foreground)
                .padding(.top, 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DSColor.inkPrimary)
                if let message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(DSColor.inkSecondary)
                }
            }

            Spacer(minLength: DSSpacing.sm)

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tone.foreground)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(DSColor.surface, in: Capsule())
            }
        }
        .padding(DSSpacing.md)
        .background(tone.background, in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
                .strokeBorder(tone.foreground.opacity(0.22), lineWidth: 1)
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
        case .stopDestructive: return .white
        case .editSubtle: return DSColor.inkSecondary
        case .primarySoft: return DSColor.primaryText
        }
    }

    var background: Color {
        switch self {
        case .stopDestructive: return DSColor.destructive
        case .editSubtle: return DSColor.surfaceMuted
        case .primarySoft: return DSColor.primarySoft
        }
    }

    var border: Color {
        switch self {
        case .stopDestructive: return .clear
        case .editSubtle: return DSColor.border
        case .primarySoft: return DSColor.primary.opacity(0.22)
        }
    }
}

struct DSIconButton: View {
    let systemName: String
    let accessibilityLabelText: String
    let tone: DSIconButtonTone
    var size: CGFloat = 44
    let action: () -> Void

    var body: some View {
        Button {
            DSHaptics.impactLight()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tone.foreground)
                .frame(width: size, height: size)
                .background(tone.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(tone.border, lineWidth: tone.border == .clear ? 0 : 1)
                )
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .accessibilityLabel(accessibilityLabelText)
    }
}

// MARK: - Pure Native SwiftUI Time Dropdowns (Visible, Tappable, 5-Minute Steps, Exact-Minute Preservation)

/// Shared 5-minute step catalog (`00, 05, 10, ..., 55`) grouped cleanly by hour so dropdowns never
/// present an unstructured 288-item flat list and never suffer UIKit `UIViewRepresentable` sizing collapse.
private enum DSTimeMenuCatalog {
    static let fiveMinuteSteps = [0, 5, 10, 15, 20, 25, 30, 35, 40, 45, 50, 55]

    static func validMinutes(forHour hour: Int, minMinute: Int, maxMinute: Int) -> [Int] {
        fiveMinuteSteps.compactMap { m in
            let total = hour * 60 + m
            guard total >= minMinute && total <= maxMinute && total <= 23 * 60 + 55 else { return nil }
            return total
        }
    }

    static func validHours(in range: ClosedRange<Int>, minMinute: Int, maxMinute: Int) -> [Int] {
        range.filter { !validMinutes(forHour: $0, minMinute: minMinute, maxMinute: maxMinute).isEmpty }
    }
}

/// Pure native SwiftUI tappable time dropdown for concrete start/end times (`Giờ vào`, `Giờ ra` checkout, `Ca tối`).
/// - Always displays the exact selected value (`HH:mm`, including untouched exact timestamps like `08:03` or `10:08`).
/// - Presents 1-tap `Giờ hiện tại` / `Chuẩn ca` shortcuts (when valid) plus clean Hour -> 5-minute submenus.
/// - Never silently rounds untouched timestamps; writes back ONLY when the owner explicitly selects an option.
struct DSTimeMinuteDropdown: View {
    let title: String
    @Binding var minute: Int
    var minMinute: Int = 0
    var maxMinute: Int = 23 * 60 + 55
    var quickCurrentMinute: Int? = nil
    var quickStandardMinute: Int? = nil
    var isCurrentTimeLive: Bool = false
    var onSelectCurrentTime: (() -> Void)? = nil
    var onUserChanged: (() -> Void)? = nil

    private var clampedMax: Int { min(max(maxMinute, minMinute), 23 * 60 + 55) }
    private var primaryHours: [Int] { DSTimeMenuCatalog.validHours(in: 5...23, minMinute: minMinute, maxMinute: clampedMax) }
    private var earlyHours: [Int] { DSTimeMenuCatalog.validHours(in: 0...4, minMinute: minMinute, maxMinute: clampedMax) }

    private var validQuickCurrent: Int? {
        guard let cur = quickCurrentMinute, cur >= minMinute && cur <= max(maxMinute, cur) else { return nil }
        return cur
    }

    private var validQuickStandard: Int? {
        guard let std = quickStandardMinute, std >= minMinute && std <= clampedMax else { return nil }
        return std
    }

    var body: some View {
        HStack(spacing: DSSpacing.sm) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(DSColor.inkPrimary)

            Spacer(minLength: 8)

            Menu {
                if let cur = validQuickCurrent {
                    Button {
                        DSHaptics.selection()
                        minute = cur
                        if let onSelectCurrentTime {
                            onSelectCurrentTime()
                        } else {
                            onUserChanged?()
                        }
                    } label: {
                        Label(
                            "Giờ hiện tại (\(MinuteFormatter.formatClockColon(cur)))",
                            systemImage: isCurrentTimeLive ? "checkmark.circle.fill" : "clock.fill"
                        )
                    }
                }

                if let std = validQuickStandard {
                    Button {
                        DSHaptics.selection()
                        minute = std
                        onUserChanged?()
                    } label: {
                        Label(
                            "Chuẩn ca (\(MinuteFormatter.formatClockColon(std)))",
                            systemImage: (!isCurrentTimeLive && minute == std) ? "checkmark" : "calendar.badge.clock"
                        )
                    }
                }

                if validQuickCurrent != nil || validQuickStandard != nil {
                    Divider()
                }

                ForEach(primaryHours, id: \.self) { hour in
                    Menu {
                        ForEach(DSTimeMenuCatalog.validMinutes(forHour: hour, minMinute: minMinute, maxMinute: clampedMax), id: \.self) { total in
                            Button {
                                DSHaptics.selection()
                                minute = total
                                onUserChanged?()
                            } label: {
                                if !isCurrentTimeLive && minute == total {
                                    Label(MinuteFormatter.formatClockColon(total), systemImage: "checkmark")
                                } else {
                                    Text(MinuteFormatter.formatClockColon(total))
                                }
                            }
                        }
                    } label: {
                        let isCurrentHour = (minute / 60 == hour)
                        if isCurrentHour {
                            Label(String(format: "%02d giờ", hour), systemImage: "checkmark")
                        } else {
                            Text(String(format: "%02d giờ", hour))
                        }
                    }
                }

                if !earlyHours.isEmpty {
                    Menu("00h – 04h") {
                        ForEach(earlyHours, id: \.self) { hour in
                            Menu(String(format: "%02d giờ", hour)) {
                                ForEach(DSTimeMenuCatalog.validMinutes(forHour: hour, minMinute: minMinute, maxMinute: clampedMax), id: \.self) { total in
                                    Button {
                                        DSHaptics.selection()
                                        minute = total
                                        onUserChanged?()
                                    } label: {
                                        if !isCurrentTimeLive && minute == total {
                                            Label(MinuteFormatter.formatClockColon(total), systemImage: "checkmark")
                                        } else {
                                            Text(MinuteFormatter.formatClockColon(total))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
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
            .accessibilityLabel("\(title): \(MinuteFormatter.formatClockColon(minute))")
        }
    }
}

/// Pure native SwiftUI unified `Giờ ra` dropdown where the FIRST option is ALWAYS `Đang làm` (`nil`),
/// followed by valid concrete end times strictly after `startMinute` in 5-minute increments grouped by hour.
struct DSEndTimeDropdown: View {
    let title: String
    @Binding var endMinute: Int?
    let startMinute: Int
    var maxMinute: Int = 23 * 60 + 55
    var quickCurrentMinute: Int? = nil
    var quickStandardEndMinute: Int? = nil
    var onUserChanged: (() -> Void)? = nil

    private var minEndMinute: Int { min(startMinute + 1, 23 * 60 + 55) }
    private var clampedMax: Int { min(maxMinute, 23 * 60 + 55) }
    private var hasConcreteOptions: Bool { clampedMax >= minEndMinute }
    private var primaryHours: [Int] {
        guard hasConcreteOptions else { return [] }
        return DSTimeMenuCatalog.validHours(in: 5...23, minMinute: minEndMinute, maxMinute: clampedMax)
    }
    private var earlyHours: [Int] {
        guard hasConcreteOptions else { return [] }
        return DSTimeMenuCatalog.validHours(in: 0...4, minMinute: minEndMinute, maxMinute: clampedMax)
    }

    private var validQuickCurrent: Int? {
        guard let cur = quickCurrentMinute, cur > startMinute && cur <= maxMinute else { return nil }
        return cur
    }

    private var validQuickStandard: Int? {
        guard let std = quickStandardEndMinute, std > startMinute && std <= clampedMax else { return nil }
        return std
    }

    private var isActive: Bool { endMinute == nil }

    var body: some View {
        HStack(spacing: DSSpacing.sm) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(DSColor.inkPrimary)

            Spacer(minLength: 8)

            Menu {
                // FIRST option is ALWAYS "Đang làm"
                Button {
                    DSHaptics.selection()
                    endMinute = nil
                    onUserChanged?()
                } label: {
                    Label("Đang làm", systemImage: isActive ? "checkmark.circle.fill" : "circle.fill")
                }

                if validQuickCurrent != nil || validQuickStandard != nil || !primaryHours.isEmpty || !earlyHours.isEmpty {
                    Divider()
                }

                if let cur = validQuickCurrent {
                    Button {
                        DSHaptics.selection()
                        endMinute = cur
                        onUserChanged?()
                    } label: {
                        Label(
                            "Giờ hiện tại (\(MinuteFormatter.formatClockColon(cur)))",
                            systemImage: endMinute == cur ? "checkmark" : "clock.fill"
                        )
                    }
                }

                if let std = validQuickStandard {
                    Button {
                        DSHaptics.selection()
                        endMinute = std
                        onUserChanged?()
                    } label: {
                        Label(
                            "Chuẩn ca (\(MinuteFormatter.formatClockColon(std)))",
                            systemImage: endMinute == std ? "checkmark" : "calendar.badge.clock"
                        )
                    }
                }

                if (validQuickCurrent != nil || validQuickStandard != nil) && (!primaryHours.isEmpty || !earlyHours.isEmpty) {
                    Divider()
                }

                ForEach(primaryHours, id: \.self) { hour in
                    Menu {
                        ForEach(DSTimeMenuCatalog.validMinutes(forHour: hour, minMinute: minEndMinute, maxMinute: clampedMax), id: \.self) { total in
                            Button {
                                DSHaptics.selection()
                                endMinute = total
                                onUserChanged?()
                            } label: {
                                if endMinute == total {
                                    Label(MinuteFormatter.formatClockColon(total), systemImage: "checkmark")
                                } else {
                                    Text(MinuteFormatter.formatClockColon(total))
                                }
                            }
                        }
                    } label: {
                        let isCurrentHour = endMinute.map { $0 / 60 == hour } ?? false
                        if isCurrentHour {
                            Label(String(format: "%02d giờ", hour), systemImage: "checkmark")
                        } else {
                            Text(String(format: "%02d giờ", hour))
                        }
                    }
                }

                if !earlyHours.isEmpty {
                    Menu("00h – 04h") {
                        ForEach(earlyHours, id: \.self) { hour in
                            Menu(String(format: "%02d giờ", hour)) {
                                ForEach(DSTimeMenuCatalog.validMinutes(forHour: hour, minMinute: minEndMinute, maxMinute: clampedMax), id: \.self) { total in
                                    Button {
                                        DSHaptics.selection()
                                        endMinute = total
                                        onUserChanged?()
                                    } label: {
                                        if endMinute == total {
                                            Label(MinuteFormatter.formatClockColon(total), systemImage: "checkmark")
                                        } else {
                                            Text(MinuteFormatter.formatClockColon(total))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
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
            .accessibilityLabel("\(title): \(endMinute.map { MinuteFormatter.formatClockColon($0) } ?? "Đang làm")")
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

// MARK: - Floating Action Button Cluster (Primary `+` + Secondary Group Menu)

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
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(DSColor.border, lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.16), radius: 14, x: 0, y: 6)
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
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .background(DSColor.primary, in: Circle())
                    .shadow(color: DSColor.primary.opacity(0.35), radius: 10, x: 0, y: 5)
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
                    .foregroundStyle(isMenuExpanded ? .white : DSColor.primaryText)
                    .frame(width: 46, height: 46)
                    .background(isMenuExpanded ? DSColor.inkSecondary : DSColor.surface, in: Circle())
                    .overlay(
                        Circle()
                            .strokeBorder(isMenuExpanded ? Color.clear : DSColor.border, lineWidth: 1.2)
                    )
                    .shadow(color: Color.black.opacity(0.14), radius: 8, x: 0, y: 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isMenuExpanded ? "Đóng menu hàng loạt" : "Thao tác hàng loạt")
        }
    }
}

// MARK: - Shift Scope Selector (Ca sáng / Ca chiều / Ca tối / Cả ngày)

enum AttendanceScope: Hashable, CaseIterable, Identifiable {
    case shift(WorkShift)
    case allDay

    static var allCases: [AttendanceScope] {
        [.shift(.morning), .shift(.afternoon), .shift(.evening), .allDay]
    }

    var id: String {
        switch self {
        case .shift(let s): return s.rawValue
        case .allDay: return "all_day"
        }
    }

    var shortLabel: String {
        switch self {
        case .shift(let s): return s.shortNameVietnamese
        case .allDay: return "Cả ngày"
        }
    }

    var fullLabel: String {
        switch self {
        case .shift(let s): return s.displayNameVietnamese
        case .allDay: return "Cả ngày"
        }
    }

    var shiftValue: WorkShift? {
        if case .shift(let s) = self { return s }
        return nil
    }
}

struct DSShiftSelectorBar: View {
    @Binding var selection: AttendanceScope
    let activeCounts: [WorkShift: Int]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(AttendanceScope.allCases) { scope in
                let isSelected = selection == scope
                let activeDotCount = scope.shiftValue.flatMap { activeCounts[$0] } ?? 0
                Button {
                    DSHaptics.selection()
                    selection = scope
                } label: {
                    HStack(spacing: 4) {
                        Text(scope.shortLabel)
                            .font(.footnote.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if activeDotCount > 0 {
                            Circle()
                                .fill(isSelected ? Color.white : DSColor.success)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                        }
                    }
                    .foregroundStyle(isSelected ? Color.white : DSColor.inkPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 40)
                    .background(
                        isSelected ? DSColor.primary : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(activeDotCount > 0 ? "\(scope.fullLabel), \(activeDotCount) đang làm" : scope.fullLabel)
            }
        }
        .padding(4)
        .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(DSColor.border, lineWidth: 1)
        )
    }
}

// MARK: - Compact Quick-Time Shortcut Strip (Used by Checkout & Entry Forms)

struct DSQuickTimeShortcutRow: View {
    let isToday: Bool
    let standardMinute: Int
    let standardLabel: String
    let isUsingCurrentLive: Bool
    let selectedMinute: Int
    let onSelectCurrent: () -> Void
    let onSelectStandard: () -> Void

    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }
    private var isStandardFutureToday: Bool { isToday && standardMinute > nowMinute }

    var body: some View {
        HStack(spacing: 6) {
            if isToday {
                Button {
                    DSHaptics.selection()
                    onSelectCurrent()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "clock.fill")
                            .font(.caption2)
                        Text("Giờ hiện tại (\(MinuteFormatter.formatClockColon(nowMinute)))")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(isUsingCurrentLive ? .white : DSColor.inkPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 36)
                    .padding(.horizontal, 8)
                    .background(isUsingCurrentLive ? DSColor.primary : DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Button {
                guard !isStandardFutureToday else { return }
                DSHaptics.selection()
                onSelectStandard()
            } label: {
                let isSelected = !isUsingCurrentLive && selectedMinute == standardMinute
                HStack(spacing: 4) {
                    if isStandardFutureToday {
                        Image(systemName: "clock.badge.xmark")
                            .font(.caption2)
                    }
                    Text("\(standardLabel) (\(MinuteFormatter.formatClockColon(min(standardMinute, 23 * 60 + 55))))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundStyle(isStandardFutureToday ? DSColor.inkMuted : (isSelected ? .white : DSColor.inkPrimary))
                .frame(maxWidth: .infinity)
                .frame(minHeight: 36)
                .padding(.horizontal, 8)
                .background(
                    isStandardFutureToday ? DSColor.surfaceMuted.opacity(0.55) : (isSelected ? DSColor.primary : DSColor.surfaceMuted),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(isStandardFutureToday)
        }
    }
}
