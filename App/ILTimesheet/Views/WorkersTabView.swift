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
    @State private var showDeletedEquipment = false
    @State private var quickCheckInWorker: Worker? = nil
    @State private var checkoutTarget: (worker: Worker, session: AttendanceSession)? = nil
    @State private var workerPendingDelete: Worker? = nil
    @State private var equipmentPendingDelete: Equipment? = nil
    @State private var crossSiteEquipmentTransfer: (equipmentId: UUID, code: String, fromSiteName: String)? = nil

    enum DirectorySection: String, CaseIterable, Identifiable {
        case workers = "Nhân công"
        case equipment = "Mã máy"
        case sites = "Site"
        var id: String { rawValue }
    }

    private var activeSiteId: UUID? { store.resolvedDefaultSiteId }

    private var otherActiveSites: [WorkSite] {
        VietnameseSearch.searchSites(query: "", in: store.db.sites).filter { $0.id != activeSiteId }
    }

    private var workers: [Worker] {
        VietnameseSearch.searchWorkers(query: searchText, in: store.db.workers, includeInactive: showInactiveWorkers, siteId: activeSiteId)
    }

    private var unassignedWorkers: [Worker] {
        guard activeSiteId != nil else { return [] }
        let base = store.db.workers.filter { !$0.isDeleted && $0.isActive && $0.siteId == nil }.sorted(by: VietnameseSearch.compareWorkers)
        if searchText.isEmpty { return base }
        return base.filter { VietnameseSearch.matches(query: searchText, target: $0.searchableText) }
    }

    private var deletedWorkers: [Worker] {
        let base = store.db.workers.filter { $0.isDeleted }.sorted(by: VietnameseSearch.compareWorkers)
        if searchText.isEmpty { return base }
        return base.filter { VietnameseSearch.matches(query: searchText, target: $0.searchableText) }
    }

    private var unassignedEquipment: [Equipment] {
        guard activeSiteId != nil else { return [] }
        let base = store.db.equipment.filter { !$0.isDeleted && $0.isActive && $0.siteId == nil }.sorted(by: VietnameseSearch.compareEquipment)
        if searchText.isEmpty { return base }
        return base.filter { VietnameseSearch.matches(query: searchText, target: $0.code) }
    }

    private var deletedEquipment: [Equipment] {
        let base = store.db.equipment.filter { $0.isDeleted }.sorted(by: VietnameseSearch.compareEquipment)
        if searchText.isEmpty { return base }
        return base.filter { VietnameseSearch.matches(query: searchText, target: $0.code) }
    }

    private var equipmentStatus: (available: [Equipment], occupied: [(equipment: Equipment, holder: Worker, session: AttendanceSession, assignment: EquipmentAssignment?)]) {
        AttendanceService.equipmentAvailability(in: store.db, siteId: activeSiteId)
    }

    private var sites: [WorkSite] {
        VietnameseSearch.searchSites(query: searchText, in: store.db.sites)
    }

    var body: some View {
        NavigationStack {
            directoryScrollContent
                .background(DSColor.canvas)
                .navigationTitle("Nhân công")
                .searchable(text: $searchText, prompt: searchPrompt)
                .onChange(of: store.defaultSiteId) { _, _ in
                    searchText = ""
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        leadingToolbarItems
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
                .modifier(DirectoryDialogsModifier(
                    store: store,
                    activeSiteId: activeSiteId,
                    showAddEquipment: $showAddEquipment,
                    newEquipmentCode: $newEquipmentCode,
                    crossSiteEquipmentTransfer: $crossSiteEquipmentTransfer,
                    showAddSite: $showAddSite,
                    newSiteName: $newSiteName,
                    workerPendingDelete: $workerPendingDelete,
                    equipmentPendingDelete: $equipmentPendingDelete,
                    workerDeleteWarningMessage: workerDeleteWarningMessage
                ))
        }
    }

    private var directoryScrollContent: some View {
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
    }

    private var leadingToolbarItems: some View {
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
    }

    private func workerDeleteWarningMessage(for worker: Worker) -> String {
        var warnings: [String] = []
        if store.db.sessions.contains(where: { !$0.isDeleted && $0.workerId == worker.id && $0.state == .active }) {
            warnings.append("Nhân công đang có phiên làm việc mở (sẽ chuyển sang Chưa chốt giờ và trả khóa máy, không tự bịa giờ ra).")
        }
        let weekStart = WorkDate.today().weekStartMonday()
        let payroll = PayrollEngine.weeklyPayroll(
            worker: worker,
            weekStart: weekStart,
            sessions: store.db.sessions,
            payments: store.db.payments,
            rules: store.db.payrollRules
        )
        if payroll.outstandingVND > 0 {
            warnings.append("Còn số dư lương tuần này: \(CurrencyFormatter.formatVND(payroll.outstandingVND)).")
        }
        warnings.append("Toàn bộ lịch sử chấm công, trả lương và báo cáo cũ vẫn được giữ nguyên.")
        return warnings.joined(separator: "\n")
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
        case .workers: return "Tìm tên, năm sinh hoặc CCCD..."
        case .equipment: return "Tìm mã máy..."
        case .sites: return "Tìm Site..."
        }
    }

    // MARK: - Workers Directory

    @ViewBuilder
    private var workersSection: some View {
        DSCard(padding: DSSpacing.md) {
            Toggle("Hiển thị nhân công ngừng hoạt động & đã xóa", isOn: $showInactiveWorkers)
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
                                if activeSession != nil {
                                    DSStatusPill(text: "Đang làm", icon: "circle.fill", tone: .active)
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
                                    DSStatusPill(text: "Máy \(eqCode)", icon: "camera.fill", tone: .completed)
                                } else {
                                    DSStatusPill(text: "Thiếu mã máy", tone: .warning)
                                }
                                Text("Từ \(MinuteFormatter.formatClockColon(active.startMinute ?? 0))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(DSColor.inkSecondary)
                                Spacer()
                                DSIconButton(
                                    systemName: "stop.fill",
                                    accessibilityLabelText: "Ra ca cho \(worker.fullName)",
                                    tone: .stopDestructive
                                ) {
                                    checkoutTarget = (worker, active)
                                }
                            } else {
                                if let recentEqCode {
                                    DSStatusPill(text: "Gần đây: \(recentEqCode)", icon: "camera", tone: .neutral)
                                }
                                Spacer()
                                if !otherActiveSites.isEmpty {
                                    Menu {
                                        ForEach(otherActiveSites) { dest in
                                            Button("Chuyển sang \(dest.name)") {
                                                _ = store.transferWorkerSite(workerId: worker.id, toSiteId: dest.id)
                                            }
                                        }
                                    } label: {
                                        Text("Chuyển Site")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(DSColor.primaryText)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 6)
                                            .background(DSColor.primarySoft, in: Capsule())
                                    }
                                }
                                if worker.isActive {
                                    Button("Vào ca") {
                                        quickCheckInWorker = worker
                                    }
                                    .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                                }
                                Button(role: .destructive) {
                                    workerPendingDelete = worker
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.subheadline)
                                        .foregroundStyle(DSColor.destructive)
                                        .frame(width: 44, height: 44)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Xóa nhân công \(worker.fullName)")
                            }
                        }
                    }
                }
            }
        }

        if !unassignedWorkers.isEmpty, let currentSiteId = activeSiteId {
            DSSectionHeader(title: "Chưa gán Site", trailingText: "\(unassignedWorkers.count)")
            ForEach(unassignedWorkers) { worker in
                DSCard(padding: DSSpacing.md) {
                    HStack {
                        Text(worker.displayNameWithBirthYear)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DSColor.inkPrimary)
                        Spacer()
                        Button("Gán vào \(store.activeSiteName)") {
                            _ = store.transferWorkerSite(workerId: worker.id, toSiteId: currentSiteId)
                        }
                        .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                    }
                }
            }
        }

        if showInactiveWorkers && !deletedWorkers.isEmpty {
            DSSectionHeader(title: "Nhân công đã xóa (giữ lịch sử)", trailingText: "\(deletedWorkers.count)")
            ForEach(deletedWorkers) { worker in
                DSCard(padding: DSSpacing.md) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(worker.displayNameWithBirthYear)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DSColor.inkSecondary)
                            Text("Đã ẩn khỏi danh sách chấm công mới")
                                .font(.caption2)
                                .foregroundStyle(DSColor.inkMuted)
                        }
                        Spacer()
                        Button("Khôi phục") {
                            _ = store.restoreWorker(id: worker.id)
                        }
                        .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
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
                            Label(item.equipment.code, systemImage: "camera.fill")
                                .font(.headline.monospacedDigit())
                                .foregroundStyle(DSColor.inkPrimary)
                            Text("\(item.holder.displayNameWithBirthYear) · Vào: \(MinuteFormatter.formatClockVietnamese(item.session.startMinute ?? 0))")
                                .font(.caption)
                                .foregroundStyle(DSColor.inkSecondary)
                        }
                        Spacer()
                        DSIconButton(
                            systemName: "stop.fill",
                            accessibilityLabelText: "Trả máy \(item.equipment.code) và ra ca",
                            tone: .stopDestructive
                        ) {
                            checkoutTarget = (item.holder, item.session)
                        }
                    }
                }
            }
        }

        DSSectionHeader(title: "Sẵn sàng giao máy", trailingText: "\(filteredAvailable.count)")
        if filteredAvailable.isEmpty {
            DSEmptyState(
                icon: "camera",
                title: "Chưa có mã máy sẵn sàng",
                message: "Thêm mã máy mới để sẵn sàng giao khi chấm công vào ca.",
                actionTitle: "Thêm mã máy"
            ) {
                showAddEquipment = true
            }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 10)], spacing: 10) {
                ForEach(filteredAvailable) { eq in
                    DSCard(padding: 12) {
                        HStack(alignment: .center, spacing: 6) {
                            VStack(alignment: .leading, spacing: 5) {
                                Label(eq.code, systemImage: "camera.fill")
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                                    .foregroundStyle(DSColor.inkPrimary)
                                    .lineLimit(1)
                                DSStatusPill(text: "Sẵn sàng", icon: "checkmark", tone: .active)
                            }
                            Spacer(minLength: 2)
                            if !otherActiveSites.isEmpty {
                                Menu {
                                    ForEach(otherActiveSites) { dest in
                                        Button("Chuyển sang \(dest.name)") {
                                            _ = store.transferEquipmentSite(equipmentId: eq.id, toSiteId: dest.id)
                                        }
                                    }
                                } label: {
                                    Image(systemName: "arrow.left.arrow.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(DSColor.primaryText)
                                        .frame(width: 34, height: 34)
                                }
                                .accessibilityLabel("Chuyển Site mã máy \(eq.code)")
                            }
                            Button(role: .destructive) {
                                equipmentPendingDelete = eq
                            } label: {
                                Image(systemName: "trash")
                                    .font(.footnote)
                                    .foregroundStyle(DSColor.destructive)
                                    .frame(width: 34, height: 34)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Xóa mã máy \(eq.code)")
                        }
                    }
                }
            }
        }

        if !unassignedEquipment.isEmpty, let currentSiteId = activeSiteId {
            DSSectionHeader(title: "Mã máy chưa gán Site", trailingText: "\(unassignedEquipment.count)")
            ForEach(unassignedEquipment) { eq in
                DSCard(padding: DSSpacing.md) {
                    HStack {
                        Label(eq.code, systemImage: "camera.fill")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                        Spacer()
                        Button("Gán vào \(store.activeSiteName)") {
                            _ = store.transferEquipmentSite(equipmentId: eq.id, toSiteId: currentSiteId)
                        }
                        .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                    }
                }
            }
        }

        if !deletedEquipment.isEmpty {
            DSCard(padding: DSSpacing.md) {
                DisclosureGroup("Mã máy đã xóa (\(deletedEquipment.count))", isExpanded: $showDeletedEquipment) {
                    VStack(spacing: DSSpacing.sm) {
                        ForEach(deletedEquipment) { eq in
                            HStack {
                                Label(eq.code, systemImage: "camera")
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(DSColor.inkSecondary)
                                Spacer()
                                Button("Khôi phục") {
                                    _ = store.restoreEquipment(id: eq.id)
                                }
                                .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                            }
                        }
                    }
                    .padding(.top, DSSpacing.sm)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DSColor.inkSecondary)
            }
        }
    }

    // MARK: - Work Sites Directory

    @ViewBuilder
    private var sitesSection: some View {
        let defaultId = store.resolvedDefaultSiteId
        if sites.isEmpty {
            DSEmptyState(
                icon: "building.2",
                title: "Chưa có Site",
                message: "Thêm tên Site để chọn mặc định khi chấm công và lọc báo cáo.",
                actionTitle: "Thêm Site"
            ) {
                showAddSite = true
            }
        } else {
            DSSectionHeader(title: "Danh sách Site", trailingText: "\(sites.count)")
            ForEach(sites) { site in
                let isCurrent = (site.id == defaultId)
                let wCount = store.db.workers.filter { !$0.isDeleted && $0.isActive && $0.siteId == site.id }.count
                let eCount = store.db.equipment.filter { !$0.isDeleted && $0.isActive && $0.siteId == site.id }.count
                DSCard(padding: DSSpacing.md, borderColor: isCurrent ? DSColor.primary.opacity(0.45) : DSColor.border) {
                    HStack {
                        Image(systemName: "building.2.fill")
                            .foregroundStyle(DSColor.primaryText)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(site.name)
                                .font(.headline)
                                .foregroundStyle(DSColor.inkPrimary)
                            Text("\(wCount) nhân công · \(eCount) mã máy")
                                .font(.caption)
                                .foregroundStyle(DSColor.inkSecondary)
                        }
                        Spacer()
                        if isCurrent {
                            DSStatusPill(text: "Đang làm việc", icon: "checkmark", tone: .completed)
                        } else {
                            Button("Chuyển sang") {
                                DSHaptics.selection()
                                store.setDefaultSite(id: site.id)
                                store.showToast("Đã chuyển sang Site: \(site.name)")
                            }
                            .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                        }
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
    @State private var identifierText: String
    @State private var notes: String
    @State private var isActive: Bool
    @State private var duplicateWarnings: [Worker] = []
    @State private var showDuplicateAlert = false
    @State private var validationError: String? = nil
    @State private var crossSiteWorkerTransfer: (workerId: UUID, name: String, fromSiteName: String)? = nil

    init(existing: Worker?) {
        self.existing = existing
        _fullName = State(initialValue: existing?.fullName ?? "")
        _identifierText = State(initialValue: existing?.editableIdentifierText ?? "")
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
                    TextField("Năm sinh / CCCD", text: $identifierText)
                        .keyboardType(.numberPad)
                        .onChange(of: identifierText) { _, _ in validationError = nil }
                    if let existing, let year = existing.birthYear, existing.cccd != nil {
                        Text("Năm sinh đang lưu: \(year)")
                            .font(.caption)
                            .foregroundStyle(DSColor.inkSecondary)
                    }
                    if let err = validationError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(DSColor.destructive)
                    }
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
            .alert("Nhân công thuộc Site khác", isPresented: Binding(
                get: { crossSiteWorkerTransfer != nil },
                set: { if !$0 { crossSiteWorkerTransfer = nil } }
            )) {
                Button("Chuyển sang \(store.activeSiteName)") {
                    if let info = crossSiteWorkerTransfer, let destId = store.resolvedDefaultSiteId {
                        if store.transferWorkerSite(workerId: info.workerId, toSiteId: destId) {
                            DSHaptics.success()
                            dismiss()
                        }
                    }
                    crossSiteWorkerTransfer = nil
                }
                Button("Hủy", role: .cancel) { crossSiteWorkerTransfer = nil }
            } message: {
                if let info = crossSiteWorkerTransfer {
                    Text("Nhân công \(info.name) (cùng số CCCD) hiện thuộc Site \(info.fromSiteName). Chuyển nhân công này sang \(store.activeSiteName) mà không tạo bản trùng?")
                }
            }
        }
    }

    private func save(forceDuplicate: Bool) {
        validationError = nil
        let parsed: ParsedWorkerIdentifier
        switch Worker.parseIdentifier(identifierText) {
        case .success(let value):
            parsed = value
        case .failure(let err):
            validationError = err.localizedDescription
            return
        }

        let resolvedYear: Int?
        let resolvedCCCD: String?
        switch parsed {
        case .empty:
            resolvedYear = nil
            resolvedCCCD = nil
        case .birthYear(let year):
            resolvedYear = year
            resolvedCCCD = nil
        case .cccd(let digits):
            // Preserve existing birthYear when adding/updating CCCD on an existing worker
            resolvedYear = existing?.birthYear
            resolvedCCCD = digits
        }

        if !forceDuplicate {
            let dups = VietnameseSearch.potentialDuplicates(
                fullName: fullName,
                birthYear: resolvedYear,
                cccd: resolvedCCCD,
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
            if store.updateWorker(
                id: existing.id,
                fullName: fullName,
                birthYear: resolvedYear,
                cccd: resolvedCCCD,
                updateCCCD: true,
                notes: notes,
                isActive: isActive
            ) {
                DSHaptics.success()
                dismiss()
            } else {
                validationError = store.errorBanner
            }
        } else {
            switch store.createWorkerResult(fullName: fullName, birthYear: resolvedYear, cccd: resolvedCCCD, siteId: store.resolvedDefaultSiteId, notes: notes) {
            case .success:
                DSHaptics.success()
                store.showToast("Đã thêm nhân công")
                dismiss()
            case .failure(let error):
                if case let DomainError.workerBelongsToOtherSite(wId, wName, _, siteName) = error {
                    crossSiteWorkerTransfer = (wId, wName, siteName)
                } else {
                    validationError = error.localizedDescription
                }
            }
        }
    }
}

struct WorkerDetailView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let workerId: UUID
    @State private var showEdit = false
    @State private var showQuickCheckIn = false
    @State private var showDeleteConfirm = false
    @State private var revealFullCCCD = false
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
                                    if let cccd = worker.cccd {
                                        HStack(spacing: 8) {
                                            Text("CCCD: \(revealFullCCCD ? cccd : Worker.maskCCCD(cccd))")
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(DSColor.inkSecondary)
                                            Button(revealFullCCCD ? "Ẩn" : "Xem đủ") {
                                                revealFullCCCD.toggle()
                                            }
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(DSColor.primaryText)
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    if !worker.notes.isEmpty {
                                        Text(worker.notes)
                                            .font(.subheadline)
                                            .foregroundStyle(DSColor.inkSecondary)
                                    }
                                    let currentSiteLabel = store.site(by: worker.siteId)?.name ?? "Chưa gán Site"
                                    HStack(spacing: 8) {
                                        Label("Site: \(currentSiteLabel)", systemImage: "building.2.fill")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(DSColor.primaryText)
                                        let destSites = VietnameseSearch.searchSites(query: "", in: store.db.sites).filter { $0.id != worker.siteId }
                                        if !destSites.isEmpty && !worker.isDeleted && activeSession == nil {
                                            Menu("Chuyển Site") {
                                                ForEach(destSites) { dest in
                                                    Button("Chuyển sang \(dest.name)") {
                                                        _ = store.transferWorkerSite(workerId: worker.id, toSiteId: dest.id)
                                                    }
                                                }
                                            }
                                            .font(.caption.weight(.semibold))
                                        }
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

                                    let ordered = item.summary.sessions.sorted { ($0.startMinute ?? Int.max) < ($1.startMinute ?? Int.max) }
                                    Text(SessionTextParser.formatSessions(ordered))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(DSColor.inkPrimary)

                    HStack {
                        Text("Tổng: \(MinuteFormatter.formatDurationShortVietnamese(item.summary.totalCompletedMinutes))")
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(DSColor.inkSecondary)
                        let eqCodes = Array(Set(item.summary.sessions.compactMap { store.equipment(by: $0.equipmentId)?.code }))
                            .sorted(by: VietnameseSearch.compareEquipmentCodes)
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
                    // Delete / Restore Worker Card (Preserves All Historical Records)
                    DSCard(padding: DSSpacing.md) {
                        if worker.isDeleted {
                            Button("Khôi phục nhân công") {
                                _ = store.restoreWorker(id: worker.id)
                            }
                            .buttonStyle(DSActionButtonStyle(variant: .secondary))
                        } else {
                            Button(role: .destructive) {
                                showDeleteConfirm = true
                            } label: {
                                Label("Xóa nhân công", systemImage: "trash")
                            }
                            .buttonStyle(DSActionButtonStyle(variant: .destructive))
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
        .confirmationDialog(
            worker.map { "Xóa nhân công \($0.displayNameWithBirthYear)?" } ?? "Xóa nhân công?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Xóa nhân công", role: .destructive) {
                if let w = worker, store.softDeleteWorker(id: w.id) {
                    dismiss()
                }
            }
            Button("Hủy", role: .cancel) {}
        } message: {
            Text("Nhân công sẽ bị ẩn khỏi danh sách chấm công mới, nhưng toàn bộ lịch sử chấm công, trả lương, giao/trả máy và báo cáo cũ vẫn được giữ nguyên.")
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

private struct DirectoryDialogsModifier: ViewModifier {
    let store: AppStore
    let activeSiteId: UUID?
    @Binding var showAddEquipment: Bool
    @Binding var newEquipmentCode: String
    @Binding var crossSiteEquipmentTransfer: (equipmentId: UUID, code: String, fromSiteName: String)?
    @Binding var showAddSite: Bool
    @Binding var newSiteName: String
    @Binding var workerPendingDelete: Worker?
    @Binding var equipmentPendingDelete: Equipment?
    let workerDeleteWarningMessage: (Worker) -> String

    func body(content: Content) -> some View {
        content
            .alert("Thêm mã máy", isPresented: $showAddEquipment) {
                TextField("Mã máy (VD: IL43, IL-020)", text: $newEquipmentCode)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .onChange(of: newEquipmentCode) { _, newValue in
                        let upper = Equipment.uppercaseInput(newValue)
                        if upper != newValue { newEquipmentCode = upper }
                    }
                Button("Lưu") {
                    let codeToAdd = newEquipmentCode
                    newEquipmentCode = ""
                    switch store.findOrCreateEquipmentResult(code: codeToAdd, siteId: activeSiteId) {
                    case .success(let eq):
                        store.showToast("Đã sẵn sàng mã máy \(eq.code)")
                    case .failure(let error):
                        if case let DomainError.equipmentBelongsToOtherSite(eqId, eqCode, _, siteName) = error {
                            crossSiteEquipmentTransfer = (eqId, eqCode, siteName)
                        } else {
                            store.errorBanner = error.localizedDescription
                        }
                    }
                }
                Button("Hủy", role: .cancel) { newEquipmentCode = "" }
            }
            .alert("Mã máy thuộc Site khác", isPresented: Binding(
                get: { crossSiteEquipmentTransfer != nil },
                set: { if !$0 { crossSiteEquipmentTransfer = nil } }
            )) {
                Button("Chuyển sang \(store.activeSiteName)") {
                    if let info = crossSiteEquipmentTransfer, let destId = activeSiteId {
                        _ = store.transferEquipmentSite(equipmentId: info.equipmentId, toSiteId: destId)
                    }
                    crossSiteEquipmentTransfer = nil
                }
                Button("Hủy", role: .cancel) { crossSiteEquipmentTransfer = nil }
            } message: {
                if let info = crossSiteEquipmentTransfer {
                    Text("Mã máy \(info.code) hiện thuộc Site \(info.fromSiteName). Chuyển mã máy này sang \(store.activeSiteName) mà không tạo bản trùng?")
                }
            }
            .alert("Thêm Site", isPresented: $showAddSite) {
                TextField("Tên Site (VD: Trịnh Xá)", text: $newSiteName)
                Button("Lưu") {
                    _ = store.findOrCreateSite(name: newSiteName)
                    newSiteName = ""
                }
                Button("Hủy", role: .cancel) { newSiteName = "" }
            }
            .confirmationDialog(
                workerPendingDelete.map { "Xóa nhân công \($0.displayNameWithBirthYear)?" } ?? "Xóa nhân công?",
                isPresented: Binding(
                    get: { workerPendingDelete != nil },
                    set: { if !$0 { workerPendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Xóa nhân công", role: .destructive) {
                    if let target = workerPendingDelete {
                        _ = store.softDeleteWorker(id: target.id)
                    }
                    workerPendingDelete = nil
                }
                Button("Hủy", role: .cancel) { workerPendingDelete = nil }
            } message: {
                if let w = workerPendingDelete {
                    Text(workerDeleteWarningMessage(w))
                }
            }
            .confirmationDialog(
                equipmentPendingDelete.map { "Xóa mã máy \($0.code)?" } ?? "Xóa mã máy?",
                isPresented: Binding(
                    get: { equipmentPendingDelete != nil },
                    set: { if !$0 { equipmentPendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Xóa mã máy", role: .destructive) {
                    if let eq = equipmentPendingDelete {
                        _ = store.softDeleteEquipment(id: eq.id)
                    }
                    equipmentPendingDelete = nil
                }
                Button("Hủy", role: .cancel) { equipmentPendingDelete = nil }
            } message: {
                if let eq = equipmentPendingDelete {
                    Text("Mã máy \(eq.code) sẽ bị ẩn khỏi danh sách cấp máy mới, nhưng toàn bộ lịch sử chấm công và giao/trả máy cũ vẫn được giữ nguyên. Bạn có thể khôi phục lại bất cứ lúc nào.")
                }
            }
    }
}
