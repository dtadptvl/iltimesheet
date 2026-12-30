import XCTest
@testable import ILTimesheetCore

final class V2114PickerContextAndCheckoutSortTests: XCTestCase {
    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("il-v2114-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeDate(hour: Int, minute: Int, dayOffset: Int = 0) -> Date {
        let today = WorkDate.today().addingDays(dayOffset)
        return today.toStartOfDayDate().addingTimeInterval(TimeInterval((hour * 60 + minute) * 60))
    }

    // MARK: - Case A: Per-Worker Effective Equipment Picker Context & Execution Guards

    func testEffectivePickerContextMixedSharedAndIndividualHours() {
        let now = makeDate(hour: 13, minute: 30)
        let today = WorkDate(date: now)
        let yesterday = today.addingDays(-1)
        let workerA = UUID()
        let workerB = UUID()
        let workerC = UUID()
        let workerD = UUID()

        // 1. Shared active (13h00–Đang làm), Worker A has completed individual hours (8h00–12h00)
        let ctxA = EquipmentPickerAttendanceContext.resolveForDraftWorker(
            workerId: workerA,
            workDate: today,
            sharedStartMinute: 13 * 60,
            useCurrentTimeForStart: false,
            sharedEndMinute: nil,
            customStartOverrides: [workerA: 8 * 60],
            customEndOverrides: [workerA: 12 * 60],
            supportsActiveTransfer: true,
            now: now
        )
        XCTAssertTrue(ctxA.isToday)
        XCTAssertFalse(ctxA.isEffectiveActive)
        XCTAssertFalse(ctxA.isEffectiveScheduledFuture)
        XCTAssertFalse(ctxA.requiresLiveCustody)
        XCTAssertFalse(ctxA.allowTransferOccupied, "Completed individual worker must NOT offer Chuyển máy")
        XCTAssertTrue(ctxA.allowSelectingOccupied, "Completed individual worker MUST allow selecting occupied equipment")

        // 2. Inverse: Shared completed (8h00–12h00), Worker B has EXPLICIT nil active individual override
        let ctxB = EquipmentPickerAttendanceContext.resolveForDraftWorker(
            workerId: workerB,
            workDate: today,
            sharedStartMinute: 8 * 60,
            useCurrentTimeForStart: false,
            sharedEndMinute: 12 * 60,
            customStartOverrides: [workerB: 13 * 60],
            customEndOverrides: [workerB: nil],
            supportsActiveTransfer: true,
            now: now
        )
        XCTAssertTrue(ctxB.isEffectiveActive, "Explicit nil override must override shared completed end time")
        XCTAssertTrue(ctxB.requiresLiveCustody)
        XCTAssertTrue(ctxB.allowTransferOccupied, "Explicit active override today must offer explicit Chuyển máy")
        XCTAssertFalse(ctxB.allowSelectingOccupied, "Explicit active override must NOT silently bypass live custody")

        // 3. Absent override falls back to shared completed (8h00–12h00)
        let ctxD = EquipmentPickerAttendanceContext.resolveForDraftWorker(
            workerId: workerD,
            workDate: today,
            sharedStartMinute: 8 * 60,
            useCurrentTimeForStart: false,
            sharedEndMinute: 12 * 60,
            customStartOverrides: [:],
            customEndOverrides: [:],
            supportsActiveTransfer: true,
            now: now
        )
        XCTAssertFalse(ctxD.isEffectiveActive)
        XCTAssertTrue(ctxD.allowSelectingOccupied)
        XCTAssertFalse(ctxD.allowTransferOccupied)

        // 4. Same-day future scheduled checkout (13h00–17h00 while now = 13h30) requires live custody!
        let ctxScheduled = EquipmentPickerAttendanceContext.resolveForDraftWorker(
            workerId: workerC,
            workDate: today,
            sharedStartMinute: 13 * 60,
            useCurrentTimeForStart: false,
            sharedEndMinute: nil,
            customStartOverrides: [workerC: 13 * 60],
            customEndOverrides: [workerC: 17 * 60],
            supportsActiveTransfer: true,
            now: now
        )
        XCTAssertFalse(ctxScheduled.isEffectiveActive)
        XCTAssertTrue(ctxScheduled.isEffectiveScheduledFuture)
        XCTAssertTrue(ctxScheduled.requiresLiveCustody)
        XCTAssertFalse(ctxScheduled.allowSelectingOccupied, "Future scheduled checkout claims live custody and must NOT silently select occupied equipment")
        XCTAssertFalse(ctxScheduled.allowTransferOccupied)

        // 5. Historical date (yesterday) even with unset sharedEndMinute NEVER offers transfer and allows historical selection
        let ctxHistorical = EquipmentPickerAttendanceContext.resolveForDraftWorker(
            workerId: workerA,
            workDate: yesterday,
            sharedStartMinute: 8 * 60,
            useCurrentTimeForStart: false,
            sharedEndMinute: nil,
            customStartOverrides: [:],
            customEndOverrides: [:],
            supportsActiveTransfer: true,
            now: now
        )
        XCTAssertFalse(ctxHistorical.isToday)
        XCTAssertFalse(ctxHistorical.requiresLiveCustody)
        XCTAssertFalse(ctxHistorical.allowTransferOccupied)
        XCTAssertTrue(ctxHistorical.allowSelectingOccupied)
    }

