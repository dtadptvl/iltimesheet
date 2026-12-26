import SwiftUI
import ILTimesheetCore

/// Dedicated Site Management screen (`Quản lý Site`) accessible from Settings.
/// Supports creating, renaming (preserving UUID & linked records), selecting active working Site,
/// archiving historical Sites (blocking when active sessions/custody exist), restoring archived Sites,
/// viewing historical attendance/payroll for archived Sites, and deleting genuinely empty Sites only.
struct SiteManagementView: View {
    @EnvironmentObject private var store: AppStore
    @State private var searchText = ""

    var body: some View {
        ScrollView {
            VStack(spacing: DSSpacing.md) {
                SiteManagementListContent(searchText: searchText)
                    .environmentObject(store)
            }
            .padding(DSSpacing.lg)
        }
        .background(DSColor.canvas)
        .navigationTitle("Quản lý Site")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Tìm tên Site...")
    }
}

/// Reusable Site management list body used by both Settings -> `Quản lý Site` and Workers -> `Site` sub-tab.
struct SiteManagementListContent: View {
    @EnvironmentObject private var store: AppStore
    let searchText: String

    @State private var newSiteName = ""
    @State private var sitePendingRename: WorkSite? = nil
    @State private var renameInput = ""
    @State private var sitePendingArchive: WorkSite? = nil
    @State private var sitePendingDelete: WorkSite? = nil
    @State private var archivedHistorySite: WorkSite? = nil

