import Foundation

/// Reference schedule window for a shift on a specific calendar date.
public struct ShiftWindow: Sendable, Equatable {
    public let shift: WorkShift
    public let startMinute: Int
    public let endMinute: Int
    public let standardDurationMinutes: Int
    public let isCustomEveningSchedule: Bool

    public init(
        shift: WorkShift,
        startMinute: Int,
        endMinute: Int,
        standardDurationMinutes: Int = 240,
        isCustomEveningSchedule: Bool = false
    ) {
        self.shift = shift
        self.startMinute = startMinute
        self.endMinute = endMinute
        self.standardDurationMinutes = standardDurationMinutes
        self.isCustomEveningSchedule = isCustomEveningSchedule
    }

    public var crossesMidnight: Bool { endMinute > 1440 }
    public var endMinuteOfDay: Int { endMinute > 1440 ? endMinute - 1440 : endMinute }

    public var formattedRangeClock: String {
        "\(MinuteFormatter.formatClockColon(startMinute))–\(MinuteFormatter.formatClockColonWithNextDay(endMinute))"
    }

    public var formattedRangeVietnamese: String {
        "\(MinuteFormatter.formatClockVietnamese(startMinute))–\(MinuteFormatter.formatClockVietnameseWithNextDay(endMinute))"
    }

    public func startDate(on date: WorkDate) -> Date {
        date.toStartOfDayDate().addingTimeInterval(TimeInterval(startMinute * 60))
    }

    public func endDate(on date: WorkDate) -> Date {
        date.toStartOfDayDate().addingTimeInterval(TimeInterval(endMinute * 60))
    }
}

public enum WorkerShiftStatus: String, Sendable, Equatable {
    case notStarted
    case active
    case completed
    case incomplete

    public var displayLabelVietnamese: String {
        switch self {
        case .notStarted: return "Chưa vào ca"
        case .active: return "Đang làm"
        case .completed: return "Đã ra ca"
        case .incomplete: return "Chưa chốt giờ"
        }
    }
}

/// Authoritative per-worker summary for one shift on one calendar date.
/// Standard 4-hour duration (240 minutes) is a reference only — payable minutes are always
/// exact completed session minutes aggregated across the full calendar day by `PayrollEngine`.
public struct WorkerShiftSummary: Sendable, Equatable {
    public let workerId: UUID
    public let workDate: WorkDate
    public let shift: WorkShift
    public let window: ShiftWindow
    public let sessions: [AttendanceSession]
    public let status: WorkerShiftStatus
    public let participated: Bool
    public let completedMinutes: Int
    public let activeSession: AttendanceSession?
    /// Elapsed minutes of the currently active session (only when `workDate == today`),
    /// explicitly separated from finalized `completedMinutes`.
    public let provisionalElapsedMinutes: Int?
    public let actualStartMinute: Int?
    public let actualEndMinute: Int?
    /// Positive = arrived earlier than standard shift start; Negative = arrived late.
    public let arrivalDeltaMinutes: Int?
    /// Positive = stayed later than standard shift end; Negative = left early.
    public let departureDeltaMinutes: Int?
    /// Total unpaid gap minutes between completed sessions within this shift.
    public let internalBreakMinutes: Int
    /// Exact net adjustment relative to `window.standardDurationMinutes` (240 min).
    /// `nil` if worker did not participate, has an active session, or has incomplete attendance.
    public let netAdjustmentMinutes: Int?
    public let hasMissingEquipment: Bool

