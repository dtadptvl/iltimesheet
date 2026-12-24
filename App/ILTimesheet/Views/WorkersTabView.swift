import SwiftUI
import ILTimesheetCore

struct WorkersTabView: View {
    @EnvironmentObject private var store: AppStore
    let onOpenSettings: () -> Void

    @State private var section: DirectorySection = .workers
    @State private var searchText = ""
    @State private var showAddWorker = false
    @State private var showAddEquipment = false
    @State private var newEquipmentCode = ""
    @State private var showAddSite = false
    @State private var newSiteName = ""
    @State private var showInactiveWorkers = false
    @State private var quickCheckInWorker: Worker? = nil
    @State private var checkoutTarget: (worker: Worker, session: AttendanceSession)? = nil

    enum DirectorySection: String, CaseIterable, Identifiable {
        case workers = "Nhân công"
        case equipment = "Mã máy"
        case sites = "Công trình"
        var id: String { rawValue }
    }

    private var workers: [Worker] {
        VietnameseSearch.searchWorkers(query: searchText, in: store.db.workers, includeInactive: showInactiveWorkers)
    }

    private var equipmentStatus: (available: [Equipment], occupied: [(equipment: Equipment, holder: Worker, session: AttendanceSession, assignment: EquipmentAssignment?)]) {
        AttendanceService.equipmentAvailability(in: store.db)
    }

