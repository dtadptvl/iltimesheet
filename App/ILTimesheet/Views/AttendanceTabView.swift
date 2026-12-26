import SwiftUI
import ILTimesheetCore

private struct AttendanceEditTarget: Identifiable {
    let worker: Worker
    let workDate: WorkDate
    var id: String { "\(workDate.isoString)|\(worker.id.uuidString)" }
}

private struct DailyWorkerRowItem: Identifiable {
    let id: String
    let workDate: WorkDate
    let worker: Worker
    let summary: DailyAttendanceSummary
}

private struct DailyAttendanceSnapshot {
    let workDate: WorkDate
    let filter: AttendanceTabView.DailyStatusFilter
    let selectedSiteId: UUID?
    let searchText: String
    let stalePreviousDaySessions: [AttendanceSession]
    let rows: [DailyWorkerRowItem]
    let totalParticipatingCount: Int
    let activeCount: Int
    let completedCount: Int
    let incompleteCount: Int
    let totalCompletedMinutes: Int
    let totalWageVND: Int
    let activeCountForCheckoutButton: Int

    /// Deterministic container identity scoped to date, filter, and Site so date switches never retain stale cards or closures.
    var listIdentity: String {
        "\(workDate.isoString)|\(filter.rawValue)|\(selectedSiteId?.uuidString ?? "all")"
    }

    var availableFilterOptions: [AttendanceTabView.DailyStatusFilter] {
        incompleteCount > 0
            ? [.all, .active, .completed, .incomplete]
            : [.all, .active, .completed]
    }

    func badgeCount(for option: AttendanceTabView.DailyStatusFilter) -> Int? {
        switch option {
        case .all: return totalParticipatingCount
        case .active: return activeCount
        case .completed: return completedCount
        case .incomplete: return incompleteCount > 0 ? incompleteCount : nil
        }
    }
}

struct AttendanceTabView: View {
    @EnvironmentObject private var store: AppStore
    let onOpenSettings: () -> Void

    @State private var searchText = ""
    @State private var statusFilter: DailyStatusFilter = .all
    @State private var showDatePickerSheet = false
    @State private var showCheckInSheet = false
    @State private var showBulkCheckIn = false
    @State private var showBulkCheckOut = false
    @State private var isFabMenuExpanded = false

    @State private var returningCheckInWorker: Worker? = nil
    @State private var checkoutTarget: (worker: Worker, session: AttendanceSession)? = nil
    @State private var editingTarget: AttendanceEditTarget? = nil

    enum DailyStatusFilter: String, CaseIterable, Identifiable {
        case all = "Tất cả"
        case active = "Đang làm"
        case completed = "Hoàn tất"
        case incomplete = "Chưa chốt giờ"
        var id: String { rawValue }
    }

    // MARK: - Single Coherent Per-Render Daily Snapshot (Scoped to Active Operational Site)

    private func buildSnapshot() -> DailyAttendanceSnapshot {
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

        let activeWorkerIdsOnDate = Set(siteDaySessions.filter { $0.state == .active }.map(\.workerId))
        let workersWithSessions = Set(siteDaySessions.map(\.workerId))
        let candidateWorkers = store.db.workers.filter { workersWithSessions.contains($0.id) }
        let filteredWorkers = searchText.isEmpty
            ? candidateWorkers
            : candidateWorkers.filter { VietnameseSearch.matches(query: searchText, target: $0.searchableText) }

        var allEntries: [(Worker, DailyAttendanceSummary)] = []
        for worker in filteredWorkers {
            let summary: DailyAttendanceSummary
            if let activeSiteId {
                // Uses combined full-day 8h threshold across all Sites first, then reconciles Site's share!
                summary = PayrollEngine.dailySiteSummary(
                    workerId: worker.id,
                    date: targetDate,
                    siteId: activeSiteId,
                    legacyDefaultSiteId: legacyDefaultSiteId,
                    allSessions: allDaySessions,
                    rules: store.db.payrollRules
                )
            } else {
                summary = PayrollEngine.dailySummary(
                    workerId: worker.id,
                    date: targetDate,
                    sessions: allDaySessions,
                    rules: store.db.payrollRules
                )
            }
            guard !summary.sessions.isEmpty else { continue }
            allEntries.append((worker, summary))
        }

        let activeCount = allEntries.filter { $0.1.hasActiveSession }.count
        let completedCount = allEntries.filter { $0.1.status == .completed }.count
        let incompleteCount = allEntries.filter { $0.1.hasIncompleteSession }.count
        let totalMinutes = allEntries.reduce(0) { $0 + $1.1.totalCompletedMinutes }
        let totalWage = allEntries.reduce(0) { $0 + $1.1.dailyWageVND }

        var visibleRows: [DailyWorkerRowItem] = []
        for (worker, summary) in allEntries {
            switch statusFilter {
            case .all: break
            case .active: if !summary.hasActiveSession { continue }
            case .completed: if summary.status != .completed { continue }
            case .incomplete: if !summary.hasIncompleteSession { continue }
            }
            visibleRows.append(DailyWorkerRowItem(
                id: "\(targetDate.isoString)|\(activeSiteId?.uuidString ?? "all")|\(worker.id.uuidString)",
                workDate: targetDate,
                worker: worker,
                summary: summary
            ))
        }

        // Sort strictly by Vietnamese given name -> middle name -> family name -> birth year -> ID
        visibleRows.sort { VietnameseSearch.compareWorkers($0.worker, $1.worker) }

        return DailyAttendanceSnapshot(
            workDate: targetDate,
            filter: statusFilter,
            selectedSiteId: activeSiteId,
            searchText: searchText,
            stalePreviousDaySessions: staleSessions,
            rows: visibleRows,
            totalParticipatingCount: allEntries.count,
            activeCount: activeCount,
            completedCount: completedCount,
            incompleteCount: incompleteCount,
            totalCompletedMinutes: totalMinutes,
            totalWageVND: totalWage,
            activeCountForCheckoutButton: activeWorkerIdsOnDate.count
        )
    }

