import Foundation
import XCTest
@testable import ILTimesheetCore

final class CheckOutRecoveryTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("il-checkout-recovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func vnDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        let tz = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        cal.timeZone = tz
        var comps = DateComponents()
        comps.calendar = cal
        comps.timeZone = tz
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        return comps.date!
    }

    func testWallClockVsElapsedDurationFormatting() {
        XCTAssertEqual(MinuteFormatter.formatWallClockVietnamese(7 * 60 + 30), "7h30")
        XCTAssertEqual(MinuteFormatter.formatWallClockVietnamese(11 * 60 + 45), "11h45")
        XCTAssertEqual(MinuteFormatter.formatWallClockVietnamese(12 * 60), "12h00")
        XCTAssertEqual(MinuteFormatter.formatWallClockVietnamese(13 * 60), "13h00")
        XCTAssertEqual(MinuteFormatter.formatWallClockRangeVietnamese(startMinute: 450, endMinute: 720), "7h30–12h00")
        XCTAssertEqual(MinuteFormatter.formatWallClockRangeVietnamese(startMinute: 780, endMinute: 1020), "13h00–17h00")
        XCTAssertEqual(MinuteFormatter.formatDurationHMM(35), "0:35")
        XCTAssertEqual(MinuteFormatter.formatDurationHMM(240), "4:00")
        XCTAssertEqual(MinuteFormatter.formatDurationHMM(255), "4:15")
        XCTAssertEqual(MinuteFormatter.formatDurationHMM(510), "8:30")
        XCTAssertEqual(MinuteFormatter.formatDurationHMM(182 * 60 + 35), "182:35")
    }

    func testIndependentCheckInAndCheckOutDraftsCoexistAndPreserveCustomTimes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let siteId = UUID()
        let checkInStore = CheckInDraftStore(directoryURL: dir)
        let checkOutStore = CheckOutDraftStore(directoryURL: dir)

        let today = WorkDate(year: 2026, month: 12, day: 28)
        let w1 = UUID()
        let s1 = UUID()

        let inDraft = CheckInDraft(siteId: siteId, workDate: today, selectedWorkerIds: [w1], sharedStartMinute: 480)
        let outDraft = CheckOutDraft(
            siteId: siteId,
            workDate: today,
            selectedSessionIds: [s1],
            sharedEndMinute: 1005, // explicit 16:45
            useCurrentTime: false,
            didManuallyEditSharedEnd: true,
            customEndOverridesBySessionId: [s1: 990] // explicit 16:30
        )

        try checkInStore.save(inDraft)
        try checkOutStore.save(outDraft)

        // Discarding check-in draft MUST NOT affect checkout draft
        try checkInStore.clear(forSiteId: siteId)
        XCTAssertNil(checkInStore.load(forSiteId: siteId))
        let loadedOut = try XCTUnwrap(checkOutStore.load(forSiteId: siteId))
        XCTAssertEqual(loadedOut.sharedEndMinute, 1005)
        XCTAssertEqual(loadedOut.customEndOverridesBySessionId[s1], 990)
        XCTAssertEqual(loadedOut.selectedSessionIds, [s1])

        // Re-save check-in and clear checkout -> check-in remains intact
        try checkInStore.save(inDraft)
        try checkOutStore.clear(forSiteId: siteId)
        XCTAssertNil(checkOutStore.load(forSiteId: siteId))
        XCTAssertEqual(checkInStore.load(forSiteId: siteId)?.selectedWorkerIds, [w1])
    }

    func testSessionSpecificIdentityProtectionNeverClosesWorkerNewerSession() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let siteId = UUID()
        let today = WorkDate(year: 2026, month: 12, day: 28)
        let now = vnDate(2026, 12, 28, 16, 0)

        var db = DatabaseSnapshot()
        let site = WorkSite(id: siteId, name: "Trịnh Xá", isLegacyDefault: true)
        let worker = Worker(fullName: "Nguyễn Văn An", birthYear: 1990, siteId: siteId)
        let eq1 = Equipment(code: "IL01", siteId: siteId)
        let eq2 = Equipment(code: "IL02", siteId: siteId)
        // Session S1 was already completed earlier (7:30-11:30); worker then started NEW session S2 (13:00-active)
        let s1 = AttendanceSession(
            workerId: worker.id, workDate: today, startMinute: 450, endMinute: 690,
            state: .completed, equipmentId: eq1.id, siteId: siteId, revision: 2
        )
        let s2 = AttendanceSession(
            workerId: worker.id, workDate: today, startMinute: 780, endMinute: nil,
            state: .active, equipmentId: eq2.id, siteId: siteId, revision: 1
        )
        db.sites = [site]
        db.workers = [worker]
        db.equipment = [eq1, eq2]
        db.sessions = [s1, s2]

        // Earlier checkout draft targeted S1 specifically
        let draft = CheckOutDraft(
            siteId: siteId,
            workDate: today,
            selectedSessionIds: [s1.id],
            sessionContextBySessionId: [
                s1.id: CheckOutDraftSessionContext(
                    sessionId: s1.id, workerId: worker.id, workerLabel: worker.fullName,
                    startMinute: 450, equipmentId: eq1.id, equipmentCode: "IL01", baseRevision: 1
                )
            ],
            sharedEndMinute: 700
        )

        let reval = CheckOutDraftStore.revalidate(draft: draft, against: db, now: now)
        XCTAssertTrue(reval.externallyCompletedSessionIds.contains(s1.id))
        XCTAssertTrue(reval.conflicts.contains(where: { $0.kind == .workerStartedNewSession }))

        // Submitting the stale S1 draft MUST NOT touch S2!
        let localStore = LocalDatabaseStore(directoryURL: dir)
        try localStore.save(db)
        let persistence = DurableSnapshotCoordinator(store: localStore)
        let draftStore = CheckOutDraftStore(directoryURL: dir)

        let outcome = try CheckOutSubmissionCoordinator.submitDraft(
            draft, currentSnapshot: db, persistence: persistence, draftStore: draftStore, now: now
        )
        XCTAssertTrue(outcome.succeededSessionIds.isEmpty)
        XCTAssertEqual(outcome.failures.count, 1)
        let liveS2 = try XCTUnwrap(outcome.committedSnapshot.sessions.first(where: { $0.id == s2.id }))
        XCTAssertEqual(liveS2.state, .active, "Worker's newer session S2 MUST remain active and untouched")
        XCTAssertNil(liveS2.endMinute)
    }

    func testCrashSafeCheckoutFaultInjectionPreCommitPostCommitAndCleanupFailure() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let siteId = UUID()
        let today = WorkDate(year: 2026, month: 12, day: 28)
        let startNow = vnDate(2026, 12, 28, 8, 0)
        let checkoutNow = vnDate(2026, 12, 28, 16, 20)

        var db = DatabaseSnapshot()
        db.sites = [WorkSite(id: siteId, name: "Trịnh Xá", isLegacyDefault: true)]
        let w1 = Worker(fullName: "Trần Văn A", birthYear: 1988, siteId: siteId)
        let w2 = Worker(fullName: "Lê Thị B", birthYear: 1991, siteId: siteId)
        let eq1 = Equipment(code: "IL10", siteId: siteId)
        let eq2 = Equipment(code: "IL11", siteId: siteId)
        db.workers = [w1, w2]
        db.equipment = [eq1, eq2]

        let s1 = try AttendanceService.startRealTimeSession(in: &db, workerId: w1.id, equipmentId: eq1.id, siteId: siteId, startTime: startNow, now: startNow)
        // w2 starts at 16:40 (future start today) -> checkout at 16:20 MUST fail prematurely for w2 while succeeding for w1!
        let futureStart = vnDate(2026, 12, 28, 16, 40)
        let s2 = try AttendanceService.startRealTimeSession(in: &db, workerId: w2.id, equipmentId: eq2.id, siteId: siteId, startTime: futureStart, allowFutureStartToday: true, now: checkoutNow)

        let localStore = LocalDatabaseStore(directoryURL: dir)
        try localStore.save(db)
        let persistence = DurableSnapshotCoordinator(store: localStore)

        // 1. Pre-commit storage failure MUST abort with ZERO DB mutations
        let failingDraftStore = CheckOutDraftStore(directoryURL: dir, writeHandler: { _, _ in
            throw NSError(domain: "TestDiskFull", code: 28)
        })
        let initialDraft = CheckOutDraft(
            siteId: siteId,
            workDate: today,
            selectedSessionIds: [s1.id, s2.id],
            sharedEndMinute: 16 * 60 + 15,
            didManuallyEditSharedEnd: true
        )
        XCTAssertThrowsError(
            try CheckOutSubmissionCoordinator.submitDraft(
                initialDraft, currentSnapshot: db, persistence: persistence, draftStore: failingDraftStore, now: checkoutNow
            )
        )
        XCTAssertEqual(try localStore.load().sessions.first(where: { $0.id == s1.id })?.state, .active)

        // 2. Crash AFTER pre-commit draft save, BEFORE DB commit -> restart preserves EXACT original operationIds & frozen targetEndMinute
        let draftStore = CheckOutDraftStore(directoryURL: dir)
        enum SimulatedCrash: Error { case killed }
        XCTAssertThrowsError(
            try CheckOutSubmissionCoordinator.submitDraft(
                initialDraft,
                currentSnapshot: db,
                persistence: persistence,
                draftStore: draftStore,
                now: checkoutNow,
                faultHook: { point in
                    if point == .afterPreCommitDraftSaveBeforeCheckoutCommit { throw SimulatedCrash.killed }
                }
            )
        )
        let laterClock = vnDate(2026, 12, 28, 17, 5)
        let recAfterPreCrash = CheckOutSubmissionCoordinator.reconcilePersistedDraft(
            siteId: siteId, against: try localStore.load(), draftStore: draftStore, now: laterClock
        )
        let restoredDraft = try XCTUnwrap(recAfterPreCrash.draft)
        XCTAssertEqual(recAfterPreCrash.uncommittedInterruptedSessionIds.count, 2)
        let savedOpIdS1 = try XCTUnwrap(restoredDraft.unresolvedSubmissions.first(where: { $0.sessionId == s1.id })?.sessionOperationId)
        let savedTargetS1 = try XCTUnwrap(restoredDraft.unresolvedSubmissions.first(where: { $0.sessionId == s1.id })?.targetEndMinute)
        XCTAssertEqual(savedTargetS1, 16 * 60 + 15, "Frozen submitted checkout time MUST NOT shift when clock advances")

        // 3. Partial success retry with EXACT original operationId: s1 succeeds (at frozen 16:15), s2 fails (premature before 16:40)
        let partialOutcome = try CheckOutSubmissionCoordinator.submitDraft(
            restoredDraft, currentSnapshot: try localStore.load(), persistence: persistence, draftStore: draftStore, now: checkoutNow
        )
        XCTAssertEqual(partialOutcome.succeededSessionIds, [s1.id])
        XCTAssertEqual(partialOutcome.failures.map(\.sessionId), [s2.id])
        XCTAssertTrue(
            partialOutcome.committedSnapshot.pendingMutations.contains(where: { $0.entity == .session && $0.entityId == s1.id && $0.operationId == savedOpIdS1 }),
            "Outbox MUST record exact pre-allocated sessionOperationId"
        )
        XCTAssertEqual(partialOutcome.remainingDraft?.selectedSessionIds, [s2.id])

        // 4. Post-commit draft cleanup failure MUST still return committedSnapshot so subsequent mutations never overwrite committed checkout!
        let cleanupFailStore = CheckOutDraftStore(directoryURL: dir, clearHandler: { _ in
            throw NSError(domain: "CleanupDenied", code: 13)
        })
        let s2ReadyTime = vnDate(2026, 12, 28, 17, 15)
        let s2Draft = CheckOutDraft(siteId: siteId, workDate: today, selectedSessionIds: [s2.id], sharedEndMinute: 17 * 60 + 15)
        let cleanupFailOutcome = try CheckOutSubmissionCoordinator.submitDraft(
            s2Draft, currentSnapshot: partialOutcome.committedSnapshot, persistence: persistence, draftStore: cleanupFailStore, now: s2ReadyTime
        )
        XCTAssertEqual(cleanupFailOutcome.succeededSessionIds, [s2.id])
        XCTAssertNotNil(cleanupFailOutcome.draftStorageError)
        XCTAssertEqual(cleanupFailOutcome.committedSnapshot.sessions.first(where: { $0.id == s2.id })?.state, .completed)

        // Next restart reconciles the committed-awaiting-sync checkout and clears stale draft cleanly
        let finalRec = CheckOutSubmissionCoordinator.reconcilePersistedDraft(
            siteId: siteId, against: cleanupFailOutcome.committedSnapshot, draftStore: draftStore, now: s2ReadyTime
        )
        XCTAssertNil(finalRec.draft)
        XCTAssertTrue(finalRec.committedLocalAwaitingSyncSessionIds.contains(s2.id))
    }

    func testPreviousDayCheckoutDraftAndDiscardPreservesUnresolvedSubmissions() {
        let siteId = UUID()
        let yesterday = WorkDate(year: 2026, month: 12, day: 27)
        let todayNow = vnDate(2026, 12, 28, 9, 0)
        let w1 = Worker(fullName: "Phạm Thị C", birthYear: 1985, siteId: siteId)
        let s1 = AttendanceSession(workerId: w1.id, workDate: yesterday, startMinute: 480, endMinute: nil, state: .incomplete, equipmentId: nil, siteId: siteId)
        var db = DatabaseSnapshot()
        db.workers = [w1]
        db.sessions = [s1]

        let sub = UnresolvedCheckOutSubmission(
            sessionId: s1.id, workerId: w1.id, workerLabel: w1.fullName,
            assignmentId: nil, sessionOperationId: UUID(), assignmentOperationId: nil,
            workDate: yesterday, siteId: siteId, startMinute: 480, targetEndMinute: 1020,
            baseRevision: 1, equipmentId: nil, equipmentCode: nil
        )
        let extraSession = UUID()
        let draft = CheckOutDraft(
            siteId: siteId, workDate: yesterday,
            selectedSessionIds: [s1.id, extraSession],
            sharedEndMinute: 1020,
            unresolvedSubmissions: [sub]
        )

        // Discarding ordinary work MUST retain the unresolved submission!
        let afterDiscard = draft.discardingOrdinaryWork(now: todayNow)
        XCTAssertNotNil(afterDiscard)
        XCTAssertEqual(afterDiscard?.selectedSessionIds, [s1.id])
        XCTAssertEqual(afterDiscard?.unresolvedSubmissions.map(\.sessionOperationId), [sub.sessionOperationId])

        // Revalidating previous-day draft flags previousDayDraft & incomplete rollover without fabricating hours
        let reval = CheckOutDraftStore.revalidate(draft: draft, against: db, now: todayNow)
        XCTAssertTrue(reval.isPreviousDayDraft)
        XCTAssertTrue(reval.conflicts.contains(where: { $0.kind == .previousDayDraft }))
        XCTAssertTrue(reval.conflicts.contains(where: { $0.kind == .sessionIncompleteRolledOver }))
    }

    func testV2101P1ExactIntentOperationIdentityAndRemoteContextProtection() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("il_checkout_v2101_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let localStore = LocalDatabaseStore(directoryURL: dir)
        let persistence = DurableSnapshotCoordinator(store: localStore)
        let draftStore = CheckOutDraftStore(directoryURL: dir)

        let siteId = UUID()
        let today = WorkDate(year: 2026, month: 12, day: 28)
        let w1 = Worker(fullName: "Nguyễn Thị An", birthYear: 1990, siteId: siteId)
        let w2 = Worker(fullName: "Trần Văn Bình", birthYear: 1988, siteId: siteId)
        let eq1 = Equipment(code: "IL04", siteId: siteId)
        let eq2 = Equipment(code: "IL09", siteId: siteId)
        let eq3 = Equipment(code: "IL13", siteId: siteId)

        var s1 = AttendanceSession(workerId: w1.id, workDate: today, startMinute: 8 * 60, endMinute: nil, state: .active, equipmentId: eq1.id, siteId: siteId, revision: 1)
        let s2 = AttendanceSession(workerId: w2.id, workDate: today, startMinute: 8 * 60, endMinute: nil, state: .active, equipmentId: eq2.id, siteId: siteId, revision: 1)
        let a1 = EquipmentAssignment(equipmentId: eq1.id, workerId: w1.id, workDate: today, sessionId: s1.id, assignedAt: vnDate(2026, 12, 28, 8, 0), returnedAt: nil)
        let a2 = EquipmentAssignment(equipmentId: eq2.id, workerId: w2.id, workDate: today, sessionId: s2.id, assignedAt: vnDate(2026, 12, 28, 8, 0), returnedAt: nil)

        var seedDb = DatabaseSnapshot()
        seedDb.sites = [WorkSite(id: siteId, name: "Trịnh Xá", isLegacyDefault: true)]
        seedDb.workers = [w1, w2]
        seedDb.equipment = [eq1, eq2, eq3]
        seedDb.sessions = [s1, s2]
        seedDb.equipmentAssignments = [a1, a2]
        try localStore.save(seedDb)

        // --- P1 #1: Submit checkout at 16:30, interrupt BEFORE local commit, advance clock to 17:10 ---
        let submitAt1630 = vnDate(2026, 12, 28, 16, 30)
        let initialDraft = CheckOutDraft(
            siteId: siteId,
            workDate: today,
            selectedSessionIds: [s1.id],
            sessionContextBySessionId: [
                s1.id: CheckOutDraftSessionContext(
                    sessionId: s1.id, workerId: w1.id, workerLabel: w1.fullName,
                    startMinute: s1.startMinute, equipmentId: eq1.id, equipmentCode: eq1.code, baseRevision: 1
                )
            ],
            sharedEndMinute: 16 * 60 + 30,
            useCurrentTime: true
        )
        XCTAssertThrowsError(try CheckOutSubmissionCoordinator.submitDraft(
            initialDraft,
            currentSnapshot: try localStore.load(),
            persistence: persistence,
            draftStore: draftStore,
            now: submitAt1630,
            faultHook: { point in
                if point == .afterPreCommitDraftSaveBeforeCheckoutCommit {
                    throw NSError(domain: "SimulatedCrash", code: 99)
                }
            }
        ))

        let later1710 = vnDate(2026, 12, 28, 17, 10)
        let restored = try XCTUnwrap(CheckOutSubmissionCoordinator.reconcilePersistedDraft(
            siteId: siteId, against: try localStore.load(), draftStore: draftStore, now: later1710
        ).draft)
        let origSub = try XCTUnwrap(restored.unresolvedSubmissions.first(where: { $0.sessionId == s1.id }))
        XCTAssertEqual(origSub.targetEndMinute, 16 * 60 + 30)

        // Explicit edit to 17:00 WITHOUT reconciliation MUST NOT reuse origSub.sessionOperationId with 17:00!
        var editedDraft = restored
        editedDraft.customEndOverridesBySessionId[s1.id] = 17 * 60
        let blockedEditOutcome = try CheckOutSubmissionCoordinator.submitDraft(
            editedDraft,
            currentSnapshot: try localStore.load(),
            persistence: persistence,
            draftStore: draftStore,
            now: later1710
        )
        XCTAssertTrue(blockedEditOutcome.succeededSessionIds.isEmpty)
        XCTAssertEqual(blockedEditOutcome.failures.count, 1)
        let preservedSub = try XCTUnwrap(blockedEditOutcome.remainingDraft?.unresolvedSubmissions.first(where: { $0.sessionId == s1.id }))
        XCTAssertEqual(preservedSub.sessionOperationId, origSub.sessionOperationId, "Original opId MUST stay intact")
        XCTAssertEqual(preservedSub.targetEndMinute, 16 * 60 + 30, "Original submitted target MUST NEVER mutate under same opId")

        // After authoritative reconciliation confirms prior op never committed, changing to 17:00 MUST mint BRAND-NEW operation IDs!
        let reconciledNewIntent = try CheckOutSubmissionCoordinator.submitDraft(
            editedDraft,
            currentSnapshot: try localStore.load(),
            persistence: persistence,
            draftStore: draftStore,
            now: later1710,
            reconciledIntentSessionIds: [s1.id]
        )
        XCTAssertEqual(reconciledNewIntent.succeededSessionIds, [s1.id])
        let committedS1 = try XCTUnwrap(reconciledNewIntent.committedSnapshot.sessions.first(where: { $0.id == s1.id }))
        XCTAssertEqual(committedS1.state, .completed)
        XCTAssertEqual(committedS1.endMinute, 17 * 60)
        let outboxS1 = try XCTUnwrap(reconciledNewIntent.committedSnapshot.pendingMutations.first(where: { $0.entity == .session && $0.entityId == s1.id }))
        XCTAssertNotEqual(outboxS1.operationId, origSub.sessionOperationId, "Changed intent MUST mint a brand-new operationId, NEVER reusing 16:30 opId")

        // --- P1 #2: Preserved baseline detects remote edit on s1 while allowing unaffected s2 in same batch! ---
        s1 = AttendanceSession(id: UUID(), workerId: w1.id, workDate: today, startMinute: 8 * 60, endMinute: nil, state: .active, equipmentId: eq1.id, siteId: siteId, revision: 1)
        var batchDb = seedDb
        batchDb.sessions = [s1, s2]
        batchDb.equipmentAssignments = [
            EquipmentAssignment(equipmentId: eq1.id, workerId: w1.id, workDate: today, sessionId: s1.id, assignedAt: vnDate(2026, 12, 28, 8, 0), returnedAt: nil),
            a2
        ]
        try localStore.save(batchDb)

        let batchDraft = CheckOutDraft(
            siteId: siteId,
            workDate: today,
            selectedSessionIds: [s1.id, s2.id],
            sessionContextBySessionId: [
                s1.id: CheckOutDraftSessionContext(sessionId: s1.id, workerId: w1.id, workerLabel: w1.fullName, startMinute: 8 * 60, equipmentId: eq1.id, equipmentCode: eq1.code, baseRevision: 1),
                s2.id: CheckOutDraftSessionContext(sessionId: s2.id, workerId: w2.id, workerLabel: w2.fullName, startMinute: 8 * 60, equipmentId: eq2.id, equipmentCode: eq2.code, baseRevision: 1)
            ],
            sharedEndMinute: 16 * 60 + 30
        )

        // Another device edits s1's revision + startMinute (8:00 -> 8:30) and swaps equipment (IL04 -> IL13)!
        batchDb.sessions[0].startMinute = 8 * 60 + 30
        batchDb.sessions[0].equipmentId = eq3.id
        batchDb.sessions[0].revision = 2
        try localStore.save(batchDb)

        let reval = CheckOutDraftStore.revalidate(draft: batchDraft, against: batchDb, now: submitAt1630)
        XCTAssertTrue(reval.conflicts.contains(where: { $0.sessionId == s1.id && $0.kind == .equipmentCustodyChanged }))
        XCTAssertTrue(reval.conflicts.contains(where: { $0.sessionId == s1.id && $0.kind == .sessionEditedRemotely }))
        XCTAssertFalse(reval.conflicts.contains(where: { $0.sessionId == s2.id }))

        // Submitting without acknowledging s1 MUST block ONLY s1 while committing unaffected s2 cleanly!
        let partialBatch = try CheckOutSubmissionCoordinator.submitDraft(
            batchDraft,
            currentSnapshot: try localStore.load(),
            persistence: persistence,
            draftStore: draftStore,
            now: submitAt1630
        )
        XCTAssertEqual(partialBatch.succeededSessionIds, [s2.id])
        XCTAssertEqual(partialBatch.failures.map(\.sessionId), [s1.id])
        XCTAssertEqual(partialBatch.committedSnapshot.sessions.first(where: { $0.id == s1.id })?.state, .active)
        XCTAssertEqual(partialBatch.committedSnapshot.sessions.first(where: { $0.id == s2.id })?.state, .completed)

        // After operator reviews & acknowledges s1's new baseline, s1 completes cleanly!
        let remainingS1Draft = try XCTUnwrap(partialBatch.remainingDraft)
        let ackOutcome = try CheckOutSubmissionCoordinator.submitDraft(
            remainingS1Draft,
            currentSnapshot: partialBatch.committedSnapshot,
            persistence: persistence,
            draftStore: draftStore,
            now: submitAt1630,
            acknowledgedContextSessionIds: [s1.id]
        )
        XCTAssertEqual(ackOutcome.succeededSessionIds, [s1.id])
        XCTAssertTrue(ackOutcome.didClearDraft)

        // --- P1 #3: Save-and-exit storage failure throws cleanly without claiming success ---
        let failingStore = CheckOutDraftStore(directoryURL: dir, writeHandler: { _, _ in
            throw NSError(domain: "DiskFull", code: 28)
        })
        XCTAssertThrowsError(try failingStore.save(batchDraft))
    }
}
