import Foundation

public enum ReportPeriodKind: String, CaseIterable, Codable, Sendable, Equatable {
    case week
    case month
    case quarter
    case year
    case custom

    public var displayNameVietnamese: String {
        switch self {
        case .week: return "Tuần"
        case .month: return "Tháng"
        case .quarter: return "Quý"
        case .year: return "Năm"
        case .custom: return "Tùy chọn"
        }
    }
}

public struct ReportQuery: Sendable, Equatable {
    public let periodKind: ReportPeriodKind
    public let startDate: WorkDate
    public let endDate: WorkDate
    public let workerId: UUID?
    public let siteId: UUID?

    public init(
        periodKind: ReportPeriodKind,
        startDate: WorkDate,
        endDate: WorkDate,
        workerId: UUID? = nil,
        siteId: UUID? = nil
    ) {
        self.periodKind = periodKind
        self.startDate = min(startDate, endDate)
        self.endDate = max(startDate, endDate)
        self.workerId = workerId
        self.siteId = siteId
    }

    public static func week(containing date: WorkDate, workerId: UUID? = nil, siteId: UUID? = nil) -> ReportQuery {
        let monday = date.weekStartMonday()
        return ReportQuery(periodKind: .week, startDate: monday, endDate: monday.addingDays(6), workerId: workerId, siteId: siteId)
    }

    public static func month(year: Int, month: Int, workerId: UUID? = nil, siteId: UUID? = nil) -> ReportQuery {
        let r = WorkDate.monthRange(year: year, month: month)
        return ReportQuery(periodKind: .month, startDate: r.start, endDate: r.end, workerId: workerId, siteId: siteId)
    }

    public static func quarter(year: Int, quarter: Int, workerId: UUID? = nil, siteId: UUID? = nil) -> ReportQuery {
        let r = WorkDate.quarterRange(year: year, quarter: quarter)
        return ReportQuery(periodKind: .quarter, startDate: r.start, endDate: r.end, workerId: workerId, siteId: siteId)
    }

    public static func year(_ year: Int, workerId: UUID? = nil, siteId: UUID? = nil) -> ReportQuery {
        let r = WorkDate.yearRange(year: year)
        return ReportQuery(periodKind: .year, startDate: r.start, endDate: r.end, workerId: workerId, siteId: siteId)
    }
}

public struct ReportTimeBucket: Identifiable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let startDate: WorkDate
    public let endDate: WorkDate
    public let uniqueWorkerCount: Int
    public let attendanceDayCount: Int
    public let totalMinutes: Int
    public let totalPayrollVND: Int
}

public struct ReportWorkerRow: Identifiable, Sendable, Equatable {
    public var id: UUID { worker.id }
    public let worker: Worker
    public let attendanceDayCount: Int
    public let totalMinutes: Int
    public let totalPayrollVND: Int
    public let totalPaidVND: Int
    public let outstandingVND: Int
    public let hasIncompleteAttendance: Bool
    public let equipmentCodes: [String]
    public let siteNames: [String]
}

public struct ReportIncompleteWarning: Identifiable, Sendable, Equatable {
    public let id: String
    public let workerId: UUID
    public let workerDisplayName: String
    public let workDate: WorkDate
    public let message: String
}

public struct ReportShiftRow: Identifiable, Sendable, Equatable {
    public let id: String
    public let shift: WorkShift?
    public let label: String
    public let participatingCount: Int
    public let uniqueWorkerCount: Int
    public let totalCompletedMinutes: Int
    public let totalNetAdjustmentMinutes: Int
    public let activeSessionCount: Int
}

public struct ReportSummary: Sendable, Equatable {
    public let query: ReportQuery
    public let uniqueWorkerCount: Int
    public let totalMinutes: Int
    public let attendanceDayCount: Int
    public let totalPayrollVND: Int
    public let totalPaidVND: Int
    public let outstandingVND: Int
    public let incompleteWarnings: [ReportIncompleteWarning]
    public let shiftBreakdown: [ReportShiftRow]
    public let timeSeries: [ReportTimeBucket]
    public let workerRows: [ReportWorkerRow]
    /// True if site filter is active and daily wages were proportionally allocated from full-day thresholded wages.
    public let isSiteAllocated: Bool
    /// True if headline totals exactly match the sum of worker rows and time series.
    public let isReconciled: Bool
}

