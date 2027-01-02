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
    public let dailySummaries: [DailyAttendanceSummary] // 7 consecutive days starting at weekStart
    public let totalMinutes: Int
    public let attendanceDayCount: Int
    public let totalWageVND: Int
    public let payments: [PaymentRecord] // active (non-voided) payments touching this cycle
    public let voidedPayments: [PaymentRecord]
    public let paidByDay: [WorkDate: Int] // explicit per-day allocated paid amounts in this cycle
    public let totalPaidVND: Int
    public let outstandingVND: Int // totalWageVND - totalPaidVND (negative = overpaid adjustment)
    public let status: WeeklyPaymentStatus
    public let hasActiveSession: Bool
    public let hasIncompleteAttendance: Bool
    public let incompleteWarnings: [String]
    public let hasPostPaymentAdjustment: Bool
    public let equipmentCodesUsed: [String]
    public let siteNamesUsed: [String]
    /// When scoped to a specific operational Site, holds that Site's attributed minutes and daily-reconciled wage.
    /// Equal to `totalMinutes` / `totalWageVND` when unscoped or when the worker only worked at one Site that week.
    public let scopedMinutes: Int
    public let scopedAttendanceDayCount: Int
    public let scopedWageVND: Int
    public let isMultiSiteWeek: Bool

    /// Suggested payday (`weekStart + 7 days`, e.g., Sunday following a Sunday–Saturday cycle).
    public var payday: WorkDate {
        weekStart.suggestedPayday
    }
}

public struct PeriodPaidAttribution: Sendable, Equatable {
    public let paidByDay: [WorkDate: Int]
    public let legacyPaidVND: Int
    public let totalPaidVND: Int
    public let activePayments: [PaymentRecord]
    public let voidedPayments: [PaymentRecord]
}

public enum PayrollEngine {
    /// Selects the active PayrollRule effective on `date`.
    public static func rule(for date: WorkDate, rules: [PayrollRule]) -> PayrollRule {
        let effectiveRules = PayrollRule.ensuringCurrentDefaults(in: rules)
        let applicable = effectiveRules
            .filter { $0.effectiveFrom <= date }
            .sorted { lhs, rhs in
                if lhs.effectiveFrom != rhs.effectiveFrom {
                    return lhs.effectiveFrom > rhs.effectiveFrom
                }
                return lhs.updatedAt > rhs.updatedAt
            }
        return applicable.first ?? .v2Default
    }

    /// Exact integer-minute daily wage calculation with universal upward rounding to `roundingStepVND`
    /// (1,000 VND across all historical, present, and future dates under v2.7.5).
    /// - 0 minutes -> 0 VND
    /// - < 480 minutes (8h) -> 25,000 VND/h
    /// - >= 480 minutes (8h) -> 30,000 VND/h for the ENTIRE day
    public static func dailyWageVND(totalMinutes: Int, rule: PayrollRule = .v2Default) -> Int {
        guard totalMinutes > 0 else { return 0 }
        let hourlyRate = totalMinutes >= rule.thresholdMinutes
            ? rule.rateAtOrAboveThresholdVND
            : rule.rateBelowThresholdVND
        // Universal invariant (v2.7.6): daily wages always round upward to 1,000 VND regardless of
        // any legacy or custom rule's serialized `roundingStepVND`.
        let step = PayrollRule.universalRoundingStepVND
        // rawVND = (totalMinutes * hourlyRate) / 60
        // ceil(rawVND / step) * step = ceil((totalMinutes * hourlyRate) / (60 * step)) * step
        let numerator = Int64(totalMinutes) * Int64(hourlyRate)
        let denominator = Int64(60) * Int64(step)
        let roundedSteps = (numerator + denominator - 1) / denominator
        return Int(roundedSteps * Int64(step))
    }

    public static func hourlyRateVND(totalMinutes: Int, rule: PayrollRule = .v2Default) -> Int {
        guard totalMinutes > 0 else { return rule.rateBelowThresholdVND }
        return totalMinutes >= rule.thresholdMinutes
            ? rule.rateAtOrAboveThresholdVND
            : rule.rateBelowThresholdVND
    }

