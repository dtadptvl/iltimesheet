import XCTest
@testable import ILTimesheetCore

final class V292DraftReliabilityTests: XCTestCase {
    private enum SimulatedCrash: Error {
        case submission(CheckInSubmissionFaultPoint)
        case registration(CheckInRegistrationFaultPoint)
    }

    private final class AtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int = 0
        func next() -> Int {
            lock.lock()
            defer { lock.unlock() }
            value += 1
            return value
        }
        func reset() {
            lock.lock()
            defer { lock.unlock() }
            value = 0
        }
    }

    private final class AtomicBool: @unchecked Sendable {
        private let lock = NSLock()
        private var _value: Bool
        init(_ initial: Bool = false) { _value = initial }
        var value: Bool {
            get { lock.lock(); defer { lock.unlock() }; return _value }
            set { lock.lock(); defer { lock.unlock() }; _value = newValue }
        }
    }

    private func vnDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        return cal.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute
        ))!
    }

    private func makeEnv(
        now: Date,
        draftWriteHandler: (@Sendable (Data, URL) throws -> Void)? = nil,
        draftClearHandler: (@Sendable (URL) throws -> Void)? = nil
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
        deletedEq: Equipment
    ) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("il-v292-reliability-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let localStore = LocalDatabaseStore(directoryURL: dir)
        let persistence = DurableSnapshotCoordinator(store: localStore)
        let draftStore = CheckInDraftStore(
            directoryURL: dir,
            writeHandler: draftWriteHandler,
            clearHandler: draftClearHandler
        )

        let site = WorkSite(name: "Trịnh Xá")
        let w1 = Worker(fullName: "Nguyễn Văn An", birthYear: 1990, siteId: site.id)
        let w2 = Worker(fullName: "Trần Thị Bình", birthYear: 1988, siteId: site.id)
        let w3 = Worker(fullName: "Lê Minh Cường", birthYear: 1992, siteId: site.id)
        let eq1 = Equipment(code: "IL01", siteId: site.id)
        let eq2 = Equipment(code: "IL02", siteId: site.id)
        var deletedEq = Equipment(code: "IL88", siteId: site.id)
        deletedEq.deletedAt = now.addingTimeInterval(-3600)
        deletedEq.isActive = false
        deletedEq.revision = 2

        var db = DatabaseSnapshot()
        db.sites = [site]
        db.workers = [w1, w2, w3]
        db.equipment = [eq1, eq2, deletedEq]
        try persistence.persist(db)

        return (dir, localStore, persistence, draftStore, db, site, w1, w2, w3, eq1, eq2, deletedEq)
    }

    // MARK: - Finding 1: Equipment Transfer Post-Commit Cleanup Failures & Live Continuity

    func testEquipmentTransferPreCommitFailureLeavesDatabaseUntouched() throws {
        let now = vnDate(2026, 12, 28, 10, 0)
        let env = try makeEnv(
            now: now,
            draftWriteHandler: { _, _ in
                throw NSError(domain: "ENOSPC", code: 28, userInfo: [NSLocalizedDescriptionKey: "Disk full"])
            }
        )
        defer { try? FileManager.default.removeItem(at: env.dir) }

        // Start active session for w1 holding eq1
        var db = env.db
        _ = try AttendanceService.startRealTimeSession(in: &db, workerId: env.w1.id, equipmentId: env.eq1.id, siteId: env.site.id, startTime: vnDate(2026, 12, 28, 9, 0), now: now)
        try env.persistence.persist(db)
        let initialSessions = db.sessions.count
        let initialOutbox = db.pendingMutations.count

        let transferDraft = CheckInDraft(
            siteId: env.site.id,
            workDate: WorkDate(year: 2026, month: 12, day: 28),
            selectedWorkerIds: [env.w2.id],
            sharedStartMinute: 10 * 60
        )

        XCTAssertThrowsError(try CheckInSubmissionCoordinator.transferEquipmentInDraft(
            transferDraft,
            equipmentId: env.eq1.id,
            targetWorkerId: env.w2.id,
            startTime: now,
            currentSnapshot: db,
            persistence: env.persistence,
            draftStore: env.draftStore,
            now: now
        ))

        let diskDB = try LocalDatabaseStore(directoryURL: env.dir).load()
        XCTAssertEqual(diskDB.sessions.count, initialSessions)
        XCTAssertEqual(diskDB.pendingMutations.count, initialOutbox)
    }

    func testEquipmentTransferPostCommitDraftSaveFailurePreservesCommittedStateAcrossImmediateMutationSyncAndRetry() throws {
        let now = vnDate(2026, 12, 28, 10, 0)
        let writeCounter = AtomicCounter()
        let failSecondWrite = AtomicBool(true)

        let env = try makeEnv(
            now: now,
            draftWriteHandler: { data, url in
                let call = writeCounter.next()
                if failSecondWrite.value && call == 2 {
                    throw NSError(domain: "ENOSPC", code: 28, userInfo: [NSLocalizedDescriptionKey: "Draft save failed"])
                }
                try data.write(to: url, options: [.atomic])
            }
        )
        defer { try? FileManager.default.removeItem(at: env.dir) }

        var liveDB = env.db
        _ = try AttendanceService.startRealTimeSession(in: &liveDB, workerId: env.w1.id, equipmentId: env.eq1.id, siteId: env.site.id, startTime: vnDate(2026, 12, 28, 9, 0), now: now)
        try env.persistence.persist(liveDB)

        // Draft has BOTH w2 (transfer target) AND w3 (remaining worker -> triggers post-commit draft SAVE)
        let transferDraft = CheckInDraft(
            siteId: env.site.id,
            workDate: WorkDate(year: 2026, month: 12, day: 28),
            selectedWorkerIds: [env.w2.id, env.w3.id],
            equipmentByWorkerId: [env.w3.id: env.eq2.id],
            sharedStartMinute: 10 * 60
        )

        let outcome = try CheckInSubmissionCoordinator.transferEquipmentInDraft(
            transferDraft,
            equipmentId: env.eq1.id,
            targetWorkerId: env.w2.id,
            startTime: now,
            currentSnapshot: liveDB,
            persistence: env.persistence,
            draftStore: env.draftStore,
            now: now
        )

        // Transfer MUST return committed snapshot + clear Vietnamese draftStorageError!
        XCTAssertNotNil(outcome.draftStorageError)
        XCTAssertFalse(outcome.didClearDraft)
        XCTAssertEqual(outcome.remainingDraft?.selectedWorkerIds, [env.w3.id])

        // Caller applies committedSnapshot to live in-memory DB (matching AppStore contract)
        liveDB = outcome.committedSnapshot
        let diskAfterTransfer = try LocalDatabaseStore(directoryURL: env.dir).load()
        XCTAssertEqual(liveDB.sessions.count, 2)
        XCTAssertEqual(diskAfterTransfer.sessions.count, 2)
        XCTAssertTrue(diskAfterTransfer.sessions.contains(where: { $0.id == outcome.session.id && $0.workerId == env.w2.id && $0.equipmentId == env.eq1.id }))
        XCTAssertTrue(diskAfterTransfer.pendingMutations.contains(where: { $0.entity == .session && $0.entityId == outcome.session.id }))
        XCTAssertTrue(diskAfterTransfer.equipmentAssignments.contains(where: { $0.sessionId == outcome.session.id && $0.workerId == env.w2.id && $0.returnedAt == nil }))

        // Perform an UNRELATED ordinary mutation immediately WITHOUT restarting!
        let nextCommit = try env.persistence.commit(current: liveDB) { candidate in
            try AttendanceService.createWorker(in: &candidate, fullName: "Đỗ Văn Dũng", birthYear: 1994, siteId: env.site.id, now: now)
        }
        liveDB = nextCommit.snapshot
        let diskAfterUnrelated = try LocalDatabaseStore(directoryURL: env.dir).load()
        XCTAssertEqual(diskAfterUnrelated.sessions.count, 2, "Subsequent mutation MUST NOT overwrite committed transfer")
        XCTAssertTrue(diskAfterUnrelated.sessions.contains(where: { $0.id == outcome.session.id }))
        XCTAssertTrue(diskAfterUnrelated.workers.contains(where: { $0.fullName == "Đỗ Văn Dũng" }))

        // Simulate synchronization draining the outbox
        var syncedDB = liveDB
        syncedDB.pendingMutations.removeAll()
        try env.persistence.persist(syncedDB)

        // Simulate app restart & reconciliation (now storage writes succeed)
        failSecondWrite.value = false
        let cleanDraftStore = CheckInDraftStore(directoryURL: env.dir)
        let rec = CheckInSubmissionCoordinator.reconcilePersistedDraft(
            siteId: env.site.id,
            against: try LocalDatabaseStore(directoryURL: env.dir).load(),
            draftStore: cleanDraftStore,
            now: now
        )
        XCTAssertEqual(rec.confirmedSyncedWorkerIds, [env.w2.id])
        XCTAssertEqual(rec.draft?.selectedWorkerIds, [env.w3.id])

        // Re-invoking transferEquipmentInDraft with the stale pre-cleanup draft MUST be idempotent (ZERO duplicates!)
        let stalePreCleanupDraft = CheckInDraft(
            siteId: env.site.id,
            workDate: WorkDate(year: 2026, month: 12, day: 28),
            selectedWorkerIds: [env.w2.id, env.w3.id],
            equipmentByWorkerId: [env.w3.id: env.eq2.id],
            sharedStartMinute: 10 * 60,
            unresolvedSubmissions: [
                UnresolvedCheckInSubmission(
                    workerId: env.w2.id,
                    workerLabel: env.w2.fullName,
                    sessionId: outcome.session.id,
                    assignmentId: nil,
                    sessionOperationId: UUID(),
                    assignmentOperationId: nil,
                    workDate: WorkDate(year: 2026, month: 12, day: 28),
                    startMinute: 10 * 60,
                    endMinute: nil,
                    equipmentId: env.eq1.id,
                    siteId: env.site.id,
                    approvedFutureStartToday: false
                )
            ]
        )
        let retryOutcome = try CheckInSubmissionCoordinator.transferEquipmentInDraft(
            stalePreCleanupDraft,
            equipmentId: env.eq1.id,
            targetWorkerId: env.w2.id,
            startTime: now,
            currentSnapshot: syncedDB,
            persistence: env.persistence,
            draftStore: cleanDraftStore,
            now: now
        )
        XCTAssertEqual(retryOutcome.session.id, outcome.session.id)
        XCTAssertEqual(retryOutcome.committedSnapshot.sessions.filter { $0.workerId == env.w2.id && $0.equipmentId == env.eq1.id }.count, 1)
        XCTAssertEqual(retryOutcome.committedSnapshot.equipmentAssignments.filter { $0.sessionId == outcome.session.id }.count, 1)
    }

    func testEquipmentTransferPostCommitDraftClearFailurePreservesCommittedStateAndReconcilesOnRestart() throws {
        let now = vnDate(2026, 12, 28, 10, 0)
        let env = try makeEnv(
            now: now,
            draftClearHandler: { _ in
                throw NSError(domain: "EACCES", code: 13, userInfo: [NSLocalizedDescriptionKey: "Draft clear denied"])
            }
        )
        defer { try? FileManager.default.removeItem(at: env.dir) }

        var liveDB = env.db
        _ = try AttendanceService.startRealTimeSession(in: &liveDB, workerId: env.w1.id, equipmentId: env.eq1.id, siteId: env.site.id, startTime: vnDate(2026, 12, 28, 9, 0), now: now)
        try env.persistence.persist(liveDB)

        // Single worker draft -> post-commit cleanup attempts draftStore.clear() which throws!
        let singleDraft = CheckInDraft(
            siteId: env.site.id,
            workDate: WorkDate(year: 2026, month: 12, day: 28),
            selectedWorkerIds: [env.w2.id],
            sharedStartMinute: 10 * 60
        )

        let outcome = try CheckInSubmissionCoordinator.transferEquipmentInDraft(
            singleDraft,
            equipmentId: env.eq1.id,
            targetWorkerId: env.w2.id,
            startTime: now,
            currentSnapshot: liveDB,
            persistence: env.persistence,
            draftStore: env.draftStore,
            now: now
        )

        XCTAssertNotNil(outcome.draftStorageError)
        XCTAssertFalse(outcome.didClearDraft)
        XCTAssertNil(outcome.remainingDraft)
        liveDB = outcome.committedSnapshot

        // Immediate ordinary mutation without restarting retains committed transfer
        let postMut = try env.persistence.commit(current: liveDB) { candidate in
            try AttendanceService.findOrCreateEquipment(in: &candidate, code: "IL55", siteId: env.site.id, now: now)
        }
        liveDB = postMut.snapshot
        let diskDB = try LocalDatabaseStore(directoryURL: env.dir).load()
        XCTAssertEqual(diskDB.sessions.count, 2)
        XCTAssertTrue(diskDB.sessions.contains(where: { $0.id == outcome.session.id }))
        XCTAssertTrue(diskDB.equipment.contains(where: { $0.code == "IL55" }))

        // Restart with healthy draft store -> reconciles the leftover pre-commit draft cleanly!
        let cleanStore = CheckInDraftStore(directoryURL: env.dir)
        XCTAssertNotNil(cleanStore.load(forSiteId: env.site.id), "Leftover pre-commit draft should still be on disk because clear failed")
        let rec = CheckInSubmissionCoordinator.reconcilePersistedDraft(
            siteId: env.site.id,
            against: diskDB,
            draftStore: cleanStore,
            now: now
        )
        XCTAssertEqual(rec.committedLocalAwaitingSyncWorkerIds, [env.w2.id])
        XCTAssertNil(rec.draft)
        XCTAssertNil(cleanStore.load(forSiteId: env.site.id))
    }

    // MARK: - Finding 2: Native Nested Worker & Equipment Registration Recovery

    func testNestedWorkerWithoutCCCDRecoveryAcrossInterruptionBoundariesAndKeepAdding() throws {
        let now = vnDate(2026, 12, 28, 9, 15)
        let env = try makeEnv(now: now)
        defer { try? FileManager.default.removeItem(at: env.dir) }

        // Existing draft already has w1 selected with eq1
        var draft = CheckInDraft(
            siteId: env.site.id,
            workDate: WorkDate(year: 2026, month: 12, day: 28),
            selectedWorkerIds: [env.w1.id],
            equipmentByWorkerId: [env.w1.id: env.eq1.id],
            sharedStartMinute: 8 * 60,
            sharedEndMinute: nil
        )
        try env.draftStore.save(draft)

        // 1. Interruption BEFORE worker creation (after pre-commit draft save)
        XCTAssertThrowsError(try CheckInSubmissionCoordinator.registerWorkerInDraft(
            draft,
            fullName: "Nguyễn Văn An", // Intentionally SAME name as w1, NO CCCD!
            birthYear: 1995,
            cccd: nil,
            notes: "Người mới trùng tên",
            intendedEquipmentId: env.eq2.id,
            useCustomTime: true,
            customStartMinute: 8 * 60 + 30,
            customEndMinute: 12 * 60,
            keepAdding: true,
            currentSnapshot: env.db,
            persistence: env.persistence,
            draftStore: env.draftStore,
            now: now,
            faultHook: { point in
                if point == .afterPreCommitDraftSaveBeforeDirectoryCommit {
                    throw SimulatedCrash.registration(point)
                }
            }
        ))

        let dbAfterPreCrash = try LocalDatabaseStore(directoryURL: env.dir).load()
        XCTAssertEqual(dbAfterPreCrash.workers.count, 3, "Worker MUST NOT exist before DB commit")
        let recBefore = CheckInSubmissionCoordinator.reconcilePersistedDraft(
            siteId: env.site.id,
            against: dbAfterPreCrash,
            draftStore: CheckInDraftStore(directoryURL: env.dir),
            now: now
        )
        let restoredBefore = try XCTUnwrap(recBefore.draft)
        XCTAssertTrue(recBefore.recoveredDirectoryWorkerIds.isEmpty)
        XCTAssertTrue(restoredBefore.nestedNewWorker.isOpen)
        XCTAssertEqual(restoredBefore.nestedNewWorker.fullName, "Nguyễn Văn An")
        XCTAssertEqual(restoredBefore.nestedNewWorker.equipmentId, env.eq2.id)
        XCTAssertEqual(restoredBefore.selectedWorkerIds, [env.w1.id])

        // 2. Interruption IMMEDIATELY AFTER durable worker creation, BEFORE draft association (Lưu & thêm tiếp!)
        XCTAssertThrowsError(try CheckInSubmissionCoordinator.registerWorkerInDraft(
            restoredBefore,
            fullName: "Nguyễn Văn An",
            birthYear: 1995,
            cccd: nil,
            notes: "Người mới trùng tên",
            intendedEquipmentId: env.eq2.id,
            useCustomTime: true,
            customStartMinute: 8 * 60 + 30,
            customEndMinute: 12 * 60,
            keepAdding: true,
            currentSnapshot: dbAfterPreCrash,
            persistence: env.persistence,
            draftStore: env.draftStore,
            now: now,
            faultHook: { point in
                if point == .afterDirectoryCommitBeforeDraftAssociation {
                    throw SimulatedCrash.registration(point)
                }
            }
        ))

        // Verify disk state right after crash: worker IS committed with outbox op, NO attendance session or custody!
        let dbAfterWorkerCommit = try LocalDatabaseStore(directoryURL: env.dir).load()
        XCTAssertEqual(dbAfterWorkerCommit.workers.count, 4)
        XCTAssertEqual(dbAfterWorkerCommit.sessions.count, 0, "Directory creation must NOT create attendance session")
        XCTAssertEqual(dbAfterWorkerCommit.equipmentAssignments.count, 0, "Directory creation must NOT claim custody")
        let createdWorker = try XCTUnwrap(dbAfterWorkerCommit.workers.first(where: { $0.id != env.w1.id && $0.fullName == "Nguyễn Văn An" }))
        let workerOutbox = try XCTUnwrap(dbAfterWorkerCommit.pendingMutations.first(where: { $0.entity == .worker && $0.entityId == createdWorker.id }))

        // Restart & reconcile: recovers EXACT original worker UUID (NOT w1!), equipment, custom hours, newest-first order, and keepAdding=true!
        let recAfter = CheckInSubmissionCoordinator.reconcilePersistedDraft(
            siteId: env.site.id,
            against: dbAfterWorkerCommit,
            draftStore: CheckInDraftStore(directoryURL: env.dir),
            now: now
        )
        let recoveredDraft = try XCTUnwrap(recAfter.draft)
        XCTAssertEqual(recAfter.recoveredDirectoryWorkerIds, [createdWorker.id])
        XCTAssertEqual(recoveredDraft.recentlyCreatedWorkerIds.first, createdWorker.id)
        XCTAssertTrue(recoveredDraft.selectedWorkerIds.contains(env.w1.id))
        XCTAssertTrue(recoveredDraft.selectedWorkerIds.contains(createdWorker.id))
        XCTAssertEqual(recoveredDraft.equipmentByWorkerId[env.w1.id], env.eq1.id)
        XCTAssertEqual(recoveredDraft.equipmentByWorkerId[createdWorker.id], env.eq2.id)
        XCTAssertEqual(recoveredDraft.customStartOverrides[createdWorker.id], 8 * 60 + 30)
        XCTAssertEqual(recoveredDraft.decodedCustomEndOverrides()[createdWorker.id] ?? nil, 12 * 60)
        XCTAssertTrue(recoveredDraft.nestedNewWorker.isOpen, "Lưu & thêm tiếp must preserve open nested form for next worker")
        XCTAssertTrue(recoveredDraft.nestedNewWorker.fullName.isEmpty)
        XCTAssertTrue(recoveredDraft.pendingDirectoryOperations.isEmpty)

        // Outbox mutation still valid with original operationId
        XCTAssertTrue(dbAfterWorkerCommit.pendingMutations.contains(where: { $0.operationId == workerOutbox.operationId }))

        // Operator completes attendance check-in cleanly with recovered draft (only 1 new worker, 2 sessions total)
        draft = recoveredDraft
        draft.nestedNewWorker.isOpen = false
        let submitOutcome = try CheckInSubmissionCoordinator.submitDraft(
            draft,
            currentSnapshot: dbAfterWorkerCommit,
            persistence: DurableSnapshotCoordinator(store: LocalDatabaseStore(directoryURL: env.dir)),
            draftStore: CheckInDraftStore(directoryURL: env.dir),
            now: vnDate(2026, 12, 28, 12, 30)
        )
        XCTAssertTrue(submitOutcome.didClearDraft)
        XCTAssertEqual(submitOutcome.committedSnapshot.workers.filter { $0.fullName == "Nguyễn Văn An" }.count, 2, "Only original w1 + 1 newly created worker")
        XCTAssertEqual(submitOutcome.committedSnapshot.sessions.count, 2)
    }

    func testEquipmentCreationRestorationAndStorageFailureRecoveryInBothPickers() throws {
        let now = vnDate(2026, 12, 28, 9, 20)
        let env = try makeEnv(now: now)
        defer { try? FileManager.default.removeItem(at: env.dir) }

        // A. Draft persistence failure BEFORE equipment creation aborts cleanly with ZERO DB mutations
        let failingStore = CheckInDraftStore(directoryURL: env.dir) { _, _ in
            throw NSError(domain: "ENOSPC", code: 28, userInfo: [NSLocalizedDescriptionKey: "Disk full"])
        }
        let baseDraft = CheckInDraft(
            siteId: env.site.id,
            workDate: WorkDate(year: 2026, month: 12, day: 28),
            selectedWorkerIds: [env.w1.id],
            sharedStartMinute: 8 * 60
        )
        XCTAssertThrowsError(try CheckInSubmissionCoordinator.registerOrRestoreEquipmentInDraft(
            baseDraft,
            rawCode: "IL99",
            targetWorkerId: env.w1.id,
            targetsNestedNewWorker: false,
            currentSnapshot: env.db,
            persistence: env.persistence,
            draftStore: failingStore,
            now: now
        ))
        let diskAfterBlocked = try LocalDatabaseStore(directoryURL: env.dir).load()
        XCTAssertFalse(diskAfterBlocked.equipment.contains(where: { $0.code == "IL99" }))

        // B. Equipment creation inside nested worker form interrupted AFTER DB commit, BEFORE draft association
        var nestedDraft = baseDraft
        nestedDraft.nestedNewWorker = NestedNewWorkerDraft(isOpen: true, fullName: "Phạm Thị Hoa", identifierText: "1993")
        try env.draftStore.save(nestedDraft)

        XCTAssertThrowsError(try CheckInSubmissionCoordinator.registerOrRestoreEquipmentInDraft(
            nestedDraft,
            rawCode: "EX05",
            targetWorkerId: nil,
            targetsNestedNewWorker: true,
            currentSnapshot: env.db,
            persistence: env.persistence,
            draftStore: env.draftStore,
            now: now,
            faultHook: { point in
                if point == .afterDirectoryCommitBeforeDraftAssociation {
                    throw SimulatedCrash.registration(point)
                }
            }
        ))

        let dbAfterEqCreate = try LocalDatabaseStore(directoryURL: env.dir).load()
        let createdEX05 = try XCTUnwrap(dbAfterEqCreate.equipment.first(where: { $0.code == "EX05" && !$0.isDeleted }))
        XCTAssertEqual(dbAfterEqCreate.sessions.count, 0)
        XCTAssertEqual(dbAfterEqCreate.equipmentAssignments.count, 0)

        let recEqCreate = CheckInSubmissionCoordinator.reconcilePersistedDraft(
            siteId: env.site.id,
            against: dbAfterEqCreate,
            draftStore: CheckInDraftStore(directoryURL: env.dir),
            now: now
        )
        let draftAfterEX05 = try XCTUnwrap(recEqCreate.draft)
        XCTAssertEqual(recEqCreate.recoveredDirectoryEquipmentIds, [createdEX05.id])
        XCTAssertEqual(draftAfterEX05.nestedNewWorker.equipmentId, createdEX05.id, "Equipment created inside nested worker form must remain associated with that form")
        XCTAssertEqual(draftAfterEX05.nestedNewWorker.fullName, "Phạm Thị Hoa")

        // C. Restoring soft-deleted equipment (IL88) for ordinary worker row interrupted AFTER DB commit, BEFORE draft association
        XCTAssertThrowsError(try CheckInSubmissionCoordinator.registerOrRestoreEquipmentInDraft(
            draftAfterEX05,
            rawCode: "il88",
            targetWorkerId: env.w1.id,
            targetsNestedNewWorker: false,
            currentSnapshot: dbAfterEqCreate,
            persistence: env.persistence,
            draftStore: env.draftStore,
            now: now,
            faultHook: { point in
                if point == .afterDirectoryCommitBeforeDraftAssociation {
                    throw SimulatedCrash.registration(point)
                }
            }
        ))

        let dbAfterRestore = try LocalDatabaseStore(directoryURL: env.dir).load()
        let restoredIL88 = try XCTUnwrap(dbAfterRestore.equipment.first(where: { $0.code == "IL88" && !$0.isDeleted }))
        XCTAssertEqual(restoredIL88.id, env.deletedEq.id, "Restoring soft-deleted equipment must preserve its original UUID")
        XCTAssertEqual(dbAfterRestore.equipment.filter { $0.code == "IL88" }.count, 1)

        let recRestore = CheckInSubmissionCoordinator.reconcilePersistedDraft(
            siteId: env.site.id,
            against: dbAfterRestore,
            draftStore: CheckInDraftStore(directoryURL: env.dir),
            now: now
        )
        let finalDraft = try XCTUnwrap(recRestore.draft)
        XCTAssertEqual(recRestore.recoveredDirectoryEquipmentIds, [env.deletedEq.id])
        XCTAssertEqual(finalDraft.equipmentByWorkerId[env.w1.id], env.deletedEq.id)
        XCTAssertEqual(finalDraft.nestedNewWorker.equipmentId, createdEX05.id)
    }

    func testBackwardCompatibilityDecodingBuild40AndBuild41DraftJSON() throws {
        let now = vnDate(2026, 12, 28, 9, 0)
        let siteId = UUID()
        let workerId = UUID()
        let eqId = UUID()
        // Encode an actual draft and remove `pendingDirectoryOperations` to simulate an exact Build 40/41 file on disk
        let sample = CheckInDraft(
            siteId: siteId,
            workDate: WorkDate(year: 2026, month: 12, day: 28),
            selectedWorkerIds: [workerId],
            equipmentByWorkerId: [workerId: eqId],
            sharedStartMinute: 480,
            createdAt: now,
            updatedAt: now
        )
        let encoded = try SelfHostedJSONCodec.makeLocalFastEncoder().encode(sample)
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        obj.removeValue(forKey: "pendingDirectoryOperations")
        let legacyJSON = try JSONSerialization.data(withJSONObject: obj)

        let decoded = try SelfHostedJSONCodec.makeDecoder().decode(CheckInDraft.self, from: legacyJSON)
        XCTAssertEqual(decoded.siteId, siteId)
        XCTAssertEqual(decoded.selectedWorkerIds, [workerId])
        XCTAssertEqual(decoded.equipmentByWorkerId[workerId], eqId)
        XCTAssertTrue(decoded.pendingDirectoryOperations.isEmpty)
        XCTAssertTrue(decoded.hasMeaningfulChanges)
    }
}
