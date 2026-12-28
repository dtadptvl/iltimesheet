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
    /// preserves immutable operation IDs & submitted intent on unresolved entries (NEVER reusing an
    /// existing operation ID with a modified checkout time), verifies original session revision/context
    /// before committing active checkouts, commits each unaffected `sessionId` durably through
    /// `DurableSnapshotCoordinator`, and cleans up the draft inside `do / catch` so post-commit
    /// draft errors never revert `committedSnapshot`.
    public static func submitDraft(
        _ draft: CheckOutDraft,
        allowEquipmentTimeOverlap: Bool = true,
        currentSnapshot: DatabaseSnapshot,
        persistence: DurableSnapshotCoordinator,
        draftStore: CheckOutDraftStore,
        now: Date = Date(),
        source: RecordSource = .iosApp,
        reconciledIntentSessionIds: Set<UUID> = [],
        acknowledgedContextSessionIds: Set<UUID> = [],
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
        let pendingSessionMutations = Dictionary(
            currentSnapshot.pendingMutations
                .filter { $0.entity == .session }
                .map { ($0.entityId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let activeAssignmentBySessionId = Dictionary(
            currentSnapshot.equipmentAssignments
                .filter { $0.isActiveCustody && $0.sessionId != nil }
                .compactMap { a in a.sessionId.map { ($0, a) } },
            uniquingKeysWith: { first, _ in first }
        )

        var preCommitDraft = draft
        var plannedBySessionId: [UUID: UnresolvedCheckOutSubmission] = [:]
        var updatedUnresolved = existingUnresolvedBySessionId
        var preFlightFailures: [CheckOutSessionFailure] = []
        var preservedUnresolvedSessionIds = Set<UUID>()

        for sid in draft.selectedSessionIds {
            if let existing = existingUnresolvedBySessionId[sid] {
                // Distinguish passive clock/shared defaults from an explicit operator time edit.
                let explicitOverride = draft.customEndOverridesBySessionId[sid]
                let requestedTarget: Int
                if let explicitOverride {
                    requestedTarget = explicitOverride
                } else if draft.didManuallyEditSharedEnd && !draft.useCurrentTime && draft.sharedEndMinute != existing.targetEndMinute {
                    requestedTarget = draft.sharedEndMinute
                } else {
                    requestedTarget = existing.targetEndMinute
                }

                if requestedTarget == existing.targetEndMinute {
                    // Unchanged intent: ALWAYS replay exact original operation IDs, frozen targetEndMinute, and original context.
                    plannedBySessionId[sid] = existing
                    updatedUnresolved[sid] = existing
                    preCommitDraft.customEndOverridesBySessionId[sid] = existing.targetEndMinute
                    preservedUnresolvedSessionIds.insert(sid)
                } else {
                    // Explicit checkout-time change while an earlier submission is unresolved!
                    // NEVER reuse existing.sessionOperationId / existing.assignmentOperationId for a different targetEndMinute.
                    let liveSession = sessionsById[sid]
                    let hasPendingOutboxOp = pendingSessionMutations[sid] != nil
                    let activeAssign = activeAssignmentBySessionId[sid]
                    let canSafelyStartNewIntent =
                        reconciledIntentSessionIds.contains(sid) &&
                        !hasPendingOutboxOp &&
                        liveSession != nil &&
                        !(liveSession?.isDeleted ?? true) &&
                        liveSession?.state == .active &&
                        liveSession?.revision == existing.baseRevision &&
                        liveSession?.startMinute == existing.startMinute &&
                        liveSession?.equipmentId == existing.equipmentId

                    if canSafelyStartNewIntent, let liveSession {
                        // Authoritatively reconciled: prior op never committed; issue BRAND-NEW operation IDs for the new intent.
                        let freshPlanned = UnresolvedCheckOutSubmission(
                            sessionId: sid,
                            workerId: existing.workerId,
                            workerLabel: existing.workerLabel,
                            assignmentId: activeAssign?.id,
                            sessionOperationId: UUID(),
                            assignmentOperationId: activeAssign != nil ? UUID() : nil,
                            workDate: liveSession.workDate,
                            siteId: liveSession.siteId ?? draft.siteId,
                            startMinute: liveSession.startMinute,
                            targetEndMinute: requestedTarget,
                            baseRevision: liveSession.revision,
                            equipmentId: liveSession.equipmentId,
                            equipmentCode: liveSession.equipmentId.flatMap { eqById[$0]?.code } ?? existing.equipmentCode,
                            submittedAt: now
                        )
                        plannedBySessionId[sid] = freshPlanned
                        updatedUnresolved[sid] = freshPlanned
                        preCommitDraft.customEndOverridesBySessionId[sid] = requestedTarget
                    } else {
                        // Keep the original unresolved submission & operation IDs untouched and block replacing its intent!
                        updatedUnresolved[sid] = existing
                        preservedUnresolvedSessionIds.insert(sid)
                        let oldText = MinuteFormatter.formatWallClockVietnamese(existing.targetEndMinute)
                        let newText = MinuteFormatter.formatWallClockVietnamese(requestedTarget)
                        let reason: String
                        if hasPendingOutboxOp {
                            reason = "Lần gửi ra ca lúc \(oldText) đã lưu cục bộ chờ đồng bộ. Không thể đổi sang \(newText) bằng cùng thao tác."
                        } else if !reconciledIntentSessionIds.contains(sid) {
                            reason = "Phiên đã gửi giờ ra \(oldText) đang chờ đối chiếu. Hãy đối chiếu lần gửi trước khi đổi sang \(newText)."
                        } else if let liveSession, liveSession.state == .completed {
                            let endText = liveSession.endMinute.map { MinuteFormatter.formatWallClockVietnamese($0) } ?? "?"
                            reason = "Phiên đã được chốt giờ ra lúc \(endText). Không thể tạo giờ ra mới \(newText)."
                        } else {
                            reason = "Trạng thái phiên đã thay đổi sau lần gửi lúc \(oldText). Hãy kiểm tra lại trước khi đổi sang \(newText)."
                        }
                        preFlightFailures.append(CheckOutSessionFailure(
                            sessionId: sid,
                            workerId: existing.workerId,
                            label: existing.workerLabel,
                            message: reason
                        ))
                    }
                }
            } else {
                let session = sessionsById[sid]
                let ctx = draft.sessionContextBySessionId[sid]
                let workerId = session?.workerId ?? ctx?.workerId ?? UUID()
                let workerLabel = workersById[workerId]?.fullName ?? ctx?.workerLabel ?? "Nhân công"
                let eqId = ctx != nil ? ctx?.equipmentId : session?.equipmentId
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
                    startMinute: ctx?.startMinute ?? session?.startMinute,
                    targetEndMinute: targetMinute,
                    baseRevision: ctx?.baseRevision ?? session?.revision ?? 0,
                    equipmentId: eqId,
                    equipmentCode: eqCode,
                    submittedAt: now
                )
                plannedBySessionId[sid] = planned
                updatedUnresolved[sid] = planned
                // Freeze submitted checkout time on the pre-commit draft so restart/clock advance cannot alter it
                preCommitDraft.customEndOverridesBySessionId[sid] = targetMinute
                // NEVER overwrite an existing baseline sessionContextBySessionId[sid]!
                if preCommitDraft.sessionContextBySessionId[sid] == nil {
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
            var failures: [CheckOutSessionFailure] = preFlightFailures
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

                // Verify authoritative live session revision & context against original baseline BEFORE committing!
                // Never silently overwrite an unreviewed remote change (start time, equipment/custody, or revision).
                if !acknowledgedContextSessionIds.contains(sid) {
                    let baseline = draft.sessionContextBySessionId[sid]
                    let expectedStart = baseline?.startMinute ?? sub.startMinute
                    let expectedEqId = baseline != nil ? baseline?.equipmentId : sub.equipmentId
                    let expectedRev = baseline?.baseRevision ?? sub.baseRevision
                    let liveCustodyEqId = db.equipmentAssignments
                        .first(where: { $0.isActiveCustody && $0.sessionId == sid })?
                        .equipmentId ?? liveSession.equipmentId

                    var changeReasons: [String] = []
                    if let expectedStart, let liveStart = liveSession.startMinute, expectedStart != liveStart {
                        changeReasons.append("giờ vào đổi sang \(MinuteFormatter.formatWallClockVietnamese(liveStart))")
                    }
                    if expectedEqId != liveSession.equipmentId || expectedEqId != liveCustodyEqId {
                        let latestCode = liveCustodyEqId.flatMap { eqById[$0]?.code }
                            ?? liveSession.equipmentId.flatMap { eqById[$0]?.code }
                            ?? "chưa gán máy"
                        changeReasons.append("mã máy đổi sang \(latestCode)")
                    }
                    if expectedRev > 0 && liveSession.revision != expectedRev && changeReasons.isEmpty {
                        changeReasons.append("phiên đã được chỉnh sửa từ thiết bị khác")
                    }
                    if !changeReasons.isEmpty {
                        failures.append(CheckOutSessionFailure(
                            sessionId: sid,
                            workerId: sub.workerId,
                            label: sub.workerLabel,
                            message: "Dữ liệu phiên đã thay đổi (\(changeReasons.joined(separator: ", "))). Hãy kiểm tra và xác nhận lại trước khi ra ca."
                        ))
                        continue
                    }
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
        // Definitive validation failures for brand-new (non-preserved-unresolved) attempts are removed from unresolvedSubmissions
        // so the operator can adjust the time cleanly. Pre-existing unresolved submissions that failed a reconciliation guard
        // remain preserved with their EXACT original operation IDs & submitted checkout time!
        let failedSet = Set(failures.map(\.sessionId))
        nextDraft.unresolvedSubmissions.removeAll {
            failedSet.contains($0.sessionId) && !preservedUnresolvedSessionIds.contains($0.sessionId)
        }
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
