import Foundation
import Testing
@testable import ILTimesheetCore

@Suite("Durable Local Persistence & Crash-Recovery Guarantees (v2.7.5)")
struct PersistenceDurabilityTests {

    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("il-durability-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeBaselineSnapshot() -> (db: DatabaseSnapshot, siteId: UUID, equipment: [Equipment]) {
        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá")
        var eqs: [Equipment] = []
        for idx in 1...6 {
            if let eq = try? AttendanceService.findOrCreateEquipment(in: &db, code: String(format: "IL%02d", idx), siteId: site.id) {
                eqs.append(eq)
            }
        }
        return (db, site.id, eqs)
    }

    @Test("1. Offline worker creation survives immediate crash/restart without background flush")
    func offlineWorkerCreationSurvivesImmediateCrash() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = LocalDatabaseStore(directoryURL: dir)
        let coordinator = DurableSnapshotCoordinator(store: store)
        var (db, siteId, _) = makeBaselineSnapshot()
        _ = try coordinator.persist(db)

        // Commit worker creation synchronously — simulate immediate SIGKILL right after return (zero background flush)
        let committed = try coordinator.commit(current: db) { candidate in
            try AttendanceService.createWorker(
                in: &candidate,
                fullName: "Nguyễn Văn An",
                birthYear: 1985,
                cccd: "001085012345",
                siteId: siteId,
                notes: "Tạo ngoại tuyến"
            )
        }
        db = committed.snapshot
        let createdWorker = committed.value.worker

        // Fresh process launch reading directly from disk
        let restartedStore = LocalDatabaseStore(directoryURL: dir)
        let reloaded = try restartedStore.load()