    private var sites: [WorkSite] {
        VietnameseSearch.searchSites(query: searchText, in: store.db.sites)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: DSSpacing.md) {
                    sectionSelectorBar

                    switch section {
                    case .workers:
                        workersSection
                    case .equipment:
                        equipmentSection
                    case .sites:
                        sitesSection
                    }
                }
                .padding(.horizontal, DSSpacing.lg)
                .padding(.top, DSSpacing.sm)
                .padding(.bottom, DSSpacing.xl)
            }
            .background(DSColor.canvas)
            .navigationTitle("Nhân công")
            .searchable(text: $searchText, prompt: searchPrompt)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        switch section {
                        case .workers: showAddWorker = true
                        case .equipment: showAddEquipment = true
                        case .sites: showAddSite = true
                        }
                    } label: {
                        Label("Thêm", systemImage: "plus.circle.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                    .accessibilityLabel("Thêm mới")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    SyncToolbarButton(onOpenSettings: onOpenSettings)
                }
            }
            .sheet(isPresented: $showAddWorker) {
                WorkerEditorSheet(existing: nil)
                    .environmentObject(store)
            }
            .sheet(item: $quickCheckInWorker) { worker in
                ShiftCheckInSheet(
                    workDate: .today(),
                    initialShift: ShiftEngine.suggestedShift(schedules: store.db.shiftSchedules),
                    preselectedWorker: worker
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
            .alert("Thêm mã máy", isPresented: $showAddEquipment) {
                TextField("Mã máy (VD: IL43, IL-020)", text: $newEquipmentCode)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .onChange(of: newEquipmentCode) { _, newValue in
                        let upper = Equipment.uppercaseInput(newValue)
                        if upper != newValue { newEquipmentCode = upper }
                    }
                Button("Lưu") {
                    _ = store.findOrCreateEquipment(code: newEquipmentCode)
                    newEquipmentCode = ""
                }
                Button("Hủy", role: .cancel) { newEquipmentCode = "" }
            }
            .alert("Thêm công trình / khu vực", isPresented: $showAddSite) {
                TextField("Tên công trình", text: $newSiteName)
                Button("Lưu") {
                    _ = store.findOrCreateSite(name: newSiteName)
                    newSiteName = ""
                }
                Button("Hủy", role: .cancel) { newSiteName = "" }
            }
        }
    }

    private var sectionSelectorBar: some View {
        HStack(spacing: 4) {
            ForEach(DirectorySection.allCases) { sec in
                let isSelected = section == sec
                Button {
                    DSHaptics.selection()
                    section = sec
                } label: {
                    Text(sec.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isSelected ? .white : DSColor.inkPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 40)
                        .background(isSelected ? DSColor.primary : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(DSColor.border, lineWidth: 1))
    }

    private var searchPrompt: String {
        switch section {
        case .workers: return "Tìm tên hoặc năm sinh..."
        case .equipment: return "Tìm mã máy..."
        case .sites: return "Tìm công trình..."
        }
    }

    // MARK: - Workers Directory

    @ViewBuilder
    private var workersSection: some View {
        DSCard(padding: DSSpacing.md) {
            Toggle("Hiển thị nhân công đã ngừng hoạt động", isOn: $showInactiveWorkers)
                .font(.subheadline)
        }

        if workers.isEmpty {
            DSEmptyState(
                icon: "person.2.slash",
                title: "Chưa có nhân công",
                message: "Thêm nhân công vào danh bạ dùng lại để chấm công theo ca nhanh chóng.",
                actionTitle: "Thêm nhân công"
            ) {
                showAddWorker = true
            }
        } else {
            DSSectionHeader(title: "Danh bạ nhân công", trailingText: "\(workers.count) người")

            ForEach(workers) { worker in
                let activeSession = store.db.sessions.first(where: { !$0.isDeleted && $0.workerId == worker.id && $0.state == .active })
                let recentEqId = AttendanceService.preferredEquipmentIds(for: worker.id, in: store.db).first
                let recentEqCode = store.equipment(by: recentEqId)?.code

                DSCard(padding: DSSpacing.md) {
                    VStack(alignment: .leading, spacing: DSSpacing.sm) {
                        NavigationLink {
                            WorkerDetailView(workerId: worker.id)
                                .environmentObject(store)
                        } label: {
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(worker.displayNameWithBirthYear)
                                        .font(.headline)
                                        .foregroundStyle(DSColor.inkPrimary)
                                    if !worker.notes.isEmpty {
                                        Text(worker.notes)
                                            .font(.caption)
                                            .foregroundStyle(DSColor.inkSecondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                if let active = activeSession {
                                    let shName = ShiftEngine.resolvedShift(for: active, schedules: store.db.shiftSchedules)?.shortNameVietnamese
                                    DSStatusPill(text: shName.map { "Đang làm · \($0)" } ?? "Đang làm", icon: "circle.fill", tone: .active)
                                } else if !worker.isActive {
                                    DSStatusPill(text: "Ngừng", tone: .neutral)
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(DSColor.inkMuted)
                                }
                            }
                        }
                        .buttonStyle(.plain)

                        HStack(spacing: DSSpacing.sm) {
                            if let active = activeSession {
                                if let eqCode = store.equipment(by: active.equipmentId)?.code {
                                    DSStatusPill(text: "Máy \(eqCode)", icon: "wrench.and.screwdriver.fill", tone: .completed)
                                } else {
                                    DSStatusPill(text: "Thiếu mã máy", tone: .warning)
                                }
                                Text("Từ \(MinuteFormatter.formatClockColon(active.startMinute ?? 0))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(DSColor.inkSecondary)
                                Spacer()
                                Button("Ra ca") {
                                    checkoutTarget = (worker, active)
                                }
                                .buttonStyle(DSActionButtonStyle(variant: .compactDestructive))
                            } else {
                                if let recentEqCode {
                                    DSStatusPill(text: "Gần đây: \(recentEqCode)", tone: .neutral)
                                }
                                Spacer()
                                if worker.isActive {
                                    Button("Vào ca") {
                                        quickCheckInWorker = worker
                                    }
                                    .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Equipment Directory

    @ViewBuilder
    private var equipmentSection: some View {
        let filteredOccupied = equipmentStatus.occupied.filter {
            searchText.isEmpty ||
            VietnameseSearch.matches(query: searchText, target: "\($0.equipment.code) \($0.holder.fullName)")
        }
        let filteredAvailable = VietnameseSearch.searchEquipment(query: searchText, in: equipmentStatus.available)

        HStack(spacing: DSSpacing.sm) {
            DSMetricTile(title: "Sẵn sàng", value: "\(equipmentStatus.available.count)", tone: .active)
            DSMetricTile(title: "Đang sử dụng", value: "\(equipmentStatus.occupied.count)", tone: equipmentStatus.occupied.isEmpty ? .neutral : .completed)
        }

        DSSectionHeader(title: "Đang sử dụng trong ca", trailingText: "\(filteredOccupied.count)")
        if filteredOccupied.isEmpty {
            DSCard(padding: DSSpacing.md) {
                Text("Không có máy nào đang bận.")
                    .font(.subheadline)
                    .foregroundStyle(DSColor.inkSecondary)
            }
        } else {
            ForEach(filteredOccupied, id: \.equipment.id) { item in
                DSCard(padding: DSSpacing.md, borderColor: DSColor.primary.opacity(0.3)) {
                    HStack(spacing: DSSpacing.md) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.equipment.code)
                                .font(.headline.monospacedDigit())
                                .foregroundStyle(DSColor.inkPrimary)
                            Text("\(item.holder.displayNameWithBirthYear) · \(item.session.formattedRangeVietnamese)")
                                .font(.caption)
                                .foregroundStyle(DSColor.inkSecondary)
                        }
                        Spacer()
                        Button("Trả máy & ra") {
                            checkoutTarget = (item.holder, item.session)
                        }
                        .buttonStyle(DSActionButtonStyle(variant: .compactDestructive))
                    }
                }
            }
        }

        DSSectionHeader(title: "Sẵn sàng giao máy", trailingText: "\(filteredAvailable.count)")
        if filteredAvailable.isEmpty {
            DSEmptyState(
                icon: "wrench.and.screwdriver",
                title: "Chưa có mã máy sẵn sàng",
                message: "Thêm mã máy mới để sẵn sàng giao khi chấm công vào ca.",
                actionTitle: "Thêm mã máy"
            ) {
                showAddEquipment = true
            }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 10)], spacing: 10) {
                ForEach(filteredAvailable) { eq in
                    DSCard(padding: DSSpacing.md) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(eq.code)
                                .font(.headline.monospacedDigit())
                                .foregroundStyle(DSColor.inkPrimary)
                            DSStatusPill(text: "Sẵn sàng", icon: "checkmark", tone: .active)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Work Sites Directory

    @ViewBuilder
    private var sitesSection: some View {
        if sites.isEmpty {
            DSEmptyState(
                icon: "building.2",
                title: "Chưa có công trình",
                message: "Thêm tên công trình hoặc khu vực để lọc chấm công và báo cáo.",
                actionTitle: "Thêm công trình"
            ) {
                showAddSite = true
            }
        } else {
            DSSectionHeader(title: "Danh sách công trình", trailingText: "\(sites.count)")
            ForEach(sites) { site in
                DSCard(padding: DSSpacing.md) {
                    HStack {
                        Image(systemName: "building.2.fill")
                            .foregroundStyle(DSColor.primaryText)
                            .accessibilityHidden(true)
                        Text(site.name)
                            .font(.headline)
                            .foregroundStyle(DSColor.inkPrimary)
                        Spacer()
                    }
                }
            }
        }
    }
}

struct WorkerEditorSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let existing: Worker?
    @State private var fullName: String
    @State private var birthYearText: String
    @State private var notes: String
    @State private var isActive: Bool
    @State private var duplicateWarnings: [Worker] = []
    @State private var showDuplicateAlert = false

    init(existing: Worker?) {
        self.existing = existing
        _fullName = State(initialValue: existing?.fullName ?? "")
        _birthYearText = State(initialValue: existing?.birthYear.map(String.init) ?? "")
        _notes = State(initialValue: existing?.notes ?? "")
        _isActive = State(initialValue: existing?.isActive ?? true)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Thông tin nhân công") {
                    TextField("Họ và tên", text: $fullName)
                        .textInputAutocapitalization(.words)
                        .onChange(of: fullName) { oldValue, newValue in
                            let normalized = VietnameseSearch.normalizePastedWorkerName(oldValue: oldValue, newValue: newValue)
                            if normalized != newValue { fullName = normalized }
                        }
                    TextField("Năm sinh (VD: 1966)", text: $birthYearText)
                        .keyboardType(.numberPad)
                    TextField("Ghi chú (tùy chọn)", text: $notes)
                    if existing != nil {
                        Toggle("Đang hoạt động", isOn: $isActive)
                    }
                }
            }
            .navigationTitle(existing == nil ? "Thêm nhân công" : "Sửa nhân công")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") { save(forceDuplicate: false) }
                        .disabled(fullName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .alert("Cảnh báo có thể trùng hồ sơ", isPresented: $showDuplicateAlert) {
                Button("Vẫn lưu") { save(forceDuplicate: true) }
                Button("Kiểm tra lại", role: .cancel) {}
            } message: {
                let list = duplicateWarnings.map(\.displayNameWithBirthYear).joined(separator: ", ")
                Text("Trong danh bạ đã có: \(list). Nếu đây là người khác trùng tên/năm sinh, bạn vẫn có thể lưu.")
            }
        }
    }

    private func save(forceDuplicate: Bool) {
        let year = Int(birthYearText.trimmingCharacters(in: .whitespaces))
        if !forceDuplicate {
            let dups = VietnameseSearch.potentialDuplicates(
                fullName: fullName,
                birthYear: year,
                excludingId: existing?.id,
                in: store.db.workers
            )
            if !dups.isEmpty {
                duplicateWarnings = dups
                showDuplicateAlert = true
                return
            }
        }

        if let existing {
            if store.updateWorker(id: existing.id, fullName: fullName, birthYear: year, notes: notes, isActive: isActive) {
                DSHaptics.success()
                dismiss()
            }
        } else {
            if store.createWorker(fullName: fullName, birthYear: year, notes: notes) != nil {
                DSHaptics.success()
                store.showToast("Đã thêm nhân công")
                dismiss()
            }
        }
    }
}

struct WorkerDetailView: View {
    @EnvironmentObject private var store: AppStore
    let workerId: UUID
    @State private var showEdit = false
    @State private var showQuickCheckIn = false
    @State private var editAttendanceDate: WorkDate? = nil
    @State private var checkoutSession: AttendanceSession? = nil

    private var worker: Worker? { store.worker(by: workerId) }

    private var activeSession: AttendanceSession? {
        store.db.sessions.first(where: { !$0.isDeleted && $0.workerId == workerId && $0.state == .active })
    }

    private var workerSessionsByDate: [(date: WorkDate, summary: DailyAttendanceSummary)] {
        let sessions = store.db.sessions.filter { !$0.isDeleted && $0.workerId == workerId }
        let dates = Array(Set(sessions.map(\.workDate))).sorted(by: >)
        return dates.map { d in
            (d, PayrollEngine.dailySummary(workerId: workerId, date: d, sessions: sessions, rules: store.db.payrollRules))
        }
    }

    private var equipmentHistory: [EquipmentAssignment] {
        store.db.equipmentAssignments
            .filter { $0.deletedAt == nil && $0.workerId == workerId }
            .sorted { $0.assignedAt > $1.assignedAt }
    }

    private var paymentHistory: [PaymentRecord] {
        store.db.payments
            .filter { $0.workerId == workerId }
            .sorted { $0.paidAt > $1.paidAt }
    }

    var body: some View {
        ScrollView {
            if let worker {
                LazyVStack(spacing: DSSpacing.md) {
                    // Profile Summary & Quick Action Card
                    DSCard {
                        VStack(alignment: .leading, spacing: DSSpacing.md) {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(worker.displayNameWithBirthYear)
                                        .font(.title3.bold())
                                        .foregroundStyle(DSColor.inkPrimary)
                                    if !worker.notes.isEmpty {
                                        Text(worker.notes)
                                            .font(.subheadline)
                                            .foregroundStyle(DSColor.inkSecondary)
                                    }
                                }
                                Spacer()
                                if activeSession != nil {
                                    DSStatusPill(text: "Đang làm", icon: "circle.fill", tone: .active)
                                } else {
                                    DSStatusPill(text: worker.isActive ? "Đang hoạt động" : "Ngừng", tone: worker.isActive ? .completed : .neutral)
                                }
                            }

                            HStack(spacing: DSSpacing.sm) {
                                if let active = activeSession {
                                    Button {
                                        checkoutSession = active
                                    } label: {
                                        Label("Trả máy & ra ca", systemImage: "stop.circle.fill")
                                    }
                                    .buttonStyle(DSActionButtonStyle(variant: .destructive))
                                } else if worker.isActive {
                                    Button {
                                        showQuickCheckIn = true
                                    } label: {
                                        Label("Vào ca ngay", systemImage: "play.circle.fill")
                                    }
                                    .buttonStyle(DSActionButtonStyle(variant: .primary))
                                }

                                Button("Sửa chấm công hôm nay") {
                                    editAttendanceDate = .today()
                                }
                                .buttonStyle(DSActionButtonStyle(variant: .secondary))
                            }
                        }
                    }

                    // Shift-Grouped Attendance History
                    DSSectionHeader(title: "Lịch sử chấm công theo ca", trailingText: "\(workerSessionsByDate.count) ngày")
                    if workerSessionsByDate.isEmpty {
                        DSCard(padding: DSSpacing.md) {
                            Text("Chưa có dữ liệu chấm công.")
                                .font(.subheadline)
                                .foregroundStyle(DSColor.inkSecondary)
                        }
                    } else {
                        ForEach(workerSessionsByDate.prefix(30), id: \.date) { item in
                            DSCard(padding: DSSpacing.md) {
                                VStack(alignment: .leading, spacing: DSSpacing.xs) {
                                    HStack {
                                        Text("\(item.date.weekdayVietnamese), \(item.date.displayDDMMYYYY)")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(DSColor.inkPrimary)
                                        Spacer()
                                        Text(CurrencyFormatter.formatVND(item.summary.dailyWageVND))
                                            .font(.subheadline.bold().monospacedDigit())
                                            .foregroundStyle(DSColor.primaryText)
                                    }

                                    ForEach(WorkShift.allCases) { sh in
                                        let shSessions = item.summary.sessions.filter { ShiftEngine.resolvedShift(for: $0, schedules: store.db.shiftSchedules) == sh }
                                        if !shSessions.isEmpty {
                                            HStack(spacing: 6) {
                                                Text(sh.shortNameVietnamese)
                                                    .font(.caption.weight(.bold))
                                                    .foregroundStyle(sh == .evening ? DSColor.evening : DSColor.primaryText)
                                                    .frame(width: 44, alignment: .leading)
                                                Text(SessionTextParser.formatSessions(shSessions))
                                                    .font(.caption.monospacedDigit())
                                                    .foregroundStyle(DSColor.inkPrimary)
                                            }
                                        }
                                    }
                                    let unclassified = item.summary.sessions.filter { ShiftEngine.resolvedShift(for: $0, schedules: store.db.shiftSchedules) == nil }
                                    if !unclassified.isEmpty {
                                        HStack(spacing: 6) {
                                            Text("Khác")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(DSColor.warning)
                                                .frame(width: 44, alignment: .leading)
                                            Text(SessionTextParser.formatSessions(unclassified))
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(DSColor.inkPrimary)
                                        }
                                    }

                                    HStack {
                                        Text("Tổng: \(MinuteFormatter.formatDurationCompact(item.summary.totalCompletedMinutes))")
                                            .font(.caption.weight(.medium).monospacedDigit())
                                            .foregroundStyle(DSColor.inkSecondary)
                                        let eqCodes = Array(Set(item.summary.sessions.compactMap { store.equipment(by: $0.equipmentId)?.code })).sorted()
                                        if !eqCodes.isEmpty {
                                            Text("· Máy \(eqCodes.joined(separator: ", "))")
                                                .font(.caption)
                                                .foregroundStyle(DSColor.primaryText)
                                        }
                                        Spacer()
                                        Button("Chỉnh sửa") {
                                            editAttendanceDate = item.date
                                        }
                                        .font(.caption.weight(.semibold))
                                    }
                                }
                            }
                        }
                    }

                    // Equipment History
                    if !equipmentHistory.isEmpty {
                        DSSectionHeader(title: "Lịch sử nhận/trả máy", trailingText: "\(equipmentHistory.count)")
                        DSCard(padding: DSSpacing.md) {
                            VStack(spacing: DSSpacing.sm) {
                                ForEach(equipmentHistory.prefix(15)) { a in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(store.equipment(by: a.equipmentId)?.code ?? "Mã máy")
                                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                            Text("Ngày \(a.workDate.displayDDMMYYYY)")
                                                .font(.caption)
                                                .foregroundStyle(DSColor.inkSecondary)
                                        }
                                        Spacer()
                                        DSStatusPill(text: a.isActiveCustody ? "Đang dùng" : "Đã trả", tone: a.isActiveCustody ? .active : .neutral)
                                    }
                                }
                            }
                        }
                    }

                    // Payment History
                    if !paymentHistory.isEmpty {
                        DSSectionHeader(title: "Lịch sử trả lương", trailingText: "\(paymentHistory.count)")
                        DSCard(padding: DSSpacing.md) {
                            VStack(spacing: DSSpacing.sm) {
                                ForEach(paymentHistory.prefix(15)) { p in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("Tuần \(p.weekStart.displayDDMMYYYY)")
                                                .font(.subheadline.weight(.semibold))
                                            Text(p.paidAt.formatted(date: .numeric, time: .shortened))
                                                .font(.caption)
                                                .foregroundStyle(DSColor.inkSecondary)
                                        }
                                        Spacer()
                                        Text(CurrencyFormatter.formatVND(p.amountVND))
                                            .font(.subheadline.bold().monospacedDigit())
                                            .strikethrough(p.isVoided)
                                            .foregroundStyle(p.isVoided ? DSColor.inkMuted : DSColor.success)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(DSSpacing.lg)
            }
        }
        .background(DSColor.canvas)
        .navigationTitle(worker?.fullName ?? "Hồ sơ")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Sửa hồ sơ") { showEdit = true }
            }
        }
        .sheet(isPresented: $showEdit) {
            if let worker {
                WorkerEditorSheet(existing: worker)
                    .environmentObject(store)
            }
        }
        .sheet(isPresented: $showQuickCheckIn) {
            if let worker {
                ShiftCheckInSheet(
                    workDate: .today(),
                    initialShift: ShiftEngine.suggestedShift(schedules: store.db.shiftSchedules),
                    preselectedWorker: worker
                )
                .environmentObject(store)
            }
        }
        .sheet(item: $checkoutSession) { session in
            if let worker {
                ShiftCheckOutSheet(worker: worker, session: session)
                    .environmentObject(store)
            }
        }
        .sheet(item: Binding(
            get: { editAttendanceDate.map { DateBox(date: $0) } },
            set: { editAttendanceDate = $0?.date }
        )) { box in
            if let worker {
                EditDayAttendanceSheet(worker: worker, workDate: box.date)
                    .environmentObject(store)
            }
        }
    }
}

private struct DateBox: Identifiable {
    let date: WorkDate
    var id: String { date.isoString }
}
