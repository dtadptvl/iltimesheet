import SwiftUI
import UniformTypeIdentifiers
import ILTimesheetCore

struct SettingsAndSyncSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var showBackupShare = false
    @State private var backupURL: URL? = nil
    @State private var showRestorePicker = false
    @State private var showXLSXImportPicker = false
    @State private var showAddRule = false
    @State private var isSigningIn = false

    @State private var newRuleDate = WorkDate.today()
    @State private var newThresholdHours = "8"
    @State private var newRateBelow = "25000"
    @State private var newRateAbove = "30000"
    @State private var newRoundingStep = "5000"

    var body: some View {
        NavigationStack {
            Form {
                // Google Sheets Sync Status
                Section("Đồng bộ Google Sheets") {
                    LabeledContent("Kết nối mạng", value: store.isOnline ? "Trực tuyến" : "Ngoại tuyến")
                    LabeledContent("Thay đổi chưa đồng bộ", value: "\(store.pendingChangesCount)")
                    if let last = store.db.syncMetadata.lastSyncedAt {
                        LabeledContent("Đồng bộ gần nhất", value: last.formatted(date: .numeric, time: .shortened))
                    }
                    if let lastErr = store.db.syncMetadata.lastError, !lastErr.isEmpty {
                        Text(lastErr)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    TextField("Google OAuth iOS Client ID", text: Binding(
                        get: { store.auth.clientID },
                        set: { store.auth.clientID = $0 }
                    ))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.caption)

                    TextField("Google Spreadsheet ID hoặc đường dẫn", text: $store.spreadsheetId)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.caption)

                    if store.auth.isSignedIn {
                        LabeledContent("Tài khoản Google", value: store.auth.signedInEmail ?? "Đã đăng nhập")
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

                        Button("Đăng xuất Google", role: .destructive) {
                            store.auth.signOut()
                        }
                    } else {
                        Button {
                            Task {
                                isSigningIn = true
                                defer { isSigningIn = false }
                                do {
                                    try await store.auth.signIn()
                                    store.showToast("Đăng nhập Google thành công")
                                    store.triggerAutoSyncIfEligible()
                                } catch {
                                    store.errorBanner = error.localizedDescription
                                }
                            }
                        } label: {
                            HStack {
                                Label("Đăng nhập bằng Google", systemImage: "person.badge.key.fill")
                                if isSigningIn {
                                    Spacer()
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(isSigningIn || !store.auth.isConfigured)
                    }

                    Text("Ứng dụng tự đồng bộ khi đang mở và có mạng (iOS giới hạn đồng bộ chạy nền tự do). Mọi thay đổi ngoại tuyến luôn được lưu an toàn trên máy.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                // Explicit Conflicts
                if !store.db.conflicts.isEmpty {
                    Section("Xung đột đồng bộ cần xử lý (\(store.db.conflicts.count))") {
                        ForEach(store.db.conflicts) { conflict in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(conflict.title)
                                    .font(.subheadline.bold())
                                Text(conflict.localDescription)
                                    .font(.caption)
                                    .foregroundStyle(.blue)
                                Text(conflict.remoteDescription)
                                    .font(.caption)
                                    .foregroundStyle(.purple)
                                HStack {
                                    Button("Giữ trên máy") {
                                        store.resolveConflict(conflict, choice: .keepLocal)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)

                                    Button("Lấy từ Sheets") {
                                        store.resolveConflict(conflict, choice: .keepRemote)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }

                // Payroll Rules Versioning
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

                // Backup, Restore & Private XLSX Import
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

                    Text("Tệp sao lưu bảo toàn cả dữ liệu chưa kịp đồng bộ lên Google Sheets và có mã kiểm tra toàn vẹn SHA-256.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                // Recent Audit Log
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
        }
    }
}
