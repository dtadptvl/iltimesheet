import SwiftUI
import ILTimesheetCore

struct WorkersTabView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    let onOpenSettings: () -> Void

    @State private var section: DirectorySection = Self.initialSectionFromLaunchArgs()

    private static func initialSectionFromLaunchArgs() -> DirectorySection {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--section-equipment") { return .equipment }
        if args.contains("--section-sites") { return .sites }
        #endif
        return .workers
    }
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
    @State private var workerPendingEdit: Worker? = nil
    @State private var equipmentPendingDelete: Equipment? = nil

    enum DirectorySection: String, CaseIterable, Identifiable {
        case workers = "Nhân công"
        case equipment = "Mã máy"
        case sites = "Site"
        var id: String { rawValue }
    }

    private var activeSiteId: UUID? { store.resolvedDefaultSiteId }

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
        let base = store.db.workers.filter { $0.isDeleted && (activeSiteId == nil || $0.siteId == activeSiteId) }.sorted(by: VietnameseSearch.compareWorkers)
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
        let base = store.db.equipment.filter { $0.isDeleted && (activeSiteId == nil || $0.siteId == activeSiteId) }.sorted(by: VietnameseSearch.compareEquipment)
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
                .background(DSColor.canvas.ignoresSafeArea())
                .toolbar(.hidden, for: .navigationBar)
                .onChange(of: store.defaultSiteId) { _, _ in
                    searchText = ""
                }
                #if DEBUG
                .task {
                    guard UIPerfProbe.isBenchmarkEnabled else { return }
                    let label = ProcessInfo.processInfo.arguments.contains("--bench-after") ? "build37_lazy" : "build36_eager"
                    let t0 = CFAbsoluteTimeGetCurrent()
                    try? await Task.sleep(for: .milliseconds(350))
                    UIPerfProbe.shared.writeReport([
                        "label": label,
                        "directoryWorkers": workers.count,
                        "initialRowViewsAppeared": UIPerfProbe.shared.workerRowViewsAppeared,
                        "initialSettleMs": round(((CFAbsoluteTimeGetCurrent() - t0) * 1000.0) * 100) / 100
                    ], filename: "ui_perf_workers_\(label).json")
                }
                #endif
                .sheet(isPresented: $showAddWorker) {
                    WorkerEditorSheet(existing: nil)
                        .environmentObject(store)
                }
                .sheet(item: $workerPendingEdit) { worker in
                    WorkerEditorSheet(existing: worker)
                        .environmentObject(store)
                }
                .sheet(item: $quickCheckInWorker) { worker in
                    BulkShiftCheckInSheet(
                        workDate: .today(),
                        preselectedWorker: worker,
                        defaultSiteId: store.resolvedDefaultSiteId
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
                    showAddSite: $showAddSite,
                    newSiteName: $newSiteName,
                    workerPendingDelete: $workerPendingDelete,
                    equipmentPendingDelete: $equipmentPendingDelete,
                    workerDeleteWarningMessage: workerDeleteWarningMessage
                ))
        }
    }

    private var directoryScrollContent: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 0) {
                DSNativeScreenHeader(
                    title: "Nhân công",
                    onOpenSettings: onOpenSettings,
                    extraTrailing: {
                        Button {
                            DSHaptics.impactLight()
                            switch section {
                            case .workers: showAddWorker = true
                            case .equipment: showAddEquipment = true
                            case .sites: showAddSite = true
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(DSColor.primaryInk)
                                .frame(width: 34, height: 34)
                                .background(DSColor.primary, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Thêm mới")
                    }
                )
                .padding(.bottom, 14)

                VStack(spacing: 8) {
                    DSSearchFieldBar(
                        placeholder: searchPrompt,
                        text: $searchText
                    )
                    sectionSelectorBar
                }
                .padding(.bottom, 14)

                switch section {
                case .workers:
                    workersSection
                case .equipment:
                    equipmentSection
                case .sites:
                    sitesSection
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 0)
            .padding(.bottom, 24)
        }
        .dsTopStatusBarShield()
    }

    private func workerDeleteWarningMessage(for worker: Worker) -> String {
        var warnings: [String] = []
        if store.db.sessions.contains(where: { !$0.isDeleted && $0.workerId == worker.id && $0.state == .active }) {
            warnings.append("Nhân công đang có phiên làm việc mở (sẽ chuyển sang Chưa chốt giờ và trả khóa máy, không tự bịa giờ ra).")
        }
        let cycleStart = WorkDate.defaultPayrollCycleStart()
        let payroll = PayrollEngine.weeklyPayroll(
            worker: worker,
            weekStart: cycleStart,
            sessions: store.db.sessions,
            payments: store.db.payments,
            rules: store.db.payrollRules,
            siteId: worker.siteId ?? store.resolvedDefaultSiteId,
            legacyDefaultSiteId: store.legacyDefaultSiteId
        )
        if payroll.outstandingVND > 0 {
            warnings.append("Còn số dư lương kỳ này: \(CurrencyFormatter.formatVND(payroll.outstandingVND)).")
        }
        warnings.append("Toàn bộ lịch sử chấm công, trả lương và báo cáo cũ vẫn được giữ nguyên.")
        return warnings.joined(separator: "\n")
    }

    private var sectionSelectorBar: some View {
        HStack(spacing: 3) {
            ForEach(DirectorySection.allCases) { sec in
                let isSelected = section == sec
                Button {
                    DSHaptics.selection()
                    section = sec
                } label: {
                    Text(sec.rawValue)
                        .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? DSColor.inkPrimary : DSColor.inkSecondary)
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

    private var searchPrompt: String {
        switch section {
        case .workers: return "Tìm tên, năm sinh hoặc CCCD..."
        case .equipment: return "Tìm mã máy..."
        case .sites: return "Tìm Site..."
        }
    }

    // MARK: - Workers Directory

    /// Precomputes each worker's most recently used equipment code in a single O(S) pass
    /// instead of scanning all sessions per row inside `ForEach`.
    private func buildRecentEquipmentCodeMap() -> [UUID: String] {
        let eqCodeById = Dictionary(uniqueKeysWithValues: store.db.equipment.map { ($0.id, $0.code) })
        var latestByWorker: [UUID: (WorkDate, Int, String)] = [:]
        latestByWorker.reserveCapacity(store.db.workers.count)
        for s in store.db.sessions where !s.isDeleted {
            guard let eqId = s.equipmentId, let code = eqCodeById[eqId] else { continue }
            let start = s.startMinute ?? 0
            if let prev = latestByWorker[s.workerId] {
                if s.workDate > prev.0 || (s.workDate == prev.0 && start > prev.1) {
                    latestByWorker[s.workerId] = (s.workDate, start, code)
                }
            } else {
                latestByWorker[s.workerId] = (s.workDate, start, code)
            }
        }
        return latestByWorker.mapValues(\.2)
    }

    @ViewBuilder
    private var workersSection: some View {
        let activeSessionsByWorker: [UUID: AttendanceSession] = Dictionary(
            store.db.sessions
                .filter { !$0.isDeleted && $0.state == .active }
                .map { ($0.workerId, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let eqCodeById = Dictionary(uniqueKeysWithValues: store.db.equipment.map { ($0.id, $0.code) })
        let recentEqByWorker = buildRecentEquipmentCodeMap()
        let workingNow = workers.filter { activeSessionsByWorker[$0.id] != nil }
        let restingWorkers = workers.filter { activeSessionsByWorker[$0.id] == nil }

        if workers.isEmpty {
            DSEmptyState(
                icon: "person.2.slash",
                title: "Chưa có nhân công",
                message: "Thêm nhân công vào danh bạ Site \(store.activeSiteName) để chấm công nhanh chóng.",
                actionTitle: "Thêm nhân công"
            ) {
                showAddWorker = true
            }
            .padding(.bottom, 14)
        } else {
            if !workingNow.isEmpty {
                DSSectionHeader(title: "Đang làm · \(workingNow.count)")
                    .padding(.bottom, 8)
                ForEach(workingNow) { worker in
                    if let active = activeSessionsByWorker[worker.id] {
                        HStack(spacing: 0) {
                            Capsule()
                                .fill(DSColor.success)
                                .frame(width: 3.5)
                                .padding(.vertical, 11)
                                .padding(.leading, 10)

                            HStack(alignment: .center, spacing: 8) {
                                NavigationLink {
                                    WorkerDetailView(workerId: worker.id)
                                        .environmentObject(store)
                                } label: {
                                    VStack(alignment: .leading, spacing: 3.5) {
                                        Text(worker.displayNameWithBirthYear)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(DSColor.inkPrimary)
                                            .fixedSize(horizontal: false, vertical: true)
                                        HStack(spacing: 6) {
                                            if let eqCode = active.equipmentId.flatMap({ eqCodeById[$0] }) {
                                                Label(eqCode, systemImage: "camera.fill")
                                                    .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                                                    .foregroundStyle(DSColor.inkSecondary)
                                            } else {
                                                Label("Thiếu máy", systemImage: "exclamationmark.circle.fill")
                                                    .font(.system(size: 12, weight: .semibold))
                                                    .foregroundStyle(DSColor.warning)
                                            }
                                            Text("·")
                                                .foregroundStyle(DSColor.inkMuted)
                                            Text("Từ \(MinuteFormatter.formatClockColon(active.startMinute ?? 0))")
                                                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                                                .foregroundStyle(DSColor.success)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                DSIconButton(
                                    systemName: "stop.fill",
                                    accessibilityLabelText: "Ra ca cho \(worker.fullName)",
                                    tone: .stopDestructive,
                                    size: 32
                                ) {
                                    checkoutTarget = (worker, active)
                                }
                                .padding(.vertical, -5)
                            }
                            .padding(.leading, 11)
                            .padding(.trailing, 12)
                            .padding(.vertical, 11)
                        }
                        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                                .strokeBorder(DSColor.border, lineWidth: 1)
                        )
                        .padding(.bottom, 9)
                    }
                }
            }

            if !restingWorkers.isEmpty {
                DSSectionHeader(
                    title: workingNow.isEmpty ? "Danh bạ nhân công · \(restingWorkers.count)" : "Chưa vào ca · \(restingWorkers.count)"
                )
                .padding(.top, workingNow.isEmpty ? 0 : 6)
                .padding(.bottom, 8)

                let restingCount = restingWorkers.count
                ForEach(Array(restingWorkers.enumerated()), id: \.element.id) { idx, worker in
                    let recentEqCode = recentEqByWorker[worker.id]
                    DSGroupedLazyRow(position: .forIndex(idx, count: restingCount)) {
                        HStack(alignment: .center, spacing: 8) {
                            NavigationLink {
                                WorkerDetailView(workerId: worker.id)
                                    .environmentObject(store)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    workerRowTitle(worker)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .multilineTextAlignment(.leading)

                                    if let recentEqCode {
                                        Label("Gần đây: \(recentEqCode)", systemImage: "camera")
                                            .font(.system(size: 12, weight: .medium, design: .rounded).monospacedDigit())
                                            .foregroundStyle(DSColor.inkMuted)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            HStack(spacing: 2) {
                                if worker.isActive {
                                    Button {
                                        DSHaptics.impactLight()
                                        quickCheckInWorker = worker
                                    } label: {
                                        HStack(spacing: 3.5) {
                                            Image(systemName: "plus")
                                                .font(.system(size: 11, weight: .bold))
                                            Text("Vào ca")
                                                .font(.system(size: 13.5, weight: .semibold))
                                        }
                                        .foregroundStyle(DSColor.primaryText)
                                        .padding(.horizontal, 8)
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Vào ca cho \(worker.fullName)")
                                }

                                Menu {
                                    Button {
                                        workerPendingEdit = worker
                                    } label: {
                                        Label("Sửa thông tin", systemImage: "pencil")
                                    }
                                    Divider()
                                    Button(role: .destructive) {
                                        workerPendingDelete = worker
                                    } label: {
                                        Label("Xóa nhân công", systemImage: "trash")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(DSColor.inkMuted)
                                        .frame(width: 34, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityLabel("Thao tác khác cho \(worker.fullName)")
                            }
                            .padding(.trailing, -6)
                        }
                        .padding(.horizontal, 15)
                        .padding(.vertical, 7)
                    }
                    #if DEBUG
                    .onAppear { if UIPerfProbe.isBenchmarkEnabled { UIPerfProbe.shared.workerRowViewsAppeared += 1 } }
                    #endif
                }
            }
        }

        DSCard(padding: 13) {
            Toggle("Hiển thị nhân công ngừng hoạt động & đã xóa", isOn: $showInactiveWorkers)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(DSColor.inkSecondary)
        }
        .padding(.top, 14)

        if !unassignedWorkers.isEmpty, let currentSiteId = activeSiteId {
            DSSectionHeader(title: "Chưa gán Site", trailingText: "\(unassignedWorkers.count)")
                .padding(.top, 16)
                .padding(.bottom, 8)
            ForEach(unassignedWorkers) { worker in
                DSCard(padding: DSSpacing.md) {
                    HStack {
                        Text(worker.displayNameWithBirthYear)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DSColor.inkPrimary)
                        Spacer()
                        Button("Gán vào \(store.activeSiteName)") {
                            _ = store.assignUnassignedWorkerSite(workerId: worker.id, toSiteId: currentSiteId)
                        }
                        .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                    }
                }
                .padding(.bottom, 8)
            }
        }

        if showInactiveWorkers && !deletedWorkers.isEmpty {
            DSSectionHeader(title: "Nhân công đã xóa (giữ lịch sử)", trailingText: "\(deletedWorkers.count)")
                .padding(.top, 16)
                .padding(.bottom, 8)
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
                .padding(.bottom, 8)
            }
        }
    }

    private func workerRowTitle(_ worker: Worker) -> Text {
        var result = Text(worker.fullName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(worker.isActive ? DSColor.inkPrimary : DSColor.inkSecondary)
        let idParts: [String] = [
            worker.birthYear.map(String.init),
            worker.maskedCCCD
        ].compactMap { $0 }
        if !idParts.isEmpty {
            result = result
                + Text(" · \(idParts.joined(separator: " · "))")
                    .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(DSColor.inkMuted)
        }
        if !worker.isActive {
            result = result
                + Text(" · Ngừng")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(DSColor.inkMuted)
        }
        return result
    }

    // MARK: - Equipment Directory

    @ViewBuilder
    private var equipmentSection: some View {
        let eqStatus = equipmentStatus
        let filteredOccupied = eqStatus.occupied.filter {
            searchText.isEmpty ||
            VietnameseSearch.matches(query: searchText, target: "\($0.equipment.code) \($0.holder.fullName)")
        }
        let filteredAvailable = VietnameseSearch.searchEquipment(query: searchText, in: eqStatus.available)

        DSCard(padding: 13) {
            DSLedgerMetricStrip(items: [
                DSLedgerMetric(id: "avail", label: "Sẵn sàng", value: "\(eqStatus.available.count)", tone: .active),
                DSLedgerMetric(id: "busy", label: "Đang sử dụng", value: "\(eqStatus.occupied.count)", tone: eqStatus.occupied.isEmpty ? .neutral : .completed)
            ])
        }
        .padding(.bottom, 16)

        if !filteredOccupied.isEmpty {
            DSSectionHeader(title: "Đang sử dụng trong ca", trailingText: "\(filteredOccupied.count)")
                .padding(.bottom, 8)

            ForEach(filteredOccupied, id: \.equipment.id) { item in
                HStack(spacing: 0) {
                    Capsule()
                        .fill(DSColor.primary)
                        .frame(width: 3.5)
                        .padding(.vertical, 10)
                        .padding(.leading, 10)

                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Image(systemName: "camera.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(DSColor.primaryText)
                                Text(item.equipment.code)
                                    .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(DSColor.inkPrimary)
                            }
                            Text("\(item.holder.displayNameWithBirthYear) · Từ \(MinuteFormatter.formatClockVietnamese(item.session.startMinute ?? 0))")
                                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(DSColor.inkSecondary)
                                .lineLimit(1)
                            if let schedEnd = item.session.scheduledEndMinute {
                                HStack(spacing: 4) {
                                    Image(systemName: "clock.badge.checkmark")
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Text("Tự trả lúc \(MinuteFormatter.formatWallClockVietnamese(schedEnd))")
                                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                }
                                .foregroundStyle(DSColor.primaryText)
                            }
                        }
                        Spacer(minLength: 4)
                        DSIconButton(
                            systemName: "stop.fill",
                            accessibilityLabelText: "Trả máy \(item.equipment.code) và ra ca",
                            tone: .stopDestructive,
                            size: 32
                        ) {
                            checkoutTarget = (item.holder, item.session)
                        }
                        .padding(.vertical, -5)
                    }
                    .padding(.leading, 11)
                    .padding(.trailing, 12)
                    .padding(.vertical, 10)
                }
                .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                        .strokeBorder(DSColor.primary.opacity(0.32), lineWidth: 1)
                )
                .padding(.bottom, 8)
            }

            Color.clear.frame(height: 8)
        }

        DSSectionHeader(title: "Sẵn sàng giao máy", trailingText: "\(filteredAvailable.count)")
            .padding(.bottom, 8)

        if filteredAvailable.isEmpty {
            DSEmptyState(
                icon: "camera",
                title: searchText.isEmpty ? "Chưa có mã máy sẵn sàng" : "Không tìm thấy mã máy",
                message: searchText.isEmpty
                    ? "Thêm mã máy mới để sẵn sàng giao khi chấm công vào ca."
                    : "Không có mã máy sẵn sàng khớp \"\(searchText)\" trong Site \(store.activeSiteName).",
                actionTitle: searchText.isEmpty ? "Thêm mã máy" : nil
            ) {
                showAddEquipment = true
            }
            .padding(.bottom, 12)
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
                ForEach(filteredAvailable) { eq in
                    HStack(spacing: 4) {
                        Circle()
                            .fill(DSColor.success)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)

                        Text(eq.code)
                            .font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(DSColor.inkPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)

                        Spacer(minLength: 2)

                        Menu {
                            Button(role: .destructive) {
                                equipmentPendingDelete = eq
                            } label: {
                                Label("Xóa mã máy", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(DSColor.inkMuted)
                                .frame(width: 28, height: 36)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Thao tác cho mã máy \(eq.code)")
                    }
                    .padding(.leading, 11)
                    .padding(.trailing, 4)
                    .frame(minHeight: 44)
                    .background(DSColor.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(DSColor.border, lineWidth: 0.75)
                    )
                    .contextMenu {
                        Button(role: .destructive) {
                            equipmentPendingDelete = eq
                        } label: {
                            Label("Xóa mã máy \(eq.code)", systemImage: "trash")
                        }
                    }
                }
            }
            .padding(.bottom, 4)
        }

        if !unassignedEquipment.isEmpty, let currentSiteId = activeSiteId {
            DSSectionHeader(title: "Mã máy chưa gán Site", trailingText: "\(unassignedEquipment.count)")
                .padding(.top, 16)
                .padding(.bottom, 8)
            ForEach(unassignedEquipment) { eq in
                DSCard(padding: DSSpacing.md) {
                    HStack {
                        Label(eq.code, systemImage: "camera.fill")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                        Spacer()
                        Button("Gán vào \(store.activeSiteName)") {
                            _ = store.assignUnassignedEquipmentSite(equipmentId: eq.id, toSiteId: currentSiteId)
                        }
                        .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                    }
                }
                .padding(.bottom, 8)
            }
        }

        if !deletedEquipment.isEmpty {
            DSCard(padding: 13) {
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
            .padding(.top, 14)
        }
    }

    // MARK: - Work Sites Directory

    @ViewBuilder
    private var sitesSection: some View {
        SiteManagementListContent(searchText: searchText)
            .environmentObject(store)
    }
}

struct WorkerEditorSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let existing: Worker?
    let targetSiteId: UUID?
    let onCreatedWorker: ((Worker) -> Void)?
    @State private var fullName: String
    @State private var identifierText: String
    @State private var notes: String
    @State private var isActive: Bool
    @State private var duplicateWarnings: [Worker] = []
    @State private var showDuplicateAlert = false
    @State private var validationError: String? = nil

    init(
        existing: Worker?,
        siteId: UUID? = nil,
        onCreatedWorker: ((Worker) -> Void)? = nil
    ) {
        self.existing = existing
        self.targetSiteId = siteId
        self.onCreatedWorker = onCreatedWorker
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
                Text("Trong danh bạ Site này đã có: \(list). Nếu đây là người khác trùng tên/năm sinh, bạn vẫn có thể lưu.")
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
                siteId: existing?.siteId ?? targetSiteId ?? store.resolvedDefaultSiteId,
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
            let effectiveSite = targetSiteId ?? store.resolvedDefaultSiteId
            switch store.createWorkerResult(fullName: fullName, birthYear: resolvedYear, cccd: resolvedCCCD, siteId: effectiveSite, notes: notes) {
            case .success(let created):
                DSHaptics.success()
                store.showToast("Đã thêm nhân công")
                onCreatedWorker?(created.worker)
                dismiss()
            case .failure(let error):
                validationError = error.localizedDescription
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
                                    Label("Site: \(currentSiteLabel)", systemImage: "building.2.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(DSColor.primaryText)
                                }
                                Spacer()
                                if activeSession != nil {
                                    DSStatusPill(text: "Đang làm", icon: "circle.fill", tone: .active)
                                } else {
                                    DSStatusPill(text: worker.isActive ? "Đang hoạt động" : "Ngừng", tone: worker.isActive ? .completed : .neutral)
                                }
                            }

                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: DSSpacing.sm) {
                                    workerDetailPrimaryAction(worker: worker)
                                    workerDetailEditTodayAction
                                }
                                VStack(spacing: DSSpacing.sm) {
                                    workerDetailPrimaryAction(worker: worker)
                                    workerDetailEditTodayAction
                                }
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
                        Text("Tổng: \(MinuteFormatter.formatDurationHMM(item.summary.totalCompletedMinutes))")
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
                            .buttonStyle(DSActionButtonStyle(variant: .destructiveSoft))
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
                BulkShiftCheckInSheet(
                    workDate: .today(),
                    preselectedWorker: worker,
                    defaultSiteId: store.resolvedDefaultSiteId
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

    @ViewBuilder
    private func workerDetailPrimaryAction(worker: Worker) -> some View {
        if let active = activeSession {
            Button {
                DSHaptics.impactLight()
                checkoutSession = active
            } label: {
                Label("Ra ca", systemImage: "stop.circle.fill")
                    .lineLimit(1)
            }
            .buttonStyle(DSActionButtonStyle(variant: .destructiveSoft))
            .accessibilityLabel("Trả máy và ra ca cho \(worker.fullName)")
        } else if worker.isActive {
            Button {
                DSHaptics.impactLight()
                showQuickCheckIn = true
            } label: {
                Label("Vào ca", systemImage: "play.fill")
                    .lineLimit(1)
            }
            .buttonStyle(DSActionButtonStyle(variant: .primary))
        }
    }

    private var workerDetailEditTodayAction: some View {
        Button {
            DSHaptics.selection()
            editAttendanceDate = .today()
        } label: {
            Label("Sửa hôm nay", systemImage: "pencil")
                .lineLimit(1)
        }
        .buttonStyle(DSActionButtonStyle(variant: .secondary))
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
                        store.errorBanner = error.localizedDescription
                    }
                }
                Button("Hủy", role: .cancel) { newEquipmentCode = "" }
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
