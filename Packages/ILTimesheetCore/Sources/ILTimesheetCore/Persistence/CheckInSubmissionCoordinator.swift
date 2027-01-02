import Foundation

/// Deterministic fault-injection hooks for exercising crash recovery on the REAL production
/// check-in submission & equipment-transfer paths (used by unit & crash-recovery tests; `nil` in production).
public enum CheckInSubmissionFaultPoint: Sendable, Equatable {
    case afterPreCommitDraftSaveBeforeAttendanceCommit
    case afterAttendanceCommitBeforeDraftCleanup
    case afterDraftCleanupBeforeUIDismiss
}

/// Deterministic fault-injection hooks for exercising crash recovery on the REAL production
/// nested worker-registration & equipment-registration/restoration paths.
public enum CheckInRegistrationFaultPoint: Sendable, Equatable {
    case afterPreCommitDraftSaveBeforeDirectoryCommit
    case afterDirectoryCommitBeforeDraftAssociation
    case afterDraftAssociationBeforeUIDismiss
}

public struct CheckInDraftReconcileOutcome: Sendable, Equatable {
    public let draft: CheckInDraft?
    public let confirmedSyncedWorkerIds: [UUID]
    public let committedLocalAwaitingSyncWorkerIds: [UUID]
    public let syncConflictMessagesByWorkerId: [UUID: String]
    public let uncommittedInterruptedWorkerIds: [UUID]
    public let recoveredDirectoryWorkerIds: [UUID]
    public let recoveredDirectoryEquipmentIds: [UUID]
    public let didMutateDisk: Bool

    public init(
        draft: CheckInDraft?,
        confirmedSyncedWorkerIds: [UUID] = [],
        committedLocalAwaitingSyncWorkerIds: [UUID] = [],
        syncConflictMessagesByWorkerId: [UUID: String] = [:],
        uncommittedInterruptedWorkerIds: [UUID] = [],
        recoveredDirectoryWorkerIds: [UUID] = [],
        recoveredDirectoryEquipmentIds: [UUID] = [],
        didMutateDisk: Bool = false
    ) {
        self.draft = draft
        self.confirmedSyncedWorkerIds = confirmedSyncedWorkerIds
        self.committedLocalAwaitingSyncWorkerIds = committedLocalAwaitingSyncWorkerIds
        self.syncConflictMessagesByWorkerId = syncConflictMessagesByWorkerId
        self.uncommittedInterruptedWorkerIds = uncommittedInterruptedWorkerIds
        self.recoveredDirectoryWorkerIds = recoveredDirectoryWorkerIds
        self.recoveredDirectoryEquipmentIds = recoveredDirectoryEquipmentIds
        self.didMutateDisk = didMutateDisk
    }
}

public struct CheckInDraftSubmissionOutcome: Sendable {
    public let committedSnapshot: DatabaseSnapshot
    public let bulkResult: BulkOperationResult
    public let remainingDraft: CheckInDraft?
    public let didClearDraft: Bool
    public let draftStorageError: String?

    public init(
        committedSnapshot: DatabaseSnapshot,
        bulkResult: BulkOperationResult,
        remainingDraft: CheckInDraft?,
        didClearDraft: Bool,
        draftStorageError: String? = nil
    ) {
        self.committedSnapshot = committedSnapshot
        self.bulkResult = bulkResult
        self.remainingDraft = remainingDraft
        self.didClearDraft = didClearDraft
        self.draftStorageError = draftStorageError
    }
}

public struct CheckInEquipmentTransferOutcome: Sendable {
    public let committedSnapshot: DatabaseSnapshot
    public let session: AttendanceSession
    public let remainingDraft: CheckInDraft?
    public let didClearDraft: Bool
    public let draftStorageError: String?

    public init(
        committedSnapshot: DatabaseSnapshot,
        session: AttendanceSession,
        remainingDraft: CheckInDraft?,
        didClearDraft: Bool,
        draftStorageError: String? = nil
    ) {
        self.committedSnapshot = committedSnapshot
        self.session = session
        self.remainingDraft = remainingDraft
        self.didClearDraft = didClearDraft
        self.draftStorageError = draftStorageError
    }
}

public struct CheckInWorkerRegistrationOutcome: Sendable {
    public let committedSnapshot: DatabaseSnapshot
    public let creationResult: WorkerCreationResult
    public let updatedDraft: CheckInDraft
    public let draftStorageError: String?

    public init(
        committedSnapshot: DatabaseSnapshot,
        creationResult: WorkerCreationResult,
        updatedDraft: CheckInDraft,
        draftStorageError: String? = nil
    ) {
        self.committedSnapshot = committedSnapshot
        self.creationResult = creationResult
        self.updatedDraft = updatedDraft
        self.draftStorageError = draftStorageError
    }
}

public struct CheckInEquipmentRegistrationOutcome: Sendable {
    public let committedSnapshot: DatabaseSnapshot
    public let equipment: Equipment
    public let updatedDraft: CheckInDraft
    public let draftStorageError: String?

    public init(
        committedSnapshot: DatabaseSnapshot,
        equipment: Equipment,
        updatedDraft: CheckInDraft,
        draftStorageError: String? = nil
    ) {
        self.committedSnapshot = committedSnapshot
        self.equipment = equipment
        self.updatedDraft = updatedDraft
        self.draftStorageError = draftStorageError
    }
}

