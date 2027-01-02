import SwiftUI
import ILTimesheetCore

struct PayrollTabView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    let onOpenSettings: () -> Void

    @State private var searchText = ""
    @State private var filter: PayrollFilter = .all
    @State private var selectedPayrollWorker: Worker? = nil
    @State private var showBulkPaySheet = false
    @State private var showCycleDatePicker = false
    @State private var shareItems: [Any]? = nil
    @State private var isExportingPaymentSheet = false

    enum PayrollFilter: String, CaseIterable, Identifiable {
        case all = "Tất cả"
        case unpaid = "Chưa trả"
        case partial = "1 phần"
        case paid = "Đã trả"
        case warning = "Kiểm tra"
        var id: String { rawValue }
    }

    private var defaultCycleStart: WorkDate {
        WorkDate.defaultPayrollCycleStart()
    }

    private var cycleDays: [WorkDate] {
        store.selectedWeekStart.cycleDays()
    }

    private var cycleEnd: WorkDate {
        store.selectedWeekStart.cycleEnd
    }

    private var suggestedPayday: WorkDate {
        store.selectedWeekStart.suggestedPayday
    }

    private var isTransitionalCycle: Bool {
        store.selectedWeekStart.isTransitionalCycleStart
    }

    private var isCustomCycle: Bool {
        if isTransitionalCycle || store.selectedWeekStart == WorkDate(year: 2026, month: 12, day: 20) {
            return false
        }
        return store.selectedWeekStart.isoWeekday != 1
    }

    /// Computes 7-day cycle payroll ONCE per render pass using O(S + P + W) batch grouping
    /// (56x faster than recomputing per-worker scans 8x per SwiftUI body evaluation).
    private func buildWeekPayrolls() -> [WeeklyWorkerPayroll] {
        let cycleStart = store.selectedWeekStart
        let activeSiteId = store.resolvedDefaultSiteId
        let legacySiteId = store.legacyDefaultSiteId
        return PayrollEngine.weeklyPayrolls(
            for: store.db.workers,
            weekStart: cycleStart,
            sessions: store.db.sessions,
            payments: store.db.payments,
            equipment: store.db.equipment,
            sites: store.db.sites,
            rules: store.db.payrollRules,
            siteId: activeSiteId,
            legacyDefaultSiteId: legacySiteId
        )
        .filter { p in
            if let activeSiteId {
                return p.scopedAttendanceDayCount > 0 || (p.worker.siteId == activeSiteId && p.totalPaidVND > 0)
            }
            return p.attendanceDayCount > 0 || p.totalPaidVND > 0
        }
        .sorted { lhs, rhs in
            if lhs.outstandingVND != rhs.outstandingVND { return lhs.outstandingVND > rhs.outstandingVND }
            return VietnameseSearch.compareWorkers(lhs.worker, rhs.worker)
        }
    }

    private func filterPayrolls(_ all: [WeeklyWorkerPayroll]) -> [WeeklyWorkerPayroll] {
        all.filter { p in
            if !searchText.isEmpty && !VietnameseSearch.matches(query: searchText, target: p.worker.searchableText) {
                return false
            }
            switch filter {
            case .all: return true
            case .unpaid: return p.status == .unpaid
            case .partial: return p.status == .partial
            case .paid: return p.status == .paid
            case .warning: return p.hasIncompleteAttendance || p.hasPostPaymentAdjustment || p.status == .overpaidAdjustment
            }
        }
    }

    var body: some View {
        let allPayrolls = buildWeekPayrolls()
        let visiblePayrolls = filterPayrolls(allPayrolls)
        let incompleteWorkersCount = allPayrolls.filter(\.hasIncompleteAttendance).count
        let activeWorkersCount = allPayrolls.filter(\.hasActiveSession).count
        let visibleOutstandingTotal = visiblePayrolls.reduce(0) { $0 + max(0, $1.outstandingVND) }

        NavigationStack {
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    DSNativeScreenHeader(
                        title: "Bảng lương",
                        onOpenSettings: onOpenSettings
                    )
                    .padding(.bottom, 14)

                    weekSummaryHeroCard(allPayrolls: allPayrolls)
                        .padding(.bottom, 14)

                    if incompleteWorkersCount > 0 {
                        DSBanner(
                            icon: "exclamationmark.triangle.fill",
                            title: "\(incompleteWorkersCount) nhân công có ngày thiếu mốc giờ",
                            message: "Nên kiểm tra và hoàn thiện giờ công trước khi chốt trả lương.",
                            tone: .warning
                        )
                        .padding(.bottom, 10)
                    }

                    if activeWorkersCount > 0 {
                        DSBanner(
                            icon: "clock.fill",
                            title: "\(activeWorkersCount) nhân công đang trong ca làm việc",
                            message: "Lương kỳ hiện tại là tạm tính theo các phiên đã hoàn tất và sẽ tự cập nhật khi ra ca.",
                            tone: .active
                        )
                        .padding(.bottom, 10)
                    }

                    VStack(spacing: 8) {
                        DSSearchFieldBar(
                            placeholder: "Tìm tên, năm sinh hoặc CCCD…",
                            text: $searchText
                        )
                        filterStrip(allPayrolls: allPayrolls)
                    }
                    .padding(.bottom, 14)

                    if visiblePayrolls.isEmpty {
                        DSEmptyState(
                            icon: "banknote",
                            title: "Không có bảng lương phù hợp",
                            message: "Chưa có dữ liệu chấm công trong kỳ \(cycleDays.first?.displayDDMM ?? store.selectedWeekStart.displayDDMM) – \(cycleEnd.displayDDMMYYYY)."
                        )
                    } else {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Nhân công · \(visiblePayrolls.count)")
                                .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(DSColor.inkSecondary)
                            Spacer()
                            if visibleOutstandingTotal > 0 {
                                Text("Còn \(CurrencyFormatter.formatVND(visibleOutstandingTotal))")
                                    .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(DSColor.warning)
                            } else {
                                Text("Đã trả đủ")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(DSColor.success)
                            }
                        }
                        .padding(.horizontal, 4)
                        .padding(.bottom, 8)

                        let payrollCount = visiblePayrolls.count
                        ForEach(Array(visiblePayrolls.enumerated()), id: \.element.id) { idx, p in
                            DSGroupedLazyRow(position: .forIndex(idx, count: payrollCount)) {
                                WeeklyPayrollRow(payroll: p) {
                                    selectedPayrollWorker = p.worker
                                }
                            }
                            #if DEBUG
                            .onAppear { if UIPerfProbe.isBenchmarkEnabled { UIPerfProbe.shared.payrollRowViewsAppeared += 1 } }
                            #endif
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 0)
                .padding(.bottom, 24)
            }
            .dsTopStatusBarShield()
            .background(DSColor.canvas.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: store.defaultSiteId) { _, _ in
                searchText = ""
                filter = .all
            }
            #if DEBUG
            .task {
                guard UIPerfProbe.isBenchmarkEnabled else { return }
                let label = ProcessInfo.processInfo.arguments.contains("--bench-after") ? "build37_lazy" : "build36_eager"
                let t0 = CFAbsoluteTimeGetCurrent()
                try? await Task.sleep(for: .milliseconds(350))
                UIPerfProbe.shared.writeReport([
                    "label": label,
                    "payrollWorkers": visiblePayrolls.count,
                    "initialRowViewsAppeared": UIPerfProbe.shared.payrollRowViewsAppeared,
                    "initialSettleMs": round(((CFAbsoluteTimeGetCurrent() - t0) * 1000.0) * 100) / 100
                ], filename: "ui_perf_payroll_\(label).json")
            }
            #endif
            .sheet(isPresented: $showCycleDatePicker) {
                cycleDatePickerSheet
            }
            .sheet(isPresented: Binding(
                get: { shareItems != nil },
                set: { if !$0 { shareItems = nil } }
            )) {
                if let shareItems {
                    ShareSheet(items: shareItems)
                }
            }
            .sheet(item: $selectedPayrollWorker) { worker in
                WorkerWeeklyPaymentSheet(worker: worker, weekStart: store.selectedWeekStart)
                    .environmentObject(store)
            }
            .sheet(isPresented: $showBulkPaySheet) {
                BulkPaySheet(weekStart: store.selectedWeekStart, payrolls: allPayrolls)
                    .environmentObject(store)
            }
        }
    }

    private func exportCashPaymentSheetPDF(payrolls: [WeeklyWorkerPayroll]) {
        guard !isExportingPaymentSheet else { return }
        isExportingPaymentSheet = true
        defer { isExportingPaymentSheet = false }
        let sheet = CashPaymentSheetBuilder.build(
            payrolls: payrolls,
            siteName: store.activeSiteName,
            cycleStart: store.selectedWeekStart
        )
        let data = CashPaymentSheetPDFRenderer.render(sheet: sheet)
        writeAndShare(data: data, filename: "Bang_Ky_Nhan_\(store.selectedWeekStart.isoString).pdf", formatLabel: "PDF")
    }

    private func exportCashPaymentSheetXLSX(payrolls: [WeeklyWorkerPayroll]) {
        guard !isExportingPaymentSheet else { return }
        isExportingPaymentSheet = true
        defer { isExportingPaymentSheet = false }
        let sheet = CashPaymentSheetBuilder.build(
            payrolls: payrolls,
            siteName: store.activeSiteName,
            cycleStart: store.selectedWeekStart
        )
        let data = CashPaymentSheetXLSXExporter.export(sheet: sheet)
        writeAndShare(data: data, filename: "Bang_Ky_Nhan_\(store.selectedWeekStart.isoString).xlsx", formatLabel: "Excel (.xlsx)")
    }

    private func writeAndShare(data: Data, filename: String, formatLabel: String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try data.write(to: url, options: [.atomic])
            DSHaptics.success()
            store.showToast("Đã tạo bảng ký nhận \(formatLabel)")
            shareItems = [url]
        } catch {
            DSHaptics.warning()
            store.errorBanner = "Không thể xuất bảng ký nhận \(formatLabel): \(error.localizedDescription)"
        }
    }

    private var cycleDatePickerSheet: some View {
        NavigationStack {
            VStack(spacing: DSSpacing.md) {
                DatePicker(
                    "Ngày bắt đầu kỳ lương",
                    selection: Binding(
                        get: { store.selectedWeekStart.toStartOfDayDate() },
                        set: { store.selectedWeekStart = WorkDate(date: $0) }
                    ),
                    displayedComponents: .date
                )
                .datePickerStyle(.graphical)
                .environment(\.locale, Locale(identifier: "vi_VN"))

                DSCard(padding: DSSpacing.md) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Kỳ \(store.selectedWeekStart.cycleDayCount) ngày: \(store.selectedWeekStart.displayDDMMYYYY) – \(cycleEnd.displayDDMMYYYY)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DSColor.inkPrimary)
                        Text("Ngày chi tiền dự kiến: \(suggestedPayday.weekdayVietnamese), \(suggestedPayday.displayDDMMYYYY)")
                            .font(.caption)
                            .foregroundStyle(DSColor.inkSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if store.selectedWeekStart != defaultCycleStart {
                    Button("Về kỳ mặc định (\(defaultCycleStart.displayDDMM)–\(defaultCycleStart.cycleEnd.displayDDMM))") {
                        DSHaptics.selection()
                        store.selectedWeekStart = defaultCycleStart
                    }
                    .buttonStyle(DSActionButtonStyle(variant: .secondary))
                }
            }
            .padding()
            .navigationTitle("Chọn ngày bắt đầu kỳ lương")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { showCycleDatePicker = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func weekSummaryHeroCard(allPayrolls: [WeeklyWorkerPayroll]) -> some View {
        let totalWageVND = allPayrolls.reduce(0) { $0 + $1.scopedWageVND }
        let totalPaidVND = allPayrolls.reduce(0) { $0 + $1.totalPaidVND }
        let totalOutstandingVND = allPayrolls.reduce(0) { $0 + max(0, $1.outstandingVND) }
        let totalMinutes = allPayrolls.reduce(0) { $0 + $1.scopedMinutes }
        let unpaidWorkersCount = allPayrolls.filter { $0.outstandingVND > 0 }.count
        let paidRatio = totalWageVND > 0 ? min(1.0, max(0.0, Double(totalPaidVND) / Double(totalWageVND))) : 0

        return VStack(alignment: .leading, spacing: 12) {
            // Cycle scrubber row
            HStack {
                Button {
                    DSHaptics.selection()
                    store.selectedWeekStart = store.selectedWeekStart.previousPayrollCycleStart()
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

                Spacer(minLength: 4)

                VStack(spacing: 2) {
                    Button {
                        DSHaptics.selection()
                        showCycleDatePicker = true
                    } label: {
                        HStack(spacing: 5) {
                            Text("\(cycleDays.first?.displayDDMM ?? store.selectedWeekStart.displayDDMM) – \(cycleEnd.displayDDMMYYYY)")
                                .font(.system(size: 14.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(DSColor.inkPrimary)
                            Image(systemName: "calendar")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(DSColor.inkMuted)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Chọn ngày bắt đầu kỳ lương")

                    HStack(spacing: 6) {
                        Text(isTransitionalCycle
                             ? "Kỳ chuyển tiếp 8 ngày · Chi \(suggestedPayday.weekdayVietnamese) \(suggestedPayday.displayDDMM)"
                             : (isCustomCycle
                                 ? "Kỳ 7 ngày · Chi \(suggestedPayday.displayDDMM)"
                                 : "T2–CN · Chi \(suggestedPayday.weekdayVietnamese) \(suggestedPayday.displayDDMM)"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(isTransitionalCycle ? DSColor.primaryText : DSColor.inkSecondary)

                        if store.selectedWeekStart != defaultCycleStart {
                            Button("Mặc định") {
                                DSHaptics.selection()
                                store.selectedWeekStart = defaultCycleStart
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(DSColor.primaryText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(DSColor.primarySoft, in: Capsule())
                            .buttonStyle(.plain)
                        }
                    }
                }

                Spacer(minLength: 4)

                Button {
                    DSHaptics.selection()
                    store.selectedWeekStart = store.selectedWeekStart.nextPayrollCycleStart()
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
            .padding(.vertical, -5)

            // Hero financial metric + cycle stats
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(totalOutstandingVND > 0 ? "Còn phải trả" : "Tổng lương kỳ")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(DSColor.inkSecondary)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(CurrencyFormatter.formatVND(totalOutstandingVND > 0 ? totalOutstandingVND : totalWageVND, includeSymbol: false))
                            .font(.system(size: 29, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .tracking(-0.7)
                            .foregroundStyle(totalOutstandingVND > 0 ? DSColor.warning : DSColor.inkPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                        Text("đ")
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                            .foregroundStyle(DSColor.inkSecondary)
                    }
                }

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 4) {
                    Text("\(Int(paidRatio * 100))% đã trả")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(paidRatio >= 1.0 && totalWageVND > 0 ? DSColor.success : DSColor.inkPrimary)
                    Text("\(allPayrolls.count) người · \(MinuteFormatter.formatDurationHMM(totalMinutes))")
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(DSColor.inkSecondary)
                }
            }

            // Sleek Apple-Health paid vs remaining bar
            GeometryReader { geo in
                if totalWageVND == 0 {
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
                    Text("Tổng lương kỳ")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(DSColor.inkMuted)
                    Text(CurrencyFormatter.formatVND(totalWageVND))
                        .font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(DSColor.primaryText)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Đã thanh toán")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(DSColor.inkMuted)
                    Text(CurrencyFormatter.formatVND(totalPaidVND))
                        .font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(DSColor.success)
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    paymentSheetExportMenu(payrolls: allPayrolls)
                    bulkPayButton(unpaidWorkersCount: unpaidWorkersCount)
                }
                VStack(spacing: 8) {
                    paymentSheetExportMenu(payrolls: allPayrolls)
                    bulkPayButton(unpaidWorkersCount: unpaidWorkersCount)
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.hero, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.hero, style: .continuous)
                .strokeBorder(DSColor.border, lineWidth: 1)
        )
    }

    /// Prominent, primary-level Cash Payment Sheet export action (`Xuất bảng ký nhận`),
    /// strictly read-only (never records a payment), preserving PDF & XLSX format choice.
    private func paymentSheetExportMenu(payrolls: [WeeklyWorkerPayroll]) -> some View {
        Menu {
            Button {
                DSHaptics.selection()
                exportCashPaymentSheetPDF(payrolls: payrolls)
            } label: {
                Label("Xuất PDF (In A4 ngang)", systemImage: "doc.richtext")
            }
            Button {
                DSHaptics.selection()
                exportCashPaymentSheetXLSX(payrolls: payrolls)
            } label: {
                Label("Xuất Excel (.xlsx)", systemImage: "tablecells")
            }
        } label: {
            HStack(spacing: 6) {
                if isExportingPaymentSheet {
                    ProgressView()
                        .tint(DSColor.contrastInk)
                } else {
                    Image(systemName: "arrow.up.doc.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                Text(isExportingPaymentSheet ? "Đang xuất..." : "Xuất bảng ký nhận")
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(DSColor.contrastInk)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
            .background(DSColor.contrastFill, in: Capsule())
            .opacity(payrolls.isEmpty || isExportingPaymentSheet ? 0.45 : 1.0)
        }
        .disabled(payrolls.isEmpty || isExportingPaymentSheet)
        .accessibilityLabel("Xuất bảng ký nhận lương tiền mặt (PDF hoặc Excel)")
    }

    private func bulkPayButton(unpaidWorkersCount: Int) -> some View {
        Button {
            DSHaptics.impactLight()
            showBulkPaySheet = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 14, weight: .semibold))
                Text("Trả loạt (\(unpaidWorkersCount))")
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .font(.system(size: 14, weight: .semibold).monospacedDigit())
            .foregroundStyle(DSColor.primaryInk)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
            .background(DSColor.primary, in: Capsule())
            .opacity(unpaidWorkersCount == 0 ? 0.45 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(unpaidWorkersCount == 0)
        .accessibilityLabel("Trả lương hàng loạt cho \(unpaidWorkersCount) nhân công")
    }

    private func filterStrip(allPayrolls: [WeeklyWorkerPayroll]) -> some View {
        let visibleFilters: [PayrollFilter] = PayrollFilter.allCases.filter { f in
            if f == .warning { return (countForFilter(f, in: allPayrolls) ?? 0) > 0 }
            return true
        }
        return HStack(spacing: 3) {
            ForEach(visibleFilters) { f in
                let isSelected = filter == f
                let count = countForFilter(f, in: allPayrolls)
                Button {
                    DSHaptics.selection()
                    filter = f
                } label: {
                    HStack(spacing: 3) {
                        Text(f.rawValue)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        if let count {
                            Text("\(count)")
                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                .opacity(isSelected ? 0.78 : 0.72)
                        }
                    }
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

    private func countForFilter(_ f: PayrollFilter, in allPayrolls: [WeeklyWorkerPayroll]) -> Int? {
        switch f {
        case .all: return allPayrolls.count
        case .unpaid: return allPayrolls.filter { $0.status == .unpaid }.count
        case .partial: return allPayrolls.filter { $0.status == .partial }.count
        case .paid: return allPayrolls.filter { $0.status == .paid }.count
        case .warning:
            let n = allPayrolls.filter { $0.hasIncompleteAttendance || $0.hasPostPaymentAdjustment || $0.status == .overpaidAdjustment }.count
            return n > 0 ? n : nil
        }
    }
}

private struct WeeklyPayrollRow: View {
    let payroll: WeeklyWorkerPayroll
    let onOpen: () -> Void

    private var compactIdentity: String? {
        switch (payroll.worker.birthYear, payroll.worker.maskedCCCD) {
        case (let year?, let masked?): return "\(year) · \(masked)"
        case (let year?, nil): return String(year)
        case (nil, let masked?): return masked
        case (nil, nil): return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(payroll.worker.fullName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DSColor.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let idText = compactIdentity {
                        Text(idText)
                            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(DSColor.inkMuted)
                            .lineLimit(1)
                    }
                    if payroll.worker.isDeleted {
                        Text("Đã xóa")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(DSColor.inkMuted)
                    }
                }

                Spacer(minLength: 6)

                HStack(spacing: 5) {
                    if payroll.outstandingVND > 0 {
                        Text(CurrencyFormatter.formatVND(payroll.outstandingVND))
                            .font(.system(size: 14.5, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(DSColor.warning)
                    } else if payroll.outstandingVND < 0 {
                        Text("Dư \(CurrencyFormatter.formatVND(abs(payroll.outstandingVND)))")
                            .font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(DSColor.destructive)
                    } else {
                        Text(CurrencyFormatter.formatVND(payroll.totalWageVND))
                            .font(.system(size: 14.5, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(DSColor.primaryText)
                    }

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(DSColor.inkMuted)
                }
            }

            HStack(alignment: .center, spacing: 6) {
                Text("\(payroll.scopedAttendanceDayCount) ngày · \(MinuteFormatter.formatDurationHMM(payroll.scopedMinutes))")
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(DSColor.inkSecondary)

                if payroll.totalPaidVND > 0 && payroll.outstandingVND > 0 {
                    Text("· Đã trả \(CurrencyFormatter.formatVND(payroll.totalPaidVND))")
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(DSColor.success)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                statusLabel
            }

            if payroll.hasActiveSession || payroll.hasIncompleteAttendance || payroll.hasPostPaymentAdjustment {
                HStack(spacing: 8) {
                    if payroll.hasActiveSession {
                        Label("Đang làm (tạm tính)", systemImage: "clock.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(DSColor.success)
                    }
                    if payroll.hasIncompleteAttendance {
                        Label("Thiếu giờ", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(DSColor.warning)
                    }
                    if payroll.hasPostPaymentAdjustment {
                        Label("Đã sửa sau trả", systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(DSColor.evening)
                    }
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch payroll.status {
        case .paid:
            HStack(spacing: 3) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                Text("Đã trả đủ")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(DSColor.success)
        case .partial:
            Text("Trả 1 phần")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DSColor.warning)
        case .unpaid:
            Text("Chưa trả")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DSColor.destructive)
        case .overpaidAdjustment:
            Text("Cần đối soát")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DSColor.evening)
        case .zero:
            Text("0 đ")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(DSColor.inkMuted)
        }
    }
}

struct WorkerWeeklyPaymentSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let worker: Worker
    let weekStart: WorkDate

    @State private var amountText = ""
    @State private var note = ""
    @State private var voidTarget: PaymentRecord? = nil
    @State private var voidReason = ""
    @State private var presentedOutstandingVND: Int? = nil

    private var hasBalanceChangedSincePresented: Bool {
        guard let presented = presentedOutstandingVND else { return false }
        return presented != payroll.outstandingVND
    }

    private var payroll: WeeklyWorkerPayroll {
        PayrollEngine.weeklyPayroll(
            worker: worker,
            weekStart: weekStart,
            sessions: store.db.sessions,
            payments: store.db.payments,
            equipment: store.db.equipment,
            sites: store.db.sites,
            rules: store.db.payrollRules,
            siteId: store.resolvedDefaultSiteId,
            legacyDefaultSiteId: store.legacyDefaultSiteId
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.lg) {
                    summaryHeroCard
                    warningsCard
                    recordPaymentCard
                    dailyBreakdownSection
                    paymentHistorySection
                }
                .padding(DSSpacing.lg)
            }
            .background(DSColor.canvas)
            .navigationTitle("Thanh toán tuần")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Xong") { dismiss() } }
            }
            .onAppear {
                presentedOutstandingVND = payroll.outstandingVND
                if payroll.outstandingVND > 0 {
                    amountText = "\(payroll.outstandingVND)"
                }
            }
            .alert("Hủy bản ghi thanh toán", isPresented: Binding(
                get: { voidTarget != nil },
                set: { if !$0 { voidTarget = nil; voidReason = "" } }
            )) {
                TextField("Lý do hủy (VD: Ghi nhầm số tiền)", text: $voidReason)
                Button("Xác nhận hủy", role: .destructive) {
                    if let target = voidTarget {
                        store.voidPayment(target.id, reason: voidReason)
                    }
                    voidTarget = nil
                    voidReason = ""
                }
                Button("Đóng", role: .cancel) { voidTarget = nil; voidReason = "" }
            } message: {
                Text("Bản ghi thanh toán sẽ được đánh dấu đã hủy (không xóa lịch sử) và số tiền còn lại sẽ được cập nhật lại.")
            }
        }
    }

    private var summaryHeroCard: some View {
        let p = payroll
        let outstandingTone: DSStatusTone = p.outstandingVND > 0 ? .warning : (p.outstandingVND < 0 ? .destructive : .active)
        return DSCard {
            VStack(alignment: .leading, spacing: DSSpacing.md) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(worker.displayNameWithBirthYear)
                            .font(.headline)
                        Text("Kỳ \(p.weekStart.displayDDMM) – \(p.weekEnd.displayDDMMYYYY)")
                            .font(.caption)
                            .foregroundStyle(DSColor.inkSecondary)
                    }
                    Spacer()
                    Text(MinuteFormatter.formatDurationHMM(p.totalMinutes))
                        .font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(DSColor.primaryText)
                }

                HStack(spacing: DSSpacing.sm) {
                    DSMetricTile(title: "Tổng lương", value: CurrencyFormatter.formatVND(p.totalWageVND, includeSymbol: false), subtitle: "VNĐ", tone: .completed)
                    DSMetricTile(title: "Đã trả", value: CurrencyFormatter.formatVND(p.totalPaidVND, includeSymbol: false), subtitle: "VNĐ", tone: .active)
                    DSMetricTile(
                        title: p.outstandingVND < 0 ? "Trả dư" : "Còn lại",
                        value: CurrencyFormatter.formatVND(abs(p.outstandingVND), includeSymbol: false),
                        subtitle: "VNĐ",
                        tone: outstandingTone
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var warningsCard: some View {
        let warnings = payroll.incompleteWarnings
        if !warnings.isEmpty {
            DSBanner(
                icon: "exclamationmark.triangle.fill",
                title: "Cảnh báo chấm công chưa đủ",
                message: warnings.joined(separator: "\n"),
                tone: .warning
            )
        }
    }

    @ViewBuilder
    private var recordPaymentCard: some View {
        let p = payroll
        let expectedOutstanding = presentedOutstandingVND ?? p.outstandingVND
        if p.outstandingVND > 0 || hasBalanceChangedSincePresented {
            DSCard {
                VStack(alignment: .leading, spacing: DSSpacing.md) {
                    Text("Ghi nhận thanh toán")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DSColor.inkPrimary)

                    if hasBalanceChangedSincePresented, let presented = presentedOutstandingVND {
                        VStack(alignment: .leading, spacing: DSSpacing.xs) {
                            DSBanner(
                                icon: "exclamationmark.triangle.fill",
                                title: "Số tiền cần trả vừa thay đổi",
                                message: "Trước đó: \(CurrencyFormatter.formatVND(max(0, presented))) → Hiện tại: \(CurrencyFormatter.formatVND(max(0, p.outstandingVND))). Vui lòng kiểm tra lại trước khi xác nhận.",
                                tone: .warning
                            )
                            Button("Cập nhật số tiền mới (\(CurrencyFormatter.formatVND(max(0, p.outstandingVND))))") {
                                presentedOutstandingVND = p.outstandingVND
                                amountText = p.outstandingVND > 0 ? "\(p.outstandingVND)" : ""
                            }
                            .buttonStyle(DSActionButtonStyle(variant: .secondary))
                        }
                    }

                    if p.outstandingVND > 0 {
                        TextField("Số tiền trả (VNĐ)", text: $amountText)
                            .keyboardType(.numberPad)
                            .font(.headline.monospacedDigit())
                            .padding(12)
                            .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 10))

                        TextField("Ghi chú (VD: Tiền mặt, Chuyển khoản)", text: $note)
                            .padding(11)
                            .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 10))

                        HStack(spacing: DSSpacing.sm) {
                            Button("Trả đủ \(CurrencyFormatter.formatVND(expectedOutstanding))") {
                                if store.recordPayment(
                                    workerId: worker.id,
                                    weekStart: p.weekStart,
                                    amountVND: expectedOutstanding,
                                    note: note,
                                    expectedOutstandingVND: expectedOutstanding
                                ) {
                                    DSHaptics.success()
                                    note = ""
                                    presentedOutstandingVND = payroll.outstandingVND
                                    amountText = payroll.outstandingVND > 0 ? "\(payroll.outstandingVND)" : ""
                                }
                            }
                            .buttonStyle(DSActionButtonStyle(variant: .primary))
                            .disabled(hasBalanceChangedSincePresented)

                            if let custom = Int(amountText.filter(\.isNumber)), custom > 0, custom != expectedOutstanding {
                                Button("Trả 1 phần") {
                                    if store.recordPayment(
                                        workerId: worker.id,
                                        weekStart: p.weekStart,
                                        amountVND: custom,
                                        note: note,
                                        expectedOutstandingVND: expectedOutstanding
                                    ) {
                                        DSHaptics.success()
                                        note = ""
                                        presentedOutstandingVND = payroll.outstandingVND
                                        amountText = payroll.outstandingVND > 0 ? "\(payroll.outstandingVND)" : ""
                                    }
                                }
                                .buttonStyle(DSActionButtonStyle(variant: .secondary))
                                .disabled(hasBalanceChangedSincePresented)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var dailyBreakdownSection: some View {
        let activeDays = payroll.dailySummaries.filter { !$0.sessions.isEmpty }
        DSSectionHeader(title: "Chi tiết theo ngày (mốc ≥8h: 30.000đ/h)")
        ForEach(activeDays, id: \.workDate) { day in
            dayBreakdownCard(day)
        }
    }

    private func dayBreakdownCard(_ day: DailyAttendanceSummary) -> some View {
        let ordered = day.sessions.sorted { ($0.startMinute ?? Int.max) < ($1.startMinute ?? Int.max) }
        return DSCard(padding: DSSpacing.md) {
            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                HStack {
                    Text("\(day.workDate.weekdayVietnamese), \(day.workDate.displayDDMM)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DSColor.inkPrimary)
                    Spacer()
                    Text(CurrencyFormatter.formatVND(day.dailyWageVND))
                        .font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(DSColor.primaryText)
                }

                Text(SessionTextParser.formatSessions(ordered))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(DSColor.inkPrimary)

                let appliedRule = PayrollEngine.rule(for: day.workDate, rules: store.db.payrollRules)
                Text("Tổng: \(MinuteFormatter.formatDurationHMM(day.totalCompletedMinutes)) · Đơn giá \(CurrencyFormatter.formatVND(day.hourlyRateVND))/h (làm tròn lên \(CurrencyFormatter.formatVND(appliedRule.roundingStepVND)))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(DSColor.inkMuted)
                    .padding(.top, 2)
            }
        }
    }

    @ViewBuilder
    private var paymentHistorySection: some View {
        let p = payroll
        if !p.payments.isEmpty || !p.voidedPayments.isEmpty {
            DSSectionHeader(title: "Lịch sử thanh toán tuần này")
            DSCard(padding: DSSpacing.md) {
                VStack(spacing: DSSpacing.sm) {
                    ForEach(p.payments) { rec in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(CurrencyFormatter.formatVND(rec.amountVND))
                                    .font(.subheadline.bold().monospacedDigit())
                                    .foregroundStyle(DSColor.success)
                                Text(rec.paidAt.formatted(date: .numeric, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(DSColor.inkSecondary)
                                if !rec.note.isEmpty {
                                    Text(rec.note).font(.caption).foregroundStyle(DSColor.inkSecondary)
                                }
                            }
                            Spacer()
                            Button("Hủy khoản", role: .destructive) {
                                voidTarget = rec
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                    ForEach(p.voidedPayments) { rec in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(CurrencyFormatter.formatVND(rec.amountVND))
                                    .strikethrough()
                                    .foregroundStyle(DSColor.inkMuted)
                                Text("Đã hủy: \(rec.voidReason ?? "")")
                                    .font(.caption2)
                                    .foregroundStyle(DSColor.destructive)
                            }
                            Spacer()
                        }
                    }
                }
            }
        }
    }
}

struct BulkPaySheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let weekStart: WorkDate
    let payrolls: [WeeklyWorkerPayroll]

    @State private var selectedIds: Set<UUID> = []
    @State private var skipIncomplete = true
    @State private var presentedAmounts: [UUID: Int] = [:]
    @State private var lastResult: BulkOperationResult? = nil

    private var livePayrollsByWorker: [UUID: WeeklyWorkerPayroll] {
        var map: [UUID: WeeklyWorkerPayroll] = [:]
        for p in payrolls {
            map[p.worker.id] = PayrollEngine.weeklyPayroll(
                worker: p.worker,
                weekStart: weekStart,
                sessions: store.db.sessions,
                payments: store.db.payments,
                equipment: store.db.equipment,
                sites: store.db.sites,
                rules: store.db.payrollRules,
                siteId: store.resolvedDefaultSiteId,
                legacyDefaultSiteId: store.legacyDefaultSiteId
            )
        }
        return map
    }

    private var eligible: [WeeklyWorkerPayroll] {
        payrolls.filter { (presentedAmounts[$0.worker.id] ?? $0.outstandingVND) > 0 }
    }

    private var changedSelectedWorkers: [(worker: Worker, oldAmount: Int, newAmount: Int)] {
        eligible.compactMap { p in
            guard selectedIds.contains(p.worker.id),
                  (!skipIncomplete || !p.hasIncompleteAttendance),
                  let presented = presentedAmounts[p.worker.id] else { return nil }
            let live = livePayrollsByWorker[p.worker.id]?.outstandingVND ?? p.outstandingVND
            if live != presented {
                return (p.worker, presented, live)
            }
            return nil
        }
    }

    private var selectedTotalVND: Int {
        eligible.filter { selectedIds.contains($0.worker.id) && (!skipIncomplete || !$0.hasIncompleteAttendance) }
            .reduce(0) { $0 + (presentedAmounts[$1.worker.id] ?? $1.outstandingVND) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.md) {
                    if let res = lastResult, !res.failures.isEmpty {
                        DSCard(padding: DSSpacing.md, borderColor: DSColor.warning.opacity(0.6)) {
                            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                                Text("Kết quả trả hàng loạt")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(DSColor.inkPrimary)
                                if !res.succeededWorkerIds.isEmpty {
                                    Text("Thành công: \(res.succeededWorkerIds.count) nhân công")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(DSColor.success)
                                }
                                Text("Cần kiểm tra lại (\(res.failures.count)):")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DSColor.destructive)
                                ForEach(Array(res.failures.enumerated()), id: \.offset) { _, f in
                                    Text("• \(f.message)")
                                        .font(.caption)
                                        .foregroundStyle(DSColor.inkSecondary)
                                }
                            }
                        }
                    }

                    if !changedSelectedWorkers.isEmpty {
                        DSCard(padding: DSSpacing.md, borderColor: DSColor.warning.opacity(0.6)) {
                            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                                Text("Số tiền cần trả vừa thay đổi (\(changedSelectedWorkers.count) người)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(DSColor.warning)
                                ForEach(changedSelectedWorkers, id: \.worker.id) { item in
                                    Text("• \(item.worker.displayNameWithBirthYear): \(CurrencyFormatter.formatVND(item.oldAmount)) → \(CurrencyFormatter.formatVND(max(0, item.newAmount)))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(DSColor.inkPrimary)
                                }
                                Button("Cập nhật bảng số dư mới") {
                                    var updated: [UUID: Int] = [:]
                                    for p in payrolls {
                                        let live = livePayrollsByWorker[p.worker.id]?.outstandingVND ?? p.outstandingVND
                                        updated[p.worker.id] = live
                                        if live <= 0 { selectedIds.remove(p.worker.id) }
                                    }
                                    presentedAmounts = updated
                                    lastResult = nil
                                }
                                .buttonStyle(DSActionButtonStyle(variant: .secondary))
                                .padding(.top, 4)
                            }
                        }
                    }

                    DSCard(padding: DSSpacing.md) {
                        VStack(alignment: .leading, spacing: DSSpacing.sm) {
                            Toggle("Bỏ qua nhân công còn thiếu mốc giờ", isOn: $skipIncomplete)
                                .font(.subheadline)
                            Divider()
                            HStack {
                                Text("Tổng số tiền sẽ chi")
                                    .font(.subheadline)
                                    .foregroundStyle(DSColor.inkSecondary)
                                Spacer()
                                Text(CurrencyFormatter.formatVND(selectedTotalVND))
                                    .font(.headline.bold().monospacedDigit())
                                    .foregroundStyle(DSColor.primaryText)
                            }
                        }
                    }

                    HStack {
                        DSSectionHeader(title: "Nhân công còn số dư", trailingText: "\(selectedIds.count)/\(eligible.count)")
                        Button(selectedIds.count == eligible.count ? "Bỏ chọn hết" : "Chọn tất cả") {
                            DSHaptics.selection()
                            if selectedIds.count == eligible.count { selectedIds.removeAll() }
                            else { selectedIds = Set(eligible.map(\.worker.id)) }
                        }
                        .font(.caption.weight(.semibold))
                    }

                    ForEach(eligible) { p in
                        let isSelected = selectedIds.contains(p.worker.id)
                        let shownAmount = presentedAmounts[p.worker.id] ?? p.outstandingVND
                        DSCard(padding: DSSpacing.md, borderColor: isSelected ? DSColor.primary.opacity(0.4) : DSColor.border) {
                            Button {
                                DSHaptics.selection()
                                if isSelected { selectedIds.remove(p.worker.id) }
                                else { selectedIds.insert(p.worker.id) }
                            } label: {
                                HStack {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(isSelected ? DSColor.primary : DSColor.inkMuted)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(p.worker.displayNameWithBirthYear)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(DSColor.inkPrimary)
                                        if p.hasIncompleteAttendance {
                                            Text("Còn thiếu mốc giờ")
                                                .font(.caption)
                                                .foregroundStyle(DSColor.warning)
                                        }
                                    }
                                    Spacer()
                                    Text(CurrencyFormatter.formatVND(shownAmount))
                                        .font(.subheadline.bold().monospacedDigit())
                                        .foregroundStyle(DSColor.warning)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Button("Xác nhận trả lương (\(selectedIds.count) người · \(CurrencyFormatter.formatVND(selectedTotalVND)))") {
                        let targetIds = eligible
                            .filter { selectedIds.contains($0.worker.id) && (!skipIncomplete || !$0.hasIncompleteAttendance) }
                            .map(\.worker.id)
                        let expectedMap = Dictionary(
                            uniqueKeysWithValues: targetIds.map { id in
                                (id, presentedAmounts[id] ?? eligible.first(where: { $0.worker.id == id })?.outstandingVND ?? 0)
                            }
                        )
                        let res = store.bulkPayOutstanding(
                            workerIds: targetIds,
                            weekStart: weekStart,
                            skipIncomplete: skipIncomplete,
                            expectedAmountsByWorker: expectedMap
                        )
                        if res.failures.isEmpty {
                            DSHaptics.success()
                            dismiss()
                        } else {
                            lastResult = res
                            for paidId in res.succeededWorkerIds {
                                selectedIds.remove(paidId)
                                presentedAmounts[paidId] = 0
                            }
                        }
                    }
                    .buttonStyle(DSActionButtonStyle(variant: .primary))
                    .disabled(selectedIds.isEmpty || selectedTotalVND <= 0 || !changedSelectedWorkers.isEmpty)
                }
                .padding(DSSpacing.lg)
            }
            .background(DSColor.canvas)
            .navigationTitle("Trả lương hàng loạt")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                presentedAmounts = Dictionary(uniqueKeysWithValues: payrolls.map { ($0.worker.id, $0.outstandingVND) })
                selectedIds = Set(payrolls.filter { $0.outstandingVND > 0 && !$0.hasIncompleteAttendance }.map(\.worker.id))
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(lastResult == nil ? "Hủy" : "Đóng") { dismiss() } }
            }
        }
    }
}
