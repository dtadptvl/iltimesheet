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
    let siteLabel: String?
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
    @State private var selectedSiteId: UUID? = nil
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

    // MARK: - Single Coherent Per-Render Daily Snapshot

    private func buildSnapshot() -> DailyAttendanceSnapshot {
        let targetDate = store.selectedDate
        let daySessions = store.db.sessions.filter { !$0.isDeleted && $0.workDate == targetDate }
        let staleSessions = ShiftEngine.staleActiveSessions(in: store.db)

        let activeWorkerIdsOnDate = Set(daySessions.filter { $0.state == .active }.map(\.workerId))
        let workersWithSessions = Set(daySessions.map(\.workerId))
        let candidateWorkers = store.db.workers.filter { workersWithSessions.contains($0.id) }
        let filteredWorkers = searchText.isEmpty
            ? candidateWorkers
            : candidateWorkers.filter { VietnameseSearch.matches(query: searchText, target: "\($0.fullName) \($0.birthYear ?? 0)") }

        var allEntries: [(Worker, DailyAttendanceSummary)] = []
        for worker in filteredWorkers {
            let summary = PayrollEngine.dailySummary(
                workerId: worker.id,
                date: targetDate,
                sessions: daySessions,
                rules: store.db.payrollRules
            )
            if let siteFilter = selectedSiteId, !summary.sessions.contains(where: { $0.siteId == siteFilter }) {
                continue
            }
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
                id: "\(targetDate.isoString)|\(worker.id.uuidString)",
                workDate: targetDate,
                worker: worker,
                summary: summary,
                siteLabel: siteLabel(for: summary.sessions)
            ))
        }

        // Sort strictly by Vietnamese given name -> middle name -> family name -> birth year -> ID
        visibleRows.sort { VietnameseSearch.compareWorkers($0.worker, $1.worker) }

        return DailyAttendanceSnapshot(
            workDate: targetDate,
            filter: statusFilter,
            selectedSiteId: selectedSiteId,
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
                .sheet(isPresented: $showDatePickerSheet) {
                    datePickerSheetContent
                }
                .sheet(isPresented: $showCheckInSheet) {
                    ShiftCheckInSheet(
                        workDate: store.selectedDate,
                        preselectedWorker: nil,
                        defaultSiteId: selectedSiteId
                    )
                    .environmentObject(store)
                }
                .sheet(item: $returningCheckInWorker) { worker in
                    QuickAddWorkerSessionSheet(
                        worker: worker,
                        workDate: store.selectedDate,
                        defaultSiteId: selectedSiteId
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
                    .padding(.bottom, 152)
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

                let activeSites = store.db.sites.filter { !$0.isDeleted && $0.isActive }
                if !activeSites.isEmpty {
                    Menu {
                        Button("Tất cả Site") { selectedSiteId = nil }
                        ForEach(activeSites) { site in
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

    // MARK: - Main Content (Strictly One Card Per Participating Worker on Selected Date)

    @ViewBuilder
    private func contentSection(snapshot: DailyAttendanceSnapshot) -> some View {
        VStack(spacing: DSSpacing.sm) {
            if snapshot.rows.isEmpty {
                DSEmptyState(
                    icon: "clock",
                    title: "Chưa có chấm công ngày \(snapshot.workDate.displayDDMMYYYY)",
                    message: "Bấm nút + góc dưới phải để bắt đầu chấm công.",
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
                        siteLabel: entry.siteLabel,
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

    private func siteLabel(for sessions: [AttendanceSession]) -> String? {
        let names = Array(Set(sessions.compactMap { store.site(by: $0.siteId)?.name })).sorted()
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }
}

// MARK: - Clean Daily Worker Card (One Card Per Participating Worker)

private struct DailyWorkerCard: View {
    let worker: Worker
    let summary: DailyAttendanceSummary
    let equipmentLookup: (UUID?) -> String?
    let siteLabel: String?
    let onCheckOut: (AttendanceSession) -> Void
    let onAddReturnSession: () -> Void
    let onEdit: () -> Void

    private var orderedSessions: [AttendanceSession] {
        summary.sessions.sorted { ($0.startMinute ?? Int.max) < ($1.startMinute ?? Int.max) }
    }

    private var activeSession: AttendanceSession? {
        orderedSessions.first(where: { $0.state == .active })
    }

    private var hasMissingEquipment: Bool {
        orderedSessions.contains { $0.equipmentId == nil }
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
            padding: 12,
            borderColor: summary.hasActiveSession ? DSColor.success.opacity(0.45) : (summary.hasIncompleteSession ? DSColor.warning.opacity(0.5) : DSColor.border)
        ) {
            VStack(alignment: .leading, spacing: 7) {
                // Row 1: Dedicated full-width worker name + birth year (NEVER truncated to fit badges or buttons)
                Text(worker.displayNameWithBirthYear)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(DSColor.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                // Row 2: Status pill + Site + secondary warnings below identity
                HStack(spacing: 6) {
                    statusPill
                    if worker.isDeleted {
                        DSStatusPill(text: "Đã xóa", tone: .neutral)
                    }
                    if hasMissingEquipment {
                        DSStatusPill(text: "Thiếu mã máy", icon: "exclamationmark.circle.fill", tone: .warning)
                    }
                    if let site = siteLabel {
                        Text(site)
                            .font(.caption)
                            .foregroundStyle(DSColor.inkMuted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                // Row 3: Chronological session lines with per-session equipment code
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(orderedSessions) { session in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(intervalText(for: session))
                                .font(.footnote.weight(.medium).monospacedDigit())
                                .foregroundStyle(session.state == .active ? DSColor.success : DSColor.inkPrimary)

                            if let eq = equipmentLookup(session.equipmentId) {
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

                // Row 4: Daily totals + compact action buttons (Stop / Plus / Pencil)
                HStack(alignment: .center, spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tổng: \(MinuteFormatter.formatDurationShortVietnamese(summary.totalCompletedMinutes))")
                            .font(.footnote.weight(.semibold).monospacedDigit())
                            .foregroundStyle(DSColor.inkSecondary)

                        if summary.dailyWageVND > 0 {
                            Text(CurrencyFormatter.formatVND(summary.dailyWageVND))
                                .font(.subheadline.bold().monospacedDigit())
                                .foregroundStyle(DSColor.primaryText)
                        }
                    }

                    Spacer(minLength: 6)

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
            EmptyView()
        }
    }
}