    func testTransferEquipmentInDraftRejectsCompletedIndividualOverrideInActiveDraft() throws {
        let dir = try makeTempDir("repro-transfer-guard")
        defer { try? FileManager.default.removeItem(at: dir) }

        let localStore = LocalDatabaseStore(directoryURL: dir)
        let persistence = DurableSnapshotCoordinator(store: localStore)
        let draftStore = CheckInDraftStore(directoryURL: dir)
        let now = makeDate(hour: 13, minute: 30)
        let today = WorkDate(date: now)

        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, now: now)
        let holder = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Thị Bích", birthYear: 1990, siteId: site.id, now: now).worker
        let workerA = try AttendanceService.createWorker(in: &db, fullName: "Trần Văn An", birthYear: 1991, siteId: site.id, now: now).worker
        let il04 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL04", siteId: site.id, now: now)

        let holderSession = try AttendanceService.startRealTimeSession(
            in: &db,
            workerId: holder.id,
            equipmentId: il04.id,
            siteId: site.id,
            startTime: makeDate(hour: 13, minute: 0),
            now: now
        )
        try localStore.save(db)

        // Shared active 13h00–Đang làm, Worker A completed individual override 8h00–12h00
        var draft = CheckInDraft(
            siteId: site.id,
            workDate: today,
            selectedWorkerIds: [workerA.id],
            equipmentByWorkerId: [:],
            sharedStartMinute: 13 * 60,
            useCurrentTimeForStart: false,
            sharedEndMinute: nil,
            customStartOverrides: [workerA.id: 8 * 60]
        )
        draft.setCustomEndOverrides([workerA.id: 12 * 60])

        XCTAssertThrowsError(
            try CheckInSubmissionCoordinator.transferEquipmentInDraft(
                draft,
                equipmentId: il04.id,
                targetWorkerId: workerA.id,
                startTime: makeDate(hour: 8, minute: 0),
                allowEquipmentTimeOverlap: true,
                allowFutureStartToday: false,
                currentSnapshot: db,
                persistence: persistence,
                draftStore: draftStore,
                now: now
            )
        ) { error in
            XCTAssertTrue(error.localizedDescription.contains("giờ ra") || error.localizedDescription.contains("chuyển máy"),
                          "Unexpected error message: \(error.localizedDescription)")
        }