    /// Presentation-only live cumulative duration & estimated daily wage for a worker with an active session.
    /// Reuses exact integer-minute effective-date payroll rules without ever mutating or persisting official payroll.
    /// Safely clamps invalid, future, and stale historical active timestamps to the selected calendar day (`<= 1440 - startMinute`).
    public struct LiveDailyEstimate: Sendable, Equatable {
        public let activeElapsedMinutes: Int
        public let cumulativeMinutes: Int
        public let reachedThreshold: Bool
        public let estimatedWageVND: Int
    }

    public static func liveDailyEstimate(
        completedMinutes: Int,
        activeStartMinute: Int?,
        workDate: WorkDate,
        rule: PayrollRule,
        now: Date = Date(),
        scheduledEndMinute: Int? = nil
    ) -> LiveDailyEstimate {
        let safeCompleted = max(0, completedMinutes)
        let activeElapsed: Int
        if let st = activeStartMinute, st >= 0, st < 1440 {
            let rawElapsed = MinuteFormatter.liveElapsedMinutes(startMinute: st, workDate: workDate, now: now)
            let today = WorkDate(date: now)
            var bounded = workDate < today
                ? min(rawElapsed, max(0, 1440 - st))
                : rawElapsed
            // Never let displayed elapsed minutes tick beyond an authorized scheduled checkout time
            // merely because execution or refresh is briefly delayed.
            if let sched = scheduledEndMinute, sched > st {
                bounded = min(bounded, sched - st)
            }
            activeElapsed = bounded
        } else {
            activeElapsed = 0
        }
        let cumulative = safeCompleted + activeElapsed
        let wage = dailyWageVND(totalMinutes: cumulative, rule: rule)
        return LiveDailyEstimate(
            activeElapsedMinutes: activeElapsed,
            cumulativeMinutes: cumulative,
            reachedThreshold: cumulative >= rule.thresholdMinutes,
            estimatedWageVND: wage
        )
    }

