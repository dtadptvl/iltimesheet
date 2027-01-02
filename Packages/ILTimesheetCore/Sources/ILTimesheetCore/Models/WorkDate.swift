import Foundation

public extension TimeZone {
    static let hoChiMinh = TimeZone(identifier: "Asia/Ho_Chi_Minh") ?? TimeZone(secondsFromGMT: 7 * 3600)!
}

public extension Calendar {
    static var vietnam: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .hoChiMinh
        cal.firstWeekday = 2 // Monday
        cal.minimumDaysInFirstWeek = 4
        return cal
    }
}

/// Calendar date in Asia/Ho_Chi_Minh timezone (YYYY-MM-DD).
public struct WorkDate: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init?(isoString: String) {
        let trimmed = isoString.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]),
              let m = Int(parts[1]),
              let d = Int(parts[2]),
              (1...12).contains(m),
              (1...31).contains(d) else {
            return nil
        }
        var comps = DateComponents()
        comps.year = y
        comps.month = m
        comps.day = d
        guard let date = Calendar.vietnam.date(from: comps) else { return nil }
        let verified = Calendar.vietnam.dateComponents([.year, .month, .day], from: date)
        guard verified.year == y, verified.month == m, verified.day == d else { return nil }
        self.year = y
        self.month = m
        self.day = d
    }

    public init(date: Date, calendar: Calendar = .vietnam) {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        self.year = comps.year ?? 2026
        self.month = comps.month ?? 1
        self.day = comps.day ?? 1
    }

    public static func today(now: Date = Date()) -> WorkDate {
        WorkDate(date: now, calendar: .vietnam)
    }

    public var isoString: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public var description: String { isoString }

    public var displayDDMM: String {
        String(format: "%02d/%02d", day, month)
    }

    public var displayDDMMYYYY: String {
        String(format: "%02d/%02d/%04d", day, month, year)
    }

    public func toStartOfDayDate(calendar: Calendar = .vietnam) -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 0
        comps.minute = 0
        comps.second = 0
        return calendar.date(from: comps) ?? Date()
    }

    public func addingDays(_ days: Int, calendar: Calendar = .vietnam) -> WorkDate {
        let base = toStartOfDayDate(calendar: calendar)
        let shifted = calendar.date(byAdding: .day, value: days, to: base) ?? base
        return WorkDate(date: shifted, calendar: calendar)
    }

    public func days(until other: WorkDate, calendar: Calendar = .vietnam) -> Int {
        calendar.dateComponents([.day], from: toStartOfDayDate(calendar: calendar), to: other.toStartOfDayDate(calendar: calendar)).day ?? 0
    }

    /// Day of week where Monday = 1 ... Sunday = 7.
    public var isoWeekday: Int {
        let wd = Calendar.vietnam.component(.weekday, from: toStartOfDayDate())
        // Gregorian: Sun=1, Mon=2, ..., Sat=7
        return wd == 1 ? 7 : wd - 1
    }

    public var weekdayVietnamese: String {
        switch isoWeekday {
        case 1: return "Thứ 2"
        case 2: return "Thứ 3"
        case 3: return "Thứ 4"
        case 4: return "Thứ 5"
        case 5: return "Thứ 6"
        case 6: return "Thứ 7"
        default: return "Chủ nhật"
        }
    }

    public var shortWeekdayVietnamese: String {
        switch isoWeekday {
        case 1: return "T2"
        case 2: return "T3"
        case 3: return "T4"
        case 4: return "T5"
        case 5: return "T6"
        case 6: return "T7"
        default: return "CN"
        }
    }

    /// Returns the Monday starting the ISO week containing this date (retained for legacy historical compatibility).
    public func weekStartMonday() -> WorkDate {
        addingDays(-(isoWeekday - 1))
    }

    /// Returns Monday through Sunday of the ISO week containing this date.
    public func weekDays() -> [WorkDate] {
        let monday = weekStartMonday()
        return (0..<7).map { monday.addingDays($0) }
    }

    /// One-time eight-day transitional payroll cycle (v2.12.0):
    /// bridges Dec 20–26 (Sun–Sat) into regular Monday–Sunday cycles starting Jan 4, 2027.
    public static let transitionalCycleStart = WorkDate(year: 2026, month: 12, day: 27)
    public static let transitionalCycleEnd = WorkDate(year: 2027, month: 1, day: 3)
    public static let transitionalPayday = WorkDate(year: 2027, month: 1, day: 4)

    /// Returns the Sunday starting the legacy Sunday–Saturday payroll cycle containing this date.
    public func payrollCycleStartSunday() -> WorkDate {
        isoWeekday == 7 ? self : addingDays(-isoWeekday)
    }

    /// Returns the Monday starting the regular Monday–Sunday payroll cycle containing this date.
    public func payrollCycleStartMonday() -> WorkDate {
        weekStartMonday()
    }

    /// Exact day count of the payroll cycle starting on `self` (8 for Dec 27, 2026 transitional cycle; 7 otherwise).
    public var cycleDayCount: Int {
        self == Self.transitionalCycleStart ? 8 : 7
    }

    public var isTransitionalCycleStart: Bool {
        self == Self.transitionalCycleStart
    }

    /// Default payroll cycle start date in Asia/Ho_Chi_Minh (v2.12.0):
    /// - Dec 27, 2026 through Jan 4, 2027 (including Monday payday Jan 4): opens the 8-day transitional cycle `2026-12-27`.
    /// - On Monday (payday): defaults to the completed preceding Monday–Sunday cycle (`today - 7 days`), ready for payment.
    /// - On Tuesday–Sunday: defaults to the current Monday–Sunday cycle.
    public static func defaultPayrollCycleStart(for today: WorkDate = .today()) -> WorkDate {
        if today >= transitionalCycleStart && today <= transitionalPayday {
            return transitionalCycleStart
        }
        if today.isoWeekday == 1 {
            return today.addingDays(-7)
        }
        return today.payrollCycleStartMonday()
    }

    /// Exact consecutive calendar days for the payroll cycle starting on `self` (8 for transitional `2026-12-27`, 7 otherwise).
    public func cycleDays() -> [WorkDate] {
        (0..<cycleDayCount).map { addingDays($0) }
    }

    /// Inclusive end date of the payroll cycle starting on `self`.
    public var cycleEnd: WorkDate {
        addingDays(cycleDayCount - 1)
    }

    /// Suggested cash payday for the payroll cycle starting on `self` (the day after `cycleEnd`, e.g. Monday).
    public var suggestedPayday: WorkDate {
        addingDays(cycleDayCount)
    }

    /// Steps cleanly to the preceding payroll cycle without gaps or overlaps across the 8-day transition.
    public func previousPayrollCycleStart() -> WorkDate {
        if self == Self.transitionalPayday {
            return Self.transitionalCycleStart
        }
        if self == Self.transitionalCycleStart {
            return WorkDate(year: 2026, month: 12, day: 20)
        }
        return addingDays(-7)
    }

    /// Steps cleanly to the following payroll cycle without gaps or overlaps across the 8-day transition.
    public func nextPayrollCycleStart() -> WorkDate {
        if self == WorkDate(year: 2026, month: 12, day: 20) {
            return Self.transitionalCycleStart
        }
        if self == Self.transitionalCycleStart {
            return Self.transitionalPayday
        }
        return addingDays(7)
    }

    public static func monthRange(year: Int, month: Int) -> (start: WorkDate, end: WorkDate) {
        let start = WorkDate(year: year, month: month, day: 1)
        let cal = Calendar.vietnam
        let startDate = start.toStartOfDayDate(calendar: cal)
        let range = cal.range(of: .day, in: .month, for: startDate) ?? 1..<29
        let end = WorkDate(year: year, month: month, day: range.count)
        return (start, end)
    }

    public static func quarterRange(year: Int, quarter: Int) -> (start: WorkDate, end: WorkDate) {
        let clampedQ = min(max(quarter, 1), 4)
        let startMonth = (clampedQ - 1) * 3 + 1
        let endMonth = startMonth + 2
        let start = WorkDate(year: year, month: startMonth, day: 1)
        let end = monthRange(year: year, month: endMonth).end
        return (start, end)
    }

    public static func yearRange(year: Int) -> (start: WorkDate, end: WorkDate) {
        (WorkDate(year: year, month: 1, day: 1), WorkDate(year: year, month: 12, day: 31))
    }

    public var quarter: Int {
        ((month - 1) / 3) + 1
    }

    public static func dates(from start: WorkDate, to end: WorkDate) -> [WorkDate] {
        guard start <= end else { return [] }
        var result: [WorkDate] = []
        var cursor = start
        while cursor <= end {
            result.append(cursor)
            cursor = cursor.addingDays(1)
        }
        return result
    }

    public static func < (lhs: WorkDate, rhs: WorkDate) -> Bool {
        if lhs.year != rhs.year { return lhs.year < rhs.year }
        if lhs.month != rhs.month { return lhs.month < rhs.month }
        return lhs.day < rhs.day
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = WorkDate(isoString: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid WorkDate ISO string: \(raw)")
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(isoString)
    }
}