        // Verify live custody and holder session were NOT disturbed and no active session was created for Worker A
        let persisted = try localStore.load()
        let reloadedHolder = try XCTUnwrap(persisted.sessions.first(where: { $0.id == holderSession.id }))
        XCTAssertEqual(reloadedHolder.equipmentId, il04.id)
        XCTAssertEqual(reloadedHolder.state, .active)
        let openCustody = persisted.equipmentAssignments.filter { $0.deletedAt == nil && $0.equipmentId == il04.id && $0.returnedAt == nil }
        XCTAssertEqual(openCustody.count, 1)
        XCTAssertEqual(openCustody.first?.workerId, holder.id)
        XCTAssertTrue(persisted.sessions.filter { $0.workerId == workerA.id && !$0.isDeleted }.isEmpty)

        // Submitting draft with IL04 selected for completed Worker A records completed 8h00-12h00 WITHOUT disturbing holder!
        draft.equipmentByWorkerId[workerA.id] = il04.id
        let outcome = try CheckInSubmissionCoordinator.submitDraft(
            draft,
            allowEquipmentTimeOverlap: true,
            allowFutureStartToday: false,
            currentSnapshot: persisted,
            persistence: persistence,
            draftStore: draftStore,
            now: now
        )
        XCTAssertEqual(outcome.bulkResult.succeededWorkerIds, [workerA.id])
        XCTAssertTrue(outcome.bulkResult.failures.isEmpty)

        let afterSubmit = outcome.committedSnapshot
        let workerASess = try XCTUnwrap(afterSubmit.sessions.first(where: { $0.workerId == workerA.id && !$0.isDeleted }))
        XCTAssertEqual(workerASess.state, .completed)
        XCTAssertEqual(workerASess.startMinute, 8 * 60)
        XCTAssertEqual(workerASess.endMinute, 12 * 60)
        XCTAssertEqual(workerASess.equipmentId, il04.id)

