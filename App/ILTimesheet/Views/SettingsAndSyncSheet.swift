import SwiftUI
import UniformTypeIdentifiers
import ILTimesheetCore

struct SettingsAndSyncSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var newDefaultSiteName = ""
    @State private var showEquipmentManagement = false
    @State private var equipmentPendingDelete: Equipment? = nil

    @State private var pairingCode = ""
    @State private var customDeviceName = ""
    @State private var isPairing = false
    @State private var isTestingConnection = false
    @State private var connectionCheckReport: ConnectionCheckReport? = nil
    @State private var showRevokeConfirm = false

    @State private var showBackupShare = false
    @State private var backupURL: URL? = nil
    @State private var showRestorePicker = false
    @State private var showXLSXImportPicker = false
    @State private var showAddRule = false
    @State private var showTechnicalDiagnostics = false

    @State private var newRuleDate = WorkDate.today()
    @State private var newThresholdHours = "8"
    @State private var newRateBelow = "25000"
    @State private var newRateAbove = "30000"
    @State private var shiftConfigDraft: SiteShiftConfig = .default
    @State private var shiftConfigError: String? = nil

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.lg) {
                    defaultSiteSection
                    shiftScheduleSettingsSection
                    equipmentQuickManageSection
                    syncConnectionSection
                    conflictsSection
                    payrollRulesSection
                    backupAndImportSection
                    diagnosticsSection
                }
                .padding(DSSpacing.lg)
            }
            .onAppear {
                shiftConfigDraft = store.activeSiteShiftConfig
                shiftConfigError = nil
            }
            .onChange(of: store.resolvedDefaultSiteId) { _, _ in
                shiftConfigDraft = store.activeSiteShiftConfig
                shiftConfigError = nil
            }
            .background(DSColor.canvas)
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { dismiss() }
                }
            }
            .sheet(isPresented: $showBackupShare) {
                if let backupURL {
                    ShareSheet(items: [backupURL])
                }
            }
            .sheet(isPresented: $showRestorePicker) {
                FileImportPicker(allowedContentTypes: [.json]) { url in
                    store.restoreBackup(from: url)
                }
            }
            .sheet(isPresented: $showXLSXImportPicker) {
                let xlsxType = UTType(filenameExtension: "xlsx") ?? .data
                FileImportPicker(allowedContentTypes: [xlsxType, .data]) { url in
                    _ = store.importPrivateXLSX(from: url)
                }
            }
            .confirmationDialog(
                "Ngắt kết nối thiết bị này?",
                isPresented: $showRevokeConfirm,
                titleVisibility: .visible
            ) {
                Button("Ngắt kết nối", role: .destructive) {
                    Task {
                        await store.auth.revokeAndDisconnect()
                        store.showToast("Đã ngắt kết nối thiết bị")
                    }
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("Quyền đồng bộ của iPhone này sẽ bị khóa trên máy chủ. Dữ liệu đã lưu trên máy vẫn được giữ nguyên.")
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
                    Text("Mã máy \(eq.code) sẽ bị ẩn khỏi danh sách cấp máy mới, nhưng toàn bộ lịch sử chấm công và giao/trả máy cũ vẫn được giữ nguyên.")
                }
            }
        }
    }

    // MARK: - 0. Active Operational Site Switcher (Local Per-Device Scope)

    private var defaultSiteSection: some View {
        let activeSites = store.activeOperationalSites
        let archivedCount = store.archivedSites.count
        let selectedDefault = store.resolvedDefaultSiteId
        return VStack(alignment: .leading, spacing: DSSpacing.sm) {
            DSSectionHeader(title: "Site đang làm việc")
            DSCard {
                VStack(alignment: .leading, spacing: DSSpacing.md) {
                    HStack {
                        Label("Site đang chọn", systemImage: "building.2")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DSColor.inkPrimary)
                        Spacer()
                        Picker("Site đang làm việc", selection: Binding(
                            get: { selectedDefault },
                            set: { newSiteId in
                                DSHaptics.selection()
                                store.setDefaultSite(id: newSiteId)
                                if let name = store.site(by: newSiteId)?.name {
                                    store.showToast("Đã chuyển sang Site: \(name)")
                                }
                            }
                        )) {
                            ForEach(activeSites) { site in
                                Text(site.name).tag(UUID?.some(site.id))
                            }
                        }
                        .labelsHidden()
                    }

                    Divider()

                    NavigationLink {
                        SiteManagementView()
                            .environmentObject(store)
                    } label: {
                        HStack(spacing: DSSpacing.md) {
                            Image(systemName: "building.2.crop.circle")
                                .font(.title3)
                                .foregroundStyle(DSColor.inkSecondary)
                                .frame(width: 34, height: 34)
                                .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Quản lý Site")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(DSColor.inkPrimary)
                                Text(archivedCount > 0
                                     ? "\(activeSites.count) đang hoạt động · \(archivedCount) đã lưu trữ"
                                     : "\(activeSites.count) Site đang hoạt động · Tạo, đổi tên, lưu trữ")
                                    .font(.caption)
                                    .foregroundStyle(DSColor.inkSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DSColor.inkMuted)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Text("Áp dụng cho Chấm công, Nhân công, Mã máy, Trả lương và Báo cáo trên riêng thiết bị này. Không ảnh hưởng thiết bị khác hoặc lịch sử các Site khác.")
                        .font(.caption)
                        .foregroundStyle(DSColor.inkMuted)
                }
            }
        }
    }

    // MARK: - 1a. Configurable Three-Shift Working Hours (v2.12.0)

    private var shiftScheduleSettingsSection: some View {
        let validationErr = shiftConfigDraft.validationError()
        let hasUnsaved = shiftConfigDraft != store.activeSiteShiftConfig
        return VStack(alignment: .leading, spacing: DSSpacing.sm) {
            DSSectionHeader(title: "Giờ làm việc theo ca · \(store.activeSiteName)")
            DSCard {
                VStack(alignment: .leading, spacing: DSSpacing.sm) {
                    ForEach(WorkShift.allCases) { shift in
                        let startBinding = Binding<Int>(
                            get: { shiftConfigDraft.range(for: shift).startMinute },
                            set: { newStart in
                                var r = shiftConfigDraft.range(for: shift)
                                r.startMinute = newStart
                                shiftConfigDraft.setRange(r, for: shift)
                                shiftConfigError = nil
                            }
                        )
                        let endBinding = Binding<Int>(
                            get: { shiftConfigDraft.range(for: shift).endMinute },
                            set: { newEnd in
                                var r = shiftConfigDraft.range(for: shift)
                                r.endMinute = newEnd
                                shiftConfigDraft.setRange(r, for: shift)
                                shiftConfigError = nil
                            }
                        )

                        VStack(alignment: .leading, spacing: 6) {
                            Text(shift.displayNameVietnamese)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DSColor.inkPrimary)
                            DSTimeMinuteDropdown(
                                title: "Bắt đầu",
                                minute: startBinding,
                                minMinute: 0,
                                maxMinute: 23 * 60 + 50
                            )
                            DSTimeMinuteDropdown(
                                title: "Kết thúc",
                                minute: endBinding,
                                minMinute: 5,
                                maxMinute: 23 * 60 + 55
                            )
                        }
                        if shift != .evening {
                            Divider()
                        }
                    }

                    if let err = shiftConfigError ?? validationErr {
                        Text(err)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DSColor.destructive)
                    }

                    Button {
                        if let err = shiftConfigDraft.validationError() {
                            shiftConfigError = err
                            return
                        }
                        shiftConfigError = nil
                        if store.updateSiteShiftConfig(shiftConfigDraft) {
                            DSHaptics.success()
                        }
                    } label: {
                        Text("Lưu giờ làm việc theo ca")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(DSActionButtonStyle(variant: .primary))
                    .disabled(validationErr != nil || !hasUnsaved)
                    .opacity((validationErr != nil || !hasUnsaved) ? 0.5 : 1.0)

                    Text("Áp dụng cho chấm công mới tại Site \(store.activeSiteName). Không thay đổi dữ liệu hoặc lịch tự ra ca đã ghi nhận trước đó.")
                        .font(.caption)
                        .foregroundStyle(DSColor.inkMuted)
                }
            }
        }
    }

    // MARK: - 1b. Equipment Management Quick Access (Scoped to Active Site)

    private var equipmentQuickManageSection: some View {
        let activeSiteId = store.resolvedDefaultSiteId
        let avail = AttendanceService.equipmentAvailability(in: store.db, siteId: activeSiteId)
        let deleted = store.db.equipment.filter { $0.isDeleted && (activeSiteId == nil || $0.siteId == activeSiteId) }.sorted(by: VietnameseSearch.compareEquipment)
        return VStack(alignment: .leading, spacing: DSSpacing.sm) {
            DSSectionHeader(title: "Mã máy · \(store.activeSiteName)")
            DSCard {
                DisclosureGroup(
                    "Mã máy (\(avail.available.count) sẵn sàng · \(avail.occupied.count) đang dùng)",
                    isExpanded: $showEquipmentManagement
                ) {
                    VStack(spacing: DSSpacing.sm) {
                        ForEach(avail.available) { eq in
                            HStack(spacing: DSSpacing.sm) {
                                Label(eq.code, systemImage: "camera.fill")
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                Spacer()
                                Button("Xóa", role: .destructive) {
                                    equipmentPendingDelete = eq
                                }
                                .font(.caption.weight(.semibold))
                            }
                        }
                        if !deleted.isEmpty {
                            Divider()
                            ForEach(deleted) { eq in
                                HStack {
                                    Label("\(eq.code) (đã xóa)", systemImage: "camera")
                                        .font(.caption)
                                        .foregroundStyle(DSColor.inkMuted)
                                    Spacer()
                                    Button("Khôi phục") {
                                        _ = store.restoreEquipment(id: eq.id)
                                    }
                                    .font(.caption.weight(.semibold))
                                }
                            }
                        }
                    }
                    .padding(.top, DSSpacing.sm)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DSColor.inkPrimary)
            }
        }
    }

    // MARK: - 2. Plain-Vietnamese Sync & Device Connection

    private var syncConnectionSection: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            DSSectionHeader(title: "Đồng bộ dữ liệu")
            DSCard {
                VStack(alignment: .leading, spacing: DSSpacing.md) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.auth.isPaired ? "Đã kết nối máy chủ" : "Chưa kết nối máy chủ")
                                .font(.headline)
                                .foregroundStyle(DSColor.inkPrimary)
                            Text(store.isOnline ? "Mạng sẵn sàng" : "Đang ngoại tuyến")
                                .font(.caption)
                                .foregroundStyle(store.isOnline ? DSColor.success : DSColor.inkMuted)
                        }
                        Spacer()
                        DSStatusPill(
                            text: friendlySyncStatus,
                            tone: store.unresolvedConflictsCount > 0 ? .destructive : (store.pendingChangesCount > 0 ? .warning : (store.auth.isPaired ? .active : .neutral))
                        )
                    }

                    if store.pendingChangesCount > 0 {
                        Text("Còn \(store.pendingChangesCount) thay đổi trên máy đang chờ lưu lên máy chủ.")
                            .font(.caption)
                            .foregroundStyle(DSColor.warning)
                    }

                    if let last = store.db.syncMetadata.lastSyncedAt {
                        Text("Đồng bộ gần nhất: \(last.formatted(date: .numeric, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(DSColor.inkSecondary)
                    }

                    if let lastErr = store.db.syncMetadata.lastError, !lastErr.isEmpty {
                        DSBanner(icon: "exclamationmark.triangle.fill", title: "Đồng bộ gặp sự cố", message: lastErr, tone: .destructive)
                    }

                    if store.auth.isPaired {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: DSSpacing.sm) {
                                syncNowButton
                                connectionCheckButton
                            }
                            VStack(spacing: DSSpacing.sm) {
                                syncNowButton
                                connectionCheckButton
                            }
                        }

                        if let report = connectionCheckReport {
                            connectionCheckResultBanner(report)
                        }

                        Divider()

                        Button("Ngắt kết nối thiết bị này", role: .destructive) {
                            showRevokeConfirm = true
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(DSColor.destructive)
                    } else {
                        TextField("Nhập mã ghép nối (VD: ABCD-1234)", text: $pairingCode)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .font(.body.monospaced())
                            .padding(11)
                            .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 10))

                        TextField("Tên thiết bị (tùy chọn)", text: $customDeviceName)
                            .padding(11)
                            .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 10))

                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: DSSpacing.sm) {
                                pairDeviceButton
                                connectionCheckButton
                            }
                            VStack(spacing: DSSpacing.sm) {
                                pairDeviceButton
                                connectionCheckButton
                            }
                        }

                        if let report = connectionCheckReport {
                            connectionCheckResultBanner(report)
                        }
                    }
                }
            }
        }
    }

    private var syncNowButton: some View {
        Button {
            Task { await store.syncNow() }
        } label: {
            HStack(spacing: 6) {
                if store.isSyncing {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
                Text("Đồng bộ ngay")
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .buttonStyle(DSActionButtonStyle(variant: .primary))
        .disabled(store.isSyncing || !store.canSync)
    }

    private var pairDeviceButton: some View {
        Button {
            Task {
                isPairing = true
                defer { isPairing = false }
                do {
                    _ = try await store.auth.pair(pairingCode: pairingCode, customDeviceName: customDeviceName)
                    pairingCode = ""
                    connectionCheckReport = nil
                    store.showToast("Kết nối thiết bị thành công")
                    await store.syncNow(silentOnSuccess: true)
                } catch {
                    store.errorBanner = error.localizedDescription
                }
            }
        } label: {
            HStack(spacing: 6) {
                if isPairing { ProgressView().tint(.white) }
                Label("Kết nối thiết bị", systemImage: "link.badge.plus")
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .buttonStyle(DSActionButtonStyle(variant: .primary))
        .disabled(isPairing || pairingCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !store.isOnline)
    }

    private var connectionCheckButton: some View {
        Button {
            guard !isTestingConnection else { return }
            DSHaptics.selection()
            Task {
                isTestingConnection = true
                defer { isTestingConnection = false }
                let report = await store.auth.verifyConnectionReadiness()
                connectionCheckReport = report
                if report.isSuccess {
                    DSHaptics.success()
                } else {
                    DSHaptics.warning()
                }
            }
        } label: {
            HStack(spacing: 6) {
                if isTestingConnection {
                    ProgressView()
                        .tint(DSColor.contrastInk)
                } else {
                    Image(systemName: "checkmark.shield.fill")
                }
                Text(isTestingConnection ? "Đang kiểm tra..." : "Kiểm tra kết nối")
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
        }
        .buttonStyle(DSActionButtonStyle(variant: .primaryContrast))
        .disabled(isTestingConnection)
        .accessibilityLabel("Kiểm tra kết nối máy chủ, cơ sở dữ liệu và xác thực thiết bị")
    }

    private func connectionCheckResultBanner(_ report: ConnectionCheckReport) -> some View {
        let tone: DSStatusTone = report.isSuccess ? .active : (report.failureKind == .notPaired ? .warning : .destructive)
        let icon = report.isSuccess ? "checkmark.circle.fill" : (report.failureKind == .notPaired ? "exclamationmark.circle.fill" : "xmark.octagon.fill")
        let detail: String = {
            if report.isSuccess, let device = report.deviceName, !device.isEmpty {
                return "\(report.message) (\(device))"
            }
            return report.message
        }()
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tone.foreground)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(report.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tone.foreground)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(DSColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
        }
        .padding(11)
        .background(tone.background, in: RoundedRectangle(cornerRadius: DSRadius.sm))
    }

    private var friendlySyncStatus: String {
        switch store.syncState {
        case .offline: return "Ngoại tuyến"
        case .syncing: return "Đang đồng bộ"
        case .pending: return "Chờ đồng bộ"
        case .failedRetryScheduled: return "Sẽ thử lại"
        case .conflicted: return "Cần chọn bản lưu"
        case .unauthorized: return "Cần kết nối lại"
        case .failedPermanent: return "Có lỗi"
        case .idle: return store.auth.isPaired ? "Đã đồng bộ" : "Chưa kết nối"
        }
    }

    // MARK: - 3. Sync Conflicts

    @ViewBuilder
    private var conflictsSection: some View {
        if !store.db.conflicts.isEmpty {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                DSSectionHeader(title: "Mục cần xác nhận đồng bộ", trailingText: "\(store.db.conflicts.count)")
                ForEach(store.db.conflicts) { conflict in
                    DSCard(borderColor: DSColor.destructive.opacity(0.4)) {
                        VStack(alignment: .leading, spacing: DSSpacing.sm) {
                            Text(conflict.title)
                                .font(.subheadline.bold())
                            Text("Trên iPhone: \(conflict.localDescription)")
                                .font(.caption)
                                .foregroundStyle(DSColor.primaryText)
                            Text("Trên máy chủ: \(conflict.remoteDescription)")
                                .font(.caption)
                                .foregroundStyle(DSColor.evening)
                            HStack(spacing: DSSpacing.sm) {
                                ForEach(conflict.allowedChoices, id: \.self) { choice in
                                    Button(choice.displayTitleVietnamese) {
                                        store.resolveConflict(conflict, choice: choice)
                                    }
                                    .buttonStyle(DSActionButtonStyle(variant: (choice == .keepLocal || choice == .discardLocalAndAcceptServer) ? .compactPrimary : .compactSecondary))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 4. Payroll Rules

    private var payrollRulesSection: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            DSSectionHeader(title: "Quy tắc tính lương")
            DSCard {
                VStack(alignment: .leading, spacing: DSSpacing.md) {
                    ForEach(store.db.payrollRules.sorted(by: { $0.effectiveFrom > $1.effectiveFrom })) { rule in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Áp dụng từ \(rule.effectiveFrom.displayDDMMYYYY)")
                                .font(.subheadline.weight(.semibold))
                            Text("<\(rule.thresholdMinutes / 60)h: \(CurrencyFormatter.formatVND(rule.rateBelowThresholdVND))/h · ≥\(rule.thresholdMinutes / 60)h: \(CurrencyFormatter.formatVND(rule.rateAtOrAboveThresholdVND))/h · Làm tròn lên \(CurrencyFormatter.formatVND(PayrollRule.universalRoundingStepVND))")
                                .font(.caption)
                                .foregroundStyle(DSColor.inkSecondary)
                        }
                    }

                    Button {
                        showAddRule.toggle()
                    } label: {
                        Label("Thêm mức lương mới (giữ nguyên lịch sử cũ)", systemImage: "plus.circle")
                    }
                    .buttonStyle(DSActionButtonStyle(variant: .subtle))

                    if showAddRule {
                        VStack(spacing: DSSpacing.sm) {
                            DatePicker(
                                "Ngày bắt đầu áp dụng",
                                selection: Binding(
                                    get: { newRuleDate.toStartOfDayDate() },
                                    set: { newRuleDate = WorkDate(date: $0) }
                                ),
                                displayedComponents: .date
                            )
                            .environment(\.locale, Locale(identifier: "vi_VN"))
                            TextField("Mốc giờ/ngày (mặc định 8)", text: $newThresholdHours).keyboardType(.numberPad).padding(10).background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
                            TextField("Đơn giá dưới mốc (VNĐ/h)", text: $newRateBelow).keyboardType(.numberPad).padding(10).background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
                            TextField("Đơn giá từ mốc trở lên (VNĐ/h)", text: $newRateAbove).keyboardType(.numberPad).padding(10).background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
                            HStack {
                                Text("Làm tròn lương ngày")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(DSColor.inkSecondary)
                                Spacer()
                                Text("Làm tròn lên 1.000 đ (cố định)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DSColor.inkPrimary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
                            Button("Lưu quy tắc mới") {
                                let h = Int(newThresholdHours) ?? 8
                                let below = Int(newRateBelow) ?? 25_000
                                let above = Int(newRateAbove) ?? 30_000
                                if store.addPayrollRule(
                                    effectiveFrom: newRuleDate,
                                    thresholdMinutes: h * 60,
                                    rateBelow: below,
                                    rateAtOrAbove: above
                                ) {
                                    DSHaptics.success()
                                    showAddRule = false
                                }
                            }
                            .buttonStyle(DSActionButtonStyle(variant: .primary))
                        }
                    }
                }
            }
        }
    }

    // MARK: - 5. Backup, Restore & Excel Import

    private var backupAndImportSection: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            DSSectionHeader(title: "Sao lưu & Nhập Excel")
            DSCard {
                VStack(spacing: DSSpacing.sm) {
                    Button {
                        if let url = store.exportBackupFile() {
                            backupURL = url
                            showBackupShare = true
                        }
                    } label: {
                        Label("Sao lưu toàn bộ dữ liệu (.json)", systemImage: "externaldrive.badge.plus")
                    }
                    .buttonStyle(DSActionButtonStyle(variant: .secondary))

                    Button {
                        showRestorePicker = true
                    } label: {
                        Label("Khôi phục từ tệp sao lưu (.json)", systemImage: "arrow.counterclockwise.circle")
                    }
                    .buttonStyle(DSActionButtonStyle(variant: .subtle))

                    Button {
                        showXLSXImportPicker = true
                    } label: {
                        Label("Nhập bảng chấm công tuần từ Excel (.xlsx)", systemImage: "doc.badge.plus")
                    }
                    .buttonStyle(DSActionButtonStyle(variant: .subtle))
                }
            }
        }
    }

    // MARK: - 6. Collapsible Technical Info & Audit Log

    private var diagnosticsSection: some View {
        DSCard {
            DisclosureGroup("Thông tin kỹ thuật & Nhật ký", isExpanded: $showTechnicalDiagnostics) {
                VStack(alignment: .leading, spacing: DSSpacing.md) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Địa chỉ máy chủ")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DSColor.inkSecondary)
                        TextField("https://il.esma.eu.org", text: Binding(
                            get: { store.auth.serverBaseURLString },
                            set: { store.auth.serverBaseURLString = $0 }
                        ))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .font(.caption.monospaced())
                        .padding(9)
                        .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
                        .disabled(store.auth.isPaired)
                    }

                    if store.auth.isPaired {
                        HStack {
                            Text("Thiết bị:")
                                .font(.caption)
                                .foregroundStyle(DSColor.inkSecondary)
                            Text(store.auth.deviceName ?? "iPhone")
                                .font(.caption.weight(.semibold))
                            Spacer()
                            if store.db.syncMetadata.lastSyncSeq > 0 {
                                Text("Mốc #\(store.db.syncMetadata.lastSyncSeq)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(DSColor.inkMuted)
                            }
                        }
                    }

                    if !store.db.auditLog.isEmpty {
                        Divider()
                        Text("Thay đổi gần đây (\(store.db.auditLog.count))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DSColor.inkSecondary)
                        ForEach(store.db.auditLog.sorted(by: { $0.timestamp > $1.timestamp }).prefix(12)) { ev in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ev.summary)
                                    .font(.caption.weight(.medium))
                                Text(ev.timestamp.formatted(date: .numeric, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(DSColor.inkMuted)
                            }
                        }
                    }
                }
                .padding(.top, DSSpacing.md)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(DSColor.inkSecondary)
        }
    }
}
