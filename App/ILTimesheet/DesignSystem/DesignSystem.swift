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

// MARK: - 3-Way Time Choice Control (Giờ chuẩn ca / Giờ hiện tại / Giờ khác)

enum ShiftTimeChoice: String, CaseIterable, Identifiable {
    case standard = "Giờ chuẩn ca"
    case current = "Giờ hiện tại"
    case custom = "Giờ khác"
    var id: String { rawValue }
}

struct DSTimeChoiceControl: View {
    let label: String
    let standardMinute: Int
    let standardHint: String
    let allowFuture: Bool
    var allowNextDay: Bool = false
    let workDate: WorkDate
    @Binding var choice: ShiftTimeChoice
    @Binding var customTime: Date

    private var nowDate: Date { Date() }

    private var standardDate: Date {
        workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(standardMinute * 60))
    }

    private var isStandardUnavailable: Bool {
        !allowFuture && AttendanceService.isFutureMinute(standardDate, relativeTo: nowDate)
    }

    private var isCustomOnNextDay: Bool {
        WorkDate(date: customTime) > workDate
    }

    private var canSelectNextDayCustom: Bool {
        guard allowNextDay else { return false }
        if allowFuture { return true }
        return workDate.addingDays(1) <= WorkDate(date: nowDate)
    }

    private var resolvedClockString: String {
        switch choice {
        case .standard:
            return MinuteFormatter.formatClockColonWithNextDay(standardMinute)
        case .current:
            return MinuteFormatter.formatClockColon(MinuteFormatter.minuteOfDay(from: nowDate))
        case .custom:
            let m = MinuteFormatter.minuteOfDay(from: customTime)
            return isCustomOnNextDay ? "\(MinuteFormatter.formatClockColon(m)) (+1 ngày)" : MinuteFormatter.formatClockColon(m)
        }
    }

    private var customDateBounds: ClosedRange<Date> {
        let day = isCustomOnNextDay ? workDate.addingDays(1) : workDate
        let startOfDay = day.toStartOfDayDate()
        let endOfDay = startOfDay.addingTimeInterval(TimeInterval((23 * 60 + 59) * 60))
        if !allowFuture && day == WorkDate(date: nowDate) {
            return startOfDay...max(startOfDay, nowDate)
        }
        return startOfDay...endOfDay
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.md) {
            HStack {
                Text(label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DSColor.inkPrimary)
                Spacer()
                Text(resolvedClockString)
                    .font(.headline.weight(.bold).monospacedDigit())
                    .foregroundStyle(choice == .standard && isStandardUnavailable ? DSColor.destructive : DSColor.primaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(choice == .standard && isStandardUnavailable ? DSColor.destructiveBg : DSColor.primarySoft, in: Capsule())
            }

            HStack(spacing: 6) {
                ForEach(ShiftTimeChoice.allCases) { option in
                    let isSelected = choice == option
                    let isDisabled = (option == .standard && isStandardUnavailable)
                    Button {
                        guard !isDisabled else { return }
                        DSHaptics.selection()
                        choice = option
                        if option == .custom {
                            if !allowFuture && AttendanceService.isFutureMinute(standardDate, relativeTo: nowDate) {
                                customTime = min(nowDate, workDate.toStartOfDayDate().addingTimeInterval(TimeInterval((23 * 60 + 59) * 60)))
                            } else {
                                customTime = standardDate
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            if isDisabled {
                                Image(systemName: "clock.badge.xmark")
                                    .font(.caption2)
                            }
                            Text(option.rawValue)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(isDisabled ? DSColor.inkMuted : (isSelected ? Color.white : DSColor.inkPrimary))
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 38)
                        .background(
                            isDisabled ? DSColor.surfaceMuted.opacity(0.6) : (isSelected ? DSColor.primary : DSColor.surfaceMuted),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isDisabled)
                }
            }

            if isStandardUnavailable {
                DSBanner(
                    icon: "clock.badge.exclamationmark",
                    title: "Chưa đến giờ chuẩn ca (\(MinuteFormatter.formatClockColonWithNextDay(standardMinute)))",
                    message: "Hiện tại là \(MinuteFormatter.formatClockColon(MinuteFormatter.minuteOfDay(from: nowDate))). Chỉ có thể ghi nhận giờ hiện tại hoặc giờ trước đó.",
                    tone: .warning
                )
            } else if choice == .standard {
                Text(standardHint)
                    .font(.caption)
                    .foregroundStyle(DSColor.inkSecondary)
            } else if choice == .current {
                Text("Sử dụng giờ thực tế ngay khi bấm xác nhận.")
                    .font(.caption)
                    .foregroundStyle(DSColor.inkSecondary)
            }

            if choice == .custom {
                if allowNextDay {
                    HStack(spacing: 6) {
                        Button {
                            DSHaptics.selection()
                            let m = MinuteFormatter.minuteOfDay(from: customTime)
                            let candidate = workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(m * 60))
                            customTime = (!allowFuture && AttendanceService.isFutureMinute(candidate, relativeTo: nowDate)) ? nowDate : candidate
                        } label: {
                            Text("Ngày \(workDate.displayDDMM)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(!isCustomOnNextDay ? Color.white : DSColor.inkPrimary)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 32)
                                .background(!isCustomOnNextDay ? DSColor.primary : DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)

                        Button {
                            guard canSelectNextDayCustom else { return }
                            DSHaptics.selection()
                            let nextDay = workDate.addingDays(1)
                            let defaultMin = standardMinute > 1440 ? (standardMinute - 1440) : 30
                            let candidate = nextDay.toStartOfDayDate().addingTimeInterval(TimeInterval(defaultMin * 60))
                            customTime = (!allowFuture && AttendanceService.isFutureMinute(candidate, relativeTo: nowDate)) ? nowDate : candidate
                        } label: {
                            Text("Hôm sau \(workDate.addingDays(1).displayDDMM) (+1)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(!canSelectNextDayCustom ? DSColor.inkMuted : (isCustomOnNextDay ? Color.white : DSColor.inkPrimary))
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 32)
                                .background(
                                    !canSelectNextDayCustom ? DSColor.surfaceMuted.opacity(0.6) : (isCustomOnNextDay ? DSColor.evening : DSColor.surfaceMuted),
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSelectNextDayCustom)
                    }
                }

                DatePicker(
                    "Chọn giờ thực tế",
                    selection: $customTime,
                    in: customDateBounds,
                    displayedComponents: .hourAndMinute
                )
                .environment(\.locale, Locale(identifier: "vi_VN"))
            }
        }
        .onChange(of: standardMinute) { _, _ in
            if choice == .standard && isStandardUnavailable {
                choice = .current
            }
        }
    }
}

/// Helper computing an anchored Vietnam-timezone `Date` for a selected shift time option.
/// Preserves next-day overnight times when `standardMinute > 1440` or `allowNextDay == true`.
func resolveShiftDateTime(
    choice: ShiftTimeChoice,
    standardMinute: Int,
    customTime: Date,
    on workDate: WorkDate,
    allowNextDay: Bool = false
) -> Date? {
    switch choice {
    case .current:
        return nil // Domain layer uses exact `Date()` at confirm time
    case .standard:
        return workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(standardMinute * 60))
    case .custom:
        let minute = MinuteFormatter.minuteOfDay(from: customTime)
        let customDay = WorkDate(date: customTime)
        let anchoredDay = (allowNextDay && customDay > workDate) ? workDate.addingDays(1) : workDate
        return anchoredDay.toStartOfDayDate().addingTimeInterval(TimeInterval(minute * 60))
    }
}
