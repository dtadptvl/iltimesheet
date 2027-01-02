import Foundation
import Network
import SwiftUI
import ILTimesheetCore

@MainActor
final class AppStore: ObservableObject {
    @Published var db: DatabaseSnapshot
    @Published var selectedDate: WorkDate = .today()
    @Published var selectedShift: WorkShift = ShiftEngine.suggestedShift()
    @Published var selectedWeekStart: WorkDate = WorkDate.defaultPayrollCycleStart()
    @Published var defaultSiteId: UUID? = nil

    @Published var isOnline: Bool = true
    @Published var isAppActive: Bool = true
    @Published var syncState: SyncLifecycleState = .idle
    @Published var lastSyncMessage: String?
    @Published var errorBanner: String?
    @Published var successToast: String?
    @Published var activeCheckInDraft: CheckInDraft? = nil
    @Published var activeCheckOutDraft: CheckOutDraft? = nil

    private static let defaultSiteUserDefaultsKey = "il_default_site_id"

    let auth: SelfHostedAuthManager
    private let localStore: LocalDatabaseStore
    private let persistenceCoordinator: DurableSnapshotCoordinator
    private let checkInDraftStore: CheckInDraftStore
    private let checkOutDraftStore: CheckOutDraftStore
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.dtadptvl.iltimesheet.network")
    private var syncCoordinator: SyncCoordinator!
    private var lastSyncMergePersistenceError: String?
    private var lastObservedVietnamDay: WorkDate = .today()
    private var dayRolloverTask: Task<Void, Never>?

