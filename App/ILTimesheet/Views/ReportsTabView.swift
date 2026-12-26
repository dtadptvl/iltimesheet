import SwiftUI
import ILTimesheetCore

struct ReportsTabView: View {
    @EnvironmentObject private var store: AppStore
    let onOpenSettings: () -> Void

    @State private var periodKind: ReportPeriodKind = .week
    @State private var anchorDate: WorkDate = .today()
    @State private var customStart: WorkDate = WorkDate.defaultPayrollCycleStart()
    @State private var customEnd: WorkDate = WorkDate.today()
    @State private var filterWorkerId: UUID? = nil
    @State private var filterSiteId: UUID? = nil
    @State private var didInitSiteFilter = false
    @State private var shareItems: [Any]? = nil

    private var query: ReportQuery {
        switch periodKind {
        case .week:
            return .week(containing: anchorDate, workerId: filterWorkerId, siteId: filterSiteId)
        case .month:
            return .month(year: anchorDate.year, month: anchorDate.month, workerId: filterWorkerId, siteId: filterSiteId)
        case .quarter:
            return .quarter(year: anchorDate.year, quarter: anchorDate.quarter, workerId: filterWorkerId, siteId: filterSiteId)
        case .year:
            return .year(anchorDate.year, workerId: filterWorkerId, siteId: filterSiteId)
        case .custom:
            return ReportQuery(periodKind: .custom, startDate: customStart, endDate: customEnd, workerId: filterWorkerId, siteId: filterSiteId)
        }
    }