    /// Concise Vietnamese adjustment description using unified compact duration notation
    /// (e.g. "Sớm 0.5h", "Muộn 15p", "Về sớm 1.5h", "Về muộn 2h10p").
    public var adjustmentHighlightsVietnamese: [String] {
        guard participated else { return [] }
        var tags: [String] = []
        if let arr = arrivalDeltaMinutes {
            if arr < 0 { tags.append("Muộn \(MinuteFormatter.formatDurationShortVietnamese(-arr))") }
            else if arr > 0 { tags.append("Sớm \(MinuteFormatter.formatDurationShortVietnamese(arr))") }
        }
        if let dep = departureDeltaMinutes {
            if dep < 0 { tags.append("Về sớm \(MinuteFormatter.formatDurationShortVietnamese(-dep))") }
            else if dep > 0 { tags.append("Về muộn \(MinuteFormatter.formatDurationShortVietnamese(dep))") }
        }
        if internalBreakMinutes > 0 {
            tags.append("Nghỉ giữa ca \(MinuteFormatter.formatDurationShortVietnamese(internalBreakMinutes))")
        }
        return tags
    }

    /// Returns signed net adjustment ONLY when nonzero (`nil` when exact 4h / on-time).
    public var formattedNetAdjustmentVietnamese: String? {
        guard let net = netAdjustmentMinutes, net != 0 else { return nil }
        return ShiftEngine.formatSignedMinutes(net)
    }
}

public struct ShiftOverviewMetrics: Sendable, Equatable {
    public let shift: WorkShift
    public let window: ShiftWindow
    public let participatingWorkerCount: Int
    public let activeWorkerCount: Int
    public let completedWorkerCount: Int
    public let incompleteWorkerCount: Int
    public let totalCompletedMinutes: Int
    public let unclassifiedSessionCount: Int
}

public struct CheckoutPreviewSummary: Sendable, Equatable {
    public let startMinute: Int
    public let endMinute: Int
    public let sessionDurationMinutes: Int
    public let totalShiftCompletedMinutes: Int
    public let netShiftAdjustmentMinutes: Int?
    public let shiftWindow: ShiftWindow?
    public let isValid: Bool
    public let isScheduledFuture: Bool
    public let validationMessage: String?

    public init(
        startMinute: Int,
        endMinute: Int,
        sessionDurationMinutes: Int,
        totalShiftCompletedMinutes: Int,
        netShiftAdjustmentMinutes: Int?,
        shiftWindow: ShiftWindow?,
        isValid: Bool,
        isScheduledFuture: Bool = false,
        validationMessage: String?
    ) {
        self.startMinute = startMinute
        self.endMinute = endMinute
        self.sessionDurationMinutes = sessionDurationMinutes
        self.totalShiftCompletedMinutes = totalShiftCompletedMinutes
        self.netShiftAdjustmentMinutes = netShiftAdjustmentMinutes
        self.shiftWindow = shiftWindow
        self.isValid = isValid
        self.isScheduledFuture = isScheduledFuture
        self.validationMessage = validationMessage
    }
}

public enum ShiftEngine {
    public static let morningStartMinute = 7 * 60        // 07:00
    public static let morningEndMinute = 11 * 60         // 11:00
    public static let afternoonStartMinute = 13 * 60     // 13:00
    public static let afternoonEndMinute = 17 * 60       // 17:00
    public static let eveningStartMinute = 18 * 60       // 18:00
    public static let eveningEndMinute = 22 * 60         // 22:00

    /// Returns the configured fixed-shift window for a given shift under `SiteShiftConfig` (v2.12.0).
    public static func window(
        for shift: WorkShift,
        config: SiteShiftConfig
    ) -> ShiftWindow {
        let range = config.range(for: shift)
        return ShiftWindow(
            shift: shift,
            startMinute: range.startMinute,
            endMinute: range.endMinute,
            standardDurationMinutes: range.durationMinutes
        )
    }

    /// Suggests the most relevant operational shift for the current Vietnam local time using `SiteShiftConfig`.
    public static func suggestedShift(
        at now: Date = Date(),
        config: SiteShiftConfig
    ) -> WorkShift {
        let nowMin = MinuteFormatter.minuteOfDay(from: now)
        if nowMin < config.morning.endMinute {
            return .morning
        } else if nowMin < config.afternoon.endMinute {
            return .afternoon
        } else {
            return .evening
        }
    }

