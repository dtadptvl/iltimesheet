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

    private var allWeekPayrolls: [WeeklyWorkerPayroll] {
        let monday = store.selectedWeekStart.weekStartMonday()
        return store.db.workers
            .filter { !$0.isDeleted }
            .map { worker in
                PayrollEngine.weeklyPayroll(
                    worker: worker,
                    weekStart: monday,
                    sessions: store.db.sessions,
                    payments: store.db.payments,
                    equipment: store.db.equipment,
                    sites: store.db.sites,
                    rules: store.db.payrollRules
                )
            }
            .filter { $0.attendanceDayCount > 0 || $0.totalPaidVND > 0 }
            .sorted { lhs, rhs in
                if lhs.outstandingVND != rhs.outstandingVND { return lhs.outstandingVND > rhs.outstandingVND }
                return VietnameseSearch.fold(lhs.worker.fullName) < VietnameseSearch.fold(rhs.worker.fullName)
            }
    }

    private var filteredPayrolls: [WeeklyWorkerPayroll] {
        allWeekPayrolls.filter { p in
            if !searchText.isEmpty && !VietnameseSearch.matches(query: searchText, target: "\(p.worker.fullName) \(p.worker.birthYear ?? 0)") {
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

    private var totalWageVND: Int { allWeekPayrolls.reduce(0) { $0 + $1.totalWageVND } }
    private var totalPaidVND: Int { allWeekPayrolls.reduce(0) { $0 + $1.totalPaidVND } }
    private var totalOutstandingVND: Int { totalWageVND - totalPaidVND }
    private var incompleteWorkersCount: Int { allWeekPayrolls.filter(\.hasIncompleteAttendance).count }

    var body: some View {
        NavigationStack {
            List {
                // Week Selector & Totals
                Section {
                    VStack(spacing: 12) {
                        HStack {
                            Button {
                                store.selectedWeekStart = store.selectedWeekStart.addingDays(-7)
                            } label: {
                                Image(systemName: "chevron.left.circle.fill").font(.title3)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)

                            Spacer()

                            VStack(spacing: 2) {
                                Text("Tuần \(weekDays[0].displayDDMM) – \(weekDays[6].displayDDMMYYYY)")
                                    .font(.headline)
                                Text("Thứ 2 đến Chủ nhật")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Button {
                                store.selectedWeekStart = store.selectedWeekStart.addingDays(7)
                            } label: {
                                Image(systemName: "chevron.right.circle.fill").font(.title3)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                        }

                        HStack(spacing: 8) {
                            PayrollMetricBox(title: "Tổng lương", value: CurrencyFormatter.formatVND(totalWageVND, includeSymbol: false), color: .primary)
                            PayrollMetricBox(title: "Đã trả", value: CurrencyFormatter.formatVND(totalPaidVND, includeSymbol: false), color: .green)
                            PayrollMetricBox(title: "Còn lại", value: CurrencyFormatter.formatVND(totalOutstandingVND, includeSymbol: false), color: totalOutstandingVND > 0 ? .orange : .blue)
                        }

                        if incompleteWorkersCount > 0 {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                Text("\(incompleteWorkersCount) nhân công có ngày thiếu giờ — hãy kiểm tra trước khi trả lương.")
                                    .font(.caption)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                        }

                        Button {
                            showBulkPaySheet = true
                        } label: {
                            Label("Trả lương hàng loạt", systemImage: "checkmark.seal.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(allWeekPayrolls.filter { $0.outstandingVND > 0 }.isEmpty)
                    }
                    .padding(.vertical, 4)
                }

                // Filter bar
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(PayrollFilter.allCases) { f in
                                Button(f.rawValue) { filter = f }
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(filter == f ? Color.accentColor : Color(.tertiarySystemFill), in: Capsule())
                                    .foregroundStyle(filter == f ? Color.white : Color.primary)
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                }

                // Worker Payroll Rows
                if filteredPayrolls.isEmpty {
                    Section {
                        ContentUnavailableView(
                            "Không có bảng lương tuần này",
                            systemImage: "banknote",
                            description: Text("Chưa có dữ liệu chấm công trong tuần \(weekDays[0].displayDDMM) – \(weekDays[6].displayDDMM).")
                        )
                    }
                } else {
                    Section("Bảng lương nhân công (\(filteredPayrolls.count))") {
                        ForEach(filteredPayrolls) { p in
                            Button {
                                selectedPayrollWorker = p.worker
                            } label: {
                                WeeklyPayrollRow(payroll: p)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("Trả lương")
            .searchable(text: $searchText, prompt: "Tìm nhân công...")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    let thisMonday = WorkDate.today().weekStartMonday()
                    if store.selectedWeekStart != thisMonday {
                        Button("Tuần này") { store.selectedWeekStart = thisMonday }
                            .font(.subheadline.weight(.medium))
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
}

private struct PayrollMetricBox: View {
    let title: String
    let value: String
    let color: Color

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.subheadline.bold())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct WeeklyPayrollRow: View {
    let payroll: WeeklyWorkerPayroll

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(payroll.worker.displayNameWithBirthYear)
                    .font(.headline)
                Spacer()
                statusBadge
            }

            HStack(spacing: 12) {
                Text("\(payroll.attendanceDayCount) ngày · \(MinuteFormatter.formatDurationCompact(payroll.totalMinutes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !payroll.equipmentCodesUsed.isEmpty {
                    Text("Máy: \(payroll.equipmentCodesUsed.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lương: \(CurrencyFormatter.formatVND(payroll.totalWageVND))")
                        .font(.subheadline.weight(.semibold))
                    Text("Đã trả: \(CurrencyFormatter.formatVND(payroll.totalPaidVND))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    if payroll.outstandingVND > 0 {
                        Text("Còn: \(CurrencyFormatter.formatVND(payroll.outstandingVND))")
                            .font(.subheadline.bold())
                            .foregroundStyle(.orange)
                    } else if payroll.outstandingVND < 0 {
                        Text("Trả dư: \(CurrencyFormatter.formatVND(abs(payroll.outstandingVND)))")
                            .font(.subheadline.bold())
                            .foregroundStyle(.red)
                    } else {
                        Text("Đã đủ")
                            .font(.subheadline.bold())
                            .foregroundStyle(.green)
                    }
                }
            }

            if payroll.hasActiveSession {
                Label("Đang có phiên làm việc (lương tạm tính)", systemImage: "clock.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            if payroll.hasIncompleteAttendance {
                Label("Có ngày chấm công thiếu giờ", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if payroll.hasPostPaymentAdjustment {
                Label("Chấm công đã sửa sau khi trả lương — cần điều chỉnh chênh lệch", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption)
                    .foregroundStyle(.purple)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch payroll.status {
        case .paid: StatusBadge(text: "Đã trả", color: .green)
        case .partial: StatusBadge(text: "Trả 1 phần", color: .orange)
        case .unpaid: StatusBadge(text: "Chưa trả", color: .red)
        case .overpaidAdjustment: StatusBadge(text: "Điều chỉnh", color: .purple)
        case .zero: StatusBadge(text: "0 đ", color: .secondary)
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
            Form {
                Section("\(worker.displayNameWithBirthYear) · Tuần \(payroll.weekStart.displayDDMM)–\(payroll.weekEnd.displayDDMM)") {
                    LabeledContent("Tổng giờ tuần", value: MinuteFormatter.formatDurationCompact(payroll.totalMinutes))
                    LabeledContent("Tổng lương tuần", value: CurrencyFormatter.formatVND(payroll.totalWageVND))
                    LabeledContent("Đã thanh toán", value: CurrencyFormatter.formatVND(payroll.totalPaidVND))
                    LabeledContent(
                        payroll.outstandingVND >= 0 ? "Còn phải trả" : "Chênh lệch trả dư",
                        value: CurrencyFormatter.formatVND(abs(payroll.outstandingVND))
                    )
                    .bold()
                    .foregroundStyle(payroll.outstandingVND > 0 ? Color.orange : (payroll.outstandingVND < 0 ? Color.red : Color.green))
                }

                if !payroll.incompleteWarnings.isEmpty {
                    Section("Cảnh báo chấm công chưa hoàn chỉnh") {
                        ForEach(payroll.incompleteWarnings, id: \.self) { w in
                            Label(w, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Section("Chi tiết Thứ 2 – Chủ nhật") {
                    ForEach(payroll.dailySummaries, id: \.workDate) { day in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(day.workDate.weekdayVietnamese) (\(day.workDate.displayDDMM))")
                                    .font(.subheadline.weight(.medium))
                                if !day.sessions.isEmpty {
                                    Text(SessionTextParser.formatSessions(day.sessions))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if day.totalCompletedMinutes > 0 {
                                VStack(alignment: .trailing) {
                                    Text(MinuteFormatter.formatDurationCompact(day.totalCompletedMinutes))
                                        .font(.caption)
                                    Text(CurrencyFormatter.formatVND(day.dailyWageVND))
                                        .font(.subheadline.bold())
                                        .foregroundStyle(Color.accentColor)
                                }
                            } else if day.hasAnyWarning {
                                StatusBadge(text: "Kiểm tra", color: .orange)
                            } else {
                                Text("—").foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if payroll.outstandingVND > 0 {
                    Section("Ghi nhận trả lương") {
                        TextField("Số tiền (VND)", text: $amountText)
                            .keyboardType(.numberPad)
                        TextField("Ghi chú (VD: Tiền mặt / Chuyển khoản)", text: $note)

                        HStack {
                            Button("Điền đủ \(CurrencyFormatter.formatVND(payroll.outstandingVND))") {
                                amountText = String(payroll.outstandingVND)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Button("Xác nhận thanh toán") {
                            let clean = amountText.filter(\.isNumber)
                            if let amt = Int(clean) {
                                if store.recordPayment(workerId: worker.id, weekStart: weekStart, amountVND: amt, note: note) {
                                    amountText = ""
                                    note = ""
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(Int(amountText.filter(\.isNumber)) ?? 0 <= 0)
                    }
                }

                Section("Lịch sử thanh toán tuần này (không tự thay đổi khi sửa công)") {
                    if payroll.payments.isEmpty && payroll.voidedPayments.isEmpty {
                        Text("Chưa có giao dịch thanh toán.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(payroll.payments) { p in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(CurrencyFormatter.formatVND(p.amountVND))
                                        .font(.subheadline.bold())
                                        .foregroundStyle(.green)
                                    Text(p.paidAt.formatted(date: .numeric, time: .shortened))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if !p.note.isEmpty {
                                        Text(p.note).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button("Hủy giao dịch", role: .destructive) {
                                    voidTarget = p
                                    voidReason = ""
                                }
                                .font(.caption)
                                .buttonStyle(.borderless)
                            }
                        }
                        ForEach(payroll.voidedPayments) { p in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(CurrencyFormatter.formatVND(p.amountVND))
                                        .strikethrough()
                                        .foregroundStyle(.secondary)
                                    Text("Đã hủy: \(p.voidReason ?? "")")
                                        .font(.caption2)
                                        .foregroundStyle(.red)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Chi tiết trả lương")
            .onAppear {
                if payroll.outstandingVND > 0 {
                    amountText = String(payroll.outstandingVND)
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { dismiss() }
                }
            }
            .alert("Hủy bản ghi thanh toán", isPresented: Binding(
                get: { voidTarget != nil },
                set: { if !$0 { voidTarget = nil } }
            )) {
                TextField("Lý do hủy", text: $voidReason)
                Button("Xác nhận hủy", role: .destructive) {
                    if let target = voidTarget {
                        store.voidPayment(target.id, reason: voidReason.isEmpty ? "Chủ sở hữu hủy" : voidReason)
                    }
                    voidTarget = nil
                }
                Button("Đóng", role: .cancel) { voidTarget = nil }
            } message: {
                Text("Bản ghi gốc vẫn được lưu trong lịch sử kiểm toán với trạng thái đã hủy.")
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

    private var unpaidPayrolls: [WeeklyWorkerPayroll] {
        payrolls.filter { $0.outstandingVND > 0 }
    }

    private var selectedTotalVND: Int {
        unpaidPayrolls
            .filter { selectedIds.contains($0.worker.id) && (!skipIncomplete || !$0.hasIncompleteAttendance) }
            .reduce(0) { $0 + $1.outstandingVND }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Bỏ qua nhân công có ngày thiếu giờ", isOn: $skipIncomplete)
                    LabeledContent("Tổng tiền sẽ trả", value: CurrencyFormatter.formatVND(selectedTotalVND))
                        .bold()
                }
                Section("Nhân công còn số dư (\(unpaidPayrolls.count))") {
                    ForEach(unpaidPayrolls) { p in
                        Button {
                            if selectedIds.contains(p.worker.id) { selectedIds.remove(p.worker.id) }
                            else { selectedIds.insert(p.worker.id) }
                        } label: {
                            HStack {
                                Image(systemName: selectedIds.contains(p.worker.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedIds.contains(p.worker.id) ? Color.accentColor : Color.secondary)
                                VStack(alignment: .leading) {
                                    Text(p.worker.displayNameWithBirthYear).foregroundStyle(.primary)
                                    if p.hasActiveSession {
                                        Text("Đang làm việc (lương tạm tính)").font(.caption).foregroundStyle(.green)
                                    }
                                    if p.hasIncompleteAttendance {
                                        Text("Cảnh báo: có ngày thiếu giờ").font(.caption).foregroundStyle(.orange)
                                    }
                                }
                                Spacer()
                                Text(CurrencyFormatter.formatVND(p.outstandingVND))
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Trả lương hàng loạt")
            .onAppear {
                selectedIds = Set(unpaidPayrolls.filter { !$0.hasIncompleteAttendance }.map(\.worker.id))
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Trả lương") {
                        _ = store.bulkPayOutstanding(workerIds: Array(selectedIds), weekStart: weekStart, skipIncomplete: skipIncomplete)
                        dismiss()
                    }
                    .disabled(selectedTotalVND <= 0)
                }
            }
        }
    }
}
