import XCTest
@testable import ILTimesheetCore

final class V291DurableDraftCrashRecoveryTests: XCTestCase {
    private enum SimulatedCrash: Error {
        case killed(CheckInSubmissionFaultPoint)
    }

    private func vnDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        return cal.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute
        ))!
    }

    private func makeSeededEnv(
        now: Date
    ) throws -> (
        dir: URL,
        localStore: LocalDatabaseStore,
        persistence: DurableSnapshotCoordinator,
        draftStore: CheckInDraftStore,
        db: DatabaseSnapshot,
        site: WorkSite,
        w1: Worker,
        w2: Worker,
        w3: Worker,
        eq1: Equipment,
        eq2: Equipment,
        eq3: Equipment
    ) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("il-v291-crash-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let localStore = LocalDatabaseStore(directoryURL: dir)
        let persistence = DurableSnapshotCoordinator(store: localStore)
        let draftStore = CheckInDraftStore(directoryURL: dir)

        let site = WorkSite(name: "Trịnh Xá")
        let w1 = Worker(fullName: "Nguyễn Văn An", birthYear: 1990, siteId: site.id)
        let w2 = Worker(fullName: "Trần Thị Bình", birthYear: 1988, siteId: site.id)
        let w3 = Worker(fullName: "Lê Minh Cường", birthYear: 1992, siteId: site.id)
        let eq1 = Equipment(code: "IL01", siteId: site.id)
        let eq2 = Equipment(code: "IL02", siteId: site.id)
        let eq3 = Equipment(code: "IL03", siteId: site.id)

        var db = DatabaseSnapshot()
        db.sites = [site]
        db.workers = [w1, w2, w3]
        db.equipment = [eq1, eq2, eq3]
        try persistence.persist(db)

        return (dir, localStore, persistence, draftStore, db, site, w1, w2, w3, eq1, eq2, eq3)
    }

    // MARK: - 1. Crash BEFORE attendance persistence (after pre-commit draft save)

    func testCrashBeforeAttendanceCommitPreservesPlannedOperationIdsAndCommitsCleanlyOnRetry() throws {
        let now = vnDate(2026, 12, 28, 9, 30)
        let env = try makeSeededEnv(now: now)
        defer { try? FileManager.default.removeItem(at: env.dir) }

        let draft = CheckInDraft(
            siteId: env.site.id,
            workDate: WorkDate(year: 2026, month: 12, day: 28),
            selectedWorkerIds: [env.w1.id, env.w2.id],
            equipmentByWorkerId: [env.w1.id: env.eq1.id, env.w2.id: env.eq2.id],
            sharedStartMinute: 9 * 60 + 15,
            sharedEndMinute: nil
        )

        // Crash right after pre-commit draft save, BEFORE attendance + outbox persistence
        XCTAssertThrowsError(try CheckInSubmissionCoordinator.submitDraft(
            draft,
            currentSnapshot: env.db,
            persistence: env.persistence,
            draftStore: env.draftStore,
            now: now,
            faultHook: { point in
                if point == .afterPreCommitDraftSaveBeforeAttendanceCommit {
                    throw SimulatedCrash.killed(point)
                }
            }
        ))

        // Simulate full app restart from disk
        let restartedDB = try LocalDatabaseStore(directoryURL: env.dir).load()
        let restartedDraftStore = CheckInDraftStore(directoryURL: env.dir)
        let restartedPersistence = DurableSnapshotCoordinator(store: LocalDatabaseStore(directoryURL: env.dir))

        // Zero sessions committed yet
        XCTAssertEqual(restartedDB.sessions.count, 0)
        XCTAssertEqual(restartedDB.pendingMutations.count, 0)

        // Reconciliation retains BOTH interrupted workers with exact planned sessionId & operationId!
        let rec = CheckInSubmissionCoordinator.reconcilePersistedDraft(
            siteId: env.site.id,
            against: restartedDB,
            draftStore: restartedDraftStore,
            now: now
        )
        let restoredDraft = try XCTUnwrap(rec.draft)
        XCTAssertEqual(Set(rec.uncommittedInterruptedWorkerIds), Set([env.w1.id, env.w2.id]))
        XCTAssertEqual(restoredDraft.unresolvedSubmissions.count, 2)
        let plannedW1 = try XCTUnwrap(restoredDraft.unresolvedSubmissions.first(where: { $0.workerId == env.w1.id }))
        let plannedW2 = try XCTUnwrap(restoredDraft.unresolvedSubmissions.first(where: { $0.workerId == env.w2.id }))

        // Operator retries after restart -> commits using the EXACT original planned sessionId & operationId!
        let retryOutcome = try CheckInSubmissionCoordinator.submitDraft(
            restoredDraft,
            currentSnapshot: restartedDB,
            persistence: restartedPersistence,
            draftStore: restartedDraftStore,
            now: now
        )
        XCTAssertTrue(retryOutcome.didClearDraft)
        XCTAssertNil(retryOutcome.remainingDraft)
        XCTAssertEqual(retryOutcome.committedSnapshot.sessions.count, 2)

        let s1 = try XCTUnwrap(retryOutcome.committedSnapshot.sessions.first(where: { $0.workerId == env.w1.id }))
        let s2 = try XCTUnwrap(retryOutcome.committedSnapshot.sessions.first(where: { $0.workerId == env.w2.id }))
        XCTAssertEqual(s1.id, plannedW1.sessionId)
        XCTAssertEqual(s2.id, plannedW2.sessionId)

        let op1 = try XCTUnwrap(retryOutcome.committedSnapshot.pendingMutations.first(where: { $0.entity == .session && $0.entityId == s1.id }))
        let op2 = try XCTUnwrap(retryOutcome.committedSnapshot.pendingMutations.first(where: { $0.entity == .session && $0.entityId == s2.id }))
        XCTAssertEqual(op1.operationId, plannedW1.sessionOperationId)
        XCTAssertEqual(op2.operationId, plannedW2.sessionOperationId)
        XCTAssertNil(restartedDraftStore.load(forSiteId: env.site.id))
    }

    // MARK: - 2. Crash IMMEDIATELY AFTER durable attendance + outbox commit, BEFORE draft cleanup

    func testCrashAfterAttendanceCommitBeforeDraftCleanupReconcilesPendingOutboxWithoutDuplicates() throws {
        let now = vnDate(2026, 12, 28, 9, 30)
        let env = try makeSeededEnv(now: now)
        defer { try? FileManager.default.removeItem(at: env.dir) }

        let draft = CheckInDraft(
            siteId: env.site.id,
            workDate: WorkDate(year: 2026, month: 12, day: 28),
            selectedWorkerIds: [env.w1.id, env.w2.id],
            equipmentByWorkerId: [env.w1.id: env.eq1.id, env.w2.id: env.eq2.id],
            sharedStartMinute: 9 * 60 + 15,
            sharedEndMinute: nil
        )

        // Crash right after DurableSnapshotCoordinator wrote sessions + outbox, BEFORE draft cleanup!
        XCTAssertThrowsError(try CheckInSubmissionCoordinator.submitDraft(
            draft,
            currentSnapshot: env.db,
            persistence: env.persistence,
            draftStore: env.draftStore,
            now: now,
            faultHook: { point in
                if point == .afterAttendanceCommitBeforeDraftCleanup {
                    throw SimulatedCrash.killed(point)
                }
            }
        ))

        // Verify disk state right at crash instant: BOTH attendance + outbox AND stale pre-commit draft exist on disk!
        let staleDraftOnDisk = try XCTUnwrap(env.draftStore.load(forSiteId: env.site.id))
        XCTAssertEqual(staleDraftOnDisk.unresolvedSubmissions.count, 2)
        let restartedDB = try LocalDatabaseStore(directoryURL: env.dir).load()
        XCTAssertEqual(restartedDB.sessions.count, 2)
        XCTAssertEqual(restartedDB.pendingMutations.filter { $0.entity == .session }.count, 2)

        // App restart reconciliation MUST recognize both pending-outbox sessions as durably committed (NOT unsubmitted!)
        let rec = CheckInSubmissionCoordinator.reconcilePersistedDraft(
            siteId: env.site.id,
            against: restartedDB,
            draftStore: CheckInDraftStore(directoryURL: env.dir),
            now: now
        )
        XCTAssertNil(rec.draft)
        XCTAssertEqual(Set(rec.committedLocalAwaitingSyncWorkerIds), Set([env.w1.id, env.w2.id]))
        XCTAssertTrue(rec.uncommittedInterruptedWorkerIds.isEmpty)
        XCTAssertNil(CheckInDraftStore(directoryURL: env.dir).load(forSiteId: env.site.id))

        // Outbox operations remain 100% intact for sync!
        XCTAssertEqual(restartedDB.pendingMutations.filter { $0.entity == .session }.count, 2)
        XCTAssertEqual(restartedDB.pendingMutations.filter { $0.entity == .equipmentAssignment }.count, 2)
    }

    // MARK: - 3. Partial-Success Submission + Crash Before Cleanup (Retains Failed Worker Only)

    func testPartialSuccessAndCrashBeforeCleanupPrunesCommittedWorkersAndRetainsFailedWorker() throws {
        let now = vnDate(2026, 12, 28, 9, 30)
        let env = try makeSeededEnv(now: now)
        defer { try? FileManager.default.removeItem(at: env.dir) }

        // w1 & w2 have valid equipment; w3 is missing equipment -> partial success (2 succeed, 1 fails)
        let draft = CheckInDraft(
            siteId: env.site.id,
            workDate: WorkDate(year: 2026, month: 12, day: 28),
            selectedWorkerIds: [env.w1.id, env.w2.id, env.w3.id],
            equipmentByWorkerId: [env.w1.id: env.eq1.id, env.w2.id: env.eq2.id],
            sharedStartMinute: 9 * 60 + 15,
            sharedEndMinute: nil,
            customStartOverrides: [env.w3.id: 9 * 60 + 20]
        )

        XCTAssertThrowsError(try CheckInSubmissionCoordinator.submitDraft(
            draft,
            currentSnapshot: env.db,
            persistence: env.persistence,
            draftStore: env.draftStore,
            now: now,
            faultHook: { point in
                if point == .afterAttendanceCommitBeforeDraftCleanup {
                    throw SimulatedCrash.killed(point)
                }
            }
        ))

        let restartedDB = try LocalDatabaseStore(directoryURL: env.dir).load()
        let restartedDraftStore = CheckInDraftStore(directoryURL: env.dir)
        let rec = CheckInSubmissionCoordinator.reconcilePersistedDraft(
            siteId: env.site.id,
            against: restartedDB,
            draftStore: restartedDraftStore,
            now: now
        )
        let remaining = try XCTUnwrap(rec.draft)
        XCTAssertEqual(Set(rec.committedLocalAwaitingSyncWorkerIds), Set([env.w1.id, env.w2.id]))
        XCTAssertEqual(remaining.selectedWorkerIds, [env.w3.id])
        XCTAssertEqual(remaining.customStartOverrides[env.w3.id], 9 * 60 + 20)

        // Now operator assigns eq3 to w3 and submits -> total sessions = 3 (zero duplicates for w1/w2!)
        var fixedDraft = remaining
        fixedDraft.equipmentByWorkerId[env.w3.id] = env.eq3.id
        let finalOutcome = try CheckInSubmissionCoordinator.submitDraft(
            fixedDraft,
            currentSnapshot: restartedDB,
            persistence: DurableSnapshotCoordinator(store: LocalDatabaseStore(directoryURL: env.dir)),
            draftStore: restartedDraftStore,
            now: now
        )
        XCTAssertTrue(finalOutcome.didClearDraft)
        XCTAssertEqual(finalOutcome.committedSnapshot.sessions.count, 3)
        XCTAssertEqual(Set(finalOutcome.committedSnapshot.sessions.map(\.workerId)), Set([env.w1.id, env.w2.id, env.w3.id]))
    }

    // MARK: - 4. Completed Historical Attendance + Explicit Equipment Transfer + Sync States + Storage Failure

    func testCompletedHistoricalAttendanceTransferSyncStatesAndStorageFailureGate() throws {
        let now = vnDate(2026, 12, 28, 10, 0)
        let env = try makeSeededEnv(now: now)
        defer { try? FileManager.default.removeItem(at: env.dir) }

        // A. Storage write failure BEFORE attendance commit aborts with ZERO local DB mutations!
        let failingDraftStore = CheckInDraftStore(directoryURL: env.dir) { _, _ in
            throw NSError(domain: "ENOSPC", code: 28, userInfo: [NSLocalizedDescriptionKey: "Disk full"])
        }
        let histDraft = CheckInDraft(
            siteId: env.site.id,
            workDate: WorkDate(year: 2026, month: 12, day: 27),
            selectedWorkerIds: [env.w1.id],
            equipmentByWorkerId: [env.w1.id: env.eq1.id],
            sharedStartMinute: 7 * 60 + 30,
            sharedEndMinute: 11 * 60 + 30
        )
        let blockedOutcome = try CheckInSubmissionCoordinator.submitDraft(
            histDraft,
            currentSnapshot: env.db,
            persistence: env.persistence,
            draftStore: failingDraftStore,
            now: now
        )
        XCTAssertNotNil(blockedOutcome.draftStorageError)
        XCTAssertTrue(blockedOutcome.committedSnapshot.sessions.isEmpty)
        XCTAssertTrue(blockedOutcome.bulkResult.succeededWorkerIds.isEmpty)

        // B. Completed historical attendance crash after commit before cleanup + crash after cleanup before UI dismiss
        XCTAssertThrowsError(try CheckInSubmissionCoordinator.submitDraft(
            histDraft,
            currentSnapshot: env.db,
            persistence: env.persistence,
            draftStore: env.draftStore,
            now: now,
            faultHook: { point in
                if point == .afterAttendanceCommitBeforeDraftCleanup {
                    throw SimulatedCrash.killed(point)
                }
            }
        ))
        var dbAfterHist = try LocalDatabaseStore(directoryURL: env.dir).load()
        XCTAssertEqual(dbAfterHist.sessions.count, 1)
        XCTAssertEqual(dbAfterHist.sessions[0].state, .completed)
        XCTAssertEqual(dbAfterHist.sessions[0].workDate, WorkDate(year: 2026, month: 12, day: 27))

        // Simulate server sync completing (outbox cleared!) -> reconciliation classifies as confirmedSynced!
        dbAfterHist.pendingMutations.removeAll()
        try env.persistence.persist(dbAfterHist)
        let syncRec = CheckInSubmissionCoordinator.reconcilePersistedDraft(
            siteId: env.site.id,
            against: dbAfterHist,
            draftStore: env.draftStore,
            now: now
        )
        XCTAssertEqual(syncRec.confirmedSyncedWorkerIds, [env.w1.id])
        XCTAssertNil(syncRec.draft)

        // C. Active check-in + crash after cleanup before UI dismiss + explicit equipment transfer crash recovery
        let activeDraft = CheckInDraft(
            siteId: env.site.id,
            workDate: WorkDate(year: 2026, month: 12, day: 28),
            selectedWorkerIds: [env.w1.id],
            equipmentByWorkerId: [env.w1.id: env.eq1.id],
            sharedStartMinute: 9 * 60,
            sharedEndMinute: nil
        )
        XCTAssertThrowsError(try CheckInSubmissionCoordinator.submitDraft(
            activeDraft,
            currentSnapshot: dbAfterHist,
            persistence: env.persistence,
            draftStore: env.draftStore,
            now: now,
            faultHook: { point in
                if point == .afterDraftCleanupBeforeUIDismiss {
                    throw SimulatedCrash.killed(point)
                }
            }
        ))
        let dbAfterActive = try LocalDatabaseStore(directoryURL: env.dir).load()
        XCTAssertNil(env.draftStore.load(forSiteId: env.site.id))
        XCTAssertEqual(dbAfterActive.sessions.count, 2)

        // Now transfer eq1 from w1 to w2 inside draft, crashing right after transfer commit before draft cleanup
        let transferDraft = CheckInDraft(
            siteId: env.site.id,
            workDate: WorkDate(year: 2026, month: 12, day: 28),
            selectedWorkerIds: [env.w2.id, env.w3.id],
            equipmentByWorkerId: [env.w3.id: env.eq3.id],
            sharedStartMinute: 9 * 60 + 30,
            sharedEndMinute: nil
        )
        XCTAssertThrowsError(try CheckInSubmissionCoordinator.transferEquipmentInDraft(
            transferDraft,
            equipmentId: env.eq1.id,
            targetWorkerId: env.w2.id,
            startTime: vnDate(2026, 12, 28, 9, 30),
            currentSnapshot: dbAfterActive,
            persistence: env.persistence,
            draftStore: env.draftStore,
            now: now,
            faultHook: { point in
                if point == .afterAttendanceCommitBeforeDraftCleanup {
                    throw SimulatedCrash.killed(point)
                }
            }
        ))
        let dbAfterTransfer = try LocalDatabaseStore(directoryURL: env.dir).load()
        let transferRec = CheckInSubmissionCoordinator.reconcilePersistedDraft(
            siteId: env.site.id,
            against: dbAfterTransfer,
            draftStore: env.draftStore,
            now: now
        )
        XCTAssertEqual(transferRec.committedLocalAwaitingSyncWorkerIds, [env.w2.id])
        XCTAssertEqual(transferRec.draft?.selectedWorkerIds, [env.w3.id])
        XCTAssertEqual(dbAfterTransfer.sessions.filter { $0.workerId == env.w2.id && $0.equipmentId == env.eq1.id }.count, 1)
    }
}