    /// Authoritative shift-boundary validation (v2.12.0):
    /// - start must be >= shift start and < shift end
    /// - end must be <= shift end and strictly > start
    /// Never silently clamps or alters entered values.
    public static func validateShiftBounds(
        startMinute: Int,
        endMinute: Int?,
        shift: WorkShift,
        window: ShiftTimeRange,
        requireConcreteEnd: Bool = true
    ) -> String? {
        let rangeText = window.formattedWallClockRangeVietnamese
        if startMinute < window.startMinute || startMinute >= window.endMinute {
            return "Giờ vào \(shift.displayNameVietnamese) phải nằm trong khung \(rangeText)"
        }
        guard let endMinute else {
            return requireConcreteEnd
                ? "Phiên \(shift.displayNameVietnamese) cần giờ ra trong khung \(rangeText)"
                : nil
        }
        if endMinute <= startMinute {
            return "Giờ ra phải lớn hơn giờ vào"
        }
        if endMinute > window.endMinute {
            return "Giờ ra \(shift.displayNameVietnamese) không được vượt quá \(MinuteFormatter.formatWallClockVietnamese(window.endMinute)) (khung \(rangeText))"
        }
        return nil
    }

    /// Clamps the universal 15-minute checkout suggestion within an active session's shift bounds
    /// so early checkout suggestions never default outside the shift's configured range.
    public static func clampedSuggestedCheckoutMinute(
        nowMinute: Int,
        startMinute: Int,
        shiftEndMinute: Int?
    ) -> Int {
        let raw = MinuteFormatter.safeSuggestedCheckoutMinute(fromMinute: nowMinute)
        let upper = shiftEndMinute ?? 1435
        let lower = min(upper, max(startMinute + 5, 5))
        return min(max(raw, lower), upper)
    }

    /// Returns the reference window for a given shift on a calendar date.
    public static func window(
        for shift: WorkShift,
        on date: WorkDate,
        schedules: [ShiftScheduleConfig] = []
    ) -> ShiftWindow {
        switch shift {
        case .morning:
            return ShiftWindow(
                shift: .morning,
                startMinute: morningStartMinute,
                endMinute: morningEndMinute,
                standardDurationMinutes: 240
            )
        case .afternoon:
            return ShiftWindow(
                shift: .afternoon,
                startMinute: afternoonStartMinute,
                endMinute: afternoonEndMinute,
                standardDurationMinutes: 240
            )
        case .evening:
            if let custom = schedules.first(where: { !$0.isDeleted && $0.workDate == date }) {
                return ShiftWindow(
                    shift: .evening,
                    startMinute: custom.eveningStartMinute,
                    endMinute: custom.eveningEndMinute,
                    standardDurationMinutes: 240,
                    isCustomEveningSchedule: true
                )
            }
            return ShiftWindow(
                shift: .evening,
                startMinute: ShiftScheduleConfig.defaultEveningStartMinute,
                endMinute: ShiftScheduleConfig.defaultEveningEndMinute,
                standardDurationMinutes: 240,
                isCustomEveningSchedule: false
            )
        }
    }

    /// Suggests the most relevant operational shift for the current Vietnam local time.
    public static func suggestedShift(
        at now: Date = Date(),
        schedules: [ShiftScheduleConfig] = []
    ) -> WorkShift {
        let today = WorkDate(date: now)
        let nowMin = MinuteFormatter.minuteOfDay(from: now)
        let eveningWin = window(for: .evening, on: today, schedules: schedules)
        let eveningCutoff = max(afternoonEndMinute, eveningWin.startMinute - 30)
        if nowMin < 12 * 60 + 30 {
            return .morning
        } else if nowMin < eveningCutoff {
            return .afternoon
        } else {
            return .evening
        }
    }

