import SwiftUI
import ILTimesheetCore

private struct AttendanceEditTarget: Identifiable {
    let worker: Worker
    let workDate: WorkDate
    var id: String { "\(workDate.isoString)|\(worker.id.uuidString)" }
}

private struct CheckInSheetTarget: Identifiable {
    let id = UUID()
    let preselectedWorker: Worker?
    let shift: WorkShift?
    let restoredDraft: CheckInDraft?
    init(preselectedWorker: Worker? = nil, shift: WorkShift? = nil, restoredDraft: CheckInDraft? = nil) {
        self.preselectedWorker = preselectedWorker
        self.shift = shift
        self.restoredDraft = restoredDraft
    }
}

private struct CheckOutSheetTarget: Identifiable {
    let id = UUID()
    let shift: WorkShift?
    let unclassifiedOnly: Bool
    let restoredDraft: CheckOutDraft?
    init(shift: WorkShift? = nil, unclassifiedOnly: Bool = false, restoredDraft: CheckOutDraft? = nil) {
        self.shift = shift
        self.unclassifiedOnly = unclassifiedOnly
        self.restoredDraft = restoredDraft
    }
}

private struct DailyWorkerRowItem: Identifiable {
    let id: String
    let workDate: WorkDate
    let worker: Worker
    /// Strictly scoped to the selected shift (or legacy unclassified view) so statuses, timers, and Stop buttons never leak across shifts.
    let summary: DailyAttendanceSummary
    /// Whole-day summary across all shifts for the same worker on `workDate` (used for whole-day payroll/8h threshold visibility).
    let wholeDaySummary: DailyAttendanceSummary
}

private struct DailyAttendanceSnapshot {
    let workDate: WorkDate
    let filter: AttendanceTabView.DailyStatusFilter
    let selectedShift: WorkShift
    let viewingLegacyUnclassified: Bool
    let selectedSiteId: UUID?
    let searchText: String
    let stalePreviousDaySessions: [AttendanceSession]
    /// Whole-day unfiltered worker summaries (Hero Daily Summary — immune to shift tab switches AND search queries).
    let wholeDayEntries: [DailyAttendanceSummary]
    let wholeDayParticipatingCount: Int
    let wholeDayActiveCount: Int
    let wholeDayCompletedCount: Int
    let wholeDayIncompleteCount: Int
    let wholeDayTotalCompletedMinutes: Int
    let wholeDayTotalWageVND: Int
    /// Strictly shift-scoped (or legacy unclassified) worker rows for the selected scope.
    let allEntries: [DailyWorkerRowItem]
    let activeRows: [DailyWorkerRowItem]
    let incompleteRows: [DailyWorkerRowItem]
    let completedRows: [DailyWorkerRowItem]
    let unrecordedSearchWorkers: [Worker]
    let totalParticipatingCount: Int
    let activeCount: Int
    let completedCount: Int
    let incompleteCount: Int
    let totalCompletedMinutes: Int
    let totalWageVND: Int
    let completedOnlyWageVND: Int
    let activeCountForCheckoutButton: Int
    let shiftWorkerCounts: [WorkShift: Int]
    let shiftActiveCounts: [WorkShift: Int]
    let unclassifiedWorkerCount: Int
    let unclassifiedActiveCount: Int

    /// Deterministic container identity scoped to date, shift/legacy scope, filter, and Site so switches never retain stale cards or closures.
    var listIdentity: String {
        let scopeSegment = viewingLegacyUnclassified ? "unclassified" : selectedShift.rawValue
        return "\(workDate.isoString)|\(scopeSegment)|\(filter.rawValue)|\(selectedSiteId?.uuidString ?? "all")"
    }

    var availableFilterOptions: [AttendanceTabView.DailyStatusFilter] {
        incompleteCount > 0
            ? [.all, .active, .completed, .incomplete]
            : [.all, .active, .completed]
    }

    var hasAnyVisibleRows: Bool {
        !activeRows.isEmpty || !incompleteRows.isEmpty || !completedRows.isEmpty || !unrecordedSearchWorkers.isEmpty
    }

    func badgeCount(for option: AttendanceTabView.DailyStatusFilter) -> Int {
        switch option {
        case .all: return totalParticipatingCount
        case .active: return activeCount
        case .completed: return completedCount
        case .incomplete: return incompleteCount
        }
    }
}

private extension Worker {
    /// Quiet compact identity beside the worker's name (`1978`, `••••••••4821`, or `1978 · ••••••••4821`).
    var compactIdentityText: String? {
        switch (birthYear, maskedCCCD) {
        case (let year?, let masked?): return "\(year) · \(masked)"
        case (let year?, nil): return String(year)
        case (nil, let masked?): return masked
        case (nil, nil): return nil
        }
    }
}

