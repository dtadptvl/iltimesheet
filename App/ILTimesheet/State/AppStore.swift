import Foundation
import Network
import SwiftUI
import ILTimesheetCore

@MainActor
final class AppStore: ObservableObject {
    @Published var db: DatabaseSnapshot
    @Published var selectedDate: WorkDate = .today()
    @Published var selectedShift: WorkShift = ShiftEngine.suggestedShift()
    @Published var selectedWeekStart: WorkDate = WorkDate.today().weekStartMonday()

    @Published var isOnline: Bool = true
    @Published var isAppActive: Bool = true
    @Published var syncState: SyncLifecycleState = .idle
    @Published var lastSyncMessage: String?
    @Published var errorBanner: String?
    @Published var successToast: String?

    let auth: SelfHostedAuthManager
    private let localStore: LocalDatabaseStore
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.dtadptvl.iltimesheet.network")
    private var syncCoordinator: SyncCoordinator!

    init() {
        let docsDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let appDir = docsDir.appendingPathComponent("ILTimesheet", isDirectory: true)
        self.localStore = LocalDatabaseStore(directoryURL: appDir)
        self.auth = SelfHostedAuthManager()

        var loaded = (try? localStore.load()) ?? DatabaseSnapshot()
        let migratedPending = !loaded.pendingMutations.isEmpty && loaded.shiftSchedules.contains(where: { !$0.isDeleted })
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--synthetic-demo") && loaded.workers.isEmpty {
            loaded = Self.makeSyntheticDemoSnapshot()
        }
        #endif
        if loaded.syncMetadata.serverBaseURL == nil {
            loaded.syncMetadata.serverBaseURL = self.auth.serverBaseURLString
        }
        self.db = loaded
        if migratedPending {
            try? localStore.save(loaded)
        }

        self.syncCoordinator = SyncCoordinator(
            policy: .production,
            readSnapshot: { [weak self] in
                self?.db ?? DatabaseSnapshot()
            },
            applyMerge: { [weak self] batch, pushResp, pullResp, now in
                guard let self else {
                    return SyncRunOutcome(
                        pushedApplied: 0, pushedDuplicates: 0, conflictsDetected: 0,
                        pulledChanges: 0, latestSeq: 0, remainingSyncablePendingCount: 0, unresolvedConflictCount: 0
                    )
                }
                let outcome = SelfHostedSyncEngine.mergeSyncResults(
                    into: &self.db,
                    batch: batch,
                    pushResponse: pushResp,
                    pullResponse: pullResp,
                    now: now
                )
                self.db.syncMetadata.serverBaseURL = self.auth.serverBaseURLString
                self.db.syncMetadata.deviceId = self.auth.deviceId
                self.persist()
                var parts: [String] = ["Đã đồng bộ"]
                if outcome.pushedApplied > 0 { parts.append("đẩy \(outcome.pushedApplied)") }
                if outcome.pulledChanges > 0 { parts.append("nhận \(outcome.pulledChanges)") }
                if outcome.conflictsDetected > 0 { parts.append("\(outcome.conflictsDetected) xung đột cần chọn") }
                self.lastSyncMessage = parts.joined(separator: " · ")
                return outcome
            },
            recordFailure: { [weak self] message in
                guard let self else { return }
                self.db.syncMetadata.lastError = message
                self.persist()
            },
            onUnauthorized: { [weak self] message in
                guard let self else { return }
                self.auth.clearLocalCredentials()
                self.errorBanner = message
            },
            onStateChange: { [weak self] newState in
                self?.syncState = newState
            },
            makeEngine: { [weak self] in
                guard let self, self.auth.isPaired, let deviceId = self.auth.deviceId else {
                    throw SyncError.notAuthenticated
                }
                let api = try self.auth.makeAPIClient()
                return (SelfHostedSyncEngine(api: api), deviceId)
            },
            isEligibleToSync: { [weak self] in
                guard let self else { return (false, false, false) }
                return (self.isOnline, self.auth.isPaired, self.isAppActive)
            }
        )

