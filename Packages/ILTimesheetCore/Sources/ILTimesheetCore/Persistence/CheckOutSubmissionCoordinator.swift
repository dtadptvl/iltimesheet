import Foundation

/// Deterministic fault-injection hooks for exercising crash recovery on the REAL production
/// checkout submission path (used by unit & crash-recovery tests; `nil` in production).
public enum CheckOutSubmissionFaultPoint: Sendable, Equatable {
    case afterPreCommitDraftSaveBeforeCheckoutCommit
    case afterCheckoutCommitBeforeDraftCleanup
    case afterDraftCleanupBeforeUIDismiss
}

public struct CheckOutDraftReconcileOutcome: Sendable, Equatable {
    public let draft: CheckOutDraft?
    public let confirmedSyncedSessionIds: [UUID]
    public let committedLocalAwaitingSyncSessionIds: [UUID]
    public let externallyCompletedSessionIds: [UUID]
    public let syncConflictMessagesBySessionId: [UUID: String]
    public let uncommittedInterruptedSessionIds: [UUID]
    public let conflicts: [CheckOutDraftConflict]
    public let didMutateDisk: Bool

    public init(
        draft: CheckOutDraft?,
        confirmedSyncedSessionIds: [UUID] = [],
        committedLocalAwaitingSyncSessionIds: [UUID] = [],
        externallyCompletedSessionIds: [UUID] = [],
        syncConflictMessagesBySessionId: [UUID: String] = [:],
        uncommittedInterruptedSessionIds: [UUID] = [],
        conflicts: [CheckOutDraftConflict] = [],
        didMutateDisk: Bool = false
    ) {
        self.draft = draft
        self.confirmedSyncedSessionIds = confirmedSyncedSessionIds
        self.committedLocalAwaitingSyncSessionIds = committedLocalAwaitingSyncSessionIds
        self.externallyCompletedSessionIds = externallyCompletedSessionIds
        self.syncConflictMessagesBySessionId = syncConflictMessagesBySessionId
        self.uncommittedInterruptedSessionIds = uncommittedInterruptedSessionIds
        self.conflicts = conflicts
        self.didMutateDisk = didMutateDisk
    }
}

public struct CheckOutSessionFailure: Sendable, Equatable, Identifiable {
    public let sessionId: UUID
    public let workerId: UUID?
    public let label: String
    public let message: String

    public var id: UUID { sessionId }

    public init(sessionId: UUID, workerId: UUID?, label: String, message: String) {
        self.sessionId = sessionId
        self.workerId = workerId
        self.label = label
        self.message = message
    }
}

public struct CheckOutDraftSubmissionOutcome: Sendable {
    public let committedSnapshot: DatabaseSnapshot
    public let succeededSessionIds: [UUID]
    public let failures: [CheckOutSessionFailure]
    public let remainingDraft: CheckOutDraft?
    public let didClearDraft: Bool
    public let draftStorageError: String?

    public init(
        committedSnapshot: DatabaseSnapshot,
        succeededSessionIds: [UUID],
        failures: [CheckOutSessionFailure],
        remainingDraft: CheckOutDraft?,
        didClearDraft: Bool,
        draftStorageError: String? = nil
    ) {
        self.committedSnapshot = committedSnapshot
        self.succeededSessionIds = succeededSessionIds
        self.failures = failures
        self.remainingDraft = remainingDraft
        self.didClearDraft = didClearDraft
        self.draftStorageError = draftStorageError
    }
}