public enum MinuteFormatter {
    /// Formats a minute-of-day (0...1440) into Vietnamese compact time like "6h", "9h30", "24h".
    public static func formatClockVietnamese(_ minute: Int) -> String {
        let h = minute / 60
        let m = minute % 60
        if m == 0 {
            return "\(h)h"
        }
        return String(format: "%dh%02d", h, m)
    }

    /// Presentation-only wall-clock timestamp formatter (v2.10.0) using explicit Vietnamese `HhMM`
    /// with two-digit minutes (`7h30`, `11h45`, `12h00`, `13h00`, `17h00`) so wall-clock times
    /// are unmistakably distinct from `H:MM` elapsed durations (`4:15`, `4:00`).
    /// Never alters stored minutes, quick-text syntax, payroll math, or PDF/XLSX exports.
    public static func formatWallClockVietnamese(_ minute: Int) -> String {
        let clamped = max(0, min(1440, minute))
        let h = clamped / 60
        let m = clamped % 60
        return String(format: "%dh%02d", h, m)
    }

    /// Formats a wall-clock time range in Vietnamese `HhMM–HhMM` notation (e.g. `7h30–12h00`, `13h00–17h00`).
    public static func formatWallClockRangeVietnamese(startMinute: Int?, endMinute: Int?) -> String {
        let start = startMinute.map { formatWallClockVietnamese($0) } ?? "?"
        guard let endMinute else { return "\(start)–?" }
        return "\(start)–\(formatWallClockVietnamese(endMinute))"
    }