        self.syncCoordinator.refreshDerivedState()
        startNetworkMonitoring()
    }

    deinit {
        pathMonitor.cancel()
    }

    // MARK: - Persistence & Lifecycle

    func persist() {
        do {
            try localStore.save(db)
        } catch {
            errorBanner = "Lỗi lưu dữ liệu cục bộ: \(error.localizedDescription)"
        }
        syncCoordinator?.refreshDerivedState()
    }

    func setAppActive(_ active: Bool) {
        isAppActive = active
        if active {
            syncCoordinator.handleAppBecameActive()
        } else {
            syncCoordinator.handleAppBackgrounded()
        }
    }

    private func startNetworkMonitoring() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = (path.status == .satisfied)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasOffline = !self.isOnline
                self.isOnline = online
                if online {
                    if wasOffline || SelfHostedSyncEngine.syncablePendingCount(in: self.db) > 0 {
                        self.syncCoordinator.scheduleSync(immediate: wasOffline)
                    } else {
                        self.syncCoordinator.refreshDerivedState()
                    }
                } else {
                    self.syncCoordinator.refreshDerivedState()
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

    // MARK: - Self-Hosted Non-Stalling Synchronization

    var isSyncing: Bool {
        if case .syncing = syncState { return true }
        return false
    }

    var canSync: Bool {
        isOnline && auth.isPaired && auth.serverBaseURL != nil
    }

    var pendingChangesCount: Int {
        SelfHostedSyncEngine.syncablePendingCount(in: db)
    }

    var unresolvedConflictsCount: Int {
        db.conflicts.count
    }

    func scheduleAutoSync(immediate: Bool = false) {
        syncCoordinator.scheduleSync(immediate: immediate)
    }

    func syncNow(silentOnSuccess: Bool = false) async {
        guard isOnline else {
            if !silentOnSuccess {
                errorBanner = "Đang ngoại tuyến. Mọi thay đổi đã được lưu trên iPhone và sẽ tự đồng bộ khi có mạng."
            }
            syncCoordinator.refreshDerivedState()
            return
        }
        guard auth.isPaired else {
            if !silentOnSuccess {
                errorBanner = "Vui lòng ghép nối thiết bị với máy chủ trong Cài đặt để đồng bộ."
            }
            return
        }

        errorBanner = nil
        do {
            _ = try await syncCoordinator.syncNow()
            if !silentOnSuccess {
                showToast(lastSyncMessage ?? "Đã đồng bộ thành công")
            }
        } catch {
            if !silentOnSuccess {
                errorBanner = error.localizedDescription
            }
        }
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

    // MARK: - Domain Mutations (Auto-Persist + Trigger Non-Stalling Sync)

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

    func shiftWindow(for shift: WorkShift, on date: WorkDate) -> ShiftWindow {
        ShiftEngine.window(for: shift, on: date, schedules: db.shiftSchedules)
    }

    @discardableResult
    func setEveningShiftSchedule(for date: WorkDate, startMinute: Int, endMinute: Int? = nil) -> Bool {
        do {
            let cfg = try AttendanceService.setEveningShiftSchedule(
                in: &db,
                workDate: date,
                startMinute: startMinute,
                endMinute: endMinute
            )
            persist()
            scheduleAutoSync()
            showToast("Đã đặt Ca tối \(cfg.formattedRangeClock)")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func startSession(
        workerId: UUID,
        equipmentId: UUID?,
        siteId: UUID? = nil,
        shift: WorkShift? = nil,
        notes: String = "",
        startTime: Date? = nil
    ) -> Bool {
        do {
            _ = try AttendanceService.startRealTimeSession(
                in: &db,
                workerId: workerId,
                equipmentId: equipmentId,
                siteId: siteId,
                shift: shift,
                notes: notes,
                startTime: startTime
            )
            persist()
            scheduleAutoSync()
            let eqCode = equipment(by: equipmentId)?.code ?? ""
            let shiftLabel = shift.map { " (\($0.displayNameVietnamese))" } ?? ""
            showToast(eqCode.isEmpty ? "Đã vào ca\(shiftLabel)" : "Đã vào ca\(shiftLabel) · máy \(eqCode)")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    /// Ends an active work session and ALWAYS returns its assigned equipment immediately.
    func endSession(sessionId: UUID, endTime: Date? = nil) -> Bool {
        let eqCode = db.sessions.first(where: { $0.id == sessionId }).flatMap { equipment(by: $0.equipmentId)?.code }
        do {
            _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: sessionId, endTime: endTime)
            persist()
            scheduleAutoSync()
            showToast(eqCode.map { "Đã ra ca & trả máy \($0)" } ?? "Đã kết thúc phiên làm việc")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func bulkCheckIn(
        workerIds: [UUID],
        equipmentByWorker: [UUID: UUID],
        siteId: UUID? = nil,
        shift: WorkShift? = nil,
        startTime: Date? = nil,
        startTimeByWorker: [UUID: Date] = [:]
    ) -> BulkOperationResult {
        let res = AttendanceService.bulkCheckIn(
            in: &db,
            workerIds: workerIds,
            equipmentByWorker: equipmentByWorker,
            siteId: siteId,
            shift: shift,
            startTime: startTime,
            startTimeByWorker: startTimeByWorker
        )
        persist()
        scheduleAutoSync()
        if !res.succeededWorkerIds.isEmpty {
            let shiftLabel = shift.map { " \($0.displayNameVietnamese)" } ?? ""
            showToast("Đã vào\(shiftLabel) cho \(res.succeededWorkerIds.count) nhân công")
        }
        if !res.failures.isEmpty {
            let summary = res.failures.prefix(2).map(\.message).joined(separator: " • ")
            errorBanner = "Không thể vào ca cho \(res.failures.count) người: \(summary)"
        }
        return res
    }

    func bulkCheckOut(
        workerIds: [UUID],
        shift: WorkShift? = nil,
        endTime: Date? = nil,
        endTimeByWorker: [UUID: Date] = [:]
    ) -> BulkOperationResult {
        let res = AttendanceService.bulkCheckOut(
            in: &db,
            workerIds: workerIds,
            shift: shift,
            endTime: endTime,
            endTimeByWorker: endTimeByWorker
        )
        persist()
        scheduleAutoSync()
        if !res.succeededWorkerIds.isEmpty {
            showToast("Đã ra ca & trả máy cho \(res.succeededWorkerIds.count) nhân công")
        }
        if !res.failures.isEmpty {
            errorBanner = "Không thể ra ca cho \(res.failures.count) người: \(res.failures.first?.message ?? "")"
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
        endMinute: Int?,
        crossesMidnight: Bool = false,
        shift: WorkShift? = nil,
        updateShift: Bool = false,
        equipmentId: UUID? = nil,
        siteId: UUID? = nil,
        notes: String = "",
        requireEquipmentForNewActive: Bool = true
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
                shift: shift,
                updateShift: updateShift,
                equipmentId: equipmentId,
                siteId: siteId,
                notes: notes,
                requireEquipmentForNewActive: requireEquipmentForNewActive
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
        let demoNow = today.toStartOfDayDate().addingTimeInterval(23 * 3600 + 30 * 60)
        let monday = today.weekStartMonday()
        let siteA = (try? AttendanceService.findOrCreateSite(in: &demo, name: "Xưởng A", now: demoNow))?.id
        let siteB = (try? AttendanceService.findOrCreateSite(in: &demo, name: "Xưởng B", now: demoNow))?.id
        let eq001 = (try? AttendanceService.findOrCreateEquipment(in: &demo, code: "IL-001", now: demoNow))?.id
        let eq015 = (try? AttendanceService.findOrCreateEquipment(in: &demo, code: "IL-015", now: demoNow))?.id
        let eq008 = (try? AttendanceService.findOrCreateEquipment(in: &demo, code: "IL-008", now: demoNow))?.id
        let eq020 = (try? AttendanceService.findOrCreateEquipment(in: &demo, code: "IL-020", now: demoNow))?.id

        if ProcessInfo.processInfo.arguments.contains("--demo-overnight-evening") {
            _ = try? AttendanceService.setEveningShiftSchedule(in: &demo, workDate: today, startMinute: 20 * 60 + 30, now: demoNow)
        }

        if let w1 = try? AttendanceService.createWorker(in: &demo, fullName: "Nguyễn Văn A", birthYear: 1966, now: demoNow).worker,
           let w2 = try? AttendanceService.createWorker(in: &demo, fullName: "Nguyễn Văn A", birthYear: 1977, now: demoNow).worker,
           let w3 = try? AttendanceService.createWorker(in: &demo, fullName: "Trần Thị Minh", birthYear: 1984, now: demoNow).worker,
           let w4 = try? AttendanceService.createWorker(in: &demo, fullName: "Lê Văn Đức", birthYear: 1990, now: demoNow).worker {
            // Worker A: 3 sessions with 3 different equipment codes (IL-001, IL-015, IL-008) = 5h15 -> 135,000 VND
            _ = try? AttendanceService.upsertStructuredSession(in: &demo, workerId: w1.id, workDate: today, startMinute: 360, endMinute: 570, shift: .morning, updateShift: true, equipmentId: eq001, siteId: siteA, now: demoNow)
            _ = try? AttendanceService.upsertStructuredSession(in: &demo, workerId: w1.id, workDate: today, startMinute: 600, endMinute: 660, shift: .morning, updateShift: true, equipmentId: eq015, siteId: siteA, now: demoNow)
            _ = try? AttendanceService.upsertStructuredSession(in: &demo, workerId: w1.id, workDate: today, startMinute: 690, endMinute: 735, shift: .morning, updateShift: true, equipmentId: eq008, siteId: siteA, now: demoNow)

            // Worker B: 9h day using IL-020 (270,000 VND) + partial payment
            _ = try? AttendanceService.saveDaySessionsFromText(in: &demo, workerId: w2.id, workDate: today, text: "7h-12h, 13h-17h", equipmentId: eq020, siteId: siteA, now: demoNow)
            if monday != today {
                _ = try? AttendanceService.saveDaySessionsFromText(in: &demo, workerId: w2.id, workDate: monday, text: "7h-12h, 13h-17h", equipmentId: eq020, siteId: siteA, now: demoNow)
            }
            _ = try? AttendanceService.recordPayment(in: &demo, workerId: w2.id, weekStart: monday, amountVND: 200_000, note: "Tạm ứng tiền mặt", now: demoNow)

            // Worker C: active session reusing IL-001 after Worker A returned it (use evening shift if overnight demo)
            let activeShift: WorkShift = ProcessInfo.processInfo.arguments.contains("--demo-overnight-evening") ? .evening : .afternoon
            let activeStart = ProcessInfo.processInfo.arguments.contains("--demo-overnight-evening")
                ? today.toStartOfDayDate().addingTimeInterval(TimeInterval((20 * 60 + 30) * 60))
                : today.toStartOfDayDate().addingTimeInterval(TimeInterval((13 * 60) * 60))
            _ = try? AttendanceService.startRealTimeSession(
                in: &demo,
                workerId: w3.id,
                equipmentId: eq001,
                siteId: siteB,
                shift: activeShift,
                startTime: min(activeStart, Date()),
                now: Date()
            )

            // Worker D: incomplete legacy record
            _ = try? AttendanceService.saveDaySessionsFromText(in: &demo, workerId: w4.id, workDate: today, text: "17h-?", equipmentId: nil, siteId: siteB, allowIncomplete: true, treatStartOnlyAsActive: false, now: demoNow)
        }
        return demo
    }
    #endif
}