    /// Resolves a session's shift classification.
    /// - Explicit `session.shift` is ALWAYS respected verbatim (even when actual hours extend beyond standard shift bounds).
    /// - Legacy/imported sessions (`session.shift == nil`) are derived ONLY when unambiguous;
    ///   ambiguous multi-shift spans or missing-start records return `nil` ("Chưa phân ca") without modifying actual times.
    public static func resolvedShift(
        for session: AttendanceSession,
        schedules: [ShiftScheduleConfig] = []
    ) -> WorkShift? {
        if let explicit = session.shift {
            return explicit
        }
        guard let start = session.startMinute else {
            return nil
        }

        let eveningWin = window(for: .evening, on: session.effectiveShiftDate, schedules: schedules)
        let eveningLowerBound = min(17 * 60 + 30, max(afternoonEndMinute + 15, eveningWin.startMinute - 30))

        // Unambiguous morning: starts [05:00, 12:00) and (active/open OR ends <= 12:45)
        if start >= 5 * 60 && start < 12 * 60 {
            if let end = session.endMinute {
                return end <= 12 * 60 + 45 ? .morning : nil
            }
            return .morning
        }

        // Unambiguous afternoon: starts [12:15, eveningLowerBound) and (active/open OR ends <= max(18:15, eveningStart + 15))
        if start >= 12 * 60 + 15 && start < eveningLowerBound {
            let afternoonUpperEnd = max(18 * 60 + 15, eveningWin.startMinute + 15)
            if let end = session.endMinute {
                return end <= afternoonUpperEnd ? .afternoon : nil
            }
            return .afternoon
        }

        // Unambiguous evening: starts >= eveningLowerBound
        if start >= eveningLowerBound {
            return .evening
        }

        return nil
    }

    /// Automatically classifies a session interval into `.morning`, `.afternoon`, or `.evening`
    /// using the date's shift schedules without ever splitting continuous multi-shift intervals.
    /// Examples:
    /// - 07:00–11:00 -> .morning
    /// - 13:00–17:00 -> .afternoon
    /// - 12:45–17:00 -> .afternoon (early arrival)
    /// - 18:00–21:00 -> .evening
    public static func classifyShift(
        startMinute: Int,
        endMinute: Int?,
        on date: WorkDate,
        schedules: [ShiftScheduleConfig] = []
    ) -> WorkShift? {
        let probe = AttendanceSession(
            workerId: UUID(),
            workDate: date,
            startMinute: startMinute,
            endMinute: endMinute,
            state: endMinute == nil ? .active : .completed,
            shift: nil
        )
        if let resolved = resolvedShift(for: probe, schedules: schedules) {
            return resolved
        }
        // Handle borderline early afternoon starts (12:00..12:14) ending within afternoon window
        let eveningWin = window(for: .evening, on: date, schedules: schedules)
        let afternoonUpperEnd = max(18 * 60 + 15, eveningWin.startMinute + 15)
        if startMinute >= 12 * 60 && startMinute < 12 * 60 + 15 {
            if let end = endMinute {
                return end <= afternoonUpperEnd ? .afternoon : nil
            }
            return .afternoon
        }
        return nil
    }