    /// Formats a minute offset relative to operational shift start day, clearly annotating next-day times
    /// (e.g. `1470` -> `"00h30 (+1 ngày)"`, `1500` -> `"01h00 (+1 ngày)"`).
    public static func formatClockVietnameseWithNextDay(_ minute: Int) -> String {
        if minute > 1440 {
            let rem = minute - 1440
            let h = rem / 60
            let m = rem % 60
            return String(format: "%02dh%02d (+1 ngày)", h, m)
        }
        return formatClockVietnamese(minute)
    }

    /// Formats a minute-of-day (0...1440) into "HH:mm".
    public static func formatClockColon(_ minute: Int) -> String {
        let h = minute / 60
        let m = minute % 60
        return String(format: "%02d:%02d", h, m)
    }

    /// Formats a minute offset relative to operational shift start day into "HH:mm" or "HH:mm (+1 ngày)".
    public static func formatClockColonWithNextDay(_ minute: Int) -> String {
        if minute > 1440 {
            return "\(formatClockColon(minute - 1440)) (+1 ngày)"
        }
        return formatClockColon(minute)
    }

    /// Formats a total duration in minutes into "5h15" or "0h00" or "8h00".
    public static func formatDurationCompact(_ totalMinutes: Int) -> String {
        let safe = max(0, totalMinutes)
        let h = safe / 60
        let m = safe % 60
        return String(format: "%dh%02d", h, m)
    }

