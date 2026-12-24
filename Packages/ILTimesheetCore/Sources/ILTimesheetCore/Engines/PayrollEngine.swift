import Foundation

public enum DailyAttendanceStatus: String, Codable, Sendable, Equatable {
    case empty
    case active
    case completed
    case incomplete
}

public struct DailyAttendanceSummary: Sendable, Equatable {
    public let workerId: UUID
    public let workDate: WorkDate
    public let sessions: [AttendanceSession]
    public let totalCompletedMinutes: Int
    public let hourlyRateVND: Int
    public let dailyWageVND: Int
    public let appliedRuleId: UUID
    public let status: DailyAttendanceStatus
    public let hasActiveSession: Bool
    public let hasIncompleteSession: Bool
    public let warnings: [String]

    public var hasAnyWarning: Bool {
        hasActiveSession || hasIncompleteSession || !warnings.isEmpty
    }
}

public enum WeeklyPaymentStatus: String, Codable, Sendable, Equatable {
    case zero
    case unpaid
    case partial
    case paid
    case overpaidAdjustment
}

public struct WeeklyWorkerPayroll: Identifiable, Sendable, Equatable {
    public var id: UUID { worker.id }
    public let worker: Worker
    public let weekStart: WorkDate
    public let weekEnd: WorkDate
    public let dailySummaries: [DailyAttendanceSummary] // 7 days Mon...Sun
    public let totalMinutes: Int
    public let attendanceDayCount: Int
    public let totalWageVND: Int
    public let payments: [PaymentRecord] // active (non-voided) payments
    public let voidedPayments: [PaymentRecord]
    public let totalPaidVND: Int
    public let outstandingVND: Int // totalWageVND - totalPaidVND (negative = overpaid adjustment)
    public let status: WeeklyPaymentStatus
    public let hasActiveSession: Bool
    public let hasIncompleteAttendance: Bool
    public let incompleteWarnings: [String]
    public let hasPostPaymentAdjustment: Bool
    public let equipmentCodesUsed: [String]
    public let siteNamesUsed: [String]
}

public enum PayrollEngine {
    /// Selects the active PayrollRule effective on `date`.
    public static func rule(for date: WorkDate, rules: [PayrollRule]) -> PayrollRule {
        let applicable = rules
            .filter { $0.effectiveFrom <= date }
            .sorted { lhs, rhs in
                if lhs.effectiveFrom != rhs.effectiveFrom {
                    return lhs.effectiveFrom > rhs.effectiveFrom
                }
                return lhs.updatedAt > rhs.updatedAt
            }
        return applicable.first ?? .v1Default
    }

    /// Exact integer-minute daily wage calculation with mandatory upward rounding to `roundingStepVND`.
    /// - 0 minutes -> 0 VND
    /// - < 480 minutes (8h) -> 25,000 VND/h
    /// - >= 480 minutes (8h) -> 30,000 VND/h for the ENTIRE day
    /// - Always round upward to nearest multiple of 5,000 VND.
    public static func dailyWageVND(totalMinutes: Int, rule: PayrollRule = .v1Default) -> Int {
        guard totalMinutes > 0 else { return 0 }
        let hourlyRate = totalMinutes >= rule.thresholdMinutes
            ? rule.rateAtOrAboveThresholdVND
            : rule.rateBelowThresholdVND
        let step = max(1, rule.roundingStepVND)
        // rawVND = (totalMinutes * hourlyRate) / 60
        // ceil(rawVND / step) * step = ceil((totalMinutes * hourlyRate) / (60 * step)) * step
        let numerator = Int64(totalMinutes) * Int64(hourlyRate)
        let denominator = Int64(60) * Int64(step)
        let roundedSteps = (numerator + denominator - 1) / denominator
        return Int(roundedSteps * Int64(step))
    }