/// Crash-safe, session-specific, idempotent native checkout submission coordinator.
///
/// Protocol:
/// 1. Persist pre-planned stable `sessionOperationId`, `assignmentOperationId`, and frozen `targetEndMinute`
///    into `CheckOutDraftStore` BEFORE mutating `DatabaseSnapshot`.
///    If pre-commit draft persistence fails, abort cleanly with zero DB mutations.
/// 2. Commit each selected `sessionId` (never closing a newer session for the same worker) durably
///    through `DurableSnapshotCoordinator` using exact planned operation IDs and partial-success isolation.
/// 3. Update or clear the checkout draft inside `do / catch`. If post-commit draft save/clear fails,
///    ALWAYS return `committedSnapshot` alongside `draftStorageError` so `AppStore.db` never falls behind
///    disk and subsequent unrelated mutations never overwrite committed checkout data.
/// 4. On launch, foreground, sync merge, or sheet open, `reconcilePersistedDraft` accurately distinguishes
///    unsubmitted work, locally committed outbox-pending checkouts, confirmed server-synced checkouts,
///    externally completed/changed sessions, sync conflicts, and interrupted pre-commit submissions.
public enum CheckOutSubmissionCoordinator {
    @discardableResult
    public static func reconcilePersistedDraft(
        siteId: UUID?,
        against db: DatabaseSnapshot,
        draftStore: CheckOutDraftStore,
        now: Date = Date()
    ) -> CheckOutDraftReconcileOutcome {
        guard let loaded = draftStore.load(forSiteId: siteId) else {
            return CheckOutDraftReconcileOutcome(draft: nil)
        }

        var updated = loaded
        var confirmedSynced: [UUID] = []
        var committedAwaitingSync: [UUID] = []
        var externallyCompleted: [UUID] = []
        var conflictMessages: [UUID: String] = [:]
        var uncommittedInterrupted: [UUID] = []

        let sessionsById = Dictionary(uniqueKeysWithValues: db.sessions.map { ($0.id, $0) })
        let pendingSessionMutations = Dictionary(
            db.pendingMutations
                .filter { $0.entity == .session }
                .map { ($0.entityId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let conflictsBySessionId = Dictionary(
            db.conflicts
                .filter { $0.entity == .session }
                .map { ($0.entityId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        var survivingUnresolved: [UnresolvedCheckOutSubmission] = []
        var sessionsToPruneFromDraft = Set<UUID>()
        var didChangeDraft = false

        // 1. Reconcile unresolved checkout submissions against durable local DB + outbox + conflicts
        for sub in loaded.unresolvedSubmissions {
            if let syncConflict = conflictsBySessionId[sub.sessionId] {
                let desc = syncConflict.remoteDescription.isEmpty ? syncConflict.title : syncConflict.remoteDescription
                conflictMessages[sub.sessionId] = desc
                updated.failedMessagesBySessionId[sub.sessionId] = desc
                survivingUnresolved.append(sub)
                continue
            }

            guard let session = sessionsById[sub.sessionId], !session.isDeleted else {
                // Deleted remotely — stop retrying automatically, retain visible failure context
                let msg = "Phiên của \(sub.workerLabel) đã bị xóa."
                updated.failedMessagesBySessionId[sub.sessionId] = msg
                didChangeDraft = true
                continue
            }

            switch session.state {
            case .completed:
                let hasPendingOurOp = pendingSessionMutations[sub.sessionId]?.operationId == sub.sessionOperationId
                let hasPendingAnySessionOp = pendingSessionMutations[sub.sessionId] != nil
                let matchesOurTarget = session.endMinute == sub.targetEndMinute && session.revision > sub.baseRevision

                if hasPendingOurOp || (hasPendingAnySessionOp && session.endMinute == sub.targetEndMinute) {
                    committedAwaitingSync.append(sub.sessionId)
                    sessionsToPruneFromDraft.insert(sub.sessionId)
                    didChangeDraft = true
                } else if matchesOurTarget {
                    confirmedSynced.append(sub.sessionId)
                    sessionsToPruneFromDraft.insert(sub.sessionId)
                    didChangeDraft = true
                } else {
                    // Independently completed by another device with different checkout time!
                    externallyCompleted.append(sub.sessionId)
                    sessionsToPruneFromDraft.insert(sub.sessionId)
                    let endText = session.endMinute.map { MinuteFormatter.formatWallClockVietnamese($0) } ?? "?"
                    updated.failedMessagesBySessionId[sub.sessionId] =
                        "Phiên của \(sub.workerLabel) đã được thiết bị khác chốt giờ lúc \(endText)."
                    didChangeDraft = true
                }

            case .incomplete:
                // Rolled over (no-overnight-work): do NOT retry active checkout; clear from unresolved
                // and keep clear guidance without fabricating hours
                sessionsToPruneFromDraft.insert(sub.sessionId)
                updated.failedMessagesBySessionId[sub.sessionId] =
                    "Phiên của \(sub.workerLabel) đã chuyển sang Chưa chốt giờ. Hãy bổ sung giờ ra trong Chi tiết chấm công."
                didChangeDraft = true

            case .active:
                // Interrupted before durable local commit — keep EXACT original operation IDs & frozen targetEndMinute!
                uncommittedInterrupted.append(sub.sessionId)
                survivingUnresolved.append(sub)
                if !updated.selectedSessionIds.contains(sub.sessionId) {
                    updated.selectedSessionIds.append(sub.sessionId)
                    didChangeDraft = true
                }
                if updated.customEndOverridesBySessionId[sub.sessionId] == nil {
                    updated.customEndOverridesBySessionId[sub.sessionId] = sub.targetEndMinute
                    didChangeDraft = true
                }
            }
        }

        if !sessionsToPruneFromDraft.isEmpty {
            updated.selectedSessionIds.removeAll { sessionsToPruneFromDraft.contains($0) }
            for sid in sessionsToPruneFromDraft {
                updated.customEndOverridesBySessionId.removeValue(forKey: sid)
                if !externallyCompleted.contains(sid) && updated.failedMessagesBySessionId[sid] == nil {
                    updated.sessionContextBySessionId.removeValue(forKey: sid)
                }
            }
        }
        updated.unresolvedSubmissions = survivingUnresolved

        // 2. Revalidate remaining draft against authoritative DB
        let reval = CheckOutDraftStore.revalidate(draft: updated, against: db, now: now)
        if !reval.externallyCompletedSessionIds.isEmpty {
            for sid in reval.externallyCompletedSessionIds where !externallyCompleted.contains(sid) {
                externallyCompleted.append(sid)
            }
        }

        // Remove ordinary (non-unresolved) sessions that are already externally completed or deleted ONLY
        // if no conflict notice is needed — actually keep their conflict message visible on `updated.validationMessage`
        // while pruning dead selections so the operator never accidentally attempts to close them again.
        let nonUnresolvedDead = Set(reval.externallyCompletedSessionIds + reval.unavailableSessionIds)
            .subtracting(Set(survivingUnresolved.map(\.sessionId)))
        if !nonUnresolvedDead.isEmpty && !updated.selectedSessionIds.isEmpty {
            let beforeCount = updated.selectedSessionIds.count
            updated.selectedSessionIds.removeAll { nonUnresolvedDead.contains($0) }
            for sid in nonUnresolvedDead {
                updated.customEndOverridesBySessionId.removeValue(forKey: sid)
            }
            if updated.selectedSessionIds.count != beforeCount {
                didChangeDraft = true
            }
        }

        if !reval.conflicts.isEmpty {
            let summary = reval.conflicts.map(\.message).joined(separator: "\n")
            if updated.validationMessage != summary {
                updated.validationMessage = summary
                didChangeDraft = true
            }
        } else if !conflictMessages.isEmpty {
            updated.validationMessage = conflictMessages.values.joined(separator: "\n")
            didChangeDraft = true
        }

        // If every session in the draft has been confirmed/pruned and no meaningful work or conflict remains, clear disk
        if !updated.hasMeaningfulChanges && updated.failedMessagesBySessionId.isEmpty {
            if didChangeDraft {
                try? draftStore.clear(forSiteId: siteId)
            }
            return CheckOutDraftReconcileOutcome(
                draft: nil,
                confirmedSyncedSessionIds: confirmedSynced,
                committedLocalAwaitingSyncSessionIds: committedAwaitingSync,
                externallyCompletedSessionIds: externallyCompleted,
                syncConflictMessagesBySessionId: conflictMessages,
                uncommittedInterruptedSessionIds: uncommittedInterrupted,
                conflicts: reval.conflicts,
                didMutateDisk: didChangeDraft
            )
        }

        if didChangeDraft {
            updated.updatedAt = now
            try? draftStore.save(updated)
        }

        return CheckOutDraftReconcileOutcome(
            draft: updated,
            confirmedSyncedSessionIds: confirmedSynced,
            committedLocalAwaitingSyncSessionIds: committedAwaitingSync,
            externallyCompletedSessionIds: externallyCompleted,
            syncConflictMessagesBySessionId: conflictMessages,
            uncommittedInterruptedSessionIds: uncommittedInterrupted,
            conflicts: reval.conflicts,
            didMutateDisk: didChangeDraft
        )
    }

    /// Crash-safe checkout submission for a `CheckOutDraft`.
    /// Persists planned `UnresolvedCheckOutSubmission` entries BEFORE mutating `DatabaseSnapshot`,
    /// commits each selected `sessionId` durably through `DurableSnapshotCoordinator`, and cleans up
    /// the draft inside `do / catch` so post-commit draft errors never revert `committedSnapshot`.
    public static func submitDraft(
        _ draft: CheckOutDraft,
        allowEquipmentTimeOverlap: Bool = true,
        currentSnapshot: DatabaseSnapshot,
        persistence: DurableSnapshotCoordinator,
        draftStore: CheckOutDraftStore,
        now: Date = Date(),
        source: RecordSource = .iosApp,
        faultHook: ((CheckOutSubmissionFaultPoint) throws -> Void)? = nil
    ) throws -> CheckOutDraftSubmissionOutcome {
        let today = WorkDate(date: now)
        let nowMinute = MinuteFormatter.minuteOfDay(from: now)
        let existingUnresolvedBySessionId = Dictionary(
            draft.unresolvedSubmissions.map { ($0.sessionId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let sessionsById = Dictionary(uniqueKeysWithValues: currentSnapshot.sessions.map { ($0.id, $0) })
        let workersById = Dictionary(uniqueKeysWithValues: currentSnapshot.workers.map { ($0.id, $0) })
        let eqById = Dictionary(uniqueKeysWithValues: currentSnapshot.equipment.map { ($0.id, $0) })
        let activeAssignmentBySessionId = Dictionary(
            currentSnapshot.equipmentAssignments
                .filter { $0.isActiveCustody && $0.sessionId != nil }
                .compactMap { a in a.sessionId.map { ($0, a) } },
            uniquingKeysWith: { first, _ in first }
        )

        var preCommitDraft = draft
        var plannedBySessionId: [UUID: UnresolvedCheckOutSubmission] = [:]
        var updatedUnresolved = existingUnresolvedBySessionId

        for sid in draft.selectedSessionIds {
            if let existing = existingUnresolvedBySessionId[sid] {
                // Reuse exact original operation IDs & frozen targetEndMinute unless user explicitly changed custom override
                let explicitOverride = draft.customEndOverridesBySessionId[sid]
                let frozenTarget = explicitOverride ?? existing.targetEndMinute
                let reused = UnresolvedCheckOutSubmission(
                    sessionId: existing.sessionId,
                    workerId: existing.workerId,
                    workerLabel: existing.workerLabel,
                    assignmentId: existing.assignmentId,
                    sessionOperationId: existing.sessionOperationId,
                    assignmentOperationId: existing.assignmentOperationId,
                    workDate: existing.workDate,
                    siteId: existing.siteId,
                    startMinute: existing.startMinute,
                    targetEndMinute: frozenTarget,
                    baseRevision: existing.baseRevision,
                    equipmentId: existing.equipmentId,
                    equipmentCode: existing.equipmentCode,
                    submittedAt: existing.submittedAt
                )
                plannedBySessionId[sid] = reused
                updatedUnresolved[sid] = reused
            } else {
                let session = sessionsById[sid]
                let ctx = draft.sessionContextBySessionId[sid]
                let workerId = session?.workerId ?? ctx?.workerId ?? UUID()
                let workerLabel = workersById[workerId]?.fullName ?? ctx?.workerLabel ?? "Nhân công"
                let eqId = session?.equipmentId ?? ctx?.equipmentId
                let eqCode = eqId.flatMap { eqById[$0]?.code } ?? ctx?.equipmentCode
                let activeAssign = activeAssignmentBySessionId[sid]
                let targetMinute: Int
                if let custom = draft.customEndOverridesBySessionId[sid] {
                    targetMinute = custom
                } else if draft.workDate == today && draft.useCurrentTime {
                    targetMinute = nowMinute
                } else {
                    targetMinute = draft.sharedEndMinute
                }
                let planned = UnresolvedCheckOutSubmission(
                    sessionId: sid,
                    workerId: workerId,
                    workerLabel: workerLabel,
                    assignmentId: activeAssign?.id,
                    sessionOperationId: UUID(),
                    assignmentOperationId: activeAssign != nil ? UUID() : nil,
                    workDate: session?.workDate ?? draft.workDate,
                    siteId: session?.siteId ?? draft.siteId,
                    startMinute: session?.startMinute ?? ctx?.startMinute,
                    targetEndMinute: targetMinute,
                    baseRevision: session?.revision ?? ctx?.baseRevision ?? 0,
                    equipmentId: eqId,
                    equipmentCode: eqCode,
                    submittedAt: now
                )
                plannedBySessionId[sid] = planned
                updatedUnresolved[sid] = planned
                preCommitDraft.sessionContextBySessionId[sid] = CheckOutDraftSessionContext(
                    sessionId: sid,
                    workerId: workerId,
                    workerLabel: workerLabel,
                    startMinute: planned.startMinute,
                    equipmentId: eqId,
                    equipmentCode: eqCode,
                    baseRevision: planned.baseRevision
                )
            }
        }

        preCommitDraft.unresolvedSubmissions = Array(updatedUnresolved.values)
            .sorted { $0.sessionId.uuidString < $1.sessionId.uuidString }
        preCommitDraft.updatedAt = now

        // STEP 1 (MANDATORY): Durably save pre-commit recovery intent BEFORE mutating DatabaseSnapshot!
        // If this throws, abort immediately with zero database mutations.
        try draftStore.save(preCommitDraft)
        try faultHook?(.afterPreCommitDraftSaveBeforeCheckoutCommit)

        // STEP 2: Durably commit each selected sessionId through DurableSnapshotCoordinator (partial-success safe!)
        let commitRes = try persistence.commitIfChanged(
            current: currentSnapshot,
            shouldPersist: { (result: (succeeded: [UUID], failures: [CheckOutSessionFailure])) in
                !result.succeeded.isEmpty
            }
        ) { db -> (succeeded: [UUID], failures: [CheckOutSessionFailure]) in
            var succeeded: [UUID] = []
            var failures: [CheckOutSessionFailure] = []
            for sid in draft.selectedSessionIds {
                guard let sub = plannedBySessionId[sid] else { continue }
                guard let liveSession = db.sessions.first(where: { $0.id == sid && !$0.isDeleted }) else {
                    failures.append(CheckOutSessionFailure(
                        sessionId: sid,
                        workerId: sub.workerId,
                        label: sub.workerLabel,
                        message: "Phiên chấm công không còn tồn tại hoặc đã bị xóa."
                    ))
                    continue
                }

                // Idempotent check: already completed with our exact targetEndMinute & newer revision -> treat as succeeded!
                if liveSession.state == .completed {
                    if liveSession.endMinute == sub.targetEndMinute && liveSession.revision > sub.baseRevision {
                        succeeded.append(sid)
                    } else {
                        let endText = liveSession.endMinute.map { MinuteFormatter.formatWallClockVietnamese($0) } ?? "?"
                        failures.append(CheckOutSessionFailure(
                            sessionId: sid,
                            workerId: sub.workerId,
                            label: sub.workerLabel,
                            message: "Phiên đã được chốt giờ ra lúc \(endText) trước đó."
                        ))
                    }
                    continue
                }

                if liveSession.state != .active {
                    failures.append(CheckOutSessionFailure(
                        sessionId: sid,
                        workerId: sub.workerId,
                        label: sub.workerLabel,
                        message: "Phiên đã chuyển sang Chưa chốt giờ. Hãy chỉnh trong Chi tiết chấm công."
                    ))
                    continue
                }

                let anchoredEndDate = liveSession.workDate
                    .toStartOfDayDate()
                    .addingTimeInterval(TimeInterval(sub.targetEndMinute * 60))

                var working = db
                do {
                    try AttendanceService.endRealTimeSession(
                        in: &working,
                        sessionId: sid,
                        endTime: anchoredEndDate,
                        allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                        now: now,
                        source: source,
                        plannedSessionOperationId: sub.sessionOperationId,
                        plannedAssignmentOperationId: sub.assignmentOperationId
                    )
                    db = working
                    succeeded.append(sid)
                } catch {
                    failures.append(CheckOutSessionFailure(
                        sessionId: sid,
                        workerId: sub.workerId,
                        label: sub.workerLabel,
                        message: error.localizedDescription
                    ))
                }
            }
            return (succeeded, failures)
        }
        let committedSnapshot = commitRes.snapshot
        let succeededSessionIds = commitRes.value.succeeded
        let failures = commitRes.value.failures

        try faultHook?(.afterCheckoutCommitBeforeDraftCleanup)

        // STEP 3: Post-commit draft cleanup wrapped in `do / catch` so a storage failure NEVER loses `committedSnapshot`!
        let succeededSet = Set(succeededSessionIds)
        var nextDraft = preCommitDraft
        nextDraft.selectedSessionIds.removeAll { succeededSet.contains($0) }
        nextDraft.unresolvedSubmissions.removeAll { succeededSet.contains($0.sessionId) }
        for sid in succeededSet {
            nextDraft.customEndOverridesBySessionId.removeValue(forKey: sid)
            nextDraft.sessionContextBySessionId.removeValue(forKey: sid)
            nextDraft.failedMessagesBySessionId.removeValue(forKey: sid)
        }
        // Definitive validation failures (non-ambiguous local errors) are no longer "unresolved" submissions,
        // but stay selected with their explicit failure reason so the operator can adjust the time and retry.
        let failedSet = Set(failures.map(\.sessionId))
        nextDraft.unresolvedSubmissions.removeAll { failedSet.contains($0.sessionId) }
        for f in failures {
            nextDraft.failedMessagesBySessionId[f.sessionId] = f.message
        }
        nextDraft.validationMessage = failures.isEmpty
            ? nil
            : failures.prefix(3).map { "\($0.label): \($0.message)" }.joined(separator: "\n")
        nextDraft.updatedAt = now

        var remainingDraft: CheckOutDraft? = nil
        var didClearDraft = false
        var draftStorageError: String? = nil

        if failures.isEmpty && !nextDraft.hasUnresolvedSubmissions && nextDraft.selectedSessionIds.isEmpty {
            do {
                try draftStore.clear(forSiteId: draft.siteId)
                didClearDraft = true
            } catch {
                draftStorageError = "Đã lưu ra ca thành công nhưng không thể xóa tệp bản nháp cũ (\(error.localizedDescription))."
                remainingDraft = nextDraft
            }
        } else {
            do {
                try draftStore.save(nextDraft)
                remainingDraft = nextDraft
            } catch {
                draftStorageError = "Đã lưu ra ca nhưng không thể cập nhật bản nháp (\(error.localizedDescription))."
                remainingDraft = nextDraft
            }
        }

        try faultHook?(.afterDraftCleanupBeforeUIDismiss)

        return CheckOutDraftSubmissionOutcome(
            committedSnapshot: committedSnapshot,
            succeededSessionIds: succeededSessionIds,
            failures: failures,
            remainingDraft: remainingDraft,
            didClearDraft: didClearDraft,
            draftStorageError: draftStorageError
        )
    }
}