    /// Unified compact Vietnamese duration formatter (Build 10):
    /// - Exact whole hours: `Nh` (`60 -> 1h`, `240 -> 4h`)
    /// - Exact half hours (ALL `minutes % 60 == 30`, including `30`): `N.5h` (`30 -> 0.5h`, `90 -> 1.5h`, `510 -> 8.5h`)
    /// - Other durations below 1 hour: `Np` (`5 -> 5p`, `15 -> 15p`, `40 -> 40p`)
    /// - Other durations above 1 hour: `NhMp` (`80 -> 1h20p`, `130 -> 2h10p`, `485 -> 8h5p`)
    /// Presentation only — never rounds actual minutes or formats clock timestamps.
    public static func formatDurationShortVietnamese(_ totalMinutes: Int) -> String {
        let safe = max(0, totalMinutes)
        if safe == 0 { return "0h" }
        let h = safe / 60
        let m = safe % 60
        if m == 0 {
            return "\(h)h"
        }
        if m == 30 {
            return "\(h).5h"
        }
        if h == 0 {
            return "\(m)p"
        }
        return "\(h)h\(m)p"
    }

    /// Formats a total duration in minutes into `H:MM` (v2.9.0 display format):
    /// unbounded elapsed hours, zero-padded two-digit minutes, never wraps at 24h.
    /// Examples: `0 -> "0:00"`, `35 -> "0:35"`, `240 -> "4:00"`, `255 -> "4:15"`, `485 -> "8:05"`, `10955 -> "182:35"`.
    public static func formatDurationHMM(_ totalMinutes: Int) -> String {
        let safe = max(0, totalMinutes)
        let h = safe / 60
        let m = safe % 60
        return String(format: "%d:%02d", h, m)
    }

    /// Returns separated `(hours, minutes)` strings for colon-only Casio blinking (`H` + blinking `:` + `MM`).
    public static func formatDurationHMMParts(_ totalMinutes: Int) -> (hours: String, minutes: String) {
        let safe = max(0, totalMinutes)
        return (String(safe / 60), String(format: "%02d", safe % 60))
    }

    /// Formats a total duration in minutes into "5:15".
    public static func formatDurationColon(_ totalMinutes: Int) -> String {
        formatDurationHMM(totalMinutes)
    }

