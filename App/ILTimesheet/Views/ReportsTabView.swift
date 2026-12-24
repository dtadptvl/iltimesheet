import SwiftUI
import ILTimesheetCore

struct ReportsTabView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.openURL) private var openURL
    let onOpenSettings: () -> Void

    @State private var periodKind: ReportPeriodKind = .week
    @State private var anchorDate: WorkDate = .today()
    @State private var customStart: WorkDate = WorkDate.today().weekStartMonday()
    @State private var customEnd: WorkDate = WorkDate.today()
    @State private var filterWorkerId: UUID? = nil
    @State private var filterSiteId: UUID? = nil

    @State private var shareItems: [Any]? = nil
    @State private var isCreatingGoogleReport = false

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

    private var report: ReportSummary {
        ReportingEngine.generate(query: query, db: store.db)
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

    var body: some View {
        NavigationStack {
            List {
                // Period Selector & Filters
                Section("Kỳ báo cáo & Bộ lọc") {
                    Picker("Loại báo cáo", selection: $periodKind) {
                        ForEach(ReportPeriodKind.allCases, id: \.self) { kind in
                            Text(kind.displayNameVietnamese).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)

                    if periodKind == .custom {
                        DatePicker(
                            "Từ ngày",
                            selection: Binding(
                                get: { customStart.toStartOfDayDate() },
                                set: { customStart = WorkDate(date: $0) }
                            ),
                            displayedComponents: .date
                        )
                        DatePicker(
                            "Đến ngày",
                            selection: Binding(
                                get: { customEnd.toStartOfDayDate() },
                                set: { customEnd = WorkDate(date: $0) }
                            ),
                            displayedComponents: .date
                        )
                    } else {
                        HStack {
                            Button { shiftPeriod(-1) } label: {
                                Image(systemName: "chevron.left.circle.fill").font(.title3)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)

                            Spacer()
                            Text(periodTitle).font(.headline)
                            Spacer()

                            Button { shiftPeriod(1) } label: {
                                Image(systemName: "chevron.right.circle.fill").font(.title3)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                        }
                    }

                    Picker("Nhân công", selection: $filterWorkerId) {
                        Text("Tất cả nhân công").tag(UUID?.none)
                        ForEach(VietnameseSearch.searchWorkers(query: "", in: store.db.workers, includeInactive: true)) { w in
                            Text(w.displayNameWithBirthYear).tag(UUID?.some(w.id))
                        }
                    }

                    Picker("Công trình", selection: $filterSiteId) {
                        Text("Tất cả công trình").tag(UUID?.none)
                        ForEach(VietnameseSearch.searchSites(query: "", in: store.db.sites)) { s in
                            Text(s.name).tag(UUID?.some(s.id))
                        }
                    }

                    if report.isSiteAllocated {
                        Text("Lưu ý: Mốc 8h/ngày vẫn được tính trên tổng giờ cả ngày của nhân công trước khi phân bổ lương theo công trình.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                // Headline KPIs
                Section("Tổng quan (\(query.startDate.displayDDMM) – \(query.endDate.displayDDMMYYYY))") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ReportKPICard(title: "Nhân công", value: "\(report.uniqueWorkerCount)", subtitle: "\(report.attendanceDayCount) ngày công", color: .blue)
                        ReportKPICard(title: "Tổng giờ làm", value: MinuteFormatter.formatDurationCompact(report.totalMinutes), subtitle: report.isReconciled ? "Đã đối chiếu khớp" : "Cần kiểm tra", color: .primary)
                        ReportKPICard(title: "Tổng lương", value: CurrencyFormatter.formatVND(report.totalPayrollVND), subtitle: "Chi phí kỳ này", color: .accentColor)
                        ReportKPICard(title: "Còn phải trả", value: CurrencyFormatter.formatVND(report.outstandingVND), subtitle: "Đã trả: \(CurrencyFormatter.formatVND(report.totalPaidVND))", color: report.outstandingVND > 0 ? .orange : .green)
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                }

                // Incomplete Attendance Warnings
                if !report.incompleteWarnings.isEmpty {
                    Section("Cảnh báo thiếu giờ (\(report.incompleteWarnings.count))") {
                        ForEach(report.incompleteWarnings.prefix(15)) { w in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(w.workerDisplayName) · \(w.workDate.displayDDMMYYYY)")
                                        .font(.subheadline.weight(.semibold))
                                    Text(w.message)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                // Time-Series Breakdown
                if !report.timeSeries.isEmpty {
                    Section("Biểu đồ theo thời gian") {
                        let maxPayroll = max(1, report.timeSeries.map(\.totalPayrollVND).max() ?? 1)
                        ForEach(report.timeSeries) { bucket in
                            if bucket.totalPayrollVND > 0 || report.timeSeries.count <= 12 {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(bucket.label).font(.caption.weight(.semibold))
                                        Spacer()
                                        Text("\(MinuteFormatter.formatDurationCompact(bucket.totalMinutes)) · \(CurrencyFormatter.formatVND(bucket.totalPayrollVND))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    GeometryReader { geo in
                                        let ratio = CGFloat(bucket.totalPayrollVND) / CGFloat(maxPayroll)
                                        RoundedRectangle(cornerRadius: 4)
                                            .fill(Color.accentColor.opacity(0.85))
                                            .frame(width: max(bucket.totalPayrollVND > 0 ? 4 : 0, geo.size.width * ratio), height: 8)
                                    }
                                    .frame(height: 8)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }

                // Worker Breakdown
                Section("Chi tiết theo nhân công (\(report.workerRows.count))") {
                    if report.workerRows.isEmpty {
                        Text("Không có dữ liệu trong khoảng thời gian này.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(report.workerRows) { row in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.worker.displayNameWithBirthYear)
                                        .font(.subheadline.weight(.semibold))
                                    Text("\(row.attendanceDayCount) ngày · \(MinuteFormatter.formatDurationCompact(row.totalMinutes))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if !row.siteNames.isEmpty {
                                        Text(row.siteNames.joined(separator: ", "))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(CurrencyFormatter.formatVND(row.totalPayrollVND))
                                        .font(.subheadline.bold())
                                        .foregroundStyle(Color.accentColor)
                                    if row.outstandingVND > 0 {
                                        Text("Nợ: \(CurrencyFormatter.formatVND(row.outstandingVND))")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    } else {
                                        Text("Đã đủ")
                                            .font(.caption2)
                                            .foregroundStyle(.green)
                                    }
                                }
                            }
                        }
                    }
                }

                // Export & Share Section
                Section("Xuất & Chia sẻ báo cáo") {
                    Button {
                        exportXLSX()
                    } label: {
                        Label("Xuất tệp Excel (.xlsx)", systemImage: "tablecells")
                    }

                    Button {
                        exportCSV()
                    } label: {
                        Label("Xuất tệp CSV (.csv)", systemImage: "doc.text")
                    }

                    if let url = store.masterSpreadsheetURL {
                        Button {
                            openURL(url)
                        } label: {
                            Label("Mở bảng Google Sheets chính", systemImage: "safari")
                        }
                    }

                    Button {
                        Task {
                            isCreatingGoogleReport = true
                            defer { isCreatingGoogleReport = false }
                            if let reportURL = await store.createShareableGoogleReport(weekStart: query.startDate) {
                                shareItems = [reportURL]
                            }
                        }
                    } label: {
                        HStack {
                            Label("Tạo & chia sẻ bản báo cáo Google Sheets chỉ đọc", systemImage: "square.and.arrow.up")
                            if isCreatingGoogleReport {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isCreatingGoogleReport || !store.canSync)
                }
            }
            .navigationTitle("Báo cáo")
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

    private func exportXLSX() {
        let data: Data
        let filename: String
        if periodKind == .week && filterSiteId == nil && filterWorkerId == nil {
            let monday = query.startDate.weekStartMonday()
            let payrolls = store.db.workers.filter { !$0.isDeleted }.map {
                PayrollEngine.weeklyPayroll(
                    worker: $0, weekStart: monday, sessions: store.db.sessions,
                    payments: store.db.payments, equipment: store.db.equipment,
                    sites: store.db.sites, rules: store.db.payrollRules
                )
            }.filter { $0.attendanceDayCount > 0 || $0.totalPaidVND > 0 }
            data = ReportExporter.exportWeeklyXLSX(payrolls: payrolls, weekStart: monday)
            filename = "ILTimesheet_Tuan_\(monday.isoString).xlsx"
        } else {
            data = ReportExporter.exportPeriodReportXLSX(report: report)
            filename = "ILTimesheet_BaoCao_\(query.startDate.isoString)_\(query.endDate.isoString).xlsx"
        }
        writeAndShare(data: data, filename: filename)
    }

    private func exportCSV() {
        let data: Data
        let filename: String
        if periodKind == .week && filterSiteId == nil && filterWorkerId == nil {
            let monday = query.startDate.weekStartMonday()
            let payrolls = store.db.workers.filter { !$0.isDeleted }.map {
                PayrollEngine.weeklyPayroll(
                    worker: $0, weekStart: monday, sessions: store.db.sessions,
                    payments: store.db.payments, equipment: store.db.equipment,
                    sites: store.db.sites, rules: store.db.payrollRules
                )
            }.filter { $0.attendanceDayCount > 0 || $0.totalPaidVND > 0 }
            data = ReportExporter.exportWeeklyCSV(payrolls: payrolls, weekStart: monday)
            filename = "ILTimesheet_Tuan_\(monday.isoString).csv"
        } else {
            data = ReportExporter.exportReportCSV(report: report)
            filename = "ILTimesheet_BaoCao_\(query.startDate.isoString)_\(query.endDate.isoString).csv"
        }
        writeAndShare(data: data, filename: filename)
    }

    private func writeAndShare(data: Data, filename: String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try data.write(to: url, options: .atomic)
            shareItems = [url]
        } catch {
            store.errorBanner = "Không thể xuất tệp: \(error.localizedDescription)"
        }
    }
}

private struct ReportKPICard: View {
    let title: String
    let value: String
    let subtitle: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline.bold())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
    }
}