        // Holder remains active with open custody on IL04!
        let holderAfter = try XCTUnwrap(afterSubmit.sessions.first(where: { $0.id == holderSession.id }))
        XCTAssertEqual(holderAfter.state, .active)
        XCTAssertEqual(holderAfter.equipmentId, il04.id)
        let openAfter = afterSubmit.equipmentAssignments.filter { $0.deletedAt == nil && $0.equipmentId == il04.id && $0.returnedAt == nil }
        XCTAssertEqual(openAfter.count, 1)
        XCTAssertEqual(openAfter.first?.workerId, holder.id)
    }

    func testTransferEquipmentInDraftAllowsExplicitActiveOverrideInCompletedSharedDraft() throws {
        let dir = try makeTempDir("legit-transfer-override")
        defer { try? FileManager.default.removeItem(at: dir) }

        let localStore = LocalDatabaseStore(directoryURL: dir)
        let persistence = DurableSnapshotCoordinator(store: localStore)
        let draftStore = CheckInDraftStore(directoryURL: dir)
        let now = makeDate(hour: 13, minute: 30)
        let today = WorkDate(date: now)

        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, now: now)
        let holder = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Thị Bích", birthYear: 1990, siteId: site.id, now: now).worker
        let workerB = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn Cường", birthYear: 1992, siteId: site.id, now: now).worker
        let il04 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL04", siteId: site.id, now: now)

        _ = try AttendanceService.startRealTimeSession(
            in: &db,
            workerId: holder.id,
            equipmentId: il04.id,
            siteId: site.id,
            startTime: makeDate(hour: 13, minute: 0),
            now: now
        )
        try localStore.save(db)

        // Shared hours completed (8h00-12h00), Worker B explicitly overridden to active (13h00-nil)
        var draft = CheckInDraft(
            siteId: site.id,
            workDate: today,
            selectedWorkerIds: [workerB.id],
            equipmentByWorkerId: [:],
            sharedStartMinute: 8 * 60,
            useCurrentTimeForStart: false,
            sharedEndMinute: 12 * 60,
            customStartOverrides: [workerB.id: 13 * 60]
        )
        draft.setCustomEndOverrides([workerB.id: nil])

        let outcome = try CheckInSubmissionCoordinator.transferEquipmentInDraft(
            draft,
            equipmentId: il04.id,
            targetWorkerId: workerB.id,
            startTime: makeDate(hour: 13, minute: 0),
            allowEquipmentTimeOverlap: true,
            allowFutureStartToday: false,
            currentSnapshot: db,
            persistence: persistence,
            draftStore: draftStore,
            now: now
        )
        XCTAssertEqual(outcome.session.workerId, workerB.id)
        XCTAssertEqual(outcome.session.state, .active)
        XCTAssertEqual(outcome.session.equipmentId, il04.id)
    }

    func testTransferEquipmentInDraftRejectsHistoricalDateAndScheduledFuture() throws {
        let dir = try makeTempDir("reject-historical-and-scheduled")
        defer { try? FileManager.default.removeItem(at: dir) }

        let localStore = LocalDatabaseStore(directoryURL: dir)
        let persistence = DurableSnapshotCoordinator(store: localStore)
        let draftStore = CheckInDraftStore(directoryURL: dir)
        let now = makeDate(hour: 13, minute: 30)
        let today = WorkDate(date: now)
        let yesterday = today.addingDays(-1)

        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, now: now)
        let holder = try AttendanceService.createWorker(in: &db, fullName: "Phạm Thị Dung", birthYear: 1990, siteId: site.id, now: now).worker
        let workerC = try AttendanceService.createWorker(in: &db, fullName: "Đỗ Văn Em", birthYear: 1993, siteId: site.id, now: now).worker
        let il09 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL09", siteId: site.id, now: now)

        _ = try AttendanceService.startRealTimeSession(
            in: &db,
            workerId: holder.id,
            equipmentId: il09.id,
            siteId: site.id,
            startTime: makeDate(hour: 13, minute: 0),
            now: now
        )
        try localStore.save(db)

        let historicalDraft = CheckInDraft(
            siteId: site.id,
            workDate: yesterday,
            selectedWorkerIds: [workerC.id],
            equipmentByWorkerId: [:],
            sharedStartMinute: 8 * 60,
            sharedEndMinute: nil
        )
        XCTAssertThrowsError(
            try CheckInSubmissionCoordinator.transferEquipmentInDraft(
                historicalDraft,
                equipmentId: il09.id,
                targetWorkerId: workerC.id,
                startTime: makeDate(hour: 8, minute: 0, dayOffset: -1),
                currentSnapshot: db,
                persistence: persistence,
                draftStore: draftStore,
                now: now
            )
        )

        var scheduledDraft = CheckInDraft(
            siteId: site.id,
            workDate: today,
            selectedWorkerIds: [workerC.id],
            equipmentByWorkerId: [:],
            sharedStartMinute: 13 * 60,
            sharedEndMinute: nil
        )
        scheduledDraft.setCustomEndOverrides([workerC.id: 17 * 60]) // future scheduled end on today
        XCTAssertThrowsError(
            try CheckInSubmissionCoordinator.transferEquipmentInDraft(
                scheduledDraft,
                equipmentId: il09.id,
                targetWorkerId: workerC.id,
                startTime: makeDate(hour: 13, minute: 0),
                currentSnapshot: db,
                persistence: persistence,
                draftStore: draftStore,
                now: now
            )
        )
    }

    // MARK: - Case B: Bulk Checkout Two Sorting Options (`Theo tên` / `Theo mã máy`)

    func testCheckOutSortingByNameAndNaturalEquipmentCode() {
        let siteId = UUID()
        func makeWorker(_ name: String, year: Int) -> Worker {
            Worker(fullName: name, birthYear: year, siteId: siteId)
        }

        let wBinh = makeWorker("Chu Thị Bính", year: 1980)
        let wAn = makeWorker("Nguyễn Văn An", year: 1990)
        let wHang = makeWorker("Nguyễn Thị Hằng", year: 1973)
        let wCuong = makeWorker("Trần Văn Cường", year: 1985)
        let wDung = makeWorker("Lê Thị Dung", year: 1988)
        let wEm = makeWorker("Phạm Văn Em", year: 1992)
        let wGiang = makeWorker("Đỗ Thị Giang", year: 1989)
        let wHoa = makeWorker("Dương Văn Hoa", year: 1975)
        let wNoEq1 = makeWorker("Vũ Thị Lan", year: 1995)
        let wNoEq2 = makeWorker("Hoàng Văn Bảo", year: 1991)

        struct RowItem: Equatable {
            let sid: UUID
            let name: String
            let code: String?
        }

        let raw: [(Worker, String?)] = [
            (wHoa, "IL36"),
            (wGiang, "IL10"),
            (wNoEq1, nil),
            (wEm, "EX12"),
            (wDung, "IL02"),
            (wCuong, "EX02"),
            (wHang, "IL09"),
            (wBinh, "EX09"),
            (wAn, "IL02"), // Tie on IL02 with wDung -> An sorts before Dung!
            (wNoEq2, "")   // Empty equipment code -> treated as missing, placed at bottom, Bảo before Lan!
        ]

        let sortable: [CheckOutSortableRow<RowItem>] = raw.map { pair in
            let sid = UUID()
            return CheckOutSortableRow(
                sessionId: sid,
                worker: pair.0,
                label: pair.0.displayNameWithBirthYear,
                equipmentCode: pair.1,
                payload: RowItem(sid: sid, name: pair.0.fullName, code: pair.1)
            )
        }

        // 1. Theo tên: Vietnamese personal-name order (An -> Bảo -> Bính -> Cường -> Dung -> Em -> Giang -> Hằng -> Hoa -> Lan)
        let byName = VietnameseSearch.sortCheckOutRows(sortable, by: .name)
        XCTAssertEqual(
            byName.map(\.name),
            [
                "Nguyễn Văn An",
                "Hoàng Văn Bảo",
                "Chu Thị Bính",
                "Trần Văn Cường",
                "Lê Thị Dung",
                "Phạm Văn Em",
                "Đỗ Thị Giang",
                "Nguyễn Thị Hằng",
                "Dương Văn Hoa",
                "Vũ Thị Lan"
            ]
        )

        // 2. Theo mã máy: EX02 -> EX09 -> EX12 -> IL02 (An) -> IL02 (Dung) -> IL09 -> IL10 -> IL36 -> missing (Bảo -> Lan)
        let byEquipment = VietnameseSearch.sortCheckOutRows(sortable, by: .equipmentCode)
        XCTAssertEqual(
            byEquipment.map { "\($0.code ?? "NONE")|\($0.name)" },
            [
                "EX02|Trần Văn Cường",
                "EX09|Chu Thị Bính",
                "EX12|Phạm Văn Em",
                "IL02|Nguyễn Văn An",
                "IL02|Lê Thị Dung",
                "IL09|Nguyễn Thị Hằng",
                "IL10|Đỗ Thị Giang",
                "IL36|Dương Văn Hoa",
                "|Hoàng Văn Bảo",
                "NONE|Vũ Thị Lan"
            ]
        )

        // 3. Natural check: IL2 MUST come before IL10 (not string-sorted after IL10)
        let w1 = makeWorker("Nguyễn Văn Một", year: 1990)
        let w2 = makeWorker("Nguyễn Văn Hai", year: 1990)
        let natRows = [
            CheckOutSortableRow(sessionId: UUID(), worker: w1, label: w1.fullName, equipmentCode: "IL10", payload: "IL10"),
            CheckOutSortableRow(sessionId: UUID(), worker: w2, label: w2.fullName, equipmentCode: "IL2", payload: "IL2")
        ]
        XCTAssertEqual(VietnameseSearch.sortCheckOutRows(natRows, by: .equipmentCode), ["IL2", "IL10"])
        XCTAssertEqual(CheckOutSortOption.allCases.map(\.displayTitle), ["Theo tên", "Theo mã máy"])
    }
}