struct AttendanceTabView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    let onOpenSettings: () -> Void

    @State private var searchText = ""
    @State private var statusFilter: DailyStatusFilter = Self.initialFilterFromLaunchArgs()
    @State private var selectedShift: WorkShift = ShiftEngine.suggestedShift(at: Date(), config: .default)
    @State private var hasManualShiftSelection = false
    @State private var viewLegacyUnclassified = false
    @State private var showDatePickerSheet = false
    @State private var checkInSheetTarget: CheckInSheetTarget? = nil
    @State private var checkOutSheetTarget: CheckOutSheetTarget? = nil
    @State private var showDiscardDraftAlert = false
    @State private var showDiscardCheckOutDraftAlert = false
    @State private var foregroundTick = Date()

    private static func initialFilterFromLaunchArgs() -> DailyStatusFilter {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--filter-incomplete") { return .incomplete }
        if args.contains("--filter-active") { return .active }
        if args.contains("--filter-completed") { return .completed }
        #endif
        return .all
    }

    @State private var returningCheckInWorker: Worker? = nil
    @State private var checkoutTarget: (worker: Worker, session: AttendanceSession)? = nil
    @State private var editingTarget: AttendanceEditTarget? = nil

    enum DailyStatusFilter: String, CaseIterable, Identifiable {
        case all = "Tất cả"
        case active = "Đang làm"
        case completed = "Đã xong"
        case incomplete = "Thiếu giờ"
        var id: String { rawValue }
    }

    // MARK: - Single Coherent Per-Render Daily Snapshot (Scoped to Active Operational Site)

    private func buildSnapshot(eqCodeById: [UUID: String]) -> DailyAttendanceSnapshot {
        let targetDate = store.selectedDate
        let activeSiteId = store.resolvedDefaultSiteId
        let legacyDefaultSiteId = store.legacyDefaultSiteId
        let allDaySessions = store.db.sessions.filter { !$0.isDeleted && $0.workDate == targetDate }
        let siteDaySessions: [AttendanceSession] = {
            guard let activeSiteId else { return allDaySessions }
            return allDaySessions.filter {
                AttendanceService.sessionMatchesSite($0, siteId: activeSiteId, legacyDefaultSiteId: legacyDefaultSiteId)
            }
        }()

        let staleSessions = ShiftEngine.staleActiveSessions(in: store.db).filter { session in
            guard let activeSiteId else { return true }
            return AttendanceService.sessionMatchesSite(session, siteId: activeSiteId, legacyDefaultSiteId: legacyDefaultSiteId)
        }

        let sessionsByWorker = Dictionary(grouping: siteDaySessions, by: \.workerId)
        let activeWorkerIdsOnDate = Set(siteDaySessions.filter { $0.state == .active }.map(\.workerId))
        var shiftWorkerSets: [WorkShift: Set<UUID>] = [.morning: [], .afternoon: [], .evening: []]
        var shiftActiveSets: [WorkShift: Set<UUID>] = [.morning: [], .afternoon: [], .evening: []]
        var unclassifiedWorkers = Set<UUID>()
        var unclassifiedActives = Set<UUID>()
        for s in siteDaySessions {
            if let sh = s.shift {
                shiftWorkerSets[sh, default: []].insert(s.workerId)
                if s.state == .active {
                    shiftActiveSets[sh, default: []].insert(s.workerId)
                }
            } else {
                unclassifiedWorkers.insert(s.workerId)
                if s.state == .active {
                    unclassifiedActives.insert(s.workerId)
                }
            }
        }

        // 1. Whole-day unfiltered summaries (Hero Daily Summary — strictly immune to shift switches AND search!)
        var wholeDaySummaryByWorkerId: [UUID: DailyAttendanceSummary] = [:]
        var wholeDayEntries: [DailyAttendanceSummary] = []
        wholeDayEntries.reserveCapacity(sessionsByWorker.count)
        for (workerId, workerSessions) in sessionsByWorker where !workerSessions.isEmpty {
            let summary = PayrollEngine.dailySummary(
                workerId: workerId,
                date: targetDate,
                sessions: workerSessions,
                rules: store.db.payrollRules
            )
            if !summary.sessions.isEmpty {
                wholeDaySummaryByWorkerId[workerId] = summary
                wholeDayEntries.append(summary)
            }
        }
        let wholeDayActiveCount = wholeDayEntries.filter(\.hasActiveSession).count
        let wholeDayCompletedCount = wholeDayEntries.filter { !$0.hasActiveSession && !$0.hasIncompleteSession && $0.status == .completed }.count
        let wholeDayIncompleteCount = wholeDayEntries.filter(\.hasIncompleteSession).count
        let wholeDayTotalCompletedMinutes = wholeDayEntries.reduce(0) { $0 + $1.totalCompletedMinutes }
        let wholeDayTotalWageVND = wholeDayEntries.reduce(0) { $0 + $1.dailyWageVND }

        // 2. Strictly shift-scoped (or legacy unclassified) sessions for the attendance list, filter counts, and Stop buttons
        let effectiveViewingLegacy = viewLegacyUnclassified && !unclassifiedWorkers.isEmpty
        let scopedDaySessions = siteDaySessions.filter { s in
            effectiveViewingLegacy ? (s.shift == nil) : (s.shift == selectedShift)
        }
        let scopedSessionsByWorker = Dictionary(grouping: scopedDaySessions, by: \.workerId)
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        let candidateWorkers = store.db.workers.filter { scopedSessionsByWorker[$0.id] != nil }
        let filteredWorkers: [Worker] = trimmedQuery.isEmpty
            ? candidateWorkers
            : candidateWorkers.filter { worker in
                if VietnameseSearch.matches(query: trimmedQuery, target: worker.searchableText) {
                    return true
                }
                let eqCodes = (scopedSessionsByWorker[worker.id] ?? [])
                    .compactMap { $0.equipmentId.flatMap { eqCodeById[$0] } }
                    .joined(separator: " ")
                return !eqCodes.isEmpty && VietnameseSearch.matches(query: trimmedQuery, target: eqCodes)
            }

        var allEntries: [DailyWorkerRowItem] = []
        allEntries.reserveCapacity(filteredWorkers.count)
        let siteSegment = activeSiteId?.uuidString ?? "all"
        let scopeSegment = effectiveViewingLegacy ? "unclassified" : selectedShift.rawValue
        for worker in filteredWorkers {
            let scopedSessions = scopedSessionsByWorker[worker.id] ?? []
            guard !scopedSessions.isEmpty else { continue }
            let scopedSummary = PayrollEngine.dailySummary(
                workerId: worker.id,
                date: targetDate,
                sessions: scopedSessions,
                rules: store.db.payrollRules
            )
            guard !scopedSummary.sessions.isEmpty else { continue }
            let wholeDaySummary = wholeDaySummaryByWorkerId[worker.id] ?? scopedSummary
            let sectionSegment: String
            if scopedSummary.hasActiveSession {
                sectionSegment = "active"
            } else if scopedSummary.hasIncompleteSession {
                sectionSegment = "incomplete"
            } else {
                sectionSegment = "completed"
            }
            allEntries.append(DailyWorkerRowItem(
                id: "\(sectionSegment)|\(scopeSegment)|\(targetDate.isoString)|\(siteSegment)|\(worker.id.uuidString)",
                workDate: targetDate,
                worker: worker,
                summary: scopedSummary,
                wholeDaySummary: wholeDaySummary
            ))
        }

        allEntries.sort { VietnameseSearch.compareWorkers($0.worker, $1.worker) }

        let allActive = allEntries.filter { $0.summary.hasActiveSession }
        let allIncompleteOnly = allEntries.filter { !$0.summary.hasActiveSession && $0.summary.hasIncompleteSession }
        let allCompleted = allEntries.filter { !$0.summary.hasActiveSession && !$0.summary.hasIncompleteSession && $0.summary.status == .completed }

        let totalMinutes = allEntries.reduce(0) { $0 + $1.summary.totalCompletedMinutes }
        let totalWage = allEntries.reduce(0) { $0 + $1.summary.dailyWageVND }
        let completedOnlyWage = allCompleted.reduce(0) { $0 + $1.summary.dailyWageVND }

        // Canonical filter partitioning (D048 — matches Web partitionAttendanceRows):
        // Filtering changes visibility ONLY — never a worker's rendered state or available actions.
        // Active workers who ALSO have an incomplete session remain in `activeRows` (preserving
        // live elapsed, ~wage, and direct Stop checkout) while ALSO appearing under `Thiếu giờ`.
        let visibleActive: [DailyWorkerRowItem]
        let visibleIncomplete: [DailyWorkerRowItem]
        let visibleCompleted: [DailyWorkerRowItem]
        switch statusFilter {
        case .all:
            visibleActive = allActive
            visibleIncomplete = allIncompleteOnly
            visibleCompleted = allCompleted
        case .active:
            visibleActive = allActive
            visibleIncomplete = []
            visibleCompleted = []
        case .completed:
            visibleActive = []
            visibleIncomplete = []
            visibleCompleted = allCompleted
        case .incomplete:
            visibleActive = allActive.filter { $0.summary.hasIncompleteSession }
            visibleIncomplete = allIncompleteOnly
            visibleCompleted = []
        }

        let unrecordedMatches: [Worker] = {
            guard !trimmedQuery.isEmpty else { return [] }
            let participatingIds = Set(scopedSessionsByWorker.keys)
            return VietnameseSearch.searchWorkers(
                query: trimmedQuery,
                in: store.db.workers,
                includeInactive: false,
                siteId: activeSiteId
            ).filter { !participatingIds.contains($0.id) }
        }()

        return DailyAttendanceSnapshot(
            workDate: targetDate,
            filter: statusFilter,
            selectedShift: selectedShift,
            viewingLegacyUnclassified: effectiveViewingLegacy,
            selectedSiteId: activeSiteId,
            searchText: searchText,
            stalePreviousDaySessions: staleSessions,
            wholeDayEntries: wholeDayEntries,
            wholeDayParticipatingCount: wholeDayEntries.count,
            wholeDayActiveCount: wholeDayActiveCount,
            wholeDayCompletedCount: wholeDayCompletedCount,
            wholeDayIncompleteCount: wholeDayIncompleteCount,
            wholeDayTotalCompletedMinutes: wholeDayTotalCompletedMinutes,
            wholeDayTotalWageVND: wholeDayTotalWageVND,
            allEntries: allEntries,
            activeRows: visibleActive,
            incompleteRows: visibleIncomplete,
            completedRows: visibleCompleted,
            unrecordedSearchWorkers: unrecordedMatches,
            totalParticipatingCount: allEntries.count,
            activeCount: allActive.count,
            completedCount: allCompleted.count,
            incompleteCount: allEntries.filter { $0.summary.hasIncompleteSession }.count,
            totalCompletedMinutes: totalMinutes,
            totalWageVND: totalWage,
            completedOnlyWageVND: completedOnlyWage,
            activeCountForCheckoutButton: activeWorkerIdsOnDate.count,
            shiftWorkerCounts: shiftWorkerSets.mapValues(\.count),
            shiftActiveCounts: shiftActiveSets.mapValues(\.count),
            unclassifiedWorkerCount: unclassifiedWorkers.count,
            unclassifiedActiveCount: unclassifiedActives.count
        )
    }

    // MARK: - Atomic Date Navigation

    private func navigateToDate(_ newDate: WorkDate) {
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            store.selectedDate = newDate
            viewLegacyUnclassified = false
            checkoutTarget = nil
            editingTarget = nil
            returningCheckInWorker = nil
        }
    }

    private func openCheckoutSafely(worker: Worker, session: AttendanceSession, expectedDate: WorkDate) {
        guard store.selectedDate == expectedDate else { return }
        guard let latest = store.db.sessions.first(where: { !$0.isDeleted && $0.id == session.id && $0.state == .active }) else {
            return
        }
        checkoutTarget = (worker, latest)
    }

    private func openEditSafely(worker: Worker, expectedDate: WorkDate) {
        guard store.selectedDate == expectedDate else { return }
        editingTarget = AttendanceEditTarget(worker: worker, workDate: expectedDate)
    }

    private func openReturningCheckInSafely(worker: Worker, expectedDate: WorkDate) {
        guard store.selectedDate == expectedDate else { return }
        returningCheckInWorker = worker
    }

    var body: some View {
        let eqCodeById = Dictionary(uniqueKeysWithValues: store.db.equipment.map { ($0.id, $0.code) })
        let snapshot = buildSnapshot(eqCodeById: eqCodeById)

        NavigationStack {
            attendanceRootContent(snapshot: snapshot, eqCodeById: eqCodeById)
                .toolbar(.hidden, for: .navigationBar)
                .onAppear {
                    if !hasManualShiftSelection {
                        selectedShift = ShiftEngine.suggestedShift(at: Date(), config: store.activeSiteShiftConfig)
                    }
                }
                .onChange(of: store.defaultSiteId) { _, _ in
                    searchText = ""
                    statusFilter = .all
                    viewLegacyUnclassified = false
                    if !hasManualShiftSelection {
                        selectedShift = ShiftEngine.suggestedShift(at: Date(), config: store.activeSiteShiftConfig)
                    }
                    checkoutTarget = nil
                    editingTarget = nil
                    returningCheckInWorker = nil
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        foregroundTick = Date()
                    }
                }
                .sheet(isPresented: $showDatePickerSheet) {
                    datePickerSheetContent
                }
                .sheet(item: $checkInSheetTarget) { target in
                    BulkShiftCheckInSheet(
                        workDate: store.selectedDate,
                        initialShift: target.shift ?? selectedShift,
                        preselectedWorker: target.preselectedWorker,
                        defaultSiteId: store.resolvedDefaultSiteId,
                        restoredDraft: target.restoredDraft ?? store.activeCheckInDraft
                    )
                    .environmentObject(store)
                }
                .sheet(item: $returningCheckInWorker) { worker in
                    QuickAddWorkerSessionSheet(
                        worker: worker,
                        workDate: store.selectedDate,
                        initialShift: selectedShift,
                        defaultSiteId: store.resolvedDefaultSiteId
                    )
                    .environmentObject(store)
                }
                .sheet(item: $checkOutSheetTarget) { target in
                    BulkShiftCheckOutSheet(
                        workDate: store.selectedDate,
                        filterShift: target.shift,
                        unclassifiedOnly: target.unclassifiedOnly,
                        restoredDraft: target.restoredDraft ?? store.activeCheckOutDraft
                    )
                    .environmentObject(store)
                }
                .sheet(item: Binding(
                    get: { checkoutTarget?.session },
                    set: { if $0 == nil { checkoutTarget = nil } }
                )) { session in
                    if let target = checkoutTarget {
                        ShiftCheckOutSheet(worker: target.worker, session: session)
                            .environmentObject(store)
                    }
                }
                .sheet(item: $editingTarget) { target in
                    EditDayAttendanceSheet(
                        worker: target.worker,
                        workDate: target.workDate,
                        initialShift: selectedShift
                    )
                    .environmentObject(store)
                }
        }
    }

    private func attendanceRootContent(snapshot: DailyAttendanceSnapshot, eqCodeById: [UUID: String]) -> some View {
        let dayRule = PayrollEngine.rule(for: snapshot.workDate, rules: store.db.payrollRules)
        let completedCount = snapshot.completedRows.count
        let completedGroupedItems: [(entry: DailyWorkerRowItem, position: DSGroupedRowPosition)] =
            snapshot.completedRows.enumerated().map { idx, entry in
                (entry: entry, position: .forIndex(idx, count: completedCount))
            }

        return ScrollViewReader { scrollProxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear
                        .frame(height: 0)
                        .id("attendance-top-anchor")

                    // Unified Operational Recovery Dock — supports Vào ca, Ra ca, or BOTH simultaneously
                    let hasCheckInDraft = store.activeCheckInDraft?.hasMeaningfulChanges == true
                    let hasCheckOutDraft = store.activeCheckOutDraft?.hasMeaningfulChanges == true || !(store.activeCheckOutDraft?.failedMessagesBySessionId.isEmpty ?? true)
                    if hasCheckInDraft || hasCheckOutDraft {
                        unifiedDraftRecoveryDock(
                            checkInDraft: hasCheckInDraft ? store.activeCheckInDraft : nil,
                            checkOutDraft: hasCheckOutDraft ? store.activeCheckOutDraft : nil
                        )
                        .padding(.bottom, 12)
                    }

                    // Isolate 1-minute live clock ticks strictly to the hero summary when whole-day active workers exist
                    // so ScrollView + LazyVStack never sit inside a TimelineView closure.
                    if snapshot.wholeDayActiveCount > 0 {
                        TimelineView(.periodic(from: .now, by: 60)) { timeline in
                            heroDailySummaryCard(
                                snapshot: snapshot,
                                liveNow: max(timeline.date, foregroundTick),
                                dayRule: dayRule
                            )
                        }
                        .padding(.bottom, 12)
                    } else {
                        heroDailySummaryCard(
                            snapshot: snapshot,
                            liveNow: foregroundTick,
                            dayRule: dayRule
                        )
                        .padding(.bottom, 12)
                    }

                    // Owner-Approved Layout A (v2.12.0): Three-shift selector with integrated Vào ca / Ra ca
                    shiftControlCard(snapshot: snapshot)
                        .padding(.bottom, 12)

                    bannersStack(snapshot: snapshot)

                    VStack(spacing: 8) {
                        DSSearchFieldBar(
                            placeholder: "Tìm tên, năm sinh, CCCD, mã máy…",
                            text: $searchText
                        )
                        filterStrip(snapshot: snapshot)
                    }
                    .padding(.bottom, 14)

                    // Flattened directly inside outer LazyVStack (zero nested eager VStacks or .id()-wrapped ForEach!)
                    if !snapshot.hasAnyVisibleRows {
                        if !snapshot.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            DSEmptyState(
                                icon: "magnifyingglass",
                                title: "Không tìm thấy kết quả",
                                message: "Không có nhân công hoặc mã máy khớp \"\(snapshot.searchText)\" trong Site \(store.activeSiteName)."
                            )
                        } else if let draft = store.activeCheckInDraft, draft.hasMeaningfulChanges {
                            // Clean non-competing empty state when an unfinished check-in draft is already prominent above
                            HStack(spacing: 10) {
                                Image(systemName: "clock")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(DSColor.inkMuted)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Chưa có chấm công hoàn tất ngày \(snapshot.workDate.displayDDMMYYYY)")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(DSColor.inkPrimary)
                                    Text("Tiếp tục bản nháp ở trên để hoàn tất vào ca tại \(store.activeSiteName).")
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(DSColor.inkSecondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 13)
                            .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                                    .strokeBorder(DSColor.border, lineWidth: 1)
                            )
                        } else {
                            let scopeTitle = snapshot.viewingLegacyUnclassified
                                ? "Không có phiên chưa phân ca ngày \(snapshot.workDate.displayDDMMYYYY)"
                                : "Chưa có chấm công \(snapshot.selectedShift.displayNameVietnamese.lowercased()) ngày \(snapshot.workDate.displayDDMMYYYY)"
                            DSEmptyState(
                                icon: "clock",
                                title: scopeTitle,
                                message: "Site \(store.activeSiteName). Chạm \"+ Vào ca\" trong khung chọn ca ở trên để bắt đầu chấm công."
                            )
                        }
                    } else {
                        // Active Workers (individual cards — lazily materialized with distinct `active|...` IDs)
                        if !snapshot.activeRows.isEmpty {
                            HStack(alignment: .firstTextBaseline) {
                                Text(
                                    snapshot.filter == .incomplete
                                        ? "Đang làm · cần bổ sung giờ (\(snapshot.activeRows.count))"
                                        : "Đang làm · \(snapshot.activeRows.count)"
                                )
                                    .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(DSColor.inkSecondary)
                                Spacer()
                                Text("Cập nhật từng phút")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(DSColor.inkMuted)
                            }
                            .padding(.horizontal, 4)
                            .padding(.bottom, 8)

                            ForEach(snapshot.activeRows) { entry in
                                LiveActiveWorkerAttendanceCard(
                                    worker: entry.worker,
                                    summary: entry.summary,
                                    foregroundTick: foregroundTick,
                                    dayRule: dayRule,
                                    equipmentLookup: { $0.flatMap { eqCodeById[$0] } },
                                    onCheckOut: { session in
                                        openCheckoutSafely(worker: entry.worker, session: session, expectedDate: entry.workDate)
                                    },
                                    onEdit: {
                                        openEditSafely(worker: entry.worker, expectedDate: entry.workDate)
                                    }
                                )
                                .padding(.bottom, 9)
                                #if DEBUG
                                .onAppear { if UIPerfProbe.isBenchmarkEnabled { UIPerfProbe.shared.attendanceRowViewsAppeared += 1 } }
                                #endif
                            }
                        }

                        // Incomplete-Only Workers (amber leading bar — distinct `incomplete|...` IDs)
                        if !snapshot.incompleteRows.isEmpty {
                            HStack(alignment: .firstTextBaseline) {
                                Text("Chưa chốt giờ · \(snapshot.incompleteRows.count)")
                                    .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(DSColor.warning)
                                Spacer()
                                Text("Chạm để bổ sung")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(DSColor.inkMuted)
                            }
                            .padding(.horizontal, 4)
                            .padding(.top, snapshot.activeRows.isEmpty ? 0 : 6)
                            .padding(.bottom, 8)

                            ForEach(snapshot.incompleteRows) { entry in
                                IncompleteWorkerAttendanceCard(
                                    worker: entry.worker,
                                    summary: entry.summary,
                                    equipmentLookup: { $0.flatMap { eqCodeById[$0] } },
                                    onAddReturnSession: {
                                        openReturningCheckInSafely(worker: entry.worker, expectedDate: entry.workDate)
                                    },
                                    onEdit: {
                                        openEditSafely(worker: entry.worker, expectedDate: entry.workDate)
                                    }
                                )
                                .padding(.bottom, 9)
                                #if DEBUG
                                .onAppear { if UIPerfProbe.isBenchmarkEnabled { UIPerfProbe.shared.attendanceRowViewsAppeared += 1 } }
                                #endif
                            }
                        }

                        // Completed Workers (grouped surface — distinct `completed|...` IDs, zero .id() on ForEach)
                        if !completedGroupedItems.isEmpty {
                            HStack(alignment: .firstTextBaseline) {
                                Text("Đã hoàn tất · \(completedGroupedItems.count)")
                                    .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(DSColor.inkSecondary)
                                Spacer()
                                Text(CurrencyFormatter.formatVND(snapshot.completedOnlyWageVND))
                                    .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(DSColor.inkSecondary)
                            }
                            .padding(.horizontal, 4)
                            .padding(.top, (snapshot.activeRows.isEmpty && snapshot.incompleteRows.isEmpty) ? 0 : 6)
                            .padding(.bottom, 8)

                            ForEach(completedGroupedItems, id: \.entry.id) { item in
                                DSGroupedLazyRow(position: item.position) {
                                    CompletedWorkerAttendanceRow(
                                        worker: item.entry.worker,
                                        summary: item.entry.summary,
                                        equipmentLookup: { $0.flatMap { eqCodeById[$0] } },
                                        onAddReturnSession: {
                                            openReturningCheckInSafely(worker: item.entry.worker, expectedDate: item.entry.workDate)
                                        },
                                        onEdit: {
                                            openEditSafely(worker: item.entry.worker, expectedDate: item.entry.workDate)
                                        }
                                    )
                                }
                                #if DEBUG
                                .onAppear { if UIPerfProbe.isBenchmarkEnabled { UIPerfProbe.shared.attendanceRowViewsAppeared += 1 } }
                                #endif
                            }
                        }

                        // Search-only convenience: workers in active Site who haven't checked in yet today
                        if !snapshot.unrecordedSearchWorkers.isEmpty {
                            HStack(alignment: .firstTextBaseline) {
                                Text("Chưa chấm công · \(snapshot.unrecordedSearchWorkers.count)")
                                    .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(DSColor.inkSecondary)
                                Spacer()
                            }
                            .padding(.horizontal, 4)
                            .padding(.top, 14)
                            .padding(.bottom, 8)

                            let unrecCount = snapshot.unrecordedSearchWorkers.count
                            ForEach(Array(snapshot.unrecordedSearchWorkers.enumerated()), id: \.element.id) { idx, worker in
                                DSGroupedLazyRow(position: .forIndex(idx, count: unrecCount)) {
                                    HStack(spacing: 10) {
                                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                                            Text(worker.fullName)
                                                .font(.system(size: 15, weight: .semibold))
                                                .foregroundStyle(DSColor.inkPrimary)
                                            if let idText = worker.compactIdentityText {
                                                Text(idText)
                                                    .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                                                    .foregroundStyle(DSColor.inkMuted)
                                            }
                                        }
                                        Spacer()
                                        Button("Vào ca") {
                                            DSHaptics.impactLight()
                                            checkInSheetTarget = CheckInSheetTarget(preselectedWorker: worker, shift: selectedShift)
                                        }
                                        .buttonStyle(DSActionButtonStyle(variant: .compactPrimary))
                                    }
                                    .padding(.horizontal, 15)
                                    .padding(.vertical, 10)
                                }
                            }
                        }
                    }
                    // Bottom anchor for scroll-to-end verification
                    Color.clear
                        .frame(height: 0)
                        .id("attendance-bottom-anchor")
                }
                .id(snapshot.listIdentity)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 20)
                .animation(nil, value: snapshot.listIdentity)
            }
            .background(DSColor.canvas.ignoresSafeArea())
            .safeAreaInset(edge: .top, spacing: 0) {
                DSAttendanceTopBar(onOpenSettings: onOpenSettings)
            }
            .onChange(of: snapshot.listIdentity) { _, _ in
                scrollProxy.scrollTo("attendance-top-anchor", anchor: .top)
            }
            #if DEBUG
            .task {
                let args = ProcessInfo.processInfo.arguments
                if args.contains("--scroll-mid") {
                    try? await Task.sleep(for: .milliseconds(600))
                    let rows = snapshot.completedRows
                    for stepIdx in [min(rows.count - 1, 20), min(rows.count - 1, 71)] where rows.indices.contains(stepIdx) {
                        withAnimation(.linear(duration: 0.15)) {
                            scrollProxy.scrollTo(rows[stepIdx].id, anchor: .top)
                        }
                        try? await Task.sleep(for: .milliseconds(280))
                    }
                    return
                }
                if args.contains("--scroll-bottom") {
                    try? await Task.sleep(for: .milliseconds(600))
                    let rows = snapshot.completedRows
                    for stepIdx in [min(rows.count - 1, 40), min(rows.count - 1, 100), rows.count - 1] where rows.indices.contains(stepIdx) {
                        withAnimation(.linear(duration: 0.15)) {
                            scrollProxy.scrollTo(rows[stepIdx].id, anchor: .bottom)
                        }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                    withAnimation(.linear(duration: 0.15)) {
                        scrollProxy.scrollTo("attendance-bottom-anchor", anchor: .bottom)
                    }
                    return
                }
                guard UIPerfProbe.isBenchmarkEnabled else { return }
                let probe = UIPerfProbe.shared
                let label = ProcessInfo.processInfo.arguments.contains("--bench-after") ? "build37_lazy" : "build36_eager"
                let tOpen = CFAbsoluteTimeGetCurrent()
                try? await Task.sleep(for: .milliseconds(350))
                let initialMs = (CFAbsoluteTimeGetCurrent() - tOpen) * 1000.0
                let initialRows = probe.attendanceRowViewsAppeared

                // 1. Scroll sweep through 200 workers with real CADisplayLink sampling
                probe.startFrameSampling()
                let tScrollStart = CFAbsoluteTimeGetCurrent()
                let scrollTargets = [
                    snapshot.activeRows.last?.id,
                    snapshot.completedRows.dropFirst(40).first?.id,
                    snapshot.completedRows.dropFirst(90).first?.id,
                    snapshot.completedRows.dropFirst(140).first?.id,
                    snapshot.completedRows.last?.id,
                    "attendance-top-anchor"
                ].compactMap { $0 }
                for targetId in scrollTargets {
                    withAnimation(.linear(duration: 0.12)) {
                        scrollProxy.scrollTo(targetId, anchor: .center)
                    }
                    try? await Task.sleep(for: .milliseconds(160))
                }
                let scrollTotalMs = (CFAbsoluteTimeGetCurrent() - tScrollStart) * 1000.0
                let scrollFrames = probe.stopFrameSampling()
                let rowsAfterScroll = probe.attendanceRowViewsAppeared

                // 2. Filter switches (All -> Active -> Completed -> Incomplete -> All)
                let tFilter = CFAbsoluteTimeGetCurrent()
                for f in [DailyStatusFilter.active, .completed, .incomplete, .all] {
                    statusFilter = f
                    try? await Task.sleep(for: .milliseconds(80))
                }
                let filterSwitchMs = (CFAbsoluteTimeGetCurrent() - tFilter) * 1000.0 - 320.0

                // 3. Search workers & equipment
                let tSearch = CFAbsoluteTimeGetCurrent()
                for q in ["IL12", "Nguyễn", ""] {
                    searchText = q
                    try? await Task.sleep(for: .milliseconds(70))
                }
                let searchMs = (CFAbsoluteTimeGetCurrent() - tSearch) * 1000.0 - 210.0

                // 4. Minute-driven live timer tick redraw
                let tTick = CFAbsoluteTimeGetCurrent()
                foregroundTick = Date().addingTimeInterval(60)
                try? await Task.sleep(for: .milliseconds(80))
                let tickMs = (CFAbsoluteTimeGetCurrent() - tTick) * 1000.0 - 80.0

                // 5. Open & dismiss attendance editor sheet
                let tSheet = CFAbsoluteTimeGetCurrent()
                if let firstWorker = snapshot.allEntries.first?.worker {
                    editingTarget = AttendanceEditTarget(worker: firstWorker, workDate: snapshot.workDate)
                    try? await Task.sleep(for: .milliseconds(250))
                    editingTarget = nil
                    try? await Task.sleep(for: .milliseconds(200))
                }
                let sheetMs = (CFAbsoluteTimeGetCurrent() - tSheet) * 1000.0 - 450.0

                probe.writeReport([
                    "label": label,
                    "workersCount": store.db.workers.count,
                    "equipmentCount": store.db.equipment.count,
                    "sessionsCount": store.db.sessions.count,
                    "todayParticipating": snapshot.totalParticipatingCount,
                    "initialRowViewsAppeared": initialRows,
                    "rowViewsAfterScroll": rowsAfterScroll,
                    "initialSettleMs": round(initialMs * 100) / 100,
                    "scrollTotalMs": round(scrollTotalMs * 100) / 100,
                    "scrollFrames": scrollFrames,
                    "filterSwitchOverheadMs": round(max(0, filterSwitchMs) * 100) / 100,
                    "searchOverheadMs": round(max(0, searchMs) * 100) / 100,
                    "liveTimerTickOverheadMs": round(max(0, tickMs) * 100) / 100,
                    "editorOpenDismissOverheadMs": round(max(0, sheetMs) * 100) / 100
                ], filename: "ui_perf_attendance_\(label).json")
            }
            #endif
        }
    }

    private var datePickerSheetContent: some View {
        NavigationStack {
            DatePicker(
                "Chọn ngày",
                selection: Binding(
                    get: { store.selectedDate.toStartOfDayDate() },
                    set: { navigateToDate(WorkDate(date: $0)) }
                ),
                displayedComponents: .date
            )
            .datePickerStyle(.graphical)
            .environment(\.locale, Locale(identifier: "vi_VN"))
            .padding()
            .navigationTitle("Chọn ngày chấm công")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { showDatePickerSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - 1. Hero Daily Summary Card (Apple Health SF Rounded + Copilot Money)

    private func heroDailySummaryCard(
        snapshot: DailyAttendanceSnapshot,
        liveNow: Date,
        dayRule: PayrollRule
    ) -> some View {
        let liveTotals: (minutes: Int, wageVND: Int) = snapshot.wholeDayEntries.reduce(into: (0, 0)) { acc, summary in
            if let activeSession = summary.sessions.first(where: { $0.state == .active }) {
                let est = PayrollEngine.liveDailyEstimate(
                    completedMinutes: summary.totalCompletedMinutes,
                    activeStartMinute: activeSession.startMinute,
                    workDate: snapshot.workDate,
                    rule: dayRule,
                    now: liveNow,
                    scheduledEndMinute: activeSession.scheduledEndMinute
                )
                acc.0 += est.cumulativeMinutes
                acc.1 += est.estimatedWageVND
            } else {
                acc.0 += summary.totalCompletedMinutes
                acc.1 += summary.dailyWageVND
            }
        }

        let isToday = snapshot.workDate == .today()
        let headlineWageVND = snapshot.wholeDayActiveCount > 0 ? liveTotals.wageVND : snapshot.wholeDayTotalWageVND
        let headlineMinutes = snapshot.wholeDayActiveCount > 0 ? liveTotals.minutes : snapshot.wholeDayTotalCompletedMinutes
        let headlineTitle = snapshot.wholeDayActiveCount > 0 ? "Lương ngày tạm tính · cả ngày" : "Tổng lương ngày · cả ngày"

        return VStack(alignment: .leading, spacing: 11) {
            // Date scrubber row
            HStack {
                Button {
                    DSHaptics.selection()
                    navigateToDate(snapshot.workDate.addingDays(-1))
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(DSColor.inkSecondary)
                        .frame(width: 30, height: 30)
                        .background(DSColor.surfaceMuted, in: Circle())
                        .frame(minWidth: 40, minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ngày hôm trước")

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    Button {
                        DSHaptics.selection()
                        showDatePickerSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Text("\(snapshot.workDate.weekdayVietnamese), \(snapshot.workDate.displayDDMM)")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(DSColor.inkPrimary)
                                .lineLimit(1)
                            if isToday {
                                Text("·")
                                    .foregroundStyle(DSColor.inkMuted)
                                Text("Hôm nay")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(DSColor.primaryText)
                            } else {
                                Image(systemName: "calendar")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(DSColor.inkMuted)
                            }
                        }
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Chọn ngày chấm công")

                    if !isToday {
                        Button("Hôm nay") {
                            DSHaptics.selection()
                            navigateToDate(.today())
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DSColor.primaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(DSColor.primarySoft, in: Capsule())
                        .buttonStyle(.plain)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    DSHaptics.selection()
                    navigateToDate(snapshot.workDate.addingDays(1))
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(DSColor.inkSecondary)
                        .frame(width: 30, height: 30)
                        .background(DSColor.surfaceMuted, in: Circle())
                        .frame(minWidth: 40, minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ngày tiếp theo")
            }
            .padding(.vertical, -5)

            // Hero financial metric + live workforce snapshot
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(headlineTitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(DSColor.inkSecondary)

                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(CurrencyFormatter.formatVND(headlineWageVND, includeSymbol: false))
                            .font(.system(size: 29, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .tracking(-0.7)
                            .foregroundStyle(DSColor.inkPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Text("đ")
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                            .foregroundStyle(DSColor.inkSecondary)
                    }
                }

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 4) {
                    if snapshot.wholeDayActiveCount > 0 {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(DSColor.success)
                                .frame(width: 6.5, height: 6.5)
                            Text("\(snapshot.wholeDayActiveCount) đang làm")
                                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                                .foregroundStyle(DSColor.success)
                        }
                    } else if snapshot.wholeDayIncompleteCount > 0 {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(DSColor.warning)
                                .frame(width: 6.5, height: 6.5)
                            Text("\(snapshot.wholeDayIncompleteCount) thiếu giờ")
                                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                                .foregroundStyle(DSColor.warning)
                        }
                    } else {
                        Text("\(snapshot.wholeDayParticipatingCount) người đi làm")
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(DSColor.inkPrimary)
                    }

                    HStack(spacing: 4) {
                        Text("\(snapshot.wholeDayCompletedCount) đã xong ·")
                            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(DSColor.inkSecondary)
                        Image(systemName: "stopwatch")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(DSColor.inkMuted)
                        Text(MinuteFormatter.formatDurationHMM(headlineMinutes))
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(DSColor.inkPrimary)
                    }
                    .lineLimit(1)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(snapshot.wholeDayCompletedCount) đã xong, tổng thời lượng \(MinuteFormatter.formatDurationHMM(headlineMinutes))")
                }
            }

            // Sleek Apple-Health real-data proportion bar
            let total = max(1, snapshot.wholeDayParticipatingCount)
            let activeOnlyCount = snapshot.wholeDayActiveCount
            let incompleteOnlyCount = snapshot.wholeDayEntries.filter { !$0.hasActiveSession && $0.hasIncompleteSession }.count
            let completedOnlyCount = snapshot.wholeDayCompletedCount

            GeometryReader { geo in
                if snapshot.wholeDayParticipatingCount == 0 {
                    Capsule()
                        .fill(DSColor.surfaceMuted)
                } else {
                    let segments: [(count: Int, color: Color)] = [
                        (activeOnlyCount, DSColor.success),
                        (completedOnlyCount, DSColor.primary.opacity(colorScheme == .dark ? 0.68 : 0.76)),
                        (incompleteOnlyCount, DSColor.warning)
                    ].filter { $0.count > 0 }
                    let gapCount = max(0, segments.count - 1)
                    let usableWidth = max(0, geo.size.width - CGFloat(gapCount) * 3)

                    HStack(spacing: 3) {
                        ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                            Capsule()
                                .fill(seg.color)
                                .frame(width: max(6, usableWidth * CGFloat(seg.count) / CGFloat(total)))
                        }
                    }
                }
            }
            .frame(height: 4.5)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.hero, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.hero, style: .continuous)
                .strokeBorder(DSColor.border, lineWidth: 1)
        )
    }

    // MARK: - 0. Unified Operational Recovery Dock (Check-In + Check-Out Coexistence, v2.10.0)

    private func unifiedDraftRecoveryDock(
        checkInDraft: CheckInDraft?,
        checkOutDraft: CheckOutDraft?
    ) -> some View {
        VStack(spacing: 0) {
            if let draft = checkInDraft {
                checkInRecoveryRow(draft: draft)
            }
            if checkInDraft != nil && checkOutDraft != nil {
                Rectangle()
                    .fill(DSColor.hairline)
                    .frame(height: 1)
            }
            if let coDraft = checkOutDraft {
                checkOutRecoveryRow(draft: coDraft)
            }
        }
        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.hero, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: DSRadius.hero, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.hero, style: .continuous)
                .strokeBorder(DSColor.borderStrong, lineWidth: 1)
        )
        .alert("Hủy bản nháp vào ca?", isPresented: $showDiscardDraftAlert) {
            Button("Tiếp tục nhập", role: .cancel) {}
            Button("Xác nhận hủy", role: .destructive) {
                if let current = store.activeCheckInDraft, !current.hasUnresolvedSubmissions {
                    _ = store.clearCheckInDraft(forSiteId: current.siteId)
                }
            }
        } message: {
            Text("Bản nháp vào ca sẽ bị bỏ. Chấm công đã lưu và danh bạ không bị ảnh hưởng.")
        }
        .alert("Hủy bản nháp ra ca?", isPresented: $showDiscardCheckOutDraftAlert) {
            Button("Tiếp tục nhập", role: .cancel) {}
            Button("Xác nhận hủy", role: .destructive) {
                if let current = store.activeCheckOutDraft, !current.hasUnresolvedSubmissions {
                    _ = store.clearCheckOutDraft(forSiteId: current.siteId)
                }
            }
        } message: {
            Text("Bản nháp ra ca sẽ bị bỏ. Các phiên đã ra ca trước đó không bị hoàn tác.")
        }
    }

    private func checkInRecoveryRow(draft: CheckInDraft) -> some View {
        let siteLabel = store.site(by: draft.siteId)?.name ?? store.activeSiteName
        let workerCount = draft.selectedWorkerIds.count
        let eqCount = draft.assignedEquipmentCount
        let hasUnresolved = draft.hasUnresolvedSubmissions
        let hasNested = draft.nestedNewWorker.hasContent

        return HStack(spacing: 0) {
            Rectangle()
                .fill(hasUnresolved ? DSColor.warning : DSColor.primary)
                .frame(width: 4)

            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Image(systemName: hasUnresolved ? "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90" : "doc.text.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(hasUnresolved ? DSColor.warning : DSColor.primaryText)
                            Text(hasUnresolved ? "Vào ca cần đối chiếu" : "Vào ca đang nhập dở")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(DSColor.inkPrimary)
                        }
                        HStack(spacing: 5) {
                            Text([
                                draft.shift?.displayNameVietnamese,
                                "Ngày \(draft.workDate.displayDDMMYYYY)",
                                siteLabel
                            ].compactMap { $0 }.joined(separator: " · ") + " ·")
                                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(DSColor.inkSecondary)
                            Image(systemName: "clock")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(DSColor.inkMuted)
                            Text(MinuteFormatter.formatWallClockVietnamese(draft.sharedStartMinute))
                                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(DSColor.inkPrimary)
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    }
                    Spacer(minLength: 4)
                    if !hasUnresolved {
                        Button {
                            DSHaptics.selection()
                            showDiscardDraftAlert = true
                        } label: {
                            Text("Hủy nháp")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(DSColor.inkSecondary)
                                .padding(.horizontal, 9)
                                .frame(minHeight: 30)
                                .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: DSRadius.xs, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Hủy bản nháp vào ca")
                    }
                }

                Text(
                    [
                        "\(workerCount) nhân công",
                        "\(eqCount) máy đã gán",
                        hasNested ? "Đang thêm người" : nil,
                        hasUnresolved ? "\(draft.unresolvedSubmissions.count + draft.pendingDirectoryOperations.count) chờ đối chiếu" : nil
                    ].compactMap { $0 }.joined(separator: " · ")
                )
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(hasUnresolved ? DSColor.warning : DSColor.inkSecondary)

                Button {
                    DSHaptics.impactLight()
                    checkInSheetTarget = CheckInSheetTarget(preselectedWorker: nil, shift: draft.shift, restoredDraft: draft)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.uturn.forward.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                        Text(hasUnresolved ? "Mở Vào ca để đối chiếu" : "Tiếp tục vào ca")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(DSColor.primaryInk)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 40)
                    .background(DSColor.primary, in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Tiếp tục bản nháp vào ca")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        }
    }

    private func checkOutRecoveryRow(draft: CheckOutDraft) -> some View {
        let siteLabel = store.site(by: draft.siteId)?.name ?? store.activeSiteName
        let sessionCount = draft.trackedSessionCount
        let hasUnresolved = draft.hasUnresolvedSubmissions

        return HStack(spacing: 0) {
            Rectangle()
                .fill(hasUnresolved ? DSColor.warning : DSColor.destructive)
                .frame(width: 4)

            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Image(systemName: hasUnresolved ? "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90" : "stop.circle.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(hasUnresolved ? DSColor.warning : DSColor.destructive)
                            Text(hasUnresolved ? "Ra ca cần đối chiếu" : "Ra ca đang nhập dở")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(DSColor.inkPrimary)
                        }
                        HStack(spacing: 5) {
                            Text([
                                draft.shift?.displayNameVietnamese,
                                "Ngày \(draft.workDate.displayDDMMYYYY)",
                                siteLabel
                            ].compactMap { $0 }.joined(separator: " · ") + " ·")
                                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(DSColor.inkSecondary)
                            Image(systemName: "clock")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(DSColor.inkMuted)
                            Text(MinuteFormatter.formatWallClockVietnamese(draft.sharedEndMinute))
                                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(DSColor.inkPrimary)
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    }
                    Spacer(minLength: 4)
                    if !hasUnresolved {
                        Button {
                            DSHaptics.selection()
                            showDiscardCheckOutDraftAlert = true
                        } label: {
                            Text("Hủy nháp")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(DSColor.inkSecondary)
                                .padding(.horizontal, 9)
                                .frame(minHeight: 30)
                                .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: DSRadius.xs, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Hủy bản nháp ra ca")
                    }
                }

                Text(
                    [
                        "\(sessionCount) phiên đang chọn",
                        hasUnresolved ? "\(draft.unresolvedSubmissions.count) chờ đối chiếu" : nil
                    ].compactMap { $0 }.joined(separator: " · ")
                )
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(hasUnresolved ? DSColor.warning : DSColor.inkSecondary)

                Button {
                    DSHaptics.impactLight()
                    checkOutSheetTarget = CheckOutSheetTarget(shift: draft.shift, restoredDraft: draft)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.uturn.forward.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                        Text(hasUnresolved ? "Mở Ra ca để đối chiếu" : "Tiếp tục ra ca")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 40)
                    .background(DSColor.destructiveSolid, in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Tiếp tục bản nháp ra ca")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        }
    }

    // MARK: - 1b. Layout A Three-Shift Selector & Integrated Actions (v2.12.0)

    private func shiftControlCard(snapshot: DailyAttendanceSnapshot) -> some View {
        let shiftConfig = store.activeSiteShiftConfig
        let activeWindow = shiftConfig.range(for: selectedShift)
        let selectedShiftActive = snapshot.shiftActiveCounts[selectedShift] ?? 0
        let checkoutDraftMatchesShift: Bool = {
            guard let draft = store.activeCheckOutDraft,
                  draft.hasMeaningfulChanges || !draft.failedMessagesBySessionId.isEmpty else {
                return false
            }
            return draft.shift == selectedShift
        }()
        let canOpenShiftCheckOut = selectedShiftActive > 0 || checkoutDraftMatchesShift

        return VStack(alignment: .leading, spacing: 10) {
            // 3-tab fixed shift selector
            HStack(spacing: 6) {
                ForEach(WorkShift.allCases, id: \.self) { shift in
                    let isSelected = (!snapshot.viewingLegacyUnclassified && shift == selectedShift)
                    let range = shiftConfig.range(for: shift)
                    let totalCount = snapshot.shiftWorkerCounts[shift] ?? 0
                    let activeCount = snapshot.shiftActiveCounts[shift] ?? 0

                    Button {
                        DSHaptics.selection()
                        selectedShift = shift
                        hasManualShiftSelection = true
                        viewLegacyUnclassified = false
                    } label: {
                        VStack(spacing: 2.5) {
                            Text(shift.shortNameVietnamese)
                                .font(.system(size: 13.5, weight: isSelected ? .bold : .semibold))
                                .foregroundStyle(isSelected ? DSColor.primaryText : DSColor.inkPrimary)
                                .lineLimit(1)
                            Text("\(MinuteFormatter.formatWallClockVietnamese(range.startMinute))–\(MinuteFormatter.formatWallClockVietnamese(range.endMinute))")
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(isSelected ? DSColor.primaryText.opacity(0.9) : DSColor.inkMuted)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            if activeCount > 0 {
                                HStack(spacing: 3) {
                                    Circle()
                                        .fill(DSColor.success)
                                        .frame(width: 5.5, height: 5.5)
                                    Text("\(activeCount) đang làm")
                                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(DSColor.success)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                }
                            } else if totalCount > 0 {
                                Text("\(totalCount) người")
                                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(DSColor.inkSecondary)
                                    .lineLimit(1)
                            } else {
                                Text("Chưa có")
                                    .font(.system(size: 10.5, weight: .regular))
                                    .foregroundStyle(DSColor.inkMuted)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 4)
                        .background(
                            RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
                                .fill(isSelected ? DSColor.primarySoft : DSColor.surfaceMuted.opacity(0.6))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
                                .strokeBorder(isSelected ? DSColor.primaryBorder : DSColor.border, lineWidth: isSelected ? 1.25 : 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                    .accessibilityIdentifier("attendance-shift-tab-\(shift.rawValue)")
                }
            }

            // Contextual selected-shift status + integrated Vào ca / Ra ca actions
            HStack(spacing: 6) {
                Image(systemName: "clock")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(DSColor.primaryText)
                Text("\(selectedShift.displayNameVietnamese) · \(activeWindow.formattedRangeVietnamese)")
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(DSColor.inkSecondary)
                Spacer(minLength: 4)
                Text("Tự ra ca \(MinuteFormatter.formatWallClockVietnamese(activeWindow.endMinute))")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(DSColor.inkMuted)
                    .lineLimit(1)
            }

            HStack(spacing: 10) {
                Button {
                    DSHaptics.impactLight()
                    checkInSheetTarget = CheckInSheetTarget(preselectedWorker: nil, shift: selectedShift)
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
                .accessibilityLabel("Vào ca \(selectedShift.displayNameVietnamese)")
                .accessibilityIdentifier("attendance-shift-checkin-btn")

                Button {
                    guard canOpenShiftCheckOut else { return }
                    DSHaptics.selection()
                    checkOutSheetTarget = CheckOutSheetTarget(
                        shift: selectedShift,
                        restoredDraft: checkoutDraftMatchesShift ? store.activeCheckOutDraft : nil
                    )
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10.5, weight: .bold))
                        Text("Ra ca (\(selectedShiftActive))")
                            .font(.system(size: 14.5, weight: .semibold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(canOpenShiftCheckOut ? DSColor.destructive : DSColor.inkMuted)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
                            .fill(canOpenShiftCheckOut ? DSColor.destructiveBg : DSColor.surfaceMuted)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
                            .strokeBorder(
                                canOpenShiftCheckOut ? DSColor.destructiveBorder : DSColor.borderStrong,
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canOpenShiftCheckOut)
                .accessibilityLabel("Ra ca \(selectedShift.displayNameVietnamese) (\(selectedShiftActive) người đang làm)")
                .accessibilityIdentifier("attendance-shift-checkout-btn")
            }

            // Legacy / pre-upgrade unclassified sessions visibility & direct checkout
            if snapshot.unclassifiedWorkerCount > 0 {
                Rectangle()
                    .fill(DSColor.hairline)
                    .frame(height: 1)
                    .padding(.top, 2)

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("Chưa phân ca · \(snapshot.unclassifiedWorkerCount) người")
                            .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(DSColor.inkSecondary)
                        if snapshot.unclassifiedActiveCount > 0 {
                            Text("\(snapshot.unclassifiedActiveCount) người đang làm từ phiên trước")
                                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(DSColor.success)
                        }
                    }
                    Spacer(minLength: 4)
                    Button {
                        DSHaptics.selection()
                        viewLegacyUnclassified.toggle()
                    } label: {
                        Text(snapshot.viewingLegacyUnclassified ? "Đang xem" : "Xem (\(snapshot.unclassifiedWorkerCount))")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(snapshot.viewingLegacyUnclassified ? DSColor.primaryText : DSColor.inkSecondary)
                            .padding(.horizontal, 9)
                            .frame(minHeight: 34)
                            .background(
                                snapshot.viewingLegacyUnclassified ? DSColor.primarySoft : DSColor.surfaceMuted,
                                in: RoundedRectangle(cornerRadius: DSRadius.xs, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: DSRadius.xs, style: .continuous)
                                    .strokeBorder(snapshot.viewingLegacyUnclassified ? DSColor.primaryBorder : DSColor.border, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("attendance-unclassified-toggle-btn")
                    if snapshot.unclassifiedActiveCount > 0 {
                        Button {
                            DSHaptics.selection()
                            checkOutSheetTarget = CheckOutSheetTarget(shift: nil, unclassifiedOnly: true)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 9.5, weight: .bold))
                                Text("Ra ca (\(snapshot.unclassifiedActiveCount))")
                                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                            }
                            .foregroundStyle(DSColor.destructive)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 34)
                            .background(DSColor.destructiveBg, in: RoundedRectangle(cornerRadius: DSRadius.xs, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: DSRadius.xs, style: .continuous)
                                    .strokeBorder(DSColor.destructiveBorder, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("attendance-unclassified-checkout-btn")
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.hero, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.hero, style: .continuous)
                .strokeBorder(DSColor.border, lineWidth: 1)
        )
    }

    // MARK: - 2. Operational Banners (Non-Blocking)

    @ViewBuilder
    private func bannersStack(snapshot: DailyAttendanceSnapshot) -> some View {
        if store.unresolvedConflictsCount > 0 {
            DSBanner(
                icon: "exclamationmark.triangle.fill",
                title: "Có \(store.unresolvedConflictsCount) mục cần kiểm tra đồng bộ",
                message: "Mở Cài đặt để đối chiếu và xử lý xung đột dữ liệu.",
                tone: .destructive,
                actionTitle: "Kiểm tra",
                action: onOpenSettings
            )
            .padding(.bottom, 10)
        }

        if !store.isOnline {
            DSBanner(
                icon: "wifi.slash",
                title: "Đang hoạt động ngoại tuyến",
                message: "Chấm công vẫn lưu an toàn trên iPhone và sẽ tự đồng bộ khi có mạng.",
                tone: .neutral
            )
            .padding(.bottom, 10)
        }

        if snapshot.workDate == .today() && !snapshot.stalePreviousDaySessions.isEmpty {
            let count = snapshot.stalePreviousDaySessions.count
            let oldestDate = snapshot.stalePreviousDaySessions.first?.workDate ?? snapshot.workDate.addingDays(-1)
            DSBanner(
                icon: "clock.badge.exclamationmark",
                title: "\(count) phiên ngày cũ chưa chốt giờ",
                message: "Không chặn chấm công hôm nay. Chạm để xem và chốt giờ ra khi tiện.",
                tone: .warning,
                actionTitle: "Xem \(oldestDate.displayDDMM)"
            ) {
                navigateToDate(oldestDate)
            }
            .padding(.bottom, 10)
        }
    }

    // MARK: - 3. Connected Segmented Filter (Linear + Things 3)

    private func filterStrip(snapshot: DailyAttendanceSnapshot) -> some View {
        HStack(spacing: 3) {
            ForEach(snapshot.availableFilterOptions) { option in
                let isSelected = snapshot.filter == option
                let count = snapshot.badgeCount(for: option)
                Button {
                    DSHaptics.selection()
                    statusFilter = option
                } label: {
                    Text("\(option.rawValue) · \(count)")
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium).monospacedDigit())
                        .foregroundStyle(isSelected ? DSColor.inkPrimary : DSColor.inkSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 33)
                        .background(
                            Group {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
                                        .fill(DSColor.surfaceElevated)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
                                                .strokeBorder(DSColor.border, lineWidth: 0.75)
                                        )
                                }
                            }
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

// MARK: - Active Worker Card (Timery Leading Emerald Bar + Copilot Money Balanced Footer)

private struct LiveActiveWorkerAttendanceCard: View {
    let worker: Worker
    let summary: DailyAttendanceSummary
    let foregroundTick: Date
    let dayRule: PayrollRule
    let equipmentLookup: (UUID?) -> String?
    let onCheckOut: (AttendanceSession) -> Void
    let onEdit: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            ActiveWorkerAttendanceCard(
                worker: worker,
                summary: summary,
                liveNow: max(timeline.date, foregroundTick),
                dayRule: dayRule,
                equipmentLookup: equipmentLookup,
                onCheckOut: onCheckOut,
                onEdit: onEdit
            )
        }
    }
}

private struct ActiveWorkerAttendanceCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let worker: Worker
    let summary: DailyAttendanceSummary
    let liveNow: Date
    let dayRule: PayrollRule
    let equipmentLookup: (UUID?) -> String?
    let onCheckOut: (AttendanceSession) -> Void
    let onEdit: () -> Void

    private var orderedSessions: [AttendanceSession] {
        summary.sessions.sorted { ($0.startMinute ?? Int.max) < ($1.startMinute ?? Int.max) }
    }

    private var activeSession: AttendanceSession? {
        orderedSessions.first(where: { $0.state == .active })
    }

    private var liveEstimate: PayrollEngine.LiveDailyEstimate {
        PayrollEngine.liveDailyEstimate(
            completedMinutes: summary.totalCompletedMinutes,
            activeStartMinute: activeSession?.startMinute,
            workDate: summary.workDate,
            rule: dayRule,
            now: liveNow,
            scheduledEndMinute: activeSession?.scheduledEndMinute
        )
    }

    private func isFutureStartToday(_ session: AttendanceSession) -> Bool {
        guard session.state == .active,
              summary.workDate == WorkDate(date: liveNow),
              let startMin = session.startMinute else { return false }
        return startMin > MinuteFormatter.minuteOfDay(from: liveNow)
    }

    private func sessionTimeText(_ session: AttendanceSession) -> String {
        switch session.state {
        case .completed:
            return MinuteFormatter.formatWallClockRangeVietnamese(startMinute: session.startMinute, endMinute: session.endMinute)
        case .active:
            return MinuteFormatter.formatWallClockVietnamese(session.startMinute ?? 0)
        case .incomplete:
            return MinuteFormatter.formatWallClockRangeVietnamese(startMinute: session.startMinute, endMinute: session.endMinute)
        }
    }

    private func completedDurationText(_ session: AttendanceSession) -> String? {
        guard session.state == .completed,
              let st = session.startMinute,
              let en = session.endMinute else { return nil }
        return MinuteFormatter.formatDurationHMM(max(0, en - st))
    }

    private func activeDurationMinutes(_ session: AttendanceSession) -> Int {
        let est = PayrollEngine.liveDailyEstimate(
            completedMinutes: 0,
            activeStartMinute: session.startMinute,
            workDate: summary.workDate,
            rule: dayRule,
            now: liveNow,
            scheduledEndMinute: session.scheduledEndMinute
        )
        return est.activeElapsedMinutes
    }

    var body: some View {
        let est = liveEstimate
        HStack(spacing: 0) {
            Capsule()
                .fill(DSColor.success)
                .frame(width: 3.5)
                .padding(.vertical, 12)
                .padding(.leading, 10)

            VStack(alignment: .leading, spacing: 8) {
                // Identity + soft circular Stop button
                HStack(alignment: .center, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(worker.fullName)
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(DSColor.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let idText = worker.compactIdentityText {
                            Text(idText)
                                .font(.system(size: 13, weight: .medium).monospacedDigit())
                                .foregroundStyle(DSColor.inkMuted)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)

                    if let active = activeSession {
                        DSIconButton(
                            systemName: "stop.fill",
                            accessibilityLabelText: "Ra ca cho \(worker.fullName)",
                            tone: .stopDestructive,
                            size: 32
                        ) {
                            onCheckOut(active)
                        }
                        .padding(.vertical, -6)
                        .padding(.trailing, -4)
                    }
                }

                // Clean session lines — Clock icon + Vietnamese wall-clock vs Stopwatch icon + H:MM duration
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(orderedSessions) { session in
                        HStack(alignment: .center, spacing: 6) {
                            if session.state == .active {
                                HStack(alignment: .center, spacing: 7) {
                                    HStack(spacing: 3) {
                                        Image(systemName: "clock")
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(DSColor.inkMuted)
                                            .accessibilityHidden(true)
                                        Text(sessionTimeText(session))
                                            .font(.system(size: 13.5, weight: .medium).monospacedDigit())
                                            .foregroundStyle(DSColor.inkPrimary)
                                            .lineLimit(1)
                                    }
                                    .accessibilityElement(children: .combine)
                                    .accessibilityLabel("Giờ vào \(sessionTimeText(session))")

                                    if isFutureStartToday(session) {
                                        Text("Sắp vào")
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundStyle(DSColor.warning)
                                    }

                                    HStack(spacing: 3) {
                                        Image(systemName: "stopwatch")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(DSColor.success)
                                            .accessibilityHidden(true)
                                        CasioColonDurationText(
                                            totalMinutes: activeDurationMinutes(session),
                                            font: .system(size: 13.5, weight: .bold, design: .rounded).monospacedDigit(),
                                            color: DSColor.success
                                        )
                                    }
                                    .accessibilityElement(children: .combine)
                                    .accessibilityLabel("Thời lượng đang làm \(MinuteFormatter.formatDurationHMM(activeDurationMinutes(session)))")
                                }
                            } else if session.state == .completed, let dur = completedDurationText(session) {
                                HStack(alignment: .center, spacing: 7) {
                                    HStack(spacing: 3) {
                                        Image(systemName: "clock")
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(DSColor.inkMuted)
                                            .accessibilityHidden(true)
                                        Text(sessionTimeText(session))
                                            .font(.system(size: 13.5, weight: .medium).monospacedDigit())
                                            .foregroundStyle(DSColor.inkPrimary)
                                            .lineLimit(1)
                                    }
                                    .accessibilityElement(children: .combine)
                                    .accessibilityLabel("Khung giờ \(sessionTimeText(session))")

                                    HStack(spacing: 3) {
                                        Image(systemName: "stopwatch")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(DSColor.durationAccent)
                                            .accessibilityHidden(true)
                                        Text(dur)
                                            .font(.system(size: 13.5, weight: .semibold, design: .rounded).monospacedDigit())
                                            .foregroundStyle(DSColor.durationAccent)
                                            .lineLimit(1)
                                    }
                                    .accessibilityElement(children: .combine)
                                    .accessibilityLabel("Thời lượng \(dur)")
                                }
                            } else {
                                HStack(alignment: .center, spacing: 4) {
                                    Image(systemName: "clock")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(DSColor.warning)
                                        .accessibilityHidden(true)
                                    Text(sessionTimeText(session))
                                        .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(DSColor.warning)
                                        .lineLimit(1)
                                    Text("· Thiếu giờ")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(DSColor.warning)
                                        .lineLimit(1)
                                }
                            }

                            Spacer(minLength: 6)

                            if let eq = equipmentLookup(session.equipmentId) {
                                HStack(spacing: 4) {
                                    Image(systemName: "camera.fill")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(DSColor.inkMuted)
                                    Text(eq)
                                        .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                                        .foregroundStyle(DSColor.inkSecondary)
                                        .lineLimit(1)
                                }
                            } else {
                                HStack(spacing: 3) {
                                    Image(systemName: "exclamationmark.circle.fill")
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Text("Thiếu máy")
                                        .font(.system(size: 11.5, weight: .semibold))
                                }
                                .foregroundStyle(DSColor.warning)
                            }
                        }

                        if session.state == .active, let schedEnd = session.scheduledEndMinute {
                            HStack(spacing: 4) {
                                Image(systemName: "clock.badge.checkmark")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("Tự ra ca lúc \(MinuteFormatter.formatWallClockVietnamese(schedEnd))")
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            }
                            .foregroundStyle(DSColor.primaryText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(DSColor.primarySoft, in: Capsule())
                        }
                    }
                }

                Rectangle()
                    .fill(DSColor.hairline)
                    .frame(height: 0.75)

                // Balanced footer: left Stopwatch + colon-blinking cumulative duration + right-aligned continuously visible ~wage
                HStack(alignment: .center) {
                    HStack(alignment: .center, spacing: 4) {
                        Text("Tổng")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(DSColor.inkSecondary)
                        Image(systemName: "stopwatch")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(DSColor.success)
                            .accessibilityHidden(true)
                        CasioColonDurationText(
                            totalMinutes: est.cumulativeMinutes,
                            font: .system(size: 14, weight: .bold, design: .rounded).monospacedDigit(),
                            color: DSColor.success
                        )
                        if est.reachedThreshold {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(DSColor.warning)
                                .accessibilityLabel("Đã đạt 8 giờ")
                        }
                    }

                    Spacer()

                    HStack(alignment: .firstTextBaseline, spacing: 1) {
                        Text("~")
                            .font(.system(size: 13.5, weight: .medium, design: .rounded))
                            .foregroundStyle(DSColor.inkSecondary)
                        Text(CurrencyFormatter.formatVND(est.estimatedWageVND))
                            .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(DSColor.primaryText)
                            .lineLimit(1)
                    }
                    .accessibilityLabel("Ước tính \(CurrencyFormatter.formatVND(est.estimatedWageVND))")
                }
            }
            .padding(.leading, 11)
            .padding(.trailing, 14)
            .padding(.vertical, 11)
        }
        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                .strokeBorder(DSColor.border, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onEdit)
    }
}

// MARK: - Incomplete Worker Card (Amber Leading Bar)

private struct IncompleteWorkerAttendanceCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let worker: Worker
    let summary: DailyAttendanceSummary
    let equipmentLookup: (UUID?) -> String?
    let onAddReturnSession: () -> Void
    let onEdit: () -> Void

    private var orderedSessions: [AttendanceSession] {
        summary.sessions.sorted { ($0.startMinute ?? Int.max) < ($1.startMinute ?? Int.max) }
    }

    var body: some View {
        HStack(spacing: 0) {
            Capsule()
                .fill(DSColor.warning)
                .frame(width: 3.5)
                .padding(.vertical, 12)
                .padding(.leading, 10)

            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(worker.fullName)
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(DSColor.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let idText = worker.compactIdentityText {
                            Text(idText)
                                .font(.system(size: 13, weight: .medium).monospacedDigit())
                                .foregroundStyle(DSColor.inkMuted)
                        }
                    }

                    Spacer(minLength: 4)

                    if !worker.isDeleted {
                        DSIconButton(
                            systemName: "plus",
                            accessibilityLabelText: "Thêm phiên mới cho \(worker.fullName)",
                            tone: .primarySoft,
                            size: 30
                        ) {
                            onAddReturnSession()
                        }
                        .padding(.vertical, -7)
                    }

                    DSIconButton(
                        systemName: "pencil",
                        accessibilityLabelText: "Sửa chấm công \(worker.fullName)",
                        tone: .editSubtle,
                        size: 30
                    ) {
                        onEdit()
                    }
                    .padding(.vertical, -7)
                    .padding(.trailing, -4)
                }

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(orderedSessions) { session in
                        HStack(spacing: 6) {
                            if session.state == .completed, let st = session.startMinute, let en = session.endMinute {
                                HStack(spacing: 3) {
                                    Image(systemName: "clock")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(DSColor.inkMuted)
                                    Text(MinuteFormatter.formatWallClockRangeVietnamese(startMinute: st, endMinute: en))
                                        .font(.system(size: 13.5, weight: .medium).monospacedDigit())
                                        .foregroundStyle(DSColor.inkPrimary)
                                }
                                HStack(spacing: 3) {
                                    Image(systemName: "stopwatch")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(DSColor.durationAccent)
                                    Text(MinuteFormatter.formatDurationHMM(max(0, en - st)))
                                        .font(.system(size: 13.5, weight: .semibold, design: .rounded).monospacedDigit())
                                        .foregroundStyle(DSColor.durationAccent)
                                }
                            } else {
                                HStack(spacing: 3) {
                                    Image(systemName: "clock")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(DSColor.warning)
                                    Text(MinuteFormatter.formatWallClockRangeVietnamese(startMinute: session.startMinute, endMinute: session.endMinute))
                                        .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(DSColor.warning)
                                }
                            }

                            Spacer(minLength: 6)

                            if let eq = equipmentLookup(session.equipmentId) {
                                HStack(spacing: 4) {
                                    Image(systemName: "camera.fill")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(DSColor.inkMuted)
                                    Text(eq)
                                        .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                                        .foregroundStyle(DSColor.inkSecondary)
                                }
                            } else {
                                Text("Thiếu máy")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(DSColor.warning)
                            }
                        }
                    }
                }

                Rectangle()
                    .fill(DSColor.hairline)
                    .frame(height: 0.75)

                HStack(alignment: .center) {
                    HStack(spacing: 4) {
                        Image(systemName: "stopwatch")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(DSColor.inkMuted)
                        Text("Tổng \(MinuteFormatter.formatDurationHMM(summary.totalCompletedMinutes))")
                            .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(DSColor.inkSecondary)
                    }
                    Spacer()
                    Text(CurrencyFormatter.formatVND(summary.dailyWageVND))
                        .font(.system(size: 14.5, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(DSColor.primaryText)
                }
            }
            .padding(.leading, 11)
            .padding(.trailing, 14)
            .padding(.vertical, 11)
        }
        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                .strokeBorder(DSColor.warning.opacity(0.45), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onEdit)
    }
}

// MARK: - Completed Worker Row inside Things-3 Grouped Container

private struct CompletedWorkerAttendanceRow: View {
    let worker: Worker
    let summary: DailyAttendanceSummary
    let equipmentLookup: (UUID?) -> String?
    let onAddReturnSession: () -> Void
    let onEdit: () -> Void

    private var orderedSessions: [AttendanceSession] {
        summary.sessions.sorted { ($0.startMinute ?? Int.max) < ($1.startMinute ?? Int.max) }
    }

    private var reachedEightHours: Bool {
        summary.totalCompletedMinutes >= 480
    }

    private var identityComposedTitle: Text {
        let nameText = Text(worker.fullName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(DSColor.inkPrimary)
        if let idText = worker.compactIdentityText {
            return nameText
                + Text("  \(idText)")
                    .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(DSColor.inkMuted)
        }
        return nameText
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            // 1. Left: Worker name, compact identity & stacked session details
            VStack(alignment: .leading, spacing: 4.5) {
                identityComposedTitle
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)

                VStack(alignment: .leading, spacing: 3) {
                    ForEach(orderedSessions) { session in
                        HStack(spacing: 6) {
                            if let st = session.startMinute, let en = session.endMinute {
                                HStack(spacing: 3) {
                                    Image(systemName: "clock")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(DSColor.inkMuted)
                                        .accessibilityHidden(true)
                                    Text(MinuteFormatter.formatWallClockRangeVietnamese(startMinute: st, endMinute: en))
                                        .font(.system(size: 13, weight: .regular).monospacedDigit())
                                        .foregroundStyle(DSColor.inkSecondary)
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel("Khung giờ \(MinuteFormatter.formatWallClockRangeVietnamese(startMinute: st, endMinute: en))")

                                HStack(spacing: 2.5) {
                                    Image(systemName: "stopwatch")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(DSColor.durationAccent)
                                        .accessibilityHidden(true)
                                    Text(MinuteFormatter.formatDurationHMM(max(0, en - st)))
                                        .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                                        .foregroundStyle(DSColor.durationAccent)
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel("Thời lượng \(MinuteFormatter.formatDurationHMM(max(0, en - st)))")
                            } else {
                                HStack(spacing: 3) {
                                    Image(systemName: "clock")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(DSColor.inkMuted)
                                    Text(MinuteFormatter.formatWallClockRangeVietnamese(startMinute: session.startMinute, endMinute: session.endMinute))
                                        .font(.system(size: 13).monospacedDigit())
                                        .foregroundStyle(DSColor.inkSecondary)
                                }
                            }

                            if let eq = equipmentLookup(session.equipmentId) {
                                HStack(spacing: 2.5) {
                                    Image(systemName: "camera.fill")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(DSColor.inkMuted)
                                    Text(eq)
                                        .font(.system(size: 12.5, weight: .medium, design: .rounded).monospacedDigit())
                                        .foregroundStyle(DSColor.inkMuted)
                                }
                            } else {
                                Text("· Thiếu máy")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(DSColor.warning)
                            }
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 2. Right: Official daily wage paired directly with Stopwatch icon + total duration & 8h lightning indicator
            VStack(alignment: .trailing, spacing: 3) {
                Text(CurrencyFormatter.formatVND(summary.dailyWageVND))
                    .font(.system(size: 14.5, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(DSColor.primaryText)
                    .lineLimit(1)

                HStack(spacing: 3) {
                    Image(systemName: "stopwatch")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(DSColor.inkMuted)
                        .accessibilityHidden(true)
                    Text(MinuteFormatter.formatDurationHMM(summary.totalCompletedMinutes))
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(DSColor.inkSecondary)
                        .lineLimit(1)

                    if reachedEightHours {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(DSColor.warning)
                            .accessibilityLabel("Đã đạt 8 giờ")
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            // 3. Far right: Independent quick-add session button (separated cleanly from informational metrics)
            if !worker.isDeleted {
                Button {
                    DSHaptics.impactLight()
                    onAddReturnSession()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(DSColor.primaryText)
                        .frame(width: 28, height: 28)
                        .background(DSColor.primarySoft, in: Circle())
                        .frame(minWidth: 38, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, -6)
                .accessibilityLabel("Thêm phiên mới cho \(worker.fullName)")
            }
        }
        .padding(.leading, 15)
        .padding(.trailing, 15)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture(perform: onEdit)
    }
}

/// Casio LCD-style colon-only binary blinking (1,000 ms visible, 500 ms invisible = 1,500 ms cycle) for `H:MM` live durations.
/// Hour and minute digits stay continuously visible with zero layout shift; ONLY the `:` character toggles opacity.
/// Anchored to a shared epoch (`timeIntervalSinceReferenceDate == 0`) at 2 Hz (`0.5 s` tick: `phase 0, 1` ON = 1,000 ms,
/// `phase 2` OFF = 500 ms) so all live colons across the screen blink in strict lockstep, with instant binary transitions,
/// full Reduce Motion compliance, and zero payroll/DB/network triggers.
private struct CasioColonDurationText: View {
    let totalMinutes: Int
    var font: Font = .footnote.weight(.semibold).monospacedDigit()
    var color: Color = DSColor.success
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let sharedEpoch = Date(timeIntervalSinceReferenceDate: 0)

    var body: some View {
        let parts = MinuteFormatter.formatDurationHMMParts(totalMinutes)
        if reduceMotion {
            Text("\(parts.hours):\(parts.minutes)")
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
        } else {
            TimelineView(.periodic(from: Self.sharedEpoch, by: 0.5)) { context in
                let step = Int64(floor(context.date.timeIntervalSinceReferenceDate * 2.0 + 1e-6))
                let phase = ((step % 3) + 3) % 3
                let isColonVisible = phase < 2
                HStack(spacing: 0) {
                    Text(parts.hours)
                    Text(":")
                        .opacity(isColonVisible ? 1.0 : 0.0)
                    Text(parts.minutes)
                }
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
                .transaction { $0.animation = nil }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(parts.hours):\(parts.minutes)")
            }
        }
    }
}
