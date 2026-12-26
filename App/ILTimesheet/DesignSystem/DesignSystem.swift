import SwiftUI
import UIKit
import ILTimesheetCore

// MARK: - Design Tokens (Graphite / Industrial — Authoritative DESIGN.md)

enum DSSpacing {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 6
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
}

enum DSRadius {
    static let xs: CGFloat = 6
    static let sm: CGFloat = 10
    static let md: CGFloat = 12
    static let floating: CGFloat = 16
    static let lg: CGFloat = 16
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

    // Core Graphite / Industrial Surfaces (Zero Navy Cast, WCAG 2.1 AA Verified)
    static let primary = adaptive(light: 0x2563EB, dark: 0x3B6FD8)
    static let primaryText = adaptive(light: 0x1E50B8, dark: 0x7CA5E8)
    static let primarySoft = adaptive(light: 0x2563EB, dark: 0x7CA5E8, lightAlpha: 0.10, darkAlpha: 0.14)
    static let primaryBorder = adaptive(light: 0x2563EB, dark: 0x7CA5E8, lightAlpha: 0.22, darkAlpha: 0.26)

    // High-Contrast Monochrome Primary-Level Companion CTA (Kiểm tra kết nối, Xuất bảng ký nhận)
    static let contrastFill = adaptive(light: 0x111318, dark: 0xF1F2F4)
    static let contrastInk = adaptive(light: 0xFFFFFF, dark: 0x111214)

