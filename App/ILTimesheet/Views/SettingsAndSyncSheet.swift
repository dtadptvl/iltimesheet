import SwiftUI
import UniformTypeIdentifiers
import ILTimesheetCore

struct SettingsAndSyncSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var pairingCode = ""
    @State private var customDeviceName = ""
    @State private var isPairing = false
    @State private var isTestingConnection = false
    @State private var showRevokeConfirm = false

    @State private var showBackupShare = false
    @State private var backupURL: URL? = nil
    @State private var showRestorePicker = false
    @State private var showXLSXImportPicker = false
    @State private var showAddRule = false

    @State private var newRuleDate = WorkDate.today()
    @State private var newThresholdHours = "8"
    @State private var newRateBelow = "25000"
    @State private var newRateAbove = "30000"
    @State private var newRoundingStep = "5000"

    var body: some View {
        NavigationStack {
            Form {
                serverSyncSection
                conflictsSection
                payrollRulesSection
                backupAndImportSection
                auditLogSection
            }
            .navigationTitle("Cài đặt & Đồng bộ")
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
                "Thu hồi & Ngắt kết nối thiết bị?",
                isPresented: $showRevokeConfirm,
                titleVisibility: .visible
            ) {
                Button("Thu hồi khóa & Ngắt kết nối", role: .destructive) {
                    Task {
                        await store.auth.revokeAndDisconnect()
                        store.showToast("Đã thu hồi khóa thiết bị")
                    }
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("Khóa truy cập của iPhone này sẽ bị vô hiệu hóa trên máy chủ. Dữ liệu cục bộ trên iPhone vẫn được giữ nguyên.")
            }
        }
    }

    @ViewBuilder
    private var serverSyncSection: some View {
        Section("Máy chủ đồng bộ (Tự lưu trữ)") {
            LabeledContent("Trạng thái đồng bộ", value: store.syncState.displayLabelVietnamese)
            LabeledContent("Kết nối mạng", value: store.isOnline ? "Trực tuyến" : "Ngoại tuyến")
            LabeledContent("Thay đổi chờ đồng bộ", value: "\(store.pendingChangesCount)")
            if case .failedRetryScheduled(_, let attempt, let nextRetryAt) = store.syncState {
                LabeledContent("Lần thử lại tiếp theo (#\(attempt))", value: nextRetryAt.formatted(date: .omitted, time: .standard))
            }
            if store.db.syncMetadata.lastSyncSeq > 0 {
                LabeledContent("Mốc đồng bộ máy chủ", value: "#\(store.db.syncMetadata.lastSyncSeq)")
            }
            if let last = store.db.syncMetadata.lastSyncedAt {
                LabeledContent("Đồng bộ gần nhất", value: last.formatted(date: .numeric, time: .shortened))
            }
            if let lastErr = store.db.syncMetadata.lastError, !lastErr.isEmpty {
                Text(lastErr)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            TextField("Địa chỉ máy chủ (VD: https://il.esma.eu.org)", text: Binding(
                get: { store.auth.serverBaseURLString },
                set: { store.auth.serverBaseURLString = $0 }
            ))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .font(.subheadline)
            .disabled(store.auth.isPaired)

            if store.auth.isPaired {
                LabeledContent("Thiết bị đã ghép nối", value: store.auth.deviceName ?? "iPhone")
                if let deviceId = store.auth.deviceId {
                    LabeledContent("Mã thiết bị", value: String(deviceId.prefix(8)))
                }

                Button {
                    Task { await store.syncNow() }
                } label: {
                    HStack {
                        Label("Đồng bộ ngay", systemImage: "arrow.triangle.2.circlepath")
                        if store.isSyncing {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(store.isSyncing || !store.canSync)

                Button {
                    Task {
                        isTestingConnection = true
                        defer { isTestingConnection = false }
                        do {
                            let me = try await store.auth.verifyConnection()
                            store.showToast("Kết nối tốt · \(me.deviceName)")
                        } catch {
                            store.errorBanner = error.localizedDescription
                        }
                    }
                } label: {
                    HStack {
                        Label("Kiểm tra kết nối máy chủ", systemImage: "checkmark.shield")
                        if isTestingConnection {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(isTestingConnection || !store.isOnline)

                Button("Thu hồi & Ngắt kết nối thiết bị", role: .destructive) {
                    showRevokeConfirm = true
                }
            } else {
                TextField("Nhập mã ghép nối (VD: ABCD-1234)", text: $pairingCode)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())

                TextField("Tên thiết bị (tùy chọn)", text: $customDeviceName)

                Button {
                    Task {
                        isPairing = true
                        defer { isPairing = false }
                        do {
                            _ = try await store.auth.pair(pairingCode: pairingCode, customDeviceName: customDeviceName)
                            pairingCode = ""
                            store.showToast("Ghép nối thiết bị thành công")
                            await store.syncNow(silentOnSuccess: true)
                        } catch {
                            store.errorBanner = error.localizedDescription
                        }
                    }
                } label: {
                    HStack {
                        Label("Ghép nối thiết bị", systemImage: "link.badge.plus")
                        if isPairing {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isPairing || pairingCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !store.isOnline)
            }

            Text("Ứng dụng hoạt động hoàn toàn ngoại tuyến và tự động đồng bộ qua HTTPS an toàn khi mở ứng dụng và có mạng (Wi-Fi/4G/5G). Khóa thiết bị được bảo vệ trong iOS Keychain.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var conflictsSection: some View {
        if !store.db.conflicts.isEmpty {
            Section("Xung đột đồng bộ cần xử lý (\(store.db.conflicts.count))") {
                ForEach(store.db.conflicts) { conflict in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(conflict.title)
                            .font(.subheadline.bold())
                        Text("Trên iPhone: \(conflict.localDescription)")
                            .font(.caption)
                            .foregroundStyle(Color.blue)
                        Text("Trên máy chủ: \(conflict.remoteDescription)")
                            .font(.caption)
                            .foregroundStyle(Color.purple)
                        HStack(spacing: 8) {
                            ForEach(conflict.allowedChoices, id: \.self) { choice in
                                if choice == .keepLocal || choice == .discardLocalAndAcceptServer {
                                    Button(choice.displayTitleVietnamese) {
                                        store.resolveConflict(conflict, choice: choice)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                } else {
                                    Button(choice.displayTitleVietnamese, role: choice == .discardLocal ? .destructive : nil) {
                                        store.resolveConflict(conflict, choice: choice)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    @ViewBuilder
    private var payrollRulesSection: some View {
        Section("Quy tắc tính lương (lưu theo hiệu lực)") {
            ForEach(store.db.payrollRules.sorted(by: { $0.effectiveFrom > $1.effectiveFrom })) { rule in
                VStack(alignment: .leading, spacing: 2) {
                    Text("Áp dụng từ \(rule.effectiveFrom.displayDDMMYYYY)")
                        .font(.subheadline.weight(.semibold))
                    Text("<\(rule.thresholdMinutes / 60)h: \(CurrencyFormatter.formatVND(rule.rateBelowThresholdVND))/h · ≥\(rule.thresholdMinutes / 60)h: \(CurrencyFormatter.formatVND(rule.rateAtOrAboveThresholdVND))/h · Làm tròn lên \(CurrencyFormatter.formatVND(rule.roundingStepVND))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                showAddRule.toggle()
            } label: {
                Label("Thêm mức lương mới (không ảnh hưởng lịch sử cũ)", systemImage: "plus.circle")
            }

            if showAddRule {
                DatePicker(
                    "Ngày bắt đầu áp dụng",
                    selection: Binding(
                        get: { newRuleDate.toStartOfDayDate() },
                        set: { newRuleDate = WorkDate(date: $0) }
                    ),
                    displayedComponents: .date
                )
                TextField("Mốc giờ/ngày (mặc định 8)", text: $newThresholdHours).keyboardType(.numberPad)
                TextField("Đơn giá dưới mốc (VND/h)", text: $newRateBelow).keyboardType(.numberPad)
                TextField("Đơn giá từ mốc trở lên (VND/h)", text: $newRateAbove).keyboardType(.numberPad)
                TextField("Bước làm tròn lên (VND)", text: $newRoundingStep).keyboardType(.numberPad)
                Button("Lưu quy tắc mới") {
                    let h = Int(newThresholdHours) ?? 8
                    let below = Int(newRateBelow) ?? 25_000
                    let above = Int(newRateAbove) ?? 30_000
                    let step = Int(newRoundingStep) ?? 5_000
                    if store.addPayrollRule(
                        effectiveFrom: newRuleDate,
                        thresholdMinutes: h * 60,
                        rateBelow: below,
                        rateAtOrAbove: above,
                        roundingStep: step
                    ) {
                        showAddRule = false
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder
    private var backupAndImportSection: some View {
        Section("Sao lưu, Khôi phục & Nhập Excel") {
            Button {
                if let url = store.exportBackupFile() {
                    backupURL = url
                    showBackupShare = true
                }
            } label: {
                Label("Sao lưu toàn bộ dữ liệu (.json)", systemImage: "externaldrive.badge.plus")
            }

            Button {
                showRestorePicker = true
            } label: {
                Label("Khôi phục từ tệp sao lưu (.json)", systemImage: "arrow.counterclockwise.circle")
            }

            Button {
                showXLSXImportPicker = true
            } label: {
                Label("Nhập bảng chấm công tuần từ Excel (.xlsx)", systemImage: "doc.badge.plus")
            }

            Text("Tệp sao lưu bảo toàn cả dữ liệu chưa kịp đồng bộ lên máy chủ và có mã kiểm tra toàn vẹn SHA-256.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var auditLogSection: some View {
        Section("Lịch sử thay đổi gần đây (\(store.db.auditLog.count))") {
            ForEach(store.db.auditLog.sorted(by: { $0.timestamp > $1.timestamp }).prefix(15)) { ev in
                VStack(alignment: .leading, spacing: 2) {
                    Text(ev.summary).font(.caption.weight(.medium))
                    Text("\(ev.timestamp.formatted(date: .numeric, time: .shortened)) · \(ev.source.rawValue)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
