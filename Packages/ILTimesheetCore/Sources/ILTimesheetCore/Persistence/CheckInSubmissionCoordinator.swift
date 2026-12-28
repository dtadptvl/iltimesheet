import Foundation

/// Deterministic fault-injection hooks for exercising crash recovery on the REAL production
/// check-in submission path (used by unit & crash-recovery tests; `nil` in production).
public enum CheckInSubmissionFaultPoint: Sendable, Equatable {
    case afterPreCommitDraftSaveBeforeAttendanceCommit
    case afterAttendanceCommitBeforeDraftCleanup
    case afterDraftCleanupBeforeUIDismiss
}

public struct CheckInDraftReconcileOutcome: Sendable, Equatable {
    public let draft: CheckInDraft?
    public let confirmedSyncedWorkerIds: [UUID]
    public let committedLocalAwaitingSyncWorkerIds: [UUID]
    public let syncConflictMessagesByWorkerId: [UUID: String]
    public let uncommittedInterruptedWorkerIds: [UUID]
    public let didMutateDisk: Bool

    public init(
        draft: CheckInDraft?,
        confirmedSyncedWorkerIds: [UUID] = [],
        committedLocalAwaitingSyncWorkerIds: [UUID] = [],
        syncConflictMessagesByWorkerId: [UUID: String] = [:],
        uncommittedInterruptedWorkerIds: [UUID] = [],
        didMutateDisk: Bool = false
    ) {
        self.draft = draft
        self.confirmedSyncedWorkerIds = confirmedSyncedWorkerIds
        self.committedLocalAwaitingSyncWorkerIds = committedLocalAwaitingSyncWorkerIds
        self.syncConflictMessagesByWorkerId = syncConflictMessagesByWorkerId
        self.uncommittedInterruptedWorkerIds = uncommittedInterruptedWorkerIds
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

/// Crash-safe, idempotent native check-in submission & draft recovery coordinator.
///
/// Protocol:
/// 1. Reconcile any previously unresolved submissions against `currentSnapshot` so already-committed
///    local/outbox/synced sessions are NEVER re-submitted.
/// 2. Persist pre-planned stable identities (`sessionId`, `assignmentId`, `sessionOperationId`,
///    `assignmentOperationId`) into `CheckInDraftStore` BEFORE mutating `DatabaseSnapshot`.
///    If pre-commit draft persistence fails, abort immediately with zero local mutations.
/// 3. Commit attendance + outbox durably through `DurableSnapshotCoordinator` using those exact IDs.
/// 4. Reconcile the draft against the newly committed snapshot, removing committed workers,
///    retaining any failed workers with their original selections, and clearing or saving the draft.
/// 5. On app launch / foreground / sync merge, `reconcilePersistedDraft` inspects `db.sessions`,
///    `db.pendingMutations`, and `db.syncConflicts` so crashes at ANY step recover cleanly with
///    zero duplicate attendance, zero missing outbox operations, and zero stale ghost drafts.
public enum CheckInSubmissionCoordinator {
    /// Reconciles an on-disk check-in draft for `siteId` against `db` (distinguishing unsubmitted work,
    /// locally committed outbox-pending records, confirmed server-synced records, sync conflicts, and
    /// interrupted pre-commit submissions) and updates or clears disk state accordingly.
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

        for sub in loaded.unresolvedSubmissions {
            if let existing = sessionsById[sub.sessionId], !existing.isDeleted {
                // Durably committed locally! Distinguish pending-outbox vs already synced.
                if pendingSessionIds.contains(sub.sessionId) {
                    committedAwaitingSync.append(sub.workerId)
                } else {
                    confirmedSynced.append(sub.workerId)
                }
                workersToRemoveFromDraft.insert(sub.workerId)
                didChangeDraft = true
            } else if let conflict = conflictsByEntityId[sub.sessionId] {
                conflictMessages[sub.workerId] = conflict.remoteDescription.isEmpty ? conflict.title : conflict.remoteDescription
                // Keep worker selected for correction/retry, but drop rejected unresolved record
                didChangeDraft = true
            } else {
                // Interrupted AFTER pre-commit draft save, BEFORE durable attendance commit!
                // Retain original planned IDs intact so retrying or resuming uses the exact same identities.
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

        // If all submitted workers are now durably committed and no other meaningful user work remains,
        // clear the draft file cleanly (never leave a stale ghost draft!).
        let hasRemainingWork =
            !updated.selectedWorkerIds.isEmpty ||
            !updated.unresolvedSubmissions.isEmpty ||
            updated.nestedNewWorker.hasContent ||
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
            didMutateDisk: didChangeDraft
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
            // Everything in this submission was already committed before a previous crash!
            let cleaned = pruneCommittedWorkers(
                from: draft,
                committedWorkerIds: alreadyCommittedWorkers,
                failedMessagesByWorker: [:],
                now: now
            )
            if let cleaned {
                try draftStore.save(cleaned)
                return CheckInDraftSubmissionOutcome(
                    committedSnapshot: currentSnapshot,
                    bulkResult: BulkOperationResult(succeededWorkerIds: Array(alreadyCommittedWorkers), failures: []),
                    remainingDraft: cleaned,
                    didClearDraft: false
                )
            } else {
                try draftStore.clear(forSiteId: siteScopeId)
                return CheckInDraftSubmissionOutcome(
                    committedSnapshot: currentSnapshot,
                    bulkResult: BulkOperationResult(succeededWorkerIds: Array(alreadyCommittedWorkers), failures: []),
                    remainingDraft: nil,
                    didClearDraft: true
                )
            }
        }

        // Step 1: Allocate/reuse deterministic identities and durably persist pre-commit draft FIRST!
        let workersById = Dictionary(uniqueKeysWithValues: currentSnapshot.workers.map { ($0.id, $0) })
        var plannedMap: [UUID: AttendanceService.PlannedSubmissionIdentities] = [:]
        var nextUnresolved: [UnresolvedCheckInSubmission] = draft.unresolvedSubmissions.filter {
            !alreadyCommittedWorkers.contains($0.workerId) && !targetWorkerIds.contains($0.workerId)
        }

        for wid in targetWorkerIds {
            let eqId = draft.equipmentByWorkerId[wid]
            let hasCustomStart = draft.customStartOverrides[wid] != nil
            let effStart: Int = {
                if let custom = draft.customStartOverrides[wid] { return custom }
                if draft.useCurrentTimeForStart && draft.workDate == today { return nowMin }
                return draft.sharedStartMinute
            }()
            let effEnd: Int? = endOverrides.keys.contains(wid) ? (endOverrides[wid] ?? nil) : draft.sharedEndMinute

            // Reuse original planned IDs if retrying an interrupted pre-commit submission for the same intent
            let planned: AttendanceService.PlannedSubmissionIdentities
            if let prior = existingUnresolvedByWorker[wid],
               prior.workDate == draft.workDate,
               prior.startMinute == effStart || (!hasCustomStart && draft.useCurrentTimeForStart),
               prior.endMinute == effEnd,
               prior.equipmentId == eqId,
               prior.siteId == siteScopeId {
                planned = AttendanceService.PlannedSubmissionIdentities(
                    sessionId: prior.sessionId,
                    assignmentId: prior.assignmentId ?? (eqId != nil ? UUID() : nil),
                    sessionOperationId: prior.sessionOperationId,
                    assignmentOperationId: prior.assignmentOperationId ?? (eqId != nil ? UUID() : nil)
                )
            } else {
                planned = AttendanceService.PlannedSubmissionIdentities(
                    sessionId: UUID(),
                    assignmentId: eqId != nil ? UUID() : nil,
                    sessionOperationId: UUID(),
                    assignmentOperationId: eqId != nil ? UUID() : nil
                )
            }
            plannedMap[wid] = planned
            nextUnresolved.append(UnresolvedCheckInSubmission(
                workerId: wid,
                workerLabel: workersById[wid]?.fullName ?? "Nhân công",
                sessionId: planned.sessionId,
                assignmentId: planned.assignmentId,
                sessionOperationId: planned.sessionOperationId,
                assignmentOperationId: planned.assignmentOperationId,
                workDate: draft.workDate,
                startMinute: effStart,
                endMinute: effEnd,
                equipmentId: eqId,
                siteId: siteScopeId,
                approvedFutureStartToday: allowFutureStartToday,
                submittedAt: now
            ))
        }

        var preCommitDraft = draft
        preCommitDraft.selectedWorkerIds.removeAll { alreadyCommittedWorkers.contains($0) }
        preCommitDraft.unresolvedSubmissions = nextUnresolved
        preCommitDraft.updatedAt = now

        // Mandatory pre-commit durability gate: if saving pre-commit intent fails, DO NOT commit!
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

        // Fault point 1: crash AFTER pre-commit draft save, BEFORE attendance persistence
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
                shift: nil,
                startMinute: draft.sharedStartMinute,
                useCurrentTimeForStart: draft.workDate == today && draft.useCurrentTimeForStart,
                endMinute: draft.sharedEndMinute,
                startMinuteByWorker: draft.customStartOverrides,
                endMinuteByWorker: endOverrides,
                allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                allowFutureStartToday: allowFutureStartToday,
                plannedIdentitiesByWorker: plannedMap,
                now: now,
                source: source
            )
        }

        // Fault point 2: crash IMMEDIATELY AFTER durable attendance + outbox commit, BEFORE draft cleanup
        try faultHook?(.afterAttendanceCommitBeforeDraftCleanup)

        // Step 3: Post-commit draft reconciliation & cleanup
        let allCommitted = alreadyCommittedWorkers.union(commitOutcome.value.succeededWorkerIds)
        let failedMessages = Dictionary(
            commitOutcome.value.failures.map { ($0.workerId, $0.message) },
            uniquingKeysWith: { first, _ in first }
        )
        let failedWorkerIds = Set(failedMessages.keys)

        // Remove committed workers from draft; remove failed workers' unresolved records (authoritatively
        // rejected locally) while retaining their draft selections & showing their exact failure messages.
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

        // Fault point 3: crash AFTER draft cleanup, BEFORE UI dismisses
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
    ) throws -> (snapshot: DatabaseSnapshot, session: AttendanceSession, remainingDraft: CheckInDraft?, didClearDraft: Bool) {
        let siteScopeId = draft.siteId
        let today = WorkDate(date: now)
        let startMin = startTime.map { MinuteFormatter.minuteOfDay(from: $0) } ?? MinuteFormatter.minuteOfDay(from: now)
        let workersById = Dictionary(uniqueKeysWithValues: currentSnapshot.workers.map { ($0.id, $0) })

        let prior = draft.unresolvedSubmissions.first(where: { $0.workerId == targetWorkerId && $0.equipmentId == equipmentId })
        let planned = AttendanceService.PlannedSubmissionIdentities(
            sessionId: prior?.sessionId ?? UUID(),
            assignmentId: prior?.assignmentId ?? UUID(),
            sessionOperationId: prior?.sessionOperationId ?? UUID(),
            assignmentOperationId: prior?.assignmentOperationId ?? UUID()
        )

        var preCommitDraft = draft
        preCommitDraft.unresolvedSubmissions.removeAll { $0.workerId == targetWorkerId }
        preCommitDraft.unresolvedSubmissions.append(UnresolvedCheckInSubmission(
            workerId: targetWorkerId,
            workerLabel: workersById[targetWorkerId]?.fullName ?? "Nhân công",
            sessionId: planned.sessionId,
            assignmentId: planned.assignmentId,
            sessionOperationId: planned.sessionOperationId,
            assignmentOperationId: planned.assignmentOperationId,
            workDate: today,
            startMinute: startMin,
            endMinute: nil,
            equipmentId: equipmentId,
            siteId: siteScopeId,
            approvedFutureStartToday: allowFutureStartToday,
            submittedAt: now
        ))
        preCommitDraft.updatedAt = now
        try draftStore.save(preCommitDraft)

        try faultHook?(.afterPreCommitDraftSaveBeforeAttendanceCommit)

        let committed = try persistence.commit(current: currentSnapshot) { candidate -> AttendanceSession in
            try AttendanceService.transferActiveEquipment(
                in: &candidate,
                equipmentId: equipmentId,
                toWorkerId: targetWorkerId,
                siteId: siteScopeId,
                shift: nil,
                notes: "",
                startTime: startTime,
                allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                allowFutureStartToday: allowFutureStartToday,
                plannedIdentities: planned,
                now: now,
                source: source
            )
        }

        try faultHook?(.afterAttendanceCommitBeforeDraftCleanup)

        let remaining = pruneCommittedWorkers(
            from: preCommitDraft,
            committedWorkerIds: [targetWorkerId],
            failedMessagesByWorker: [:],
            now: now
        )
        let didClear: Bool
        if let remaining {
            try draftStore.save(remaining)
            didClear = false
        } else {
            try draftStore.clear(forSiteId: siteScopeId)
            didClear = true
        }

        try faultHook?(.afterDraftCleanupBeforeUIDismiss)
        return (committed.snapshot, committed.value, remaining, didClear)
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
            next.nestedNewWorker.hasContent ||
            next.nestedEquipment.hasContent
        return hasMeaningfulRemaining ? next : nil
    }
}