    /// Computes a single worker's summary and adjustments for one shift on one operational shift date.
    /// Overnight split segments carry `shiftDate == date` so all segments across midnight aggregate into one shift.
    public static func workerShiftSummary(
        workerId: UUID,
        shift: WorkShift,
        date: WorkDate,
        sessions: [AttendanceSession],
        schedules: [ShiftScheduleConfig] = [],
        now: Date = Date()
    ) -> WorkerShiftSummary {
        let win = window(for: shift, on: date, schedules: schedules)

        func relativeStart(_ session: AttendanceSession) -> Int? {
            guard let s = session.startMinute else { return nil }
            return s + date.days(until: session.workDate) * 1440
        }

        func relativeEnd(_ session: AttendanceSession) -> Int? {
            guard let e = session.endMinute else { return nil }
            return e + date.days(until: session.workDate) * 1440
        }

        let matching = sessions
            .filter { !$0.isDeleted && $0.workerId == workerId && $0.effectiveShiftDate == date && resolvedShift(for: $0, schedules: schedules) == shift }
            .sorted { lhs, rhs in
                let ls = relativeStart(lhs) ?? Int.max
                let rs = relativeStart(rhs) ?? Int.max
                if ls != rs { return ls < rs }
                return (relativeEnd(lhs) ?? Int.max) < (relativeEnd(rhs) ?? Int.max)
            }

        guard !matching.isEmpty else {
            return WorkerShiftSummary(
                workerId: workerId,
                workDate: date,
                shift: shift,
                window: win,
                sessions: [],
                status: .notStarted,
                participated: false,
                completedMinutes: 0,
                activeSession: nil,
                provisionalElapsedMinutes: nil,
                actualStartMinute: nil,
                actualEndMinute: nil,
                arrivalDeltaMinutes: nil,
                departureDeltaMinutes: nil,
                internalBreakMinutes: 0,
                netAdjustmentMinutes: nil,
                hasMissingEquipment: false
            )
        }

        let completedSessions = matching.filter { $0.state == .completed && $0.durationMinutes != nil }
        let completedMinutes = completedSessions.compactMap(\.durationMinutes).reduce(0, +)
        let activeSession = matching.first(where: { $0.state == .active })
        let hasIncomplete = matching.contains(where: { $0.state == .incomplete || ($0.state == .completed && $0.durationMinutes == nil) })
        let hasMissingEquipment = matching.contains(where: { $0.equipmentId == nil })

        let status: WorkerShiftStatus
        if hasIncomplete {
            status = .incomplete
        } else if activeSession != nil {
            status = .active
        } else {
            status = .completed
        }

        let actualStart = matching.compactMap { relativeStart($0) }.min()
        let actualEnd: Int? = (activeSession == nil && !hasIncomplete) ? completedSessions.compactMap { relativeEnd($0) }.max() : nil

        let arrivalDelta = actualStart.map { win.startMinute - $0 }
        let departureDelta = actualEnd.map { $0 - win.endMinute }

        // Sum unpaid breaks strictly between consecutive completed sessions inside this shift
        // (midnight-split segments with 24:00 -> 00:00 have nextStart == prevEnd == 1440, producing 0 break!)
        var internalBreak = 0
        if completedSessions.count > 1 {
            for i in 1..<completedSessions.count {
                if let prevEnd = relativeEnd(completedSessions[i - 1]),
                   let nextStart = relativeStart(completedSessions[i]),
                   nextStart > prevEnd {
                    internalBreak += (nextStart - prevEnd)
                }
            }
        }

        let provisionalElapsed: Int?
        if let active = activeSession, let st = active.startMinute {
            let startInstant = active.workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(st * 60))
            let dayDiff = date.days(until: WorkDate(date: now))
            if (0...1).contains(dayDiff) && now >= startInstant {
                provisionalElapsed = max(0, Int(now.timeIntervalSince(startInstant) / 60.0))
            } else {
                provisionalElapsed = nil
            }
        } else {
            provisionalElapsed = nil
        }

        // Net adjustment relative to standard 240-minute reference is finalized ONLY when no active/incomplete session remains.
        // Note: arrivalDelta + departureDelta - internalBreak == completedMinutes - 240 (zero double-counting).
        let netAdjustment: Int? = (status == .completed) ? (completedMinutes - win.standardDurationMinutes) : nil