    var body: some View {
        let currentQuery = query
        let currentReport = ReportingEngine.generate(query: currentQuery, db: store.db)
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: DSSpacing.md) {
                    DSActiveSiteBar(
                        activeSiteName: store.activeSiteName,
                        sites: VietnameseSearch.searchSites(query: "", in: store.db.sites),
                        activeSiteId: store.resolvedDefaultSiteId,
                        onSelectSite: { site in
                            store.setDefaultSite(id: site.id)
                            store.showToast("Đã chuyển sang Site: \(site.name)")
                        },
                        onOpenSettings: onOpenSettings
                    )

                    periodAndFilterCard(report: currentReport)
                    headlineLedgerCard(report: currentReport)

                    if !currentReport.incompleteWarnings.isEmpty {
                        DSBanner(
                            icon: "exclamationmark.triangle.fill",
                            title: "Có \(currentReport.incompleteWarnings.count) cảnh báo thiếu giờ / mã máy",
                            message: currentReport.incompleteWarnings.prefix(3).map { "\($0.workerDisplayName) (\($0.workDate.displayDDMM)): \($0.message)" }.joined(separator: "\n"),
                            tone: .warning
                        )
                    }

                    if !currentReport.timeSeries.isEmpty {
                        timeSeriesCard(report: currentReport)
                    }

                    workerBreakdownSection(report: currentReport)
                    exportSection(report: currentReport, query: currentQuery)
                }
                .padding(.horizontal, DSSpacing.lg)
                .padding(.top, DSSpacing.sm)
                .padding(.bottom, DSSpacing.xl)
            }
            .background(DSColor.canvas)
            .navigationTitle("Báo cáo")
            .onAppear {
                if !didInitSiteFilter {
                    filterSiteId = store.resolvedDefaultSiteId
                    didInitSiteFilter = true
                }
            }
            .onChange(of: store.defaultSiteId) { _, _ in
                filterSiteId = store.resolvedDefaultSiteId
                filterWorkerId = nil
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    SyncToolbarButton(onOpenSettings: onOpenSettings)
                }
            }
            .sheet(isPresented: Binding(
                get: { shareItems != nil },
                set: { if !$0 { shareItems = nil } }
            )) {
                if let shareItems {
                    ShareSheet(items: shareItems)
                }
            }
        }
    }

    // MARK: - Period & Filter Card

    private func periodAndFilterCard(report: ReportSummary) -> some View {
        DSCard(padding: DSSpacing.md) {
            VStack(spacing: DSSpacing.md) {
                HStack(spacing: 4) {
                    ForEach(ReportPeriodKind.allCases, id: \.self) { kind in
                        let isSelected = periodKind == kind
                        Button {
                            DSHaptics.selection()
                            periodKind = kind
                        } label: {
                            Text(kind.displayNameVietnamese)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .foregroundStyle(isSelected ? .white : DSColor.inkPrimary)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 38)
                                .background(isSelected ? DSColor.primary : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 12))

                if periodKind == .custom {
                    VStack(spacing: DSSpacing.sm) {
                        DatePicker(
                            "Từ ngày",
                            selection: Binding(
                                get: { customStart.toStartOfDayDate() },
                                set: { customStart = WorkDate(date: $0) }
                            ),
                            displayedComponents: .date
                        )
                        .environment(\.locale, Locale(identifier: "vi_VN"))
                        DatePicker(
                            "Đến ngày",
                            selection: Binding(
                                get: { customEnd.toStartOfDayDate() },
                                set: { customEnd = WorkDate(date: $0) }
                            ),
                            displayedComponents: .date
                        )
                        .environment(\.locale, Locale(identifier: "vi_VN"))
                    }
                } else {
                    HStack {
                        Button {
                            DSHaptics.selection()
                            shiftPeriod(-1)
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(DSColor.primaryText)
                                .frame(width: 38, height: 38)
                                .background(DSColor.primarySoft, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Kỳ trước")

                        Spacer()
                        Text(periodTitle)
                            .font(.headline)
                            .foregroundStyle(DSColor.inkPrimary)
                        Spacer()

                        Button {
                            DSHaptics.selection()
                            shiftPeriod(1)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(DSColor.primaryText)
                                .frame(width: 38, height: 38)
                                .background(DSColor.primarySoft, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Kỳ sau")
                    }
                }

                HStack(spacing: DSSpacing.sm) {
                    Menu {
                        Button("Tất cả nhân công") { filterWorkerId = nil }
                        ForEach(VietnameseSearch.searchWorkers(query: "", in: store.db.workers, includeInactive: true, siteId: filterSiteId)) { w in
                            Button(w.displayNameWithBirthYear) { filterWorkerId = w.id }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "person.2")
                            Text(filterWorkerId.flatMap { store.worker(by: $0)?.fullName } ?? "Tất cả nhân công")
                                .lineLimit(1)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(filterWorkerId != nil ? DSColor.primaryText : DSColor.inkPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 38)
                        .padding(.horizontal, 10)
                        .background(filterWorkerId != nil ? DSColor.primarySoft : DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 9))
                    }

                    Menu {
                        Button("Tất cả Site") { filterSiteId = nil }
                        ForEach(VietnameseSearch.searchSites(query: "", in: store.db.sites)) { s in
                            Button(s.name) { filterSiteId = s.id }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "building.2")
                            Text(store.site(by: filterSiteId)?.name ?? "Tất cả Site")
                                .lineLimit(1)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(filterSiteId != nil ? DSColor.primaryText : DSColor.inkPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 38)
                        .padding(.horizontal, 10)
                        .background(filterSiteId != nil ? DSColor.primarySoft : DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 9))
                    }
                }

                if report.isSiteAllocated {
                    Text("Lưu ý: Mốc 8h/ngày vẫn được tính trên tổng giờ cả ngày trước khi phân bổ lương theo Site.")
                        .font(.caption2)
                        .foregroundStyle(DSColor.inkSecondary)
                }
            }
        }
    }

    private var periodTitle: String {
        switch periodKind {
        case .week:
            return "Tuần \(query.startDate.displayDDMM) – \(query.endDate.displayDDMMYYYY)"
        case .month:
            return "Tháng \(anchorDate.month)/\(anchorDate.year)"
        case .quarter:
            return "Quý \(anchorDate.quarter)/\(anchorDate.year)"
        case .year:
            return "Năm \(anchorDate.year)"
        case .custom:
            return "\(query.startDate.displayDDMMYYYY) – \(query.endDate.displayDDMMYYYY)"
        }
    }

    // MARK: - Headline Ledger Summary (Architectural Single Card with Hairlines)

    private func headlineLedgerCard(report: ReportSummary) -> some View {
        DSCard(padding: DSSpacing.md) {
            VStack(spacing: DSSpacing.sm) {
                DSLedgerMetricStrip(items: [
                    DSLedgerMetric(id: "workers", label: "Nhân công (\(report.attendanceDayCount) ngày)", value: "\(report.uniqueWorkerCount)", tone: .completed),
                    DSLedgerMetric(id: "hours", label: report.isReconciled ? "Tổng giờ · Khớp" : "Tổng giờ · Kiểm tra", value: MinuteFormatter.formatDurationShortVietnamese(report.totalMinutes), tone: .neutral)
                ])
                Divider()
                DSLedgerMetricStrip(items: [
                    DSLedgerMetric(id: "payroll", label: "Tổng chi phí lương", value: CurrencyFormatter.formatVND(report.totalPayrollVND), tone: .completed),
                    DSLedgerMetric(id: "outstanding", label: "Đã trả \(CurrencyFormatter.formatVND(report.totalPaidVND))", value: CurrencyFormatter.formatVND(report.outstandingVND), tone: report.outstandingVND > 0 ? .warning : .active)
                ])
            }
        }
    }

    // MARK: - Time Series Card

    private func timeSeriesCard(report: ReportSummary) -> some View {
        let maxPayroll = max(1, report.timeSeries.map(\.totalPayrollVND).max() ?? 1)
        return DSCard(padding: DSSpacing.md) {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                Text("Chi phí & giờ làm theo thời gian")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DSColor.inkPrimary)

                ForEach(report.timeSeries) { bucket in
                    if bucket.totalPayrollVND > 0 || report.timeSeries.count <= 12 {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(bucket.label)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DSColor.inkPrimary)
                                Spacer()
                                Text("\(MinuteFormatter.formatDurationShortVietnamese(bucket.totalMinutes)) · \(CurrencyFormatter.formatVND(bucket.totalPayrollVND))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(DSColor.inkSecondary)
                            }
                            GeometryReader { geo in
                                let ratio = CGFloat(bucket.totalPayrollVND) / CGFloat(maxPayroll)
                                ZStack(alignment: .leading) {
                                    Capsule().fill(DSColor.surfaceMuted)
                                    Capsule()
                                        .fill(DSColor.primary)
                                        .frame(width: max(bucket.totalPayrollVND > 0 ? 6 : 0, geo.size.width * ratio))
                                }
                            }
                            .frame(height: 7)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    // MARK: - Worker Breakdown

    @ViewBuilder
    private func workerBreakdownSection(report: ReportSummary) -> some View {
        DSSectionHeader(title: "Chi tiết theo nhân công", trailingText: "\(report.workerRows.count) người")
        if report.workerRows.isEmpty {
            DSEmptyState(
                icon: "chart.bar.doc.horizontal",
                title: "Chưa có dữ liệu kỳ này",
                message: "Thay đổi kỳ báo cáo hoặc bộ lọc để xem dữ liệu chấm công và chi phí lương."
            )
        } else {
            ForEach(report.workerRows) { row in
                DSCard(padding: DSSpacing.md) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(row.worker.displayNameWithBirthYear)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(DSColor.inkPrimary)
                                if row.worker.isDeleted {
                                    DSStatusPill(text: "Đã xóa", tone: .neutral)
                                }
                            }
                            Text("\(row.attendanceDayCount) ngày · \(MinuteFormatter.formatDurationShortVietnamese(row.totalMinutes))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(DSColor.inkSecondary)
                            if !row.equipmentCodes.isEmpty {
                                Label(row.equipmentCodes.joined(separator: ", "), systemImage: "camera.fill")
                                    .font(.caption2)
                                    .foregroundStyle(DSColor.primaryText)
                            }
                            if !row.siteNames.isEmpty {
                                Text(row.siteNames.joined(separator: ", "))
                                    .font(.caption2)
                                    .foregroundStyle(DSColor.inkMuted)
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(CurrencyFormatter.formatVND(row.totalPayrollVND))
                                .font(.subheadline.bold().monospacedDigit())
                                .foregroundStyle(DSColor.primaryText)
                            if row.outstandingVND > 0 {
                                Text("Còn: \(CurrencyFormatter.formatVND(row.outstandingVND))")
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(DSColor.warning)
                            } else {
                                Text("Đã trả đủ")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(DSColor.success)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Export Section

    private func exportSection(report: ReportSummary, query: ReportQuery) -> some View {
        DSCard(padding: DSSpacing.md) {
            VStack(alignment: .leading, spacing: DSSpacing.md) {
                Text("Xuất & chia sẻ báo cáo")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DSColor.inkPrimary)

                HStack(spacing: DSSpacing.sm) {
                    Button {
                        exportXLSX(report: report, query: query)
                    } label: {
                        Label("Xuất Excel (.xlsx)", systemImage: "tablecells.fill")
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .buttonStyle(DSActionButtonStyle(variant: .primary))

                    Button {
                        exportCSV(report: report, query: query)
                    } label: {
                        Label("Xuất CSV", systemImage: "doc.text.fill")
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .buttonStyle(DSActionButtonStyle(variant: .secondary))
                }

                Text("Chia sẻ trực tiếp qua Zalo, Telegram, Mail hoặc mở bằng Excel / Google Sheets.")
                    .font(.caption2)
                    .foregroundStyle(DSColor.inkMuted)
            }
        }
    }

    private func shiftPeriod(_ delta: Int) {
        switch periodKind {
        case .week:
            anchorDate = anchorDate.addingDays(delta * 7)
        case .month:
            var m = anchorDate.month + delta
            var y = anchorDate.year
            while m < 1 { m += 12; y -= 1 }
            while m > 12 { m -= 12; y += 1 }
            anchorDate = WorkDate(year: y, month: m, day: 1)
        case .quarter:
            var q = anchorDate.quarter + delta
            var y = anchorDate.year
            while q < 1 { q += 4; y -= 1 }
            while q > 4 { q -= 4; y += 1 }
            anchorDate = WorkDate.quarterRange(year: y, quarter: q).start
        case .year:
            anchorDate = WorkDate(year: anchorDate.year + delta, month: 1, day: 1)
        case .custom:
            break
        }
    }

    private func exportXLSX(report: ReportSummary, query: ReportQuery) {
        let data: Data
        let filename: String
        if periodKind == .week && filterSiteId == nil && filterWorkerId == nil {
            let cycleStart = query.startDate
            let payrolls = PayrollEngine.weeklyPayrolls(
                for: store.db.workers, weekStart: cycleStart, sessions: store.db.sessions,
                payments: store.db.payments, equipment: store.db.equipment,
                sites: store.db.sites, rules: store.db.payrollRules
            ).filter { $0.attendanceDayCount > 0 || $0.totalPaidVND > 0 }
            data = ReportExporter.exportWeeklyXLSX(payrolls: payrolls, weekStart: cycleStart)
            filename = "ILTimesheet_Ky_\(cycleStart.isoString).xlsx"
        } else {
            data = ReportExporter.exportPeriodReportXLSX(report: report)
            filename = "ILTimesheet_BaoCao_\(query.startDate.isoString)_\(query.endDate.isoString).xlsx"
        }
        writeAndShare(data: data, filename: filename)
    }

    private func exportCSV(report: ReportSummary, query: ReportQuery) {
        let data: Data
        let filename: String
        if periodKind == .week && filterSiteId == nil && filterWorkerId == nil {
            let cycleStart = query.startDate
            let payrolls = PayrollEngine.weeklyPayrolls(
                for: store.db.workers, weekStart: cycleStart, sessions: store.db.sessions,
                payments: store.db.payments, equipment: store.db.equipment,
                sites: store.db.sites, rules: store.db.payrollRules
            ).filter { $0.attendanceDayCount > 0 || $0.totalPaidVND > 0 }
            data = ReportExporter.exportWeeklyCSV(payrolls: payrolls, weekStart: cycleStart)
            filename = "ILTimesheet_Ky_\(cycleStart.isoString).csv"
        } else {
            data = ReportExporter.exportReportCSV(report: report)
            filename = "ILTimesheet_BaoCao_\(query.startDate.isoString)_\(query.endDate.isoString).csv"
        }
        writeAndShare(data: data, filename: filename)
    }

    private func writeAndShare(data: Data, filename: String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try data.write(to: url, options: [.atomic])
            shareItems = [url]
        } catch {
            store.errorBanner = "Không thể xuất tệp báo cáo: \(error.localizedDescription)"
        }
    }
}