    static let canvas = adaptive(light: 0xF4F5F7, dark: 0x111214)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x1A1C20)
    static let surfaceElevated = adaptive(light: 0xFFFFFF, dark: 0x22252A)
    static let surfaceMuted = adaptive(light: 0xECEEF2, dark: 0x24272D)
    static let surfaceSubtle = adaptive(light: 0xF7F8FA, dark: 0x16181B)

    static let border = adaptive(light: 0x111318, dark: 0xFFFFFF, lightAlpha: 0.08, darkAlpha: 0.07)
    static let borderStrong = adaptive(light: 0x111318, dark: 0x32353C, lightAlpha: 0.14, darkAlpha: 1.0)

    // Neutral Ink Hierarchy (Verified >= 4.5:1 AA on surface, canvas, and surfaceMuted)
    static let inkPrimary = adaptive(light: 0x111318, dark: 0xF1F2F4)
    static let inkSecondary = adaptive(light: 0x4A505E, dark: 0xB4BAC6)
    static let inkMuted = adaptive(light: 0x59606F, dark: 0x98A0AE)

    // Preserved Operational Semantics (WCAG 2.1 AA Verified)
    static let success = adaptive(light: 0x0E7A57, dark: 0x53B996)
    static let successBg = adaptive(light: 0x0E7A57, dark: 0x53B996, lightAlpha: 0.10, darkAlpha: 0.14)

    static let warning = adaptive(light: 0xA64B00, dark: 0xEAB34B)
    static let warningBg = adaptive(light: 0xA64B00, dark: 0xEAB34B, lightAlpha: 0.10, darkAlpha: 0.14)
    /// Static amber/gold accent for completed session durations (`7h–11h • 4h`).
    static let durationAccent = adaptive(light: 0xA85600, dark: 0xF0B44C)

    static let destructive = adaptive(light: 0xC43232, dark: 0xE47878)
    static let destructiveBg = adaptive(light: 0xC43232, dark: 0xE47878, lightAlpha: 0.10, darkAlpha: 0.14)
    static let destructiveBorder = adaptive(light: 0xC43232, dark: 0xE47878, lightAlpha: 0.22, darkAlpha: 0.26)

    static let evening = adaptive(light: 0x4338CA, dark: 0xA5B4FC)
    static let eveningBg = adaptive(light: 0x4338CA, dark: 0xA5B4FC, lightAlpha: 0.10, darkAlpha: 0.14)

    static let neutralBg = adaptive(light: 0xECEEF2, dark: 0x24272D)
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
            .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.md))
            .overlay(
                RoundedRectangle(cornerRadius: DSRadius.md)
                    .strokeBorder(borderColor, lineWidth: 0.5)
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
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            )
            .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1.0) : 0.45)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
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
        case .compactPrimary, .compactDestructive, .compactSecondary: return 12
        }
    }

    private var cornerRadius: CGFloat {
        switch variant {
        case .primary, .primaryContrast, .secondary, .destructive, .destructiveSoft, .subtle: return DSRadius.sm
        case .compactPrimary, .compactDestructive, .compactSecondary: return 8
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
        case .primary, .compactPrimary, .destructive, .compactDestructive: return .white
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
    var size: CGFloat = 44
    let action: () -> Void

    var body: some View {
        Button {
            DSHaptics.impactLight()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tone.foreground)
                .frame(width: size, height: size)
                .background(tone.background, in: RoundedRectangle(cornerRadius: DSRadius.sm))
                .overlay(
                    RoundedRectangle(cornerRadius: DSRadius.sm)
                        .strokeBorder(tone.border, lineWidth: tone.border == .clear ? 0 : 0.5)
                )
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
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

/// Compact two-column native wheel time picker sheet (Hours 00–23 + Minutes 00..55 or exact 00..59).
/// Both columns are visible simultaneously and independently selectable, with optional 1-tap `Đang làm`,
/// `Giờ hiện tại`, and `Gợi ý` (worker-friendly rounded time) pills right above the wheels.
private struct DSTwoColumnTimePickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let initialMinute: Int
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

    private var availableMinutesInSelectedHour: [Int] {
        activeProvider(selectedHour).map { $0 % 60 }
    }

    private func snapMinuteToNearestValid(in hour: Int, preferredMinute: Int) -> Int {
        let valid = activeProvider(hour).map { $0 % 60 }
        if valid.contains(preferredMinute) { return preferredMinute }
        return valid.min(by: { abs($0 - preferredMinute) < abs($1 - preferredMinute) }) ?? (valid.first ?? 0)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: DSSpacing.sm) {
                // Compact 1-tap shortcuts bar (Đang làm / Giờ hiện tại / Gợi ý / Phút lẻ)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if allowActive, let onSelectActive {
                            Button {
                                DSHaptics.selection()
                                onSelectActive()
                                dismiss()
                            } label: {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(isCurrentlyActive ? Color.white : DSColor.success)
                                        .frame(width: 7, height: 7)
                                    Text("Đang làm")
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(isCurrentlyActive ? Color.white : DSColor.success)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 34)
                                .background(isCurrentlyActive ? DSColor.success : DSColor.successBg, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        if let cur = quickCurrentMinute {
                            Button {
                                DSHaptics.selection()
                                if let onSelectCurrentTime {
                                    onSelectCurrentTime(cur)
                                } else {
                                    onCommitMinute(cur)
                                }
                                dismiss()
                            } label: {
                                Label("Hiện tại (\(MinuteFormatter.formatClockColon(cur)))", systemImage: "clock.fill")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(DSColor.primaryText)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 34)
                                    .background(DSColor.primarySoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        if let sug = quickSuggestedMinute, sug != quickCurrentMinute {
                            Button {
                                DSHaptics.selection()
                                let h = sug / 60
                                let m = sug % 60
                                if m % 5 != 0 { useExactMinutes = true }
                                if availableHours.contains(h) {
                                    selectedHour = h
                                    selectedMinuteInHour = snapMinuteToNearestValid(in: h, preferredMinute: m)
                                }
                            } label: {
                                Label("Gợi ý (\(MinuteFormatter.formatClockColon(sug)))", systemImage: "sparkles")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(DSColor.inkPrimary)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 34)
                                    .background(DSColor.surfaceMuted, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            DSHaptics.selection()
                            useExactMinutes.toggle()
                            let hours = availableHours
                            if !hours.contains(selectedHour), let firstH = hours.first {
                                selectedHour = firstH
                            }
                            selectedMinuteInHour = snapMinuteToNearestValid(in: selectedHour, preferredMinute: selectedMinuteInHour)
                        } label: {
                            Label("Phút lẻ", systemImage: useExactMinutes ? "checkmark.circle.fill" : "dial.low")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(useExactMinutes ? Color.white : DSColor.inkSecondary)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 34)
                                .background(useExactMinutes ? DSColor.primary : DSColor.surfaceMuted, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, DSSpacing.lg)
                    .padding(.top, 4)
                }

                if availableHours.isEmpty {
                    Text("Không còn khung giờ trống phù hợp trong ngày.")
                        .font(.subheadline)
                        .foregroundStyle(DSColor.inkSecondary)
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
                    .frame(height: 196)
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
                let initH = min(max(initialMinute / 60, 0), 23)
                let initM = min(max(initialMinute % 60, 0), 59)
                // Auto-enable exact minutes if the existing value is an exact non-5-minute timestamp (e.g. 08:03, 11:01)
                if initM % 5 != 0 || (fiveMinuteProvider(initH).isEmpty && !exactMinuteProvider(initH).isEmpty) {
                    useExactMinutes = true
                }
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
        .presentationDetents([.height(320)])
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
                    minute = cur
                    if let onSelectCurrentTime {
                        onSelectCurrentTime()
                    } else {
                        onUserChanged?()
                    }
                },
                onCommitMinute: { picked in
                    minute = picked
                    onUserChanged?()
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
            let initialConcrete = endMinute
                ?? validQuickSuggested
                ?? validQuickCurrent
                ?? min(startMinute + 60, effectiveUpperBound)
            DSTwoColumnTimePickerSheet(
                title: title,
                initialMinute: initialConcrete,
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
                    endMinute = nil
                    onUserChanged?()
                },
                onSelectCurrentTime: { cur in
                    endMinute = cur
                    onUserChanged?()
                },
                onCommitMinute: { picked in
                    endMinute = picked
                    onUserChanged?()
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

// MARK: - Full-Width Non-Collapsing Active Site Bar & Docked Attendance Action Bar

/// Prominent, full-width Site switcher bar placed in screen content (never cramped inside iOS toolbars)
/// so the active Site name is always 100% visible and switchable in one tap.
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
                Image(systemName: "building.2")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DSColor.inkSecondary)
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
                    .foregroundStyle(DSColor.inkSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.sm))
            .overlay(
                RoundedRectangle(cornerRadius: DSRadius.sm)
                    .strokeBorder(DSColor.border, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Site đang làm việc: \(activeSiteName). Chạm để đổi Site.")
    }
}

/// Equal-sized compact floating attendance action bar (`Vào ca`, `Vào loạt`, `Ra loạt (N)`).
/// Attached via `.safeAreaInset(edge: .bottom)` with horizontal margins and subtle elevation
/// so it floats cleanly above the native tab bar without ever obscuring the final worker card.
struct DSDockedAttendanceActionBar: View {
    let bulkCheckOutCount: Int
    let onSingleCheckIn: () -> Void
    let onBulkCheckIn: () -> Void
    let onBulkCheckOut: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button {
                DSHaptics.impactLight()
                onSingleCheckIn()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.footnote.weight(.bold))
                    Text("Vào ca")
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .background(DSColor.primary, in: RoundedRectangle(cornerRadius: DSRadius.sm))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Vào ca mới")

            Button {
                DSHaptics.selection()
                onBulkCheckIn()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "person.2.badge.plus")
                        .font(.footnote.weight(.semibold))
                    Text("Vào loạt")
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundStyle(DSColor.inkPrimary)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: DSRadius.sm))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Vào hàng loạt")

            Button {
                guard bulkCheckOutCount > 0 else { return }
                DSHaptics.selection()
                onBulkCheckOut()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "stop.circle.fill")
                        .font(.footnote.weight(.semibold))
                    Text("Ra loạt (\(bulkCheckOutCount))")
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .foregroundStyle(bulkCheckOutCount > 0 ? DSColor.destructive : DSColor.inkMuted)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .background(
                    bulkCheckOutCount > 0 ? DSColor.destructiveBg : DSColor.surfaceMuted,
                    in: RoundedRectangle(cornerRadius: DSRadius.sm)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DSRadius.sm)
                        .strokeBorder(bulkCheckOutCount > 0 ? DSColor.destructiveBorder : Color.clear, lineWidth: 0.5)
                )
            }
            .buttonStyle(.plain)
            .disabled(bulkCheckOutCount == 0)
            .accessibilityLabel("Ra hàng loạt (\(bulkCheckOutCount) người đang làm)")
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: DSRadius.floating)
                .fill(DSColor.surfaceElevated.opacity(0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.floating)
                .strokeBorder(DSColor.borderStrong, lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 14, x: 0, y: 6)
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 8)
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