    /// Computes a worker's summary for a single calendar date by aggregating ALL sessions
    /// across equipment and work sites BEFORE applying the daily 8h threshold and upward rounding.
    public static func dailySummary(
        workerId: UUID,
        date: WorkDate,
        sessions: [AttendanceSession],
        rules: [PayrollRule] = PayrollRule.defaultRules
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

    /// Computes an INDEPENDENT Site-scoped daily summary: applies the 8-hour threshold and active
    /// rounding rule strictly to sessions belonging to `siteId` on `date` (never combining hours across Sites).
    public static func dailySiteSummary(
        workerId: UUID,
        date: WorkDate,
        siteId: UUID,
        legacyDefaultSiteId: UUID? = nil,
        allSessions: [AttendanceSession],
        rules: [PayrollRule] = PayrollRule.defaultRules
    ) -> DailyAttendanceSummary {
        let siteSessions = allSessions.filter {
            !$0.isDeleted && $0.workerId == workerId && $0.workDate == date &&
            AttendanceService.sessionMatchesSite($0, siteId: siteId, legacyDefaultSiteId: legacyDefaultSiteId)
        }
        return dailySummary(
            workerId: workerId,
            date: date,
            sessions: siteSessions,
            rules: rules
        )
    }

    /// Computes exact independent-Site daily wage for a worker across a date range `[startDate, endDate]`.
    private static func independentDailyWageMap(
        workerId: UUID,
        startDate: WorkDate,
        endDate: WorkDate,
        sessions: [AttendanceSession],
        rules: [PayrollRule],
        siteId: UUID?,
        legacyDefaultSiteId: UUID?
    ) -> [WorkDate: Int] {
        let relevant = sessions.filter {
            !$0.isDeleted && $0.workerId == workerId && $0.workDate >= startDate && $0.workDate <= endDate &&
            (siteId == nil || AttendanceService.sessionMatchesSite($0, siteId: siteId!, legacyDefaultSiteId: legacyDefaultSiteId))
        }
        let byDate = Dictionary(grouping: relevant, by: \.workDate)
        var map: [WorkDate: Int] = [:]
        for (day, daySessions) in byDate {
            if let siteId {
                map[day] = dailySiteSummary(
                    workerId: workerId, date: day, siteId: siteId,
                    legacyDefaultSiteId: legacyDefaultSiteId, allSessions: daySessions, rules: rules
                ).dailyWageVND
            } else {
                let buckets = Dictionary(grouping: daySessions) { $0.siteId ?? legacyDefaultSiteId }
                map[day] = buckets.values.reduce(0) { acc, list in
                    acc + dailySummary(workerId: workerId, date: day, sessions: list, rules: rules).dailyWageVND
                }
            }
        }
        return map
    }

    /// Overlap-safe payment attribution for a worker over any period `[startDate, endDate]`:
    /// - Payments with explicit `allocations` contribute exact per-day amounts for every `alloc.workDate` in `[startDate, endDate]`,
    ///   guaranteeing overlapping custom cycles NEVER make the same attendance day payable twice.
    /// - Legacy pre-v2.6.0 payments without `allocations` preserve their exact stored period `[weekStart, cycleEnd]`
    ///   without inventing fake allocations: full amount when enclosed in `[startDate, endDate]`, or proportional
    ///   attribution on partial overlap.
    public static func paidAttribution(
        workerId: UUID,
        startDate: WorkDate,
        endDate: WorkDate,
        sessions: [AttendanceSession],
        payments: [PaymentRecord],
        rules: [PayrollRule] = PayrollRule.defaultRules,
        siteId: UUID? = nil,
        legacyDefaultSiteId: UUID? = nil
    ) -> PeriodPaidAttribution {
        let workerPayments = payments
            .filter { $0.workerId == workerId }
            .sorted { $0.paidAt < $1.paidAt }

        var paidByDay: [WorkDate: Int] = [:]
        var allocatedPaidTotal = 0
        var legacyPaidTotal = 0
        var matchingActive: [PaymentRecord] = []
        var matchingVoided: [PaymentRecord] = []

        for p in workerPayments {
            let pStart = p.weekStart
            let pEnd = p.effectiveCycleEnd
            let periodOverlaps = pStart <= endDate && pEnd >= startDate

            if let allocs = p.allocations, !allocs.isEmpty {
                let inRangeAllocs = allocs.filter { $0.workDate >= startDate && $0.workDate <= endDate }
                let touches = !inRangeAllocs.isEmpty || periodOverlaps
                guard touches else { continue }
                if p.isVoided {
                    matchingVoided.append(p)
                } else {
                    matchingActive.append(p)
                    for a in inRangeAllocs {
                        paidByDay[a.workDate, default: 0] += a.amountVND
                        allocatedPaidTotal += a.amountVND
                    }
                }
            } else {
                guard periodOverlaps else { continue }
                if p.isVoided {
                    matchingVoided.append(p)
                } else {
                    matchingActive.append(p)
                    if pStart >= startDate && pEnd <= endDate {
                        legacyPaidTotal += p.amountVND
                    } else {
                        let wageMap = independentDailyWageMap(
                            workerId: workerId,
                            startDate: pStart,
                            endDate: pEnd,
                            sessions: sessions,
                            rules: rules,
                            siteId: siteId,
                            legacyDefaultSiteId: legacyDefaultSiteId
                        )
                        let fullPeriodWage = wageMap.values.reduce(0, +)
                        let overlapStart = max(pStart, startDate)
                        let overlapEnd = min(pEnd, endDate)
                        let overlapWage = wageMap
                            .filter { $0.key >= overlapStart && $0.key <= overlapEnd }
                            .values.reduce(0, +)
                        if fullPeriodWage > 0 && overlapWage > 0 {
                            // Conservative attribution for ambiguous legacy unallocated payments across partial overlaps:
                            // prevents duplicate payment without inventing fake day allocations on historical records.
                            let attributed = min(p.amountVND, overlapWage)
                            legacyPaidTotal += attributed
                        }
                    }
                }
            }
        }

        return PeriodPaidAttribution(
            paidByDay: paidByDay,
            legacyPaidVND: legacyPaidTotal,
            totalPaidVND: allocatedPaidTotal + legacyPaidTotal,
            activePayments: matchingActive,
            voidedPayments: matchingVoided
        )
    }

    /// Deterministic oldest-outstanding-day-first allocation for a new payment in `[cycleStart, cycleStart + 6]`.
    public static func computeOldestDayFirstAllocations(
        worker: Worker,
        cycleStart: WorkDate,
        amountVND: Int,
        sessions: [AttendanceSession],
        payments: [PaymentRecord],
        rules: [PayrollRule] = PayrollRule.defaultRules,
        siteId: UUID? = nil,
        legacyDefaultSiteId: UUID? = nil
    ) -> (allocations: [PaymentDayAllocation], currentOutstandingVND: Int) {
        let days = cycleStart.cycleDays()
        let cycleEnd = days.last ?? cycleStart.cycleEnd
        let wageMap = independentDailyWageMap(
            workerId: worker.id,
            startDate: cycleStart,
            endDate: cycleEnd,
            sessions: sessions,
            rules: rules,
            siteId: siteId,
            legacyDefaultSiteId: legacyDefaultSiteId
        )
        let attr = paidAttribution(
            workerId: worker.id,
            startDate: cycleStart,
            endDate: cycleEnd,
            sessions: sessions,
            payments: payments,
            rules: rules,
            siteId: siteId,
            legacyDefaultSiteId: legacyDefaultSiteId
        )

        let totalWage = days.reduce(0) { $0 + (wageMap[$1] ?? 0) }
        let outstanding = totalWage - attr.totalPaidVND

        // Compute remaining unpaid obligation per day, consuming any legacy unallocated payment oldest-day-first in memory
        var legacyToConsume = attr.legacyPaidVND
        var remainingByDay: [(WorkDate, Int)] = []
        for day in days {
            let wage = wageMap[day] ?? 0
            var rem = max(0, wage - (attr.paidByDay[day] ?? 0))
            if legacyToConsume > 0 && rem > 0 {
                let used = min(rem, legacyToConsume)
                rem -= used
                legacyToConsume -= used
            }
            remainingByDay.append((day, rem))
        }

        var left = max(0, amountVND)
        var result: [PaymentDayAllocation] = []
        for (day, rem) in remainingByDay where left > 0 && rem > 0 {
            let alloc = min(left, rem)
            result.append(PaymentDayAllocation(workDate: day, amountVND: alloc))
            left -= alloc
        }
        return (result, outstanding)
    }

    /// Batch O(S + P + W) 7-day payroll calculation across many workers, pre-grouping sessions and payments
    /// by `workerId` once and sharing equipment/site lookup maps across all workers.
    /// Produces bit-for-bit identical `WeeklyWorkerPayroll` results to calling `weeklyPayroll(...)` per worker.
    public static func weeklyPayrolls(
        for workers: [Worker],
        weekStart: WorkDate,
        sessions: [AttendanceSession],
        payments: [PaymentRecord],
        equipment: [Equipment] = [],
        sites: [WorkSite] = [],
        rules: [PayrollRule] = PayrollRule.defaultRules,
        siteId: UUID? = nil,
        legacyDefaultSiteId: UUID? = nil
    ) -> [WeeklyWorkerPayroll] {
        let sessionsByWorker = Dictionary(grouping: sessions.filter { !$0.isDeleted }, by: \.workerId)
        let paymentsByWorker = Dictionary(grouping: payments, by: \.workerId)
        let equipmentById = Dictionary(uniqueKeysWithValues: equipment.map { ($0.id, $0.code) })
        let sitesById = Dictionary(uniqueKeysWithValues: sites.map { ($0.id, $0.name) })
        let normalizedRules = PayrollRule.ensuringCurrentDefaults(in: rules)

        return workers.map { worker in
            weeklyPayrollPreindexed(
                worker: worker,
                weekStart: weekStart,
                workerSessions: sessionsByWorker[worker.id] ?? [],
                workerPayments: paymentsByWorker[worker.id] ?? [],
                equipmentById: equipmentById,
                sitesById: sitesById,
                rules: normalizedRules,
                siteId: siteId,
                legacyDefaultSiteId: legacyDefaultSiteId
            )
        }
    }

    private static func weeklyPayrollPreindexed(
        worker: Worker,
        weekStart: WorkDate,
        workerSessions: [AttendanceSession],
        workerPayments: [PaymentRecord],
        equipmentById: [UUID: String],
        sitesById: [UUID: String],
        rules: [PayrollRule],
        siteId: UUID?,
        legacyDefaultSiteId: UUID?
    ) -> WeeklyWorkerPayroll {
        let cycleStart = weekStart
        let days = cycleStart.cycleDays()
        let cycleEnd = days.last ?? cycleStart.cycleEnd

        let workerWeekSessions = workerSessions.filter {
            $0.workDate >= cycleStart && $0.workDate <= cycleEnd
        }

        let scopedSessions: [AttendanceSession]
        let displaySummaries: [DailyAttendanceSummary]
        if let siteId {
            scopedSessions = workerWeekSessions.filter {
                AttendanceService.sessionMatchesSite($0, siteId: siteId, legacyDefaultSiteId: legacyDefaultSiteId)
            }
            let scopedByDay = Dictionary(grouping: scopedSessions, by: \.workDate)
            displaySummaries = days.map { day in
                dailySummary(
                    workerId: worker.id,
                    date: day,
                    sessions: scopedByDay[day] ?? [],
                    rules: rules
                )
            }
        } else {
            scopedSessions = workerWeekSessions
            let weekByDay = Dictionary(grouping: workerWeekSessions, by: \.workDate)
            displaySummaries = days.map { day in
                let daySessions = weekByDay[day] ?? []
                let distinctSiteBuckets = Set(daySessions.map { $0.siteId ?? legacyDefaultSiteId })
                if distinctSiteBuckets.count <= 1 {
                    return dailySummary(workerId: worker.id, date: day, sessions: daySessions, rules: rules)
                }
                let base = dailySummary(workerId: worker.id, date: day, sessions: daySessions, rules: rules)
                let independentWageSum = distinctSiteBuckets.reduce(0) { acc, bucketSiteId in
                    let bucketSessions = daySessions.filter { ($0.siteId ?? legacyDefaultSiteId) == bucketSiteId }
                    return acc + dailySummary(workerId: worker.id, date: day, sessions: bucketSessions, rules: rules).dailyWageVND
                }
                return DailyAttendanceSummary(
                    workerId: base.workerId,
                    workDate: base.workDate,
                    sessions: base.sessions,
                    totalCompletedMinutes: base.totalCompletedMinutes,
                    hourlyRateVND: base.hourlyRateVND,
                    dailyWageVND: independentWageSum,
                    appliedRuleId: base.appliedRuleId,
                    status: base.status,
                    hasActiveSession: base.hasActiveSession,
                    hasIncompleteSession: base.hasIncompleteSession,
                    warnings: base.warnings
                )
            }
        }

        let totalMinutes = displaySummaries.reduce(0) { $0 + $1.totalCompletedMinutes }
        let totalWageVND = displaySummaries.reduce(0) { $0 + $1.dailyWageVND }
        let attendanceDayCount = displaySummaries.filter { !$0.sessions.isEmpty }.count

        let attribution = paidAttribution(
            workerId: worker.id,
            startDate: cycleStart,
            endDate: cycleEnd,
            sessions: workerSessions,
            payments: workerPayments,
            rules: rules,
            siteId: siteId,
            legacyDefaultSiteId: legacyDefaultSiteId
        )

        let activePayments = attribution.activePayments
        let voidedPayments = attribution.voidedPayments
        let totalPaidVND = attribution.totalPaidVND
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

        let incompleteWarnings = displaySummaries.flatMap { daySummary in
            daySummary.warnings.map { "\(daySummary.workDate.weekdayVietnamese) (\(daySummary.workDate.displayDDMM)): \($0)" }
        }
        let hasActive = displaySummaries.contains { $0.hasActiveSession }
        let hasIncomplete = displaySummaries.contains { $0.hasIncompleteSession }

        let latestPaymentDate = activePayments.map(\.paidAt).max()
        let latestSessionUpdate = scopedSessions.map(\.updatedAt).max()
        let hasPostPaymentAdjustment: Bool
        if let payDate = latestPaymentDate, let editDate = latestSessionUpdate {
            hasPostPaymentAdjustment = editDate > payDate && outstandingVND != 0
        } else {
            hasPostPaymentAdjustment = false
        }

        let eqCodes = Array(Set(scopedSessions.compactMap { $0.equipmentId.flatMap { equipmentById[$0] } })).sorted(by: VietnameseSearch.compareEquipmentCodes)
        let siteNames = Array(Set(scopedSessions.compactMap { $0.siteId.flatMap { sitesById[$0] } })).sorted()

        return WeeklyWorkerPayroll(
            worker: worker,
            weekStart: cycleStart,
            weekEnd: cycleEnd,
            dailySummaries: displaySummaries,
            totalMinutes: totalMinutes,
            attendanceDayCount: attendanceDayCount,
            totalWageVND: totalWageVND,
            payments: activePayments,
            voidedPayments: voidedPayments,
            paidByDay: attribution.paidByDay,
            totalPaidVND: totalPaidVND,
            outstandingVND: outstandingVND,
            status: status,
            hasActiveSession: hasActive,
            hasIncompleteAttendance: hasIncomplete,
            incompleteWarnings: incompleteWarnings,
            hasPostPaymentAdjustment: hasPostPaymentAdjustment,
            equipmentCodesUsed: eqCodes,
            siteNamesUsed: siteNames,
            scopedMinutes: totalMinutes,
            scopedAttendanceDayCount: attendanceDayCount,
            scopedWageVND: totalWageVND,
            isMultiSiteWeek: false
        )
    }

    /// Calculates 7-day payroll for a single worker starting on exact `weekStart` (NO Monday normalization —
    /// supports Sunday–Saturday default cycles and any custom 7-day cycle) under Independent Site Payroll (`D031`)
    /// and overlap-safe day-obligation payment accounting (`D034`).
    public static func weeklyPayroll(
        worker: Worker,
        weekStart: WorkDate,
        sessions: [AttendanceSession],
        payments: [PaymentRecord],
        equipment: [Equipment] = [],
        sites: [WorkSite] = [],
        rules: [PayrollRule] = PayrollRule.defaultRules,
        siteId: UUID? = nil,
        legacyDefaultSiteId: UUID? = nil
    ) -> WeeklyWorkerPayroll {
        let equipmentById = Dictionary(uniqueKeysWithValues: equipment.map { ($0.id, $0.code) })
        let sitesById = Dictionary(uniqueKeysWithValues: sites.map { ($0.id, $0.name) })
        let workerSessions = sessions.filter { !$0.isDeleted && $0.workerId == worker.id }
        let workerPayments = payments.filter { $0.workerId == worker.id }
        return weeklyPayrollPreindexed(
            worker: worker,
            weekStart: weekStart,
            workerSessions: workerSessions,
            workerPayments: workerPayments,
            equipmentById: equipmentById,
            sitesById: sitesById,
            rules: PayrollRule.ensuringCurrentDefaults(in: rules),
            siteId: siteId,
            legacyDefaultSiteId: legacyDefaultSiteId
        )
    }
}
