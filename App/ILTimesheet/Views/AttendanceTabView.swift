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
    @State private var endSessionTarget: AttendanceSession? = nil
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

        // Show incomplete and active workers at top for immediate operational visibility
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
                // Date Navigation & Daily Summary Card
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
                                    .foregroundStyle(.orange)
                                Text("Có \(incompleteCount) nhân công thiếu mốc giờ trong ngày này.")
                                    .font(.caption.weight(.medium))
                                Spacer()
                            }
                            .padding(8)
                            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                        }

                        // Fast one-handed action buttons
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

                // Filters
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

                // Daily Worker Rows
                if dayEntries.isEmpty {
                    Section {
                        ContentUnavailableView {
                            Label("Chưa có chấm công", systemImage: "clock.badge.questionmark")
                        } description: {
                            Text("Nhấn \"Chấm công\" để bắt đầu ca làm hoặc nhập giờ làm cho ngày \(store.selectedDate.displayDDMMYYYY).")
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
                                equipmentLabel: equipmentLabel(for: entry.worker.id, sessions: entry.summary.sessions),
                                siteLabel: siteLabel(for: entry.summary.sessions),
                                onEdit: { editingWorker = entry.worker },
                                onStartResume: {
                                    _ = store.startSession(workerId: entry.worker.id, siteId: selectedSiteId)
                                },
                                onEndActive: { session in
                                    endSessionTarget = session
                                }
                            )
                        }
                    }
                }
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
                "Kết thúc phiên làm việc",
                isPresented: Binding(
                    get: { endSessionTarget != nil },
                    set: { if !$0 { endSessionTarget = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = endSessionTarget {
                    Button("Tạm nghỉ (giữ nguyên mã máy)") {
                        _ = store.endSession(sessionId: target.id, returnEquipment: false)
                        endSessionTarget = nil
                    }
                    Button("Kết thúc & thu hồi mã máy") {
                        _ = store.endSession(sessionId: target.id, returnEquipment: true)
                        endSessionTarget = nil
                    }
                    Button("Hủy", role: .cancel) { endSessionTarget = nil }
                }
            } message: {
                Text("Bạn muốn tạm nghỉ (nhân công vẫn giữ máy) hay kết thúc và thu hồi máy về kho sẵn sàng?")
            }
        }
    }

    private func equipmentLabel(for workerId: UUID, sessions: [AttendanceSession]) -> String? {
        var codes: [String] = []
        for a in AttendanceService.activeAssignments(forWorker: workerId, in: store.db) {
            if let code = store.equipment(by: a.equipmentId)?.code, !codes.contains(code) {
                codes.append(code)
            }
        }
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
                .foregroundStyle(.secondary)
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
    let siteLabel: String?
    let onEdit: () -> Void
    let onStartResume: () -> Void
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
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.blue.opacity(0.12), in: Capsule())
                } else {
                    Text("Chưa gán máy")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let site = siteLabel {
                    Label(site, systemImage: "building.2")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            // Session list text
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
                        Label("Kết thúc", systemImage: "stop.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                } else if summary.workDate == .today() {
                    Button {
                        onStartResume()
                    } label: {
                        Label("Tiếp tục", systemImage: "play.circle.fill")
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
                    .foregroundStyle(.orange)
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

// MARK: - Add Attendance Sheet (Multi-worker, Diacritic-Insensitive, Inline Create Worker/Equipment/Site)

struct AddAttendanceSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let workDate: WorkDate

    @State private var workerQuery = ""
    @State private var selectedWorkerIds: Set<UUID> = []
    @State private var mode: EntryMode = .realtime
    @State private var manualText = "7h-11h30, 13h-17h"
    @State private var selectedEquipmentId: UUID? = nil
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

    private var preferredEquipment: [Equipment] {
        let preferredIds = selectedWorkerIds.count == 1
            ? AttendanceService.preferredEquipmentIds(for: selectedWorkerIds.first!, in: store.db)
            : []
        return VietnameseSearch.searchEquipment(query: "", in: store.db.equipment, preferredEquipmentIds: preferredIds)
    }

    private var parsePreview: SessionParseResult {
        SessionTextParser.parse(manualText)
    }

    var body: some View {
        NavigationStack {
            Form {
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
                        }
                    }

                    if mode == .manual {
                        TextField("Ví dụ: 6h-9h30, 10h-11h, 11h30-12h15", text: $manualText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        if !manualText.trimmingCharacters(in: .whitespaces).isEmpty {
                            if !parsePreview.errors.isEmpty {
                                Text(parsePreview.errors.joined(separator: "\n"))
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            } else {
                                let mins = parsePreview.totalCompletedMinutes
                                let wage = PayrollEngine.dailyWageVND(
                                    totalMinutes: mins,
                                    rule: PayrollEngine.rule(for: workDate, rules: store.db.payrollRules)
                                )
                                HStack {
                                    Text("\(parsePreview.tokens.count) phiên · \(MinuteFormatter.formatDurationCompact(mins))")
                                    Spacer()
                                    Text(CurrencyFormatter.formatVND(wage))
                                        .bold()
                                        .foregroundStyle(Color.accentColor)
                                }
                                .font(.caption)
                            }
                        }
                    }
                }

                Section("Mã máy & Công trình (tùy chọn)") {
                    HStack {
                        TextField("Nhập mã máy mới (VD: M01)", text: $newEquipmentCode)
                            .textInputAutocapitalization(.characters)
                        Button("Thêm") {
                            if let eq = store.findOrCreateEquipment(code: newEquipmentCode) {
                                selectedEquipmentId = eq.id
                                newEquipmentCode = ""
                            }
                        }
                        .disabled(newEquipmentCode.trimmingCharacters(in: .whitespaces).isEmpty)
                    }

                    if !preferredEquipment.isEmpty {
                        Picker("Chọn mã máy", selection: $selectedEquipmentId) {
                            Text("Không chọn").tag(UUID?.none)
                            ForEach(preferredEquipment) { eq in
                                let holder = AttendanceService.activeAssignment(forEquipment: eq.id, in: store.db)
                                    .flatMap { store.worker(by: $0.workerId)?.fullName }
                                Text(holder == nil ? eq.code : "\(eq.code) (đang giữ: \(holder!))")
                                    .tag(UUID?.some(eq.id))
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
                        Button {
                            if selectedWorkerIds.contains(worker.id) {
                                selectedWorkerIds.remove(worker.id)
                            } else {
                                selectedWorkerIds.insert(worker.id)
                            }
                        } label: {
                            HStack {
                                Image(systemName: selectedWorkerIds.contains(worker.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedWorkerIds.contains(worker.id) ? Color.accentColor : Color.secondary)
                                Text(worker.displayNameWithBirthYear)
                                    .foregroundStyle(.primary)
                                Spacer()
                            }
                        }
                    }
                } header: {
                    Text("Chọn nhân công (\(selectedWorkerIds.count) đã chọn)")
                }
            }
            .navigationTitle("Chấm công")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") { submit() }
                        .disabled(selectedWorkerIds.isEmpty)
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
            var eqMap: [UUID: UUID] = [:]
            if let eqId = selectedEquipmentId, ids.count == 1 {
                eqMap[ids[0]] = eqId
            }
            _ = store.bulkCheckIn(workerIds: ids, siteId: selectedSiteId, equipmentByWorker: eqMap)
            dismiss()
        } else {
            var allOk = true
            for workerId in ids {
                let ok = store.saveDaySessionsFromText(
                    workerId: workerId,
                    workDate: workDate,
                    text: manualText,
                    equipmentId: selectedEquipmentId,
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
    @State private var selectedEquipmentId: UUID? = nil
    @State private var selectedSiteId: UUID? = nil

    // Add single structured session controls
    @State private var showStructuredAdd = false
    @State private var structStart = Date()
    @State private var structEnd = Date()
    @State private var structOvernight = false

    private var summary: DailyAttendanceSummary {
        PayrollEngine.dailySummary(
            workerId: worker.id,
            date: workDate,
            sessions: store.db.sessions,
            rules: store.db.payrollRules
        )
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

                Section("Nhập nhanh cả ngày (dạng văn bản)") {
                    TextField("VD: 6h-9h30, 10h-11h, 11h30-12h15", text: $quickText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Picker("Mã máy", selection: $selectedEquipmentId) {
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

                    Button("Lưu theo chuỗi giờ") {
                        if store.saveDaySessionsFromText(
                            workerId: worker.id,
                            workDate: workDate,
                            text: quickText,
                            equipmentId: selectedEquipmentId,
                            siteId: selectedSiteId,
                            allowIncomplete: true
                        ) {
                            syncFieldsFromCurrentSummary()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }

                Section("Chi tiết từng phiên (chỉnh có cấu trúc)") {
                    ForEach(summary.sessions) { session in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(session.formattedRangeVietnamese)
                                    .font(.subheadline.weight(.semibold))
                                HStack(spacing: 8) {
                                    if let dur = session.durationMinutes {
                                        Text(MinuteFormatter.formatDurationCompact(dur))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    if let eq = store.equipment(by: session.equipmentId)?.code {
                                        Text("Máy: \(eq)")
                                            .font(.caption)
                                            .foregroundStyle(.blue)
                                    }
                                    if let issue = session.validationIssue {
                                        Text(issue)
                                            .font(.caption)
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }
                            Spacer()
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
                        Label("Thêm phiên bằng bộ chọn giờ", systemImage: "plus.circle")
                    }

                    if showStructuredAdd {
                        DatePicker("Giờ vào", selection: $structStart, displayedComponents: .hourAndMinute)
                        DatePicker("Giờ ra", selection: $structEnd, displayedComponents: .hourAndMinute)
                        Toggle("Làm qua nửa đêm (+1 ngày)", isOn: $structOvernight)
                        Button("Thêm phiên này") {
                            let sMin = MinuteFormatter.minuteOfDay(from: structStart)
                            let eMin = MinuteFormatter.minuteOfDay(from: structEnd)
                            if store.upsertStructuredSession(
                                workerId: worker.id,
                                workDate: workDate,
                                startMinute: sMin,
                                endMinute: eMin,
                                crossesMidnight: structOvernight,
                                equipmentId: selectedEquipmentId,
                                siteId: selectedSiteId
                            ) {
                                showStructuredAdd = false
                                syncFieldsFromCurrentSummary()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                if !workerDayAuditEvents.isEmpty {
                    Section("Lịch sử chỉnh sửa (\(workerDayAuditEvents.count))") {
                        ForEach(workerDayAuditEvents.prefix(10)) { ev in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ev.summary)
                                    .font(.caption.weight(.medium))
                                Text("\(ev.timestamp.formatted(date: .numeric, time: .shortened)) · \(ev.source.rawValue)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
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
            .onAppear {
                syncFieldsFromCurrentSummary()
                let base = workDate.toStartOfDayDate()
                structStart = base.addingTimeInterval(7 * 3600)
                structEnd = base.addingTimeInterval(11 * 3600)
            }
        }
    }

    private func syncFieldsFromCurrentSummary() {
        quickText = SessionTextParser.formatSessions(summary.sessions)
        selectedEquipmentId = summary.sessions.compactMap(\.equipmentId).first
        selectedSiteId = summary.sessions.compactMap(\.siteId).first
    }
}

// MARK: - Bulk Check-In & Check-Out Sheets

struct BulkCheckInSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var selectedIds: Set<UUID> = []
    @State private var selectedSiteId: UUID? = nil

    private var eligibleWorkers: [Worker] {
        let activeWorkerIds = Set(store.db.sessions.filter { !$0.isDeleted && $0.state == .active }.map(\.workerId))
        return VietnameseSearch.searchWorkers(query: query, in: store.db.workers)
            .filter { !activeWorkerIds.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Công trình (tùy chọn)") {
                    Picker("Công trình", selection: $selectedSiteId) {
                        Text("Không chọn").tag(UUID?.none)
                        ForEach(VietnameseSearch.searchSites(query: "", in: store.db.sites)) { site in
                            Text(site.name).tag(UUID?.some(site.id))
                        }
                    }
                }

                Section {
                    Button(selectedIds.count == eligibleWorkers.count ? "Bỏ chọn tất cả" : "Chọn tất cả (\(eligibleWorkers.count))") {
                        if selectedIds.count == eligibleWorkers.count {
                            selectedIds.removeAll()
                        } else {
                            selectedIds = Set(eligibleWorkers.map(\.id))
                        }
                    }
                    ForEach(eligibleWorkers) { worker in
                        Button {
                            if selectedIds.contains(worker.id) { selectedIds.remove(worker.id) }
                            else { selectedIds.insert(worker.id) }
                        } label: {
                            HStack {
                                Image(systemName: selectedIds.contains(worker.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedIds.contains(worker.id) ? Color.accentColor : Color.secondary)
                                Text(worker.displayNameWithBirthYear)
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                } header: {
                    Text("Nhân công sẵn sàng vào ca")
                }
            }
            .searchable(text: $query, prompt: "Tìm nhân công...")
            .navigationTitle("Vào ca hàng loạt")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Vào ca (\(selectedIds.count))") {
                        _ = store.bulkCheckIn(workerIds: Array(selectedIds), siteId: selectedSiteId)
                        dismiss()
                    }
                    .disabled(selectedIds.isEmpty)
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
    @State private var returnEquipment = false

    private var activeWorkers: [Worker] {
        let ids = Set(store.db.sessions.filter { !$0.isDeleted && $0.state == .active }.map(\.workerId))
        return store.db.workers.filter { !$0.isDeleted && ids.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Thu hồi mã máy khi kết thúc ca", isOn: $returnEquipment)
                }
                Section("Đang làm việc (\(activeWorkers.count))") {
                    Button(selectedIds.count == activeWorkers.count ? "Bỏ chọn tất cả" : "Chọn tất cả") {
                        if selectedIds.count == activeWorkers.count { selectedIds.removeAll() }
                        else { selectedIds = Set(activeWorkers.map(\.id)) }
                    }
                    ForEach(activeWorkers) { worker in
                        Button {
                            if selectedIds.contains(worker.id) { selectedIds.remove(worker.id) }
                            else { selectedIds.insert(worker.id) }
                        } label: {
                            HStack {
                                Image(systemName: selectedIds.contains(worker.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedIds.contains(worker.id) ? Color.accentColor : Color.secondary)
                                Text(worker.displayNameWithBirthYear)
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Kết thúc ca hàng loạt")
            .onAppear { selectedIds = Set(activeWorkers.map(\.id)) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Kết thúc (\(selectedIds.count))") {
                        _ = store.bulkCheckOut(workerIds: Array(selectedIds), returnEquipment: returnEquipment)
                        dismiss()
                    }
                    .disabled(selectedIds.isEmpty)
                }
            }
        }
    }
}
