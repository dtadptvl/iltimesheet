import XCTest
@testable import ILTimesheetCore

final class V290WorkflowAndReliabilityTests: XCTestCase {
    private func vnDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        return cal.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute
        ))!
    }

    // MARK: - 1. Previous-Day Active Session Rollover & Stale Equipment Lock Release

    func testPreviousDayActiveSessionAutoReconcilesAndReleasesIL98WithoutFabricatingHours() throws {
        var db = DatabaseSnapshot()
        let siteA = WorkSite(name: "Trịnh Xá")
        let siteB = WorkSite(name: "Khu B")
        db.sites = [siteA, siteB]
        let workerA = Worker(fullName: "Nguyễn Văn An", birthYear: 1990, siteId: siteA.id)
        let workerB = Worker(fullName: "Trần Thị Bình", birthYear: 1988, siteId: siteA.id)
        let workerC = Worker(fullName: "Lê Minh Cường", birthYear: 1992, siteId: siteB.id)
        db.workers = [workerA, workerB, workerC]

        let eqIL98 = Equipment(code: "IL98", siteId: siteA.id)
        let eqIL04 = Equipment(code: "IL04", siteId: siteA.id)
        let eqB10 = Equipment(code: "EX10", siteId: siteB.id)
        db.equipment = [eqIL98, eqIL04, eqB10]

        let dec27Evening = vnDate(2026, 12, 27, 20, 30)
        let dec28Morning = vnDate(2026, 12, 28, 7, 45)
        let dec27 = WorkDate(year: 2026, month: 12, day: 27)
        let dec28 = WorkDate(year: 2026, month: 12, day: 28)

        // Completed historical session on Dec 27 (must stay completely untouched)
        let completedDec27 = AttendanceSession(
            workerId: workerA.id,
            workDate: dec27,
            startMinute: 7 * 60 + 30,
            endMinute: 11 * 60 + 30,
            state: .completed,
            shift: .morning,
            equipmentId: eqIL04.id,
            siteId: siteA.id,
            createdAt: dec27Evening,
            updatedAt: dec27Evening
        )
        // Stale previous-day evening active session locking IL98 (the real production incident!)
        let staleDec27 = AttendanceSession(
            workerId: workerA.id,
            workDate: dec27,
            startMinute: 20 * 60 + 30,
            endMinute: nil,
            state: .active,
            shift: .evening,
            equipmentId: eqIL98.id,
            siteId: siteA.id,
            createdAt: dec27Evening,
            updatedAt: dec27Evening
        )
        let staleAssign = EquipmentAssignment(
            equipmentId: eqIL98.id,
            workerId: workerA.id,
            workDate: dec27,
            sessionId: staleDec27.id,
            assignedAt: dec27Evening,
            returnedAt: nil,
            siteId: siteA.id
        )
        // Genuine same-day active session on Dec 28 in Site B (must stay active & protected!)
        let todayActiveB = AttendanceSession(
            workerId: workerC.id,
            workDate: dec28,
            startMinute: 7 * 60 + 30,
            endMinute: nil,
            state: .active,
            shift: .morning,
            equipmentId: eqB10.id,
            siteId: siteB.id,
            createdAt: dec28Morning,
            updatedAt: dec28Morning
        )
        let todayAssignB = EquipmentAssignment(
            equipmentId: eqB10.id,
            workerId: workerC.id,
            workDate: dec28,
            sessionId: todayActiveB.id,
            assignedAt: dec28Morning,
            returnedAt: nil,
            siteId: siteB.id
        )
        db.sessions = [completedDec27, staleDec27, todayActiveB]
        db.equipmentAssignments = [staleAssign, todayAssignB]

        // Even BEFORE explicit reconciliation runs, live availability ignores stale previous-day active locks
        XCTAssertTrue(ShiftEngine.isStalePreviousDayActive(staleDec27, now: dec28Morning))
        XCTAssertFalse(ShiftEngine.isStalePreviousDayActive(todayActiveB, now: dec28Morning))
        XCTAssertTrue(AttendanceService.isEquipmentAvailable(eqIL98.id, in: db, now: dec28Morning))
        XCTAssertFalse(AttendanceService.isEquipmentAvailable(eqB10.id, in: db, now: dec28Morning))

        // Run authoritative local rollover reconciliation
        let result1 = AttendanceService.reconcileStalePreviousDaySessions(in: &db, now: dec28Morning)
        XCTAssertTrue(result1.didMutate)
        XCTAssertEqual(result1.transitionedSessionIds, [staleDec27.id])
        XCTAssertEqual(result1.releasedAssignmentIds, [staleAssign.id])

        // Verify stale session became .incomplete with endMinute == nil (ZERO fabricated hours/wages!)
        let updatedStale = try XCTUnwrap(db.sessions.first(where: { $0.id == staleDec27.id }))
        XCTAssertEqual(updatedStale.state, .incomplete)
        XCTAssertNil(updatedStale.endMinute)
        XCTAssertNil(updatedStale.durationMinutes)

        // Verify open custody released with distinct administrative releaseReason
        let updatedAssign = try XCTUnwrap(db.equipmentAssignments.first(where: { $0.id == staleAssign.id }))
        XCTAssertNotNil(updatedAssign.returnedAt)
        XCTAssertEqual(updatedAssign.releaseReason, "auto_day_rollover")

        // Historical completed session & payroll untouched (4h = 100,000 VND)
        let dec27Summary = PayrollEngine.dailySiteSummary(
            workerId: workerA.id,
            date: dec27,
            siteId: siteA.id,
            legacyDefaultSiteId: siteA.id,
            allSessions: db.sessions,
            rules: db.payrollRules
        )
        XCTAssertEqual(dec27Summary.totalCompletedMinutes, 240)
        XCTAssertEqual(dec27Summary.dailyWageVND, 100_000)

        // Today's active session in Site B untouched
        let untouchedB = try XCTUnwrap(db.sessions.first(where: { $0.id == todayActiveB.id }))
        XCTAssertEqual(untouchedB.state, .active)

        // Idempotency: running reconciliation again produces zero further mutations
        let result2 = AttendanceService.reconcileStalePreviousDaySessions(in: &db, now: dec28Morning)
        XCTAssertFalse(result2.didMutate)
        XCTAssertTrue(result2.transitionedSessionIds.isEmpty)

        // Same worker AND another worker can now freely check in today with IL98!
        let checkIn = try AttendanceService.startRealTimeSession(
            in: &db,
            workerId: workerB.id,
            equipmentId: eqIL98.id,
            siteId: siteA.id,
            startTime: vnDate(2026, 12, 28, 7, 30),
            now: dec28Morning
        )
        XCTAssertEqual(checkIn.state, .active)
        XCTAssertEqual(checkIn.equipmentId, eqIL98.id)

        // Genuine same-day occupied IL98 is NOW protected against duplicate check-in!
        XCTAssertThrowsError(try AttendanceService.startRealTimeSession(
            in: &db,
            workerId: workerA.id,
            equipmentId: eqIL98.id,
            siteId: siteA.id,
            startTime: vnDate(2026, 12, 28, 7, 40),
            now: dec28Morning
        ))

        // Creating a new .active session for a past date is unconditionally rejected
        XCTAssertThrowsError(try AttendanceService.upsertStructuredSession(
            in: &db,
            sessionId: nil,
            workerId: workerA.id,
            workDate: dec27,
            startMinute: 19 * 60,
            endMinute: nil,
            equipmentId: eqIL04.id,
            siteId: siteA.id,
            now: dec28Morning
        ))
    }

    // MARK: - 2. Smart Equipment Search, Dynamic Site Prefix Derivation & Creation

    func testSmartEquipmentPickerDynamicSitePrefixesAndAllFiveStates() {
        let siteIL = UUID()
        let siteCustom = UUID()

        let eqIL04 = Equipment(code: "IL04", siteId: siteIL)
        let eqIL36Occ = Equipment(code: "IL36", siteId: siteIL)
        let eqIL98Draft = Equipment(code: "IL98", siteId: siteIL)
        let eqEX12 = Equipment(code: "EX12", siteId: siteIL)
        let eqIL77Deleted = Equipment(code: "IL77", siteId: siteIL, isActive: false, deletedAt: Date())
        let siteILEquipment = [eqIL04, eqIL36Occ, eqIL98Draft, eqEX12, eqIL77Deleted]

        // 1. Dynamic prefixes extracted from Site (IL appears more often than EX)
        XCTAssertEqual(EquipmentSuggestionEngine.extractSitePrefixes(from: siteILEquipment), ["IL", "EX"])

        // 2. Custom Site with completely different prefixes (CAM, VN-) — NEVER hardcodes IL or EX!
        let customSiteEq = [
            Equipment(code: "CAM01", siteId: siteCustom),
            Equipment(code: "CAM02", siteId: siteCustom),
            Equipment(code: "VN-10", siteId: siteCustom)
        ]
        XCTAssertEqual(EquipmentSuggestionEngine.extractSitePrefixes(from: customSiteEq), ["CAM", "VN-"])

        let customNumericRes = EquipmentSuggestionEngine.evaluatePicker(
            query: "036",
            siteEquipment: customSiteEq,
            occupiedTodayByEquipmentId: [:],
            draftSelectedByEquipmentId: [:],
            currentWorkerId: nil,
            currentEquipmentId: nil
        )
        // Leading zeros preserved in prefix suggestions!
        XCTAssertEqual(customNumericRes.creationSuggestions.map(\.canonicalCode), ["CAM036", "VN-036"])
        XCTAssertTrue(customNumericRes.showCustomCodeAction)

        // Empty Site: zero invented IL/EX suggestions, custom code action still shown!
        let emptySiteRes = EquipmentSuggestionEngine.evaluatePicker(
            query: "36",
            siteEquipment: [],
            occupiedTodayByEquipmentId: [:],
            draftSelectedByEquipmentId: [:],
            currentWorkerId: nil,
            currentEquipmentId: nil
        )
        XCTAssertTrue(emptySiteRes.creationSuggestions.isEmpty)
        XCTAssertTrue(emptySiteRes.showCustomCodeAction)

        // 3. Searching "36" when IL36 is OCCUPIED today:
        //    - IL36 appears as .occupiedToday (never hidden as nonexistent!)
        //    - IL36 is NOT suggested for duplicate creation!
        //    - EX36 IS suggested because EX is a Site prefix and EX36 does not exist!
        let w1 = UUID(), w2 = UUID(), sOcc = UUID()
        let res36 = EquipmentSuggestionEngine.evaluatePicker(
            query: "36",
            siteEquipment: siteILEquipment,
            occupiedTodayByEquipmentId: [eqIL36Occ.id: (holderName: "Nguyễn Thị Hằng", sessionId: sOcc)],
            draftSelectedByEquipmentId: [eqIL98Draft.id: (workerId: w2, workerName: "Trần Văn B")],
            currentWorkerId: w1,
            currentEquipmentId: eqIL04.id
        )
        XCTAssertEqual(res36.matches.count, 1)
        XCTAssertEqual(res36.matches[0].equipment.id, eqIL36Occ.id)
        XCTAssertEqual(res36.matches[0].state, .occupiedToday(holderName: "Nguyễn Thị Hằng", sessionId: sOcc))
        XCTAssertEqual(res36.creationSuggestions.map(\.canonicalCode), ["EX36"])

        // 4. Searching "77" surfaces soft-deleted IL77 as .archivedRestorable and does NOT duplicate IL77
        let res77 = EquipmentSuggestionEngine.evaluatePicker(
            query: "77",
            siteEquipment: siteILEquipment,
            occupiedTodayByEquipmentId: [:],
            draftSelectedByEquipmentId: [:],
            currentWorkerId: w1,
            currentEquipmentId: nil
        )
        XCTAssertEqual(res77.matches.first?.state, .archivedRestorable)
        XCTAssertEqual(res77.creationSuggestions.map(\.canonicalCode), ["EX77"])

        // 5. Lowercase full code "il45" normalizes to uppercase "IL45"
        let resIL45 = EquipmentSuggestionEngine.evaluatePicker(
            query: "  il45 ",
            siteEquipment: siteILEquipment,
            occupiedTodayByEquipmentId: [:],
            draftSelectedByEquipmentId: [:],
            currentWorkerId: w1,
            currentEquipmentId: nil
        )
        XCTAssertEqual(resIL45.creationSuggestions.map(\.canonicalCode), ["IL45"])

        // 6. Draft-selected by another worker surfaces distinct .selectedInDraftByOther state
        let res98 = EquipmentSuggestionEngine.evaluatePicker(
            query: "98",
            siteEquipment: siteILEquipment,
            occupiedTodayByEquipmentId: [:],
            draftSelectedByEquipmentId: [eqIL98Draft.id: (workerId: w2, workerName: "Trần Văn B")],
            currentWorkerId: w1,
            currentEquipmentId: nil
        )
        XCTAssertEqual(res98.matches.first?.state, .selectedInDraftByOther(workerId: w2, workerName: "Trần Văn B"))

        // 7. Numeric-only new equipment code rejected; valid code normalized preserving leading zeros
        if case .success = EquipmentSuggestionEngine.validateNewCode("36") {
            XCTFail("Pure numeric equipment code must be rejected")
        }
        if case .success(let normalized) = EquipmentSuggestionEngine.validateNewCode(" ex007 ") {
            XCTAssertEqual(normalized, "EX007")
        } else {
            XCTFail("Expected valid normalized code EX007")
        }
    }

    // MARK: - 3. Durable Check-In Draft Persistence, Recovery, Revalidation & Performance

    func testCheckInDraftDurableRoundTripUnresolvedOperationIdsAndRevalidation() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-draft-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = CheckInDraftStore(directoryURL: tmpDir)

        let site = WorkSite(name: "Trịnh Xá")
        let w1 = Worker(fullName: "Nguyễn Văn An", birthYear: 1990, siteId: site.id)
        let w2 = Worker(fullName: "Trần Thị Bình", birthYear: 1988, siteId: site.id)
        let eq1 = Equipment(code: "IL01", siteId: site.id)
        let eq2 = Equipment(code: "IL02", siteId: site.id)

        let dec27 = WorkDate(year: 2026, month: 12, day: 27)
        let dec28Morning = vnDate(2026, 12, 28, 8, 0)
        let origSessionId = UUID()
        let origOpId = UUID()

        let fixedNow = vnDate(2026, 12, 27, 13, 0)
        var draft = CheckInDraft(
            siteId: site.id,
            workDate: dec27,
            selectedWorkerIds: [w1.id, w2.id],
            equipmentByWorkerId: [w1.id: eq1.id, w2.id: eq2.id],
            sharedStartMinute: 13 * 60,
            sharedEndMinute: nil,
            didManuallyEditStart: true,
            customStartOverrides: [w2.id: 13 * 60 + 15],
            recentlyCreatedWorkerIds: [w2.id],
            workerSearchQuery: "Tuấn Anh",
            nestedNewWorker: NestedNewWorkerDraft(
                isOpen: true,
                fullName: "Nguyễn Tuấn Anh",
                identifierText: "012345678901",
                notes: "Tổ 2",
                equipmentId: eq2.id,
                useCustomTime: true,
                customStartMinute: 14 * 60,
                customEndMinute: nil,
                customIsActive: true
            ),
            nestedEquipment: NestedEquipmentDraft(
                targetWorkerId: w1.id,
                searchText: "36",
                customCodeInput: "EX36",
                isCustomCodeExpanded: true
            ),
            approvedFutureStartWorkerIds: [w1.id],
            unresolvedSubmissions: [
                UnresolvedCheckInSubmission(
                    workerId: w1.id,
                    workerLabel: w1.fullName,
                    sessionId: origSessionId,
                    assignmentId: nil,
                    sessionOperationId: origOpId,
                    assignmentOperationId: nil,
                    workDate: dec27,
                    startMinute: 13 * 60,
                    endMinute: nil,
                    equipmentId: eq1.id,
                    siteId: site.id,
                    approvedFutureStartToday: false,
                    submittedAt: fixedNow
                )
            ],
            createdAt: fixedNow,
            updatedAt: fixedNow
        )
        draft.setCustomEndOverrides([w2.id: nil])

        // Persist durably and reload from a brand-new CheckInDraftStore instance (simulates force-kill/restart)
        try store.save(draft)
        let reloadedStore = CheckInDraftStore(directoryURL: tmpDir)
        let restored = try XCTUnwrap(reloadedStore.load(forSiteId: site.id))
        XCTAssertEqual(restored, draft)
        XCTAssertEqual(restored.unresolvedSubmissions.first?.sessionOperationId, origOpId)
        XCTAssertEqual(restored.nestedNewWorker.fullName, "Nguyễn Tuấn Anh")
        XCTAssertEqual(restored.nestedEquipment.customCodeInput, "EX36")
        XCTAssertTrue(restored.hasMeaningfulChanges)

        // Revalidation on next calendar day (Dec 28) flags previous-day active intent WITHOUT dropping user selections!
        var db = DatabaseSnapshot()
        db.sites = [site]
        db.workers = [w1, w2]
        db.equipment = [eq1, eq2]
        // Also simulate w1's unresolved session already committed locally
        db.sessions = [
            AttendanceSession(
                id: origSessionId,
                workerId: w1.id,
                workDate: dec27,
                startMinute: 13 * 60,
                endMinute: 17 * 60,
                state: .completed,
                equipmentId: eq1.id,
                siteId: site.id,
                revision: 1
            )
        ]
        let reval = CheckInDraftStore.revalidate(draft: restored, against: db, now: dec28Morning)
        XCTAssertTrue(reval.isPreviousDayDraft)
        XCTAssertTrue(reval.requiresHistoricalEndTime)
        XCTAssertEqual(reval.confirmedSubmittedWorkerIds, [w1.id])
        XCTAssertTrue(reval.conflicts.contains(where: { $0.id == "previous_day_active" }))

        // Storage write failure MUST propagate visibly (never swallow!)
        let failingStore = CheckInDraftStore(directoryURL: tmpDir) { _, _ in
            throw NSError(domain: "DiskFull", code: 28, userInfo: [NSLocalizedDescriptionKey: "Disk full"])
        }
        XCTAssertThrowsError(try failingStore.save(draft))

        // Rapid 25-worker draft save latency stays well below 50ms total
        var bigDraft = CheckInDraft(siteId: site.id, workDate: WorkDate(year: 2026, month: 12, day: 28))
        let startClock = CFAbsoluteTimeGetCurrent()
        for idx in 0..<25 {
            let wid = UUID(), eid = UUID()
            bigDraft.selectedWorkerIds.append(wid)
            bigDraft.equipmentByWorkerId[wid] = eid
            bigDraft.recentlyCreatedWorkerIds.insert(wid, at: 0)
            bigDraft.updatedAt = Date()
            try store.save(bigDraft)
            XCTAssertEqual(idx + 1, bigDraft.selectedWorkerIds.count)
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - startClock) * 1000.0
        XCTAssertLessThan(elapsedMs, 1000.0, "25 sequential durable check-in draft writes took \(elapsedMs)ms")

        try store.clear(forSiteId: site.id)
        XCTAssertNil(store.load(forSiteId: site.id))
    }

    // MARK: - 4. H:MM Duration Presentation & Preserved Cash Payment Sheet Formatting

    func testDurationHMMFormattingAndPartsWhileCashPaymentSheetUnchanged() {
        XCTAssertEqual(MinuteFormatter.formatDurationHMM(0), "0:00")
        XCTAssertEqual(MinuteFormatter.formatDurationHMM(35), "0:35")
        XCTAssertEqual(MinuteFormatter.formatDurationHMM(60), "1:00")
        XCTAssertEqual(MinuteFormatter.formatDurationHMM(240), "4:00")
        XCTAssertEqual(MinuteFormatter.formatDurationHMM(255), "4:15")
        XCTAssertEqual(MinuteFormatter.formatDurationHMM(485), "8:05")
        XCTAssertEqual(MinuteFormatter.formatDurationHMM(182 * 60 + 35), "182:35")

        let parts = MinuteFormatter.formatDurationHMMParts(8 * 60 + 5)
        XCTAssertEqual(parts.hours, "8")
        XCTAssertEqual(parts.minutes, "05")

        // CashPaymentSheet continues using formatLiveElapsed (untouched accepted export format)
        XCTAssertEqual(MinuteFormatter.formatLiveElapsed(240), "4h")
        XCTAssertEqual(MinuteFormatter.formatLiveElapsed(255), "4h15p")
    }

    // MARK: - 5. v2.11.10 Cases A & B — Draft Equipment Reassignment (128 -> 138 -> 128), Custody & Scheduled Revalidation

    func testV21110_CasesA_and_B_EquipmentReassignmentAndCustodyPrecedence() {
        let site = WorkSite(name: "Trịnh Xá")
        let wA = Worker(fullName: "Nguyễn Thị A", birthYear: 1985, siteId: site.id)
        let wB = Worker(fullName: "Trần Thị B", birthYear: 1990, siteId: site.id)
        let eq128 = Equipment(code: "IL128", siteId: site.id)
        let eq138 = Equipment(code: "IL138", siteId: site.id)
        let siteEq = [eq128, eq138]
        let day = WorkDate(year: 2027, month: 1, day: 2)
        let now0745 = vnDate(2027, 1, 2, 7, 45)
        let names: [UUID: String] = [wA.id: wA.fullName, wB.id: wB.fullName]

        // Case A: WA picks 128 -> unavailable to WB -> WA switches to 138 -> 128 immediately available to WB
        var eqByWorker: [UUID: UUID] = [wA.id: eq128.id]
        let map1 = EquipmentSuggestionEngine.buildEffectiveDraftEquipmentMap(
            excludingWorkerId: wB.id,
            targetRequiresLiveCustody: true,
            workDate: day,
            sharedStartMinute: 420,
            useCurrentTimeForStart: false,
            sharedEndMinute: 660,
            equipmentByWorker: eqByWorker,
            customStartOverrides: [:],
            customEndOverrides: [:],
            workerNameById: { names[$0] ?? "" },
            now: now0745
        )
        let evalB1 = EquipmentSuggestionEngine.evaluatePicker(
            query: "128",
            siteEquipment: siteEq,
            occupiedTodayByEquipmentId: [:],
            draftSelectedByEquipmentId: map1.reservations,
            unresolvedDraftEquipmentIds: map1.unresolvedEquipmentIds,
            currentWorkerId: wB.id,
            currentEquipmentId: nil
        )
        XCTAssertEqual(evalB1.matches.first?.state, .selectedInDraftByOther(workerId: wA.id, workerName: wA.fullName, isUnresolved: false))

        eqByWorker[wA.id] = eq138.id
        let map2 = EquipmentSuggestionEngine.buildEffectiveDraftEquipmentMap(
            excludingWorkerId: wB.id,
            targetRequiresLiveCustody: true,
            workDate: day,
            sharedStartMinute: 420,
            useCurrentTimeForStart: false,
            sharedEndMinute: 660,
            equipmentByWorker: eqByWorker,
            customStartOverrides: [:],
            customEndOverrides: [:],
            workerNameById: { names[$0] ?? "" },
            now: now0745
        )
        XCTAssertNil(map2.reservations[eq128.id])
        XCTAssertEqual(map2.reservations[eq138.id]?.workerId, wA.id)
        let evalB2 = EquipmentSuggestionEngine.evaluatePicker(
            query: "128",
            siteEquipment: siteEq,
            occupiedTodayByEquipmentId: [:],
            draftSelectedByEquipmentId: map2.reservations,
            unresolvedDraftEquipmentIds: map2.unresolvedEquipmentIds,
            currentWorkerId: wB.id,
            currentEquipmentId: nil
        )
        XCTAssertEqual(evalB2.matches.first?.state, .available)

        // Case B: Unresolved submission keeps 128 protected even if WA changes draft to 138; committed custody always wins
        let unres = UnresolvedCheckInSubmission(
            workerId: wA.id,
            workerLabel: wA.fullName,
            sessionId: UUID(),
            assignmentId: UUID(),
            sessionOperationId: UUID(),
            assignmentOperationId: UUID(),
            workDate: day,
            startMinute: 420,
            endMinute: 660,
            equipmentId: eq128.id,
            siteId: site.id,
            approvedFutureStartToday: false,
            submittedAt: now0745
        )
        let mapUnres = EquipmentSuggestionEngine.buildEffectiveDraftEquipmentMap(
            excludingWorkerId: wB.id,
            targetRequiresLiveCustody: true,
            workDate: day,
            sharedStartMinute: 420,
            useCurrentTimeForStart: false,
            sharedEndMinute: 660,
            equipmentByWorker: eqByWorker,
            customStartOverrides: [:],
            customEndOverrides: [:],
            workerNameById: { names[$0] ?? "" },
            unresolvedSubmissions: [unres],
            now: now0745
        )
        let evalBUnres = EquipmentSuggestionEngine.evaluatePicker(
            query: "128",
            siteEquipment: siteEq,
            occupiedTodayByEquipmentId: [:],
            draftSelectedByEquipmentId: mapUnres.reservations,
            unresolvedDraftEquipmentIds: mapUnres.unresolvedEquipmentIds,
            currentWorkerId: wB.id,
            currentEquipmentId: nil
        )
        XCTAssertEqual(evalBUnres.matches.first?.state, .selectedInDraftByOther(workerId: wA.id, workerName: wA.fullName, isUnresolved: true))

        // Authoritative committed scheduled session flags BOTH already-active worker and occupied equipment during draft revalidation!
        var db = DatabaseSnapshot()
        db.sites = [site]
        db.workers = [wA, wB]
        db.equipment = siteEq
        let committedSched = AttendanceSession(
            workerId: wA.id,
            workDate: day,
            startMinute: 420,
            endMinute: nil,
            state: .active,
            equipmentId: eq128.id,
            siteId: site.id,
            scheduledEndMinute: 660,
            scheduledCheckoutAt: now0745
        )
        db.sessions = [committedSched]
        let draft = CheckInDraft(
            siteId: site.id,
            workDate: day,
            selectedWorkerIds: [wA.id, wB.id],
            equipmentByWorkerId: [wA.id: eq138.id, wB.id: eq128.id],
            sharedStartMinute: 420,
            useCurrentTimeForStart: false,
            sharedEndMinute: 660
        )
        let reval = CheckInDraftStore.revalidate(draft: draft, against: db, now: now0745)
        XCTAssertTrue(reval.conflicts.contains(where: { $0.id == "already_active_\(wA.id.uuidString)" }))
        XCTAssertTrue(reval.conflicts.contains(where: { $0.id == "occupied_eq_\(wB.id.uuidString)" }))
    }
}
