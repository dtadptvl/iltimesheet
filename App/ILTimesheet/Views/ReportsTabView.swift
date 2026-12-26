import SwiftUI
import ILTimesheetCore

struct ReportsTabView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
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
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    DSNativeScreenHeader(
                        title: "Báo cáo",
                        onOpenSettings: onOpenSettings
                    )
                    .padding(.bottom, 14)

                    periodAndFilterCard(report: currentReport)
                        .padding(.bottom, 14)
                    headlineLedgerCard(report: currentReport)
                        .padding(.bottom, 14)

                    if !currentReport.incompleteWarnings.isEmpty {
                        DSBanner(
                            icon: "exclamationmark.triangle.fill",
                            title: "Có \(currentReport.incompleteWarnings.count) cảnh báo thiếu giờ / mã máy",
                            message: currentReport.incompleteWarnings.prefix(3).map { "\($0.workerDisplayName) (\($0.workDate.displayDDMM)): \($0.message)" }.joined(separator: "\n"),
                            tone: .warning
                        )
                        .padding(.bottom, 14)
                    }

                    if !currentReport.timeSeries.isEmpty {
                        timeSeriesCard(report: currentReport)
                            .padding(.bottom, 14)
                    }

                    workerBreakdownSection(report: currentReport)
                    exportSection(report: currentReport, query: currentQuery)
                        .padding(.top, 14)
                }
                .padding(.horizontal, 16)
                .padding(.top, 0)
                .padding(.bottom, 24)
            }
            .dsTopStatusBarShield()
            .background(DSColor.canvas.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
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
                HStack(spacing: 3) {
                    ForEach(ReportPeriodKind.allCases, id: \.self) { kind in
                        let isSelected = periodKind == kind
                        Button {
                            DSHaptics.selection()
                            periodKind = kind
                        } label: {
                            Text(kind.displayNameVietnamese)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)
                                .foregroundStyle(isSelected ? DSColor.inkPrimary : DSColor.inkSecondary)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 33)
                                .background(
                                    Group {
                                        if isSelected {
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(DSColor.surfaceElevated)
                                                .shadow(
                                                    color: colorScheme == .dark ? .clear : Color.black.opacity(0.06),
                                                    radius: 3,
                                                    x: 0,
                                                    y: 1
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
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(DSColor.inkSecondary)
                                .frame(width: 30, height: 30)
                                .background(DSColor.surfaceMuted, in: Circle())
                                .frame(minWidth: 40, minHeight: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Kỳ trước")

                        Spacer()
                        Text(periodTitle)
                            .font(.system(size: 15, weight: .semibold).monospacedDigit())
                            .foregroundStyle(DSColor.inkPrimary)
                        Spacer()

                        Button {
                            DSHaptics.selection()
                            shiftPeriod(1)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(DSColor.inkSecondary)
                                .frame(width: 30, height: 30)
                                .background(DSColor.surfaceMuted, in: Circle())
                                .frame(minWidth: 40, minHeight: 40)
                                .contentShape(Rectangle())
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
        let paidRatio = report.totalPayrollVND > 0
            ? min(1.0, max(0.0, Double(report.totalPaidVND) / Double(report.totalPayrollVND)))
            : 0

        return VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tổng chi phí lương")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(DSColor.inkSecondary)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(CurrencyFormatter.formatVND(report.totalPayrollVND, includeSymbol: false))
                            .font(.system(size: 29, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .tracking(-0.7)
                            .foregroundStyle(DSColor.inkPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                        Text("đ")
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                            .foregroundStyle(DSColor.inkSecondary)
                    }
                }

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 4) {
                    Text("\(report.uniqueWorkerCount) người · \(report.attendanceDayCount) ngày")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(DSColor.inkPrimary)
                    Text(MinuteFormatter.formatLiveElapsed(report.totalMinutes) + (report.isReconciled ? " · Khớp" : " · Kiểm tra"))
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(report.isReconciled ? DSColor.success : DSColor.warning)
                }
            }

            GeometryReader { geo in
                if report.totalPayrollVND == 0 {
                    Capsule().fill(DSColor.surfaceMuted)
                } else {
                    ZStack(alignment: .leading) {
                        Capsule().fill(DSColor.surfaceMuted)
                        if paidRatio > 0 {
                            Capsule()
                                .fill(DSColor.success)
                                .frame(width: max(6, geo.size.width * paidRatio))
                        }
                    }
                }
            }
            .frame(height: 4.5)

            Rectangle()
                .fill(DSColor.hairline)
                .frame(height: 0.75)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Đã thanh toán")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(DSColor.inkMuted)
                    Text(CurrencyFormatter.formatVND(report.totalPaidVND))
                        .font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(DSColor.success)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Còn phải trả")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(DSColor.inkMuted)
                    Text(CurrencyFormatter.formatVND(report.outstandingVND))
                        .font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(report.outstandingVND > 0 ? DSColor.warning : DSColor.success)
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.hero, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.hero, style: .continuous)
                .strokeBorder(DSColor.border, lineWidth: 0.75)
        )
        .shadow(color: colorScheme == .dark ? .clear : Color.black.opacity(0.04), radius: 12, x: 0, y: 4)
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
        DSSectionHeader(title: "Chi tiết theo nhân công · \(report.workerRows.count)")
            .padding(.bottom, 8)
        if report.workerRows.isEmpty {
            DSEmptyState(
                icon: "chart.bar.doc.horizontal",
                title: "Chưa có dữ liệu kỳ này",
                message: "Thay đổi kỳ báo cáo hoặc bộ lọc để xem dữ liệu chấm công và chi phí lương."
            )
        } else {
            let rowCount = report.workerRows.count
            ForEach(Array(report.workerRows.enumerated()), id: \.element.id) { idx, row in
                DSGroupedLazyRow(position: .forIndex(idx, count: rowCount)) {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(row.worker.displayNameWithBirthYear)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(DSColor.inkPrimary)
                                if row.worker.isDeleted {
                                    Text("Đã xóa")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(DSColor.inkMuted)
                                }
                            }
                            Text("\(row.attendanceDayCount) ngày · \(MinuteFormatter.formatLiveElapsed(row.totalMinutes))")
                                .font(.system(size: 13, weight: .medium).monospacedDigit())
                                .foregroundStyle(DSColor.inkSecondary)
                            if !row.equipmentCodes.isEmpty {
                                Label(row.equipmentCodes.joined(separator: ", "), systemImage: "camera.fill")
                                    .font(.system(size: 12, weight: .medium, design: .rounded).monospacedDigit())
                                    .foregroundStyle(DSColor.inkMuted)
                            }
                        }
                        Spacer(minLength: 6)
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(CurrencyFormatter.formatVND(row.totalPayrollVND))
                                .font(.system(size: 14.5, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(DSColor.primaryText)
                            if row.outstandingVND > 0 {
                                Text("Còn \(CurrencyFormatter.formatVND(row.outstandingVND))")
                                    .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(DSColor.warning)
                            } else {
                                Text("Đã trả đủ")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(DSColor.success)
                            }
                        }
                    }
                    .padding(.horizontal, 15)
                    .padding(.vertical, 11)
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