public enum ReportingEngine {
    /// Generates an exact, reconciled report for any period (Week/Month/Quarter/Year/Custom),
    /// optionally filtered by worker and/or work site under Independent Site Payroll (`D031`).
    ///
    /// Each Site computes its own 8-hour threshold and 5,000 VND upward rounding independently.
    /// When viewing "Tất cả Site" (`siteId == nil`), combined payroll totals are the exact sum of
    /// independent Site totals without recomputing an 8-hour threshold across Sites.
    public static func generate(
        query: ReportQuery,
        db: DatabaseSnapshot
    ) -> ReportSummary {
        let workersById = Dictionary(uniqueKeysWithValues: db.workers.map { ($0.id, $0) })
        let equipmentById = Dictionary(uniqueKeysWithValues: db.equipment.map { ($0.id, $0.code) })
        let sitesById = Dictionary(uniqueKeysWithValues: db.sites.map { ($0.id, $0.name) })
        let legacyDefaultSiteId = AttendanceService.canonicalLegacyDefaultSiteId(in: db.sites)

        // Filter non-deleted sessions inside date range, worker filter, and Site filter (if set).
        let rangeSessions = db.sessions.filter { session in
            guard !session.isDeleted,
                  session.workDate >= query.startDate,
                  session.workDate <= query.endDate else {
                return false
            }
            if let filterWorker = query.workerId, session.workerId != filterWorker {
                return false
            }
            if let filterSite = query.siteId,
               !AttendanceService.sessionMatchesSite(session, siteId: filterSite, legacyDefaultSiteId: legacyDefaultSiteId) {
                return false
            }
            return true
        }

        // Group by (workerId, workDate) and compute each Site bucket's daily wage independently
        struct WorkerDayKey: Hashable {
            let workerId: UUID
            let workDate: WorkDate
        }
        let sessionsByWorkerDay = Dictionary(grouping: rangeSessions) {
            WorkerDayKey(workerId: $0.workerId, workDate: $0.workDate)
        }

        struct DayContribution {
            let workerId: UUID
            let workDate: WorkDate
            let minutes: Int
            let payrollVND: Int
            let hasIncomplete: Bool
            let warnings: [String]
            let equipmentIds: Set<UUID>
            let siteIds: Set<UUID>
        }

        var contributions: [DayContribution] = []
        var incompleteWarnings: [ReportIncompleteWarning] = []

        for (key, daySessions) in sessionsByWorkerDay {
            let sessionsBySite = Dictionary(grouping: daySessions) { $0.siteId ?? legacyDefaultSiteId }
            var totalDayMinutes = 0
            var totalDayWage = 0
            var anyIncomplete = false
            var dayWarnings: [String] = []

            for (_, siteSessions) in sessionsBySite {
                let siteSummary = PayrollEngine.dailySummary(
                    workerId: key.workerId,
                    date: key.workDate,
                    sessions: siteSessions,
                    rules: db.payrollRules
                )
                totalDayMinutes += siteSummary.totalCompletedMinutes
                totalDayWage += siteSummary.dailyWageVND
                if siteSummary.hasIncompleteSession { anyIncomplete = true }
                dayWarnings.append(contentsOf: siteSummary.warnings)
            }

            contributions.append(DayContribution(
                workerId: key.workerId,
                workDate: key.workDate,
                minutes: totalDayMinutes,
                payrollVND: totalDayWage,
                hasIncomplete: anyIncomplete,
                warnings: dayWarnings,
                equipmentIds: Set(daySessions.compactMap(\.equipmentId)),
                siteIds: Set(daySessions.compactMap(\.siteId))
            ))

            if !dayWarnings.isEmpty {
                let workerName = workersById[key.workerId]?.displayNameWithBirthYear ?? "Nhân công"
                for w in dayWarnings {
                    incompleteWarnings.append(ReportIncompleteWarning(
                        id: "\(key.workerId.uuidString)|\(key.workDate.isoString)|\(w)",
                        workerId: key.workerId,
                        workerDisplayName: workerName,
                        workDate: key.workDate,
                        message: w
                    ))
                }
            }
        }

        // Compute paid amounts per worker for weeks intersecting [startDate, endDate].
        // Note: Payments are weekly (keyed by weekStart Monday). For a week fully inside the report range,
        // include 100% of active payments for that week. For partial weeks at month/quarter/custom boundaries
        // (or site-filtered reports), attribute the week's paid amount proportionally to the payroll earned
        // within the queried scope so paid + outstanding always reconciles!
        var workerPaidMap: [UUID: Int] = [:]
        let relevantWeeks = Set(
            WorkDate.dates(from: query.startDate, to: query.endDate).map { $0.weekStartMonday() }
        )

        let workerIdsWithActivity = Set(contributions.map(\.workerId))
        let workerIdsWithPayments = Set(
            db.payments.filter { p in
                guard !p.isVoided && relevantWeeks.contains(p.weekStart) else { return false }
                if let filterSite = query.siteId {
                    return workersById[p.workerId]?.siteId == filterSite
                }
                return true
            }.map(\.workerId)
        )
        var allWorkerIds = workerIdsWithActivity.union(workerIdsWithPayments)
        if let filterWorker = query.workerId {
            allWorkerIds = allWorkerIds.intersection([filterWorker])
        }

        // Pre-calculate each worker's contributions grouped by weekStart
        let contribByWorkerWeek = Dictionary(grouping: contributions) { c in
            "\(c.workerId.uuidString)|\(c.workDate.weekStartMonday().isoString)"
        }

        for workerId in allWorkerIds {
            guard let worker = workersById[workerId] else { continue }
            var totalAttributedPaid = 0

            for weekStart in relevantWeeks {
                let weekEnd = weekStart.addingDays(6)
                let weekPayments = db.payments.filter {
                    !$0.isVoided && $0.workerId == workerId && $0.weekStart == weekStart
                }
                let weekPaid = weekPayments.reduce(0) { $0 + $1.amountVND }
                guard weekPaid > 0 else { continue }

                let weekFullyInside = weekStart >= query.startDate && weekEnd <= query.endDate
                if weekFullyInside {
                    totalAttributedPaid += weekPaid
                } else {
                    // Proportionally attribute weekly payment to the portion of that week's payroll inside the query
                    let fullWeekPayroll = PayrollEngine.weeklyPayroll(
                        worker: worker,
                        weekStart: weekStart,
                        sessions: db.sessions,
                        payments: [],
                        rules: db.payrollRules,
                        siteId: query.siteId,
                        legacyDefaultSiteId: legacyDefaultSiteId
                    ).totalWageVND
                    let scopeWeekPayroll = (contribByWorkerWeek["\(workerId.uuidString)|\(weekStart.isoString)"] ?? [])
                        .reduce(0) { $0 + $1.payrollVND }
                    if fullWeekPayroll > 0 && scopeWeekPayroll > 0 {
                        let attributed = Int((Int64(weekPaid) * Int64(scopeWeekPayroll) + Int64(fullWeekPayroll) / 2) / Int64(fullWeekPayroll))
                        totalAttributedPaid += attributed
                    }
                }
            }
            workerPaidMap[workerId] = totalAttributedPaid
        }

        // Build worker rows
        let contribByWorker = Dictionary(grouping: contributions, by: \.workerId)
        var workerRows: [ReportWorkerRow] = []

        for workerId in allWorkerIds {
            guard let worker = workersById[workerId] else { continue }
            let list = contribByWorker[workerId] ?? []
            let daysCount = list.count
            let mins = list.reduce(0) { $0 + $1.minutes }
            let wage = list.reduce(0) { $0 + $1.payrollVND }
            let paid = workerPaidMap[workerId] ?? 0
            let outstanding = wage - paid
            let hasInc = list.contains(where: \.hasIncomplete)
            let eqCodes = Array(Set(list.flatMap(\.equipmentIds).compactMap { equipmentById[$0] }))
                .sorted(by: VietnameseSearch.compareEquipmentCodes)
            let sNames = Array(Set(list.flatMap(\.siteIds).compactMap { sitesById[$0] })).sorted()

            if daysCount > 0 || paid > 0 {
                workerRows.append(ReportWorkerRow(
                    worker: worker,
                    attendanceDayCount: daysCount,
                    totalMinutes: mins,
                    totalPayrollVND: wage,
                    totalPaidVND: paid,
                    outstandingVND: outstanding,
                    hasIncompleteAttendance: hasInc,
                    equipmentCodes: eqCodes,
                    siteNames: sNames
                ))
            }
        }

        workerRows.sort { lhs, rhs in
            if lhs.totalPayrollVND != rhs.totalPayrollVND {
                return lhs.totalPayrollVND > rhs.totalPayrollVND
            }
            return VietnameseSearch.compareWorkers(lhs.worker, rhs.worker)
        }

        // Build time series buckets
        let timeSeries = buildTimeSeries(
            query: query,
            contributions: contributions.map { ($0.workerId, $0.workDate, $0.minutes, $0.payrollVND) }
        )

        let totalMinutes = workerRows.reduce(0) { $0 + $1.totalMinutes }
        let attendanceDayCount = workerRows.reduce(0) { $0 + $1.attendanceDayCount }
        let totalPayrollVND = workerRows.reduce(0) { $0 + $1.totalPayrollVND }
        let totalPaidVND = workerRows.reduce(0) { $0 + $1.totalPaidVND }
        let outstandingVND = totalPayrollVND - totalPaidVND
        let uniqueWorkers = workerRows.filter { $0.attendanceDayCount > 0 }.count

        let tsPayroll = timeSeries.reduce(0) { $0 + $1.totalPayrollVND }
        let tsMinutes = timeSeries.reduce(0) { $0 + $1.totalMinutes }
        let tsDays = timeSeries.reduce(0) { $0 + $1.attendanceDayCount }
        let rowOutstanding = workerRows.reduce(0) { $0 + $1.outstandingVND }
        let isReconciled = (tsPayroll == totalPayrollVND) &&
            (tsMinutes == totalMinutes) &&
            (tsDays == attendanceDayCount) &&
            (rowOutstanding == outstandingVND)

        incompleteWarnings.sort {
            if $0.workDate != $1.workDate { return $0.workDate < $1.workDate }
            return $0.workerDisplayName < $1.workerDisplayName
        }

        // Build shift-level comparison breakdown scoped by OPERATIONAL shift date (`effectiveShiftDate`),
        // so overnight evening shifts (e.g. 20:30–00:30 split across Dec 24 & Dec 25) attribute all
        // segments to their originating shift date without corrupting calendar-day payroll totals!
        let scopedSessionsForShifts = db.sessions.filter { session in
            guard !session.isDeleted,
                  session.effectiveShiftDate >= query.startDate,
                  session.effectiveShiftDate <= query.endDate else {
                return false
            }
            if let filterWorker = query.workerId, session.workerId != filterWorker {
                return false
            }
            if let filterSite = query.siteId,
               !AttendanceService.sessionMatchesSite(session, siteId: filterSite, legacyDefaultSiteId: legacyDefaultSiteId) {
                return false
            }
            return true
        }
        let shiftBreakdown = buildShiftBreakdown(
            sessions: scopedSessionsForShifts,
            schedules: db.shiftSchedules
        )

        return ReportSummary(
            query: query,
            uniqueWorkerCount: uniqueWorkers,
            totalMinutes: totalMinutes,
            attendanceDayCount: attendanceDayCount,
            totalPayrollVND: totalPayrollVND,
            totalPaidVND: totalPaidVND,
            outstandingVND: outstandingVND,
            incompleteWarnings: incompleteWarnings,
            shiftBreakdown: shiftBreakdown,
            timeSeries: timeSeries,
            workerRows: workerRows,
            isSiteAllocated: false,
            isReconciled: isReconciled
        )
    }