    private var activeSites: [WorkSite] {
        let base = store.activeOperationalSites
        guard !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return base }
        return base.filter { VietnameseSearch.matches(query: searchText, target: $0.name) }
    }

    private var archivedSites: [WorkSite] {
        let base = store.archivedSites
        guard !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return base }
        return base.filter { VietnameseSearch.matches(query: searchText, target: $0.name) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.md) {
            // Inline Create Site Bar
            DSCard(padding: DSSpacing.md) {
                VStack(alignment: .leading, spacing: DSSpacing.sm) {
                    Text("Thêm Site mới")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DSColor.inkPrimary)
                    HStack(spacing: DSSpacing.sm) {
                        TextField("Tên Site (VD: Khu B, Xưởng 2...)", text: $newSiteName)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 42)
                            .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: DSRadius.sm))
                        Button("Tạo") {
                            let name = newSiteName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !name.isEmpty else { return }
                            if let created = store.findOrCreateSite(name: name) {
                                DSHaptics.success()
                                newSiteName = ""
                                store.showToast("Đã thêm Site: \(created.name)")
                            }
                        }
                        .buttonStyle(DSActionButtonStyle(variant: .compactPrimary))
                        .frame(minHeight: 42)
                        .disabled(newSiteName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Text("Mỗi Site hoạt động như một không gian chấm công, mã máy và trả lương độc lập.")
                        .font(.caption)
                        .foregroundStyle(DSColor.inkMuted)
                }
            }

            // Active Operational Sites
            DSSectionHeader(title: "Site đang hoạt động", trailingText: "\(activeSites.count)")

            if activeSites.isEmpty {
                DSCard(padding: DSSpacing.md) {
                    Text("Không tìm thấy Site đang hoạt động.")
                        .font(.subheadline)
                        .foregroundStyle(DSColor.inkSecondary)
                }
            } else {
                ForEach(activeSites) { site in
                    activeSiteRow(site)
                }
            }

            // Archived Sites (Historical Data Preserved, Restorable, Excluded from Ordinary Selectors)
            if !archivedSites.isEmpty {
                DSSectionHeader(title: "Site đã lưu trữ", trailingText: "\(archivedSites.count)")
                Text("Site đã lưu trữ bị ẩn khỏi danh sách chọn ca mới để tránh chấm công nhầm, nhưng toàn bộ lịch sử chấm công, lương và thanh toán vẫn được giữ nguyên.")
                    .font(.caption)
                    .foregroundStyle(DSColor.inkMuted)
                    .padding(.horizontal, DSSpacing.xxs)

                ForEach(archivedSites) { site in
                    archivedSiteRow(site)
                }
            }
        }
        .sheet(item: $sitePendingRename) { site in
            NavigationStack {
                Form {
                    Section("Đổi tên Site") {
                        TextField("Tên Site mới", text: $renameInput)
                            .textInputAutocapitalization(.words)
                        Text("Đổi tên giữ nguyên toàn bộ nhân công, mã máy, chấm công, trả lương và báo cáo của Site này.")
                            .font(.caption)
                            .foregroundStyle(DSColor.inkSecondary)
                    }
                }
                .navigationTitle("Đổi tên Site")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Hủy") { sitePendingRename = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Lưu") {
                            if store.renameSite(id: site.id, newName: renameInput) {
                                DSHaptics.success()
                                sitePendingRename = nil
                            }
                        }
                        .disabled(renameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .presentationDetents([.height(260)])
        }
        .confirmationDialog(
            sitePendingArchive.map { "Lưu trữ Site \"\($0.name)\"?" } ?? "Lưu trữ Site?",
            isPresented: Binding(
                get: { sitePendingArchive != nil },
                set: { if !$0 { sitePendingArchive = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Lưu trữ Site") {
                if let site = sitePendingArchive {
                    if store.archiveSite(id: site.id) {
                        DSHaptics.success()
                    }
                }
                sitePendingArchive = nil
            }
            Button("Hủy", role: .cancel) { sitePendingArchive = nil }
        } message: {
            if let site = sitePendingArchive {
                Text("Site \"\(site.name)\" sẽ được ẩn khỏi danh sách chọn làm việc và chặn chấm công mới cho đến khi khôi phục. Mọi lịch sử chấm công, bảng lương và thanh toán vẫn giữ nguyên.")
            }
        }
        .confirmationDialog(
            sitePendingDelete.map { "Xóa Site trống \"\($0.name)\"?" } ?? "Xóa Site trống?",
            isPresented: Binding(
                get: { sitePendingDelete != nil },
                set: { if !$0 { sitePendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Xóa vĩnh viễn Site trống", role: .destructive) {
                if let site = sitePendingDelete {
                    if store.deleteEmptySite(id: site.id) {
                        DSHaptics.success()
                    }
                }
                sitePendingDelete = nil
            }
            Button("Hủy", role: .cancel) { sitePendingDelete = nil }
        } message: {
            if let site = sitePendingDelete {
                Text("Site \"\(site.name)\" hoàn toàn trống (không có nhân công, mã máy, chấm công hay thanh toán nào). Hành động này không thể hoàn tác.")
            }
        }
        .sheet(item: $archivedHistorySite) { site in
            ArchivedSiteHistorySheet(site: site)
                .environmentObject(store)
        }
    }

    private func activeSiteRow(_ site: WorkSite) -> some View {
        let isCurrent = (site.id == store.resolvedDefaultSiteId)
        let stats = store.siteUsageStats(for: site.id)
        return DSCard(padding: DSSpacing.md, borderColor: isCurrent ? DSColor.primaryBorder : DSColor.border) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: DSSpacing.sm) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(site.name)
                                .font(.headline)
                                .foregroundStyle(DSColor.inkPrimary)
                            if isCurrent {
                                DSStatusPill(text: "Đang chọn", icon: "checkmark", tone: .completed)
                            }
                        }
                        Text("\(stats.activeWorkersCount) nhân công · \(stats.activeEquipmentCount) mã máy")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(DSColor.inkSecondary)
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 6) {
                        if !isCurrent {
                            Button("Chọn") {
                                DSHaptics.selection()
                                store.setDefaultSite(id: site.id)
                                store.showToast("Đã chuyển sang Site: \(site.name)")
                            }
                            .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                            .frame(minHeight: 40)
                        }

                        Menu {
                            if !isCurrent {
                                Button {
                                    DSHaptics.selection()
                                    store.setDefaultSite(id: site.id)
                                    store.showToast("Đã chuyển sang Site: \(site.name)")
                                } label: {
                                    Label("Chọn làm Site đang làm việc", systemImage: "checkmark.circle")
                                }
                            }

                            Button {
                                renameInput = site.name
                                sitePendingRename = site
                            } label: {
                                Label("Đổi tên Site", systemImage: "pencil")
                            }

                            Divider()

                            Button {
                                sitePendingArchive = site
                            } label: {
                                Label("Lưu trữ Site", systemImage: "archivebox")
                            }
                            .disabled(!stats.canArchive)

                            if stats.isGenuinelyEmpty {
                                Button(role: .destructive) {
                                    sitePendingDelete = site
                                } label: {
                                    Label("Xóa Site trống", systemImage: "trash")
                                }
                                .disabled(!stats.canDeleteEmpty)
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DSColor.inkSecondary)
                                .frame(width: 40, height: 40)
                                .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .accessibilityLabel("Tùy chọn Site \(site.name)")
                    }
                }

                if stats.hasActiveBlockers {
                    Label("Đang có \(stats.activeSessionsCount) phiên mở / \(stats.activeCustodyCount) máy đang giao · Chốt ca trước khi lưu trữ", systemImage: "clock.fill")
                        .font(.caption)
                        .foregroundStyle(DSColor.warning)
                } else if !stats.isGenuinelyEmpty {
                    Text("Có dữ liệu lịch sử · Chỉ cho phép Lưu trữ (không xóa vĩnh viễn)")
                        .font(.caption)
                        .foregroundStyle(DSColor.inkMuted)
                } else if stats.otherActiveSitesCount == 0 {
                    Text("Cần ít nhất một Site đang hoạt động")
                        .font(.caption)
                        .foregroundStyle(DSColor.inkMuted)
                }
            }
        }
    }

    private func archivedSiteRow(_ site: WorkSite) -> some View {
        let stats = store.siteUsageStats(for: site.id)
        return DSCard(padding: DSSpacing.md) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: DSSpacing.sm) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(site.name)
                                .font(.headline)
                                .foregroundStyle(DSColor.inkSecondary)
                            DSStatusPill(text: "Đã lưu trữ", tone: .neutral)
                        }
                        Text("\(stats.activeWorkersCount) nhân công · \(stats.activeEquipmentCount) mã máy")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(DSColor.inkMuted)
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 6) {
                        Button("Khôi phục") {
                            if store.restoreSite(id: site.id) {
                                DSHaptics.success()
                            }
                        }
                        .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                        .frame(minHeight: 40)

                        Menu {
                            Button {
                                archivedHistorySite = site
                            } label: {
                                Label("Xem lịch sử & bảng lương", systemImage: "clock.arrow.circlepath")
                            }
                            Button {
                                renameInput = site.name
                                sitePendingRename = site
                            } label: {
                                Label("Đổi tên Site", systemImage: "pencil")
                            }
                            if stats.isGenuinelyEmpty {
                                Divider()
                                Button(role: .destructive) {
                                    sitePendingDelete = site
                                } label: {
                                    Label("Xóa Site trống", systemImage: "trash")
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DSColor.inkSecondary)
                                .frame(width: 40, height: 40)
                                .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .accessibilityLabel("Tùy chọn Site lưu trữ \(site.name)")
                    }
                }

                Button {
                    archivedHistorySite = site
                } label: {
                    Label("Xem lịch sử chấm công & lương (chỉ đọc)", systemImage: "doc.text.magnifyingglass")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DSColor.primaryText)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Read-only historical attendance, payroll & payment inspector for an archived Site,
/// ensuring historical records remain fully accessible without permitting new operational attendance until restored.
private struct ArchivedSiteHistorySheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let site: WorkSite
    @State private var cycleStart: WorkDate = WorkDate.defaultPayrollCycleStart()

    private var legacySiteId: UUID? { store.legacyDefaultSiteId }

    private var siteSessions: [AttendanceSession] {
        store.db.sessions
            .filter { !$0.isDeleted && AttendanceService.sessionMatchesSite($0, siteId: site.id, legacyDefaultSiteId: legacySiteId) }
            .sorted { $0.workDate > $1.workDate }
    }

    private var cyclePayrolls: [WeeklyWorkerPayroll] {
        store.db.workers
            .map { worker in
                PayrollEngine.weeklyPayroll(
                    worker: worker,
                    weekStart: cycleStart,
                    sessions: store.db.sessions,
                    payments: store.db.payments,
                    equipment: store.db.equipment,
                    sites: store.db.sites,
                    rules: store.db.payrollRules,
                    siteId: site.id,
                    legacyDefaultSiteId: legacySiteId
                )
            }
            .filter { $0.scopedAttendanceDayCount > 0 || ($0.worker.siteId == site.id && $0.totalPaidVND > 0) }
            .sorted { VietnameseSearch.compareWorkers($0.worker, $1.worker) }
    }

    private var recentDates: [WorkDate] {
        Array(Set(siteSessions.map(\.workDate))).sorted(by: >)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.md) {
                    DSBanner(
                        icon: "archivebox.fill",
                        title: "Site đã lưu trữ · Chế độ xem lịch sử",
                        message: "Mọi dữ liệu chấm công, bảng lương và thanh toán được bảo toàn. Khôi phục Site nếu muốn chấm công mới.",
                        tone: .neutral
                    )

                    // 7-day cycle navigation
                    DSCard(padding: DSSpacing.md) {
                        VStack(spacing: DSSpacing.sm) {
                            HStack {
                                Button {
                                    cycleStart = cycleStart.addingDays(-7)
                                } label: {
                                    Image(systemName: "chevron.left")
                                        .frame(width: 38, height: 38)
                                        .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Kỳ trước")

                                Spacer()

                                Text("Kỳ \(cycleStart.displayDDMM) – \(cycleStart.cycleEnd.displayDDMMYYYY)")
                                    .font(.subheadline.bold().monospacedDigit())
                                    .foregroundStyle(DSColor.inkPrimary)

                                Spacer()

                                Button {
                                    cycleStart = cycleStart.addingDays(7)
                                } label: {
                                    Image(systemName: "chevron.right")
                                        .frame(width: 38, height: 38)
                                        .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Kỳ sau")
                            }

                            let totalWage = cyclePayrolls.reduce(0) { $0 + $1.scopedWageVND }
                            let totalPaid = cyclePayrolls.reduce(0) { $0 + $1.totalPaidVND }
                            let totalOut = cyclePayrolls.reduce(0) { $0 + max(0, $1.outstandingVND) }
                            HStack(spacing: DSSpacing.sm) {
                                DSMetricTile(title: "Lương kỳ", value: CurrencyFormatter.formatVND(totalWage, includeSymbol: false), subtitle: "VNĐ", tone: .completed)
                                DSMetricTile(title: "Đã trả", value: CurrencyFormatter.formatVND(totalPaid, includeSymbol: false), subtitle: "VNĐ", tone: .active)
                                DSMetricTile(title: "Còn lại", value: CurrencyFormatter.formatVND(totalOut, includeSymbol: false), subtitle: "VNĐ", tone: totalOut > 0 ? .warning : .neutral)
                            }
                        }
                    }

                    DSSectionHeader(title: "Bảng lương trong kỳ", trailingText: "\(cyclePayrolls.count) người")
                    if cyclePayrolls.isEmpty {
                        DSCard(padding: DSSpacing.md) {
                            Text("Không có chấm công trong kỳ này.")
                                .font(.subheadline)
                                .foregroundStyle(DSColor.inkSecondary)
                        }
                    } else {
                        ForEach(cyclePayrolls) { p in
                            DSCard(padding: DSSpacing.md) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(p.worker.displayNameWithBirthYear)
                                            .font(.subheadline.bold())
                                            .foregroundStyle(DSColor.inkPrimary)
                                        Text("\(p.scopedAttendanceDayCount) ngày · \(MinuteFormatter.formatDurationShortVietnamese(p.scopedMinutes))")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(DSColor.inkSecondary)
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 2) {
                                        Text(CurrencyFormatter.formatVND(p.scopedWageVND))
                                            .font(.subheadline.bold().monospacedDigit())
                                            .foregroundStyle(DSColor.primaryText)
                                        Text("Đã trả \(CurrencyFormatter.formatVND(p.totalPaidVND))")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(DSColor.inkSecondary)
                                    }
                                }
                            }
                        }
                    }

                    DSSectionHeader(title: "Các ngày có chấm công", trailingText: "\(recentDates.count) ngày")
                    if recentDates.isEmpty {
                        DSCard(padding: DSSpacing.md) {
                            Text("Chưa có dữ liệu chấm công lịch sử.")
                                .font(.subheadline)
                                .foregroundStyle(DSColor.inkSecondary)
                        }
                    } else {
                        DSCard(padding: DSSpacing.md) {
                            VStack(spacing: DSSpacing.xs) {
                                ForEach(recentDates.prefix(20), id: \.self) { day in
                                    let count = Set(siteSessions.filter { $0.workDate == day }.map(\.workerId)).count
                                    HStack {
                                        Text("\(day.weekdayVietnamese), \(day.displayDDMMYYYY)")
                                            .font(.subheadline.monospacedDigit())
                                            .foregroundStyle(DSColor.inkPrimary)
                                        Spacer()
                                        Text("\(count) nhân công")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(DSColor.inkSecondary)
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                        }
                    }
                }
                .padding(DSSpacing.lg)
            }
            .background(DSColor.canvas)
            .navigationTitle("Lịch sử · \(site.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
            .onAppear {
                if let latest = recentDates.first {
                    cycleStart = WorkDate.defaultPayrollCycleStart(for: latest)
                }
            }
        }
    }
}