    init(
        directoryURL: URL? = nil,
        writeHandler: (@Sendable (Data, URL) throws -> Void)? = nil,
        draftWriteHandler: (@Sendable (Data, URL) throws -> Void)? = nil,
        draftClearHandler: (@Sendable (URL) throws -> Void)? = nil
    ) {
        let appDir: URL
        if let directoryURL {
            appDir = directoryURL
        } else {
            let docsDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            appDir = docsDir.appendingPathComponent("ILTimesheet", isDirectory: true)
        }
        let store = LocalDatabaseStore(directoryURL: appDir, writeHandler: writeHandler)
        self.localStore = store
        self.persistenceCoordinator = DurableSnapshotCoordinator(store: store)
        self.checkInDraftStore = CheckInDraftStore(
            directoryURL: appDir,
            writeHandler: draftWriteHandler ?? writeHandler,
            clearHandler: draftClearHandler
        )
        self.checkOutDraftStore = CheckOutDraftStore(
            directoryURL: appDir,
            writeHandler: draftWriteHandler ?? writeHandler,
            clearHandler: draftClearHandler
        )
        self.auth = SelfHostedAuthManager()

        var loaded = (try? persistenceCoordinator.load()) ?? DatabaseSnapshot()
        let migratedPending = !loaded.pendingMutations.isEmpty && loaded.shiftSchedules.contains(where: { !$0.isDeleted })
        let mergedDuplicateEquipment = SelfHostedSyncEngine.reconcileCanonicalEquipment(in: &loaded) > 0
        let reconciledStaleOnLaunch = AttendanceService.reconcileStalePreviousDaySessions(in: &loaded, now: Date(), source: .iosApp).didMutate
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--v2113-empty-30") {
            loaded = Self.makeV2113EmptyThirtyWorkersSnapshot()
        } else if ProcessInfo.processInfo.arguments.contains("--perf-scale-200") {
            loaded = Self.makePerfScale200Snapshot()
        } else if ProcessInfo.processInfo.arguments.contains("--v282-demo") {
            let zeroActive = ProcessInfo.processInfo.arguments.contains("--zero-active")
            loaded = Self.makeV282LayoutDemoSnapshot(zeroActive: zeroActive)
        } else if ProcessInfo.processInfo.arguments.contains("--mixed-state-demo") {
            loaded = Self.makeMixedStateSevenWorkersSnapshot()
        } else if ProcessInfo.processInfo.arguments.contains("--synthetic-demo") && loaded.workers.isEmpty {
            loaded = Self.makeSyntheticDemoSnapshot()
        }
        #endif
        if loaded.syncMetadata.serverBaseURL == nil {
            loaded.syncMetadata.serverBaseURL = self.auth.serverBaseURLString
        }
        self.db = loaded
        if migratedPending || mergedDuplicateEquipment || reconciledStaleOnLaunch {
            _ = try? persistenceCoordinator.persist(loaded)
        }
        self.defaultSiteId = Self.resolveInitialDefaultSiteId(in: loaded)
        self.activeCheckInDraft = CheckInSubmissionCoordinator.reconcilePersistedDraft(
            siteId: self.defaultSiteId,
            against: self.db,
            draftStore: self.checkInDraftStore
        ).draft
        self.activeCheckOutDraft = CheckOutSubmissionCoordinator.reconcilePersistedDraft(
            siteId: self.defaultSiteId,
            against: self.db,
            draftStore: self.checkOutDraftStore
        ).draft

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
                var candidate = self.db
                let outcome = SelfHostedSyncEngine.mergeSyncResults(
                    into: &candidate,
                    batch: batch,
                    pushResponse: pushResp,
                    pullResponse: pullResp,
                    now: now
                )
                _ = AttendanceService.reconcileStalePreviousDaySessions(in: &candidate, now: now, source: .iosApp)
                candidate.syncMetadata.serverBaseURL = self.auth.serverBaseURLString
                candidate.syncMetadata.deviceId = self.auth.deviceId
                do {
                    try self.persistenceCoordinator.persist(candidate)
                    self.lastSyncMergePersistenceError = nil
                    self.db = candidate
                    self.ensureValidSelectedSiteSelection(notifyIfChanged: true)
                    self.refreshActiveCheckInDraft()
                    self.refreshActiveCheckOutDraft()
                    self.syncCoordinator?.refreshDerivedState()
                } catch {
                    let persistMsg = "Lỗi lưu dữ liệu đồng bộ vào thiết bị: \(error.localizedDescription)"
                    self.lastSyncMergePersistenceError = persistMsg
                    self.errorBanner = persistMsg
                    return SyncRunOutcome(
                        pushedApplied: 0, pushedDuplicates: 0, conflictsDetected: 0,
                        pulledChanges: 0, latestSeq: self.db.syncMetadata.lastSyncSeq,
                        remainingSyncablePendingCount: SelfHostedSyncEngine.syncablePendingCount(in: self.db),
                        unresolvedConflictCount: self.db.conflicts.count
                    )
                }
                var parts: [String] = ["Đã đồng bộ"]
                if outcome.pushedApplied > 0 { parts.append("đẩy \(outcome.pushedApplied)") }
                if outcome.pulledChanges > 0 { parts.append("nhận \(outcome.pulledChanges)") }
                if outcome.conflictsDetected > 0 { parts.append("\(outcome.conflictsDetected) xung đột cần chọn") }
                self.lastSyncMessage = parts.joined(separator: " · ")
                return outcome
            },
            recordFailure: { [weak self] message in
                guard let self else { return }
                _ = try? self.commitTransaction { candidate in
                    candidate.syncMetadata.lastError = message
                }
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
            },
            onBeforePrepare: { [weak self] now in
                guard let self else { return }
                _ = try? self.commitTransactionIfChanged(shouldPersist: { $0 }) { candidate in
                    let staleReconciled = AttendanceService.reconcileStalePreviousDaySessions(in: &candidate, now: now, source: .iosApp).didMutate
                    let expiredFuture = SelfHostedSyncEngine.revalidateExpiredFutureStartConflicts(in: &candidate, now: now) > 0
                    return staleReconciled || expiredFuture
                }
            }
        )

        self.syncCoordinator.refreshDerivedState()
        startNetworkMonitoring()
        startDayRolloverMonitor()
        if self.auth.isPaired && (self.needsSiteOwnershipBackfill || reconciledStaleOnLaunch) {
            self.syncCoordinator.scheduleSync(immediate: true)
        }
        #if DEBUG
        if directoryURL == nil {
            if ProcessInfo.processInfo.arguments.contains("--verify-v292-appstore") {
                Self.runV292AppStoreSelfTest()
            } else if ProcessInfo.processInfo.arguments.contains("--seed-v292-force-kill") {
                self.seedV292ForceKillRegistrationScenario()
            } else if ProcessInfo.processInfo.arguments.contains("--audit-v292-relaunch") {
                self.auditV292RelaunchRecoveryScenario()
            }
        }
        #endif
    }

    var needsSiteOwnershipBackfill: Bool {
        let hasUnassigned = db.workers.contains { !$0.isDeleted && $0.siteId == nil }
            || db.equipment.contains { !$0.isDeleted && $0.siteId == nil }
        return db.syncMetadata.lastSyncSeq > 0 && (!db.syncMetadata.didBackfillSiteOwnership || hasUnassigned)
    }

    deinit {
        pathMonitor.cancel()
        dayRolloverTask?.cancel()
    }

    /// Reconciles any previous-day `.active` sessions into `.incomplete` and releases expired equipment locks
    /// durably before check-in, equipment picker opening, foregrounding, or midnight rollover.
    @discardableResult
    func reconcileStaleSessionsIfNeeded(now: Date = Date(), triggerSyncIfChanged: Bool = true) -> AttendanceService.StaleReconciliationResult {
        let result = (try? commitTransactionIfChanged(shouldPersist: { $0.didMutate }) { candidate in
            AttendanceService.reconcileStalePreviousDaySessions(in: &candidate, now: now, source: .iosApp)
        }) ?? AttendanceService.StaleReconciliationResult()
        if result.didMutate && triggerSyncIfChanged && auth.isPaired && isOnline {
            syncCoordinator?.scheduleSync(immediate: true)
        }
        return result
    }

    private func startDayRolloverMonitor() {
        dayRolloverTask?.cancel()
        lastObservedVietnamDay = .today()
        dayRolloverTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self, !Task.isCancelled else { break }
                let now = Date()
                let today = WorkDate(date: now)
                let nowMinute = MinuteFormatter.minuteOfDay(from: now)
                if today != self.lastObservedVietnamDay {
                    let previousDay = self.lastObservedVietnamDay
                    self.lastObservedVietnamDay = today
                    _ = self.reconcileStaleSessionsIfNeeded(now: now, triggerSyncIfChanged: true)
                    if self.selectedDate == previousDay {
                        self.selectedDate = today
                    }
                    if self.auth.isPaired && self.isOnline {
                        self.syncCoordinator?.scheduleSync(immediate: true)
                    }
                } else {
                    let hasDueScheduled = self.db.sessions.contains { s in
                        guard !s.isDeleted, s.state == .active, let sched = s.scheduledEndMinute else { return false }
                        return s.workDate < today || (s.workDate == today && sched <= nowMinute)
                    }
                    if hasDueScheduled {
                        _ = self.reconcileStaleSessionsIfNeeded(now: now, triggerSyncIfChanged: true)
                    }
                }
            }
        }
    }

    // MARK: - Persistence & Lifecycle

    /// Applies a domain mutation on a candidate snapshot and commits to live `db` ONLY after
    /// synchronous, serialized, atomic local disk persistence succeeds via `DurableSnapshotCoordinator`.
    /// If disk persistence fails, live `db` remains untouched and the error is propagated so no
    /// mutation is ever acknowledged without durable local storage.
    private func commitTransaction<T>(_ mutate: (inout DatabaseSnapshot) throws -> T) throws -> T {
        do {
            let committed = try persistenceCoordinator.commit(current: db, mutate: mutate)
            db = committed.snapshot
            syncCoordinator?.refreshDerivedState()
            return committed.value
        } catch let domainError as DomainError {
            throw domainError
        } catch {
            throw DomainError.invalidInput("Không thể lưu dữ liệu vào thiết bị. Dữ liệu cũ vẫn được giữ nguyên. (\(error.localizedDescription))")
        }
    }

    /// Variant of `commitTransaction` that skips disk I/O when `shouldPersist(value)` is `false`
    /// (e.g., bulk operations with zero succeeded records) while preserving synchronous durability
    /// whenever any record actually changed.
    private func commitTransactionIfChanged<T>(
        shouldPersist: (T) -> Bool,
        _ mutate: (inout DatabaseSnapshot) throws -> T
    ) throws -> T {
        do {
            let committed = try persistenceCoordinator.commitIfChanged(
                current: db,
                shouldPersist: shouldPersist,
                mutate: mutate
            )
            if committed.persisted {
                db = committed.snapshot
                syncCoordinator?.refreshDerivedState()
            }
            return committed.value
        } catch let domainError as DomainError {
            throw domainError
        } catch {
            throw DomainError.invalidInput("Không thể lưu dữ liệu vào thiết bị. Dữ liệu cũ vẫn được giữ nguyên. (\(error.localizedDescription))")
        }
    }

    /// Helper for bulk operations: guarantees durable disk persistence before acknowledging any
    /// succeeded items. If disk persistence fails, rolls back live `db` cleanly and returns a
    /// failure `BulkOperationResult` with 0 succeeded workers so the UI never displays false success.
    private func commitBulkTransaction(
        workerIds: [UUID],
        _ mutate: (inout DatabaseSnapshot) -> BulkOperationResult
    ) -> BulkOperationResult {
        do {
            return try commitTransactionIfChanged(
                shouldPersist: { !$0.succeededWorkerIds.isEmpty },
                mutate
            )
        } catch {
            let msg = error.localizedDescription
            errorBanner = msg
            let failures: [(workerId: UUID, message: String)] = workerIds.map { workerId in
                (workerId: workerId, message: msg)
            }
            return BulkOperationResult(succeededWorkerIds: [], failures: failures)
        }
    }

    func setAppActive(_ active: Bool) {
        isAppActive = active
        if active {
            let today = WorkDate.today()
            let dayChanged = (today != lastObservedVietnamDay)
            if dayChanged {
                let previousDay = lastObservedVietnamDay
                lastObservedVietnamDay = today
                if selectedDate == previousDay {
                    selectedDate = today
                }
            }
            _ = reconcileStaleSessionsIfNeeded(now: Date(), triggerSyncIfChanged: false)
            refreshActiveCheckInDraft()
            refreshActiveCheckOutDraft()
            syncCoordinator.handleAppBecameActive()
            if auth.isPaired && (needsSiteOwnershipBackfill || dayChanged) {
                syncCoordinator.scheduleSync(immediate: true)
            }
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
                    if wasOffline || SelfHostedSyncEngine.syncablePendingCount(in: self.db) > 0 || self.needsSiteOwnershipBackfill {
                        self.syncCoordinator.scheduleSync(immediate: wasOffline || self.needsSiteOwnershipBackfill)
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

    @discardableResult
    func syncNow(silentOnSuccess: Bool = false) async -> CheckOutAuthoritativeSyncResult {
        guard isOnline else {
            let offlineMsg = "Đang ngoại tuyến. Mọi thay đổi đã được lưu trên iPhone và sẽ tự đồng bộ khi có mạng."
            if !silentOnSuccess {
                errorBanner = offlineMsg
            }
            syncCoordinator.refreshDerivedState()
            return .offline(message: offlineMsg)
        }
        guard auth.isPaired else {
            if !silentOnSuccess {
                errorBanner = "Vui lòng ghép nối thiết bị với máy chủ trong Cài đặt để đồng bộ."
            }
            return .localOnlyUnpaired
        }

        errorBanner = nil
        lastSyncMergePersistenceError = nil
        do {
            _ = try await syncCoordinator.syncNow()
            if let persistErr = lastSyncMergePersistenceError {
                if !silentOnSuccess {
                    errorBanner = persistErr
                }
                return .failed(message: persistErr)
            }
            if !silentOnSuccess {
                showToast(lastSyncMessage ?? "Đã đồng bộ thành công")
            }
            return .verifiedWithServer
        } catch {
            let msg = error.localizedDescription
            if !silentOnSuccess {
                errorBanner = msg
            }
            return .failed(message: msg)
        }
    }

    /// Authoritatively reconciles unresolved checkout submissions before permitting a new checkout intent
    /// to retire an older `UnresolvedCheckOutSubmission`. Returns the exact sync verification outcome so
    /// offline/failed syncs NEVER authorize replacing an unresolved submission.
    func reconcileCheckOutUnresolvedForIntentChange(
        siteId: UUID?,
        now: Date = Date()
    ) async -> CheckOutIntentReconciliationOutcome {
        let outcome = await CheckOutSubmissionCoordinator.reconcileUnresolvedForIntentChange(
            siteId: siteId,
            isPaired: auth.isPaired,
            isOnline: isOnline,
            draftStore: checkOutDraftStore,
            readSnapshot: { self.db },
            performAuthoritativeSync: { await self.syncNow(silentOnSuccess: true) },
            now: now
        )
        if siteId == resolvedDefaultSiteId {
            activeCheckOutDraft = outcome.updatedDraft
        }
        return outcome
    }

    func resolveConflict(_ conflict: SyncConflict, choice: ConflictResolutionChoice) {
        do {
            try commitTransaction { candidate in
                try SelfHostedSyncEngine.resolveConflict(in: &candidate, conflictId: conflict.id, choice: choice)
            }
            showToast("Đã xử lý xung đột.")
            scheduleAutoSync(immediate: true)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Domain Mutations (Auto-Persist + Trigger Non-Stalling Sync)

    @discardableResult
    func createWorker(fullName: String, birthYear: Int?, cccd: String? = nil, siteId: UUID? = nil, notes: String = "") -> WorkerCreationResult? {
        switch createWorkerResult(fullName: fullName, birthYear: birthYear, cccd: cccd, siteId: siteId, notes: notes) {
        case .success(let res):
            return res
        case .failure(let error):
            errorBanner = error.localizedDescription
            return nil
        }
    }

    func createWorkerResult(
        fullName: String,
        birthYear: Int?,
        cccd: String? = nil,
        siteId: UUID? = nil,
        notes: String = ""
    ) -> Result<WorkerCreationResult, Error> {
        do {
            let effectiveSiteId = siteId ?? resolvedDefaultSiteId
            let res = try commitTransaction { candidate in
                try AttendanceService.createWorker(
                    in: &candidate,
                    fullName: fullName,
                    birthYear: birthYear,
                    cccd: cccd,
                    siteId: effectiveSiteId,
                    notes: notes
                )
            }
            scheduleAutoSync()
            return .success(res)
        } catch {
            return .failure(error)
        }
    }

    func assignUnassignedWorkerSite(workerId: UUID, toSiteId: UUID) -> Bool {
        do {
            let updated = try commitTransaction { candidate in
                try AttendanceService.assignUnassignedWorkerSite(in: &candidate, workerId: workerId, toSiteId: toSiteId)
            }
            scheduleAutoSync()
            let siteName = site(by: toSiteId)?.name ?? "Site"
            showToast("Đã gán \(updated.fullName) vào \(siteName)")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func assignUnassignedEquipmentSite(equipmentId: UUID, toSiteId: UUID) -> Bool {
        do {
            let updated = try commitTransaction { candidate in
                try AttendanceService.assignUnassignedEquipmentSite(in: &candidate, equipmentId: equipmentId, toSiteId: toSiteId)
            }
            scheduleAutoSync()
            let siteName = site(by: toSiteId)?.name ?? "Site"
            showToast("Đã gán mã máy \(updated.code) vào \(siteName)")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    /// Canonical legacy Site ("Trịnh Xá") ID if present, used strictly to preserve legacy `siteId == nil` historical sessions.
    var legacyDefaultSiteId: UUID? {
        AttendanceService.canonicalLegacyDefaultSiteId(in: db.sites)
    }

    var activeSiteName: String {
        site(by: resolvedDefaultSiteId)?.name ?? "Chưa chọn Site"
    }

    func setDefaultSite(id: UUID?) {
        defaultSiteId = id
        if let id {
            UserDefaults.standard.set(id.uuidString, forKey: Self.defaultSiteUserDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.defaultSiteUserDefaultsKey)
        }
        refreshActiveCheckInDraft()
        refreshActiveCheckOutDraft()
    }

    // MARK: - Durable Check-In Draft Persistence (Site-Scoped)

    func refreshActiveCheckInDraft() {
        activeCheckInDraft = CheckInSubmissionCoordinator.reconcilePersistedDraft(
            siteId: resolvedDefaultSiteId,
            against: db,
            draftStore: checkInDraftStore
        ).draft
    }

    func loadCheckInDraft(forSiteId siteId: UUID?) -> CheckInDraft? {
        let outcome = CheckInSubmissionCoordinator.reconcilePersistedDraft(
            siteId: siteId,
            against: db,
            draftStore: checkInDraftStore
        )
        if siteId == resolvedDefaultSiteId {
            activeCheckInDraft = outcome.draft
        }
        return outcome.draft
    }

    /// Crash-safe unified check-in submission: durably records planned submission identities into
    /// `CheckInDraftStore` BEFORE committing attendance + outbox via `DurableSnapshotCoordinator`,
    /// then reconciles & cleans/updates the draft atomically.
    func submitCheckInDraft(
        _ draft: CheckInDraft,
        allowEquipmentTimeOverlap: Bool = true,
        allowFutureStartToday: Bool = false,
        now: Date = Date(),
        faultHook: ((CheckInSubmissionFaultPoint) throws -> Void)? = nil
    ) -> CheckInDraftSubmissionOutcome {
        do {
            let outcome = try CheckInSubmissionCoordinator.submitDraft(
                draft,
                allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                allowFutureStartToday: allowFutureStartToday,
                currentSnapshot: db,
                persistence: persistenceCoordinator,
                draftStore: checkInDraftStore,
                now: now,
                source: .iosApp,
                faultHook: faultHook
            )
            db = outcome.committedSnapshot
            if draft.siteId == resolvedDefaultSiteId {
                activeCheckInDraft = outcome.remainingDraft
            }
            syncCoordinator?.refreshDerivedState()
            if !outcome.bulkResult.succeededWorkerIds.isEmpty {
                scheduleAutoSync()
                let verb = draft.sharedEndMinute == nil ? "chấm công vào" : "lưu chấm công"
                showToast("Đã \(verb) cho \(outcome.bulkResult.succeededWorkerIds.count) nhân công")
            }
            if !outcome.bulkResult.failures.isEmpty {
                let summary = outcome.bulkResult.failures.prefix(2).map(\.message).joined(separator: " • ")
                errorBanner = "Không thể lưu cho \(outcome.bulkResult.failures.count) người: \(summary)"
            }
            return outcome
        } catch {
            let msg = error.localizedDescription
            errorBanner = msg
            return CheckInDraftSubmissionOutcome(
                committedSnapshot: db,
                bulkResult: BulkOperationResult(
                    succeededWorkerIds: [],
                    failures: draft.selectedWorkerIds.map { ($0, msg) }
                ),
                remainingDraft: draft,
                didClearDraft: false,
                draftStorageError: msg
            )
        }
    }

    /// Crash-safe explicit equipment transfer initiated from inside `Vào ca`.
    /// ALWAYS applies `outcome.committedSnapshot` to `self.db`, updates outbox/sync state, and
    /// surfaces any post-commit draft cleanup failure clearly without reverting committed DB state.
    func transferEquipmentInDraft(
        _ draft: CheckInDraft,
        equipmentId: UUID,
        targetWorkerId: UUID,
        startTime: Date?,
        allowEquipmentTimeOverlap: Bool = true,
        allowFutureStartToday: Bool = false,
        now: Date = Date(),
        faultHook: ((CheckInSubmissionFaultPoint) throws -> Void)? = nil
    ) -> Result<CheckInEquipmentTransferOutcome, Error> {
        let eqCode = equipment(by: equipmentId)?.code ?? ""
        do {
            let outcome = try CheckInSubmissionCoordinator.transferEquipmentInDraft(
                draft,
                equipmentId: equipmentId,
                targetWorkerId: targetWorkerId,
                startTime: startTime,
                allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                allowFutureStartToday: allowFutureStartToday,
                currentSnapshot: db,
                persistence: persistenceCoordinator,
                draftStore: checkInDraftStore,
                now: now,
                source: .iosApp,
                faultHook: faultHook
            )
            db = outcome.committedSnapshot
            if draft.siteId == resolvedDefaultSiteId {
                activeCheckInDraft = outcome.remainingDraft
            }
            syncCoordinator?.refreshDerivedState()
            scheduleAutoSync()
            if let storageErr = outcome.draftStorageError {
                errorBanner = storageErr
            } else {
                showToast(eqCode.isEmpty ? "Đã chuyển máy & vào ca" : "Đã chuyển máy \(eqCode) & vào ca")
            }
            return .success(outcome)
        } catch {
            return .failure(error)
        }
    }

    /// Crash-safe nested worker registration inside `Vào ca`.
    /// Persists planned worker UUID + intent into `CheckInDraftStore` BEFORE committing `Worker` to SQLite/JSON,
    /// and ALWAYS retains `committedSnapshot` in `self.db` even if post-commit draft cleanup fails.
    func registerWorkerInCheckInDraft(
        _ draft: CheckInDraft,
        fullName: String,
        birthYear: Int?,
        cccd: String? = nil,
        notes: String = "",
        intendedEquipmentId: UUID? = nil,
        useCustomTime: Bool = false,
        customStartMinute: Int? = nil,
        customEndMinute: Int? = nil,
        keepAdding: Bool = false,
        now: Date = Date(),
        faultHook: ((CheckInRegistrationFaultPoint) throws -> Void)? = nil
    ) -> Result<CheckInWorkerRegistrationOutcome, Error> {
        do {
            var scopedDraft = draft
            if scopedDraft.siteId == nil {
                scopedDraft.siteId = resolvedDefaultSiteId
            }
            let outcome = try CheckInSubmissionCoordinator.registerWorkerInDraft(
                scopedDraft,
                fullName: fullName,
                birthYear: birthYear,
                cccd: cccd,
                notes: notes,
                intendedEquipmentId: intendedEquipmentId,
                useCustomTime: useCustomTime,
                customStartMinute: customStartMinute,
                customEndMinute: customEndMinute,
                keepAdding: keepAdding,
                currentSnapshot: db,
                persistence: persistenceCoordinator,
                draftStore: checkInDraftStore,
                now: now,
                source: .iosApp,
                faultHook: faultHook
            )
            db = outcome.committedSnapshot
            if scopedDraft.siteId == resolvedDefaultSiteId {
                activeCheckInDraft = outcome.updatedDraft
            }
            syncCoordinator?.refreshDerivedState()
            scheduleAutoSync()
            if let storageErr = outcome.draftStorageError {
                errorBanner = storageErr
            }
            return .success(outcome)
        } catch {
            return .failure(error)
        }
    }

    /// Crash-safe equipment creation or restoration inside `Vào ca` (both ordinary worker picker and
    /// nested `Thêm người` picker). ALWAYS retains `committedSnapshot` in `self.db` after DB commit.
    func registerOrRestoreEquipmentInCheckInDraft(
        _ draft: CheckInDraft,
        rawCode: String,
        targetWorkerId: UUID?,
        targetsNestedNewWorker: Bool,
        now: Date = Date(),
        faultHook: ((CheckInRegistrationFaultPoint) throws -> Void)? = nil
    ) -> Result<CheckInEquipmentRegistrationOutcome, Error> {
        do {
            var scopedDraft = draft
            if scopedDraft.siteId == nil {
                scopedDraft.siteId = resolvedDefaultSiteId
            }
            let outcome = try CheckInSubmissionCoordinator.registerOrRestoreEquipmentInDraft(
                scopedDraft,
                rawCode: rawCode,
                targetWorkerId: targetWorkerId,
                targetsNestedNewWorker: targetsNestedNewWorker,
                currentSnapshot: db,
                persistence: persistenceCoordinator,
                draftStore: checkInDraftStore,
                now: now,
                source: .iosApp,
                faultHook: faultHook
            )
            db = outcome.committedSnapshot
            if scopedDraft.siteId == resolvedDefaultSiteId {
                activeCheckInDraft = outcome.updatedDraft
            }
            syncCoordinator?.refreshDerivedState()
            scheduleAutoSync()
            if let storageErr = outcome.draftStorageError {
                errorBanner = storageErr
            }
            return .success(outcome)
        } catch {
            return .failure(error)
        }
    }

    @discardableResult
    func saveCheckInDraft(_ draft: CheckInDraft) -> Result<Void, Error> {
        do {
            try checkInDraftStore.save(draft)
            if draft.siteId == resolvedDefaultSiteId {
                activeCheckInDraft = draft
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    @discardableResult
    func clearCheckInDraft(forSiteId siteId: UUID?) -> Result<Void, Error> {
        do {
            try checkInDraftStore.clear(forSiteId: siteId)
            if siteId == resolvedDefaultSiteId {
                activeCheckInDraft = nil
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Durable Check-Out Draft Persistence (Independent of Check-In Drafts, Site-Scoped)

    func refreshActiveCheckOutDraft() {
        activeCheckOutDraft = CheckOutSubmissionCoordinator.reconcilePersistedDraft(
            siteId: resolvedDefaultSiteId,
            against: db,
            draftStore: checkOutDraftStore
        ).draft
    }

    func loadCheckOutDraft(forSiteId siteId: UUID?) -> CheckOutDraft? {
        let outcome = CheckOutSubmissionCoordinator.reconcilePersistedDraft(
            siteId: siteId,
            against: db,
            draftStore: checkOutDraftStore
        )
        if siteId == resolvedDefaultSiteId {
            activeCheckOutDraft = outcome.draft
        }
        return outcome.draft
    }

    @discardableResult
    func saveCheckOutDraft(_ draft: CheckOutDraft) -> Result<Void, Error> {
        do {
            try checkOutDraftStore.save(draft)
            if draft.siteId == resolvedDefaultSiteId {
                activeCheckOutDraft = draft
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    @discardableResult
    func clearCheckOutDraft(forSiteId siteId: UUID?) -> Result<Void, Error> {
        if let existing = checkOutDraftStore.load(forSiteId: siteId), existing.hasUnresolvedSubmissions {
            // Never discard unresolved checkout submissions; prune only ordinary unsent selections.
            if let preserved = existing.discardingOrdinaryWork() {
                return saveCheckOutDraft(preserved)
            }
        }
        do {
            try checkOutDraftStore.clear(forSiteId: siteId)
            if siteId == resolvedDefaultSiteId {
                activeCheckOutDraft = nil
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    /// Crash-safe session-specific checkout submission: persists planned operation IDs & frozen checkout times
    /// into `CheckOutDraftStore` BEFORE committing via `DurableSnapshotCoordinator`, ALWAYS advances `self.db`
    /// to `outcome.committedSnapshot` even if post-commit draft cleanup fails, and coordinates with the outbox.
    func submitCheckOutDraft(
        _ draft: CheckOutDraft,
        allowEquipmentTimeOverlap: Bool = true,
        now: Date = Date(),
        reconciledIntentSessionIds: Set<UUID> = [],
        faultHook: ((CheckOutSubmissionFaultPoint) throws -> Void)? = nil
    ) -> CheckOutDraftSubmissionOutcome {
        do {
            let outcome = try CheckOutSubmissionCoordinator.submitDraft(
                draft,
                allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                currentSnapshot: db,
                persistence: persistenceCoordinator,
                draftStore: checkOutDraftStore,
                now: now,
                source: .iosApp,
                reconciledIntentSessionIds: reconciledIntentSessionIds,
                faultHook: faultHook
            )
            db = outcome.committedSnapshot
            if draft.siteId == resolvedDefaultSiteId {
                activeCheckOutDraft = outcome.remainingDraft
            }
            syncCoordinator?.refreshDerivedState()
            if !outcome.succeededSessionIds.isEmpty {
                scheduleAutoSync()
                let completedCount = outcome.completedSessionIds.count
                let scheduledCount = outcome.scheduledSessionIds.count
                if completedCount > 0 && scheduledCount > 0 {
                    showToast("Đã ra ca ngay \(completedCount) · Đặt lịch tự ra ca \(scheduledCount)")
                } else if scheduledCount > 0 {
                    showToast("Đã đặt lịch tự ra ca cho \(scheduledCount) nhân công")
                } else {
                    showToast("Đã ra ca & trả máy cho \(completedCount) nhân công")
                }
            }
            if let storageErr = outcome.draftStorageError {
                errorBanner = storageErr
            } else if !outcome.failures.isEmpty {
                let summary = outcome.failures.prefix(2).map { "\($0.label): \($0.message)" }.joined(separator: " • ")
                errorBanner = "Không thể ra ca cho \(outcome.failures.count) phiên: \(summary)"
            }
            return outcome
        } catch {
            let msg = error.localizedDescription
            errorBanner = msg
            return CheckOutDraftSubmissionOutcome(
                committedSnapshot: db,
                succeededSessionIds: [],
                failures: draft.selectedSessionIds.map { sid in
                    let ctx = draft.sessionContextBySessionId[sid]
                    return CheckOutSessionFailure(
                        sessionId: sid,
                        workerId: ctx?.workerId,
                        label: ctx?.workerLabel ?? "Nhân công",
                        message: msg
                    )
                },
                remainingDraft: draft,
                didClearDraft: false,
                draftStorageError: msg
            )
        }
    }

    /// Validates, creates, reuses, or restores a canonical equipment code for the smart picker in one step.
    /// Rejects numeric-only codes under the v2.9.0 smart-registration rule while preserving leading zeros & separators.
    func createOrRestoreEquipmentForPicker(code: String, siteId: UUID?) -> Result<Equipment, Error> {
        switch EquipmentSuggestionEngine.validateNewCode(code) {
        case .failure(let err):
            return .failure(err)
        case .success(let canonical):
            return findOrCreateEquipmentResult(code: canonical, siteId: siteId)
        }
    }

    /// Returns the configured default Site (or active legacy default Site, else first active operational Site),
    /// without mutating the database. Never selects an archived or deleted Site as the active operational workspace.
    var resolvedDefaultSiteId: UUID? {
        if let configured = defaultSiteId,
           db.sites.contains(where: { $0.id == configured && !$0.isDeleted && $0.isActive }) {
            return configured
        }
        if let legacyId = AttendanceService.canonicalLegacyDefaultSiteId(in: db.sites),
           db.sites.contains(where: { $0.id == legacyId && !$0.isDeleted && $0.isActive }) {
            return legacyId
        }
        return VietnameseSearch.searchSites(query: "", in: db.sites).first?.id
    }

    var activeOperationalSites: [WorkSite] {
        VietnameseSearch.searchSites(query: "", in: db.sites)
    }

    var archivedSites: [WorkSite] {
        db.sites
            .filter { $0.isArchived }
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    /// Safely reconciles the device-local selected Site when the previously selected Site
    /// was archived or deleted locally or on another device, without modifying any database records.
    func ensureValidSelectedSiteSelection(notifyIfChanged: Bool = false) {
        if let current = defaultSiteId,
           db.sites.contains(where: { $0.id == current && !$0.isDeleted && $0.isActive }) {
            return
        }
        let hadPrevious = (defaultSiteId != nil)
        let fallbackId = Self.resolveInitialDefaultSiteId(in: db)
        setDefaultSite(id: fallbackId)
        if notifyIfChanged && hadPrevious, let fallbackId, let fallbackName = site(by: fallbackId)?.name {
            showToast("Site trước đó không còn hoạt động · Đã chuyển sang \(fallbackName)")
        }
    }

    /// Resolves the default Site ID for new check-ins/sessions, creating "Trịnh Xá" once ONLY if no operational Site exists.
    @discardableResult
    func ensureDefaultSiteId() -> UUID {
        if let existing = resolvedDefaultSiteId {
            if defaultSiteId != existing {
                setDefaultSite(id: existing)
            }
            return existing
        }
        do {
            let site = try commitTransaction { candidate in
                AttendanceService.ensureDefaultSite(in: &candidate, preferredName: "Trịnh Xá")
            }
            setDefaultSite(id: site.id)
            scheduleAutoSync()
            return site.id
        } catch {
            errorBanner = error.localizedDescription
            return UUID()
        }
    }

    private static func resolveInitialDefaultSiteId(in snapshot: DatabaseSnapshot) -> UUID? {
        if let raw = UserDefaults.standard.string(forKey: defaultSiteUserDefaultsKey),
           let savedId = UUID(uuidString: raw),
           snapshot.sites.contains(where: { $0.id == savedId && !$0.isDeleted && $0.isActive }) {
            return savedId
        }
        if let legacyId = AttendanceService.canonicalLegacyDefaultSiteId(in: snapshot.sites),
           snapshot.sites.contains(where: { $0.id == legacyId && !$0.isDeleted && $0.isActive }) {
            return legacyId
        }
        return VietnameseSearch.searchSites(query: "", in: snapshot.sites).first?.id
    }

    func updateWorker(id: UUID, fullName: String, birthYear: Int?, cccd: String? = nil, updateCCCD: Bool = false, notes: String, isActive: Bool) -> Bool {
        do {
            _ = try commitTransaction { candidate in
                try AttendanceService.updateWorker(in: &candidate, workerId: id, fullName: fullName, birthYear: birthYear, cccd: cccd, updateCCCD: updateCCCD, notes: notes, isActive: isActive)
            }
            scheduleAutoSync()
            showToast("Đã cập nhật nhân công")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func softDeleteWorker(id: UUID) -> Bool {
        do {
            let deleted = try commitTransaction { candidate in
                try AttendanceService.softDeleteWorker(in: &candidate, workerId: id)
            }
            scheduleAutoSync()
            showToast("Đã xóa nhân công \(deleted.fullName) (giữ nguyên lịch sử)")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func restoreWorker(id: UUID) -> Bool {
        do {
            let restored = try commitTransaction { candidate in
                try AttendanceService.restoreWorker(in: &candidate, workerId: id)
            }
            scheduleAutoSync()
            showToast("Đã khôi phục nhân công \(restored.fullName)")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func findOrCreateEquipment(code: String, siteId: UUID? = nil) -> Equipment? {
        switch findOrCreateEquipmentResult(code: code, siteId: siteId) {
        case .success(let eq):
            return eq
        case .failure(let error):
            errorBanner = error.localizedDescription
            return nil
        }
    }

    func findOrCreateEquipmentResult(code: String, siteId: UUID? = nil) -> Result<Equipment, Error> {
        do {
            let effectiveSiteId = siteId ?? resolvedDefaultSiteId
            let eq = try commitTransaction { candidate in
                try AttendanceService.findOrCreateEquipment(in: &candidate, code: code, siteId: effectiveSiteId)
            }
            scheduleAutoSync()
            return .success(eq)
        } catch {
            return .failure(error)
        }
    }

    func softDeleteEquipment(id: UUID) -> Bool {
        do {
            let deleted = try commitTransaction { candidate in
                try AttendanceService.softDeleteEquipment(in: &candidate, equipmentId: id)
            }
            scheduleAutoSync()
            showToast("Đã xóa mã máy \(deleted.code) (giữ nguyên lịch sử)")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func restoreEquipment(id: UUID) -> Bool {
        do {
            let restored = try commitTransaction { candidate in
                try AttendanceService.restoreEquipment(in: &candidate, equipmentId: id)
            }
            scheduleAutoSync()
            showToast("Đã khôi phục mã máy \(restored.code)")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func transitionStaleSessionToIncomplete(sessionId: UUID) -> Bool {
        do {
            _ = try commitTransaction { candidate in
                try AttendanceService.transitionStaleSessionToIncomplete(in: &candidate, sessionId: sessionId)
            }
            scheduleAutoSync()
            showToast("Đã chuyển sang Chưa chốt giờ")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func findOrCreateSite(name: String) -> WorkSite? {
        do {
            let site = try commitTransaction { candidate in
                try AttendanceService.findOrCreateSite(in: &candidate, name: name)
            }
            scheduleAutoSync()
            return site
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    var activeSiteShiftConfig: SiteShiftConfig {
        AttendanceService.siteShiftConfig(in: db, siteId: resolvedDefaultSiteId)
    }

    @discardableResult
    func updateSiteShiftConfig(_ config: SiteShiftConfig) -> Bool {
        guard let siteId = resolvedDefaultSiteId else {
            errorBanner = "Chưa có Site đang hoạt động để lưu giờ ca."
            return false
        }
        do {
            let updated = try commitTransaction { candidate in
                try AttendanceService.updateSiteShiftConfig(in: &candidate, siteId: siteId, config: config)
            }
            scheduleAutoSync()
            showToast("Đã lưu giờ làm việc theo ca (\(updated.name))")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func siteUsageStats(for siteId: UUID) -> SiteUsageStats {
        AttendanceService.siteUsageStats(for: siteId, in: db)
    }

    @discardableResult
    func renameSite(id: UUID, newName: String) -> Bool {
        do {
            let updated = try commitTransaction { candidate in
                try AttendanceService.renameSite(in: &candidate, siteId: id, newName: newName)
            }
            scheduleAutoSync()
            showToast("Đã đổi tên Site thành \(updated.name)")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func archiveSite(id: UUID) -> Bool {
        do {
            let archived = try commitTransaction { candidate in
                try AttendanceService.archiveSite(in: &candidate, siteId: id)
            }
            ensureValidSelectedSiteSelection()
            scheduleAutoSync()
            showToast("Đã lưu trữ Site \(archived.name) (giữ nguyên toàn bộ lịch sử)")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func restoreSite(id: UUID) -> Bool {
        do {
            let restored = try commitTransaction { candidate in
                try AttendanceService.restoreSite(in: &candidate, siteId: id)
            }
            scheduleAutoSync()
            showToast("Đã khôi phục Site \(restored.name)")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func deleteEmptySite(id: UUID) -> Bool {
        do {
            let deleted = try commitTransaction { candidate in
                try AttendanceService.deleteEmptySite(in: &candidate, siteId: id)
            }
            ensureValidSelectedSiteSelection()
            scheduleAutoSync()
            showToast("Đã xóa Site trống \(deleted.name)")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func shiftWindow(for shift: WorkShift, on date: WorkDate) -> ShiftWindow {
        ShiftEngine.window(for: shift, on: date, schedules: db.shiftSchedules)
    }

    @discardableResult
    func setEveningShiftSchedule(for date: WorkDate, startMinute: Int, endMinute: Int? = nil) -> Bool {
        do {
            let cfg = try commitTransaction { candidate in
                try AttendanceService.setEveningShiftSchedule(
                    in: &candidate,
                    workDate: date,
                    startMinute: startMinute,
                    endMinute: endMinute
                )
            }
            scheduleAutoSync()
            showToast("Đã đặt Ca tối \(cfg.formattedRangeClock)")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func startSessionResult(
        workerId: UUID,
        equipmentId: UUID?,
        siteId: UUID? = nil,
        shift: WorkShift? = nil,
        notes: String = "",
        startTime: Date? = nil,
        allowEquipmentTimeOverlap: Bool = true,
        allowFutureStartToday: Bool = false
    ) -> Result<AttendanceSession, Error> {
        do {
            let session = try commitTransaction { candidate in
                try AttendanceService.startRealTimeSession(
                    in: &candidate,
                    workerId: workerId,
                    equipmentId: equipmentId,
                    siteId: siteId,
                    shift: shift,
                    notes: notes,
                    startTime: startTime,
                    allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                    allowFutureStartToday: allowFutureStartToday
                )
            }
            scheduleAutoSync()
            let eqCode = equipment(by: equipmentId)?.code ?? ""
            showToast(eqCode.isEmpty ? "Đã chấm công vào" : "Đã vào · máy \(eqCode)")
            return .success(session)
        } catch {
            return .failure(error)
        }
    }

    func transferActiveEquipmentResult(
        equipmentId: UUID,
        toWorkerId: UUID,
        siteId: UUID? = nil,
        shift: WorkShift? = nil,
        scheduledEndMinute: Int? = nil,
        notes: String = "",
        startTime: Date? = nil,
        allowEquipmentTimeOverlap: Bool = true,
        allowFutureStartToday: Bool = false
    ) -> Result<AttendanceSession, Error> {
        do {
            let session = try commitTransaction { candidate in
                try AttendanceService.transferActiveEquipment(
                    in: &candidate,
                    equipmentId: equipmentId,
                    toWorkerId: toWorkerId,
                    siteId: siteId,
                    shift: shift,
                    scheduledEndMinute: scheduledEndMinute,
                    notes: notes,
                    startTime: startTime,
                    allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                    allowFutureStartToday: allowFutureStartToday
                )
            }
            scheduleAutoSync()
            let eqCode = equipment(by: equipmentId)?.code ?? ""
            showToast("Đã chuyển máy \(eqCode) & vào ca")
            return .success(session)
        } catch {
            return .failure(error)
        }
    }

    func startSession(
        workerId: UUID,
        equipmentId: UUID?,
        siteId: UUID? = nil,
        shift: WorkShift? = nil,
        notes: String = "",
        startTime: Date? = nil,
        allowEquipmentTimeOverlap: Bool = true
    ) -> Bool {
        switch startSessionResult(
            workerId: workerId,
            equipmentId: equipmentId,
            siteId: siteId,
            shift: shift,
            notes: notes,
            startTime: startTime,
            allowEquipmentTimeOverlap: allowEquipmentTimeOverlap
        ) {
        case .success:
            return true
        case .failure(let error):
            errorBanner = error.localizedDescription
            return false
        }
    }

    /// Ends an active work session and ALWAYS returns its assigned equipment immediately.
    /// Returns typed `Result` so checkout sheets can surface explicit confirmation for genuinely new
    /// unapproved equipment-time conflicts while preserving previously approved check-in exceptions.
    /// Completes an active session immediately when `targetEndMinute <= now` (or historical date),
    /// or saves a durable Scheduled Checkout (`scheduledEndMinute = targetEndMinute`, keeping session `.active`
    /// and equipment occupied until due) when `targetEndMinute > now` on today.
    func checkoutOrScheduleSessionResult(
        sessionId: UUID,
        targetEndMinute: Int,
        allowEquipmentTimeOverlap: Bool = true
    ) -> Result<AttendanceService.CheckoutActionOutcome, Error> {
        let eqCode = db.sessions.first(where: { $0.id == sessionId }).flatMap { equipment(by: $0.equipmentId)?.code }
        do {
            let outcome = try commitTransaction { candidate in
                try AttendanceService.checkoutOrScheduleSession(
                    in: &candidate,
                    sessionId: sessionId,
                    targetEndMinute: targetEndMinute,
                    allowEquipmentTimeOverlap: allowEquipmentTimeOverlap
                )
            }
            scheduleAutoSync()
            switch outcome {
            case .completedImmediately:
                showToast(eqCode.map { "Đã ra ca & trả máy \($0)" } ?? "Đã kết thúc phiên làm việc")
            case .scheduled(let session):
                if let schedMin = session.scheduledEndMinute {
                    showToast("Đã đặt lịch tự ra ca lúc \(MinuteFormatter.formatWallClockVietnamese(schedMin))")
                } else {
                    showToast("Đã đặt lịch tự ra ca")
                }
            }
            return .success(outcome)
        } catch {
            return .failure(error)
        }
    }

    /// Cancels an active session's pending scheduled checkout while keeping the worker active and equipment occupied.
    func cancelScheduledCheckoutResult(sessionId: UUID) -> Result<AttendanceSession, Error> {
        do {
            let updated = try commitTransaction { candidate in
                try AttendanceService.cancelScheduledCheckout(in: &candidate, sessionId: sessionId)
            }
            scheduleAutoSync()
            showToast("Đã hủy lịch tự ra ca")
            return .success(updated)
        } catch {
            return .failure(error)
        }
    }

    func endSessionResult(
        sessionId: UUID,
        endTime: Date? = nil,
        allowEquipmentTimeOverlap: Bool = true
    ) -> Result<[AttendanceSession], Error> {
        let eqCode = db.sessions.first(where: { $0.id == sessionId }).flatMap { equipment(by: $0.equipmentId)?.code }
        do {
            let ended = try commitTransaction { candidate in
                try AttendanceService.endRealTimeSession(
                    in: &candidate,
                    sessionId: sessionId,
                    endTime: endTime,
                    allowEquipmentTimeOverlap: allowEquipmentTimeOverlap
                )
            }
            scheduleAutoSync()
            showToast(eqCode.map { "Đã ra ca & trả máy \($0)" } ?? "Đã kết thúc phiên làm việc")
            return .success(ended)
        } catch {
            return .failure(error)
        }
    }

    func endSession(sessionId: UUID, endTime: Date? = nil, allowEquipmentTimeOverlap: Bool = true) -> Bool {
        switch endSessionResult(sessionId: sessionId, endTime: endTime, allowEquipmentTimeOverlap: allowEquipmentTimeOverlap) {
        case .success:
            return true
        case .failure(let error):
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
        startTimeByWorker: [UUID: Date] = [:],
        allowEquipmentTimeOverlap: Bool = true
    ) -> BulkOperationResult {
        let res = commitBulkTransaction(workerIds: workerIds) { candidate in
            AttendanceService.bulkCheckIn(
                in: &candidate,
                workerIds: workerIds,
                equipmentByWorker: equipmentByWorker,
                siteId: siteId,
                shift: shift,
                startTime: startTime,
                startTimeByWorker: startTimeByWorker,
                allowEquipmentTimeOverlap: allowEquipmentTimeOverlap
            )
        }
        if !res.succeededWorkerIds.isEmpty {
            scheduleAutoSync()
            let shiftLabel = shift.map { " \($0.displayNameVietnamese)" } ?? ""
            showToast("Đã vào\(shiftLabel) cho \(res.succeededWorkerIds.count) nhân công")
        }
        if !res.failures.isEmpty {
            let summary = res.failures.prefix(2).map(\.message).joined(separator: " • ")
            errorBanner = "Không thể vào ca cho \(res.failures.count) người: \(summary)"
        }
        return res
    }

    func bulkRecordAttendance(
        workerIds: [UUID],
        workDate: WorkDate,
        equipmentByWorker: [UUID: UUID],
        siteId: UUID? = nil,
        shift: WorkShift? = nil,
        startMinute: Int,
        useCurrentTimeForStart: Bool = false,
        endMinute: Int? = nil,
        startMinuteByWorker: [UUID: Int] = [:],
        endMinuteByWorker: [UUID: Int?] = [:],
        allowEquipmentTimeOverlap: Bool = true,
        allowFutureStartToday: Bool = false
    ) -> BulkOperationResult {
        let res = commitBulkTransaction(workerIds: workerIds) { candidate in
            AttendanceService.bulkRecordAttendance(
                in: &candidate,
                workerIds: workerIds,
                workDate: workDate,
                equipmentByWorker: equipmentByWorker,
                siteId: siteId,
                shift: shift,
                startMinute: startMinute,
                useCurrentTimeForStart: useCurrentTimeForStart,
                endMinute: endMinute,
                startMinuteByWorker: startMinuteByWorker,
                endMinuteByWorker: endMinuteByWorker,
                allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                allowFutureStartToday: allowFutureStartToday
            )
        }
        if !res.succeededWorkerIds.isEmpty {
            scheduleAutoSync()
            let verb = endMinute == nil ? "chấm công vào" : "lưu chấm công"
            showToast("Đã \(verb) cho \(res.succeededWorkerIds.count) nhân công")
        }
        if !res.failures.isEmpty {
            let summary = res.failures.prefix(2).map(\.message).joined(separator: " • ")
            errorBanner = "Không thể lưu cho \(res.failures.count) người: \(summary)"
        }
        return res
    }

    func bulkCheckOut(
        workerIds: [UUID],
        operationalDate: WorkDate? = nil,
        shift: WorkShift? = nil,
        endTime: Date? = nil,
        endTimeByWorker: [UUID: Date] = [:],
        allowEquipmentTimeOverlap: Bool = true
    ) -> BulkOperationResult {
        let res = commitBulkTransaction(workerIds: workerIds) { candidate in
            AttendanceService.bulkCheckOut(
                in: &candidate,
                workerIds: workerIds,
                operationalDate: operationalDate,
                shift: shift,
                endTime: endTime,
                endTimeByWorker: endTimeByWorker,
                allowEquipmentTimeOverlap: allowEquipmentTimeOverlap
            )
        }
        if !res.succeededWorkerIds.isEmpty {
            scheduleAutoSync()
            showToast("Đã ra ca & trả máy cho \(res.succeededWorkerIds.count) nhân công")
        }
        if !res.failures.isEmpty {
            errorBanner = "Không thể ra ca cho \(res.failures.count) người: \(res.failures.first?.message ?? "")"
        }
        return res
    }

    func saveDaySessionsFromTextResult(
        workerId: UUID,
        workDate: WorkDate,
        text: String,
        equipmentId: UUID?,
        siteId: UUID?,
        allowIncomplete: Bool = false,
        allowEquipmentTimeOverlap: Bool = true,
        allowFutureStartToday: Bool = false,
        expectedBaselineRevisions: [UUID: Int]? = nil
    ) -> Result<[AttendanceSession], Error> {
        do {
            let saved = try commitTransaction { candidate in
                try AttendanceService.saveDaySessionsFromText(
                    in: &candidate,
                    workerId: workerId,
                    workDate: workDate,
                    text: text,
                    equipmentId: equipmentId,
                    siteId: siteId,
                    allowIncomplete: allowIncomplete,
                    allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                    allowFutureStartToday: allowFutureStartToday,
                    enforceFixedShiftForNewSessions: true,
                    expectedBaselineRevisions: expectedBaselineRevisions
                )
            }
            scheduleAutoSync()
            showToast("Đã lưu chấm công")
            return .success(saved)
        } catch {
            return .failure(error)
        }
    }

    func saveDaySessionsFromText(
        workerId: UUID,
        workDate: WorkDate,
        text: String,
        equipmentId: UUID?,
        siteId: UUID?,
        allowIncomplete: Bool = false,
        allowEquipmentTimeOverlap: Bool = true,
        expectedBaselineRevisions: [UUID: Int]? = nil
    ) -> Bool {
        switch saveDaySessionsFromTextResult(
            workerId: workerId,
            workDate: workDate,
            text: text,
            equipmentId: equipmentId,
            siteId: siteId,
            allowIncomplete: allowIncomplete,
            allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
            expectedBaselineRevisions: expectedBaselineRevisions
        ) {
        case .success:
            return true
        case .failure(let error):
            errorBanner = error.localizedDescription
            return false
        }
    }

    func upsertStructuredSessionResult(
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
        requireEquipmentForNewActive: Bool = true,
        allowEquipmentTimeOverlap: Bool = true,
        allowFutureStartToday: Bool = false
    ) -> Result<[AttendanceSession], Error> {
        do {
            let saved = try commitTransaction { candidate in
                try AttendanceService.upsertStructuredSession(
                    in: &candidate,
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
                    requireEquipmentForNewActive: requireEquipmentForNewActive,
                    allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                    allowFutureStartToday: allowFutureStartToday,
                    enforceFixedShiftForNewSessions: sessionId == nil
                )
            }
            scheduleAutoSync()
            if let scheduledMin = saved.first(where: { $0.hasScheduledCheckout })?.scheduledEndMinute {
                showToast("Đã đặt lịch tự ra ca lúc \(MinuteFormatter.formatWallClockVietnamese(scheduledMin))")
            } else {
                showToast("Đã lưu phiên làm việc")
            }
            return .success(saved)
        } catch {
            return .failure(error)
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
        requireEquipmentForNewActive: Bool = true,
        allowEquipmentTimeOverlap: Bool = true
    ) -> Bool {
        switch upsertStructuredSessionResult(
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
            requireEquipmentForNewActive: requireEquipmentForNewActive,
            allowEquipmentTimeOverlap: allowEquipmentTimeOverlap
        ) {
        case .success:
            return true
        case .failure(let error):
            errorBanner = error.localizedDescription
            return false
        }
    }

    func applyWorkerDayDraftResult(
        workerId: UUID,
        workDate: WorkDate,
        draftSessions: [AttendanceSession],
        baselineRevisions: [UUID: Int],
        allowEquipmentTimeOverlap: Bool = true
    ) -> Result<[AttendanceSession], Error> {
        do {
            let saved = try AttendanceService.commitWorkerDayDraft(
                in: &db,
                workerId: workerId,
                workDate: workDate,
                draftSessions: draftSessions,
                baselineRevisions: baselineRevisions,
                allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                persistSnapshot: { candidate in
                    try self.persistenceCoordinator.persist(candidate)
                }
            )
            syncCoordinator?.refreshDerivedState()
            scheduleAutoSync()
            showToast("Đã lưu chấm công")
            return .success(saved)
        } catch {
            return .failure(error)
        }
    }

    func deleteSessionResult(_ sessionId: UUID) -> Result<Void, Error> {
        do {
            try commitTransaction { candidate in
                try AttendanceService.deleteSession(in: &candidate, sessionId: sessionId)
            }
            scheduleAutoSync()
            showToast("Đã xóa phiên")
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    func deleteSession(_ sessionId: UUID) {
        if case .failure(let error) = deleteSessionResult(sessionId) {
            errorBanner = error.localizedDescription
        }
    }

    func recordPayment(
        workerId: UUID,
        weekStart: WorkDate,
        amountVND: Int,
        note: String,
        allowOverpayment: Bool = false,
        expectedOutstandingVND: Int? = nil
    ) -> Bool {
        do {
            let siteId = resolvedDefaultSiteId
            _ = try commitTransaction { candidate in
                try AttendanceService.recordPayment(
                    in: &candidate,
                    workerId: workerId,
                    weekStart: weekStart,
                    amountVND: amountVND,
                    note: note,
                    allowOverpayment: allowOverpayment,
                    siteId: siteId,
                    expectedOutstandingVND: expectedOutstandingVND
                )
            }
            scheduleAutoSync()
            showToast("Đã ghi nhận thanh toán \(CurrencyFormatter.formatVND(amountVND))")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    func bulkPayOutstanding(
        workerIds: [UUID],
        weekStart: WorkDate,
        skipIncomplete: Bool,
        expectedAmountsByWorker: [UUID: Int]? = nil
    ) -> BulkOperationResult {
        let siteId = resolvedDefaultSiteId
        let res = commitBulkTransaction(workerIds: workerIds) { candidate in
            AttendanceService.bulkPayOutstanding(
                in: &candidate,
                workerIds: workerIds,
                weekStart: weekStart,
                skipWorkersWithIncompleteAttendance: skipIncomplete,
                siteId: siteId,
                expectedAmountsByWorker: expectedAmountsByWorker
            )
        }
        if !res.succeededWorkerIds.isEmpty {
            scheduleAutoSync()
            showToast("Đã trả lương cho \(res.succeededWorkerIds.count) nhân công")
        }
        if !res.failures.isEmpty {
            errorBanner = "Đã bỏ qua \(res.failures.count) người: \(res.failures.first?.message ?? "")"
        }
        return res
    }

    func voidPayment(_ paymentId: UUID, reason: String) {
        do {
            try commitTransaction { candidate in
                try AttendanceService.voidPayment(in: &candidate, paymentId: paymentId, reason: reason)
            }
            scheduleAutoSync()
            showToast("Đã hủy bản ghi thanh toán")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    func addPayrollRule(effectiveFrom: WorkDate, thresholdMinutes: Int, rateBelow: Int, rateAtOrAbove: Int) -> Bool {
        do {
            _ = try commitTransaction { candidate in
                try AttendanceService.addPayrollRule(
                    in: &candidate,
                    effectiveFrom: effectiveFrom,
                    thresholdMinutes: thresholdMinutes,
                    rateBelowThresholdVND: rateBelow,
                    rateAtOrAboveThresholdVND: rateAtOrAbove
                )
            }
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
            try persistenceCoordinator.persist(pkg.snapshot)
            db = pkg.snapshot
            syncCoordinator?.refreshDerivedState()
            ensureValidSelectedSiteSelection()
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
            let report = try commitTransaction { candidate in
                try WeeklyXLSXImporter.importWeeklyWorkbook(data: data, into: &candidate)
            }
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
    private static func makeV2113EmptyThirtyWorkersSnapshot() -> DatabaseSnapshot {
        var db = DatabaseSnapshot()
        let now = Date()
        let site = AttendanceService.ensureDefaultSite(in: &db, now: now)
        let givenNames = [
            "An", "Bình", "Cúc", "Dũng", "Em", "Giang", "Hằng", "Hải", "Hiến", "Hoa",
            "Hùng", "Khang", "Lan", "Linh", "Long", "Mai", "Minh", "Nga", "Ngọc", "Oanh",
            "Phúc", "Quân", "Sơn", "Thảo", "Thành", "Thúy", "Trang", "Tuấn", "Vân", "Yến"
        ]
        let familyNames = ["Nguyễn", "Trần", "Lê", "Phạm", "Hoàng", "Dương"]
        let middleNames = ["Văn", "Thị"]
        for i in 0..<30 {
            let full = "\(familyNames[i % familyNames.count]) \(middleNames[i % 2]) \(givenNames[i])"
            _ = try? AttendanceService.createWorker(
                in: &db,
                fullName: full,
                birthYear: 1975 + (i % 25),
                siteId: site.id,
                now: now
            )
            let code = String(format: "IL%02d", i + 1)
            _ = try? AttendanceService.findOrCreateEquipment(in: &db, code: code, siteId: site.id, now: now)
        }
        db.pendingMutations = []
        return db
    }

    private static func makeSyntheticDemoSnapshot() -> DatabaseSnapshot {
        var demo = DatabaseSnapshot()
        let today = WorkDate.today()
        let yesterday = today.addingDays(-1)
        let nowReal = Date()
        let demoNow = today.toStartOfDayDate().addingTimeInterval(23 * 3600 + 30 * 60)
        let monday = today.weekStartMonday()
        let siteTrinhXa = AttendanceService.ensureDefaultSite(in: &demo, preferredName: "Trịnh Xá", now: demoNow).id
        let siteB = (try? AttendanceService.findOrCreateSite(in: &demo, name: "Khu B", now: demoNow))?.id

        var eqIds: [UUID] = []
        for idx in 1...25 {
            let code = String(format: "IL%02d", idx)
            if let eq = try? AttendanceService.findOrCreateEquipment(in: &demo, code: code, now: demoNow) {
                eqIds.append(eq.id)
            }
        }

        if ProcessInfo.processInfo.arguments.contains("--demo-overnight-evening") {
            _ = try? AttendanceService.setEveningShiftSchedule(in: &demo, workDate: today, startMinute: 20 * 60 + 30, now: demoNow)
        }

        let syntheticPeople: [(String, Int)] = [
            ("Nguyễn Văn An", 1978), ("Trần Thị Bình", 1984), ("Lê Văn Cường", 1990),
            ("Phạm Thị Dung", 1975), ("Hoàng Văn Em", 1988), ("Vũ Thị Hoa", 1981),
            ("Đặng Văn Hùng", 1972), ("Bùi Thị Lan", 1986), ("Đỗ Văn Long", 1993),
            ("Ngô Thị Mai", 1979), ("Dương Văn Nam", 1985), ("Lý Thị Nga", 1977),
            ("Phan Văn Phong", 1991), ("Trịnh Thị Quỳnh", 1983), ("Đinh Văn Sơn", 1976),
            ("Tạ Thị Tâm", 1989), ("Võ Văn Thắng", 1980), ("Mai Thị Thủy", 1974),
            ("Hồ Văn Tiến", 1992), ("Chu Thị Trang", 1987), ("Đoàn Văn Tuấn", 1982),
            ("Cao Thị Vân", 1973), ("Lương Văn Vinh", 1994), ("Trương Thị Xuân", 1986),
            ("Tô Văn Yên", 1971)
        ]

        var workers: [Worker] = []
        for (name, year) in syntheticPeople {
            if let w = try? AttendanceService.createWorker(in: &demo, fullName: name, birthYear: year, siteId: siteTrinhXa, now: demoNow).worker {
                workers.append(w)
            }
        }

        if workers.count >= 20 && eqIds.count >= 25 {
            let nowMin = MinuteFormatter.minuteOfDay(from: nowReal)
            let isTransitionDemo = ProcessInfo.processInfo.arguments.contains("--demo-transition-recording")
            let activeShift: WorkShift = isTransitionDemo ? .morning : ShiftEngine.suggestedShift(at: nowReal, schedules: demo.shiftSchedules)

            // Match physical-device scenario: 19 participating workers on Today Morning (18 active, 1 completed)
            // with the SAME worker identities having completed historical multi-shift attendance + DIFFERENT equipment on Yesterday!
            let activeCount = isTransitionDemo ? 18 : 4
            let safeMorningStartMin = min(7 * 60 + 30, max(0, nowMin - 65))
            let baseActiveStart = today.toStartOfDayDate().addingTimeInterval(TimeInterval(safeMorningStartMin * 60))

            for i in 0..<activeCount {
                let jitterMinutes = (i % 4) * 5
                let proposedStart = baseActiveStart.addingTimeInterval(TimeInterval(jitterMinutes * 60))
                let safeStart = min(proposedStart, nowReal.addingTimeInterval(-10 * 60))
                _ = try? AttendanceService.startRealTimeSession(
                    in: &demo,
                    workerId: workers[i].id,
                    equipmentId: eqIds[i],
                    siteId: siteTrinhXa,
                    shift: activeShift,
                    startTime: safeStart,
                    now: nowReal
                )
            }

            let maxSafeEnd = max(60, nowMin - 5)
            if isTransitionDemo {
                // 1 completed worker today in Morning shift -> total 19 participating (18 active, 1 completed)
                let compStart = max(0, min(7 * 60 + 30, maxSafeEnd - 90))
                let compEnd = max(compStart + 45, min(11 * 60 + 30, maxSafeEnd))
                _ = try? AttendanceService.upsertStructuredSession(
                    in: &demo,
                    workerId: workers[18].id,
                    workDate: today,
                    startMinute: compStart,
                    endMinute: compEnd,
                    shift: .morning,
                    updateShift: true,
                    equipmentId: eqIds[18],
                    siteId: siteTrinhXa,
                    now: nowReal
                )
            } else if maxSafeEnd >= 10 * 60 + 8 {
                _ = try? AttendanceService.upsertStructuredSession(in: &demo, workerId: workers[4].id, workDate: today, startMinute: 7 * 60, endMinute: 10 * 60 + 8, shift: .morning, updateShift: true, equipmentId: eqIds[4], siteId: siteTrinhXa, now: nowReal)
                if maxSafeEnd >= 11 * 60 + 30 {
                    _ = try? AttendanceService.upsertStructuredSession(in: &demo, workerId: workers[5].id, workDate: today, startMinute: 7 * 60, endMinute: 11 * 60 + 30, shift: .morning, updateShift: true, equipmentId: eqIds[5], siteId: siteTrinhXa, now: nowReal)
                    _ = try? AttendanceService.upsertStructuredSession(in: &demo, workerId: workers[6].id, workDate: today, startMinute: 7 * 60 + 45, endMinute: 10 * 60, shift: .morning, updateShift: true, equipmentId: eqIds[6], siteId: siteB, now: nowReal)
                    _ = try? AttendanceService.upsertStructuredSession(in: &demo, workerId: workers[7].id, workDate: today, startMinute: 8 * 60 + 3, endMinute: 10 * 60 + 17, shift: .morning, updateShift: true, equipmentId: eqIds[7], siteId: siteTrinhXa, now: nowReal)
                }
            } else {
                _ = try? AttendanceService.upsertStructuredSession(in: &demo, workerId: workers[4].id, workDate: today, startMinute: max(0, maxSafeEnd - 90), endMinute: maxSafeEnd, shift: activeShift, updateShift: true, equipmentId: eqIds[4], siteId: siteTrinhXa, now: nowReal)
            }

            // Yesterday: 18 completed overlapping workers (workers[0..<18]) with DIFFERENT equipment codes, Sites, and Morning+Afternoon intervals!
            for i in 0..<18 {
                let yMorningEq = eqIds[(i + 7) % 25]
                let yAfternoonEq = eqIds[(i + 13) % 25]
                let ySite = (i % 3 == 2) ? siteB : siteTrinhXa
                if i == 7 {
                    // Exact non-5-minute historical session (08:03-10:17)
                    _ = try? AttendanceService.upsertStructuredSession(in: &demo, workerId: workers[i].id, workDate: yesterday, startMinute: 8 * 60 + 3, endMinute: 10 * 60 + 17, shift: .morning, updateShift: true, equipmentId: yMorningEq, siteId: ySite, now: demoNow)
                    _ = try? AttendanceService.upsertStructuredSession(in: &demo, workerId: workers[i].id, workDate: yesterday, startMinute: 13 * 60, endMinute: 17 * 60, shift: .afternoon, updateShift: true, equipmentId: yAfternoonEq, siteId: ySite, now: demoNow)
                } else if i % 4 == 0 {
                    // Afternoon-only completed shift (like Chu Thi Binh 13:00-17:00)
                    _ = try? AttendanceService.upsertStructuredSession(in: &demo, workerId: workers[i].id, workDate: yesterday, startMinute: 13 * 60, endMinute: 17 * 60, shift: .afternoon, updateShift: true, equipmentId: yAfternoonEq, siteId: ySite, now: demoNow)
                } else {
                    // Full Morning + Afternoon completed shifts (e.g. 07:30-11:30 & 13:00-17:40)
                    let mStart = 7 * 60 + 30 + (i % 2) * 15
                    let aEnd = 17 * 60 + (i % 3) * 20
                    _ = try? AttendanceService.upsertStructuredSession(in: &demo, workerId: workers[i].id, workDate: yesterday, startMinute: mStart, endMinute: 11 * 60 + 30, shift: .morning, updateShift: true, equipmentId: yMorningEq, siteId: ySite, now: demoNow)
                    _ = try? AttendanceService.upsertStructuredSession(in: &demo, workerId: workers[i].id, workDate: yesterday, startMinute: 13 * 60, endMinute: aEnd, shift: .afternoon, updateShift: true, equipmentId: yAfternoonEq, siteId: ySite, now: demoNow)
                }
            }

            if !isTransitionDemo {
                // Unresolved historical record on yesterday (Chưa chốt giờ) for worker 19
                _ = try? AttendanceService.saveDaySessionsFromText(in: &demo, workerId: workers[19].id, workDate: yesterday, text: "13h-?", equipmentId: eqIds[24], siteId: siteTrinhXa, allowIncomplete: true, treatStartOnlyAsActive: false, now: demoNow)
            }

            if monday <= yesterday {
                _ = try? AttendanceService.recordPayment(in: &demo, workerId: workers[0].id, weekStart: monday, amountVND: 200_000, note: "Tạm ứng", now: demoNow)
            }
        }
        demo.pendingMutations.removeAll()
        return demo
    }

    /// 200 workers, 200 equipment records, ~3,400 sessions across 14 days, with all 200 workers active/completed/incomplete today.
    private static func makePerfScale200Snapshot() -> DatabaseSnapshot {
        var demo = DatabaseSnapshot()
        let today = WorkDate.today()
        let nowReal = Date()
        let nowMin = MinuteFormatter.minuteOfDay(from: nowReal)
        let siteId = AttendanceService.ensureDefaultSite(in: &demo, preferredName: "Trịnh Xá", now: nowReal).id

        let lastNames = ["Nguyễn", "Trần", "Lê", "Phạm", "Hoàng", "Vũ", "Đặng", "Bùi", "Đỗ", "Ngô"]
        let midNames = ["Văn", "Thị", "Hữu", "Minh", "Quốc"]
        let firstNames = ["An", "Bình", "Cường", "Dung", "Em", "Hoa", "Hùng", "Lan", "Long", "Mai",
                          "Nam", "Nga", "Phong", "Quỳnh", "Sơn", "Tâm", "Thắng", "Thủy", "Tiến", "Trang"]

        var equipment: [Equipment] = []
        equipment.reserveCapacity(200)
        for i in 1...200 {
            let code = String(format: "IL%03d", i)
            let eq = Equipment(code: code, siteId: siteId, createdAt: nowReal, updatedAt: nowReal)
            equipment.append(eq)
            demo.equipment.append(eq)
        }

        var workers: [Worker] = []
        workers.reserveCapacity(200)
        for i in 0..<200 {
            let name = "\(lastNames[i % lastNames.count]) \(midNames[(i / 10) % midNames.count]) \(firstNames[i % firstNames.count]) \(i + 1)"
            let w = Worker(fullName: name, birthYear: 1965 + (i % 35), siteId: siteId, createdAt: nowReal, updatedAt: nowReal)
            workers.append(w)
            demo.workers.append(w)
        }

        // Historical 7 days (2,800 sessions: 200 workers x 7 days x 2 sessions/day)
        for dayOffset in 1...7 {
            let d = today.addingDays(-dayOffset)
            for i in 0..<200 {
                let eqId = equipment[i].id
                demo.sessions.append(AttendanceSession(
                    workerId: workers[i].id, workDate: d,
                    startMinute: 450, endMinute: 690, state: .completed, shift: .morning,
                    equipmentId: eqId, siteId: siteId, createdAt: nowReal, updatedAt: nowReal
                ))
                demo.sessions.append(AttendanceSession(
                    workerId: workers[i].id, workDate: d,
                    startMinute: 780, endMinute: 1020, state: .completed, shift: .afternoon,
                    equipmentId: eqId, siteId: siteId, createdAt: nowReal, updatedAt: nowReal
                ))
            }
        }

        // Today: 200 participating workers
        // 0..<35: Active
        // 35..<40: Active + Incomplete (5 mixed-state workers)
        // 40..<50: Incomplete only / Completed + Incomplete (10 workers)
        // 50..<200: Completed (150 workers)
        let activeStart = max(0, ((nowMin - 45) / 15) * 15)
        let compEnd = max(30, min(nowMin - 15, 690))
        let compStart = max(0, compEnd - 30)

        for i in 0..<200 {
            let w = workers[i]
            let eqId = equipment[i].id
            if i < 35 {
                let s = AttendanceSession(
                    workerId: w.id, workDate: today,
                    startMinute: activeStart, endMinute: nil, state: .active, shift: .morning,
                    equipmentId: eqId, siteId: siteId, createdAt: nowReal, updatedAt: nowReal
                )
                demo.sessions.append(s)
                demo.equipmentAssignments.append(EquipmentAssignment(
                    equipmentId: eqId, workerId: w.id, workDate: today, sessionId: s.id,
                    assignedAt: nowReal, returnedAt: nil, siteId: siteId, updatedAt: nowReal
                ))
            } else if i < 40 {
                let inc = AttendanceSession(
                    workerId: w.id, workDate: today,
                    startMinute: max(0, activeStart - 30), endMinute: nil, state: .incomplete, shift: .morning,
                    equipmentId: equipment[(i + 50) % 200].id, siteId: siteId,
                    createdAt: nowReal, updatedAt: nowReal
                )
                let act = AttendanceSession(
                    workerId: w.id, workDate: today,
                    startMinute: activeStart, endMinute: nil, state: .active, shift: .afternoon,
                    equipmentId: eqId, siteId: siteId, createdAt: nowReal, updatedAt: nowReal
                )
                demo.sessions.append(inc)
                demo.sessions.append(act)
                demo.equipmentAssignments.append(EquipmentAssignment(
                    equipmentId: eqId, workerId: w.id, workDate: today, sessionId: act.id,
                    assignedAt: nowReal, returnedAt: nil, siteId: siteId, updatedAt: nowReal
                ))
            } else if i < 50 {
                if i % 2 == 0 && compEnd > compStart {
                    demo.sessions.append(AttendanceSession(
                        workerId: w.id, workDate: today,
                        startMinute: compStart, endMinute: compEnd, state: .completed, shift: .morning,
                        equipmentId: eqId, siteId: siteId, createdAt: nowReal, updatedAt: nowReal
                    ))
                }
                demo.sessions.append(AttendanceSession(
                    workerId: w.id, workDate: today,
                    startMinute: max(0, activeStart), endMinute: nil, state: .incomplete, shift: .afternoon,
                    equipmentId: eqId, siteId: siteId, createdAt: nowReal, updatedAt: nowReal
                ))
            } else {
                demo.sessions.append(AttendanceSession(
                    workerId: w.id, workDate: today,
                    startMinute: compStart, endMinute: compEnd, state: .completed, shift: .morning,
                    equipmentId: eqId, siteId: siteId, createdAt: nowReal, updatedAt: nowReal
                ))
            }
        }
        demo.pendingMutations.removeAll()
        return demo
    }

    /// 7 synthetic workers covering every single mixed attendance state combination on today.
    private static func makeMixedStateSevenWorkersSnapshot() -> DatabaseSnapshot {
        var demo = DatabaseSnapshot()
        let today = WorkDate.today()
        let nowReal = Date()
        let nowMin = MinuteFormatter.minuteOfDay(from: nowReal)
        let siteId = AttendanceService.ensureDefaultSite(in: &demo, preferredName: "Trịnh Xá", now: nowReal).id

        let eqCodes = ["IL01", "IL02", "IL03", "IL04", "IL05", "IL06", "IL07", "IL08", "IL09", "IL10", "IL11", "IL12"]
        var eqs: [Equipment] = []
        for code in eqCodes {
            let e = Equipment(code: code, siteId: siteId, createdAt: nowReal, updatedAt: nowReal)
            eqs.append(e)
            demo.equipment.append(e)
        }

        let specs: [(String, Int)] = [
            ("Nguyễn Văn An", 1978),   // 0: Active only
            ("Trần Thị Bình", 1984),   // 1: Completed only
            ("Lê Văn Cường", 1990),    // 2: Incomplete only
            ("Phạm Thị Dung", 1975),   // 3: Active + Completed
            ("Hoàng Văn Em", 1988),    // 4: Active + Incomplete
            ("Vũ Thị Hoa", 1981),      // 5: Active + Completed + Incomplete
            ("Đặng Văn Hùng", 1972)    // 6: Completed + Incomplete
        ]
        var ws: [Worker] = []
        for (name, y) in specs {
            let w = Worker(fullName: name, birthYear: y, siteId: siteId, createdAt: nowReal, updatedAt: nowReal)
            ws.append(w)
            demo.workers.append(w)
        }

        let activeStart = max(30, ((nowMin - 45) / 15) * 15)
        let cStart = 0
        let cEnd = max(15, activeStart - 15)
        let incStart = max(0, cEnd)

        func addActive(_ w: Worker, _ eq: Equipment, start: Int) {
            let s = AttendanceSession(workerId: w.id, workDate: today, startMinute: start, endMinute: nil, state: .active, shift: .afternoon, equipmentId: eq.id, siteId: siteId, createdAt: nowReal, updatedAt: nowReal)
            demo.sessions.append(s)
            demo.equipmentAssignments.append(EquipmentAssignment(equipmentId: eq.id, workerId: w.id, workDate: today, sessionId: s.id, assignedAt: nowReal, returnedAt: nil, siteId: siteId, updatedAt: nowReal))
        }
        func addCompleted(_ w: Worker, _ eq: Equipment, start: Int, end: Int) {
            demo.sessions.append(AttendanceSession(workerId: w.id, workDate: today, startMinute: start, endMinute: end, state: .completed, shift: .morning, equipmentId: eq.id, siteId: siteId, createdAt: nowReal, updatedAt: nowReal))
        }
        func addIncomplete(_ w: Worker, _ eq: Equipment, start: Int) {
            demo.sessions.append(AttendanceSession(workerId: w.id, workDate: today, startMinute: start, endMinute: nil, state: .incomplete, shift: .morning, equipmentId: eq.id, siteId: siteId, createdAt: nowReal, updatedAt: nowReal))
        }

        // 0: Active only
        addActive(ws[0], eqs[0], start: activeStart)
        // 1: Completed only
        addCompleted(ws[1], eqs[1], start: cStart, end: cEnd)
        // 2: Incomplete only
        addIncomplete(ws[2], eqs[2], start: incStart)
        // 3: Active + Completed
        addCompleted(ws[3], eqs[3], start: cStart, end: cEnd)
        addActive(ws[3], eqs[4], start: activeStart)
        // 4: Active + Incomplete
        addIncomplete(ws[4], eqs[5], start: incStart)
        addActive(ws[4], eqs[6], start: activeStart)
        // 5: Active + Completed + Incomplete
        addCompleted(ws[5], eqs[7], start: cStart, end: cEnd)
        addIncomplete(ws[5], eqs[8], start: incStart)
        addActive(ws[5], eqs[9], start: activeStart)
        // 6: Completed + Incomplete
        addCompleted(ws[6], eqs[10], start: cStart, end: cEnd)
        addIncomplete(ws[6], eqs[11], start: incStart)

        demo.pendingMutations.removeAll()
        return demo
    }

    /// Rich synthetic v2.8.2 verification dataset showcasing:
    /// - Completed rows with 1, 2, and 3 sessions (including >=8h lightning indicator)
    /// - Long Vietnamese names, birth years, masked CCCD, and birthYear+CCCD combos
    /// - Active & resting workers with recent equipment
    /// - Both occupied and available equipment (or 0 occupied when `zeroActive: true`)
    private static func makeV282LayoutDemoSnapshot(zeroActive: Bool) -> DatabaseSnapshot {
        var demo = DatabaseSnapshot()
        let nowReal = Date()
        let today = WorkDate.today()
        let nowMin = MinuteFormatter.minuteOfDay(from: nowReal)
        let siteId = demo.sites.first?.id ?? UUID()

        let eqCodes = ["IL04", "IL09", "IL11", "IL14", "IL20", "IL43", "IL50", "IL75", "IL82", "IL104", "IL116", "IL128", "IL138", "IL148", "IL176"]
        var eqs: [Equipment] = []
        for code in eqCodes {
            let e = Equipment(code: code, siteId: siteId, createdAt: nowReal, updatedAt: nowReal)
            eqs.append(e)
            demo.equipment.append(e)
        }

        struct Spec {
            let name: String
            let birthYear: Int?
            let cccd: String?
        }
        let specs: [Spec] = [
            Spec(name: "Nguyễn Văn Cử", birthYear: 1957, cccd: nil),
            Spec(name: "Nguyễn Thị Thanh Hương Quỳnh", birthYear: 1985, cccd: "034185004821"),
            Spec(name: "Trần Văn Bình", birthYear: nil, cccd: "001092007319"),
            Spec(name: "Nguyễn Văn Chất", birthYear: 1958, cccd: nil),
            Spec(name: "Huỳnh Thị Nga", birthYear: 1992, cccd: nil),
            Spec(name: "Lê Thị Mai", birthYear: 1948, cccd: nil),
            Spec(name: "Dương Thị Luyện", birthYear: 1968, cccd: nil),
            Spec(name: "Phạm Văn Chiến", birthYear: 1976, cccd: nil),
            Spec(name: "Hoàng Thị Sánh", birthYear: 1961, cccd: nil),
            Spec(name: "Vũ Thị Thuần", birthYear: 1957, cccd: nil)
        ]
        var ws: [Worker] = []
        for sp in specs {
            let w = Worker(fullName: sp.name, birthYear: sp.birthYear, cccd: sp.cccd, siteId: siteId, createdAt: nowReal, updatedAt: nowReal)
            ws.append(w)
            demo.workers.append(w)
        }

        let activeStart = max(30, ((nowMin - 45) / 15) * 15)
        let yesterday = today.addingDays(-1)

        func addComp(_ w: Worker, _ day: WorkDate, _ eq: Equipment, _ s: Int, _ e: Int) {
            demo.sessions.append(AttendanceSession(workerId: w.id, workDate: day, startMinute: s, endMinute: e, state: .completed, shift: .morning, equipmentId: eq.id, siteId: siteId, createdAt: nowReal, updatedAt: nowReal))
        }
        func addAct(_ w: Worker, _ eq: Equipment, _ s: Int) {
            let sess = AttendanceSession(workerId: w.id, workDate: today, startMinute: s, endMinute: nil, state: .active, shift: .afternoon, equipmentId: eq.id, siteId: siteId, createdAt: nowReal, updatedAt: nowReal)
            demo.sessions.append(sess)
            demo.equipmentAssignments.append(EquipmentAssignment(equipmentId: eq.id, workerId: w.id, workDate: today, sessionId: sess.id, assignedAt: nowReal, returnedAt: nil, siteId: siteId, updatedAt: nowReal))
        }

        // Completed multi-session rows on today (1, 2, 3 sessions including >=8h lightning)
        // 0: 3 sessions, 9h15p >= 8h (lightning!)
        addComp(ws[0], today, eqs[2], 420, 660)    // 7h-11h (4h) IL11
        addComp(ws[0], today, eqs[11], 825, 1020)  // 13h45-17h (3h15p) IL128
        addComp(ws[0], today, eqs[6], 1200, 1320)  // 20h-22h (2h) IL50
        // 1: Long Vietnamese name + birthYear + masked CCCD, 2 sessions (8h30p >= 8h lightning!)
        addComp(ws[1], today, eqs[0], 450, 690)    // 7h30-11h30 (4h) IL04
        addComp(ws[1], today, eqs[5], 780, 1050)   // 13h-17h30 (4h30p) IL43
        // 2: Masked CCCD only, 1 session (4h)
        addComp(ws[2], today, eqs[1], 450, 690)    // 7h30-11h30 (4h) IL09
        // 3: 2 sessions (7h30p) + recent IL82
        addComp(ws[3], today, eqs[8], 450, 690)    // 7h30-11h30 IL82
        addComp(ws[3], today, eqs[8], 780, 990)    // 13h-16h30 IL82
        // 4-7: additional completed rows to allow full top->mid->bottom scroll testing
        addComp(ws[4], today, eqs[3], 450, 690)
        addComp(ws[5], today, eqs[4], 450, 690)
        addComp(ws[6], today, eqs[7], 450, 690)
        addComp(ws[7], today, eqs[9], 450, 690)
        addComp(ws[7], today, eqs[10], 780, 1020)  // 8h lightning

        if !zeroActive {
            addAct(ws[8], eqs[12], activeStart)
            addAct(ws[9], eqs[13], activeStart)
        } else {
            addComp(ws[8], yesterday, eqs[12], 450, 690)
            addComp(ws[9], yesterday, eqs[13], 450, 690)
        }

        demo.pendingMutations.removeAll()
        return demo
    }
    #endif
}

#if DEBUG
@MainActor
final class UIPerfProbe {
    static let shared = UIPerfProbe()
    static let isBenchmarkEnabled = ProcessInfo.processInfo.arguments.contains("--perf-scale-200")

    var attendanceBodiesEvaluated = 0
    var attendanceRowViewsAppeared = 0
    var payrollRowViewsAppeared = 0
    var workerRowViewsAppeared = 0

    private var frameDurationsMs: [Double] = []
    private var lastTimestamp: CFTimeInterval = 0
    private var displayLink: CADisplayLink?

    func resetCounters() {
        attendanceRowViewsAppeared = 0
        payrollRowViewsAppeared = 0
        workerRowViewsAppeared = 0
    }

    func startFrameSampling() {
        stopFrameSampling()
        frameDurationsMs = []
        lastTimestamp = 0
        let link = CADisplayLink(target: self, selector: #selector(onFrame(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func onFrame(_ link: CADisplayLink) {
        if lastTimestamp > 0 {
            frameDurationsMs.append((link.timestamp - lastTimestamp) * 1000.0)
        }
        lastTimestamp = link.timestamp
    }

    func stopFrameSampling() -> [String: Any] {
        displayLink?.invalidate()
        displayLink = nil
        let sorted = frameDurationsMs.sorted()
        let count = sorted.count
        let p50 = count > 0 ? sorted[count / 2] : 0
        let p95 = count > 0 ? sorted[min(count - 1, Int(Double(count) * 0.95))] : 0
        let maxMs = sorted.last ?? 0
        let dropped20 = sorted.filter { $0 > 20.0 }.count
        return [
            "frames": count,
            "p50Ms": round(p50 * 100) / 100,
            "p95Ms": round(p95 * 100) / 100,
            "maxMs": round(maxMs * 100) / 100,
            "droppedOver20ms": dropped20
        ]
    }

    func writeReport(_ payload: [String: Any], filename: String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

private final class V292AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Bool
    init(_ initial: Bool = false) { _value = initial }
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); defer { lock.unlock() }; _value = newValue }
    }
}

extension AppStore {
    private static func writeV292Report(_ payload: [String: Any], filename: String) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let url = docs.appendingPathComponent(filename)
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private enum V292TestCrash: Error {
        case injected(String)
    }

    /// Runs live `AppStore` integration verification covering post-commit equipment-transfer
    /// draft-save/clear failures + immediate subsequent mutations without restart, plus
    /// crash-safe nested worker/equipment registration recovery.
    static func runV292AppStoreSelfTest() {
        var checks: [String: Any] = [:]
        var allPassed = true
        func record(_ name: String, _ ok: Bool, detail: String = "") {
            checks[name] = ["ok": ok, "detail": detail]
            if !ok { allPassed = false }
        }

        let baseDir = FileManager.default.temporaryDirectory.appendingPathComponent("v292-appstore-selftest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        do {
            // --- 1. Equipment transfer post-commit draft-SAVE failure + immediate unrelated mutation ---
            let dir1 = baseDir.appendingPathComponent("transfer_save_fail", isDirectory: true)
            let failDraftSave = V292AtomicFlag(false)
            let writeCount = V292AtomicFlag(false)
            let store1 = AppStore(
                directoryURL: dir1,
                draftWriteHandler: { data, url in
                    if failDraftSave.value {
                        if writeCount.value {
                            throw NSError(domain: "V292DraftSave", code: 28, userInfo: [NSLocalizedDescriptionKey: "Disk full on draft save"])
                        }
                        writeCount.value = true
                    }
                    try data.write(to: url, options: [.atomic])
                }
            )
            let siteId = store1.ensureDefaultSiteId()
            let w1 = try store1.createWorkerResult(fullName: "Nguyễn Văn An", birthYear: 1990, siteId: siteId).get().worker
            let w2 = try store1.createWorkerResult(fullName: "Trần Thị Bình", birthYear: 1991, siteId: siteId).get().worker
            let w3 = try store1.createWorkerResult(fullName: "Lê Minh Cường", birthYear: 1992, siteId: siteId).get().worker
            let eq1 = try store1.findOrCreateEquipmentResult(code: "IL01", siteId: siteId).get()
            let eq2 = try store1.findOrCreateEquipmentResult(code: "IL02", siteId: siteId).get()
            let now = Date()
            let today = WorkDate(date: now)
            let initDraft = CheckInDraft(siteId: siteId, workDate: today, selectedWorkerIds: [w1.id], equipmentByWorkerId: [w1.id: eq1.id], sharedStartMinute: max(60, MinuteFormatter.minuteOfDay(from: now) - 30))
            _ = store1.submitCheckInDraft(initDraft, now: now)

            // Inject failure on 2nd draft write (post-commit remaining-draft save; 1st write is pre-commit save)
            failDraftSave.value = true
            let transferDraft = CheckInDraft(siteId: siteId, workDate: today, selectedWorkerIds: [w2.id, w3.id], equipmentByWorkerId: [w3.id: eq2.id], sharedStartMinute: MinuteFormatter.minuteOfDay(from: now))
            let transferRes = try store1.transferEquipmentInDraft(transferDraft, equipmentId: eq1.id, targetWorkerId: w2.id, startTime: now, now: now).get()
            let memHasTransfer = store1.db.sessions.contains(where: { $0.id == transferRes.session.id && $0.workerId == w2.id && $0.equipmentId == eq1.id })
            let diskAfterFail = try LocalDatabaseStore(directoryURL: dir1).load()
            let diskMatchesMem = (diskAfterFail.sessions.count == store1.db.sessions.count)
            record("transfer_post_commit_save_fail_in_memory_matches_disk", memHasTransfer && diskMatchesMem && transferRes.draftStorageError != nil && store1.errorBanner != nil, detail: "sessions=\(store1.db.sessions.count), err=\(transferRes.draftStorageError ?? "nil")")

            // Immediate unrelated mutation WITHOUT restarting must NOT overwrite the committed transfer!
            failDraftSave.value = false
            _ = try store1.createWorkerResult(fullName: "Phạm Thị Dung", birthYear: 1993, siteId: siteId).get()
            let diskAfterNextMutation = try LocalDatabaseStore(directoryURL: dir1).load()
            let stillHasTransfer = diskAfterNextMutation.sessions.contains(where: { $0.id == transferRes.session.id && !$0.isDeleted })
            let hasNewWorker = diskAfterNextMutation.workers.contains(where: { $0.fullName == "Phạm Thị Dung" && !$0.isDeleted })
            record("mutation_after_save_fail_preserves_transfer", stillHasTransfer && hasNewWorker, detail: "sessions=\(diskAfterNextMutation.sessions.count), workers=\(diskAfterNextMutation.workers.count)")

            // --- 2. Equipment transfer post-commit draft-CLEAR failure + immediate mutation + restart + retry ---
            let dir2 = baseDir.appendingPathComponent("transfer_clear_fail", isDirectory: true)
            let failDraftClear = V292AtomicFlag(true)
            let store2 = AppStore(
                directoryURL: dir2,
                draftClearHandler: { url in
                    if failDraftClear.value {
                        throw NSError(domain: "V292DraftClear", code: 13, userInfo: [NSLocalizedDescriptionKey: "Cannot remove draft file"])
                    }
                    if FileManager.default.fileExists(atPath: url.path) {
                        try FileManager.default.removeItem(at: url)
                    }
                }
            )
            let s2Site = store2.ensureDefaultSiteId()
            let s2w1 = try store2.createWorkerResult(fullName: "Vũ Văn Em", birthYear: 1990, siteId: s2Site).get().worker
            let s2w2 = try store2.createWorkerResult(fullName: "Đỗ Thị Giang", birthYear: 1991, siteId: s2Site).get().worker
            let s2eq1 = try store2.findOrCreateEquipmentResult(code: "IL09", siteId: s2Site).get()
            _ = store2.submitCheckInDraft(CheckInDraft(siteId: s2Site, workDate: today, selectedWorkerIds: [s2w1.id], equipmentByWorkerId: [s2w1.id: s2eq1.id], sharedStartMinute: max(60, MinuteFormatter.minuteOfDay(from: now) - 30)), now: now)

            let singleTransferDraft = CheckInDraft(siteId: s2Site, workDate: today, selectedWorkerIds: [s2w2.id], equipmentByWorkerId: [:], sharedStartMinute: MinuteFormatter.minuteOfDay(from: now))
            let clearFailRes = try store2.transferEquipmentInDraft(singleTransferDraft, equipmentId: s2eq1.id, targetWorkerId: s2w2.id, startTime: now, now: now).get()
            let memHasClearFailTransfer = store2.db.sessions.contains(where: { $0.id == clearFailRes.session.id })
            // Immediate ordinary mutation without restarting
            _ = try store2.createWorkerResult(fullName: "Hoàng Văn Hải", birthYear: 1994, siteId: s2Site).get()
            let disk2AfterMutation = try LocalDatabaseStore(directoryURL: dir2).load()
            record("transfer_post_commit_clear_fail_preserves_db_and_next_mutation", memHasClearFailTransfer && clearFailRes.draftStorageError != nil && disk2AfterMutation.sessions.contains(where: { $0.id == clearFailRes.session.id }) && disk2AfterMutation.workers.contains(where: { $0.fullName == "Hoàng Văn Hải" }))

            // Restart AppStore (now clear works) -> reconciles stale draft cleanly, zero duplicates!
            let restarted2 = AppStore(directoryURL: dir2)
            let transferSessionCount = restarted2.db.sessions.filter { $0.workerId == s2w2.id && $0.equipmentId == s2eq1.id }.count
            record("restart_after_clear_fail_reconciles_cleanly", restarted2.activeCheckInDraft == nil && transferSessionCount == 1, detail: "draftNil=\(restarted2.activeCheckInDraft == nil), count=\(transferSessionCount)")
        } catch {
            record("unexpected_exception", false, detail: error.localizedDescription)
        }

        writeV292Report(["allPassed": allPassed, "checks": checks], filename: "v292_appstore_selftest.json")
    }

    /// Seeds a real on-disk interrupted nested worker registration (worker without CCCD,
    /// committed to DB + outbox, interrupted BEFORE draft association) so an actual
    /// `xcrun simctl terminate` + `xcrun simctl launch` verifies real OS process recovery.
    func seedV292ForceKillRegistrationScenario() {
        let siteId = ensureDefaultSiteId()
        let today = WorkDate.today()
        let now = Date()
        let existingWorker = createWorker(fullName: "Nguyễn Thị Lan", birthYear: 1988, siteId: siteId)?.worker
        let existingEq = findOrCreateEquipment(code: "IL04", siteId: siteId)
        let createdEq = findOrCreateEquipment(code: "IL77", siteId: siteId)
        var baseDraft = CheckInDraft(
            siteId: siteId,
            workDate: today,
            selectedWorkerIds: existingWorker.map { [$0.id] } ?? [],
            equipmentByWorkerId: (existingWorker != nil && existingEq != nil) ? [existingWorker!.id: existingEq!.id] : [:],
            sharedStartMinute: 8 * 60,
            sharedEndMinute: nil
        )
        _ = saveCheckInDraft(baseDraft)

        // Execute real AppStore.registerWorkerInCheckInDraft interrupted right AFTER DB commit, BEFORE draft association!
        let regResult = registerWorkerInCheckInDraft(
            baseDraft,
            fullName: "Phạm Minh Khang",
            birthYear: 1995,
            cccd: nil,
            notes: "Ca sáng thử nghiệm",
            intendedEquipmentId: createdEq?.id,
            useCustomTime: true,
            customStartMinute: 8 * 60 + 15,
            customEndMinute: 11 * 60 + 45,
            keepAdding: true,
            now: now,
            faultHook: { point in
                if point == .afterDirectoryCommitBeforeDraftAssociation {
                    throw V292TestCrash.injected("force_kill_after_worker_commit")
                }
            }
        )
        let committedDisk = (try? persistenceCoordinator.load()) ?? DatabaseSnapshot()
        let khang = committedDisk.workers.first(where: { $0.fullName == "Phạm Minh Khang" && !$0.isDeleted })
        let pendingOp = committedDisk.pendingMutations.first(where: { $0.entity == .worker && $0.entityId == khang?.id })
        let diskDraft = checkInDraftStore.load(forSiteId: siteId)
        Self.writeV292Report([
            "interruptedAsExpected": (try? regResult.get()) == nil,
            "committedWorkerId": khang?.id.uuidString ?? "",
            "committedOperationId": pendingOp?.operationId.uuidString ?? "",
            "intendedEquipmentId": createdEq?.id.uuidString ?? "",
            "existingWorkerId": existingWorker?.id.uuidString ?? "",
            "diskDraftPendingDirOpsCount": diskDraft?.pendingDirectoryOperations.count ?? -1,
            "diskDraftSelectedCountBeforeRelaunch": diskDraft?.selectedWorkerIds.count ?? -1
        ], filename: "v292_seed_report.json")
        // Immediately terminate the OS process (simulating sudden force-kill / crash at the exact
        // post-DB-commit, pre-draft-association boundary with zero post-crash UI lifecycle callbacks).
        Darwin._exit(9)
    }

    /// Audits the post-force-kill relaunched OS process state right after `AppStore.init()` reconciled the draft.
    func auditV292RelaunchRecoveryScenario() {
        let khangMatches = db.workers.filter { $0.fullName == "Phạm Minh Khang" && !$0.isDeleted }
        let khang = khangMatches.first
        let draft = activeCheckInDraft
        let pendingOp = khang.flatMap { w in
            db.pendingMutations.first(where: { $0.entity == .worker && $0.entityId == w.id })
        }
        let endOverrides = draft?.decodedCustomEndOverrides() ?? [:]
        let recoveredEqId = khang.flatMap { draft?.equipmentByWorkerId[$0.id] }
        let recoveredStart = khang.flatMap { draft?.customStartOverrides[$0.id] }
        let recoveredEnd = khang.flatMap { endOverrides[$0.id] ?? nil }
        Self.writeV292Report([
            "khangCount": khangMatches.count,
            "recoveredWorkerId": khang?.id.uuidString ?? "",
            "pendingOperationId": pendingOp?.operationId.uuidString ?? "",
            "draftPresent": draft != nil,
            "draftSelectedCount": draft?.selectedWorkerIds.count ?? 0,
            "khangSelectedInDraft": khang.map { draft?.selectedWorkerIds.contains($0.id) == true } ?? false,
            "khangFirstInRecentlyCreated": khang.map { draft?.recentlyCreatedWorkerIds.first == $0.id } ?? false,
            "recoveredEquipmentId": recoveredEqId?.uuidString ?? "",
            "recoveredCustomStart": recoveredStart ?? -1,
            "recoveredCustomEnd": recoveredEnd ?? -1,
            "nestedNewWorkerIsOpen": draft?.nestedNewWorker.isOpen ?? false,
            "nestedNewWorkerFullName": draft?.nestedNewWorker.fullName ?? "",
            "pendingDirectoryOpsRemaining": draft?.pendingDirectoryOperations.count ?? -1,
            "sessionCountBeforeSubmit": db.sessions.count
        ], filename: "v292_relaunch_report.json")
    }
}
#endif