    private static func buildShiftBreakdown(
        sessions: [AttendanceSession],
        schedules: [ShiftScheduleConfig]
    ) -> [ReportShiftRow] {
        struct ShiftDayWorkerKey: Hashable {
            let workerId: UUID
            let workDate: WorkDate
            let shift: WorkShift?
        }

        let groupedByShift = Dictionary(grouping: sessions) { session in
            ShiftEngine.resolvedShift(for: session, schedules: schedules)
        }

        var rows: [ReportShiftRow] = []
        for shift in WorkShift.allCases {
            let shiftSessions = groupedByShift[shift] ?? []
            let byWorkerDay = Dictionary(grouping: shiftSessions) {
                ShiftDayWorkerKey(workerId: $0.workerId, workDate: $0.effectiveShiftDate, shift: shift)
            }
            var totalCompleted = 0
            var totalNetAdj = 0
            var activeCount = 0
            for (key, group) in byWorkerDay {
                let summary = ShiftEngine.workerShiftSummary(
                    workerId: key.workerId,
                    shift: shift,
                    date: key.workDate,
                    sessions: group,
                    schedules: schedules
                )
                totalCompleted += summary.completedMinutes
                if let net = summary.netAdjustmentMinutes {
                    totalNetAdj += net
                }
                if summary.activeSession != nil {
                    activeCount += 1
                }
            }
            rows.append(ReportShiftRow(
                id: shift.rawValue,
                shift: shift,
                label: shift.displayNameVietnamese,
                participatingCount: byWorkerDay.count,
                uniqueWorkerCount: Set(shiftSessions.map(\.workerId)).count,
                totalCompletedMinutes: totalCompleted,
                totalNetAdjustmentMinutes: totalNetAdj,
                activeSessionCount: activeCount
            ))
        }

        if let unclassified = groupedByShift[nil], !unclassified.isEmpty {
            let byWorkerDay = Dictionary(grouping: unclassified) {
                ShiftDayWorkerKey(workerId: $0.workerId, workDate: $0.effectiveShiftDate, shift: nil)
            }
            let totalCompleted = unclassified.compactMap(\.durationMinutes).reduce(0, +)
            let activeCount = unclassified.filter { $0.state == .active }.count
            rows.append(ReportShiftRow(
                id: "unclassified",
                shift: nil,
                label: "Chưa phân ca",
                participatingCount: byWorkerDay.count,
                uniqueWorkerCount: Set(unclassified.map(\.workerId)).count,
                totalCompletedMinutes: totalCompleted,
                totalNetAdjustmentMinutes: 0,
                activeSessionCount: activeCount
            ))
        }

        return rows
    }

