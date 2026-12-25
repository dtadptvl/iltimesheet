import SwiftUI
import ILTimesheetCore

private struct AttendanceEditTarget: Identifiable {
    let worker: Worker
    let workDate: WorkDate
    let preferredShift: WorkShift?
    var id: String { "\(workDate.isoString)|\(worker.id.uuidString)" }
}

private struct AttendanceShiftRowItem: Identifiable {
    let id: String
    let workDate: WorkDate
    let shift: WorkShift
    let worker: Worker
    let summary: WorkerShiftSummary
    let equipmentLabel: String?
    let siteLabel: String?
}

private struct AttendanceAllDayRowItem: Identifiable {
    let id: String
    let workDate: WorkDate
    let worker: Worker
    let summary: DailyAttendanceSummary
    let siteLabel: String?
}

private struct AttendanceDisplaySnapshot {
    let workDate: WorkDate
    let scope: AttendanceScope
    let shiftFilter: AttendanceTabView.ShiftStatusFilter
    let selectedSiteId: UUID?
    let searchText: String
    let activeCountsByShift: [WorkShift: Int]
    let stalePreviousDaySessions: [AttendanceSession]
    let shiftOverview: ShiftOverviewMetrics?
    let shiftRows: [AttendanceShiftRowItem]
    let notStartedWorkers: [Worker]
    let allDayRows: [AttendanceAllDayRowItem]
    let allDayActiveCount: Int
    let allDayCompletedCount: Int
    let allDayIncompleteCount: Int
    let allDayTotalMinutes: Int
    let allDayTotalWageVND: Int
    let activeCountForCheckoutButton: Int

    /// Deterministic container identity scoped to the active date, shift/all-day mode, filter, and Site.
    /// Forces SwiftUI to discard any previous date/scope card subtree atomically on navigation so stale
    /// cards or stale action closures from another date/scope can NEVER persist across transitions.
    var listIdentity: String {
        "\(workDate.isoString)|\(scope.id)|\(shiftFilter.rawValue)|\(selectedSiteId?.uuidString ?? "all")"
    }

    var availableFilterOptions: [AttendanceTabView.ShiftStatusFilter] {
        scope.shiftValue != nil
            ? [.all, .active, .completed, .notStarted, .incomplete]
            : [.all, .active, .completed, .incomplete]
    }

    func badgeCount(for filter: AttendanceTabView.ShiftStatusFilter) -> Int? {
        if let ov = shiftOverview {
            switch filter {
            case .all: return ov.participatingWorkerCount
            case .active: return ov.activeWorkerCount
            case .completed: return ov.completedWorkerCount
            case .notStarted: return notStartedWorkers.count
            case .incomplete: return ov.incompleteWorkerCount > 0 ? ov.incompleteWorkerCount : nil
            }
        } else {
            switch filter {
            case .all: return allDayRows.count
            case .active: return allDayActiveCount
            case .completed: return allDayCompletedCount
            case .incomplete: return allDayIncompleteCount > 0 ? allDayIncompleteCount : nil
            case .notStarted: return nil
            }
        }
    }
}

struct AttendanceTabView: View {
    @EnvironmentObject private var store: AppStore
    let onOpenSettings: () -> Void

    @State private var scope: AttendanceScope = .shift(ShiftEngine.suggestedShift())
    @State private var searchText = ""
    @State private var selectedSiteId: UUID? = nil
    @State private var shiftFilter: ShiftStatusFilter = .all
    @State private var showDatePickerSheet = false
    @State private var showEveningConfig = false
    @State private var showCheckInSheet = false
    @State private var showBulkCheckIn = false
    @State private var showBulkCheckOut = false
    @State private var showNotStartedWorkers = false
    @State private var isFabMenuExpanded = false

    @State private var quickCheckInWorker: Worker? = nil
    @State private var checkoutTarget: (worker: Worker, session: AttendanceSession)? = nil
    @State private var editingTarget: AttendanceEditTarget? = nil
    @State private var directEditSingleTarget: (worker: Worker, session: AttendanceSession)? = nil

    enum ShiftStatusFilter: String, CaseIterable, Identifiable {
        case all = "Tất cả"
        case active = "Đang làm"
        case completed = "Đã ra ca"
        case notStarted = "Chưa vào ca"
        case incomplete = "Chưa chốt giờ"
        var id: String { rawValue }

        func label(for scope: AttendanceScope) -> String {
            if self == .completed && scope == .allDay {
                return "Hoàn tất"
            }
            return rawValue
        }
    }

    private var currentShiftForActions: WorkShift {
        scope.shiftValue ?? ShiftEngine.suggestedShift(schedules: store.db.shiftSchedules)
    }

    // MARK: - Single Coherent Per-Render Snapshot (Header, Filters, Actions & Rows Derived Together)