    public static func hourlyRateVND(totalMinutes: Int, rule: PayrollRule = .v1Default) -> Int {
        guard totalMinutes > 0 else { return rule.rateBelowThresholdVND }
        return totalMinutes >= rule.thresholdMinutes
            ? rule.rateAtOrAboveThresholdVND
            : rule.rateBelowThresholdVND
    }

    /// Computes a worker's summary for a single calendar date by aggregating ALL sessions
    /// across equipment and work sites BEFORE applying the daily 8h threshold and upward rounding.
    public static func dailySummary(
        workerId: UUID,
        date: WorkDate,
        sessions: [AttendanceSession],
        rules: [PayrollRule] = [.v1Default]
    ) -> DailyAttendanceSummary {
        let daySessions = sessions
            .filter { !$0.isDeleted && $0.workerId == workerId && $0.workDate == date }
            .sorted { lhs, rhs in
                let ls = lhs.startMinute ?? Int.max
                let rs = rhs.startMinute ?? Int.max
                if ls != rs { return ls < rs }
                return (lhs.endMinute ?? Int.max) < (rhs.endMinute ?? Int.max)
            }

        let appliedRule = rule(for: date, rules: rules)

        guard !daySessions.isEmpty else {
            return DailyAttendanceSummary(
                workerId: workerId,
                workDate: date,
                sessions: [],
                totalCompletedMinutes: 0,
                hourlyRateVND: appliedRule.rateBelowThresholdVND,
                dailyWageVND: 0,
                appliedRuleId: appliedRule.id,
                status: .empty,
                hasActiveSession: false,
                hasIncompleteSession: false,
                warnings: []
            )
        }

        var completedMinutes = 0
        var hasActive = false
        var hasIncomplete = false
        var warnings: [String] = []

        for session in daySessions {
            switch session.state {
            case .completed:
                if let dur = session.durationMinutes {
                    completedMinutes += dur
                } else {
                    hasIncomplete = true
                    warnings.append(session.validationIssue ?? "Phiên hoàn thành có giờ không hợp lệ")
                }
            case .active:
                // Active session represents a worker currently working — NOT an attendance error or missing-time warning.
                hasActive = true
            case .incomplete:
                hasIncomplete = true
                warnings.append(session.validationIssue ?? "Thiếu giờ vào hoặc giờ ra (\(session.formattedRangeVietnamese))")
            }
            if session.equipmentId == nil && session.source == .xlsxImport {
                warnings.append("Thiếu mã máy (dữ liệu nhập \(session.formattedRangeVietnamese))")
            }
        }

        // Verify no overlaps among completed sessions on the same day
        let completedList = daySessions.compactMap { s -> (Int, Int, AttendanceSession)? in
            guard s.state == .completed, let st = s.startMinute, let en = s.endMinute, en > st else { return nil }
            return (st, en, s)
        }.sorted { $0.0 < $1.0 }

        if completedList.count > 1 {
            for i in 1..<completedList.count {
                if completedList[i].0 < completedList[i - 1].1 {
                    hasIncomplete = true
                    warnings.append("Phát hiện phiên chồng lấn giờ trong ngày \(date.displayDDMM)")
                }
            }
        }

        let status: DailyAttendanceStatus
        if hasIncomplete {
            status = .incomplete
        } else if hasActive {
            status = .active
        } else {
            status = .completed
        }

        let rate = hourlyRateVND(totalMinutes: completedMinutes, rule: appliedRule)
        let wage = dailyWageVND(totalMinutes: completedMinutes, rule: appliedRule)

        return DailyAttendanceSummary(
            workerId: workerId,
            workDate: date,
            sessions: daySessions,
            totalCompletedMinutes: completedMinutes,
            hourlyRateVND: rate,
            dailyWageVND: wage,
            appliedRuleId: appliedRule.id,
            status: status,
            hasActiveSession: hasActive,
            hasIncompleteSession: hasIncomplete,
            warnings: warnings
        )
    }