        return WorkerShiftSummary(
            workerId: workerId,
            workDate: date,
            shift: shift,
            window: win,
            sessions: matching,
            status: status,
            participated: true,
            completedMinutes: completedMinutes,
            activeSession: activeSession,
            provisionalElapsedMinutes: provisionalElapsed,
            actualStartMinute: actualStart,
            actualEndMinute: actualEnd,
            arrivalDeltaMinutes: arrivalDelta,
            departureDeltaMinutes: departureDelta,
            internalBreakMinutes: internalBreak,
            netAdjustmentMinutes: netAdjustment,
            hasMissingEquipment: hasMissingEquipment
        )
    }

    /// Aggregates operational KPIs for a single shift on an operational shift date.
    public static func shiftOverview(
        shift: WorkShift,
        date: WorkDate,
        sessions: [AttendanceSession],
        schedules: [ShiftScheduleConfig] = [],
        now: Date = Date()
    ) -> ShiftOverviewMetrics {
        let win = window(for: shift, on: date, schedules: schedules)
        let operationalSessions = sessions.filter { !$0.isDeleted && $0.effectiveShiftDate == date }
        let shiftSessions = operationalSessions.filter { resolvedShift(for: $0, schedules: schedules) == shift }
        let unclassifiedCount = operationalSessions.filter { resolvedShift(for: $0, schedules: schedules) == nil }.count

        let workerIds = Set(shiftSessions.map(\.workerId))
        var activeCount = 0
        var completedCount = 0
        var incompleteCount = 0
        var totalCompletedMins = 0

        for wId in workerIds {
            let summary = workerShiftSummary(
                workerId: wId,
                shift: shift,
                date: date,
                sessions: shiftSessions,
                schedules: schedules,
                now: now
            )
            totalCompletedMins += summary.completedMinutes
            switch summary.status {
            case .active: activeCount += 1
            case .completed: completedCount += 1
            case .incomplete: incompleteCount += 1
            case .notStarted: break
            }
        }

        return ShiftOverviewMetrics(
            shift: shift,
            window: win,
            participatingWorkerCount: workerIds.count,
            activeWorkerCount: activeCount,
            completedWorkerCount: completedCount,
            incompleteWorkerCount: incompleteCount,
            totalCompletedMinutes: totalCompletedMins,
            unclassifiedSessionCount: unclassifiedCount
        )
    }

    /// Computes a live checkout preview before the operator taps confirm — never mutates state.
    /// Rejects future checkout timestamps (`proposedEndDate > now` at minute granularity) and supports overnight checkouts.
    public static func checkoutPreview(
        session: AttendanceSession,
        proposedEndDate: Date,
        allDaySessions: [AttendanceSession],
        schedules: [ShiftScheduleConfig] = [],
        now: Date = Date()
    ) -> CheckoutPreviewSummary {
        let operationalDate = session.effectiveShiftDate
        let startMin = session.startMinute ?? 0
        let startOffset = operationalDate.days(until: session.workDate) * 1440
        let relStart = startMin + startOffset

        let endDate = WorkDate(date: proposedEndDate)
        let endMinOfDay = MinuteFormatter.minuteOfDay(from: proposedEndDate)
        let endOffset = operationalDate.days(until: endDate) * 1440
        let relEnd = endMinOfDay + endOffset

        let resolved = resolvedShift(for: session, schedules: schedules)
        let win = resolved.map { window(for: $0, on: operationalDate, schedules: schedules) }

        let today = WorkDate(date: now)
        let nowMinute = MinuteFormatter.minuteOfDay(from: now)
        let isScheduledFutureCandidate =
            session.workDate == today && endDate == today && endMinOfDay > nowMinute && endMinOfDay <= 23 * 60 + 55

        if !isScheduledFutureCandidate && !AttendanceService.hasSessionStartArrived(workDate: session.workDate, startMinute: startMin, relativeTo: now) {
            return CheckoutPreviewSummary(
                startMinute: relStart,
                endMinute: relEnd,
                sessionDurationMinutes: 0,
                totalShiftCompletedMinutes: 0,
                netShiftAdjustmentMinutes: nil,
                shiftWindow: win,
                isValid: false,
                validationMessage: "Chưa đến giờ vào ca (\(MinuteFormatter.formatClockColon(startMin))). Không thể ra ca trước giờ vào."
            )
        }

        guard relEnd > relStart else {
            return CheckoutPreviewSummary(
                startMinute: relStart,
                endMinute: relEnd,
                sessionDurationMinutes: 0,
                totalShiftCompletedMinutes: 0,
                netShiftAdjustmentMinutes: nil,
                shiftWindow: win,
                isValid: false,
                validationMessage: "Giờ ra phải lớn hơn giờ vào (\(MinuteFormatter.formatClockColonWithNextDay(relStart)))."
            )
        }

        if endDate > today {
            return CheckoutPreviewSummary(
                startMinute: relStart,
                endMinute: relEnd,
                sessionDurationMinutes: 0,
                totalShiftCompletedMinutes: 0,
                netShiftAdjustmentMinutes: nil,
                shiftWindow: win,
                isValid: false,
                isScheduledFuture: false,
                validationMessage: "Không hỗ trợ ra ca sang ngày hôm sau. Giờ ra muộn nhất là 23h55 trong ngày."
            )
        }

        let isScheduledFuture = (session.workDate == today && endDate == today && endMinOfDay > nowMinute)
        if isScheduledFuture && endMinOfDay > 23 * 60 + 55 {
            return CheckoutPreviewSummary(
                startMinute: relStart,
                endMinute: relEnd,
                sessionDurationMinutes: 0,
                totalShiftCompletedMinutes: 0,
                netShiftAdjustmentMinutes: nil,
                shiftWindow: win,
                isValid: false,
                isScheduledFuture: true,
                validationMessage: "Giờ hẹn tự ra ca muộn nhất là 23h55 trong ngày."
            )
        }

        // Reject overlap with worker's other sessions on the same date
        let sameDay = allDaySessions.filter { !$0.isDeleted && $0.workerId == session.workerId && $0.workDate == session.workDate }
        if let overlap = SessionTextParser.findOverlap(
            startMinute: startMin,
            endMinute: min(relEnd, 1440),
            existingSessions: sameDay,
            excludingSessionId: session.id
        ) {
            return CheckoutPreviewSummary(
                startMinute: relStart,
                endMinute: relEnd,
                sessionDurationMinutes: 0,
                totalShiftCompletedMinutes: 0,
                netShiftAdjustmentMinutes: nil,
                shiftWindow: win,
                isValid: false,
                isScheduledFuture: isScheduledFuture,
                validationMessage: "Khoảng giờ bị trùng với phiên \(overlap.formattedRangeVietnamese)."
            )
        }

        let thisDuration = relEnd - relStart
        let earlierShiftMinutes: Int
        if let shift = resolved {
            earlierShiftMinutes = allDaySessions
                .filter { !$0.isDeleted && $0.id != session.id && $0.workerId == session.workerId && $0.effectiveShiftDate == operationalDate && $0.state == .completed && resolvedShift(for: $0, schedules: schedules) == shift }
                .compactMap(\.durationMinutes)
                .reduce(0, +)
        } else {
            earlierShiftMinutes = 0
        }

        let totalShiftMins = earlierShiftMinutes + thisDuration
        let netAdj = win.map { totalShiftMins - $0.standardDurationMinutes }

        return CheckoutPreviewSummary(
            startMinute: relStart,
            endMinute: relEnd,
            sessionDurationMinutes: thisDuration,
            totalShiftCompletedMinutes: totalShiftMins,
            netShiftAdjustmentMinutes: netAdj,
            shiftWindow: win,
            isValid: true,
            isScheduledFuture: isScheduledFuture,
            validationMessage: nil
        )
    }

    /// Convenience overload accepting a minute offset relative to `session.effectiveShiftDate` 00:00 (supports `> 1440` for next-day checkout).
    public static func checkoutPreview(
        session: AttendanceSession,
        proposedEndMinute: Int,
        allDaySessions: [AttendanceSession],
        schedules: [ShiftScheduleConfig] = [],
        now: Date = Date()
    ) -> CheckoutPreviewSummary {
        let proposedDate = session.effectiveShiftDate.toStartOfDayDate().addingTimeInterval(TimeInterval(proposedEndMinute * 60))
        return checkoutPreview(
            session: session,
            proposedEndDate: proposedDate,
            allDaySessions: allDaySessions,
            schedules: schedules,
            now: now
        )
    }

    /// Formats a shift's sessions cleanly for display, merging split midnight segments (`splitGroupId`)
    /// back into a single human-readable range such as `"20h30–00h30 (+1 ngày)"`.
    public static func formatShiftSessionsDisplay(_ sessions: [AttendanceSession], operationalDate: WorkDate) -> String {
        let sorted = sessions.sorted { lhs, rhs in
            let ls = (lhs.startMinute ?? Int.max) + operationalDate.days(until: lhs.workDate) * 1440
            let rs = (rhs.startMinute ?? Int.max) + operationalDate.days(until: rhs.workDate) * 1440
            if ls != rs { return ls < rs }
            return (lhs.endMinute ?? Int.max) < (rhs.endMinute ?? Int.max)
        }

        var parts: [String] = []
        var i = 0
        while i < sorted.count {
            let current = sorted[i]
            if let gid = current.splitGroupId,
               current.state == .completed,
               let s1 = current.startMinute {
                var endRel = (current.endMinute ?? 1440) + operationalDate.days(until: current.workDate) * 1440
                let startRel = s1 + operationalDate.days(until: current.workDate) * 1440
                var j = i + 1
                while j < sorted.count, sorted[j].splitGroupId == gid, sorted[j].state == .completed {
                    if let ej = sorted[j].endMinute {
                        endRel = max(endRel, ej + operationalDate.days(until: sorted[j].workDate) * 1440)
                    }
                    j += 1
                }
                if j > i + 1 {
                    parts.append("\(MinuteFormatter.formatClockVietnameseWithNextDay(startRel))–\(MinuteFormatter.formatClockVietnameseWithNextDay(endRel))")
                    i = j
                    continue
                }
            }
            parts.append(current.formattedRangeVietnamese)
            i += 1
        }
        return parts.joined(separator: ", ")
    }

    public static func formatSignedMinutes(_ delta: Int) -> String {
        if delta == 0 { return "0h" }
        let sign = delta > 0 ? "+" : "−"
        return "\(sign)\(MinuteFormatter.formatDurationShortVietnamese(abs(delta)))"
    }

    /// Returns `true` when an `.active` session belongs to ANY prior calendar day in `Asia/Ho_Chi_Minh`.
    /// Authoritative policy (v2.9.0): IL Timesheet does NOT support ongoing overnight work —
    /// once the Vietnam calendar date advances past `session.workDate` (or `session.effectiveShiftDate`),
    /// the session is unconditionally stale, must transition to `.incomplete` (without inventing an end time),
    /// and its equipment lock must be released so today's operations are never blocked.
    public static func isStalePreviousDayActive(
        _ session: AttendanceSession,
        schedules: [ShiftScheduleConfig] = [],
        now: Date = Date()
    ) -> Bool {
        guard !session.isDeleted && session.state == .active else { return false }
        let today = WorkDate(date: now)
        return session.workDate < today || session.effectiveShiftDate < today
    }

    /// Returns all active sessions from prior operational dates that are now stale/unresolved.
    public static func staleActiveSessions(
        in db: DatabaseSnapshot,
        now: Date = Date()
    ) -> [AttendanceSession] {
        db.sessions
            .filter { isStalePreviousDayActive($0, schedules: db.shiftSchedules, now: now) }
            .sorted { lhs, rhs in
                if lhs.effectiveShiftDate != rhs.effectiveShiftDate {
                    return lhs.effectiveShiftDate > rhs.effectiveShiftDate
                }
                return (lhs.startMinute ?? 0) < (rhs.startMinute ?? 0)
            }
    }
}
