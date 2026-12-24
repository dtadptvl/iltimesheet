import Foundation
import Network
import SwiftUI
import ILTimesheetCore

@MainActor
final class AppStore: ObservableObject {
    @Published var db: DatabaseSnapshot
    @Published var selectedDate: WorkDate = .today()
    @Published var selectedWeekStart: WorkDate = WorkDate.today().weekStartMonday()

    @Published var isOnline: Bool = true
    @Published var isSyncing: Bool = false
    @Published var lastSyncMessage: String?
    @Published var errorBanner: String?
    @Published var successToast: String?
    @Published var spreadsheetId: String {
        didSet {
            let cleaned = Self.extractSpreadsheetId(from: spreadsheetId)
            if cleaned != spreadsheetId {
                spreadsheetId = cleaned
                return
            }
            UserDefaults.standard.set(cleaned, forKey: Self.spreadsheetIdKey)
            db.syncMetadata.spreadsheetId = cleaned.isEmpty ? nil : cleaned
            persist()
        }
    }

    let auth: GoogleOAuthManager
    private let localStore: LocalDatabaseStore
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.dtadptvl.iltimesheet.network")
    private var lastAutoSyncAt: Date = .distantPast

    private static let spreadsheetIdKey = "il_timesheet_google_spreadsheet_id"

    init() {
        let docsDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let appDir = docsDir.appendingPathComponent("ILTimesheet", isDirectory: true)
        self.localStore = LocalDatabaseStore(directoryURL: appDir)
        self.auth = GoogleOAuthManager()

        let loaded = (try? localStore.load()) ?? DatabaseSnapshot()
        self.db = loaded

        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--synthetic-demo") && self.db.workers.isEmpty {
            self.db = Self.makeSyntheticDemoSnapshot()
        }
        #endif

        let savedSheet = UserDefaults.standard.string(forKey: Self.spreadsheetIdKey)
        let bundleSheet = (Bundle.main.object(forInfoDictionaryKey: "ILDefaultSpreadsheetID") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackSheet = (bundleSheet?.hasPrefix("$(") == false ? bundleSheet : nil) ?? loaded.syncMetadata.spreadsheetId ?? ""
        self.spreadsheetId = (savedSheet?.isEmpty == false ? savedSheet : fallbackSheet) ?? ""

        startNetworkMonitoring()
    }

    deinit {
        pathMonitor.cancel()
    }

    // MARK: - Persistence & Network

    func persist() {
        do {
            try localStore.save(db)
        } catch {
            errorBanner = "Lỗi lưu dữ liệu cục bộ: \(error.localizedDescription)"
        }
    }