        let foundWorker = reloaded.workers.first(where: { $0.id == createdWorker.id })
        #expect(foundWorker?.fullName == "Nguyễn Văn An")
        #expect(foundWorker?.cccd == "001085012345")
        let hasWorkerPending = reloaded.pendingMutations.contains(where: { $0.entity == .worker && $0.entityId == createdWorker.id })
        #expect(hasWorkerPending)
    }

    @Test("2. Offline grouped check-in survives immediate crash/restart with sessions, custody & outbox")
    func offlineGroupedCheckInSurvivesImmediateCrash() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = LocalDatabaseStore(directoryURL: dir)
        let coordinator = DurableSnapshotCoordinator(store: store)
        var (db, siteId, eqs) = makeBaselineSnapshot()
        var workerIds: [UUID] = []
        for i in 1...4 {
            let w = try AttendanceService.createWorker(in: &db, fullName: "Trần Văn \(i)", birthYear: 1980 + i, siteId: siteId).worker
            workerIds.append(w.id)
        }
        _ = try coordinator.persist(db)

        let today = WorkDate.today()
        let eqByWorker = Dictionary(uniqueKeysWithValues: zip(workerIds, eqs.prefix(4).map(\.id)))

        let committed = try coordinator.commitIfChanged(
            current: db,
            shouldPersist: { !$0.succeededWorkerIds.isEmpty }
        ) { candidate in
            AttendanceService.bulkRecordAttendance(
                in: &candidate,
                workerIds: workerIds,
                workDate: today,
                equipmentByWorker: eqByWorker,
                siteId: siteId,
                startMinute: 7 * 60 + 30,
                endMinute: nil,
                allowFutureStartToday: true
            )
        }
        #expect(committed.persisted == true)
        #expect(committed.value.succeededWorkerIds.count == 4)
        db = committed.snapshot

        // Immediate restart without any lifecycle flush
        let reloaded = try LocalDatabaseStore(directoryURL: dir).load()
        let activeSessions = reloaded.sessions.filter { !$0.isDeleted && $0.state == .active && $0.workDate == today }
        let activeAssignments = reloaded.equipmentAssignments.filter { $0.deletedAt == nil && $0.returnedAt == nil }
        #expect(activeSessions.count == 4)
        #expect(activeAssignments.count == 4)
        for s in activeSessions {
            let hasSessionPending = reloaded.pendingMutations.contains(where: { $0.entity == .session && $0.entityId == s.id })
            #expect(hasSessionPending)
        }
    }

    @Test("3. Grouped checkout and attendance editing survive immediate crash/restart")
    func groupedCheckoutAndEditingSurviveCrash() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let coordinator = DurableSnapshotCoordinator(store: LocalDatabaseStore(directoryURL: dir))
        var (db, siteId, eqs) = makeBaselineSnapshot()
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Lê Thị Hoa", birthYear: 1990, siteId: siteId).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Phạm Văn Minh", birthYear: 1988, siteId: siteId).worker
        let workDate = WorkDate(year: 2026, month: 12, day: 25)
        let startTime = workDate.toStartOfDayDate().addingTimeInterval(7 * 3600 + 30 * 60)
        let endTime = workDate.toStartOfDayDate().addingTimeInterval(11 * 3600 + 30 * 60)

        let checkInCommit = try coordinator.commit(current: db) { candidate in
            AttendanceService.bulkCheckIn(
                in: &candidate,
                workerIds: [w1.id, w2.id],
                equipmentByWorker: [w1.id: eqs[0].id, w2.id: eqs[1].id],
                siteId: siteId,
                startTime: startTime,
                now: startTime
            )
        }
        db = checkInCommit.snapshot
        #expect(checkInCommit.value.succeededWorkerIds.count == 2)

        // Grouped checkout
        let checkOutCommit = try coordinator.commit(current: db) { candidate in
            AttendanceService.bulkCheckOut(
                in: &candidate,
                workerIds: [w1.id, w2.id],
                operationalDate: workDate,
                endTime: endTime,
                now: endTime
            )
        }
        db = checkOutCommit.snapshot
        #expect(checkOutCommit.value.succeededWorkerIds.count == 2)

        // Structured edit on w1 (extend to 12:00)
        let w1Session = try #require(db.sessions.first(where: { $0.workerId == w1.id && !$0.isDeleted }))
        let editCommit = try coordinator.commit(current: db) { candidate in
            try AttendanceService.upsertStructuredSession(
                in: &candidate,
                sessionId: w1Session.id,
                workerId: w1.id,
                workDate: workDate,
                startMinute: 7 * 60 + 30,
                endMinute: 12 * 60,
                equipmentId: eqs[0].id,
                siteId: siteId,
                now: endTime.addingTimeInterval(3600)
            )
        }
        db = editCommit.snapshot

        // Reload after simulated crash
        let reloaded = try LocalDatabaseStore(directoryURL: dir).load()
        let reloadedW1 = try #require(reloaded.sessions.first(where: { $0.id == w1Session.id }))
        #expect(reloadedW1.state == .completed)
        #expect(reloadedW1.endMinute == 12 * 60)
        #expect(reloaded.equipmentAssignments.allSatisfy { $0.returnedAt != nil })
    }

    @Test("4. 20 rapid consecutive worker creations persist all 20 durably with monotonic generations")
    func rapidConsecutiveWorkerCreationsPersistAll() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let coordinator = DurableSnapshotCoordinator(store: LocalDatabaseStore(directoryURL: dir))
        var (db, siteId, _) = makeBaselineSnapshot()
        _ = try coordinator.persist(db)

        var createdIds: [UUID] = []
        var lastGen = coordinator.currentGeneration
        for i in 1...20 {
            let res = try coordinator.commit(current: db) { candidate in
                try AttendanceService.createWorker(
                    in: &candidate,
                    fullName: "Nguyễn Nhanh \(i)",
                    birthYear: 1975 + (i % 20),
                    siteId: siteId
                )
            }
            db = res.snapshot
            createdIds.append(res.value.worker.id)
            #expect(res.generation == lastGen + 1)
            lastGen = res.generation
        }

        let reloaded = try LocalDatabaseStore(directoryURL: dir).load()
        for id in createdIds {
            #expect(reloaded.workers.contains(where: { $0.id == id }))
            let hasPending = reloaded.pendingMutations.contains(where: { $0.entity == .worker && $0.entityId == id })
            #expect(hasPending)
        }
        #expect(reloaded.workers.count == 20)
    }

    @Test("5. Interleaved ordinary commits and transactional worker-day drafts do not overwrite each other")
    func interleavedOrdinaryAndTransactionalWrites() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let coordinator = DurableSnapshotCoordinator(store: LocalDatabaseStore(directoryURL: dir))
        var (db, siteId, eqs) = makeBaselineSnapshot()
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Hoàng Văn A", birthYear: 1982, siteId: siteId).worker
        let workDate = WorkDate(year: 2026, month: 12, day: 24)
        let now = workDate.toStartOfDayDate().addingTimeInterval(18 * 3600)
        _ = try coordinator.persist(db)

        // Transactional worker-day draft routed through coordinator.persist (matches AppStore.applyWorkerDayDraftResult)
        let draftSession = AttendanceSession(
            workerId: w1.id,
            workDate: workDate,
            startMinute: 7 * 60 + 30,
            endMinute: 11 * 60 + 30,
            state: .completed,
            equipmentId: eqs[0].id,
            siteId: siteId,
            source: .iosApp
        )
        _ = try AttendanceService.commitWorkerDayDraft(
            in: &db,
            workerId: w1.id,
            workDate: workDate,
            draftSessions: [draftSession],
            baselineRevisions: [:],
            now: now,
            persistSnapshot: { candidate in
                try coordinator.persist(candidate)
            }
        )

        // Interleaved ordinary commit right after draft commit
        let w2Commit = try coordinator.commit(current: db) { candidate in
            try AttendanceService.createWorker(in: &candidate, fullName: "Vũ Thị B", birthYear: 1986, siteId: siteId)
        }
        db = w2Commit.snapshot

        // Second transactional draft edit on w1 adding afternoon session
        let existingSessions = db.sessions.filter { $0.workerId == w1.id && $0.workDate == workDate && !$0.isDeleted }
        let baselineRevs = Dictionary(uniqueKeysWithValues: existingSessions.map { ($0.id, $0.revision) })
        let afternoon = AttendanceSession(
            workerId: w1.id,
            workDate: workDate,
            startMinute: 13 * 60,
            endMinute: 17 * 60,
            state: .completed,
            equipmentId: eqs[1].id,
            siteId: siteId,
            source: .iosApp
        )
        _ = try AttendanceService.commitWorkerDayDraft(
            in: &db,
            workerId: w1.id,
            workDate: workDate,
            draftSessions: existingSessions + [afternoon],
            baselineRevisions: baselineRevs,
            now: now,
            persistSnapshot: { candidate in
                try coordinator.persist(candidate)
            }
        )

        // Reload and verify BOTH w2 AND both of w1's sessions exist intact
        let reloaded = try LocalDatabaseStore(directoryURL: dir).load()
        #expect(reloaded.workers.contains(where: { $0.id == w2Commit.value.worker.id }))
        let reloadedW1Sessions = reloaded.sessions.filter { $0.workerId == w1.id && !$0.isDeleted }
        #expect(reloadedW1Sessions.count == 2)
        #expect(FileManager.default.fileExists(atPath: coordinator.store.backupURL.path))
    }

    @Test("6. Sync merges alongside local mutations reject stale generations without overwriting newer state")
    func syncAlongsideLocalMutationsRejectsStaleOverwrite() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let coordinator = DurableSnapshotCoordinator(store: LocalDatabaseStore(directoryURL: dir))
        var (db, siteId, _) = makeBaselineSnapshot()
        let baseGen = try coordinator.persist(db)

        // Capture a stale snapshot from generation `baseGen`
        let staleSnapshot = db

        // Local mutation advances generation
        let localCommit = try coordinator.commit(current: db) { candidate in
            try AttendanceService.createWorker(in: &candidate, fullName: "Đặng Văn Mới", birthYear: 1991, siteId: siteId)
        }
        db = localCommit.snapshot
        #expect(localCommit.generation > baseGen)

        // Attempt to persist stale snapshot with outdated `baseGen` -> MUST be rejected!
        let wroteStale = try coordinator.persistIfNotStale(staleSnapshot, expectedGeneration: baseGen)
        #expect(wroteStale == false)

        // Sync merge applying a remote worker preserves the local worker and advances generation
        var syncCandidate = db
        let remoteWorker = Worker(fullName: "Bùi Thị Remote", birthYear: 1989, siteId: siteId)
        let pullResp = SyncPullResponse(
            fullSnapshot: false,
            snapshot: nil,
            changes: [
                SyncChangeEntry(
                    seq: 42,
                    entity: .worker,
                    entityId: remoteWorker.id,
                    revision: 1,
                    payload: WireEntityPayload(worker: remoteWorker)
                )
            ],
            latestSeq: 42,
            serverTime: Date()
        )
        let emptyBatch = PreparedSyncBatch(
            deviceId: "test-device",
            sinceSeq: 0,
            operations: [],
            skippedConflictCount: 0,
            backfillSiteOwnership: false
        )
        _ = SelfHostedSyncEngine.mergeSyncResults(
            into: &syncCandidate,
            batch: emptyBatch,
            pushResponse: nil,
            pullResponse: pullResp
        )
        _ = try coordinator.persist(syncCandidate)
        db = syncCandidate

        let reloaded = try LocalDatabaseStore(directoryURL: dir).load()
        #expect(reloaded.workers.contains(where: { $0.id == localCommit.value.worker.id }))
        #expect(reloaded.workers.contains(where: { $0.id == remoteWorker.id }))
        #expect(reloaded.syncMetadata.lastSyncSeq == 42)
    }

    @Test("7. Simulated disk-write failure rejects mutation without mutating live db or corrupting disk")
    func simulatedDiskWriteFailurePreservesLiveAndOnDiskState() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        final class FailureSwitch: @unchecked Sendable {
            private let lock = NSLock()
            private var _shouldFail = false
            var shouldFail: Bool {
                get { lock.lock(); defer { lock.unlock() }; return _shouldFail }
                set { lock.lock(); defer { lock.unlock() }; _shouldFail = newValue }
            }
        }
        let failSwitch = FailureSwitch()

        let store = LocalDatabaseStore(directoryURL: dir) { data, url in
            if failSwitch.shouldFail {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC), userInfo: [NSLocalizedDescriptionKey: "Simulated disk full (ENOSPC)"])
            }
            try data.write(to: url, options: [.atomic])
        }
        let coordinator = DurableSnapshotCoordinator(store: store)
        var (db, siteId, _) = makeBaselineSnapshot()
        let initialWorker = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Ban Đầu", birthYear: 1980, siteId: siteId).worker
        let genBefore = try coordinator.persist(db)

        // Flip disk-failure switch ON
        failSwitch.shouldFail = true

        var caughtError: Error?
        do {
            let committed = try coordinator.commit(current: db) { candidate in
                try AttendanceService.createWorker(in: &candidate, fullName: "Không Được Lưu", birthYear: 1995, siteId: siteId)
            }
            db = committed.snapshot
        } catch {
            caughtError = error
        }

        // Must have thrown an error, NOT mutated live `db`, NOT advanced generation, and NOT corrupted disk
        #expect(caughtError != nil)
        #expect(coordinator.currentGeneration == genBefore)
        #expect(db.workers.count == 1)
        #expect(db.workers.first?.id == initialWorker.id)

        let reloaded = try LocalDatabaseStore(directoryURL: dir).load()
        #expect(reloaded.workers.count == 1)
        #expect(reloaded.workers.first?.id == initialWorker.id)
    }

    @Test("8. Recovery from corrupted primary snapshot transparently falls back to rolling .bak")
    func recoveryFromCorruptedPrimaryFallsBackToRollingBackup() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = LocalDatabaseStore(directoryURL: dir)
        let coordinator = DurableSnapshotCoordinator(store: store)
        var (db, siteId, _) = makeBaselineSnapshot()

        // First commit writes primary
        let first = try coordinator.commit(current: db) { candidate in
            try AttendanceService.createWorker(in: &candidate, fullName: "Nhân Công Một", birthYear: 1981, siteId: siteId)
        }
        db = first.snapshot

        // Second commit promotes first primary to rolling `.bak` and writes new primary
        let second = try coordinator.commit(current: db) { candidate in
            try AttendanceService.createWorker(in: &candidate, fullName: "Nhân Công Hai", birthYear: 1982, siteId: siteId)
        }
        db = second.snapshot
        #expect(FileManager.default.fileExists(atPath: store.backupURL.path))

        // Corrupt primary file with truncated invalid JSON
        try Data("{ corrupted json".utf8).write(to: store.primaryURL, options: [.atomic])

        // Loading must transparently recover from `.bak`
        let recovered = try store.load()
        #expect(recovered.workers.count == 1)
        #expect(recovered.workers.first?.id == first.value.worker.id)

        // Even if primary is completely deleted, `.bak` still recovers cleanly
        try FileManager.default.removeItem(at: store.primaryURL)
        let recoveredWithoutPrimary = try store.load()
        #expect(recoveredWithoutPrimary.workers.count == 1)
        #expect(recoveredWithoutPrimary.workers.first?.id == first.value.worker.id)
    }
}