    /// Calculates weekly payroll (Mon–Sun) for a single worker.
    /// Weekly total wage = exact sum of individually rounded daily wages.
    public static func weeklyPayroll(
        worker: Worker,
        weekStart: WorkDate,
        sessions: [AttendanceSession],
        payments: [PaymentRecord],
        equipment: [Equipment] = [],
        sites: [WorkSite] = [],
        rules: [PayrollRule] = [.v1Default]
    ) -> WeeklyWorkerPayroll {
        let monday = weekStart.weekStartMonday()
        let days = monday.weekDays()
        let sunday = days[6]

        let workerWeekSessions = sessions.filter {
            !$0.isDeleted && $0.workerId == worker.id && $0.workDate >= monday && $0.workDate <= sunday
        }

        let summaries = days.map { day in
            dailySummary(workerId: worker.id, date: day, sessions: workerWeekSessions, rules: rules)
        }

        let totalMinutes = summaries.reduce(0) { $0 + $1.totalCompletedMinutes }
        let totalWageVND = summaries.reduce(0) { $0 + $1.dailyWageVND }
        let attendanceDayCount = summaries.filter { !$0.sessions.isEmpty }.count

        let weekPaymentsAll = payments
            .filter { $0.workerId == worker.id && $0.weekStart == monday }
            .sorted { $0.paidAt < $1.paidAt }

        let activePayments = weekPaymentsAll.filter { !$0.isVoided }
        let voidedPayments = weekPaymentsAll.filter { $0.isVoided }
        let totalPaidVND = activePayments.reduce(0) { $0 + $1.amountVND }
        let outstandingVND = totalWageVND - totalPaidVND

        let status: WeeklyPaymentStatus
        if totalWageVND == 0 && totalPaidVND == 0 {
            status = .zero
        } else if outstandingVND < 0 {
            status = .overpaidAdjustment
        } else if totalPaidVND == 0 {
            status = .unpaid
        } else if outstandingVND == 0 {
            status = .paid
        } else {
            status = .partial
        }

        let incompleteWarnings = summaries.flatMap { daySummary in
            daySummary.warnings.map { "\(daySummary.workDate.weekdayVietnamese) (\(daySummary.workDate.displayDDMM)): \($0)" }
        }
        let hasActive = summaries.contains { $0.hasActiveSession }
        let hasIncomplete = summaries.contains { $0.hasIncompleteSession }

        let latestPaymentDate = activePayments.map(\.paidAt).max()
        let latestSessionUpdate = workerWeekSessions.map(\.updatedAt).max()
        let hasPostPaymentAdjustment: Bool
        if let payDate = latestPaymentDate, let editDate = latestSessionUpdate {
            hasPostPaymentAdjustment = editDate > payDate && outstandingVND != 0
        } else {
            hasPostPaymentAdjustment = false
        }

        let equipmentById = Dictionary(uniqueKeysWithValues: equipment.map { ($0.id, $0.code) })
        let sitesById = Dictionary(uniqueKeysWithValues: sites.map { ($0.id, $0.name) })

        let eqCodes = Array(Set(workerWeekSessions.compactMap { $0.equipmentId.flatMap { equipmentById[$0] } })).sorted()
        let siteNames = Array(Set(workerWeekSessions.compactMap { $0.siteId.flatMap { sitesById[$0] } })).sorted()

        return WeeklyWorkerPayroll(
            worker: worker,
            weekStart: monday,
            weekEnd: sunday,
            dailySummaries: summaries,
            totalMinutes: totalMinutes,
            attendanceDayCount: attendanceDayCount,
            totalWageVND: totalWageVND,
            payments: activePayments,
            voidedPayments: voidedPayments,
            totalPaidVND: totalPaidVND,
            outstandingVND: outstandingVND,
            status: status,
            hasActiveSession: hasActive,
            hasIncompleteAttendance: hasIncomplete,
            incompleteWarnings: incompleteWarnings,
            hasPostPaymentAdjustment: hasPostPaymentAdjustment,
            equipmentCodesUsed: eqCodes,
            siteNamesUsed: siteNames
        )
    }
}