    private func startNetworkMonitoring() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = (path.status == .satisfied)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasOffline = !self.isOnline
                self.isOnline = online
                if online && (wasOffline || !self.db.pendingMutations.isEmpty) {
                    self.triggerAutoSyncIfEligible()
                }
            }
        }
        pathMonitor.start(queue: monitorQueue)
    }

    func showToast(_ message: String) {
        successToast = message
        Task {
            try? await Task.sleep(for: .seconds(2.8))
            if self.successToast == message {
                self.successToast = nil
            }
        }
    }

    // MARK: - Sync

    var canSync: Bool {
        isOnline && auth.isSignedIn && !spreadsheetId.isEmpty
    }

    var pendingChangesCount: Int {
        db.pendingMutations.count
    }

    var unresolvedConflictsCount: Int {
        db.conflicts.count
    }

    var masterSpreadsheetURL: URL? {
        guard !spreadsheetId.isEmpty else { return nil }
        return URL(string: "https://docs.google.com/spreadsheets/d/\(spreadsheetId)/edit")
    }

    func triggerAutoSyncIfEligible() {
        guard canSync, !isSyncing else { return }
        guard Date().timeIntervalSince(lastAutoSyncAt) > 12 else { return }
        lastAutoSyncAt = Date()
        Task {
            await syncNow(silentOnSuccess: true)
        }
    }

    func syncNow(silentOnSuccess: Bool = false) async {
        guard !isSyncing else { return }
        guard isOnline else {
            errorBanner = "Đang ngoại tuyến. Mọi thay đổi đã được lưu trên máy và sẽ tự đồng bộ khi có mạng."
            return
        }
        guard auth.isSignedIn else {
            errorBanner = "Vui lòng đăng nhập Google trong Cài đặt để đồng bộ."
            return
        }
        guard !spreadsheetId.isEmpty else {
            errorBanner = "Vui lòng nhập Google Spreadsheet ID trong Cài đặt."
            return
        }

        isSyncing = true
        errorBanner = nil
        defer { isSyncing = false }

        do {
            let client = GoogleSheetsAPIClient(tokenProvider: auth)
            let engine = GoogleSheetsSyncEngine(client: client)
            var workingDB = db
            let outcome = try await engine.sync(
                db: &workingDB,
                spreadsheetId: spreadsheetId,
                activeWeekStart: selectedWeekStart
            )
            db = workingDB
            persist()
            lastAutoSyncAt = Date()

            var parts: [String] = ["Đã đồng bộ"]
            if outcome.appliedSheetEdits > 0 { parts.append("nhận \(outcome.appliedSheetEdits) sửa từ Sheets") }
            if outcome.newConflicts > 0 { parts.append("\(outcome.newConflicts) xung đột cần chọn") }
            lastSyncMessage = parts.joined(separator: " · ")
            if !silentOnSuccess {
                showToast(lastSyncMessage ?? "Đã đồng bộ thành công")
            }
        } catch {
            db.syncMetadata.lastError = error.localizedDescription
            persist()
            errorBanner = error.localizedDescription
        }
    }

    func resolveConflict(_ conflict: SyncConflict, choice: ConflictResolutionChoice) {
        do {
            try GoogleSheetsSyncEngine.resolveConflict(in: &db, conflictId: conflict.id, choice: choice)
            persist()
            showToast("Đã xử lý xung đột.")
            triggerAutoSyncIfEligible()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    func createShareableGoogleReport(weekStart: WorkDate) async -> URL? {
        guard canSync else {
            errorBanner = "Cần kết nối mạng và đăng nhập Google để tạo bản báo cáo Google Sheets."
            return nil
        }
        do {
            let client = GoogleSheetsAPIClient(tokenProvider: auth)
            let engine = GoogleSheetsSyncEngine(client: client)
            let monday = weekStart.weekStartMonday()
            let rows = engine.buildWeeklyReportSheet(db: db, weekStart: monday)
            let title = "IL Timesheet — Báo cáo tuần \(monday.displayDDMMYYYY)"
            let created = try await client.createStandaloneWeeklyReportSheet(title: title, rows: rows)
            showToast("Đã tạo bản báo cáo độc lập trên Google Sheets")
            return URL(string: created.spreadsheetUrl)
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    // MARK: - Domain Mutations (Auto-Persist + Trigger Sync)

    @discardableResult
    func createWorker(fullName: String, birthYear: Int?, notes: String = "") -> WorkerCreationResult? {
        do {
            let res = try AttendanceService.createWorker(in: &db, fullName: fullName, birthYear: birthYear, notes: notes)
            persist()
            triggerAutoSyncIfEligible()
            return res
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    func updateWorker(id: UUID, fullName: String, birthYear: Int?, notes: String, isActive: Bool) -> Bool {
        do {
            _ = try AttendanceService.updateWorker(in: &db, workerId: id, fullName: fullName, birthYear: birthYear, notes: notes, isActive: isActive)
            persist()
            triggerAutoSyncIfEligible()
            showToast("Đã cập nhật nhân công")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func findOrCreateEquipment(code: String) -> Equipment? {
        do {
            let eq = try AttendanceService.findOrCreateEquipment(in: &db, code: code)
            persist()
            triggerAutoSyncIfEligible()
            return eq
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    func findOrCreateSite(name: String) -> WorkSite? {
        do {
            let site = try AttendanceService.findOrCreateSite(in: &db, name: name)
            persist()
            triggerAutoSyncIfEligible()
            return site
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    func assignEquipment(equipmentId: UUID, to workerId: UUID, workDate: WorkDate, siteId: UUID? = nil) -> Bool {
        do {
            _ = try AttendanceService.assignEquipment(in: &db, equipmentId: equipmentId, to: workerId, workDate: workDate, siteId: siteId)
            persist()
            triggerAutoSyncIfEligible()
            showToast("Đã gán mã máy")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func returnEquipment(equipmentId: UUID) {
        AttendanceService.returnEquipment(in: &db, equipmentId: equipmentId)
        persist()
        triggerAutoSyncIfEligible()
        showToast("Đã thu hồi mã máy")
    }

    func startSession(workerId: UUID, equipmentId: UUID? = nil, siteId: UUID? = nil, notes: String = "") -> Bool {
        do {
            _ = try AttendanceService.startRealTimeSession(in: &db, workerId: workerId, equipmentId: equipmentId, siteId: siteId, notes: notes)
            persist()
            triggerAutoSyncIfEligible()
            showToast("Đã bắt đầu chấm công")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func endSession(sessionId: UUID, returnEquipment: Bool) -> Bool {
        do {
            _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: sessionId, returnEquipment: returnEquipment)
            persist()
            triggerAutoSyncIfEligible()
            showToast(returnEquipment ? "Đã kết thúc & thu hồi máy" : "Đã tạm nghỉ (vẫn giữ máy)")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func bulkCheckIn(workerIds: [UUID], siteId: UUID? = nil, equipmentByWorker: [UUID: UUID] = [:]) -> BulkOperationResult {
        let res = AttendanceService.bulkCheckIn(in: &db, workerIds: workerIds, siteId: siteId, equipmentByWorker: equipmentByWorker)
        persist()
        triggerAutoSyncIfEligible()
        if !res.succeededWorkerIds.isEmpty {
            showToast("Đã vào ca cho \(res.succeededWorkerIds.count) nhân công")
        }
        if !res.failures.isEmpty {
            errorBanner = "Không thể vào ca cho \(res.failures.count) người: \(res.failures.first?.message ?? "")"
        }
        return res
    }

    func bulkCheckOut(workerIds: [UUID], returnEquipment: Bool) -> BulkOperationResult {
        let res = AttendanceService.bulkCheckOut(in: &db, workerIds: workerIds, returnEquipment: returnEquipment)
        persist()
        triggerAutoSyncIfEligible()
        if !res.succeededWorkerIds.isEmpty {
            showToast("Đã kết thúc ca cho \(res.succeededWorkerIds.count) nhân công")
        }
        if !res.failures.isEmpty {
            errorBanner = "Không thể kết thúc ca cho \(res.failures.count) người: \(res.failures.first?.message ?? "")"
        }
        return res
    }

    func saveDaySessionsFromText(
        workerId: UUID,
        workDate: WorkDate,
        text: String,
        equipmentId: UUID?,
        siteId: UUID?,
        allowIncomplete: Bool = false
    ) -> Bool {
        do {
            _ = try AttendanceService.saveDaySessionsFromText(
                in: &db,
                workerId: workerId,
                workDate: workDate,
                text: text,
                equipmentId: equipmentId,
                siteId: siteId,
                allowIncomplete: allowIncomplete
            )
            persist()
            triggerAutoSyncIfEligible()
            showToast("Đã lưu chấm công")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func upsertStructuredSession(
        sessionId: UUID? = nil,
        workerId: UUID,
        workDate: WorkDate,
        startMinute: Int,
        endMinute: Int,
        crossesMidnight: Bool = false,
        equipmentId: UUID? = nil,
        siteId: UUID? = nil,
        notes: String = ""
    ) -> Bool {
        do {
            _ = try AttendanceService.upsertStructuredSession(
                in: &db,
                sessionId: sessionId,
                workerId: workerId,
                workDate: workDate,
                startMinute: startMinute,
                endMinute: endMinute,
                crossesMidnight: crossesMidnight,
                equipmentId: equipmentId,
                siteId: siteId,
                notes: notes
            )
            persist()
            triggerAutoSyncIfEligible()
            showToast("Đã lưu phiên làm việc")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func deleteSession(_ sessionId: UUID) {
        do {
            try AttendanceService.deleteSession(in: &db, sessionId: sessionId)
            persist()
            triggerAutoSyncIfEligible()
            showToast("Đã xóa phiên")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    func recordPayment(workerId: UUID, weekStart: WorkDate, amountVND: Int, note: String, allowOverpayment: Bool = false) -> Bool {
        do {
            _ = try AttendanceService.recordPayment(
                in: &db,
                workerId: workerId,
                weekStart: weekStart,
                amountVND: amountVND,
                note: note,
                allowOverpayment: allowOverpayment
            )
            persist()
            triggerAutoSyncIfEligible()
            showToast("Đã ghi nhận thanh toán \(CurrencyFormatter.formatVND(amountVND))")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func bulkPayOutstanding(workerIds: [UUID], weekStart: WorkDate, skipIncomplete: Bool) -> BulkOperationResult {
        let res = AttendanceService.bulkPayOutstanding(
            in: &db,
            workerIds: workerIds,
            weekStart: weekStart,
            skipWorkersWithIncompleteAttendance: skipIncomplete
        )
        persist()
        triggerAutoSyncIfEligible()
        if !res.succeededWorkerIds.isEmpty {
            showToast("Đã trả lương cho \(res.succeededWorkerIds.count) nhân công")
        }
        if !res.failures.isEmpty {
            errorBanner = "Đã bỏ qua \(res.failures.count) người: \(res.failures.first?.message ?? "")"
        }
        return res
    }

    func voidPayment(_ paymentId: UUID, reason: String) {
        do {
            try AttendanceService.voidPayment(in: &db, paymentId: paymentId, reason: reason)
            persist()
            triggerAutoSyncIfEligible()
            showToast("Đã hủy bản ghi thanh toán")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    func addPayrollRule(effectiveFrom: WorkDate, thresholdMinutes: Int, rateBelow: Int, rateAtOrAbove: Int, roundingStep: Int) -> Bool {
        do {
            _ = try AttendanceService.addPayrollRule(
                in: &db,
                effectiveFrom: effectiveFrom,
                thresholdMinutes: thresholdMinutes,
                rateBelowThresholdVND: rateBelow,
                rateAtOrAboveThresholdVND: rateAtOrAbove,
                roundingStepVND: roundingStep
            )
            persist()
            triggerAutoSyncIfEligible()
            showToast("Đã lưu quy tắc lương mới")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    // MARK: - Backup, Restore & Private XLSX Import

    func exportBackupFile() -> URL? {
        do {
            let data = try BackupManager.exportBackup(snapshot: db)
            let name = "ILTimesheet_Backup_\(WorkDate.today().isoString).json"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    func restoreBackup(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let pkg = try BackupManager.restoreBackup(from: data)
            db = pkg.snapshot
            persist()
            showToast("Đã khôi phục sao lưu (\(db.workers.count) nhân công, \(db.sessions.count) phiên)")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    func importPrivateXLSX(from url: URL) -> XLSXImportReport? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let report = try WeeklyXLSXImporter.importWeeklyWorkbook(data: data, into: &db)
            persist()
            triggerAutoSyncIfEligible()
            showToast("Đã nhập \(report.importedSessionsCount) phiên (thiếu giờ: \(report.incompleteSessionsCount))")
            return report
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    // MARK: - Helpers

    func worker(by id: UUID) -> Worker? {
        db.workers.first { $0.id == id }
    }

    func equipment(by id: UUID?) -> Equipment? {
        guard let id else { return nil }
        return db.equipment.first { $0.id == id }
    }

    func site(by id: UUID?) -> WorkSite? {
        guard let id else { return nil }
        return db.sites.first { $0.id == id }
    }

    static func extractSpreadsheetId(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = trimmed.range(of: "/spreadsheets/d/") {
            let tail = trimmed[range.upperBound...]
            if let slash = tail.firstIndex(of: "/") {
                return String(tail[..<slash])
            }
            return String(tail)
        }
        return trimmed
    }

    #if DEBUG
    private static func makeSyntheticDemoSnapshot() -> DatabaseSnapshot {
        var demo = DatabaseSnapshot()
        let today = WorkDate.today()
        let monday = today.weekStartMonday()
        let siteA = (try? AttendanceService.findOrCreateSite(in: &demo, name: "Xưởng A"))?.id
        let siteB = (try? AttendanceService.findOrCreateSite(in: &demo, name: "Xưởng B"))?.id
        let m01 = (try? AttendanceService.findOrCreateEquipment(in: &demo, code: "M01"))?.id
        let m02 = (try? AttendanceService.findOrCreateEquipment(in: &demo, code: "M02"))?.id
        let m03 = (try? AttendanceService.findOrCreateEquipment(in: &demo, code: "M03"))?.id

        if let w1 = try? AttendanceService.createWorker(in: &demo, fullName: "Nguyễn Văn A", birthYear: 1966).worker,
           let w2 = try? AttendanceService.createWorker(in: &demo, fullName: "Nguyễn Văn A", birthYear: 1977).worker,
           let w3 = try? AttendanceService.createWorker(in: &demo, fullName: "Trần Thị Minh", birthYear: 1984).worker,
           let w4 = try? AttendanceService.createWorker(in: &demo, fullName: "Lê Văn Đức", birthYear: 1990).worker {
            _ = try? AttendanceService.saveDaySessionsFromText(in: &demo, workerId: w1.id, workDate: today, text: "6h-9h30, 10h-11h, 11h30-12h15", equipmentId: m01, siteId: siteA)
            _ = try? AttendanceService.saveDaySessionsFromText(in: &demo, workerId: w2.id, workDate: today, text: "7h-12h, 13h-17h", equipmentId: m02, siteId: siteA)
            _ = try? AttendanceService.saveDaySessionsFromText(in: &demo, workerId: w3.id, workDate: today, text: "7h30-11h30", equipmentId: m03, siteId: siteB)
            _ = try? AttendanceService.saveDaySessionsFromText(in: &demo, workerId: w4.id, workDate: today, text: "17h", equipmentId: nil, siteId: siteB, allowIncomplete: true)
            _ = try? AttendanceService.saveDaySessionsFromText(in: &demo, workerId: w2.id, workDate: monday, text: "7h-12h, 13h-17h", equipmentId: m02, siteId: siteA)
            _ = try? AttendanceService.recordPayment(in: &demo, workerId: w2.id, weekStart: monday, amountVND: 200_000, note: "Tạm ứng tiền mặt")
        }
        return demo
    }
    #endif
}
