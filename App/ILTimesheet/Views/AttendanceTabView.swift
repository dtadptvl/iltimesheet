import SwiftUI
import ILTimesheetCore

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

    @State private var quickCheckInWorker: Worker? = nil
    @State private var checkoutTarget: (worker: Worker, session: AttendanceSession)? = nil
    @State private var editingWorker: Worker? = nil

    enum ShiftStatusFilter: String, CaseIterable, Identifiable {
        case all = "Tất cả"
        case active = "Đang làm"
        case completed = "Đã ra ca"
        case notStarted = "Chưa vào ca"
        case incomplete = "Thiếu giờ"
        var id: String { rawValue }
    }

    private var activeWorkersDirectory: [Worker] {
        store.db.workers.filter { !$0.isDeleted && $0.isActive }
    }

    private var daySessions: [AttendanceSession] {
        store.db.sessions.filter { !$0.isDeleted && $0.workDate == store.selectedDate }
    }

    private var operationalShiftSessions: [AttendanceSession] {
        store.db.sessions.filter { !$0.isDeleted && $0.effectiveShiftDate == store.selectedDate }
    }

    private var activeCountsByShift: [WorkShift: Int] {
        var counts: [WorkShift: Int] = [:]
        for s in operationalShiftSessions where s.state == .active {
            if let sh = ShiftEngine.resolvedShift(for: s, schedules: store.db.shiftSchedules) {
                counts[sh, default: 0] += 1
            }
        }
        return counts
    }

    private var currentShiftForActions: WorkShift {
        scope.shiftValue ?? ShiftEngine.suggestedShift(schedules: store.db.shiftSchedules)
    }

    // MARK: - Shift-Scoped Computed Rows

    private var shiftOverview: ShiftOverviewMetrics? {
        guard let sh = scope.shiftValue else { return nil }
        return ShiftEngine.shiftOverview(
            shift: sh,
            date: store.selectedDate,
            sessions: store.db.sessions,
            schedules: store.db.shiftSchedules
        )
    }

    private var participatingShiftRows: [(worker: Worker, summary: WorkerShiftSummary)] {
        guard let sh = scope.shiftValue else { return [] }
        let filteredDirectory = VietnameseSearch.searchWorkers(query: searchText, in: activeWorkersDirectory)
        var rows: [(Worker, WorkerShiftSummary)] = []
        for worker in filteredDirectory {
            let sum = ShiftEngine.workerShiftSummary(
                workerId: worker.id,
                shift: sh,
                date: store.selectedDate,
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
            rows.append((worker, sum))
        }
        return rows.sorted { lhs, rhs in
            let lp = priority(for: lhs.1.status)
            let rp = priority(for: rhs.1.status)
            if lp != rp { return lp < rp }
            return VietnameseSearch.fold(lhs.0.fullName) < VietnameseSearch.fold(rhs.0.fullName)
        }
    }

    private var notStartedWorkersInShift: [Worker] {
        guard let sh = scope.shiftValue else { return [] }
        let participatingIds = Set(
            operationalShiftSessions
                .filter { ShiftEngine.resolvedShift(for: $0, schedules: store.db.shiftSchedules) == sh }
                .map(\.workerId)
        )
        return VietnameseSearch.searchWorkers(query: searchText, in: activeWorkersDirectory)
            .filter { !participatingIds.contains($0.id) }
    }

    // MARK: - All-Day Computed Rows

    private var allDayEntries: [(worker: Worker, summary: DailyAttendanceSummary)] {
        let workersWithSessions = Set(daySessions.map(\.workerId))
        let filteredWorkers = VietnameseSearch.searchWorkers(query: searchText, in: activeWorkersDirectory)

        var list: [(Worker, DailyAttendanceSummary)] = []
        for w in filteredWorkers where workersWithSessions.contains(w.id) {
            let summary = PayrollEngine.dailySummary(
                workerId: w.id,
                date: store.selectedDate,
                sessions: daySessions,
                rules: store.db.payrollRules
            )
            if let siteFilter = selectedSiteId, !summary.sessions.contains(where: { $0.siteId == siteFilter }) {
                continue
            }
            switch shiftFilter {
            case .all, .notStarted: break
            case .active: if !summary.hasActiveSession { continue }
            case .completed: if summary.status != .completed { continue }
            case .incomplete: if !summary.hasIncompleteSession { continue }
            }
            list.append((w, summary))
        }

        return list.sorted { lhs, rhs in
            let lp = lhs.1.hasIncompleteSession ? 0 : (lhs.1.hasActiveSession ? 1 : 2)
            let rp = rhs.1.hasIncompleteSession ? 0 : (rhs.1.hasActiveSession ? 1 : 2)
            if lp != rp { return lp < rp }
            return VietnameseSearch.fold(lhs.0.fullName) < VietnameseSearch.fold(rhs.0.fullName)
        }
    }

    private var allDayActiveCount: Int {
        allDayEntries.filter { $0.summary.hasActiveSession }.count
    }

    private var allDayCompletedCount: Int {
        allDayEntries.filter { $0.summary.status == .completed }.count
    }

    private var allDayIncompleteCount: Int {
        allDayEntries.filter { $0.summary.hasIncompleteSession }.count
    }

    private var allDayTotalMinutes: Int {
        allDayEntries.reduce(0) { $0 + $1.summary.totalCompletedMinutes }
    }

    private var availableFilterOptions: [ShiftStatusFilter] {
        scope.shiftValue != nil
            ? [.all, .active, .completed, .notStarted, .incomplete]
            : [.all, .active, .completed, .incomplete]
    }

    private var activeCountForCheckoutButton: Int {
        if scope.shiftValue != nil {
            return shiftOverview?.activeWorkerCount ?? 0
        }
        return store.db.sessions.filter { !$0.isDeleted && $0.state == .active }.count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: DSSpacing.md) {
                    workspaceHeaderCard
                    bannersStack
                    filterStrip
                    contentSection
                }
                .padding(.horizontal, DSSpacing.lg)
                .padding(.top, DSSpacing.sm)
                .padding(.bottom, DSSpacing.xl)
            }
            .background(DSColor.canvas)
            .navigationTitle("Chấm công")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $searchText, prompt: "Tìm nhân công theo tên hoặc năm sinh...")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if store.selectedDate != .today() {
                        Button("Hôm nay") {
                            DSHaptics.selection()
                            store.selectedDate = .today()
                            scope = .shift(ShiftEngine.suggestedShift(schedules: store.db.shiftSchedules))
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
                NavigationStack {
                    DatePicker(
                        "Chọn ngày",
                        selection: Binding(
                            get: { store.selectedDate.toStartOfDayDate() },
                            set: { store.selectedDate = WorkDate(date: $0) }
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
            .sheet(item: $editingWorker) { worker in
                EditDayAttendanceSheet(
                    worker: worker,
                    workDate: store.selectedDate,
                    preferredShift: scope.shiftValue
                )
                .environmentObject(store)
            }
            #if DEBUG
            .onAppear {
                let args = ProcessInfo.processInfo.arguments
                if args.contains("--demo-overnight-evening") {
                    scope = .shift(.evening)
                }
                if args.contains("--demo-open-evening-config") {
                    scope = .shift(.evening)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        showEveningConfig = true
                    }
                } else if args.contains("--demo-open-checkout") {
                    if let active = store.db.sessions.first(where: { !$0.isDeleted && $0.state == .active }),
                       let w = store.worker(by: active.workerId) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            checkoutTarget = (w, active)
                        }
                    }
                }
            }
            #endif
        }
    }

    // MARK: - Top Shift Workspace Header Card

    private var workspaceHeaderCard: some View {
        DSCard(padding: DSSpacing.md) {
            VStack(spacing: DSSpacing.md) {
                // Date Navigator
                HStack {
                    Button {
                        DSHaptics.selection()
                        store.selectedDate = store.selectedDate.addingDays(-1)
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
                        VStack(spacing: 2) {
                            HStack(spacing: 5) {
                                Text("\(store.selectedDate.weekdayVietnamese), \(store.selectedDate.displayDDMMYYYY)")
                                    .font(.headline)
                                    .foregroundStyle(DSColor.inkPrimary)
                                Image(systemName: "calendar")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DSColor.primaryText)
                            }
                            if store.selectedDate == .today() {
                                Text("Hôm nay")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DSColor.primaryText)
                            }
                        }
                        .frame(minHeight: 40)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        DSHaptics.selection()
                        store.selectedDate = store.selectedDate.addingDays(1)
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
                DSShiftSelectorBar(selection: $scope, activeCounts: activeCountsByShift)

                // Active Shift Hours Context Row
                if let sh = scope.shiftValue {
                    let win = store.shiftWindow(for: sh, on: store.selectedDate)
                    HStack(spacing: DSSpacing.sm) {
                        Image(systemName: sh.symbolName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(sh == .evening ? DSColor.evening : DSColor.primaryText)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(sh.displayNameVietnamese) · \(win.crossesMidnight ? win.formattedRangeVietnamese : win.formattedRangeClock)")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(DSColor.inkPrimary)
                            Text("Chuẩn 4 giờ · tính lương theo tổng giờ thực tế cả ngày")
                                .font(.caption2)
                                .foregroundStyle(DSColor.inkMuted)
                        }
                        Spacer()
                        if sh == .evening {
                            Button("Đổi giờ") {
                                showEveningConfig = true
                            }
                            .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                        }
                    }
                    .padding(.horizontal, DSSpacing.sm)
                    .padding(.vertical, 8)
                    .background(DSColor.surfaceMuted.opacity(0.65), in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
                } else {
                    HStack(spacing: DSSpacing.sm) {
                        Image(systemName: "calendar.day.timeline.left")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DSColor.primaryText)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Toàn bộ các ca ngày \(store.selectedDate.displayDDMMYYYY)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DSColor.inkPrimary)
                            Text("Tổng lương ngày: \(CurrencyFormatter.formatVND(allDayEntries.reduce(0) { $0 + $1.summary.dailyWageVND }))")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(DSColor.primaryText)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, DSSpacing.sm)
                    .padding(.vertical, 8)
                    .background(DSColor.surfaceMuted.opacity(0.65), in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
                }

                // Compact Operational Metrics
                if let ov = shiftOverview {
                    HStack(spacing: DSSpacing.sm) {
                        DSMetricTile(title: "Tham gia", value: "\(ov.participatingWorkerCount)", tone: .completed)
                        DSMetricTile(title: "Đang làm", value: "\(ov.activeWorkerCount)", tone: ov.activeWorkerCount > 0 ? .active : .neutral)
                        DSMetricTile(title: "Đã ra ca", value: "\(ov.completedWorkerCount)", tone: .neutral)
                        DSMetricTile(title: "Giờ xong", value: MinuteFormatter.formatDurationCompact(ov.totalCompletedMinutes), tone: .neutral)
                    }
                } else {
                    HStack(spacing: DSSpacing.sm) {
                        DSMetricTile(title: "Đi làm", value: "\(allDayEntries.count)", tone: .completed)
                        DSMetricTile(title: "Đang làm", value: "\(allDayActiveCount)", tone: allDayActiveCount > 0 ? .active : .neutral)
                        DSMetricTile(title: "Hoàn tất", value: "\(allDayCompletedCount)", tone: .neutral)
                        DSMetricTile(title: "Tổng giờ", value: MinuteFormatter.formatDurationCompact(allDayTotalMinutes), tone: .neutral)
                    }
                }

                // Primary Action Row
                VStack(spacing: DSSpacing.sm) {
                    Button {
                        showCheckInSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus.circle.fill")
                            Text(scope.shiftValue.map { "Vào \($0.displayNameVietnamese)" } ?? "Vào ca mới")
                        }
                    }
                    .buttonStyle(DSActionButtonStyle(variant: .primary))

                    HStack(spacing: DSSpacing.sm) {
                        Button {
                            showBulkCheckIn = true
                        } label: {
                            Label("Vào hàng loạt", systemImage: "person.2.badge.plus")
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .buttonStyle(DSActionButtonStyle(variant: .secondary))

                        Button {
                            showBulkCheckOut = true
                        } label: {
                            Label("Ra hàng loạt (\(activeCountForCheckoutButton))", systemImage: "checkmark.circle")
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .buttonStyle(DSActionButtonStyle(variant: .subtle))
                        .disabled(activeCountForCheckoutButton == 0)
                    }
                }
            }
        }
    }

    // MARK: - Operational Banners

    @ViewBuilder
    private var bannersStack: some View {
        if !store.isOnline {
            DSBanner(
                icon: "wifi.slash",
                title: "Đang hoạt động ngoại tuyến",
                message: "Chấm công vẫn lưu an toàn trên iPhone và sẽ tự động đồng bộ khi có mạng.",
                tone: .neutral
            )
        }

        if let ov = shiftOverview, ov.unclassifiedSessionCount > 0 {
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

        let incompleteAlertCount = shiftOverview?.incompleteWorkerCount ?? allDayIncompleteCount
        if incompleteAlertCount > 0 {
            DSBanner(
                icon: "exclamationmark.triangle.fill",
                title: "Có \(incompleteAlertCount) nhân công thiếu mốc giờ",
                message: "Chạm vào thẻ nhân công để bổ sung giờ vào hoặc giờ ra.",
                tone: .warning
            )
        }
    }

    // MARK: - Filter Strip

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DSSpacing.sm) {
                ForEach(availableFilterOptions) { option in
                    DSFilterChip(
                        title: option.rawValue,
                        count: badgeCount(for: option),
                        isSelected: shiftFilter == option
                    ) {
                        shiftFilter = option
                    }
                }

                if !store.db.sites.filter({ !$0.isDeleted && $0.isActive }).isEmpty {
                    Menu {
                        Button("Tất cả công trình") { selectedSiteId = nil }
                        ForEach(store.db.sites.filter { !$0.isDeleted && $0.isActive }) { site in
                            Button(site.name) { selectedSiteId = site.id }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "building.2")
                                .font(.caption.weight(.semibold))
                            Text(store.site(by: selectedSiteId)?.name ?? "Công trình")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(selectedSiteId != nil ? DSColor.primaryText : DSColor.inkPrimary)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 38)
                        .background(selectedSiteId != nil ? DSColor.primarySoft : DSColor.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(DSColor.border, lineWidth: 1))
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Main Content (Shift Mode vs All-Day Mode)

    @ViewBuilder
    private var contentSection: some View {
        if let sh = scope.shiftValue {
            if shiftFilter == .notStarted {
                notStartedSection(for: sh, alwaysExpanded: true)
            } else {
                if participatingShiftRows.isEmpty {
                    DSEmptyState(
                        icon: sh.symbolName,
                        title: "Chưa có nhân công trong \(sh.displayNameVietnamese)",
                        message: "Bấm \"Vào \(sh.displayNameVietnamese)\" để giao mã máy bắt đầu ca, hoặc chọn nhanh nhân công chưa vào ca bên dưới.",
                        actionTitle: "Vào \(sh.displayNameVietnamese)"
                    ) {
                        showCheckInSheet = true
                    }
                } else {
                    DSSectionHeader(
                        title: "Danh sách \(sh.displayNameVietnamese)",
                        trailingText: "\(participatingShiftRows.count) người"
                    )

                    ForEach(participatingShiftRows, id: \.worker.id) { item in
                        WorkerShiftCard(
                            worker: item.worker,
                            summary: item.summary,
                            equipmentLabel: equipmentLabel(for: item.summary.sessions),
                            siteLabel: siteLabel(for: item.summary.sessions),
                            onCheckOut: { session in
                                checkoutTarget = (item.worker, session)
                            },
                            onResumeShift: {
                                quickCheckInWorker = item.worker
                            },
                            onEdit: {
                                editingWorker = item.worker
                            }
                        )
                    }
                }

                if shiftFilter == .all && !notStartedWorkersInShift.isEmpty {
                    notStartedSection(for: sh, alwaysExpanded: !searchText.isEmpty)
                }
            }
        } else {
            // All-day mode
            if allDayEntries.isEmpty {
                DSEmptyState(
                    icon: "clock.badge.questionmark",
                    title: "Chưa có chấm công ngày \(store.selectedDate.displayDDMMYYYY)",
                    message: "Bấm \"Vào ca mới\" để bắt đầu chấm công theo ca cho ngày này.",
                    actionTitle: "Vào ca mới"
                ) {
                    showCheckInSheet = true
                }
            } else {
                DSSectionHeader(
                    title: "Tổng hợp cả ngày",
                    trailingText: "\(allDayEntries.count) nhân công"
                )

                ForEach(allDayEntries, id: \.worker.id) { entry in
                    AllDayWorkerCard(
                        worker: entry.worker,
                        summary: entry.summary,
                        schedules: store.db.shiftSchedules,
                        equipmentLabel: equipmentLabel(for: entry.summary.sessions),
                        hasMissingEquipment: entry.summary.sessions.contains { $0.equipmentId == nil },
                        siteLabel: siteLabel(for: entry.summary.sessions),
                        onCheckOut: { session in
                            checkoutTarget = (entry.worker, session)
                        },
                        onCheckIn: {
                            quickCheckInWorker = entry.worker
                        },
                        onEdit: {
                            editingWorker = entry.worker
                        }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func notStartedSection(for shift: WorkShift, alwaysExpanded: Bool) -> some View {
        let list = notStartedWorkersInShift
        if !list.isEmpty {
            VStack(spacing: DSSpacing.sm) {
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
                    ForEach(list) { worker in
                        let activeElsewhere = store.db.sessions.first(where: { !$0.isDeleted && $0.workerId == worker.id && $0.state == .active })
                        DSCard(padding: DSSpacing.md) {
                            HStack(spacing: DSSpacing.md) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(worker.displayNameWithBirthYear)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DSColor.inkPrimary)
                                    if let other = activeElsewhere {
                                        let otherShift = ShiftEngine.resolvedShift(for: other, schedules: store.db.shiftSchedules)?.displayNameVietnamese ?? "ca khác"
                                        Text("Đang làm ở \(otherShift) (từ \(MinuteFormatter.formatClockColon(other.startMinute ?? 0)))")
                                            .font(.caption)
                                            .foregroundStyle(DSColor.success)
                                    } else {
                                        Text("Chưa vào \(shift.displayNameVietnamese)")
                                            .font(.caption)
                                            .foregroundStyle(DSColor.inkMuted)
                                    }
                                }
                                Spacer()
                                if let other = activeElsewhere {
                                    Button("Ra ca") {
                                        checkoutTarget = (worker, other)
                                    }
                                    .buttonStyle(DSActionButtonStyle(variant: .compactDestructive))
                                } else {
                                    Button("Vào ca") {
                                        quickCheckInWorker = worker
                                    }
                                    .buttonStyle(DSActionButtonStyle(variant: .compactPrimary))
                                }
                            }
                        }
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

    private func badgeCount(for filter: ShiftStatusFilter) -> Int? {
        if let ov = shiftOverview {
            switch filter {
            case .all: return ov.participatingWorkerCount
            case .active: return ov.activeWorkerCount
            case .completed: return ov.completedWorkerCount
            case .notStarted: return notStartedWorkersInShift.count
            case .incomplete: return ov.incompleteWorkerCount > 0 ? ov.incompleteWorkerCount : nil
            }
        } else {
            switch filter {
            case .all: return allDayEntries.count
            case .active: return allDayActiveCount
            case .completed: return allDayCompletedCount
            case .incomplete: return allDayIncompleteCount > 0 ? allDayIncompleteCount : nil
            case .notStarted: return nil
            }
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

// MARK: - Worker Shift Card (Strict 6-Point Operational Hierarchy)

private struct WorkerShiftCard: View {
    let worker: Worker
    let summary: WorkerShiftSummary
    let equipmentLabel: String?
    let siteLabel: String?
    let onCheckOut: (AttendanceSession) -> Void
    let onResumeShift: () -> Void
    let onEdit: () -> Void

    var body: some View {
        DSCard(
            padding: DSSpacing.md,
            borderColor: summary.status == .active ? DSColor.success.opacity(0.45) : (summary.status == .incomplete ? DSColor.warning.opacity(0.5) : DSColor.border)
        ) {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                // 1. Worker Name + Birth Year & 2. Current Status
                HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
                    Text(worker.displayNameWithBirthYear)
                        .font(.headline)
                        .foregroundStyle(DSColor.inkPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    statusPill
                }

                // 3. Equipment Code & Site + Adjustment Tags
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if let eq = equipmentLabel {
                            DSStatusPill(text: eq, icon: "wrench.and.screwdriver.fill", tone: .completed)
                        }
                        if summary.hasMissingEquipment {
                            DSStatusPill(text: "Thiếu mã máy", icon: "exclamationmark.circle.fill", tone: .warning)
                        }
                        ForEach(summary.adjustmentHighlightsVietnamese, id: \.self) { tag in
                            let isNegative = tag.hasPrefix("Muộn") || tag.hasPrefix("Về sớm") || tag.hasPrefix("Nghỉ")
                            DSStatusPill(text: tag, tone: isNegative ? .warning : .active)
                        }
                        if let site = siteLabel {
                            DSStatusPill(text: site, icon: "building.2", tone: .neutral)
                        }
                    }
                }

                // 4. Actual Check-In / Check-Out Times
                Text(ShiftEngine.formatShiftSessionsDisplay(summary.sessions, operationalDate: summary.workDate))
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .foregroundStyle(summary.status == .incomplete ? DSColor.warning : DSColor.inkPrimary)

                // 5. Completed Duration / Provisional Elapsed / Adjustment & 6. Contextual Action
                HStack(alignment: .center, spacing: DSSpacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        if summary.status == .active {
                            if summary.completedMinutes > 0 {
                                Text("Đã xong: \(MinuteFormatter.formatDurationCompact(summary.completedMinutes))")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(DSColor.inkPrimary)
                            }
                            if let elapsed = summary.provisionalElapsedMinutes {
                                Text("Phiên đang chạy: ~\(MinuteFormatter.formatDurationCompact(elapsed)) (chưa chốt)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(DSColor.success)
                            } else {
                                Text("Đang trong ca (chưa chốt giờ)")
                                    .font(.caption)
                                    .foregroundStyle(DSColor.success)
                            }
                        } else {
                            HStack(spacing: 6) {
                                Text(MinuteFormatter.formatDurationCompact(summary.completedMinutes))
                                    .font(.subheadline.bold().monospacedDigit())
                                    .foregroundStyle(DSColor.inkPrimary)
                                if let net = summary.formattedNetAdjustmentVietnamese {
                                    Text("(\(net))")
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle((summary.netAdjustmentMinutes ?? 0) < 0 ? DSColor.warning : ((summary.netAdjustmentMinutes ?? 0) > 0 ? DSColor.success : DSColor.inkMuted))
                                }
                            }
                            Text("Chuẩn ca: 4h00")
                                .font(.caption2)
                                .foregroundStyle(DSColor.inkMuted)
                        }
                    }

                    Spacer(minLength: 4)

                    if let active = summary.activeSession {
                        Button {
                            onCheckOut(active)
                        } label: {
                            Label(active.equipmentId != nil ? "Trả máy & ra ca" : "Kết thúc phiên", systemImage: "stop.circle.fill")
                        }
                        .buttonStyle(DSActionButtonStyle(variant: .compactDestructive))
                    } else if summary.workDate == .today() {
                        Button("Vào lại ca") {
                            onResumeShift()
                        }
                        .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                    }

                    Button("Sửa", action: onEdit)
                        .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onEdit)
    }

    @ViewBuilder
    private var statusPill: some View {
        switch summary.status {
        case .active: DSStatusPill(text: "Đang làm", icon: "circle.fill", tone: .active)
        case .completed: DSStatusPill(text: "Đã ra ca", icon: "checkmark", tone: .completed)
        case .incomplete: DSStatusPill(text: "Thiếu giờ", icon: "exclamationmark.triangle.fill", tone: .warning)
        case .notStarted: DSStatusPill(text: "Chưa vào ca", tone: .neutral)
        }
    }
}

// MARK: - All-Day Worker Card (Full Multi-Shift Day Summary + Exact Daily Wage)

private struct AllDayWorkerCard: View {
    let worker: Worker
    let summary: DailyAttendanceSummary
    let schedules: [ShiftScheduleConfig]
    let equipmentLabel: String?
    let hasMissingEquipment: Bool
    let siteLabel: String?
    let onCheckOut: (AttendanceSession) -> Void
    let onCheckIn: () -> Void
    let onEdit: () -> Void

    private var shiftSummaries: [(label: String, shift: WorkShift?, sessions: [AttendanceSession])] {
        var groups: [(String, WorkShift?, [AttendanceSession])] = []
        for sh in WorkShift.allCases {
            let matching = summary.sessions.filter { ShiftEngine.resolvedShift(for: $0, schedules: schedules) == sh }
            if !matching.isEmpty {
                groups.append((sh.shortNameVietnamese, sh, matching))
            }
        }
        let unclassified = summary.sessions.filter { ShiftEngine.resolvedShift(for: $0, schedules: schedules) == nil }
        if !unclassified.isEmpty {
            groups.append(("Chưa phân ca", nil, unclassified))
        }
        return groups
    }

    var body: some View {
        DSCard(
            padding: DSSpacing.md,
            borderColor: summary.hasActiveSession ? DSColor.success.opacity(0.45) : (summary.hasIncompleteSession ? DSColor.warning.opacity(0.5) : DSColor.border)
        ) {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                HStack(alignment: .firstTextBaseline) {
                    Text(worker.displayNameWithBirthYear)
                        .font(.headline)
                        .foregroundStyle(DSColor.inkPrimary)
                    Spacer()
                    statusPill
                }

                HStack(spacing: 6) {
                    if let eq = equipmentLabel {
                        DSStatusPill(text: eq, icon: "wrench.and.screwdriver.fill", tone: .completed)
                    }
                    if hasMissingEquipment {
                        DSStatusPill(text: "Thiếu mã máy", icon: "exclamationmark.circle.fill", tone: .warning)
                    }
                    if let site = siteLabel {
                        DSStatusPill(text: site, icon: "building.2", tone: .neutral)
                    }
                }

                // Shift-grouped lines
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(shiftSummaries, id: \.label) { group in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(group.label)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(group.shift == nil ? DSColor.warning : (group.shift == .evening ? DSColor.evening : DSColor.primaryText))
                                .frame(minWidth: 46, alignment: .leading)
                            Text(SessionTextParser.formatSessions(group.sessions))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(DSColor.inkPrimary)
                        }
                    }
                }

                HStack(alignment: .center, spacing: DSSpacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tổng: \(MinuteFormatter.formatDurationCompact(summary.totalCompletedMinutes))")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(DSColor.inkSecondary)
                        Text(CurrencyFormatter.formatVND(summary.dailyWageVND))
                            .font(.subheadline.bold().monospacedDigit())
                            .foregroundStyle(DSColor.primaryText)
                    }
                    Spacer()
                    if let active = summary.sessions.first(where: { $0.state == .active }) {
                        Button(active.equipmentId != nil ? "Trả máy & ra" : "Kết thúc") {
                            onCheckOut(active)
                        }
                        .buttonStyle(DSActionButtonStyle(variant: .compactDestructive))
                    } else if summary.workDate == .today() {
                        Button("Vào ca") {
                            onCheckIn()
                        }
                        .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                    }
                    Button("Sửa", action: onEdit)
                        .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onEdit)
    }

    @ViewBuilder
    private var statusPill: some View {
        switch summary.status {
        case .active: DSStatusPill(text: "Đang làm", icon: "circle.fill", tone: .active)
        case .completed: DSStatusPill(text: "Hoàn tất", icon: "checkmark", tone: .completed)
        case .incomplete: DSStatusPill(text: "Thiếu giờ", icon: "exclamationmark.triangle.fill", tone: .warning)
        case .empty: DSStatusPill(text: "Trống", tone: .neutral)
        }
    }
}