    private static func buildTimeSeries(
        query: ReportQuery,
        contributions: [(workerId: UUID, workDate: WorkDate, minutes: Int, payrollVND: Int)]
    ) -> [ReportTimeBucket] {
        let allDates = WorkDate.dates(from: query.startDate, to: query.endDate)
        guard !allDates.isEmpty else { return [] }

        let useMonthly = query.periodKind == .year || allDates.count > 120
        let useWeekly = !useMonthly && (query.periodKind == .quarter || allDates.count > 45)

        if useMonthly {
            var buckets: [(key: String, label: String, start: WorkDate, end: WorkDate)] = []
            var seen = Set<String>()
            for d in allDates {
                let key = String(format: "%04d-%02d", d.year, d.month)
                if !seen.contains(key) {
                    seen.insert(key)
                    let r = WorkDate.monthRange(year: d.year, month: d.month)
                    buckets.append((key, "Thg \(d.month)/\(d.year)", max(r.start, query.startDate), min(r.end, query.endDate)))
                }
            }
            return buckets.map { b in
                let matched = contributions.filter { $0.workDate >= b.start && $0.workDate <= b.end }
                return ReportTimeBucket(
                    id: b.key,
                    label: b.label,
                    startDate: b.start,
                    endDate: b.end,
                    uniqueWorkerCount: Set(matched.map(\.workerId)).count,
                    attendanceDayCount: matched.count,
                    totalMinutes: matched.reduce(0) { $0 + $1.minutes },
                    totalPayrollVND: matched.reduce(0) { $0 + $1.payrollVND }
                )
            }
        } else if useWeekly {
            var buckets: [(key: String, label: String, start: WorkDate, end: WorkDate)] = []
            var seen = Set<WorkDate>()
            for d in allDates {
                let mon = d.weekStartMonday()
                if !seen.contains(mon) {
                    seen.insert(mon)
                    let bStart = max(mon, query.startDate)
                    let bEnd = min(mon.addingDays(6), query.endDate)
                    buckets.append((mon.isoString, "\(bStart.displayDDMM)–\(bEnd.displayDDMM)", bStart, bEnd))
                }
            }
            return buckets.map { b in
                let matched = contributions.filter { $0.workDate >= b.start && $0.workDate <= b.end }
                return ReportTimeBucket(
                    id: b.key,
                    label: b.label,
                    startDate: b.start,
                    endDate: b.end,
                    uniqueWorkerCount: Set(matched.map(\.workerId)).count,
                    attendanceDayCount: matched.count,
                    totalMinutes: matched.reduce(0) { $0 + $1.minutes },
                    totalPayrollVND: matched.reduce(0) { $0 + $1.payrollVND }
                )
            }
        } else {
            return allDates.map { day in
                let matched = contributions.filter { $0.workDate == day }
                return ReportTimeBucket(
                    id: day.isoString,
                    label: "\(day.shortWeekdayVietnamese) \(day.displayDDMM)",
                    startDate: day,
                    endDate: day,
                    uniqueWorkerCount: Set(matched.map(\.workerId)).count,
                    attendanceDayCount: matched.count,
                    totalMinutes: matched.reduce(0) { $0 + $1.minutes },
                    totalPayrollVND: matched.reduce(0) { $0 + $1.payrollVND }
                )
            }
        }
    }
}