    /// Computes live elapsed minutes for an active session starting at `startMinute` on `workDate` relative to `now`.
    /// Pure local calculation (never mutates DB or calls API); safely clamps future/invalid timestamps to `0`.
    public static func liveElapsedMinutes(
        startMinute: Int,
        workDate: WorkDate,
        now: Date = Date()
    ) -> Int {
        guard startMinute >= 0 && startMinute < 1440 else { return 0 }
        let startDate = workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(startMinute * 60))
        let diffSeconds = now.timeIntervalSince(startDate)
        guard diffSeconds > 0 else { return 0 }
        return Int(floor(diffSeconds / 60.0))
    }

    /// Compact live elapsed duration formatter (e.g. `0 -> 0p`, `45 -> 45p`, `180 -> 3h`, `185 -> 3h05p`).
    /// Never includes seconds.
    public static func formatLiveElapsed(_ totalMinutes: Int) -> String {
        let safe = max(0, totalMinutes)
        if safe == 0 { return "0p" }
        let h = safe / 60
        let m = safe % 60
        if h == 0 { return "\(m)p" }
        if m == 0 { return "\(h)h" }
        return String(format: "%dh%02dp", h, m)
    }

    public static func minuteOfDay(from date: Date, calendar: Calendar = .vietnam) -> Int {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        return (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
    }

    // MARK: - Universal 15-Minute Automatic Attendance Time Suggestions (v2.11.6)

    /// Universal automatic attendance-time suggestion using 15-minute intervals with 4-minute forward tolerance
    /// (applied identically to both check-in and checkout):
    /// - `:00–:10` -> current hour `:00`
    /// - `:11–:25` -> current hour `:15`
    /// - `:26–:40` -> current hour `:30`
    /// - `:41–:55` -> current hour `:45`
    /// - `:56–:59` -> next hour `:00` (clamped at 1440 / 24:00)
    ///
    /// Equivalent calculation: `min(((clamped + 4) / 15) * 15, 1440)`.
    /// Examples: 07:09 -> 07:00, 07:11 -> 07:15, 13:28 -> 13:30, 17:42 -> 17:45, 23:28 -> 23:30.
    public static func suggestedAttendanceMinute(fromMinute actualMinute: Int) -> Int {
        let clamped = max(0, min(actualMinute, 1440))
        if clamped >= 1440 { return 1440 }
        return min(((clamped + 4) / 15) * 15, 1440)
    }

    public static func suggestedAttendanceMinute(from date: Date, calendar: Calendar = .vietnam) -> Int {
        suggestedAttendanceMinute(fromMinute: minuteOfDay(from: date, calendar: calendar))
    }

    /// Automatic check-in start suggestion using the universal 15-minute (4-minute forward tolerance) rule,
    /// capped at `23:55` (`1435`) so `23:56–23:59` never invents `24:00` or next-day attendance.
    /// Note: When the suggested start is up to 4 minutes ahead of `actualMinute` (e.g. `23:28 -> 23:30`),
    /// explicit future-start approval (`allowFutureStartToday`) remains enforced without silent bypass.
    public static func suggestedRoundedStartMinute(fromMinute actualMinute: Int) -> Int {
        let clamped = max(0, min(actualMinute, 23 * 60 + 59))
        return min(suggestedAttendanceMinute(fromMinute: clamped), 23 * 60 + 55)
    }

    public static func suggestedRoundedStartMinute(from date: Date, calendar: Calendar = .vietnam) -> Int {
        suggestedRoundedStartMinute(fromMinute: minuteOfDay(from: date, calendar: calendar))
    }

    /// Maximum authorized payable checkout minute for `actualMinute` under the worker-friendly 15-minute
    /// rounding ceiling, with exact `HH:45` authorizing up to `(HH+1):00`.
    /// Examples: 11:26 -> 11:30, 16:42 -> 16:45, 16:45 -> 17:00, 16:53 -> 17:00, 17:00 -> 17:00, 17:15 -> 17:15.
    ///
    /// Note (v2.11.5): This helper defines the **maximum authorized** manual payable checkout time, strictly
    /// separated from the automatic checkout **suggestion** (`suggestedCheckoutMinute`, 15-min intervals with 4-min forward tolerance).
    public static func maxAuthorizedEndMinute(fromMinute actualMinute: Int) -> Int {
        let clamped = max(0, min(actualMinute, 1440))
        if clamped >= 1440 { return 1440 }
        let hour = clamped / 60
        let minutePart = clamped % 60
        if minutePart == 45 {
            return min((hour + 1) * 60, 1440)
        }
        if minutePart % 15 == 0 {
            return clamped
        }
        return min(((clamped / 15) + 1) * 15, 1440)
    }

    public static func maxAuthorizedEndMinute(from date: Date, calendar: Calendar = .vietnam) -> Int {
        maxAuthorizedEndMinute(fromMinute: minuteOfDay(from: date, calendar: calendar))
    }

    /// Compatibility alias for `maxAuthorizedEndMinute(fromMinute:)` (preserves existing authorization callers).
    public static func suggestedRoundedEndMinute(fromMinute actualMinute: Int) -> Int {
        maxAuthorizedEndMinute(fromMinute: actualMinute)
    }

    public static func suggestedRoundedEndMinute(from date: Date, calendar: Calendar = .vietnam) -> Int {
        maxAuthorizedEndMinute(from: date, calendar: calendar)
    }

    /// Universal automatic checkout suggestion delegating to `suggestedAttendanceMinute(fromMinute:)`:
    /// 15-minute intervals with 4-minute forward tolerance (`min(((clamped + 4) / 15) * 15, 1440)`).
    public static func suggestedCheckoutMinute(fromMinute actualMinute: Int) -> Int {
        suggestedAttendanceMinute(fromMinute: actualMinute)
    }

    public static func suggestedCheckoutMinute(from date: Date, calendar: Calendar = .vietnam) -> Int {
        suggestedCheckoutMinute(fromMinute: minuteOfDay(from: date, calendar: calendar))
    }

    /// Worker-safe checkout suggestion that applies the 15-minute (4-minute forward tolerance) rule without ever
    /// suggesting a time `<= startMinute` or inventing future payable time for recently started workers.
    /// - When the raw suggestion is valid (`> startMinute` and `<= maxAllowedMinute`), returns it directly.
    /// - When the raw suggestion is `<= startMinute` (e.g. recently started worker) or exceeds `maxAllowedMinute`
    ///   (e.g. `23:56–23:59` where single-day picker max is `23:55`), falls back to the largest 5-minute
    ///   boundary `<= actualMinute` that is strictly `> startMinute` (never inventing future payable time),
    ///   else `actualMinute` itself if `> startMinute`.
    /// - If `actualMinute <= startMinute` (premature checkout, blocked by Build 28 guard), returns a
    ///   safe non-exact 5-minute placeholder `> startMinute` for picker display without unlocking confirmation.
    public static func safeSuggestedCheckoutMinute(
        fromMinute actualMinute: Int,
        startMinute: Int? = nil,
        maxAllowedMinute: Int = 23 * 60 + 55
    ) -> Int {
        let clampedActual = max(0, min(actualMinute, 23 * 60 + 59))
        let upper = max(1, min(maxAllowedMinute, 23 * 60 + 59))
        let raw = suggestedCheckoutMinute(fromMinute: clampedActual)

        guard let start = startMinute else {
            if raw >= 1 && raw <= upper { return raw }
            let floor5 = (clampedActual / 5) * 5
            if floor5 >= 1 && floor5 <= upper { return floor5 }
            return min(max(1, clampedActual), upper)
        }

        if raw > start && raw <= upper {
            return raw
        }

        // Fallback without inventing future payable time: prefer 5-min floor <= actualMinute
        let floor5 = (clampedActual / 5) * 5
        if floor5 > start && floor5 <= upper {
            return floor5
        }
        if clampedActual > start && clampedActual <= upper {
            return clampedActual
        }
        if clampedActual > start && clampedActual <= 23 * 60 + 59 {
            return clampedActual
        }

        // Premature checkout display fallback (confirmation remains blocked by Build 28 premature-checkout guard)
        let nextFive = ((start / 5) + 1) * 5
        if nextFive <= upper {
            return nextFive
        }
        return min(start + 1, 23 * 60 + 59)
    }

    public static func safeSuggestedCheckoutMinute(
        from date: Date,
        startMinute: Int? = nil,
        maxAllowedMinute: Int = 23 * 60 + 55,
        calendar: Calendar = .vietnam
    ) -> Int {
        safeSuggestedCheckoutMinute(
            fromMinute: minuteOfDay(from: date, calendar: calendar),
            startMinute: startMinute,
            maxAllowedMinute: maxAllowedMinute
        )
    }

    /// Returns the maximum authorized payable checkout timestamp for `now` under the worker-friendly rounding rule.
    /// Example: at 16:45, payable checkout through 17:00 is authorized; 17:05 is rejected as future.
    public static func maxAuthorizedPayableEndDate(relativeTo now: Date, calendar: Calendar = .vietnam) -> Date {
        let today = WorkDate(date: now, calendar: calendar)
        let maxMinute = maxAuthorizedEndMinute(from: now, calendar: calendar)
        return today.toStartOfDayDate(calendar: calendar).addingTimeInterval(TimeInterval(maxMinute * 60))
    }
}

