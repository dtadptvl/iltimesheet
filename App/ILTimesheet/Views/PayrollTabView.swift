import SwiftUI
import ILTimesheetCore

struct PayrollTabView: View {
    @EnvironmentObject private var store: AppStore
    let onOpenSettings: () -> Void

    @State private var searchText = ""
    @State private var filter: PayrollFilter = .all
    @State private var selectedPayrollWorker: Worker? = nil
    @State private var showBulkPaySheet = false

    enum PayrollFilter: String, CaseIterable, Identifiable {
        case all = "Tất cả"
        case unpaid = "Chưa trả"
        case partial = "Trả 1 phần"
        case paid = "Đã trả"
        case warning = "Cần kiểm tra"
        var id: String { rawValue }
    }

    private var weekDays: [WorkDate] {
        store.selectedWeekStart.weekDays()
    }

    /// Scopes weekly payroll to the active operational Site using each session's recorded Site
    /// while preserving full-day combined 8-hour thresholds and authoritative worker-level payments.
    private var allWeekPayrolls: [WeeklyWorkerPayroll] {
        let monday = store.selectedWeekStart.weekStartMonday()
        let activeSiteId = store.resolvedDefaultSiteId
        let legacySiteId = store.legacyDefaultSiteId
        return store.db.workers
            .map { worker in
                PayrollEngine.weeklyPayroll(
                    worker: worker,
                    weekStart: monday,
                    sessions: store.db.sessions,
                    payments: store.db.payments,
                    equipment: store.db.equipment,
                    sites: store.db.sites,
                    rules: store.db.payrollRules,
                    siteId: activeSiteId,
                    legacyDefaultSiteId: legacySiteId
                )
            }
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

    private var filteredPayrolls: [WeeklyWorkerPayroll] {
        allWeekPayrolls.filter { p in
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

    private var totalWageVND: Int { allWeekPayrolls.reduce(0) { $0 + $1.scopedWageVND } }
    private var totalPaidVND: Int { allWeekPayrolls.reduce(0) { $0 + $1.totalPaidVND } }
    private var totalOutstandingVND: Int { allWeekPayrolls.reduce(0) { $0 + max(0, $1.outstandingVND) } }
    private var incompleteWorkersCount: Int { allWeekPayrolls.filter(\.hasIncompleteAttendance).count }
    private var activeWorkersCount: Int { allWeekPayrolls.filter(\.hasActiveSession).count }
    private var unpaidWorkersCount: Int { allWeekPayrolls.filter { $0.outstandingVND > 0 }.count }

    private var paidRatio: Double {
        guard totalWageVND > 0 else { return 0 }
        return min(1.0, max(0.0, Double(totalPaidVND) / Double(totalWageVND)))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: DSSpacing.md) {
                    weekSummaryHeroCard

                    if incompleteWorkersCount > 0 {
                        DSBanner(
                            icon: "exclamationmark.triangle.fill",
                            title: "\(incompleteWorkersCount) nhân công có ngày thiếu mốc giờ",
                            message: "Nên kiểm tra và hoàn thiện giờ công trước khi chốt trả lương.",
                            tone: .warning
                        )
                    }

                    if activeWorkersCount > 0 {
                        DSBanner(
                            icon: "clock.fill",
                            title: "\(activeWorkersCount) nhân công đang trong ca làm việc",
                            message: "Lương tuần hiện tại là tạm tính theo các phiên đã hoàn tất và sẽ tự động cập nhật khi ra ca.",
                            tone: .active
                        )
                    }

                    filterStrip

                    if filteredPayrolls.isEmpty {
                        DSEmptyState(
                            icon: "banknote",
                            title: "Không có bảng lương phù hợp",
                            message: "Chưa có dữ liệu chấm công trong tuần \(weekDays[0].displayDDMM) – \(weekDays[6].displayDDMMYYYY)."
                        )
                    } else {
                        DSSectionHeader(title: "Bảng lương nhân công", trailingText: "\(filteredPayrolls.count) người")

                        ForEach(filteredPayrolls) { p in
                            WeeklyPayrollCard(payroll: p) {
                                selectedPayrollWorker = p.worker
                            }
                        }
                    }
                }
                .padding(.horizontal, DSSpacing.lg)
                .padding(.top, DSSpacing.sm)
                .padding(.bottom, DSSpacing.xl)
            }
            .background(DSColor.canvas)
            .navigationTitle("Trả lương")
            .searchable(text: $searchText, prompt: "Tìm tên, năm sinh hoặc CCCD...")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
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

                        let thisMonday = WorkDate.today().weekStartMonday()
                        if store.selectedWeekStart != thisMonday {
                            Button("Tuần này") {
                                DSHaptics.selection()
                                store.selectedWeekStart = thisMonday
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    SyncToolbarButton(onOpenSettings: onOpenSettings)
                }
            }
            .sheet(item: $selectedPayrollWorker) { worker in
                WorkerWeeklyPaymentSheet(worker: worker, weekStart: store.selectedWeekStart)
                    .environmentObject(store)
            }
            .sheet(isPresented: $showBulkPaySheet) {
                BulkPaySheet(weekStart: store.selectedWeekStart, payrolls: allWeekPayrolls)
                    .environmentObject(store)
            }
        }
    }