    private func buildSnapshot() -> AttendanceDisplaySnapshot {
        let targetDate = store.selectedDate
        let activeScope = scope
        let activeWorkersDirectory = store.db.workers.filter { !$0.isDeleted && $0.isActive }
        let daySessions = store.db.sessions.filter { !$0.isDeleted && $0.workDate == targetDate }
        let operationalShiftSessions = store.db.sessions.filter { !$0.isDeleted && $0.effectiveShiftDate == targetDate }
        let staleSessions = ShiftEngine.staleActiveSessions(in: store.db)

        var countsByShift: [WorkShift: Int] = [:]
        for s in operationalShiftSessions where s.state == .active {
            if let sh = ShiftEngine.resolvedShift(for: s, schedules: store.db.shiftSchedules) {
                countsByShift[sh, default: 0] += 1
            }
        }

        let eligibleCheckoutSessions = operationalShiftSessions.filter { session in
            guard session.state == .active else { return false }
            if let sh = activeScope.shiftValue {
                return ShiftEngine.resolvedShift(for: session, schedules: store.db.shiftSchedules) == sh
            }
            return true
        }
        let checkoutCount = Set(eligibleCheckoutSessions.map(\.workerId)).count

        if let sh = activeScope.shiftValue {
            let overview = ShiftEngine.shiftOverview(
                shift: sh,
                date: targetDate,
                sessions: store.db.sessions,
                schedules: store.db.shiftSchedules
            )

            let participatingIds = Set(
                operationalShiftSessions
                    .filter { ShiftEngine.resolvedShift(for: $0, schedules: store.db.shiftSchedules) == sh }
                    .map(\.workerId)
            )
            let candidateWorkers = store.db.workers.filter { participatingIds.contains($0.id) }
            let filteredDirectory = searchText.isEmpty
                ? candidateWorkers
                : candidateWorkers.filter { VietnameseSearch.matches(query: searchText, target: "\($0.fullName) \($0.birthYear ?? 0)") }

            var rows: [AttendanceShiftRowItem] = []
            for worker in filteredDirectory {
                let sum = ShiftEngine.workerShiftSummary(
                    workerId: worker.id,
                    shift: sh,
                    date: targetDate,
                    sessions: store.db.sessions,
                    schedules: store.db.shiftSchedules
                )
                guard sum.participated else { continue }
                if let siteFilter = selectedSiteId, !sum.sessions.contains(where: { $0.siteId == siteFilter }) {
                    continue
                }
                switch shiftFilter {
                case .all: break
                case .active: if sum.status != .active { continue }
                case .completed: if sum.status != .completed { continue }
                case .incomplete: if sum.status != .incomplete { continue }
                case .notStarted: continue
                }
                rows.append(AttendanceShiftRowItem(
                    id: "\(targetDate.isoString)|\(sh.rawValue)|\(worker.id.uuidString)",
                    workDate: targetDate,
                    shift: sh,
                    worker: worker,
                    summary: sum,
                    equipmentLabel: equipmentLabel(for: sum.sessions),
                    siteLabel: siteLabel(for: sum.sessions)
                ))
            }
            rows.sort { lhs, rhs in
                let lp = priority(for: lhs.summary.status)
                let rp = priority(for: rhs.summary.status)
                if lp != rp { return lp < rp }
                return VietnameseSearch.compareWorkers(lhs.worker, rhs.worker)
            }

            let notStarted = VietnameseSearch.searchWorkers(query: searchText, in: activeWorkersDirectory)
                .filter { !participatingIds.contains($0.id) }

            return AttendanceDisplaySnapshot(
                workDate: targetDate,
                scope: activeScope,
                shiftFilter: shiftFilter,
                selectedSiteId: selectedSiteId,
                searchText: searchText,
                activeCountsByShift: countsByShift,
                stalePreviousDaySessions: staleSessions,
                shiftOverview: overview,
                shiftRows: rows,
                notStartedWorkers: notStarted,
                allDayRows: [],
                allDayActiveCount: 0,
                allDayCompletedCount: 0,
                allDayIncompleteCount: 0,
                allDayTotalMinutes: 0,
                allDayTotalWageVND: 0,
                activeCountForCheckoutButton: checkoutCount
            )
        } else {
            let workersWithSessions = Set(daySessions.map(\.workerId))
            let candidateWorkers = store.db.workers.filter { workersWithSessions.contains($0.id) }
            let filteredWorkers = searchText.isEmpty
                ? candidateWorkers
                : candidateWorkers.filter { VietnameseSearch.matches(query: searchText, target: "\($0.fullName) \($0.birthYear ?? 0)") }

            var unfilteredEntries: [(Worker, DailyAttendanceSummary)] = []
            for w in filteredWorkers {
                let summary = PayrollEngine.dailySummary(
                    workerId: w.id,
                    date: targetDate,
                    sessions: daySessions,
                    rules: store.db.payrollRules
                )
                if let siteFilter = selectedSiteId, !summary.sessions.contains(where: { $0.siteId == siteFilter }) {
                    continue
                }
                unfilteredEntries.append((w, summary))
            }

            let activeCount = unfilteredEntries.filter { $0.1.hasActiveSession }.count
            let completedCount = unfilteredEntries.filter { $0.1.status == .completed }.count
            let incompleteCount = unfilteredEntries.filter { $0.1.hasIncompleteSession }.count
            let totalMinutes = unfilteredEntries.reduce(0) { $0 + $1.1.totalCompletedMinutes }
            let totalWage = unfilteredEntries.reduce(0) { $0 + $1.1.dailyWageVND }

            var visibleRows: [AttendanceAllDayRowItem] = []
            for (w, summary) in unfilteredEntries {
                switch shiftFilter {
                case .all, .notStarted: break
                case .active: if !summary.hasActiveSession { continue }
                case .completed: if summary.status != .completed { continue }
                case .incomplete: if !summary.hasIncompleteSession { continue }
                }
                visibleRows.append(AttendanceAllDayRowItem(
                    id: "\(targetDate.isoString)|allDay|\(w.id.uuidString)",
                    workDate: targetDate,
                    worker: w,
                    summary: summary,
                    siteLabel: siteLabel(for: summary.sessions)
                ))
            }
            visibleRows.sort { lhs, rhs in
                let lp = lhs.summary.hasIncompleteSession ? 0 : (lhs.summary.hasActiveSession ? 1 : 2)
                let rp = rhs.summary.hasIncompleteSession ? 0 : (rhs.summary.hasActiveSession ? 1 : 2)
                if lp != rp { return lp < rp }
                return VietnameseSearch.compareWorkers(lhs.worker, rhs.worker)
            }

            return AttendanceDisplaySnapshot(
                workDate: targetDate,
                scope: activeScope,
                shiftFilter: shiftFilter,
                selectedSiteId: selectedSiteId,
                searchText: searchText,
                activeCountsByShift: countsByShift,
                stalePreviousDaySessions: staleSessions,
                shiftOverview: nil,
                shiftRows: [],
                notStartedWorkers: [],
                allDayRows: visibleRows,
                allDayActiveCount: activeCount,
                allDayCompletedCount: completedCount,
                allDayIncompleteCount: incompleteCount,
                allDayTotalMinutes: totalMinutes,
                allDayTotalWageVND: totalWage,
                activeCountForCheckoutButton: checkoutCount
            )
        }
    }