public enum CurrencyFormatter {
    /// Formats an exact integer VND amount with dot grouping (Vietnamese style), e.g. "245.000 đ".
    public static func formatVND(_ amount: Int, includeSymbol: Bool = true) -> String {
        let sign = amount < 0 ? "-" : ""
        let absValue = abs(amount)
        let digits = String(absValue)
        var grouped = ""
        var count = 0
        for ch in digits.reversed() {
            if count > 0 && count % 3 == 0 {
                grouped.append(".")
            }
            grouped.append(ch)
            count += 1
        }
        let body = sign + String(grouped.reversed())
        return includeSymbol ? "\(body) đ" : body
    }
}

/// Pure, deterministic wheel-selection state for the native two-column time picker (v2.11.0 Build 47 fix).
/// Computes initial `(selectedHour, selectedMinuteInHour)` synchronously before first render so opening an
/// existing historical non-5-minute timestamp (e.g. `08:03`, `11:17`) NEVER triggers a spurious hour-change
/// snap on `.onAppear`, preserving exact untouched timestamps verbatim while snapping to universal 5-minute
/// increments (`00..55`) only when the operator actively moves the hour wheel.
public struct TimePickerWheelState: Sendable, Equatable {
    public var selectedHour: Int
    public var selectedMinuteInHour: Int

