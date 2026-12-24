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

    let auth: SelfHostedAuthManager
    private let localStore: LocalDatabaseStore
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.dtadptvl.iltimesheet.network")
    private var scheduledSyncTask: Task<Void, Never>?
    private var needsFollowUpSync: Bool = false

    init() {
        let docsDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let appDir = docsDir.appendingPathComponent("ILTimesheet", isDirectory: true)
        self.localStore = LocalDatabaseStore(directoryURL: appDir)
        self.auth = SelfHostedAuthManager()

        var loaded = (try? localStore.load()) ?? DatabaseSnapshot()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--synthetic-demo") && loaded.workers.isEmpty {
            loaded = Self.makeSyntheticDemoSnapshot()
        }
        #endif
        if loaded.syncMetadata.serverBaseURL == nil {
            loaded.syncMetadata.serverBaseURL = self.auth.serverBaseURLString
        }
        self.db = loaded

        startNetworkMonitoring()
    }

    deinit {
        pathMonitor.cancel()
        scheduledSyncTask?.cancel()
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
                    self.scheduleAutoSync(immediate: wasOffline)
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

    // MARK: - Self-Hosted Non-Destructive Synchronization (Closes P0-1, P0-2, P1-1)

    var canSync: Bool {
        isOnline && auth.isPaired && auth.serverBaseURL != nil
    }

    var pendingChangesCount: Int {
        db.pendingMutations.count
    }

    var unresolvedConflictsCount: Int {
        db.conflicts.count
    }

    /// Schedules debounced auto-sync and guarantees rapid consecutive local edits
    /// arriving during an active sync or debounce window are NEVER dropped!
    func scheduleAutoSync(immediate: Bool = false) {
        guard canSync else { return }
        if isSyncing {
            needsFollowUpSync = true
            return
        }
        scheduledSyncTask?.cancel()
        scheduledSyncTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(for: .seconds(2))
            }
            guard !Task.isCancelled else { return }
            await self?.syncNow(silentOnSuccess: true)
        }
    }

    func syncNow(silentOnSuccess: Bool = false) async {
        if isSyncing {
            needsFollowUpSync = true
            return
        }
        guard isOnline else {
            if !silentOnSuccess {
                errorBanner = "Đang ngoại tuyến. Mọi thay đổi đã được lưu trên iPhone và sẽ tự đồng bộ khi có mạng."
            }
            return
        }
        guard auth.isPaired, let deviceId = auth.deviceId else {
            if !silentOnSuccess {
                errorBanner = "Vui lòng ghép nối thiết bị với máy chủ trong Cài đặt để đồng bộ."
            }
            return
        }

        isSyncing = true
        needsFollowUpSync = false
        errorBanner = nil

        defer {
            isSyncing = false
        }

        do {
            let api = try auth.makeAPIClient()
            let engine = SelfHostedSyncEngine(api: api)

            var totalPushed = 0
            var totalPulled = 0
            var totalConflicts = 0
            var passCount = 0

            // Loop at most 3 passes if concurrent local edits arrived while network I/O was in flight
            repeat {
                passCount += 1
                needsFollowUpSync = false

                // Phase 1 (MainActor): Snapshot outbox operations without blocking UI edits
                let batch = SelfHostedSyncEngine.prepareSyncBatch(from: db, deviceId: deviceId)

                // Phase 2 (Async): Network round trip — user may continue editing `self.db` freely!
                let (pushResp, pullResp) = try await engine.executeNetworkRoundTrip(batch: batch)

                // Phase 3 (MainActor): Non-destructively merge into LIVE `self.db`!
                // Never replaces `self.db` with a stale pre-sync copy (P0-2 closed!).
                let outcome = SelfHostedSyncEngine.mergeSyncResults(
                    into: &self.db,
                    batch: batch,
                    pushResponse: pushResp,
                    pullResponse: pullResp
                )
                self.db.syncMetadata.serverBaseURL = auth.serverBaseURLString
                self.db.syncMetadata.deviceId = deviceId
                persist()

                totalPushed += outcome.pushedApplied
                totalPulled += outcome.pulledChanges
                totalConflicts += outcome.conflictsDetected

                if outcome.hasRemainingPendingMutations {
                    needsFollowUpSync = true
                }
            } while needsFollowUpSync && passCount < 3

            var parts: [String] = ["Đã đồng bộ"]
            if totalPushed > 0 { parts.append("đẩy \(totalPushed)") }
            if totalPulled > 0 { parts.append("nhận \(totalPulled)") }
            if totalConflicts > 0 { parts.append("\(totalConflicts) xung đột cần chọn") }
            lastSyncMessage = parts.joined(separator: " · ")
            if !silentOnSuccess {
                showToast(lastSyncMessage ?? "Đã đồng bộ thành công")
            }
        } catch let err as SyncError {
            db.syncMetadata.lastError = err.localizedDescription
            persist()
            if case .unauthorized = err {
                auth.clearLocalCredentials()
            }
            if !silentOnSuccess || isUnauthorized(err) {
                errorBanner = err.localizedDescription
            }
        } catch {
            db.syncMetadata.lastError = error.localizedDescription
            persist()
            if !silentOnSuccess {
                errorBanner = error.localizedDescription
            }
        }
    }

    private func isUnauthorized(_ err: SyncError) -> Bool {
        if case .unauthorized = err { return true }
        return false
    }

    func resolveConflict(_ conflict: SyncConflict, choice: ConflictResolutionChoice) {
        do {
            try SelfHostedSyncEngine.resolveConflict(in: &db, conflictId: conflict.id, choice: choice)
            persist()
            showToast("Đã xử lý xung đột.")
            scheduleAutoSync(immediate: true)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Domain Mutations (Auto-Persist + Trigger Sync)

    @discardableResult
    func createWorker(fullName: String, birthYear: Int?, notes: String = "") -> WorkerCreationResult? {
        do {
            let res = try AttendanceService.createWorker(in: &db, fullName: fullName, birthYear: birthYear, notes: notes)
            persist()
            scheduleAutoSync()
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
            scheduleAutoSync()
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
            scheduleAutoSync()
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
            scheduleAutoSync()
            return site
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    func startSession(workerId: UUID, equipmentId: UUID?, siteId: UUID? = nil, notes: String = "") -> Bool {
        do {
            _ = try AttendanceService.startRealTimeSession(in: &db, workerId: workerId, equipmentId: equipmentId, siteId: siteId, notes: notes)
            persist()
            scheduleAutoSync()
            let eqCode = equipment(by: equipmentId)?.code ?? ""
            showToast(eqCode.isEmpty ? "Đã bắt đầu phiên làm việc" : "Đã bắt đầu phiên · máy \(eqCode)")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    /// Ends an active work session and ALWAYS returns its assigned equipment immediately.
    func endSession(sessionId: UUID) -> Bool {
        let eqCode = db.sessions.first(where: { $0.id == sessionId }).flatMap { equipment(by: $0.equipmentId)?.code }
        do {
            _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: sessionId)
            persist()
            scheduleAutoSync()
            showToast(eqCode.map { "Đã kết thúc phiên & trả máy \($0)" } ?? "Đã kết thúc phiên & trả máy")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func bulkCheckIn(workerIds: [UUID], equipmentByWorker: [UUID: UUID], siteId: UUID? = nil) -> BulkOperationResult {
        let res = AttendanceService.bulkCheckIn(in: &db, workerIds: workerIds, equipmentByWorker: equipmentByWorker, siteId: siteId)
        persist()
        scheduleAutoSync()
        if !res.succeededWorkerIds.isEmpty {
            showToast("Đã vào ca cho \(res.succeededWorkerIds.count) nhân công")
        }
        if !res.failures.isEmpty {
            let summary = res.failures.prefix(2).map(\.message).joined(separator: " • ")
            errorBanner = "Không thể vào ca cho \(res.failures.count) người: \(summary)"
        }
        return res
    }

    func bulkCheckOut(workerIds: [UUID]) -> BulkOperationResult {
        let res = AttendanceService.bulkCheckOut(in: &db, workerIds: workerIds)
        persist()
        scheduleAutoSync()
        if !res.succeededWorkerIds.isEmpty {
            showToast("Đã kết thúc ca & trả máy cho \(res.succeededWorkerIds.count) nhân công")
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
            scheduleAutoSync()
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
            scheduleAutoSync()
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
            scheduleAutoSync()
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
            scheduleAutoSync()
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
        scheduleAutoSync()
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
            scheduleAutoSync()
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
            scheduleAutoSync()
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
            scheduleAutoSync()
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

    #if DEBUG
    private static func makeSyntheticDemoSnapshot() -> DatabaseSnapshot {
        var demo = DatabaseSnapshot()
        let today = WorkDate.today()
        let monday = today.weekStartMonday()
        let siteA = (try? AttendanceService.findOrCreateSite(in: &demo, name: "Xưởng A"))?.id
        let siteB = (try? AttendanceService.findOrCreateSite(in: &demo, name: "Xưởng B"))?.id
        let eq001 = (try? AttendanceService.findOrCreateEquipment(in: &demo, code: "IL-001"))?.id
        let eq015 = (try? AttendanceService.findOrCreateEquipment(in: &demo, code: "IL-015"))?.id
        let eq008 = (try? AttendanceService.findOrCreateEquipment(in: &demo, code: "IL-008"))?.id
        let eq020 = (try? AttendanceService.findOrCreateEquipment(in: &demo, code: "IL-020"))?.id

        if let w1 = try? AttendanceService.createWorker(in: &demo, fullName: "Nguyễn Văn A", birthYear: 1966).worker,
           let w2 = try? AttendanceService.createWorker(in: &demo, fullName: "Nguyễn Văn A", birthYear: 1977).worker,
           let w3 = try? AttendanceService.createWorker(in: &demo, fullName: "Trần Thị Minh", birthYear: 1984).worker,
           let w4 = try? AttendanceService.createWorker(in: &demo, fullName: "Lê Văn Đức", birthYear: 1990).worker {
            // Worker A: 3 sessions with 3 different equipment codes (IL-001, IL-015, IL-008) = 5h15 -> 135,000 VND
            _ = try? AttendanceService.upsertStructuredSession(in: &demo, workerId: w1.id, workDate: today, startMinute: 360, endMinute: 570, equipmentId: eq001, siteId: siteA)
            _ = try? AttendanceService.upsertStructuredSession(in: &demo, workerId: w1.id, workDate: today, startMinute: 600, endMinute: 660, equipmentId: eq015, siteId: siteA)
            _ = try? AttendanceService.upsertStructuredSession(in: &demo, workerId: w1.id, workDate: today, startMinute: 690, endMinute: 735, equipmentId: eq008, siteId: siteA)

            // Worker B: 9h day using IL-020 (270,000 VND) + partial payment
            _ = try? AttendanceService.saveDaySessionsFromText(in: &demo, workerId: w2.id, workDate: today, text: "7h-12h, 13h-17h", equipmentId: eq020, siteId: siteA)
            if monday != today {
                _ = try? AttendanceService.saveDaySessionsFromText(in: &demo, workerId: w2.id, workDate: monday, text: "7h-12h, 13h-17h", equipmentId: eq020, siteId: siteA)
            }
            _ = try? AttendanceService.recordPayment(in: &demo, workerId: w2.id, weekStart: monday, amountVND: 200_000, note: "Tạm ứng tiền mặt")

            // Worker C: active session reusing IL-001 after Worker A returned it
            _ = try? AttendanceService.startRealTimeSession(in: &demo, workerId: w3.id, equipmentId: eq001, siteId: siteB)

            // Worker D: incomplete legacy record
            _ = try? AttendanceService.saveDaySessionsFromText(in: &demo, workerId: w4.id, workDate: today, text: "17h", equipmentId: nil, siteId: siteB, allowIncomplete: true)
        }
        return demo
    }
    #endif
}