/// Crash-safe, idempotent native check-in submission, transfer, and nested registration coordinator.
///
/// Protocol:
/// 1. Persist pre-planned stable identities (`sessionId`, `assignmentId`, `workerId`, `equipmentId`,
///    and `operationId`) into `CheckInDraftStore` BEFORE mutating `DatabaseSnapshot`.
///    If pre-commit draft persistence fails, abort immediately with zero local database mutations.
/// 2. Commit durably through `DurableSnapshotCoordinator` using those exact planned IDs.
/// 3. Update or clear the draft file inside `do / catch`. If post-commit draft cleanup/association
///    fails, ALWAYS return the committed `DatabaseSnapshot` alongside `draftStorageError` so
///    `AppStore.db` never falls behind disk and subsequent mutations never overwrite committed data.
/// 4. On app launch / foreground / sync merge, `reconcilePersistedDraft` inspects `db.sessions`,
///    `db.workers`, `db.equipment`, `db.pendingMutations`, and `db.conflicts` so crashes at ANY step
///    recover cleanly using exact identities (never name matching) with zero duplicates.
public enum CheckInSubmissionCoordinator {
    /// Reconciles an on-disk check-in draft for `siteId` against `db` (distinguishing unsubmitted work,
    /// locally committed outbox-pending records, confirmed server-synced records, sync conflicts,
    /// interrupted pre-commit submissions, and interrupted nested worker/equipment registrations)
    /// and updates or clears disk state accordingly.
    @discardableResult
    public static func reconcilePersistedDraft(
        siteId: UUID?,
        against db: DatabaseSnapshot,
        draftStore: CheckInDraftStore,
        now: Date = Date()
    ) -> CheckInDraftReconcileOutcome {
        guard let loaded = draftStore.load(forSiteId: siteId) else {
            return CheckInDraftReconcileOutcome(draft: nil)
        }
        var updated = loaded
        var confirmedSynced: [UUID] = []
        var committedAwaitingSync: [UUID] = []
        var conflictMessages: [UUID: String] = [:]
        var uncommittedInterrupted: [UUID] = []
        var recoveredDirectoryWorkers: [UUID] = []
        var recoveredDirectoryEquipment: [UUID] = []

        let sessionsById = Dictionary(uniqueKeysWithValues: db.sessions.map { ($0.id, $0) })
        let pendingSessionIds = Set(db.pendingMutations.filter { $0.entity == .session }.map(\.entityId))
        let conflictsByEntityId = Dictionary(
            db.conflicts
                .filter { $0.entity == .session }
                .map { ($0.entityId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        var survivingUnresolved: [UnresolvedCheckInSubmission] = []
        var workersToRemoveFromDraft = Set<UUID>()
        var didChangeDraft = false

        // 1. Reconcile interrupted nested worker / equipment directory registrations FIRST
        // so recovered equipment/worker IDs are reflected immediately in the draft.
        if !loaded.pendingDirectoryOperations.isEmpty {
            updated.pendingDirectoryOperations = []
            didChangeDraft = true
            for op in loaded.pendingDirectoryOperations {
                switch op.kind {
                case .createWorker:
                    // Match strictly by pre-allocated UUID (safe even without CCCD or with duplicate names!)
                    // or same-Site CCCD (for soft-deleted CCCD restoration preserving original UUID).
                    let matched: Worker? = db.workers.first(where: { !$0.isDeleted && $0.id == op.plannedEntityId })
                        ?? op.workerCCCD.flatMap { cccd in
                            db.workers.first(where: { !$0.isDeleted && $0.siteId == op.siteId && $0.cccd == cccd })
                        }
                    if let matched {
                        applyCommittedWorkerRegistration(op, worker: matched, to: &updated, against: db, now: now)
                        recoveredDirectoryWorkers.append(matched.id)
                    }
                    // If NOT found in `db.workers`, the process terminated BEFORE the DB commit:
                    // drop the uncommitted pending op while preserving `nestedNewWorker` inputs intact.

                case .createOrRestoreEquipment:
                    // Match by pre-allocated UUID OR Site-local canonical code (handles soft-delete restoration!).
                    let canonical = op.canonicalEquipmentCode.map(Equipment.normalize)
                    let matched: Equipment? = db.equipment.first(where: { !$0.isDeleted && $0.id == op.plannedEntityId })
                        ?? canonical.flatMap { norm in
                            db.equipment.first(where: {
                                !$0.isDeleted && $0.siteId == op.siteId &&
                                (Equipment.normalize($0.code) == norm || Equipment.normalize($0.normalizedCode) == norm)
                            })
                        }
                    if let matched {
                        applyCommittedEquipmentRegistration(op, equipment: matched, to: &updated, now: now)
                        recoveredDirectoryEquipment.append(matched.id)
                    }
                    // If NOT found in `db.equipment`, terminated BEFORE DB commit:
                    // drop the uncommitted pending op while preserving user picker/custom inputs intact.
                }
            }
        }

        // 2. Reconcile unresolved attendance / equipment-transfer submissions
        for sub in updated.unresolvedSubmissions {
            if let existing = sessionsById[sub.sessionId], !existing.isDeleted {
                if pendingSessionIds.contains(sub.sessionId) {
                    committedAwaitingSync.append(sub.workerId)
                } else {
                    confirmedSynced.append(sub.workerId)
                }
                workersToRemoveFromDraft.insert(sub.workerId)
                didChangeDraft = true
            } else if let conflict = conflictsByEntityId[sub.sessionId] {
                conflictMessages[sub.workerId] = conflict.remoteDescription.isEmpty ? conflict.title : conflict.remoteDescription
                didChangeDraft = true
            } else {
                uncommittedInterrupted.append(sub.workerId)
                survivingUnresolved.append(sub)
            }
        }

        if !workersToRemoveFromDraft.isEmpty {
            updated.selectedWorkerIds.removeAll { workersToRemoveFromDraft.contains($0) }
            for wid in workersToRemoveFromDraft {
                updated.equipmentByWorkerId.removeValue(forKey: wid)
                updated.customStartOverrides.removeValue(forKey: wid)
                updated.customEndOverrideKeys.removeAll { $0 == wid }
                updated.customEndOverrideMinutes.removeValue(forKey: wid)
                updated.approvedFutureStartWorkerIds.removeAll { $0 == wid }
            }
        }
        updated.unresolvedSubmissions = survivingUnresolved

        if !conflictMessages.isEmpty {
            let mergedMsg = conflictMessages.values.joined(separator: "\n")
            updated.validationMessage = mergedMsg
        } else if didChangeDraft && updated.selectedWorkerIds.isEmpty {
            updated.validationMessage = nil
        }

        // Clear draft file cleanly when all submitted work is durably committed and no meaningful work remains.
        let hasRemainingWork =
            !updated.selectedWorkerIds.isEmpty ||
            !updated.unresolvedSubmissions.isEmpty ||
            !updated.pendingDirectoryOperations.isEmpty ||
            updated.nestedNewWorker.hasContent ||
            updated.nestedNewWorker.isOpen ||
            updated.nestedEquipment.hasContent ||
            (!workersToRemoveFromDraft.isEmpty ? false : updated.hasMeaningfulChanges)

        if !hasRemainingWork {
            try? draftStore.clear(forSiteId: siteId)
            return CheckInDraftReconcileOutcome(
                draft: nil,
                confirmedSyncedWorkerIds: confirmedSynced,
                committedLocalAwaitingSyncWorkerIds: committedAwaitingSync,
                syncConflictMessagesByWorkerId: conflictMessages,
                uncommittedInterruptedWorkerIds: uncommittedInterrupted,
                recoveredDirectoryWorkerIds: recoveredDirectoryWorkers,
                recoveredDirectoryEquipmentIds: recoveredDirectoryEquipment,
                didMutateDisk: true
            )
        }

        if didChangeDraft {
            updated.updatedAt = now
            try? draftStore.save(updated)
        }

        return CheckInDraftReconcileOutcome(
            draft: updated,
            confirmedSyncedWorkerIds: confirmedSynced,
            committedLocalAwaitingSyncWorkerIds: committedAwaitingSync,
            syncConflictMessagesByWorkerId: conflictMessages,
            uncommittedInterruptedWorkerIds: uncommittedInterrupted,
            recoveredDirectoryWorkerIds: recoveredDirectoryWorkers,
            recoveredDirectoryEquipmentIds: recoveredDirectoryEquipment,
            didMutateDisk: didChangeDraft
        )
    }

    /// Crash-safe nested worker registration inside `Vào ca`.
    /// Persists planned worker UUID + operation ID + intended equipment/hours into `CheckInDraftStore`
    /// BEFORE committing the worker to `DatabaseSnapshot`, so termination at any boundary recovers
    /// the exact original worker identity (even without CCCD) with zero duplicates.
    public static func registerWorkerInDraft(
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
        currentSnapshot: DatabaseSnapshot,
        persistence: DurableSnapshotCoordinator,
        draftStore: CheckInDraftStore,
        now: Date = Date(),
        source: RecordSource = .iosApp,
        faultHook: ((CheckInRegistrationFaultPoint) throws -> Void)? = nil
    ) throws -> CheckInWorkerRegistrationOutcome {
        let trimmed = VietnameseSearch.normalizeWorkerNameOnSave(fullName)
        guard !trimmed.isEmpty else {
            throw DomainError.invalidInput("Họ và tên không được để trống.")
        }
        if let birthYear, !(1920...2026).contains(birthYear) {
            throw DomainError.invalidInput("Năm sinh không hợp lệ (\(birthYear)).")
        }
        let normalizedCccd = Worker.normalizeCCCD(cccd)
        if let normalizedCccd {
            guard Worker.isValidCCCD(normalizedCccd) else {
                throw DomainError.invalidInput("Số CCCD phải gồm đúng 12 chữ số.")
            }
            if let existing = currentSnapshot.workers.first(where: { !$0.isDeleted && $0.siteId == draft.siteId && $0.cccd == normalizedCccd }) {
                throw DomainError.invalidInput("Số CCCD \(Worker.maskCCCD(normalizedCccd)) đã thuộc về nhân công \(existing.fullName) trong Site này.")
            }
        }
        if useCustomTime, let startMin = customStartMinute, let endMin = customEndMinute, endMin <= startMin {
            throw DomainError.invalidInput("Giờ ra riêng phải sau giờ vào riêng.")
        }

        // Reuse any matching pending op (e.g. direct retry after pre-commit interruption) or allocate new IDs
        let existingOp = draft.pendingDirectoryOperations.first(where: {
            $0.kind == .createWorker &&
            $0.siteId == draft.siteId &&
            $0.workerFullName == trimmed &&
            $0.workerBirthYear == birthYear &&
            $0.workerCCCD == normalizedCccd &&
            $0.intendedEquipmentId == intendedEquipmentId
        })
        let op = existingOp ?? PendingDraftDirectoryOperation(
            id: UUID(),
            kind: .createWorker,
            plannedEntityId: UUID(),
            siteId: draft.siteId,
            workerFullName: trimmed,
            workerBirthYear: birthYear,
            workerCCCD: normalizedCccd,
            workerNotes: notes,
            intendedEquipmentId: intendedEquipmentId,
            intendedUseCustomTime: useCustomTime,
            intendedCustomStartMinute: useCustomTime ? customStartMinute : nil,
            intendedCustomEndMinute: useCustomTime ? customEndMinute : nil,
            keepAdding: keepAdding,
            createdAt: now
        )

        var preCommitDraft = draft
        preCommitDraft.nestedNewWorker = NestedNewWorkerDraft(
            isOpen: true,
            fullName: trimmed,
            birthYearText: birthYear.map(String.init) ?? "",
            cccdText: normalizedCccd ?? "",
            notes: notes,
            equipmentId: intendedEquipmentId,
            useCustomTime: useCustomTime,
            customStartMinute: useCustomTime ? customStartMinute : nil,
            customEndMinute: useCustomTime ? customEndMinute : nil,
            customIsActive: customEndMinute == nil
        )
        preCommitDraft.pendingDirectoryOperations.removeAll { $0.id == op.id }
        preCommitDraft.pendingDirectoryOperations.append(op)
        preCommitDraft.updatedAt = now

        // Mandatory pre-commit durability gate: if saving recovery intent fails, DO NOT create worker!
        do {
            try draftStore.save(preCommitDraft)
        } catch {
            throw DomainError.invalidInput("Không thể lưu trạng thái tạo nhân công vào máy (\(error.localizedDescription)). Đã dừng để tránh trùng hồ sơ.")
        }

        try faultHook?(.afterPreCommitDraftSaveBeforeDirectoryCommit)

        // Commit worker to durable local database + outbox (NEVER creates an attendance session or equipment custody)
        let committed = try persistence.commit(current: currentSnapshot) { candidate -> WorkerCreationResult in
            try AttendanceService.createWorker(
                in: &candidate,
                fullName: trimmed,
                birthYear: birthYear,
                cccd: normalizedCccd,
                siteId: draft.siteId,
                notes: notes,
                plannedWorkerId: op.plannedEntityId,
                plannedOperationId: op.id,
                now: now,
                source: source
            )
        }

        try faultHook?(.afterDirectoryCommitBeforeDraftAssociation)

        // Associate committed worker with parent draft and clear the pending directory op
        var postDraft = preCommitDraft
        postDraft.pendingDirectoryOperations.removeAll { $0.id == op.id }
        applyCommittedWorkerRegistration(op, worker: committed.value.worker, to: &postDraft, against: committed.snapshot, now: now)
        postDraft.updatedAt = now

        var storageErr: String?
        do {
            try draftStore.save(postDraft)
        } catch {
            storageErr = "Đã thêm nhân công \(committed.value.worker.fullName) vào danh bạ, nhưng không thể cập nhật tệp bản nháp (\(error.localizedDescription)). Dữ liệu nhân công đã được lưu an toàn."
        }

        try faultHook?(.afterDraftAssociationBeforeUIDismiss)

        return CheckInWorkerRegistrationOutcome(
            committedSnapshot: committed.snapshot,
            creationResult: committed.value,
            updatedDraft: postDraft,
            draftStorageError: storageErr
        )
    }

    /// Crash-safe equipment creation or restoration initiated from inside `Vào ca` (either for a
    /// selected worker row or inside the nested `Thêm người` form).
    public static func registerOrRestoreEquipmentInDraft(
        _ draft: CheckInDraft,
        rawCode: String,
        targetWorkerId: UUID?,
        targetsNestedNewWorker: Bool,
        currentSnapshot: DatabaseSnapshot,
        persistence: DurableSnapshotCoordinator,
        draftStore: CheckInDraftStore,
        now: Date = Date(),
        source: RecordSource = .iosApp,
        faultHook: ((CheckInRegistrationFaultPoint) throws -> Void)? = nil
    ) throws -> CheckInEquipmentRegistrationOutcome {
        let canonical: String
        switch EquipmentSuggestionEngine.validateNewCode(rawCode) {
        case .success(let code):
            canonical = code
        case .failure(let err):
            throw err
        }

        // Preserve original UUID when restoring a soft-deleted equipment code in the same Site
        let existingInSite = currentSnapshot.equipment.first(where: {
            $0.siteId == draft.siteId &&
            (Equipment.normalize($0.code) == canonical || Equipment.normalize($0.normalizedCode) == canonical)
        })
        let existingOp = draft.pendingDirectoryOperations.first(where: {
            $0.kind == .createOrRestoreEquipment &&
            $0.siteId == draft.siteId &&
            $0.canonicalEquipmentCode == canonical &&
            $0.targetWorkerId == targetWorkerId &&
            $0.targetsNestedNewWorker == targetsNestedNewWorker
        })
        let op = existingOp ?? PendingDraftDirectoryOperation(
            id: UUID(),
            kind: .createOrRestoreEquipment,
            plannedEntityId: existingInSite?.id ?? UUID(),
            siteId: draft.siteId,
            canonicalEquipmentCode: canonical,
            targetWorkerId: targetWorkerId,
            targetsNestedNewWorker: targetsNestedNewWorker,
            createdAt: now
        )

        var preCommitDraft = draft
        preCommitDraft.pendingDirectoryOperations.removeAll { $0.id == op.id }
        preCommitDraft.pendingDirectoryOperations.append(op)
        preCommitDraft.updatedAt = now

        // Mandatory pre-commit durability gate
        do {
            try draftStore.save(preCommitDraft)
        } catch {
            throw DomainError.invalidInput("Không thể lưu trạng thái tạo mã máy vào máy (\(error.localizedDescription)). Đã dừng để tránh trùng dữ liệu.")
        }

        try faultHook?(.afterPreCommitDraftSaveBeforeDirectoryCommit)

        // Commit new or restored equipment durably (NEVER creates an attendance session or claims custody)
        let committed = try persistence.commit(current: currentSnapshot) { candidate -> Equipment in
            try AttendanceService.findOrCreateEquipment(
                in: &candidate,
                code: canonical,
                siteId: draft.siteId,
                plannedEquipmentId: op.plannedEntityId,
                plannedOperationId: op.id,
                now: now,
                source: source
            )
        }

        try faultHook?(.afterDirectoryCommitBeforeDraftAssociation)

        var postDraft = preCommitDraft
        postDraft.pendingDirectoryOperations.removeAll { $0.id == op.id }
        applyCommittedEquipmentRegistration(op, equipment: committed.value, to: &postDraft, now: now)
        postDraft.updatedAt = now

        var storageErr: String?
        do {
            try draftStore.save(postDraft)
        } catch {
            storageErr = "Đã lưu mã máy \(committed.value.code), nhưng không thể cập nhật tệp bản nháp (\(error.localizedDescription)). Mã máy đã được lưu an toàn."
        }

        try faultHook?(.afterDraftAssociationBeforeUIDismiss)

        return CheckInEquipmentRegistrationOutcome(
            committedSnapshot: committed.snapshot,
            equipment: committed.value,
            updatedDraft: postDraft,
            draftStorageError: storageErr
        )
    }

    /// Crash-safe unified bulk check-in submission operating directly on `DurableSnapshotCoordinator`
    /// and `CheckInDraftStore`.
    public static func submitDraft(
        _ draft: CheckInDraft,
        allowEquipmentTimeOverlap: Bool = true,
        allowFutureStartToday: Bool = false,
        currentSnapshot: DatabaseSnapshot,
        persistence: DurableSnapshotCoordinator,
        draftStore: CheckInDraftStore,
        now: Date = Date(),
        source: RecordSource = .iosApp,
        faultHook: ((CheckInSubmissionFaultPoint) throws -> Void)? = nil
    ) throws -> CheckInDraftSubmissionOutcome {
        let siteScopeId = draft.siteId
        let today = WorkDate(date: now)
        let nowMin = MinuteFormatter.minuteOfDay(from: now)
        let endOverrides = draft.decodedCustomEndOverrides()

        // Step 0: Prune any worker whose planned sessionId is ALREADY durably committed in currentSnapshot
        let sessionsById = Dictionary(uniqueKeysWithValues: currentSnapshot.sessions.map { ($0.id, $0) })
        var alreadyCommittedWorkers = Set<UUID>()
        var existingUnresolvedByWorker: [UUID: UnresolvedCheckInSubmission] = [:]
        for sub in draft.unresolvedSubmissions {
            if let existing = sessionsById[sub.sessionId], !existing.isDeleted {
                alreadyCommittedWorkers.insert(sub.workerId)
            } else {
                existingUnresolvedByWorker[sub.workerId] = sub
            }
        }

        let targetWorkerIds = draft.selectedWorkerIds.filter { !alreadyCommittedWorkers.contains($0) }
        if targetWorkerIds.isEmpty {
            let cleaned = pruneCommittedWorkers(
                from: draft,
                committedWorkerIds: alreadyCommittedWorkers,
                failedMessagesByWorker: [:],
                now: now
            )
            var didClear = false
            var cleanupErr: String?
            if let cleaned {
                do {
                    try draftStore.save(cleaned)
                } catch {
                    cleanupErr = "Đã lưu chấm công nhưng không thể cập nhật bản nháp: \(error.localizedDescription)"
                }
            } else {
                do {
                    try draftStore.clear(forSiteId: siteScopeId)
                    didClear = true
                } catch {
                    cleanupErr = "Đã lưu chấm công nhưng không thể xóa tệp nháp cũ: \(error.localizedDescription)"
                }
            }
            return CheckInDraftSubmissionOutcome(
                committedSnapshot: currentSnapshot,
                bulkResult: BulkOperationResult(succeededWorkerIds: Array(alreadyCommittedWorkers), failures: []),
                remainingDraft: cleaned,
                didClearDraft: didClear,
                draftStorageError: cleanupErr
            )
        }

        // Step 1: Allocate/reuse deterministic identities and durably persist pre-commit draft FIRST!
        let workersById = Dictionary(uniqueKeysWithValues: currentSnapshot.workers.map { ($0.id, $0) })
        var plannedMap: [UUID: AttendanceService.PlannedSubmissionIdentities] = [:]
        var nextUnresolved: [UnresolvedCheckInSubmission] = draft.unresolvedSubmissions.filter {
            !alreadyCommittedWorkers.contains($0.workerId) && !targetWorkerIds.contains($0.workerId)
        }

        var shiftWindowOverrideByWorker: [UUID: ShiftTimeRange] = [:]
        var futureStartOverrideByWorker: [UUID: Bool] = [:]
        for wid in targetWorkerIds {
            let eqId = draft.equipmentByWorkerId[wid]
            let hasCustomStart = draft.customStartOverrides[wid] != nil
            let effStart: Int = {
                if let custom = draft.customStartOverrides[wid] { return custom }
                if draft.useCurrentTimeForStart && draft.workDate == today { return nowMin }
                return draft.sharedStartMinute
            }()
            let effEnd: Int? = endOverrides.keys.contains(wid) ? (endOverrides[wid] ?? nil) : draft.sharedEndMinute

            // Mixed-draft safety (v2.12.3 Section 10.1):
            // An already-submitted unresolved worker MUST retain its exact original operation IDs,
            // entity IDs, shift-window snapshot, and reviewed authorization even if the operator
            // subsequently acknowledged a new Site shift config for OTHER unsubmitted workers!
            if let prior = existingUnresolvedByWorker[wid],
               prior.workDate == draft.workDate,
               prior.shift == draft.shift,
               prior.startMinute == effStart || (!hasCustomStart && draft.useCurrentTimeForStart),
               prior.endMinute == effEnd,
               prior.equipmentId == eqId,
               prior.siteId == siteScopeId {
                let planned = AttendanceService.PlannedSubmissionIdentities(
                    sessionId: prior.sessionId,
                    assignmentId: prior.assignmentId ?? (eqId != nil ? UUID() : nil),
                    sessionOperationId: prior.sessionOperationId,
                    assignmentOperationId: prior.assignmentOperationId ?? (eqId != nil ? UUID() : nil)
                )
                plannedMap[wid] = planned
                if let pws = prior.shiftWindowStartMinute, let pwe = prior.shiftWindowEndMinute, pwe > pws {
                    shiftWindowOverrideByWorker[wid] = ShiftTimeRange(startMinute: pws, endMinute: pwe)
                }
                futureStartOverrideByWorker[wid] = prior.approvedFutureStartToday
                nextUnresolved.append(prior)
            } else {
                let planned = AttendanceService.PlannedSubmissionIdentities(
                    sessionId: UUID(),
                    assignmentId: eqId != nil ? UUID() : nil,
                    sessionOperationId: UUID(),
                    assignmentOperationId: eqId != nil ? UUID() : nil
                )
                plannedMap[wid] = planned
                if let dws = draft.shiftWindowStartMinute, let dwe = draft.shiftWindowEndMinute, dwe > dws {
                    shiftWindowOverrideByWorker[wid] = ShiftTimeRange(startMinute: dws, endMinute: dwe)
                }
                futureStartOverrideByWorker[wid] = allowFutureStartToday
                nextUnresolved.append(UnresolvedCheckInSubmission(
                    workerId: wid,
                    workerLabel: workersById[wid]?.fullName ?? "Nhân công",
                    sessionId: planned.sessionId,
                    assignmentId: planned.assignmentId,
                    sessionOperationId: planned.sessionOperationId,
                    assignmentOperationId: planned.assignmentOperationId,
                    workDate: draft.workDate,
                    shift: draft.shift,
                    shiftWindowStartMinute: draft.shiftWindowStartMinute,
                    shiftWindowEndMinute: draft.shiftWindowEndMinute,
                    startMinute: effStart,
                    endMinute: effEnd,
                    equipmentId: eqId,
                    siteId: siteScopeId,
                    approvedFutureStartToday: allowFutureStartToday,
                    submittedAt: now
                ))
            }
        }

        var preCommitDraft = draft
        preCommitDraft.selectedWorkerIds.removeAll { alreadyCommittedWorkers.contains($0) }
        preCommitDraft.unresolvedSubmissions = nextUnresolved
        preCommitDraft.updatedAt = now

        do {
            try draftStore.save(preCommitDraft)
        } catch {
            let msg = "Không thể lưu trạng thái gửi bản nháp vào máy (\(error.localizedDescription)). Đã dừng gửi để tránh trùng dữ liệu."
            return CheckInDraftSubmissionOutcome(
                committedSnapshot: currentSnapshot,
                bulkResult: BulkOperationResult(
                    succeededWorkerIds: [],
                    failures: targetWorkerIds.map { ($0, msg) }
                ),
                remainingDraft: draft,
                didClearDraft: false,
                draftStorageError: msg
            )
        }

        try faultHook?(.afterPreCommitDraftSaveBeforeAttendanceCommit)

        // Step 2: Durable atomic attendance + outbox commit via DurableSnapshotCoordinator
        let commitOutcome = try persistence.commitIfChanged(
            current: currentSnapshot,
            shouldPersist: { !$0.succeededWorkerIds.isEmpty }
        ) { candidate -> BulkOperationResult in
            _ = AttendanceService.reconcileStalePreviousDaySessions(in: &candidate, now: now, source: source)
            return AttendanceService.bulkRecordAttendance(
                in: &candidate,
                workerIds: targetWorkerIds,
                workDate: draft.workDate,
                equipmentByWorker: draft.equipmentByWorkerId,
                siteId: siteScopeId,
                shift: draft.shift,
                startMinute: draft.sharedStartMinute,
                useCurrentTimeForStart: draft.workDate == today && draft.useCurrentTimeForStart,
                endMinute: draft.sharedEndMinute,
                startMinuteByWorker: draft.customStartOverrides,
                endMinuteByWorker: endOverrides,
                allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                allowFutureStartToday: allowFutureStartToday,
                allowFutureStartByWorker: futureStartOverrideByWorker,
                shiftWindowOverrideByWorker: shiftWindowOverrideByWorker,
                plannedIdentitiesByWorker: plannedMap,
                now: now,
                source: source
            )
        }

        try faultHook?(.afterAttendanceCommitBeforeDraftCleanup)

        // Step 3: Post-commit draft reconciliation & cleanup (never discards committedSnapshot on storage error)
        let allCommitted = alreadyCommittedWorkers.union(commitOutcome.value.succeededWorkerIds)
        let failedMessages = Dictionary(
            commitOutcome.value.failures.map { ($0.workerId, $0.message) },
            uniquingKeysWith: { first, _ in first }
        )
        let failedWorkerIds = Set(failedMessages.keys)

        let remaining = pruneCommittedWorkers(
            from: preCommitDraft,
            committedWorkerIds: allCommitted,
            rejectedUnresolvedWorkerIds: failedWorkerIds,
            failedMessagesByWorker: failedMessages,
            workersById: workersById,
            now: now
        )

        var didClear = false
        var cleanupErr: String?
        if let remaining {
            do {
                try draftStore.save(remaining)
            } catch {
                cleanupErr = "Đã lưu chấm công nhưng không thể cập nhật bản nháp: \(error.localizedDescription)"
            }
        } else {
            do {
                try draftStore.clear(forSiteId: siteScopeId)
                didClear = true
            } catch {
                cleanupErr = "Đã lưu chấm công nhưng không thể xóa tệp nháp cũ: \(error.localizedDescription)"
            }
        }

        try faultHook?(.afterDraftCleanupBeforeUIDismiss)

        let combinedSucceeded = Array(alreadyCommittedWorkers) + commitOutcome.value.succeededWorkerIds
        let finalBulk = BulkOperationResult(
            succeededWorkerIds: combinedSucceeded,
            failures: commitOutcome.value.failures,
            equipmentOverlapConflictWorkerIds: commitOutcome.value.equipmentOverlapConflictWorkerIds
        )
        return CheckInDraftSubmissionOutcome(
            committedSnapshot: commitOutcome.snapshot,
            bulkResult: finalBulk,
            remainingDraft: remaining,
            didClearDraft: didClear,
            draftStorageError: cleanupErr
        )
    }

    /// Crash-safe explicit equipment transfer initiated from inside `Vào ca`.
    /// Post-commit draft cleanup failures NEVER throw away `committedSnapshot`; instead the outcome
    /// carries both the committed snapshot and `draftStorageError` so `AppStore.db` stays in sync with disk.
    public static func transferEquipmentInDraft(
        _ draft: CheckInDraft,
        equipmentId: UUID,
        targetWorkerId: UUID,
        startTime: Date?,
        allowEquipmentTimeOverlap: Bool = true,
        allowFutureStartToday: Bool = false,
        currentSnapshot: DatabaseSnapshot,
        persistence: DurableSnapshotCoordinator,
        draftStore: CheckInDraftStore,
        now: Date = Date(),
        source: RecordSource = .iosApp,
        faultHook: ((CheckInSubmissionFaultPoint) throws -> Void)? = nil
    ) throws -> CheckInEquipmentTransferOutcome {
        let siteScopeId = draft.siteId
        let today = WorkDate(date: now)
        let startMin = startTime.map { MinuteFormatter.minuteOfDay(from: $0) } ?? MinuteFormatter.minuteOfDay(from: now)
        let workersById = Dictionary(uniqueKeysWithValues: currentSnapshot.workers.map { ($0.id, $0) })

        let prior = draft.unresolvedSubmissions.first(where: { $0.workerId == targetWorkerId && $0.equipmentId == equipmentId })

        let committedSnapshot: DatabaseSnapshot
        let committedSession: AttendanceSession
        var workingDraft = draft

        // Step 0: Idempotent short-circuit if this exact transfer session is already durably committed
        if let prior,
           let existingSession = currentSnapshot.sessions.first(where: { $0.id == prior.sessionId && !$0.isDeleted }) {
            committedSnapshot = currentSnapshot
            committedSession = existingSession
        } else {
            // Execution-path guard (v2.11.4): NEVER allow a stale picker, changed individual hours,
            // historical date, or future scheduled checkout to silently convert into an active transfer.
            let endOverrides = draft.decodedCustomEndOverrides()
            let effectiveCtx = EquipmentPickerAttendanceContext.resolveForDraftWorker(
                workerId: targetWorkerId,
                workDate: draft.workDate,
                sharedStartMinute: draft.sharedStartMinute,
                useCurrentTimeForStart: draft.useCurrentTimeForStart,
                sharedEndMinute: draft.sharedEndMinute,
                customStartOverrides: draft.customStartOverrides,
                customEndOverrides: endOverrides,
                supportsActiveTransfer: true,
                now: now
            )
            let canTransferForContext = effectiveCtx.isEffectiveActive || (draft.shift != nil && effectiveCtx.isEffectiveScheduledFuture)
            guard canTransferForContext else {
                if !effectiveCtx.isToday {
                    throw DomainError.invalidInput(
                        "Không thể chuyển máy đang sử dụng cho ngày cũ (\(draft.workDate.displayDDMMYYYY)). Hãy chọn mã máy trực tiếp cho phiên đã hoàn tất."
                    )
                }
                throw DomainError.invalidInput(
                    "Không thể chuyển máy đang sử dụng khi phiên này đã có giờ ra cụ thể. Hãy chọn mã máy trực tiếp cho phiên đã hoàn tất hoặc xóa giờ ra riêng để vào ca đang làm."
                )
            }
            let transferScheduledEnd: Int? = (draft.shift != nil && effectiveCtx.isEffectiveScheduledFuture)
                ? effectiveCtx.effectiveEndMinute
                : nil

            let matchedPrior = (prior?.shift == draft.shift
                && prior?.shiftWindowStartMinute == draft.shiftWindowStartMinute
                && prior?.shiftWindowEndMinute == draft.shiftWindowEndMinute
                && prior?.endMinute == transferScheduledEnd) ? prior : nil
            let planned = AttendanceService.PlannedSubmissionIdentities(
                sessionId: matchedPrior?.sessionId ?? UUID(),
                assignmentId: matchedPrior?.assignmentId ?? UUID(),
                sessionOperationId: matchedPrior?.sessionOperationId ?? UUID(),
                assignmentOperationId: matchedPrior?.assignmentOperationId ?? UUID()
            )

            workingDraft.unresolvedSubmissions.removeAll { $0.workerId == targetWorkerId }
            workingDraft.unresolvedSubmissions.append(UnresolvedCheckInSubmission(
                workerId: targetWorkerId,
                workerLabel: workersById[targetWorkerId]?.fullName ?? "Nhân công",
                sessionId: planned.sessionId,
                assignmentId: planned.assignmentId,
                sessionOperationId: planned.sessionOperationId,
                assignmentOperationId: planned.assignmentOperationId,
                workDate: today,
                shift: draft.shift,
                shiftWindowStartMinute: draft.shiftWindowStartMinute,
                shiftWindowEndMinute: draft.shiftWindowEndMinute,
                startMinute: startMin,
                endMinute: transferScheduledEnd,
                equipmentId: equipmentId,
                siteId: siteScopeId,
                approvedFutureStartToday: allowFutureStartToday,
                submittedAt: now
            ))
            workingDraft.updatedAt = now

            // Mandatory pre-commit draft persistence gate: failure here aborts BEFORE DB commit!
            try draftStore.save(workingDraft)

            try faultHook?(.afterPreCommitDraftSaveBeforeAttendanceCommit)

            // Step 2: Durable database commit
            let committed = try persistence.commit(current: currentSnapshot) { candidate -> AttendanceSession in
                try AttendanceService.transferActiveEquipment(
                    in: &candidate,
                    equipmentId: equipmentId,
                    toWorkerId: targetWorkerId,
                    siteId: siteScopeId,
                    shift: draft.shift,
                    scheduledEndMinute: transferScheduledEnd,
                    notes: "",
                    startTime: startTime,
                    allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                    allowFutureStartToday: allowFutureStartToday,
                    plannedIdentities: planned,
                    now: now,
                    source: source
                )
            }
            committedSnapshot = committed.snapshot
            committedSession = committed.value

            try faultHook?(.afterAttendanceCommitBeforeDraftCleanup)
        }

        // Step 3: Post-commit draft cleanup — NEVER throw after the DB commit succeeded!
        let remaining = pruneCommittedWorkers(
            from: workingDraft,
            committedWorkerIds: [targetWorkerId],
            failedMessagesByWorker: [:],
            now: now
        )
        var didClear = false
        var cleanupErr: String?
        if let remaining {
            do {
                try draftStore.save(remaining)
            } catch {
                cleanupErr = "Đã chuyển máy và vào ca thành công, nhưng không thể cập nhật tệp bản nháp (\(error.localizedDescription)). Dữ liệu chấm công đã được lưu an toàn."
            }
        } else {
            do {
                try draftStore.clear(forSiteId: siteScopeId)
                didClear = true
            } catch {
                cleanupErr = "Đã chuyển máy và vào ca thành công, nhưng không thể xóa tệp bản nháp cũ (\(error.localizedDescription)). Dữ liệu chấm công đã được lưu an toàn."
            }
        }

        try faultHook?(.afterDraftCleanupBeforeUIDismiss)
        return CheckInEquipmentTransferOutcome(
            committedSnapshot: committedSnapshot,
            session: committedSession,
            remainingDraft: remaining,
            didClearDraft: didClear,
            draftStorageError: cleanupErr
        )
    }

    // MARK: - Shared Pure Helpers

    private static func applyCommittedWorkerRegistration(
        _ op: PendingDraftDirectoryOperation,
        worker: Worker,
        to draft: inout CheckInDraft,
        against db: DatabaseSnapshot,
        now: Date
    ) {
        let today = WorkDate(date: now)
        let effectiveEnd: Int? = op.intendedUseCustomTime ? op.intendedCustomEndMinute : draft.sharedEndMinute
        let isActiveEntry = (draft.workDate == today && effectiveEnd == nil)
        let workerAlreadyActiveToday = db.sessions.contains {
            !$0.isDeleted && $0.workerId == worker.id && $0.state == .active && $0.workDate >= today && $0.effectiveShiftDate >= today
        }

        draft.workerSearchQuery = ""
        draft.recentlyCreatedWorkerIds.removeAll { $0 == worker.id }
        draft.recentlyCreatedWorkerIds.insert(worker.id, at: 0)

        if !isActiveEntry || !workerAlreadyActiveToday {
            if !draft.selectedWorkerIds.contains(worker.id) {
                draft.selectedWorkerIds.append(worker.id)
            }
            if let eqId = op.intendedEquipmentId {
                draft.equipmentByWorkerId[worker.id] = eqId
            }
            if op.intendedUseCustomTime {
                if let customStart = op.intendedCustomStartMinute {
                    draft.customStartOverrides[worker.id] = customStart
                }
                var endMap = draft.decodedCustomEndOverrides()
                endMap[worker.id] = op.intendedCustomEndMinute
                draft.setCustomEndOverrides(endMap)
            }
        }

        draft.nestedNewWorker = NestedNewWorkerDraft(isOpen: op.keepAdding)
    }

    private static func applyCommittedEquipmentRegistration(
        _ op: PendingDraftDirectoryOperation,
        equipment: Equipment,
        to draft: inout CheckInDraft,
        now: Date
    ) {
        if op.targetsNestedNewWorker {
            draft.nestedNewWorker.equipmentId = equipment.id
        } else if let wid = op.targetWorkerId {
            if !draft.selectedWorkerIds.contains(wid) {
                draft.selectedWorkerIds.append(wid)
            }
            draft.equipmentByWorkerId[wid] = equipment.id
        }
        draft.nestedEquipment = NestedEquipmentDraft()
        draft.updatedAt = now
    }

    private static func pruneCommittedWorkers(
        from draft: CheckInDraft,
        committedWorkerIds: Set<UUID>,
        rejectedUnresolvedWorkerIds: Set<UUID> = [],
        failedMessagesByWorker: [UUID: String],
        workersById: [UUID: Worker] = [:],
        now: Date
    ) -> CheckInDraft? {
        var next = draft
        next.selectedWorkerIds.removeAll { committedWorkerIds.contains($0) }
        for wid in committedWorkerIds {
            next.equipmentByWorkerId.removeValue(forKey: wid)
            next.customStartOverrides.removeValue(forKey: wid)
            next.customEndOverrideKeys.removeAll { $0 == wid }
            next.customEndOverrideMinutes.removeValue(forKey: wid)
            next.approvedFutureStartWorkerIds.removeAll { $0 == wid }
        }
        next.unresolvedSubmissions.removeAll {
            committedWorkerIds.contains($0.workerId) || rejectedUnresolvedWorkerIds.contains($0.workerId)
        }
        if !failedMessagesByWorker.isEmpty {
            next.validationMessage = failedMessagesByWorker
                .sorted { $0.key.uuidString < $1.key.uuidString }
                .map { pair in
                    let name = workersById[pair.key]?.fullName ?? "Nhân công"
                    return "\(name): \(pair.value)"
                }
                .joined(separator: "\n")
        } else {
            next.validationMessage = nil
        }
        next.updatedAt = now

        let hasMeaningfulRemaining =
            !next.selectedWorkerIds.isEmpty ||
            !next.unresolvedSubmissions.isEmpty ||
            !next.pendingDirectoryOperations.isEmpty ||
            next.nestedNewWorker.hasContent ||
            next.nestedNewWorker.isOpen ||
            next.nestedEquipment.hasContent
        return hasMeaningfulRemaining ? next : nil
    }
}
