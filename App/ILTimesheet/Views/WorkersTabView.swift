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
            VStack(spacing: 0) {
                Picker("Danh mục", selection: $section) {
                    ForEach(DirectorySection.allCases) { sec in
                        Text(sec.rawValue).tag(sec)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                switch section {
                case .workers:
                    workersList
                case .equipment:
                    equipmentList
                case .sites:
                    sitesList
                }
            }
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
                        Image(systemName: "plus")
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
            .alert("Thêm mã máy", isPresented: $showAddEquipment) {
                TextField("Mã máy (VD: IL-001, M01)", text: $newEquipmentCode)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .onChange(of: newEquipmentCode) { _, newValue in
                        let upper = Equipment.uppercaseInput(newValue)
                        if upper != newValue {
                            newEquipmentCode = upper
                        }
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

    private var searchPrompt: String {
        switch section {
        case .workers: return "Tìm tên hoặc năm sinh..."
        case .equipment: return "Tìm mã máy..."
        case .sites: return "Tìm công trình..."
        }
    }

    private var workersList: some View {
        List {
            Section {
                Toggle("Hiển thị nhân công đã ngừng hoạt động", isOn: $showInactiveWorkers)
                    .font(.subheadline)
            }

            if workers.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("Chưa có nhân công", systemImage: "person.2.slash")
                    } description: {
                        Text("Nhấn dấu + để thêm nhân công vào danh bạ dùng lại.")
                    } actions: {
                        Button("Thêm nhân công") { showAddWorker = true }
                            .buttonStyle(.borderedProminent)
                    }
                }
            } else {
                Section("Danh bạ (\(workers.count))") {
                    ForEach(workers) { worker in
                        NavigationLink {
                            WorkerDetailView(workerId: worker.id)
                                .environmentObject(store)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(worker.displayNameWithBirthYear)
                                        .font(.headline)
                                    if let activeSession = store.db.sessions.first(where: { !$0.isDeleted && $0.workerId == worker.id && $0.state == .active }) {
                                        if let eqCode = store.equipment(by: activeSession.equipmentId)?.code {
                                            Text("Đang làm · máy \(eqCode)")
                                                .font(.caption)
                                                .foregroundStyle(Color.green)
                                        } else {
                                            Text("Đang làm · \(activeSession.formattedRangeVietnamese)")
                                                .font(.caption)
                                                .foregroundStyle(Color.green)
                                        }
                                    } else if !worker.notes.isEmpty {
                                        Text(worker.notes)
                                            .font(.caption)
                                            .foregroundStyle(Color.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                if !worker.isActive {
                                    StatusBadge(text: "Ngừng", color: .secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var equipmentList: some View {
        let filteredOccupied = equipmentStatus.occupied.filter {
            searchText.isEmpty ||
            VietnameseSearch.matches(query: searchText, target: "\($0.equipment.code) \($0.holder.fullName)")
        }
        let filteredAvailable = VietnameseSearch.searchEquipment(query: searchText, in: equipmentStatus.available)

        return List {
            Section("Đang sử dụng trong ca (\(filteredOccupied.count))") {
                if filteredOccupied.isEmpty {
                    Text("Không có máy nào đang bận.")
                        .foregroundStyle(Color.secondary)
                        .font(.subheadline)
                } else {
                    ForEach(filteredOccupied, id: \.equipment.id) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.equipment.code)
                                    .font(.headline)
                                Text("\(item.holder.displayNameWithBirthYear) · \(item.session.formattedRangeVietnamese)")
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
                            }
                            Spacer()
                            Button("Kết thúc & trả máy") {
                                _ = store.endSession(sessionId: item.session.id)
                            }
                            .buttonStyle(.bordered)
                            .tint(.red)
                            .controlSize(.small)
                        }
                    }
                }
            }

            Section("Sẵn sàng giao máy (\(filteredAvailable.count))") {
                if filteredAvailable.isEmpty {
                    Text("Chưa có mã máy sẵn sàng. Nhấn + để thêm.")
                        .foregroundStyle(Color.secondary)
                        .font(.subheadline)
                } else {
                    ForEach(filteredAvailable) { eq in
                        HStack {
                            Text(eq.code)
                                .font(.headline)
                            Spacer()
                            StatusBadge(text: "Sẵn sàng", color: .green)
                        }
                    }
                }
            }
        }
    }

    private var sitesList: some View {
        List {
            if sites.isEmpty {
                ContentUnavailableView {
                    Label("Chưa có công trình", systemImage: "building.2")
                } description: {
                    Text("Thêm tên công trình / khu vực để lọc chấm công và báo cáo.")
                } actions: {
                    Button("Thêm công trình") { showAddSite = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                Section("Danh sách công trình (\(sites.count))") {
                    ForEach(sites) { site in
                        Text(site.name)
                            .font(.headline)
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
                            if normalized != newValue {
                                fullName = normalized
                            }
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
                dismiss()
            }
        } else {
            if store.createWorker(fullName: fullName, birthYear: year, notes: notes) != nil {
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

    private var worker: Worker? {
        store.worker(by: workerId)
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
        List {
            if let worker {
                profileSection(worker)
                attendanceHistorySection
                equipmentHistorySection
                paymentHistorySection
            }
        }
        .navigationTitle(worker?.displayNameWithBirthYear ?? "Nhân công")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Sửa") { showEdit = true }
            }
        }
        .sheet(isPresented: $showEdit) {
            if let worker {
                WorkerEditorSheet(existing: worker)
                    .environmentObject(store)
            }
        }
    }

    @ViewBuilder
    private func profileSection(_ worker: Worker) -> some View {
        Section("Hồ sơ") {
            LabeledContent("Họ và tên", value: worker.fullName)
            LabeledContent("Năm sinh", value: worker.birthYear.map(String.init) ?? "Chưa nhập")
            if !worker.notes.isEmpty {
                LabeledContent("Ghi chú", value: worker.notes)
            }
            LabeledContent("Trạng thái", value: worker.isActive ? "Đang hoạt động" : "Ngừng hoạt động")
        }
    }

    @ViewBuilder
    private var attendanceHistorySection: some View {
        let items = Array(workerSessionsByDate.prefix(30))
        Section("Lịch sử chấm công (\(workerSessionsByDate.count) ngày)") {
            if items.isEmpty {
                Text("Chưa có dữ liệu chấm công.")
                    .foregroundStyle(Color.secondary)
            } else {
                ForEach(items, id: \.date) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(item.date.weekdayVietnamese), \(item.date.displayDDMMYYYY)")
                                .font(.subheadline.weight(.semibold))
                            Text(SessionTextParser.formatSessions(item.summary.sessions))
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                            let eqCodes = Array(Set(item.summary.sessions.compactMap { store.equipment(by: $0.equipmentId)?.code })).sorted()
                            if !eqCodes.isEmpty {
                                Text("Máy: \(eqCodes.joined(separator: ", "))")
                                    .font(.caption2)
                                    .foregroundStyle(Color.blue)
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(MinuteFormatter.formatDurationCompact(item.summary.totalCompletedMinutes))
                                .font(.caption.weight(.medium))
                            Text(CurrencyFormatter.formatVND(item.summary.dailyWageVND))
                                .font(.subheadline.bold())
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var equipmentHistorySection: some View {
        let items = Array(equipmentHistory.prefix(20))
        Section("Lịch sử nhận/trả máy (\(equipmentHistory.count))") {
            if items.isEmpty {
                Text("Chưa có lịch sử nhận máy.")
                    .foregroundStyle(Color.secondary)
            } else {
                ForEach(items) { a in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.equipment(by: a.equipmentId)?.code ?? "Mã máy")
                                .font(.subheadline.weight(.semibold))
                            Text("Ngày \(a.workDate.displayDDMMYYYY)")
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                        }
                        Spacer()
                        Text(a.isActiveCustody ? "Đang dùng" : "Đã trả")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(a.isActiveCustody ? Color.green : Color.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var paymentHistorySection: some View {
        let items = Array(paymentHistory.prefix(20))
        Section("Lịch sử trả lương (\(paymentHistory.count))") {
            if items.isEmpty {
                Text("Chưa có bản ghi thanh toán.")
                    .foregroundStyle(Color.secondary)
            } else {
                ForEach(items) { p in
                    paymentRow(p)
                }
            }
        }
    }

    @ViewBuilder
    private func paymentRow(_ p: PaymentRecord) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Tuần \(p.weekStart.displayDDMMYYYY)")
                    .font(.subheadline.weight(.semibold))
                Text(p.paidAt.formatted(date: .numeric, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                if !p.note.isEmpty {
                    Text(p.note).font(.caption2).foregroundStyle(Color.secondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing) {
                Text(CurrencyFormatter.formatVND(p.amountVND))
                    .font(.subheadline.bold())
                    .strikethrough(p.isVoided)
                    .foregroundStyle(p.isVoided ? Color.secondary : Color.green)
                if p.isVoided {
                    Text("Đã hủy").font(.caption2).foregroundStyle(Color.red)
                }
            }
        }
    }
}