    // MARK: - Atomic Date Navigation

    private func navigateToDate(_ newDate: WorkDate) {
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            store.selectedDate = newDate
            checkoutTarget = nil
            editingTarget = nil
            returningCheckInWorker = nil
            isFabMenuExpanded = false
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
        let snapshot = buildSnapshot()

        NavigationStack {
            attendanceRootContent(snapshot: snapshot)
                .navigationTitle("Chấm công")
                .navigationBarTitleDisplayMode(.large)
                .searchable(text: $searchText, prompt: "Tìm tên, năm sinh hoặc CCCD...")
                .onChange(of: store.defaultSiteId) { _, _ in
                    searchText = ""
                    statusFilter = .all
                    checkoutTarget = nil
                    editingTarget = nil
                    returningCheckInWorker = nil
                    isFabMenuExpanded = false
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        HStack(spacing: 8) {
                            Button {
                                onOpenSettings()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "building.2.fill")
                                        .font(.caption2.weight(.semibold))
                                    Text(store.activeSiteName)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(DSColor.primaryText)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(DSColor.primarySoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Site đang làm việc: \(store.activeSiteName). Chạm để đổi Site trong Cài đặt.")

                            if store.selectedDate != .today() {
                                Button("Hôm nay") {
                                    DSHaptics.selection()
                                    navigateToDate(.today())
                                }
                                .font(.subheadline.weight(.semibold))
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        SyncToolbarButton(onOpenSettings: onOpenSettings)
                    }
                }
                .sheet(isPresented: $showDatePickerSheet) {
                    datePickerSheetContent
                }
                .sheet(isPresented: $showCheckInSheet) {
                    ShiftCheckInSheet(
                        workDate: store.selectedDate,
                        preselectedWorker: nil,
                        defaultSiteId: store.resolvedDefaultSiteId
                    )
                    .environmentObject(store)
                }
                .sheet(item: $returningCheckInWorker) { worker in
                    QuickAddWorkerSessionSheet(
                        worker: worker,
                        workDate: store.selectedDate,
                        defaultSiteId: store.resolvedDefaultSiteId
                    )
                    .environmentObject(store)
                }
                .sheet(isPresented: $showBulkCheckIn) {
                    BulkShiftCheckInSheet(workDate: store.selectedDate)
                        .environmentObject(store)
                }
                .sheet(isPresented: $showBulkCheckOut) {
                    BulkShiftCheckOutSheet(workDate: store.selectedDate)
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
                        workDate: target.workDate
                    )
                    .environmentObject(store)
                }
        }
    }

    private func attendanceRootContent(snapshot: DailyAttendanceSnapshot) -> some View {
        ZStack(alignment: .bottomTrailing) {
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(spacing: DSSpacing.sm) {
                        Color.clear
                            .frame(height: 0)
                            .id("attendance-top-anchor")

                        dailyHeaderCard(snapshot: snapshot)
                        bannersStack(snapshot: snapshot)
                        filterStrip(snapshot: snapshot)
                        contentSection(snapshot: snapshot)
                            .id(snapshot.listIdentity)
                            .transaction { $0.animation = nil }
                    }
                    .padding(.horizontal, DSSpacing.lg)
                    .padding(.top, DSSpacing.sm)
                    .padding(.bottom, 168)
                }
                .background(DSColor.canvas)
                .onChange(of: snapshot.listIdentity) { _, _ in
                    scrollProxy.scrollTo("attendance-top-anchor", anchor: .top)
                }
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

    // MARK: - Daily Header Card

    private func dailyHeaderCard(snapshot: DailyAttendanceSnapshot) -> some View {
        DSCard(padding: DSSpacing.md) {
            VStack(spacing: DSSpacing.sm) {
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

                HStack(spacing: DSSpacing.xs) {
                    DSMetricTile(title: "Đi làm", value: "\(snapshot.totalParticipatingCount)", tone: .completed)
                    DSMetricTile(title: "Đang làm", value: "\(snapshot.activeCount)", tone: snapshot.activeCount > 0 ? .active : .neutral)
                    DSMetricTile(title: "Hoàn tất", value: "\(snapshot.completedCount)", tone: .neutral)
                    DSMetricTile(title: "Tổng giờ", value: MinuteFormatter.formatDurationShortVietnamese(snapshot.totalCompletedMinutes), tone: .neutral)
                }

                if snapshot.totalWageVND > 0 {
                    HStack {
                        Text("Tổng công ngày")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DSColor.inkSecondary)
                        Spacer()
                        Text(CurrencyFormatter.formatVND(snapshot.totalWageVND))
                            .font(.subheadline.bold().monospacedDigit())
                            .foregroundStyle(DSColor.primaryText)
                    }
                    .padding(.horizontal, DSSpacing.sm)
                    .padding(.vertical, 6)
                    .background(DSColor.surfaceMuted.opacity(0.65), in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
                }
            }
        }
    }

    // MARK: - Operational Banners (Non-Blocking)

    @ViewBuilder
    private func bannersStack(snapshot: DailyAttendanceSnapshot) -> some View {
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
        }

        if snapshot.incompleteCount > 0 {
            DSBanner(
                icon: "exclamationmark.triangle.fill",
                title: "Có \(snapshot.incompleteCount) nhân công chưa chốt giờ",
                message: "Chạm biểu tượng sửa trên thẻ để bổ sung giờ vào hoặc giờ ra.",
                tone: .warning
            )
        }
    }

    // MARK: - Filter Strip

    private func filterStrip(snapshot: DailyAttendanceSnapshot) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DSSpacing.sm) {
                ForEach(snapshot.availableFilterOptions) { option in
                    DSFilterChip(
                        title: option.rawValue,
                        count: snapshot.badgeCount(for: option),
                        isSelected: snapshot.filter == option
                    ) {
                        statusFilter = option
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Main Content (Strictly One Compact Card Per Participating Worker on Selected Date)

    @ViewBuilder
    private func contentSection(snapshot: DailyAttendanceSnapshot) -> some View {
        VStack(spacing: 8) {
            if snapshot.rows.isEmpty {
                DSEmptyState(
                    icon: "clock",
                    title: "Chưa có chấm công ngày \(snapshot.workDate.displayDDMMYYYY)",
                    message: "Site \(store.activeSiteName). Bấm nút + góc dưới phải để bắt đầu chấm công.",
                    actionTitle: "Vào ca"
                ) {
                    showCheckInSheet = true
                }
            } else {
                ForEach(snapshot.rows) { entry in
                    DailyWorkerCard(
                        worker: entry.worker,
                        summary: entry.summary,
                        equipmentLookup: { store.equipment(by: $0)?.code },
                        onCheckOut: { session in
                            openCheckoutSafely(worker: entry.worker, session: session, expectedDate: entry.workDate)
                        },
                        onAddReturnSession: {
                            openReturningCheckInSafely(worker: entry.worker, expectedDate: entry.workDate)
                        },
                        onEdit: {
                            openEditSafely(worker: entry.worker, expectedDate: entry.workDate)
                        }
                    )
                }
            }
        }
    }
}

// MARK: - Compact Daily Worker Card (Two-Column Layout, Status Dot, Vertical Actions, No Site Label)

private struct DailyWorkerCard: View {
    let worker: Worker
    let summary: DailyAttendanceSummary
    let equipmentLookup: (UUID?) -> String?
    let onCheckOut: (AttendanceSession) -> Void
    let onAddReturnSession: () -> Void
    let onEdit: () -> Void

    private var orderedSessions: [AttendanceSession] {
        summary.sessions.sorted { ($0.startMinute ?? Int.max) < ($1.startMinute ?? Int.max) }
    }

    private var activeSession: AttendanceSession? {
        orderedSessions.first(where: { $0.state == .active })
    }

    private var statusColor: Color {
        switch summary.status {
        case .active: return DSColor.success
        case .completed: return DSColor.primary
        case .incomplete: return DSColor.warning
        case .empty: return DSColor.inkMuted
        }
    }

    private var statusAccessibilityLabel: String {
        switch summary.status {
        case .active: return "Đang làm"
        case .completed: return "Hoàn tất"
        case .incomplete: return "Chưa chốt giờ"
        case .empty: return "Chưa có phiên"
        }
    }

    private func intervalText(for session: AttendanceSession) -> String {
        switch session.state {
        case .completed:
            if let st = session.startMinute, let en = session.endMinute {
                return "\(MinuteFormatter.formatClockVietnamese(st))–\(MinuteFormatter.formatClockVietnamese(en))"
            }
            return session.formattedRangeVietnamese
        case .active:
            return "\(MinuteFormatter.formatClockVietnamese(session.startMinute ?? 0))–Đang làm"
        case .incomplete:
            if let st = session.startMinute, session.endMinute == nil {
                return "\(MinuteFormatter.formatClockVietnamese(st))–?"
            }
            return session.formattedRangeVietnamese
        }
    }

    var body: some View {
        DSCard(
            padding: 10,
            borderColor: summary.hasActiveSession ? DSColor.success.opacity(0.4) : (summary.hasIncompleteSession ? DSColor.warning.opacity(0.45) : DSColor.border)
        ) {
            HStack(alignment: .top, spacing: 8) {
                // Left column: status dot + wrapping identity, compact sessions + camera codes, single-line totals
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 8, height: 8)
                            .accessibilityLabel(statusAccessibilityLabel)
                        Text(worker.displayNameWithBirthYear)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(DSColor.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: 2.5) {
                        ForEach(orderedSessions) { session in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(intervalText(for: session))
                                    .font(.footnote.weight(.medium).monospacedDigit())
                                    .foregroundStyle(session.state == .active ? DSColor.success : DSColor.inkPrimary)
                                    .frame(minWidth: 84, alignment: .leading)

                                if let eq = equipmentLookup(session.equipmentId) {
                                    HStack(spacing: 3) {
                                        Image(systemName: "camera.fill")
                                            .font(.system(size: 10, weight: .semibold))
                                        Text(eq)
                                            .font(.caption.weight(.semibold).monospacedDigit())
                                    }
                                    .foregroundStyle(DSColor.primaryText)
                                } else {
                                    HStack(spacing: 3) {
                                        Image(systemName: "exclamationmark.circle.fill")
                                            .font(.system(size: 10, weight: .semibold))
                                        Text("Thiếu máy")
                                            .font(.caption2.weight(.semibold))
                                    }
                                    .foregroundStyle(DSColor.warning)
                                }
                            }
                        }
                    }
                    .padding(.leading, 14)

                    HStack(spacing: 5) {
                        Text("Tổng \(MinuteFormatter.formatDurationShortVietnamese(summary.totalCompletedMinutes))")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(DSColor.inkSecondary)

                        if summary.dailyWageVND > 0 {
                            Text("·")
                                .font(.caption)
                                .foregroundStyle(DSColor.inkMuted)
                            Text(CurrencyFormatter.formatVND(summary.dailyWageVND))
                                .font(.footnote.bold().monospacedDigit())
                                .foregroundStyle(DSColor.primaryText)
                        }
                    }
                    .padding(.leading, 14)
                    .padding(.top, 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Right column: compact vertical action buttons
                VStack(spacing: 6) {
                    if let active = activeSession {
                        DSIconButton(
                            systemName: "stop.fill",
                            accessibilityLabelText: "Ra ca cho \(worker.fullName)",
                            tone: .stopDestructive
                        ) {
                            onCheckOut(active)
                        }
                    } else if !worker.isDeleted {
                        DSIconButton(
                            systemName: "plus",
                            accessibilityLabelText: "Thêm phiên mới cho \(worker.fullName)",
                            tone: .primarySoft
                        ) {
                            onAddReturnSession()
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
}