    // MARK: - Atomic Date Navigation (Build 11 P1-1)

    private func navigateToDate(_ newDate: WorkDate) {
        let today = WorkDate.today()
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            store.selectedDate = newDate
            if newDate < today {
                scope = .allDay
                if shiftFilter == .notStarted {
                    shiftFilter = .all
                }
            } else if newDate == today {
                let suggested = ShiftEngine.suggestedShift(schedules: store.db.shiftSchedules)
                scope = .shift(suggested)
                store.selectedShift = suggested
            }
            isFabMenuExpanded = false
            checkoutTarget = nil
            editingTarget = nil
            quickCheckInWorker = nil
        }
    }

    private func openCheckoutSafely(worker: Worker, session: AttendanceSession, expectedDate: WorkDate) {
        guard expectedDate == store.selectedDate else { return }
        guard let liveSession = store.db.sessions.first(where: {
            $0.id == session.id && !$0.isDeleted && $0.state == .active && $0.effectiveShiftDate == expectedDate
        }) else {
            return
        }
        checkoutTarget = (worker, liveSession)
    }

    private func openEditSafely(worker: Worker, expectedDate: WorkDate, preferredShift: WorkShift?) {
        guard expectedDate == store.selectedDate else { return }
        editingTarget = AttendanceEditTarget(worker: worker, workDate: expectedDate, preferredShift: preferredShift)
    }

    var body: some View {
        let snapshot = buildSnapshot()

        NavigationStack {
            attendanceRootContent(snapshot: snapshot)
                .navigationTitle("Chấm công")
                .navigationBarTitleDisplayMode(.large)
                .searchable(text: $searchText, prompt: "Tìm nhân công theo tên hoặc năm sinh...")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if store.selectedDate != .today() {
                            Button("Hôm nay") {
                                DSHaptics.selection()
                                navigateToDate(.today())
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        SyncToolbarButton(onOpenSettings: onOpenSettings)
                    }
                }
                .onChange(of: scope) { _, newScope in
                    if let sh = newScope.shiftValue {
                        store.selectedShift = sh
                    } else if shiftFilter == .notStarted {
                        shiftFilter = .all
                    }
                }
                .sheet(isPresented: $showDatePickerSheet) {
                    datePickerSheetContent
                }
                .sheet(isPresented: $showEveningConfig) {
                    EveningShiftConfigSheet(workDate: store.selectedDate)
                        .environmentObject(store)
                }
                .sheet(isPresented: $showCheckInSheet) {
                    ShiftCheckInSheet(
                        workDate: store.selectedDate,
                        initialShift: currentShiftForActions,
                        preselectedWorker: nil,
                        defaultSiteId: selectedSiteId
                    )
                    .environmentObject(store)
                }
                .sheet(item: $quickCheckInWorker) { worker in
                    ShiftCheckInSheet(
                        workDate: store.selectedDate,
                        initialShift: currentShiftForActions,
                        preselectedWorker: worker,
                        defaultSiteId: selectedSiteId
                    )
                    .environmentObject(store)
                }
                .sheet(isPresented: $showBulkCheckIn) {
                    BulkShiftCheckInSheet(
                        workDate: store.selectedDate,
                        initialShift: currentShiftForActions
                    )
                    .environmentObject(store)
                }
                .sheet(isPresented: $showBulkCheckOut) {
                    BulkShiftCheckOutSheet(
                        workDate: store.selectedDate,
                        shiftFilter: scope.shiftValue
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
                        preferredShift: target.preferredShift
                    )
                    .environmentObject(store)
                }
                .sheet(item: Binding(
                    get: { directEditSingleTarget?.session },
                    set: { if $0 == nil { directEditSingleTarget = nil } }
                )) { session in
                    if let target = directEditSingleTarget {
                        EditSingleSessionSheet(worker: target.worker, session: session, onSaved: {})
                            .environmentObject(store)
                    }
                }
        }
    }

    private func attendanceRootContent(snapshot: AttendanceDisplaySnapshot) -> some View {
        ZStack(alignment: .bottomTrailing) {
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(spacing: DSSpacing.sm) {
                        Color.clear
                            .frame(height: 0)
                            .id("attendance-top-anchor")

                        workspaceHeaderCard(snapshot: snapshot)
                        bannersStack(snapshot: snapshot)
                        filterStrip(snapshot: snapshot)
                        contentSection(snapshot: snapshot)
                            .id(snapshot.listIdentity)
                            .transaction { $0.animation = nil }
                    }
                    .padding(.horizontal, DSSpacing.lg)
                    .padding(.top, DSSpacing.sm)
                    .padding(.bottom, 152) // Safe clearance for bottom-right floating buttons
                }
                .background(DSColor.canvas)
                .onChange(of: snapshot.listIdentity) { _, _ in
                    scrollProxy.scrollTo("attendance-top-anchor", anchor: .top)
                }
                #if DEBUG
                .task {
                    await runDebugDemoWalkthroughIfRequested(scrollProxy: scrollProxy)
                }
                #endif
            }

            if isFabMenuExpanded {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.16)) {
                            isFabMenuExpanded = false
                        }
                    }
            }

            DSFloatingActionCluster(
                bulkCheckOutCount: snapshot.activeCountForCheckoutButton,
                isMenuExpanded: $isFabMenuExpanded,
                onSingleCheckIn: { showCheckInSheet = true },
                onBulkCheckIn: { showBulkCheckIn = true },
                onBulkCheckOut: { showBulkCheckOut = true }
            )
            .padding(.trailing, DSSpacing.lg)
            .padding(.bottom, 16)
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

    #if DEBUG
    @MainActor
    private func runDebugDemoWalkthroughIfRequested(scrollProxy: ScrollViewProxy) async {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--demo-transition-recording") {
            // Live in-process walkthrough without relaunching (19 overlapping workers: 18 active + 1 completed today vs 18 completed yesterday):
            // 1. Today Morning (scroll down & back up)
            // 2. Yesterday -> auto Cả ngày (scroll down & back up)
            // 3. Today Morning (verify zero stale historical cards)
            // 4. Switch scopes: Afternoon -> Evening -> All-Day -> Morning
            // 5. Apply & clear status filter (.completed -> .all)
            // 6. Repeat Yesterday -> Today Morning transition
            let today = WorkDate.today()
            let yesterday = today.addingDays(-1)
            navigateToDate(today)
            scope = .shift(.morning)
            try? await Task.sleep(for: .milliseconds(1600))
            if let lastId = buildSnapshot().shiftRows.last?.id {
                withAnimation(.easeInOut(duration: 0.7)) { scrollProxy.scrollTo(lastId, anchor: .bottom) }
            }
            try? await Task.sleep(for: .milliseconds(1200))
            withAnimation(.easeInOut(duration: 0.5)) { scrollProxy.scrollTo("attendance-top-anchor", anchor: .top) }
            try? await Task.sleep(for: .milliseconds(1100))

            // Navigate to Yesterday (auto-selects Cả ngày)
            navigateToDate(yesterday)
            try? await Task.sleep(for: .milliseconds(1600))
            if let lastYestId = buildSnapshot().allDayRows.last?.id {
                withAnimation(.easeInOut(duration: 0.7)) { scrollProxy.scrollTo(lastYestId, anchor: .bottom) }
            }
            try? await Task.sleep(for: .milliseconds(1200))
            withAnimation(.easeInOut(duration: 0.5)) { scrollProxy.scrollTo("attendance-top-anchor", anchor: .top) }
            try? await Task.sleep(for: .milliseconds(1100))

            // Return to Today Morning
            navigateToDate(today)
            scope = .shift(.morning)
            try? await Task.sleep(for: .milliseconds(1500))

            // Switch scopes on Today: Afternoon -> Evening -> All-Day -> Morning
            scope = .shift(.afternoon)
            try? await Task.sleep(for: .milliseconds(900))
            scope = .shift(.evening)
            try? await Task.sleep(for: .milliseconds(900))
            scope = .allDay
            try? await Task.sleep(for: .milliseconds(1200))
            scope = .shift(.morning)
            try? await Task.sleep(for: .milliseconds(1000))

            // Status filter: Completed -> All
            shiftFilter = .completed
            try? await Task.sleep(for: .milliseconds(1100))
            shiftFilter = .all
            try? await Task.sleep(for: .milliseconds(900))

            // Repeat Yesterday -> Today transition once more to prove deterministic zero-stale rendering
            navigateToDate(yesterday)
            try? await Task.sleep(for: .milliseconds(1500))
            navigateToDate(today)
            scope = .shift(.morning)
            return
        }

        if args.contains("--demo-all-day") {
            navigateToDate(WorkDate.today().addingDays(-1))
        } else if args.contains("--demo-overnight-evening") {
            scope = .shift(.evening)
        }
        try? await Task.sleep(for: .milliseconds(450))
        if args.contains("--demo-fab-menu") {
            withAnimation(.easeOut(duration: 0.18)) {
                isFabMenuExpanded = true
            }
        } else if args.contains("--demo-open-checkin") {
            showCheckInSheet = true
        } else if args.contains("--demo-open-evening-config") {
            scope = .shift(.evening)
            showEveningConfig = true
        } else if args.contains("--demo-open-checkout") {
            if let active = store.db.sessions.first(where: { !$0.isDeleted && $0.state == .active }),
               let w = store.worker(by: active.workerId) {
                checkoutTarget = (w, active)
            }
        } else if args.contains("--demo-open-edit-exact") {
            if let exact = store.db.sessions.first(where: { !$0.isDeleted && ($0.startMinute ?? 0) % 5 != 0 }),
               let w = store.worker(by: exact.workerId) {
                directEditSingleTarget = (w, exact)
            }
        }
    }
    #endif

    // MARK: - Top Shift Workspace Header Card (Compact, No Oversized Action Buttons)

    private func workspaceHeaderCard(snapshot: AttendanceDisplaySnapshot) -> some View {
        DSCard(padding: DSSpacing.md) {
            VStack(spacing: DSSpacing.sm) {
                // Date Navigator
                HStack {
                    Button {
                        DSHaptics.selection()
                        navigateToDate(snapshot.workDate.addingDays(-1))
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(DSColor.primaryText)
                            .frame(width: 40, height: 40)
                            .background(DSColor.primarySoft, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Ngày hôm trước")

                    Spacer()

                    Button {
                        showDatePickerSheet = true
                    } label: {
                        VStack(spacing: 1) {
                            HStack(spacing: 5) {
                                Text("\(snapshot.workDate.weekdayVietnamese), \(snapshot.workDate.displayDDMMYYYY)")
                                    .font(.headline)
                                    .foregroundStyle(DSColor.inkPrimary)
                                Image(systemName: "calendar")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DSColor.primaryText)
                            }
                            if snapshot.workDate == .today() {
                                Text("Hôm nay")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(DSColor.primaryText)
                            }
                        }
                        .frame(minHeight: 40)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        DSHaptics.selection()
                        navigateToDate(snapshot.workDate.addingDays(1))
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(DSColor.primaryText)
                            .frame(width: 40, height: 40)
                            .background(DSColor.primarySoft, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Ngày tiếp theo")
                }

                // 4-Segment Shift Selector
                DSShiftSelectorBar(selection: $scope, activeCounts: snapshot.activeCountsByShift)

                // Active Shift Hours Context Row
                if let sh = snapshot.scope.shiftValue {
                    let win = store.shiftWindow(for: sh, on: snapshot.workDate)
                    HStack(spacing: DSSpacing.sm) {
                        Image(systemName: sh.symbolName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(sh == .evening ? DSColor.evening : DSColor.primaryText)
                            .accessibilityHidden(true)
                        Text("\(sh.displayNameVietnamese) · \(win.crossesMidnight ? win.formattedRangeVietnamese : win.formattedRangeClock)")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(DSColor.inkPrimary)
                        Spacer()
                        if sh == .evening {
                            Button("Đổi giờ") {
                                showEveningConfig = true
                            }
                            .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                        }
                    }
                    .padding(.horizontal, DSSpacing.sm)
                    .padding(.vertical, 6)
                    .background(DSColor.surfaceMuted.opacity(0.65), in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
                } else {
                    HStack(spacing: DSSpacing.sm) {
                        Image(systemName: "calendar.day.timeline.left")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DSColor.primaryText)
                            .accessibilityHidden(true)
                        Text("Cả ngày \(snapshot.workDate.displayDDMMYYYY)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DSColor.inkPrimary)
                        Spacer()
                        Text(CurrencyFormatter.formatVND(snapshot.allDayTotalWageVND))
                            .font(.subheadline.bold().monospacedDigit())
                            .foregroundStyle(DSColor.primaryText)
                    }
                    .padding(.horizontal, DSSpacing.sm)
                    .padding(.vertical, 6)
                    .background(DSColor.surfaceMuted.opacity(0.65), in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
                }

                // Compact Operational Metrics
                if let ov = snapshot.shiftOverview {
                    HStack(spacing: DSSpacing.xs) {
                        DSMetricTile(title: "Tham gia", value: "\(ov.participatingWorkerCount)", tone: .completed)
                        DSMetricTile(title: "Đang làm", value: "\(ov.activeWorkerCount)", tone: ov.activeWorkerCount > 0 ? .active : .neutral)
                        DSMetricTile(title: "Đã ra ca", value: "\(ov.completedWorkerCount)", tone: .neutral)
                        DSMetricTile(title: "Giờ xong", value: MinuteFormatter.formatDurationShortVietnamese(ov.totalCompletedMinutes), tone: .neutral)
                    }
                } else {
                    HStack(spacing: DSSpacing.xs) {
                        DSMetricTile(title: "Đi làm", value: "\(snapshot.allDayActiveCount + snapshot.allDayCompletedCount + snapshot.allDayIncompleteCount)", tone: .completed)
                        DSMetricTile(title: "Đang làm", value: "\(snapshot.allDayActiveCount)", tone: snapshot.allDayActiveCount > 0 ? .active : .neutral)
                        DSMetricTile(title: "Hoàn tất", value: "\(snapshot.allDayCompletedCount)", tone: .neutral)
                        DSMetricTile(title: "Tổng giờ", value: MinuteFormatter.formatDurationShortVietnamese(snapshot.allDayTotalMinutes), tone: .neutral)
                    }
                }
            }
        }
    }

    // MARK: - Operational Banners (Non-Blocking)

    @ViewBuilder
    private func bannersStack(snapshot: AttendanceDisplaySnapshot) -> some View {
        if !store.isOnline {
            DSBanner(
                icon: "wifi.slash",
                title: "Đang hoạt động ngoại tuyến",
                message: "Chấm công vẫn lưu an toàn trên iPhone và sẽ tự đồng bộ khi có mạng.",
                tone: .neutral
            )
        }

        if snapshot.workDate == .today() && !snapshot.stalePreviousDaySessions.isEmpty {
            let count = snapshot.stalePreviousDaySessions.count
            let oldestDate = snapshot.stalePreviousDaySessions.first?.effectiveShiftDate ?? snapshot.workDate.addingDays(-1)
            DSBanner(
                icon: "clock.badge.exclamationmark",
                title: "\(count) phiên ngày cũ chưa chốt giờ",
                message: "Không chặn chấm công hôm nay. Chạm để xem và chốt giờ ra khi tiện.",
                tone: .warning,
                actionTitle: "Xem \(oldestDate.displayDDMM)"
            ) {
                navigateToDate(oldestDate)
            }
        }

        if let ov = snapshot.shiftOverview, ov.unclassifiedSessionCount > 0 {
            DSBanner(
                icon: "questionmark.folder.fill",
                title: "Có \(ov.unclassifiedSessionCount) phiên chưa phân ca",
                message: "Chuyển sang mục Cả ngày để xem và chọn ca cho các phiên cũ chưa rõ ca.",
                tone: .warning,
                actionTitle: "Xem cả ngày"
            ) {
                scope = .allDay
            }
        }

        let incompleteAlertCount = snapshot.shiftOverview?.incompleteWorkerCount ?? snapshot.allDayIncompleteCount
        if incompleteAlertCount > 0 {
            DSBanner(
                icon: "exclamationmark.triangle.fill",
                title: "Có \(incompleteAlertCount) nhân công chưa chốt giờ",
                message: "Chạm biểu tượng sửa trên thẻ để bổ sung giờ vào hoặc giờ ra.",
                tone: .warning
            )
        }
    }

    // MARK: - Filter Strip

    private func filterStrip(snapshot: AttendanceDisplaySnapshot) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DSSpacing.sm) {
                ForEach(snapshot.availableFilterOptions) { option in
                    DSFilterChip(
                        title: option.label(for: snapshot.scope),
                        count: snapshot.badgeCount(for: option),
                        isSelected: snapshot.shiftFilter == option
                    ) {
                        shiftFilter = option
                    }
                }

                if !store.db.sites.filter({ !$0.isDeleted && $0.isActive }).isEmpty {
                    Menu {
                        Button("Tất cả Site") { selectedSiteId = nil }
                        ForEach(store.db.sites.filter { !$0.isDeleted && $0.isActive }) { site in
                            Button(site.name) { selectedSiteId = site.id }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "building.2")
                                .font(.caption.weight(.semibold))
                            Text(store.site(by: snapshot.selectedSiteId)?.name ?? "Site")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(snapshot.selectedSiteId != nil ? DSColor.primaryText : DSColor.inkPrimary)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 38)
                        .background(snapshot.selectedSiteId != nil ? DSColor.primarySoft : DSColor.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(DSColor.border, lineWidth: 1))
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Main Content (Shift Mode vs Unified All-Day Mode, Strictly Keyed by Date & Scope)

    @ViewBuilder
    private func contentSection(snapshot: AttendanceDisplaySnapshot) -> some View {
        VStack(spacing: DSSpacing.sm) {
            if let sh = snapshot.scope.shiftValue {
                if snapshot.shiftFilter == .notStarted {
                    notStartedSection(snapshot: snapshot, shift: sh, alwaysExpanded: true)
                } else {
                    if snapshot.shiftRows.isEmpty {
                        DSEmptyState(
                            icon: sh.symbolName,
                            title: "Chưa có nhân công trong \(sh.displayNameVietnamese)",
                            message: "Bấm nút + góc dưới phải để giao máy và vào ca nhanh.",
                            actionTitle: "Vào \(sh.displayNameVietnamese)"
                        ) {
                            showCheckInSheet = true
                        }
                    } else {
                        DSSectionHeader(
                            title: "Danh sách \(sh.displayNameVietnamese)",
                            trailingText: "\(snapshot.shiftRows.count) người"
                        )

                        ForEach(snapshot.shiftRows) { item in
                            WorkerShiftCard(
                                worker: item.worker,
                                summary: item.summary,
                                equipmentLabel: item.equipmentLabel,
                                siteLabel: item.siteLabel,
                                onCheckOut: { session in
                                    openCheckoutSafely(worker: item.worker, session: session, expectedDate: item.workDate)
                                },
                                onEdit: {
                                    openEditSafely(worker: item.worker, expectedDate: item.workDate, preferredShift: item.shift)
                                }
                            )
                        }
                    }

                    if snapshot.shiftFilter == .all && !snapshot.notStartedWorkers.isEmpty {
                        notStartedSection(snapshot: snapshot, shift: sh, alwaysExpanded: !snapshot.searchText.isEmpty)
                    }
                }
            } else {
                // Unified All-Day mode: strictly ONE daily summary card per participating worker
                if snapshot.allDayRows.isEmpty {
                    DSEmptyState(
                        icon: "clock.badge.questionmark",
                        title: "Chưa có chấm công ngày \(snapshot.workDate.displayDDMMYYYY)",
                        message: "Bấm nút + góc dưới phải để bắt đầu chấm công cho ngày này.",
                        actionTitle: "Vào ca mới"
                    ) {
                        showCheckInSheet = true
                    }
                } else {
                    DSSectionHeader(
                        title: "Tổng hợp cả ngày",
                        trailingText: "\(snapshot.allDayRows.count) nhân công"
                    )

                    ForEach(snapshot.allDayRows) { entry in
                        AllDayWorkerCard(
                            worker: entry.worker,
                            summary: entry.summary,
                            schedules: store.db.shiftSchedules,
                            equipmentLookup: { store.equipment(by: $0)?.code },
                            siteLabel: entry.siteLabel,
                            onCheckOut: { session in
                                openCheckoutSafely(worker: entry.worker, session: session, expectedDate: entry.workDate)
                            },
                            onEdit: {
                                openEditSafely(worker: entry.worker, expectedDate: entry.workDate, preferredShift: nil)
                            }
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func notStartedSection(snapshot: AttendanceDisplaySnapshot, shift: WorkShift, alwaysExpanded: Bool) -> some View {
        let list = snapshot.notStartedWorkers
        if !list.isEmpty {
            VStack(spacing: DSSpacing.xs) {
                if !alwaysExpanded {
                    Button {
                        DSHaptics.selection()
                        showNotStartedWorkers.toggle()
                    } label: {
                        HStack {
                            Text("Chưa vào \(shift.displayNameVietnamese) (\(list.count))")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DSColor.inkSecondary)
                            Spacer()
                            Image(systemName: showNotStartedWorkers ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(DSColor.inkMuted)
                        }
                        .padding(.horizontal, DSSpacing.md)
                        .frame(minHeight: 44)
                        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous).strokeBorder(DSColor.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                } else {
                    DSSectionHeader(title: "Chưa vào \(shift.displayNameVietnamese)", trailingText: "\(list.count) người")
                }

                if alwaysExpanded || showNotStartedWorkers {
                    ForEach(list, id: \.id) { worker in
                        let activeTodayElsewhere = store.db.sessions.first(where: {
                            !$0.isDeleted && $0.workerId == worker.id && $0.state == .active &&
                            $0.effectiveShiftDate == snapshot.workDate &&
                            !ShiftEngine.isStalePreviousDayActive($0, schedules: store.db.shiftSchedules)
                        })
                        DSCard(padding: 12) {
                            HStack(spacing: DSSpacing.sm) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(worker.displayNameWithBirthYear)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DSColor.inkPrimary)
                                    if let other = activeTodayElsewhere {
                                        let otherShift = ShiftEngine.resolvedShift(for: other, schedules: store.db.shiftSchedules)?.displayNameVietnamese ?? "ca khác"
                                        Text("Đang làm ở \(otherShift) · Vào: \(MinuteFormatter.formatClockVietnamese(other.startMinute ?? 0))")
                                            .font(.caption)
                                            .foregroundStyle(DSColor.success)
                                    } else {
                                        Text("Chưa vào \(shift.displayNameVietnamese)")
                                            .font(.caption)
                                            .foregroundStyle(DSColor.inkMuted)
                                    }
                                }
                                Spacer()
                                if let other = activeTodayElsewhere {
                                    DSIconButton(
                                        systemName: "stop.fill",
                                        accessibilityLabelText: "Ra ca cho \(worker.fullName)",
                                        tone: .stopDestructive
                                    ) {
                                        openCheckoutSafely(worker: worker, session: other, expectedDate: snapshot.workDate)
                                    }
                                } else {
                                    Button("Vào ca") {
                                        quickCheckInWorker = worker
                                    }
                                    .buttonStyle(DSActionButtonStyle(variant: .compactPrimary))
                                }
                            }
                        }
                        .id("\(snapshot.workDate.isoString)|notStarted|\(shift.rawValue)|\(worker.id.uuidString)")
                    }
                }
            }
            .padding(.top, DSSpacing.xs)
        }
    }

    // MARK: - Helpers

    private func priority(for status: WorkerShiftStatus) -> Int {
        switch status {
        case .incomplete: return 0
        case .active: return 1
        case .completed: return 2
        case .notStarted: return 3
        }
    }

    private func equipmentLabel(for sessions: [AttendanceSession]) -> String? {
        var codes: [String] = []
        for s in sessions {
            if let code = store.equipment(by: s.equipmentId)?.code, !codes.contains(code) {
                codes.append(code)
            }
        }
        return codes.isEmpty ? nil : codes.joined(separator: ", ")
    }

    private func siteLabel(for sessions: [AttendanceSession]) -> String? {
        let names = Array(Set(sessions.compactMap { store.site(by: $0.siteId)?.name })).sorted()
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }
}

// MARK: - Compact Worker Shift Card (Build 10 Sec 2 & 3)

private struct WorkerShiftCard: View {
    let worker: Worker
    let summary: WorkerShiftSummary
    let equipmentLabel: String?
    let siteLabel: String?
    let onCheckOut: (AttendanceSession) -> Void
    let onEdit: () -> Void

    var body: some View {
        DSCard(
            padding: 12,
            borderColor: summary.status == .active ? DSColor.success.opacity(0.45) : (summary.status == .incomplete ? DSColor.warning.opacity(0.5) : DSColor.border)
        ) {
            HStack(alignment: .center, spacing: DSSpacing.sm) {
                VStack(alignment: .leading, spacing: 6) {
                    // Row 1: Name + Birth Year + Compact Status Pill
                    HStack(alignment: .center, spacing: 6) {
                        Text(worker.displayNameWithBirthYear)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(DSColor.inkPrimary)
                            .lineLimit(1)
                        statusPill
                    }

                    // Row 2: Equipment (Camera Icon) + Site + Nonzero Adjustments
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            if let eq = equipmentLabel {
                                DSStatusPill(text: eq, icon: "camera.fill", tone: .completed)
                            }
                            if summary.hasMissingEquipment {
                                DSStatusPill(text: "Thiếu mã máy", icon: "exclamationmark.circle.fill", tone: .warning)
                            }
                            if let site = siteLabel {
                                DSStatusPill(text: site, icon: "building.2", tone: .neutral)
                            }
                            ForEach(summary.adjustmentHighlightsVietnamese, id: \.self) { tag in
                                let isNegative = tag.hasPrefix("Muộn") || tag.hasPrefix("Về sớm") || tag.hasPrefix("Nghỉ")
                                DSStatusPill(text: tag, tone: isNegative ? .warning : .active)
                            }
                        }
                    }

                    // Row 3: Concise Time + Duration (No Redundant Status or Standard-4h Clutter)
                    if summary.status == .active, let active = summary.activeSession {
                        HStack(spacing: 8) {
                            Text("Vào: \(MinuteFormatter.formatClockVietnamese(active.startMinute ?? 0))")
                                .font(.footnote.weight(.semibold).monospacedDigit())
                                .foregroundStyle(DSColor.inkPrimary)
                            if let elapsed = summary.provisionalElapsedMinutes {
                                Text("Đang làm: \(MinuteFormatter.formatDurationCompact(elapsed))")
                                    .font(.footnote.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(DSColor.success)
                            }
                            if summary.completedMinutes > 0 {
                                Text("· Xong: \(MinuteFormatter.formatDurationShortVietnamese(summary.completedMinutes))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(DSColor.inkSecondary)
                            }
                        }
                    } else if summary.status == .incomplete {
                        Text(ShiftEngine.formatShiftSessionsDisplay(summary.sessions, operationalDate: summary.workDate))
                            .font(.footnote.weight(.medium).monospacedDigit())
                            .foregroundStyle(DSColor.warning)
                    } else {
                        HStack(spacing: 8) {
                            Text(ShiftEngine.formatShiftSessionsDisplay(summary.sessions, operationalDate: summary.workDate))
                                .font(.footnote.weight(.medium).monospacedDigit())
                                .foregroundStyle(DSColor.inkSecondary)
                                .lineLimit(1)
                            Text("·")
                                .foregroundStyle(DSColor.inkMuted)
                            Text(MinuteFormatter.formatDurationShortVietnamese(summary.completedMinutes))
                                .font(.subheadline.bold().monospacedDigit())
                                .foregroundStyle(DSColor.inkPrimary)
                            if let net = summary.formattedNetAdjustmentVietnamese {
                                Text(net)
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle((summary.netAdjustmentMinutes ?? 0) < 0 ? DSColor.warning : DSColor.success)
                            }
                        }
                    }
                }

                // Trailing Compact Accessible Icon Controls (>=44pt hit targets, 8pt gap)
                HStack(spacing: 8) {
                    if let active = summary.activeSession {
                        DSIconButton(
                            systemName: "stop.fill",
                            accessibilityLabelText: active.equipmentId != nil ? "Trả máy và ra ca cho \(worker.fullName)" : "Kết thúc phiên cho \(worker.fullName)",
                            tone: .stopDestructive
                        ) {
                            onCheckOut(active)
                        }
                    }

                    DSIconButton(
                        systemName: "pencil",
                        accessibilityLabelText: "Sửa chấm công \(worker.fullName)",
                        tone: .editSubtle
                    ) {
                        onEdit()
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onEdit)
    }

    @ViewBuilder
    private var statusPill: some View {
        switch summary.status {
        case .active:
            // Avoid repeating "Đang làm" when elapsed "Đang làm: 1h08" is already shown below
            if summary.provisionalElapsedMinutes != nil {
                Circle()
                    .fill(DSColor.success)
                    .frame(width: 8, height: 8)
                    .accessibilityLabel("Đang làm")
            } else {
                DSStatusPill(text: "Đang làm", icon: "circle.fill", tone: .active)
            }
        case .completed:
            DSStatusPill(text: "Đã ra ca", icon: "checkmark", tone: .completed)
        case .incomplete:
            DSStatusPill(text: "Chưa chốt giờ", icon: "exclamationmark.triangle.fill", tone: .warning)
        case .notStarted:
            DSStatusPill(text: "Chưa vào ca", tone: .neutral)
        }
    }
}

// MARK: - Unified All-Day Worker Card (Build 10 Sec 5: Consistent One-Card-Per-Worker Summary)

private struct AllDayWorkerCard: View {
    let worker: Worker
    let summary: DailyAttendanceSummary
    let schedules: [ShiftScheduleConfig]
    let equipmentLookup: (UUID?) -> String?
    let siteLabel: String?
    let onCheckOut: (AttendanceSession) -> Void
    let onEdit: () -> Void

    private struct ShiftLine: Identifiable {
        let id: String
        let shift: WorkShift?
        let label: String
        let intervalText: String
        let equipmentText: String?
    }

    private var shiftLines: [ShiftLine] {
        var lines: [ShiftLine] = []
        for sh in WorkShift.allCases {
            let matching = summary.sessions.filter { ShiftEngine.resolvedShift(for: $0, schedules: schedules) == sh }
            if !matching.isEmpty {
                let text = formatSessionsCompact(matching)
                let eqCodes = uniqueEquipment(in: matching)
                lines.append(ShiftLine(id: sh.rawValue, shift: sh, label: sh.shortNameVietnamese, intervalText: text, equipmentText: eqCodes))
            }
        }
        let unclassified = summary.sessions.filter { ShiftEngine.resolvedShift(for: $0, schedules: schedules) == nil }
        if !unclassified.isEmpty {
            lines.append(ShiftLine(id: "other", shift: nil, label: "Khác", intervalText: formatSessionsCompact(unclassified), equipmentText: uniqueEquipment(in: unclassified)))
        }
        return lines
    }

    private func formatSessionsCompact(_ sessions: [AttendanceSession]) -> String {
        sessions.map { s in
            switch s.state {
            case .completed:
                if let st = s.startMinute, let en = s.endMinute {
                    return "\(MinuteFormatter.formatClockVietnamese(st))–\(MinuteFormatter.formatClockVietnamese(en))"
                }
                return s.formattedRangeVietnamese
            case .active:
                return "Vào: \(MinuteFormatter.formatClockVietnamese(s.startMinute ?? 0))"
            case .incomplete:
                if let st = s.startMinute, s.endMinute == nil {
                    return "\(MinuteFormatter.formatClockVietnamese(st))–?"
                }
                return s.formattedRangeVietnamese
            }
        }.joined(separator: ", ")
    }

    private func uniqueEquipment(in sessions: [AttendanceSession]) -> String? {
        var codes: [String] = []
        for s in sessions {
            if let code = equipmentLookup(s.equipmentId), !codes.contains(code) {
                codes.append(code)
            }
        }
        return codes.isEmpty ? nil : codes.joined(separator: ", ")
    }

    private var hasMissingEquipment: Bool {
        summary.sessions.contains { $0.equipmentId == nil }
    }

    var body: some View {
        DSCard(
            padding: 12,
            borderColor: summary.hasActiveSession ? DSColor.success.opacity(0.45) : (summary.hasIncompleteSession ? DSColor.warning.opacity(0.5) : DSColor.border)
        ) {
            VStack(alignment: .leading, spacing: 8) {
                // Header: Name · Year — Unified All-Day Status Pill + Compact Actions
                HStack(alignment: .center, spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(worker.displayNameWithBirthYear)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(DSColor.inkPrimary)
                                .lineLimit(1)
                            if worker.isDeleted {
                                DSStatusPill(text: "Đã xóa", tone: .neutral)
                            }
                        }
                        if let site = siteLabel {
                            Text(site)
                                .font(.caption2)
                                .foregroundStyle(DSColor.inkMuted)
                        }
                    }

                    Spacer(minLength: 4)

                    statusPill

                    if let active = summary.sessions.first(where: { $0.state == .active }) {
                        DSIconButton(
                            systemName: "stop.fill",
                            accessibilityLabelText: "Ra ca cho \(worker.fullName)",
                            tone: .stopDestructive
                        ) {
                            onCheckOut(active)
                        }
                    }

                    DSIconButton(
                        systemName: "pencil",
                        accessibilityLabelText: "Sửa chấm công \(worker.fullName)",
                        tone: .editSubtle
                    ) {
                        onEdit()
                    }
                }

                // Shift-grouped attendance & equipment rows
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(shiftLines) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(line.label)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(line.shift == nil ? DSColor.warning : (line.shift == .evening ? DSColor.evening : DSColor.primaryText))
                                .frame(width: 40, alignment: .leading)

                            Text(line.intervalText)
                                .font(.footnote.weight(.medium).monospacedDigit())
                                .foregroundStyle(DSColor.inkPrimary)

                            if let eq = line.equipmentText {
                                Text("·")
                                    .foregroundStyle(DSColor.inkMuted)
                                HStack(spacing: 3) {
                                    Image(systemName: "camera.fill")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text(eq)
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                }
                                .foregroundStyle(DSColor.primaryText)
                            }
                        }
                    }
                }

                // Footer: Total Duration + Exact Daily Wage + Secondary Missing-Equipment Tag
                HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
                    Text("Tổng: \(MinuteFormatter.formatDurationShortVietnamese(summary.totalCompletedMinutes))")
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(DSColor.inkSecondary)

                    if hasMissingEquipment {
                        DSStatusPill(text: "Thiếu mã máy", icon: "exclamationmark.circle.fill", tone: .warning)
                    }

                    Spacer()

                    Text(CurrencyFormatter.formatVND(summary.dailyWageVND))
                        .font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(DSColor.primaryText)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onEdit)
    }

    @ViewBuilder
    private var statusPill: some View {
        switch summary.status {
        case .active:
            DSStatusPill(text: "Đang làm", icon: "circle.fill", tone: .active)
        case .completed:
            DSStatusPill(text: "Hoàn tất", icon: "checkmark", tone: .completed)
        case .incomplete:
            DSStatusPill(text: "Chưa chốt giờ", icon: "exclamationmark.triangle.fill", tone: .warning)
        case .empty:
            DSStatusPill(text: "Trống", tone: .neutral)
        }
    }
}