    private var weekSummaryHeroCard: some View {
        DSCard(padding: DSSpacing.md) {
            VStack(spacing: DSSpacing.md) {
                HStack {
                    Button {
                        DSHaptics.selection()
                        store.selectedWeekStart = store.selectedWeekStart.addingDays(-7)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(DSColor.primaryText)
                            .frame(width: 40, height: 40)
                            .background(DSColor.primarySoft, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Tuần trước")

                    Spacer()

                    VStack(spacing: 2) {
                        Text("Tuần \(weekDays[0].displayDDMM) – \(weekDays[6].displayDDMMYYYY)")
                            .font(.headline)
                            .foregroundStyle(DSColor.inkPrimary)
                        Text("Thứ 2 đến Chủ nhật")
                            .font(.caption)
                            .foregroundStyle(DSColor.inkSecondary)
                    }

                    Spacer()

                    Button {
                        DSHaptics.selection()
                        store.selectedWeekStart = store.selectedWeekStart.addingDays(7)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(DSColor.primaryText)
                            .frame(width: 40, height: 40)
                            .background(DSColor.primarySoft, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Tuần sau")
                }

                // Headline Outstanding Balance
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Còn phải trả")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(DSColor.inkSecondary)
                        Spacer()
                        Text("\(Int(paidRatio * 100))% đã trả")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(DSColor.success)
                    }
                    Text(CurrencyFormatter.formatVND(max(0, totalOutstandingVND)))
                        .font(.title2.bold().monospacedDigit())
                        .foregroundStyle(totalOutstandingVND > 0 ? DSColor.warning : DSColor.success)

                    ProgressView(value: paidRatio)
                        .tint(DSColor.success)
                }
                .padding(DSSpacing.md)
                .background(DSColor.surfaceMuted.opacity(0.75), in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))

                HStack(spacing: DSSpacing.sm) {
                    DSMetricTile(title: "Tổng lương tuần", value: CurrencyFormatter.formatVND(totalWageVND, includeSymbol: false), subtitle: "VNĐ", tone: .completed)
                    DSMetricTile(title: "Đã thanh toán", value: CurrencyFormatter.formatVND(totalPaidVND, includeSymbol: false), subtitle: "VNĐ", tone: .active)
                }

                Button {
                    showBulkPaySheet = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                        Text("Trả lương hàng loạt (\(unpaidWorkersCount) người)")
                    }
                }
                .buttonStyle(DSActionButtonStyle(variant: .primary))
                .disabled(unpaidWorkersCount == 0)
            }
        }
    }

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DSSpacing.sm) {
                ForEach(PayrollFilter.allCases) { f in
                    DSFilterChip(
                        title: f.rawValue,
                        count: countForFilter(f),
                        isSelected: filter == f
                    ) {
                        filter = f
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func countForFilter(_ f: PayrollFilter) -> Int? {
        switch f {
        case .all: return allWeekPayrolls.count
        case .unpaid: return allWeekPayrolls.filter { $0.status == .unpaid }.count
        case .partial: return allWeekPayrolls.filter { $0.status == .partial }.count
        case .paid: return allWeekPayrolls.filter { $0.status == .paid }.count
        case .warning:
            let n = allWeekPayrolls.filter { $0.hasIncompleteAttendance || $0.hasPostPaymentAdjustment || $0.status == .overpaidAdjustment }.count
            return n > 0 ? n : nil
        }
    }
}

private struct WeeklyPayrollCard: View {
    let payroll: WeeklyWorkerPayroll
    let onOpen: () -> Void

    var body: some View {
        DSCard(padding: DSSpacing.md) {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(payroll.worker.displayNameWithBirthYear)
                        .font(.headline)
                        .foregroundStyle(DSColor.inkPrimary)
                    if payroll.worker.isDeleted {
                        DSStatusPill(text: "Đã xóa", tone: .neutral)
                    }
                    Spacer()
                    statusPill
                }

                HStack(spacing: DSSpacing.sm) {
                    Label("\(payroll.scopedAttendanceDayCount) ngày · \(MinuteFormatter.formatDurationShortVietnamese(payroll.scopedMinutes))", systemImage: "clock")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(DSColor.inkSecondary)
                    if !payroll.equipmentCodesUsed.isEmpty {
                        Label(payroll.equipmentCodesUsed.joined(separator: ", "), systemImage: "camera.fill")
                            .font(.caption)
                            .foregroundStyle(DSColor.primaryText)
                            .lineLimit(1)
                    }
                }

                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        if payroll.isMultiSiteWeek {
                            Text("Tại Site này: \(CurrencyFormatter.formatVND(payroll.scopedWageVND))")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(DSColor.primaryText)
                            Text("Tổng cả tuần (nhiều Site): \(CurrencyFormatter.formatVND(payroll.totalWageVND))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(DSColor.inkSecondary)
                        } else {
                            Text("Tổng lương: \(CurrencyFormatter.formatVND(payroll.totalWageVND))")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(DSColor.inkPrimary)
                        }
                        Text("Đã trả: \(CurrencyFormatter.formatVND(payroll.totalPaidVND))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(DSColor.inkSecondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        if payroll.outstandingVND > 0 {
                            Text("Còn: \(CurrencyFormatter.formatVND(payroll.outstandingVND))")
                                .font(.subheadline.bold().monospacedDigit())
                                .foregroundStyle(DSColor.warning)
                            Button("Trả lương", action: onOpen)
                                .buttonStyle(DSActionButtonStyle(variant: .compactPrimary))
                        } else if payroll.outstandingVND < 0 {
                            Text("Trả dư: \(CurrencyFormatter.formatVND(abs(payroll.outstandingVND)))")
                                .font(.subheadline.bold().monospacedDigit())
                                .foregroundStyle(DSColor.destructive)
                            Button("Kiểm tra", action: onOpen)
                                .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                        } else {
                            Button("Chi tiết", action: onOpen)
                                .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                        }
                    }
                }

                if payroll.hasActiveSession {
                    DSStatusPill(text: "Đang có ca làm việc (tạm tính)", icon: "clock.fill", tone: .active)
                }
                if payroll.hasIncompleteAttendance {
                    DSStatusPill(text: "Có ngày thiếu mốc giờ", icon: "exclamationmark.triangle.fill", tone: .warning)
                }
                if payroll.hasPostPaymentAdjustment {
                    DSStatusPill(text: "Chấm công đã sửa sau khi trả lương", icon: "arrow.triangle.2.circlepath", tone: .evening)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
    }

    @ViewBuilder
    private var statusPill: some View {
        switch payroll.status {
        case .paid: DSStatusPill(text: "Đã trả đủ", icon: "checkmark", tone: .active)
        case .partial: DSStatusPill(text: "Trả 1 phần", tone: .warning)
        case .unpaid: DSStatusPill(text: "Chưa trả", tone: .destructive)
        case .overpaidAdjustment: DSStatusPill(text: "Cần đối soát", tone: .evening)
        case .zero: DSStatusPill(text: "0 đ", tone: .neutral)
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

    private var payroll: WeeklyWorkerPayroll {
        PayrollEngine.weeklyPayroll(
            worker: worker,
            weekStart: weekStart,
            sessions: store.db.sessions,
            payments: store.db.payments,
            equipment: store.db.equipment,
            sites: store.db.sites,
            rules: store.db.payrollRules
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
                        Text("Tuần \(p.weekStart.displayDDMM) – \(p.weekEnd.displayDDMMYYYY)")
                            .font(.caption)
                            .foregroundStyle(DSColor.inkSecondary)
                    }
                    Spacer()
                    Text(MinuteFormatter.formatDurationShortVietnamese(p.totalMinutes))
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
        if p.outstandingVND > 0 {
            DSCard {
                VStack(alignment: .leading, spacing: DSSpacing.md) {
                    Text("Ghi nhận thanh toán")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DSColor.inkPrimary)

                    TextField("Số tiền trả (VNĐ)", text: $amountText)
                        .keyboardType(.numberPad)
                        .font(.headline.monospacedDigit())
                        .padding(12)
                        .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 10))

                    TextField("Ghi chú (VD: Tiền mặt, Chuyển khoản)", text: $note)
                        .padding(11)
                        .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 10))

                    HStack(spacing: DSSpacing.sm) {
                        Button("Trả đủ \(CurrencyFormatter.formatVND(p.outstandingVND))") {
                            if store.recordPayment(workerId: worker.id, weekStart: p.weekStart, amountVND: p.outstandingVND, note: note) {
                                DSHaptics.success()
                                note = ""
                                amountText = ""
                            }
                        }
                        .buttonStyle(DSActionButtonStyle(variant: .primary))

                        if let custom = Int(amountText.filter(\.isNumber)), custom > 0, custom != p.outstandingVND {
                            Button("Trả 1 phần") {
                                if store.recordPayment(workerId: worker.id, weekStart: p.weekStart, amountVND: custom, note: note) {
                                    DSHaptics.success()
                                    note = ""
                                    amountText = ""
                                }
                            }
                            .buttonStyle(DSActionButtonStyle(variant: .secondary))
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

                Text("Tổng: \(MinuteFormatter.formatDurationShortVietnamese(day.totalCompletedMinutes)) · Đơn giá \(CurrencyFormatter.formatVND(day.hourlyRateVND))/h (làm tròn lên 5.000đ)")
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

    private var eligible: [WeeklyWorkerPayroll] {
        payrolls.filter { $0.outstandingVND > 0 }
    }

    private var selectedTotalVND: Int {
        eligible.filter { selectedIds.contains($0.worker.id) && (!skipIncomplete || !$0.hasIncompleteAttendance) }
            .reduce(0) { $0 + $1.outstandingVND }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.md) {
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
                                    Text(CurrencyFormatter.formatVND(p.outstandingVND))
                                        .font(.subheadline.bold().monospacedDigit())
                                        .foregroundStyle(DSColor.warning)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Button("Xác nhận trả lương (\(selectedIds.count) người)") {
                        _ = store.bulkPayOutstanding(workerIds: Array(selectedIds), weekStart: weekStart, skipIncomplete: skipIncomplete)
                        DSHaptics.success()
                        dismiss()
                    }
                    .buttonStyle(DSActionButtonStyle(variant: .primary))
                    .disabled(selectedIds.isEmpty || selectedTotalVND <= 0)
                }
                .padding(DSSpacing.lg)
            }
            .background(DSColor.canvas)
            .navigationTitle("Trả lương hàng loạt")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                selectedIds = Set(eligible.filter { !$0.hasIncompleteAttendance }.map(\.worker.id))
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
            }
        }
    }
}
