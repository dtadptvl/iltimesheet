import SwiftUI
import ILTimesheetCore

struct AttendanceTabView: View {
    @EnvironmentObject private var store: AppStore
    let onOpenSettings: () -> Void

    @State private var searchText: String = ""
    @State private var selectedSiteId: UUID? = nil
    @State private var statusFilter: AttendanceStatusFilter = .all
    @State private var showAddSheet = false
    @State private var showBulkCheckIn = false
    @State private var showBulkCheckOut = false
    @State private var editingWorker: Worker? = nil
    @State private var quickStartWorker: Worker? = nil
    @State private var endSessionTarget: AttendanceSession? = nil
    @State private var customCheckoutTarget: AttendanceSession? = nil
    @State private var showDatePickerSheet = false

    enum AttendanceStatusFilter: String, CaseIterable, Identifiable {
        case all = "Tất cả"
        case active = "Đang làm"
        case completed = "Hoàn tất"
        case incomplete = "Thiếu giờ"
        var id: String { rawValue }
    }

    private var activeWorkers: [Worker] {
        store.db.workers.filter { !$0.isDeleted && $0.isActive }
    }

    private var dayEntries: [(worker: Worker, summary: DailyAttendanceSummary)] {
        let date = store.selectedDate
        let daySessions = store.db.sessions.filter { !$0.isDeleted && $0.workDate == date }
        let workersWithSessions = Set(daySessions.map(\.workerId))
        let filteredWorkers = VietnameseSearch.searchWorkers(query: searchText, in: activeWorkers)

        var list: [(Worker, DailyAttendanceSummary)] = []
        for w in filteredWorkers {
            guard workersWithSessions.contains(w.id) else { continue }
            let summary = PayrollEngine.dailySummary(
                workerId: w.id,
                date: date,
                sessions: daySessions,
                rules: store.db.payrollRules
            )
            if let siteFilter = selectedSiteId {
                let matchesSite = summary.sessions.contains { $0.siteId == siteFilter }
                if !matchesSite { continue }
            }
            switch statusFilter {
            case .all: break
            case .active: if !summary.hasActiveSession { continue }
            case .completed: if summary.status != .completed { continue }
            case .incomplete: if !summary.hasIncompleteSession { continue }
            }
            list.append((w, summary))
        }

        return list.sorted { lhs, rhs in
            let lPriority = lhs.1.hasIncompleteSession ? 0 : (lhs.1.hasActiveSession ? 1 : 2)
            let rPriority = rhs.1.hasIncompleteSession ? 0 : (rhs.1.hasActiveSession ? 1 : 2)
            if lPriority != rPriority { return lPriority < rPriority }
            return VietnameseSearch.fold(lhs.0.fullName) < VietnameseSearch.fold(rhs.0.fullName)
        }
    }

    private var activeCount: Int {
        dayEntries.filter { $0.summary.hasActiveSession }.count
    }

    private var incompleteCount: Int {
        dayEntries.filter { $0.summary.hasIncompleteSession }.count
    }

    private var totalDayMinutes: Int {
        dayEntries.reduce(0) { $0 + $1.summary.totalCompletedMinutes }
    }

    private var totalDayWageVND: Int {
        dayEntries.reduce(0) { $0 + $1.summary.dailyWageVND }
    }