    public var totalMinute: Int { selectedHour * 60 + selectedMinuteInHour }

    public static func minutesForHour(
        _ hour: Int,
        existingExactMinute: Int?,
        fiveMinuteProvider: (Int) -> [Int]
    ) -> [Int] {
        var mins = fiveMinuteProvider(hour).map { $0 % 60 }
        if let preserved = existingExactMinute, preserved % 5 != 0, preserved / 60 == hour {
            let m = preserved % 60
            if !mins.contains(m) {
                mins.append(m)
                mins.sort()
            }
        }
        return mins
    }

    public static func availableHours(
        existingExactMinute: Int?,
        fiveMinuteProvider: (Int) -> [Int]
    ) -> [Int] {
        (0...23).filter { !minutesForHour($0, existingExactMinute: existingExactMinute, fiveMinuteProvider: fiveMinuteProvider).isEmpty }
    }

    public static func snapMinuteToNearestFiveMinute(
        in hour: Int,
        preferredMinute: Int,
        existingExactMinute: Int?,
        fiveMinuteProvider: (Int) -> [Int]
    ) -> Int {
        let validFive = fiveMinuteProvider(hour).map { $0 % 60 }
        if validFive.contains(preferredMinute) { return preferredMinute }
        if let nearest = validFive.min(by: { abs($0 - preferredMinute) < abs($1 - preferredMinute) }) {
            return nearest
        }
        return minutesForHour(hour, existingExactMinute: existingExactMinute, fiveMinuteProvider: fiveMinuteProvider).first ?? 0
    }

    public init(
        initialMinute: Int,
        existingExactMinute: Int?,
        fiveMinuteProvider: (Int) -> [Int]
    ) {
        let initH = min(max(initialMinute / 60, 0), 23)
        let initM = min(max(initialMinute % 60, 0), 59)
        let hours = Self.availableHours(existingExactMinute: existingExactMinute, fiveMinuteProvider: fiveMinuteProvider)
        if hours.contains(initH) {
            self.selectedHour = initH
            let minsInHour = Self.minutesForHour(initH, existingExactMinute: existingExactMinute, fiveMinuteProvider: fiveMinuteProvider)
            if minsInHour.contains(initM) {
                self.selectedMinuteInHour = initM
            } else {
                self.selectedMinuteInHour = Self.snapMinuteToNearestFiveMinute(
                    in: initH,
                    preferredMinute: initM,
                    existingExactMinute: existingExactMinute,
                    fiveMinuteProvider: fiveMinuteProvider
                )
            }
        } else if let nearestH = hours.min(by: { abs($0 - initH) < abs($1 - initH) }) {
            self.selectedHour = nearestH
            self.selectedMinuteInHour = Self.snapMinuteToNearestFiveMinute(
                in: nearestH,
                preferredMinute: initM,
                existingExactMinute: existingExactMinute,
                fiveMinuteProvider: fiveMinuteProvider
            )
        } else {
            self.selectedHour = initH
            self.selectedMinuteInHour = initM
        }
    }

    /// Updates state when the operator actively moves the hour wheel to a different hour.
    public mutating func applyHourChange(
        from oldHour: Int,
        to newHour: Int,
        existingExactMinute: Int?,
        fiveMinuteProvider: (Int) -> [Int]
    ) {
        guard oldHour != newHour else { return }
        selectedHour = newHour
        selectedMinuteInHour = Self.snapMinuteToNearestFiveMinute(
            in: newHour,
            preferredMinute: selectedMinuteInHour,
            existingExactMinute: existingExactMinute,
            fiveMinuteProvider: fiveMinuteProvider
        )
    }
}