    var body: some View {
        NavigationStack {
            List {
                headerSummarySection
                filtersSection
                dailyListSection
            }
            .navigationTitle("Chấm công")
            .searchable(text: $searchText, prompt: "Tìm tên hoặc năm sinh (không dấu)...")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if store.selectedDate != .today() {
                        Button("Hôm nay") { store.selectedDate = .today() }
                            .font(.subheadline.weight(.medium))
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    SyncToolbarButton(onOpenSettings: onOpenSettings)
                }
            }
            .sheet(isPresented: $showAddSheet) {
                AddAttendanceSheet(workDate: store.selectedDate)
                    .environmentObject(store)
            }
            .sheet(isPresented: $showBulkCheckIn) {
                BulkCheckInSheet()
                    .environmentObject(store)
            }
            .sheet(isPresented: $showBulkCheckOut) {
                BulkCheckOutSheet(workDate: store.selectedDate)
                    .environmentObject(store)
            }
            .sheet(item: $editingWorker) { worker in
                EditDayAttendanceSheet(worker: worker, workDate: store.selectedDate)
                    .environmentObject(store)
            }
            .sheet(item: $quickStartWorker) { worker in
                QuickStartSessionSheet(worker: worker, defaultSiteId: selectedSiteId)
                    .environmentObject(store)
            }
            .sheet(item: $customCheckoutTarget) { session in
                if let worker = store.worker(by: session.workerId) {
                    EditSingleSessionSheet(worker: worker, session: session, initialForceCompleted: true) {}
                        .environmentObject(store)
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
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Xong") { showDatePickerSheet = false }
                        }
                    }
                }
                .presentationDetents([.medium, .large])
            }
            .confirmationDialog(
                endSessionTarget?.equipmentId != nil ? "Kết thúc phiên & trả mã máy?" : "Kết thúc phiên làm việc?",
                isPresented: Binding(
                    get: { endSessionTarget != nil },
                    set: { if !$0 { endSessionTarget = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = endSessionTarget {
                    let eqCode = store.equipment(by: target.equipmentId)?.code
                    Button(eqCode.map { "Kết thúc & trả máy \($0) ngay" } ?? "Kết thúc ngay (giờ hiện tại)", role: .destructive) {
                        _ = store.endSession(sessionId: target.id)
                        endSessionTarget = nil
                    }
                    Button("Chọn giờ ra cụ thể...") {
                        let sessionToEdit = target
                        endSessionTarget = nil
                        customCheckoutTarget = sessionToEdit
                    }
                    Button("Hủy", role: .cancel) { endSessionTarget = nil }
                }
            } message: {
                if endSessionTarget?.equipmentId != nil {
                    Text("Giờ kết thúc sẽ được ghi nhận ngay và mã máy sẽ lập tức sẵn sàng để giao cho nhân công khác.")
                } else {
                    Text("Giờ kết thúc sẽ được ghi nhận ngay cho phiên đang làm. Bạn cũng có thể chọn giờ ra cụ thể hoặc bổ sung mã máy sau.")
                }
            }
        }
    }

    @ViewBuilder
    private var headerSummarySection: some View {
        Section {
            VStack(spacing: 12) {
                HStack {
                    Button {
                        store.selectedDate = store.selectedDate.addingDays(-1)
                    } label: {
                        Image(systemName: "chevron.left.circle.fill")
                            .font(.title3)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)

                    Spacer()

                    Button {
                        showDatePickerSheet = true
                    } label: {
                        VStack(spacing: 2) {
                            Text("\(store.selectedDate.weekdayVietnamese), \(store.selectedDate.displayDDMMYYYY)")
                                .font(.headline)
                            if store.selectedDate == .today() {
                                Text("Hôm nay")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        store.selectedDate = store.selectedDate.addingDays(1)
                    } label: {
                        Image(systemName: "chevron.right.circle.fill")
                            .font(.title3)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                }

                HStack(spacing: 8) {
                    DayMetricTile(title: "Nhân công", value: "\(dayEntries.count)", color: .accentColor)
                    DayMetricTile(title: "Đang làm", value: "\(activeCount)", color: .green)
                    DayMetricTile(title: "Tổng giờ", value: MinuteFormatter.formatDurationCompact(totalDayMinutes), color: .primary)
                    DayMetricTile(title: "Tiền công", value: CurrencyFormatter.formatVND(totalDayWageVND, includeSymbol: false), color: .blue)
                }

                if incompleteCount > 0 {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.orange)
                        Text("Có \(incompleteCount) nhân công thiếu mốc giờ trong ngày này.")
                            .font(.caption.weight(.medium))
                        Spacer()
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }

                VStack(spacing: 8) {
                    Button {
                        showAddSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus.circle.fill")
                            Text("Thêm chấm công")
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)

                    HStack(spacing: 8) {
                        Button {
                            showBulkCheckIn = true
                        } label: {
                            Label("Vào hàng loạt", systemImage: "person.badge.plus")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            showBulkCheckOut = true
                        } label: {
                            Label("Ra hàng loạt", systemImage: "checkmark.circle")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(activeCount == 0)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var filtersSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(AttendanceStatusFilter.allCases) { f in
                        Button(f.rawValue) {
                            statusFilter = f
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            statusFilter == f ? Color.accentColor : Color(.tertiarySystemFill),
                            in: Capsule()
                        )
                        .foregroundStyle(statusFilter == f ? Color.white : Color.primary)
                        .buttonStyle(.plain)
                    }

                    if !store.db.sites.filter({ !$0.isDeleted && $0.isActive }).isEmpty {
                        Menu {
                            Button("Tất cả công trình") { selectedSiteId = nil }
                            ForEach(store.db.sites.filter { !$0.isDeleted && $0.isActive }) { site in
                                Button(site.name) { selectedSiteId = site.id }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "building.2")
                                Text(store.site(by: selectedSiteId)?.name ?? "Công trình")
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                selectedSiteId != nil ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemFill),
                                in: Capsule()
                            )
                        }
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        }
    }

    @ViewBuilder
    private var dailyListSection: some View {
        if dayEntries.isEmpty {
            Section {
                ContentUnavailableView {
                    Label("Chưa có chấm công", systemImage: "clock.badge.questionmark")
                } description: {
                    Text("Nhấn \"Thêm chấm công\" để giao mã máy bắt đầu ca hoặc nhập giờ làm cho ngày \(store.selectedDate.displayDDMMYYYY).")
                } actions: {
                    Button("Thêm chấm công") { showAddSheet = true }
                        .buttonStyle(.borderedProminent)
                }
            }
        } else {
            Section("Danh sách trong ngày (\(dayEntries.count))") {
                ForEach(dayEntries, id: \.worker.id) { entry in
                    DailyWorkerRow(
                        worker: entry.worker,
                        summary: entry.summary,
                        equipmentLabel: equipmentLabel(for: entry.summary.sessions),
                        hasMissingEquipment: entry.summary.sessions.contains { $0.equipmentId == nil },
                        siteLabel: siteLabel(for: entry.summary.sessions),
                        onEdit: { editingWorker = entry.worker },
                        onStartNewSession: {
                            quickStartWorker = entry.worker
                        },
                        onEndActive: { session in
                            endSessionTarget = session
                        }
                    )
                }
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

private struct DayMetricTile: View {
    let title: String
    let value: String
    let color: Color

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.subheadline.bold())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(title)
                .font(.caption2)
                .foregroundStyle(Color.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct DailyWorkerRow: View {
    let worker: Worker
    let summary: DailyAttendanceSummary
    let equipmentLabel: String?
    let hasMissingEquipment: Bool
    let siteLabel: String?
    let onEdit: () -> Void
    let onStartNewSession: () -> Void
    let onEndActive: (AttendanceSession) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(worker.displayNameWithBirthYear)
                    .font(.headline)
                Spacer()
                statusBadge
            }

            HStack(spacing: 8) {
                if let eq = equipmentLabel {
                    Label(eq, systemImage: "wrench.and.screwdriver")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.blue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.blue.opacity(0.12), in: Capsule())
                }
                if hasMissingEquipment {
                    Label("Thiếu mã máy", systemImage: "exclamationmark.circle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                }

                if let site = siteLabel {
                    Label(site, systemImage: "building.2")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                }
            }

            Text(SessionTextParser.formatSessions(summary.sessions))
                .font(.subheadline)
                .foregroundStyle(summary.hasIncompleteSession ? Color.orange : Color.primary)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tổng: \(MinuteFormatter.formatDurationCompact(summary.totalCompletedMinutes))")
                        .font(.caption.weight(.semibold))
                    Text(CurrencyFormatter.formatVND(summary.dailyWageVND))
                        .font(.subheadline.bold())
                        .foregroundStyle(Color.accentColor)
                }

                Spacer()

                if let active = summary.sessions.first(where: { $0.state == .active }) {
                    Button {
                        onEndActive(active)
                    } label: {
                        Label(active.equipmentId != nil ? "Trả máy & ra" : "Kết thúc phiên", systemImage: "stop.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                } else if summary.workDate == .today() {
                    Button {
                        onStartNewSession()
                    } label: {
                        Label("Vào phiên mới", systemImage: "play.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button("Sửa", action: onEdit)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            if !summary.warnings.isEmpty {
                Text(summary.warnings.joined(separator: " • "))
                    .font(.caption)
                    .foregroundStyle(Color.orange)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: onEdit)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch summary.status {
        case .active:
            StatusBadge(text: "Đang làm", color: .green)
        case .completed:
            StatusBadge(text: "Hoàn tất", color: .blue)
        case .incomplete:
            StatusBadge(text: "Thiếu giờ", color: .orange)
        case .empty:
            StatusBadge(text: "Trống", color: .secondary)
        }
    }
}

// MARK: - Shared Check-In Time Mode

private enum CheckInTimeMode: String, CaseIterable, Identifiable {
    case current = "Giờ hiện tại"
    case custom = "Chọn giờ vào"
    var id: String { rawValue }
}

private func anchoredStartTime(for date: WorkDate, pickerTime: Date) -> Date {
    let minute = MinuteFormatter.minuteOfDay(from: pickerTime)
    return date.toStartOfDayDate().addingTimeInterval(TimeInterval(minute * 60))
}

// MARK: - Quick Start New Session Sheet (Select Available Equipment When Returning to Work)

struct QuickStartSessionSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let worker: Worker
    let defaultSiteId: UUID?

    @State private var selectedEquipmentId: UUID? = nil
    @State private var selectedSiteId: UUID? = nil
    @State private var newEquipmentCode = ""
    @State private var query = ""
    @State private var timeMode: CheckInTimeMode = .current
    @State private var customStartTime = Date()

    private var availability: (available: [Equipment], occupied: [(equipment: Equipment, holder: Worker, session: AttendanceSession, assignment: EquipmentAssignment?)]) {
        AttendanceService.equipmentAvailability(in: store.db)
    }

    private var suggestedIds: [UUID] {
        AttendanceService.preferredEquipmentIds(for: worker.id, in: store.db)
    }

    private var filteredAvailable: [Equipment] {
        VietnameseSearch.searchEquipment(query: query, in: availability.available, preferredEquipmentIds: suggestedIds)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Nhân công") {
                    LabeledContent("Họ và tên", value: worker.displayNameWithBirthYear)
                }

                Section("Giờ bắt đầu ca") {
                    Picker("Thời điểm vào ca", selection: $timeMode) {
                        ForEach(CheckInTimeMode.allCases) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)

                    if timeMode == .custom {
                        DatePicker(
                            "Giờ vào thực tế",
                            selection: $customStartTime,
                            in: WorkDate.today().toStartOfDayDate()...Date(),
                            displayedComponents: .hourAndMinute
                        )
                        .environment(\.locale, Locale(identifier: "vi_VN"))
                        Text("Tạo phiên đang làm bắt đầu từ giờ bạn chọn (không vượt quá giờ hiện tại).")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    } else {
                        Text("Tự động ghi nhận giờ hiện tại ngay khi nhấn Bắt đầu.")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }
                }

                Section("Nhận mã máy cho phiên mới (bắt buộc)") {
                    HStack {
                        TextField("Nhập mã máy mới (VD: IL-015)", text: $newEquipmentCode)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .onChange(of: newEquipmentCode) { _, newValue in
                                let upper = Equipment.uppercaseInput(newValue)
                                if upper != newValue {
                                    newEquipmentCode = upper
                                }
                            }
                        Button("Thêm & chọn") {
                            if let eq = store.findOrCreateEquipment(code: newEquipmentCode) {
                                selectedEquipmentId = eq.id
                                newEquipmentCode = ""
                            }
                        }
                        .disabled(newEquipmentCode.trimmingCharacters(in: .whitespaces).isEmpty)
                    }

                    TextField("Tìm nhanh mã máy sẵn sàng...", text: $query)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()

                    if filteredAvailable.isEmpty {
                        Text("Chưa có mã máy sẵn sàng. Hãy nhập mã máy mới ở trên.")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    } else {
                        ForEach(filteredAvailable) { eq in
                            let isSuggested = suggestedIds.first == eq.id
                            Button {
                                selectedEquipmentId = eq.id
                            } label: {
                                HStack {
                                    Image(systemName: selectedEquipmentId == eq.id ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selectedEquipmentId == eq.id ? Color.accentColor : Color.secondary)
                                    Text(eq.code)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(Color.primary)
                                    if isSuggested {
                                        StatusBadge(text: "Gần đây", color: .blue)
                                    }
                                    Spacer()
                                    StatusBadge(text: "Sẵn sàng", color: .green)
                                }
                            }
                        }
                    }
                }

                if !availability.occupied.isEmpty {
                    Section("Đang bận (không thể chọn)") {
                        ForEach(availability.occupied, id: \.equipment.id) { item in
                            HStack {
                                Text(item.equipment.code)
                                    .foregroundStyle(Color.secondary)
                                Spacer()
                                Text("Đang dùng: \(item.holder.fullName)")
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
                            }
                        }
                    }
                }

                if !store.db.sites.filter({ !$0.isDeleted && $0.isActive }).isEmpty {
                    Section("Công trình (tùy chọn)") {
                        Picker("Công trình", selection: $selectedSiteId) {
                            Text("Không chọn").tag(UUID?.none)
                            ForEach(VietnameseSearch.searchSites(query: "", in: store.db.sites)) { site in
                                Text(site.name).tag(UUID?.some(site.id))
                            }
                        }
                    }
                }
            }
            .navigationTitle("Giao máy & Bắt đầu ca")
            .onAppear {
                selectedSiteId = defaultSiteId
                customStartTime = Date()
                if selectedEquipmentId == nil {
                    selectedEquipmentId = suggestedIds.first
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Bắt đầu") {
                        let startTime: Date? = timeMode == .custom
                            ? anchoredStartTime(for: .today(), pickerTime: customStartTime)
                            : nil
                        if store.startSession(
                            workerId: worker.id,
                            equipmentId: selectedEquipmentId,
                            siteId: selectedSiteId,
                            startTime: startTime
                        ) {
                            dismiss()
                        }
                    }
                    .disabled(selectedEquipmentId == nil)
                }
            }
        }
    }
}

// MARK: - Add Attendance Sheet (Single/Multi-worker, Per-Worker Mandatory Equipment in Real-time Mode)

struct AddAttendanceSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let workDate: WorkDate

    @State private var workerQuery = ""
    @State private var selectedWorkerIds: Set<UUID> = []
    @State private var mode: EntryMode = .realtime
    @State private var checkInTimeMode: CheckInTimeMode = .current
    @State private var customStartTime = Date()
    @State private var manualText = "7h30-11h30\n13h-"
    @State private var equipmentByWorker: [UUID: UUID] = [:]
    @State private var manualEquipmentId: UUID? = nil
    @State private var newEquipmentCode = ""
    @State private var selectedSiteId: UUID? = nil
    @State private var newSiteName = ""

    @State private var showInlineNewWorker = false
    @State private var newWorkerName = ""
    @State private var newWorkerBirthYear = ""
    @State private var duplicateConfirmWorkers: [Worker] = []
    @State private var showDuplicateAlert = false

    enum EntryMode: String, CaseIterable {
        case realtime = "Bắt đầu ngay"
        case manual = "Nhập giờ"
    }

    private var matchingWorkers: [Worker] {
        VietnameseSearch.searchWorkers(query: workerQuery, in: store.db.workers)
    }

    private var availableEquipment: [Equipment] {
        AttendanceService.equipmentAvailability(in: store.db).available
    }

    private var parsePreview: SessionParseResult {
        SessionTextParser.parse(manualText)
    }

    private var canSubmit: Bool {
        guard !selectedWorkerIds.isEmpty else { return false }
        if mode == .realtime {
            return selectedWorkerIds.allSatisfy { equipmentByWorker[$0] != nil }
        }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                modeSection
                equipmentAndSiteSection
                workerSelectionSection
            }
            .navigationTitle("Chấm công")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") { submit() }
                        .disabled(!canSubmit)
                }
            }
            .alert("Cảnh báo trùng thông tin", isPresented: $showDuplicateAlert) {
                Button("Vẫn tạo mới") { createInlineWorker(forceAllowDuplicate: true) }
                Button("Hủy", role: .cancel) {}
            } message: {
                let names = duplicateConfirmWorkers.map(\.displayNameWithBirthYear).joined(separator: ", ")
                Text("Đã có nhân công trùng tên/năm sinh: \(names). Bạn có chắc muốn tạo hồ sơ mới cho người khác không?")
            }
        }
    }

    @ViewBuilder
    private var modeSection: some View {
        Section("Chế độ chấm công (\(workDate.displayDDMMYYYY))") {
            Picker("Chế độ", selection: $mode) {
                ForEach(EntryMode.allCases, id: \.self) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .onAppear {
                if workDate != .today() {
                    mode = .manual
                    customStartTime = workDate.toStartOfDayDate().addingTimeInterval(7 * 3600)
                } else {
                    customStartTime = Date()
                }
            }

            if mode == .manual {
                TextField(
                    "Mỗi phiên một dòng, VD:\n7h30-10h10\n10h30-11h30\n13h-",
                    text: $manualText,
                    axis: .vertical
                )
                .lineLimit(3...8)
                .font(.body.monospacedDigit())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                Text("Hỗ trợ h, g, : (VD: 7h30-11h30, 7g30-11g30, 7:30-11:30). Nhập riêng giờ vào (VD: 13h hoặc 13h-) để tạo phiên Đang làm.")
                    .font(.caption2)
                    .foregroundStyle(Color.secondary)

                if !manualText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if !parsePreview.errors.isEmpty {
                        Text(parsePreview.errors.joined(separator: "\n"))
                            .font(.caption)
                            .foregroundStyle(Color.red)
                    } else {
                        let mins = parsePreview.totalCompletedMinutes
                        let activeCount = parsePreview.tokens.filter { $0.startMinute != nil && $0.endMinute == nil && !$0.isExplicitIncompleteMarker }.count
                        let wage = PayrollEngine.dailyWageVND(
                            totalMinutes: mins,
                            rule: PayrollEngine.rule(for: workDate, rules: store.db.payrollRules)
                        )
                        HStack {
                            Text(
                                activeCount > 0
                                    ? "\(parsePreview.tokens.count) phiên (\(activeCount) đang làm) · \(MinuteFormatter.formatDurationCompact(mins))"
                                    : "\(parsePreview.tokens.count) phiên · \(MinuteFormatter.formatDurationCompact(mins))"
                            )
                            Spacer()
                            Text(CurrencyFormatter.formatVND(wage))
                                .bold()
                                .foregroundStyle(Color.accentColor)
                        }
                        .font(.caption)
                    }
                }
            } else {
                Picker("Giờ vào ca", selection: $checkInTimeMode) {
                    ForEach(CheckInTimeMode.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .pickerStyle(.segmented)

                if checkInTimeMode == .custom {
                    DatePicker(
                        "Giờ vào thực tế",
                        selection: $customStartTime,
                        in: workDate == .today() ? (workDate.toStartOfDayDate()...Date()) : (workDate.toStartOfDayDate()...workDate.toStartOfDayDate().addingTimeInterval(23 * 3600 + 59 * 60)),
                        displayedComponents: .hourAndMinute
                    )
                    .environment(\.locale, Locale(identifier: "vi_VN"))
                }

                Text("Mỗi nhân công vào ca bắt buộc nhận 1 mã máy riêng đang sẵn sàng. Khi kết thúc ca, máy tự động trả về kho.")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
        }
    }

    @ViewBuilder
    private var equipmentAndSiteSection: some View {
        Section("Mã máy & Công trình") {
            HStack {
                TextField("Thêm mã máy mới (VD: IL-001)", text: $newEquipmentCode)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .onChange(of: newEquipmentCode) { _, newValue in
                        let upper = Equipment.uppercaseInput(newValue)
                        if upper != newValue {
                            newEquipmentCode = upper
                        }
                    }
                Button("Thêm") {
                    if let eq = store.findOrCreateEquipment(code: newEquipmentCode) {
                        if mode == .manual {
                            manualEquipmentId = eq.id
                        } else if selectedWorkerIds.count == 1, let onlyWorker = selectedWorkerIds.first {
                            equipmentByWorker[onlyWorker] = eq.id
                        }
                        newEquipmentCode = ""
                    }
                }
                .disabled(newEquipmentCode.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if mode == .manual {
                Picker("Mã máy (nhập giờ)", selection: $manualEquipmentId) {
                    Text("Không chọn").tag(UUID?.none)
                    ForEach(VietnameseSearch.searchEquipment(query: "", in: store.db.equipment)) { eq in
                        Text(eq.code).tag(UUID?.some(eq.id))
                    }
                }
            }

            HStack {
                TextField("Thêm công trình / khu vực", text: $newSiteName)
                Button("Thêm") {
                    if let site = store.findOrCreateSite(name: newSiteName) {
                        selectedSiteId = site.id
                        newSiteName = ""
                    }
                }
                .disabled(newSiteName.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if !store.db.sites.filter({ !$0.isDeleted && $0.isActive }).isEmpty {
                Picker("Công trình", selection: $selectedSiteId) {
                    Text("Không chọn").tag(UUID?.none)
                    ForEach(VietnameseSearch.searchSites(query: "", in: store.db.sites)) { site in
                        Text(site.name).tag(UUID?.some(site.id))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var workerSelectionSection: some View {
        Section {
            TextField("Tìm nhân công (có hoặc không dấu)...", text: $workerQuery)

            Button {
                showInlineNewWorker.toggle()
            } label: {
                Label("Tạo nhân công mới ngay tại đây", systemImage: "person.badge.plus")
            }

            if showInlineNewWorker {
                VStack(spacing: 8) {
                    TextField("Họ và tên", text: $newWorkerName)
                        .textInputAutocapitalization(.words)
                        .onChange(of: newWorkerName) { oldValue, newValue in
                            let normalized = VietnameseSearch.normalizePastedWorkerName(oldValue: oldValue, newValue: newValue)
                            if normalized != newValue {
                                newWorkerName = normalized
                            }
                        }
                    TextField("Năm sinh (VD: 1977)", text: $newWorkerBirthYear)
                        .keyboardType(.numberPad)
                    Button("Lưu & chọn nhân công này") {
                        createInlineWorker(forceAllowDuplicate: false)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(newWorkerName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.vertical, 4)
            }

            ForEach(matchingWorkers) { worker in
                let isSelected = selectedWorkerIds.contains(worker.id)
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        if isSelected {
                            selectedWorkerIds.remove(worker.id)
                            equipmentByWorker.removeValue(forKey: worker.id)
                        } else {
                            selectedWorkerIds.insert(worker.id)
                            suggestAvailableEquipment(for: worker.id)
                        }
                    } label: {
                        HStack {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            Text(worker.displayNameWithBirthYear)
                                .foregroundStyle(Color.primary)
                            Spacer()
                        }
                    }

                    if isSelected && mode == .realtime {
                        let usedByOthers = Set(equipmentByWorker.filter { $0.key != worker.id }.values)
                        let choices = availableEquipment.filter { !usedByOthers.contains($0.id) }
                        Picker("Mã máy giao cho \(worker.fullName)", selection: Binding(
                            get: { equipmentByWorker[worker.id] },
                            set: { equipmentByWorker[worker.id] = $0 }
                        )) {
                            Text("— Chọn mã máy (bắt buộc) —").tag(UUID?.none)
                            ForEach(choices) { eq in
                                Text(eq.code).tag(UUID?.some(eq.id))
                            }
                        }
                        .font(.caption)
                    }
                }
            }
        } header: {
            Text("Chọn nhân công (\(selectedWorkerIds.count) đã chọn)")
        }
    }

    private func suggestAvailableEquipment(for workerId: UUID) {
        let usedByOthers = Set(equipmentByWorker.filter { $0.key != workerId }.values)
        let preferred = AttendanceService.preferredEquipmentIds(for: workerId, in: store.db)
        if let firstAvailPreferred = preferred.first(where: { !usedByOthers.contains($0) }) {
            equipmentByWorker[workerId] = firstAvailPreferred
        }
    }

    private func createInlineWorker(forceAllowDuplicate: Bool) {
        let year = Int(newWorkerBirthYear.trimmingCharacters(in: .whitespaces))
        if !forceAllowDuplicate {
            let dups = VietnameseSearch.potentialDuplicates(fullName: newWorkerName, birthYear: year, in: store.db.workers)
            if !dups.isEmpty {
                duplicateConfirmWorkers = dups
                showDuplicateAlert = true
                return
            }
        }
        if let created = store.createWorker(fullName: newWorkerName, birthYear: year) {
            selectedWorkerIds.insert(created.worker.id)
            newWorkerName = ""
            newWorkerBirthYear = ""
            showInlineNewWorker = false
        }
    }

    private func submit() {
        let ids = Array(selectedWorkerIds)
        if mode == .realtime {
            let startTime: Date? = checkInTimeMode == .custom
                ? anchoredStartTime(for: workDate, pickerTime: customStartTime)
                : nil
            let res = store.bulkCheckIn(
                workerIds: ids,
                equipmentByWorker: equipmentByWorker,
                siteId: selectedSiteId,
                startTime: startTime
            )
            if res.failures.isEmpty {
                dismiss()
            }
        } else {
            var allOk = true
            for workerId in ids {
                let ok = store.saveDaySessionsFromText(
                    workerId: workerId,
                    workDate: workDate,
                    text: manualText,
                    equipmentId: manualEquipmentId,
                    siteId: selectedSiteId,
                    allowIncomplete: true
                )
                if !ok { allOk = false }
            }
            if allOk { dismiss() }
        }
    }
}

// MARK: - Edit Day Attendance Sheet (Text Mode + Structured Session Editor + Audit History)

struct EditDayAttendanceSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let worker: Worker
    let workDate: WorkDate

    @State private var quickText = ""
    @State private var didLoadInitialFields = false
    @State private var selectedEquipmentId: UUID? = nil
    @State private var selectedSiteId: UUID? = nil

    @State private var editingSession: AttendanceSession? = nil
    @State private var showStructuredAdd = false
    @State private var structIsActive = false
    @State private var structStart = Date()
    @State private var structEnd = Date()
    @State private var structOvernight = false
    @State private var structEquipmentId: UUID? = nil
    @State private var structNewEquipmentCode = ""
    @State private var structSiteId: UUID? = nil

    private var summary: DailyAttendanceSummary {
        PayrollEngine.dailySummary(
            workerId: worker.id,
            date: workDate,
            sessions: store.db.sessions,
            rules: store.db.payrollRules
        )
    }

    private var distinctEquipmentIds: Set<UUID?> {
        Set(summary.sessions.map(\.equipmentId))
    }

    private var distinctSiteIds: Set<UUID?> {
        Set(summary.sessions.map(\.siteId))
    }

    private var hasHeterogeneousMetadata: Bool {
        distinctEquipmentIds.count > 1 || distinctSiteIds.count > 1
    }

    private var quickParsePreview: SessionParseResult {
        SessionTextParser.parse(quickText)
    }

    private var availableEquipment: [Equipment] {
        AttendanceService.equipmentAvailability(in: store.db).available
    }

    private var workerDayAuditEvents: [AuditEvent] {
        let prefix = "\(worker.id.uuidString)|\(workDate.isoString)"
        let sessionIds = Set(summary.sessions.map { $0.id.uuidString })
        return store.db.auditLog
            .filter { $0.entityId == prefix || sessionIds.contains($0.entityId) }
            .sorted { $0.timestamp > $1.timestamp }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("\(worker.displayNameWithBirthYear) · \(workDate.displayDDMMYYYY)") {
                    HStack {
                        Text("Tổng giờ hợp lệ")
                        Spacer()
                        Text(MinuteFormatter.formatDurationCompact(summary.totalCompletedMinutes))
                            .bold()
                    }
                    HStack {
                        Text("Lương ngày (làm tròn lên 5.000 đ)")
                        Spacer()
                        Text(CurrencyFormatter.formatVND(summary.dailyWageVND))
                            .bold()
                            .foregroundStyle(Color.accentColor)
                    }
                }

                Section("Chi tiết từng phiên (chạm Sửa để chỉnh giờ, mã máy & công trình)") {
                    ForEach(summary.sessions) { session in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(session.formattedRangeVietnamese)
                                    .font(.subheadline.weight(.semibold))
                                HStack(spacing: 8) {
                                    if let dur = session.durationMinutes {
                                        Text(MinuteFormatter.formatDurationCompact(dur))
                                            .font(.caption)
                                            .foregroundStyle(Color.secondary)
                                    }
                                    if let eq = store.equipment(by: session.equipmentId)?.code {
                                        Text("Máy: \(eq)")
                                            .font(.caption)
                                            .foregroundStyle(Color.blue)
                                    } else {
                                        Text("Thiếu mã máy")
                                            .font(.caption)
                                            .foregroundStyle(Color.orange)
                                    }
                                    if let siteName = store.site(by: session.siteId)?.name {
                                        Text(siteName)
                                            .font(.caption)
                                            .foregroundStyle(Color.secondary)
                                    }
                                    if let issue = session.validationIssue {
                                        Text(issue)
                                            .font(.caption)
                                            .foregroundStyle(Color.orange)
                                    }
                                }
                            }
                            Spacer()
                            Button("Sửa") {
                                editingSession = session
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button(role: .destructive) {
                                store.deleteSession(session.id)
                                syncFieldsFromCurrentSummary()
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }

                    Button {
                        showStructuredAdd.toggle()
                    } label: {
                        Label("Thêm phiên mới (chọn giờ, mã máy & công trình)", systemImage: "plus.circle")
                    }

                    if showStructuredAdd {
                        Picker("Trạng thái phiên", selection: $structIsActive) {
                            Text("Đang làm").tag(true)
                            Text("Hoàn tất").tag(false)
                        }
                        .pickerStyle(.segmented)

                        DatePicker(
                            "Giờ vào",
                            selection: $structStart,
                            displayedComponents: .hourAndMinute
                        )
                        .environment(\.locale, Locale(identifier: "vi_VN"))

                        if !structIsActive {
                            DatePicker(
                                "Giờ ra",
                                selection: $structEnd,
                                displayedComponents: .hourAndMinute
                            )
                            .environment(\.locale, Locale(identifier: "vi_VN"))
                            Toggle("Làm qua nửa đêm (+1 ngày)", isOn: $structOvernight)
                        } else {
                            Text("Phiên đang làm chỉ cần giờ vào và mã máy đang sẵn sàng.")
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                        }

                        HStack {
                            TextField("Thêm mã máy mới (VD: IL-020)", text: $structNewEquipmentCode)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                                .onChange(of: structNewEquipmentCode) { _, newValue in
                                    let upper = Equipment.uppercaseInput(newValue)
                                    if upper != newValue {
                                        structNewEquipmentCode = upper
                                    }
                                }
                            Button("Thêm") {
                                if let eq = store.findOrCreateEquipment(code: structNewEquipmentCode) {
                                    structEquipmentId = eq.id
                                    structNewEquipmentCode = ""
                                }
                            }
                            .disabled(structNewEquipmentCode.trimmingCharacters(in: .whitespaces).isEmpty)
                        }

                        let structEquipmentChoices = structIsActive
                            ? availableEquipment
                            : VietnameseSearch.searchEquipment(query: "", in: store.db.equipment)
                        Picker(structIsActive ? "Mã máy (bắt buộc)" : "Mã máy phiên này", selection: $structEquipmentId) {
                            Text(structIsActive ? "— Chọn mã máy —" : "Không chọn").tag(UUID?.none)
                            ForEach(structEquipmentChoices) { eq in
                                Text(eq.code).tag(UUID?.some(eq.id))
                            }
                        }

                        Picker("Công trình phiên này", selection: $structSiteId) {
                            Text("Không chọn").tag(UUID?.none)
                            ForEach(VietnameseSearch.searchSites(query: "", in: store.db.sites)) { site in
                                Text(site.name).tag(UUID?.some(site.id))
                            }
                        }

                        Button("Thêm phiên này") {
                            let sMin = MinuteFormatter.minuteOfDay(from: structStart)
                            let eMin: Int? = structIsActive ? nil : MinuteFormatter.minuteOfDay(from: structEnd)
                            if store.upsertStructuredSession(
                                workerId: worker.id,
                                workDate: workDate,
                                startMinute: sMin,
                                endMinute: eMin,
                                crossesMidnight: structIsActive ? false : structOvernight,
                                equipmentId: structEquipmentId,
                                siteId: structSiteId,
                                requireEquipmentForNewActive: true
                            ) {
                                showStructuredAdd = false
                                syncFieldsFromCurrentSummary()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(structIsActive && structEquipmentId == nil)
                    }
                }

                Section("Nhập nhanh cả ngày (dạng văn bản)") {
                    TextField(
                        "Mỗi phiên một dòng, VD:\n7h30-10h10\n10h30-11h30\n13h-15h30\n15h50-",
                        text: $quickText,
                        axis: .vertical
                    )
                    .lineLimit(4...10)
                    .font(.body.monospacedDigit())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                    Text("Hỗ trợ h, g, : và mỗi phiên một dòng (hoặc phẩy/gạch chéo). Nhập giờ vào không có giờ ra (VD: 13h hoặc 13h-) cho phiên đang làm.")
                        .font(.caption2)
                        .foregroundStyle(Color.secondary)

                    if !quickText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if !quickParsePreview.errors.isEmpty {
                            Text(quickParsePreview.errors.joined(separator: "\n"))
                                .font(.caption)
                                .foregroundStyle(Color.red)
                        } else {
                            let mins = quickParsePreview.totalCompletedMinutes
                            let activeSessionsCount = quickParsePreview.tokens.filter { $0.startMinute != nil && $0.endMinute == nil && !$0.isExplicitIncompleteMarker }.count
                            let wage = PayrollEngine.dailyWageVND(
                                totalMinutes: mins,
                                rule: PayrollEngine.rule(for: workDate, rules: store.db.payrollRules)
                            )
                            HStack {
                                Text(
                                    activeSessionsCount > 0
                                        ? "\(quickParsePreview.tokens.count) phiên (\(activeSessionsCount) đang làm) · \(MinuteFormatter.formatDurationCompact(mins))"
                                        : "\(quickParsePreview.tokens.count) phiên · \(MinuteFormatter.formatDurationCompact(mins))"
                                )
                                Spacer()
                                Text(CurrencyFormatter.formatVND(wage))
                                    .bold()
                                    .foregroundStyle(Color.accentColor)
                            }
                            .font(.caption)
                        }
                    }

                    if hasHeterogeneousMetadata {
                        Label(
                            "Ngày này có nhiều mã máy/công trình khác nhau (hoặc xen kẽ phiên chưa có mã máy). Hệ thống tự khớp từng phiên theo mốc giờ (không phụ thuộc thứ tự dòng); nếu đổi nhiều mốc giờ cùng lúc hoặc thêm/bớt phiên hãy chỉnh trực tiếp ở từng phiên phía trên.",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(Color.blue)
                    } else {
                        Picker("Mã máy mặc định", selection: $selectedEquipmentId) {
                            Text("Không chọn").tag(UUID?.none)
                            ForEach(VietnameseSearch.searchEquipment(
                                query: "",
                                in: store.db.equipment,
                                preferredEquipmentIds: AttendanceService.preferredEquipmentIds(for: worker.id, in: store.db)
                            )) { eq in
                                Text(eq.code).tag(UUID?.some(eq.id))
                            }
                        }

                        Picker("Công trình", selection: $selectedSiteId) {
                            Text("Không chọn").tag(UUID?.none)
                            ForEach(VietnameseSearch.searchSites(query: "", in: store.db.sites)) { site in
                                Text(site.name).tag(UUID?.some(site.id))
                            }
                        }
                    }

                    Button("Lưu theo chuỗi giờ") {
                        if store.saveDaySessionsFromText(
                            workerId: worker.id,
                            workDate: workDate,
                            text: quickText,
                            equipmentId: hasHeterogeneousMetadata ? nil : selectedEquipmentId,
                            siteId: hasHeterogeneousMetadata ? nil : selectedSiteId,
                            allowIncomplete: true
                        ) {
                            syncFieldsFromCurrentSummary()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }

                if !workerDayAuditEvents.isEmpty {
                    Section("Lịch sử chỉnh sửa (\(workerDayAuditEvents.count))") {
                        ForEach(workerDayAuditEvents.prefix(10)) { ev in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ev.summary)
                                    .font(.caption.weight(.medium))
                                Text("\(ev.timestamp.formatted(date: .numeric, time: .shortened)) · \(ev.source.rawValue)")
                                    .font(.caption2)
                                    .foregroundStyle(Color.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Sửa chấm công")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { dismiss() }
                }
            }
            .sheet(item: $editingSession) { session in
                EditSingleSessionSheet(worker: worker, session: session) {
                    syncFieldsFromCurrentSummary()
                }
                .environmentObject(store)
            }
            .onAppear {
                if !didLoadInitialFields {
                    syncFieldsFromCurrentSummary()
                    let base = workDate.toStartOfDayDate()
                    if workDate == .today() {
                        structStart = Date()
                    } else {
                        structStart = base.addingTimeInterval(7 * 3600)
                    }
                    structEnd = base.addingTimeInterval(11 * 3600)
                    structIsActive = false
                    didLoadInitialFields = true
                }
            }
        }
    }

    private func syncFieldsFromCurrentSummary() {
        quickText = SessionTextParser.formatSessionsForEditing(summary.sessions)
        if distinctEquipmentIds.count == 1, let onlyEq = distinctEquipmentIds.first {
            selectedEquipmentId = onlyEq
        } else {
            selectedEquipmentId = nil
        }
        if distinctSiteIds.count == 1, let onlySite = distinctSiteIds.first {
            selectedSiteId = onlySite
        } else {
            selectedSiteId = nil
        }
        if structEquipmentId == nil {
            structEquipmentId = selectedEquipmentId
        }
        if structSiteId == nil {
            structSiteId = selectedSiteId
        }
    }
}

/// Dedicated per-session editor so corrections edit ONLY the selected session's
/// state (Đang làm vs Hoàn tất), start/end time, equipment, site, and notes
/// without altering any other session on that day or fabricating an end time.
struct EditSingleSessionSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let worker: Worker
    let session: AttendanceSession
    let initialForceCompleted: Bool
    let onSaved: () -> Void

    @State private var isActiveSession: Bool
    @State private var startDate = Date()
    @State private var endDate = Date()
    @State private var crossesMidnight = false
    @State private var equipmentId: UUID? = nil
    @State private var siteId: UUID? = nil
    @State private var notes = ""
    @State private var newEquipmentCode = ""

    init(
        worker: Worker,
        session: AttendanceSession,
        initialForceCompleted: Bool = false,
        onSaved: @escaping () -> Void
    ) {
        self.worker = worker
        self.session = session
        self.initialForceCompleted = initialForceCompleted
        self.onSaved = onSaved
        _isActiveSession = State(initialValue: initialForceCompleted ? false : (session.state == .active))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Phiên làm việc · \(worker.displayNameWithBirthYear)") {
                    LabeledContent("Ngày", value: session.workDate.displayDDMMYYYY)

                    Picker("Trạng thái phiên", selection: $isActiveSession) {
                        Text("Đang làm").tag(true)
                        Text("Hoàn tất").tag(false)
                    }
                    .pickerStyle(.segmented)

                    DatePicker("Giờ vào", selection: $startDate, displayedComponents: .hourAndMinute)
                        .environment(\.locale, Locale(identifier: "vi_VN"))

                    if !isActiveSession {
                        DatePicker("Giờ ra", selection: $endDate, displayedComponents: .hourAndMinute)
                            .environment(\.locale, Locale(identifier: "vi_VN"))
                        Toggle("Làm qua nửa đêm (+1 ngày)", isOn: $crossesMidnight)
                    } else {
                        Text("Phiên đang làm không có giờ ra. Chuyển sang \"Hoàn tất\" khi muốn ghi nhận giờ kết thúc thực tế.")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }
                }

                Section("Mã máy & Công trình của riêng phiên này") {
                    HStack {
                        TextField("Thêm mã máy mới (VD: IL-020)", text: $newEquipmentCode)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .onChange(of: newEquipmentCode) { _, newValue in
                                let upper = Equipment.uppercaseInput(newValue)
                                if upper != newValue {
                                    newEquipmentCode = upper
                                }
                            }
                        Button("Thêm") {
                            if let eq = store.findOrCreateEquipment(code: newEquipmentCode) {
                                equipmentId = eq.id
                                newEquipmentCode = ""
                            }
                        }
                        .disabled(newEquipmentCode.trimmingCharacters(in: .whitespaces).isEmpty)
                    }

                    Picker("Mã máy", selection: $equipmentId) {
                        Text("Không chọn").tag(UUID?.none)
                        ForEach(VietnameseSearch.searchEquipment(query: "", in: store.db.equipment)) { eq in
                            Text(eq.code).tag(UUID?.some(eq.id))
                        }
                    }

                    Picker("Công trình", selection: $siteId) {
                        Text("Không chọn").tag(UUID?.none)
                        ForEach(VietnameseSearch.searchSites(query: "", in: store.db.sites)) { site in
                            Text(site.name).tag(UUID?.some(site.id))
                        }
                    }

                    TextField("Ghi chú (tùy chọn)", text: $notes)
                }
            }
            .navigationTitle("Sửa phiên")
            .onAppear {
                let base = session.workDate.toStartOfDayDate()
                let sMin = session.startMinute ?? 7 * 60
                let defaultEndMin: Int
                if let existingEnd = session.endMinute {
                    if existingEnd >= 1440 {
                        crossesMidnight = true
                        defaultEndMin = existingEnd - 1440
                    } else {
                        crossesMidnight = false
                        defaultEndMin = existingEnd
                    }
                } else if session.workDate == .today() {
                    let nowMin = MinuteFormatter.minuteOfDay(from: Date())
                    defaultEndMin = nowMin > sMin ? nowMin : min(sMin + 60, 23 * 60 + 59)
                    crossesMidnight = false
                } else {
                    defaultEndMin = min(sMin + 60, 23 * 60 + 59)
                    crossesMidnight = false
                }
                startDate = base.addingTimeInterval(TimeInterval(sMin * 60))
                endDate = base.addingTimeInterval(TimeInterval(min(max(defaultEndMin, 0), 23 * 60 + 59) * 60))
                equipmentId = session.equipmentId
                siteId = session.siteId
                notes = session.notes
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu phiên") {
                        let sMin = MinuteFormatter.minuteOfDay(from: startDate)
                        let eMin: Int? = isActiveSession ? nil : MinuteFormatter.minuteOfDay(from: endDate)
                        if store.upsertStructuredSession(
                            sessionId: session.id,
                            workerId: worker.id,
                            workDate: session.workDate,
                            startMinute: sMin,
                            endMinute: eMin,
                            crossesMidnight: isActiveSession ? false : crossesMidnight,
                            equipmentId: equipmentId,
                            siteId: siteId,
                            notes: notes,
                            requireEquipmentForNewActive: true
                        ) {
                            onSaved()
                            dismiss()
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Bulk Check-In (Per-Worker Equipment Selection) & Bulk Check-Out (Mandatory Immediate Return)

struct BulkCheckInSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var selectedIds: Set<UUID> = []
    @State private var equipmentByWorker: [UUID: UUID] = [:]
    @State private var selectedSiteId: UUID? = nil
    @State private var newEquipmentCode = ""
    @State private var checkInTimeMode: CheckInTimeMode = .current
    @State private var customStartTime = Date()

    private var eligibleWorkers: [Worker] {
        let activeWorkerIds = Set(store.db.sessions.filter { !$0.isDeleted && $0.state == .active }.map(\.workerId))
        return VietnameseSearch.searchWorkers(query: query, in: store.db.workers)
            .filter { !activeWorkerIds.contains($0.id) }
    }

    private var availableEquipment: [Equipment] {
        AttendanceService.equipmentAvailability(in: store.db).available
    }

    private var allSelectedHaveEquipment: Bool {
        !selectedIds.isEmpty && selectedIds.allSatisfy { equipmentByWorker[$0] != nil }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Giờ vào ca") {
                    Picker("Thời điểm vào ca", selection: $checkInTimeMode) {
                        ForEach(CheckInTimeMode.allCases) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)

                    if checkInTimeMode == .custom {
                        DatePicker(
                            "Giờ vào thực tế",
                            selection: $customStartTime,
                            in: WorkDate.today().toStartOfDayDate()...Date(),
                            displayedComponents: .hourAndMinute
                        )
                        .environment(\.locale, Locale(identifier: "vi_VN"))
                    }
                }

                Section("Công trình & Thêm mã máy") {
                    Picker("Công trình (tùy chọn)", selection: $selectedSiteId) {
                        Text("Không chọn").tag(UUID?.none)
                        ForEach(VietnameseSearch.searchSites(query: "", in: store.db.sites)) { site in
                            Text(site.name).tag(UUID?.some(site.id))
                        }
                    }

                    HStack {
                        TextField("Thêm mã máy mới (VD: IL-010)", text: $newEquipmentCode)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .onChange(of: newEquipmentCode) { _, newValue in
                                let upper = Equipment.uppercaseInput(newValue)
                                if upper != newValue {
                                    newEquipmentCode = upper
                                }
                            }
                        Button("Thêm") {
                            _ = store.findOrCreateEquipment(code: newEquipmentCode)
                            newEquipmentCode = ""
                        }
                        .disabled(newEquipmentCode.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                Section {
                    ForEach(eligibleWorkers) { worker in
                        let isSelected = selectedIds.contains(worker.id)
                        VStack(alignment: .leading, spacing: 6) {
                            Button {
                                if isSelected {
                                    selectedIds.remove(worker.id)
                                    equipmentByWorker.removeValue(forKey: worker.id)
                                } else {
                                    selectedIds.insert(worker.id)
                                    let used = Set(equipmentByWorker.values)
                                    if let preferred = AttendanceService.preferredEquipmentIds(for: worker.id, in: store.db).first(where: { !used.contains($0) }) {
                                        equipmentByWorker[worker.id] = preferred
                                    }
                                }
                            } label: {
                                HStack {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                    Text(worker.displayNameWithBirthYear)
                                        .foregroundStyle(Color.primary)
                                    Spacer()
                                }
                            }

                            if isSelected {
                                let usedByOthers = Set(equipmentByWorker.filter { $0.key != worker.id }.values)
                                let choices = availableEquipment.filter { !usedByOthers.contains($0.id) }
                                Picker("Mã máy", selection: Binding(
                                    get: { equipmentByWorker[worker.id] },
                                    set: { equipmentByWorker[worker.id] = $0 }
                                )) {
                                    Text("— Chọn mã máy (bắt buộc) —").tag(UUID?.none)
                                    ForEach(choices) { eq in
                                        Text(eq.code).tag(UUID?.some(eq.id))
                                    }
                                }
                                .font(.caption)
                            }
                        }
                    }
                } header: {
                    Text("Chọn nhân công & gán mã máy riêng (\(selectedIds.count))")
                }
            }
            .searchable(text: $query, prompt: "Tìm nhân công...")
            .navigationTitle("Vào ca hàng loạt")
            .onAppear {
                customStartTime = Date()
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Vào ca (\(selectedIds.count))") {
                        let startTime: Date? = checkInTimeMode == .custom
                            ? anchoredStartTime(for: .today(), pickerTime: customStartTime)
                            : nil
                        let res = store.bulkCheckIn(
                            workerIds: Array(selectedIds),
                            equipmentByWorker: equipmentByWorker,
                            siteId: selectedSiteId,
                            startTime: startTime
                        )
                        if res.failures.isEmpty { dismiss() }
                    }
                    .disabled(!allSelectedHaveEquipment)
                }
            }
        }
    }
}

struct BulkCheckOutSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let workDate: WorkDate
    @State private var selectedIds: Set<UUID> = []

    private var activeWorkers: [(worker: Worker, session: AttendanceSession)] {
        let activeSessions = store.db.sessions.filter { !$0.isDeleted && $0.state == .active }
        return activeSessions.compactMap { s in
            guard let w = store.worker(by: s.workerId), !w.isDeleted else { return nil }
            return (w, s)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("Khi kết thúc ca, toàn bộ mã máy đang gắn sẽ tự động được trả về kho sẵn sàng ngay lập tức.", systemImage: "arrow.uturn.left.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Color.blue)
                }
                Section("Đang làm việc (\(activeWorkers.count))") {
                    Button(selectedIds.count == activeWorkers.count ? "Bỏ chọn tất cả" : "Chọn tất cả") {
                        if selectedIds.count == activeWorkers.count { selectedIds.removeAll() }
                        else { selectedIds = Set(activeWorkers.map(\.worker.id)) }
                    }
                    ForEach(activeWorkers, id: \.worker.id) { item in
                        Button {
                            if selectedIds.contains(item.worker.id) { selectedIds.remove(item.worker.id) }
                            else { selectedIds.insert(item.worker.id) }
                        } label: {
                            HStack {
                                Image(systemName: selectedIds.contains(item.worker.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedIds.contains(item.worker.id) ? Color.accentColor : Color.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.worker.displayNameWithBirthYear)
                                        .foregroundStyle(Color.primary)
                                    if let code = store.equipment(by: item.session.equipmentId)?.code {
                                        Text("Trả máy \(code) · \(item.session.formattedRangeVietnamese)")
                                            .font(.caption)
                                            .foregroundStyle(Color.secondary)
                                    } else {
                                        Text("\(item.session.formattedRangeVietnamese) · Chưa gắn mã máy")
                                            .font(.caption)
                                            .foregroundStyle(Color.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Kết thúc & trả máy")
            .onAppear { selectedIds = Set(activeWorkers.map(\.worker.id)) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Kết thúc (\(selectedIds.count))") {
                        _ = store.bulkCheckOut(workerIds: Array(selectedIds))
                        dismiss()
                    }
                    .disabled(selectedIds.isEmpty)
                }
            }
        }
    }
}
