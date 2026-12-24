import Testing
import Foundation
@testable import ILTimesheetCore

@Suite("V2 Shift-First Workflow, Adjustments, Payroll Parity & Backward Compatibility")
struct ShiftWorkflowTests {
    @Test("All 6 mandatory shift adjustment examples, zero double-subtraction, and non-participating workers get nil adjustment")
    func shiftAdjustmentsAndMultiSessionBreak() throws {
        var db = DatabaseSnapshot()
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1984).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị Bình", birthYear: 1989).worker
        let eq43 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL43")
        let eq20 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL20")

        let cases: [(day: Int, intervals: [(Int, Int, UUID)], expectedMinutes: Int, expectedNet: Int)] = [
            (1, [(450, 690, eq43.id)], 240, 0),                              // 07:30-11:30 -> 4h00, 0
            (2, [(460, 690, eq43.id)], 230, -10),                            // 07:40-11:30 -> 3h50, -10m
            (3, [(450, 675, eq43.id)], 225, -15),                            // 07:30-11:15 -> 3h45, -15m
            (4, [(435, 690, eq43.id)], 255, +15),                            // 07:15-11:30 -> 4h15, +15m
            (5, [(440, 705, eq43.id)], 265, +25),                            // 07:20-11:45 -> 4h25, +25m
            (6, [(450, 570, eq43.id), (600, 690, eq20.id)], 210, -30)        // 07:30-09:30 + 10:00-11:30 -> 3h30, -30m
        ]

        for c in cases {
            let date = WorkDate(year: 2026, month: 12, day: c.day)
            for (start, end, eqId) in c.intervals {
                _ = try AttendanceService.upsertStructuredSession(
                    in: &db, workerId: w1.id, workDate: date,
                    startMinute: start, endMinute: end,
                    shift: .morning, updateShift: true,
                    equipmentId: eqId
                )
            }
            let summary = ShiftEngine.workerShiftSummary(
                workerId: w1.id, shift: .morning, date: date,
                sessions: db.sessions, schedules: db.shiftSchedules
            )
            #expect(summary.participated == true)
            #expect(summary.status == .completed)
            #expect(summary.completedMinutes == c.expectedMinutes, "Day \(c.day) duration mismatch")
            #expect(summary.netAdjustmentMinutes == c.expectedNet, "Day \(c.day) net adjustment mismatch")

            // Non-participating worker w2 MUST NOT receive a -240 min adjustment!
            let nonParticipant = ShiftEngine.workerShiftSummary(
                workerId: w2.id, shift: .morning, date: date,
                sessions: db.sessions, schedules: db.shiftSchedules
            )
            #expect(nonParticipant.participated == false)
            #expect(nonParticipant.status == .notStarted)
            #expect(nonParticipant.completedMinutes == 0)
            #expect(nonParticipant.netAdjustmentMinutes == nil)
        }

        // Verify Day 6 internal break specifically recorded 30m and preserved BOTH IL43 & IL20
        let day6 = WorkDate(year: 2026, month: 12, day: 6)
        let day6Summary = ShiftEngine.workerShiftSummary(
            workerId: w1.id, shift: .morning, date: day6,
            sessions: db.sessions, schedules: db.shiftSchedules
        )
        #expect(day6Summary.internalBreakMinutes == 30)
        #expect(day6Summary.sessions.map(\.equipmentId) == [eq43.id, eq20.id])
    }

    @Test("All 4 mandatory multi-shift daily payroll examples (exact daily aggregation across shifts)")
    func multiShiftPayrollRulesPreservedExactly() throws {
        var db = DatabaseSnapshot()
        let w = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn Cường", birthYear: 1986).worker
        let eq = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL10")

        // 1. Morning 4h + Afternoon 4h = 8h -> 240,000 VND
        let d1 = WorkDate(year: 2026, month: 12, day: 21)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d1, startMinute: 450, endMinute: 690, shift: .morning, updateShift: true, equipmentId: eq.id)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d1, startMinute: 780, endMinute: 1020, shift: .afternoon, updateShift: true, equipmentId: eq.id)
        #expect(PayrollEngine.dailySummary(workerId: w.id, date: d1, sessions: db.sessions).dailyWageVND == 240_000)

        // 2. Morning 3h50 + Afternoon 4h15 = 8h05 (485m) -> 245,000 VND
        let d2 = WorkDate(year: 2026, month: 12, day: 22)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d2, startMinute: 460, endMinute: 690, shift: .morning, updateShift: true, equipmentId: eq.id)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d2, startMinute: 765, endMinute: 1020, shift: .afternoon, updateShift: true, equipmentId: eq.id)
        let sum2 = PayrollEngine.dailySummary(workerId: w.id, date: d2, sessions: db.sessions)
        #expect(sum2.totalCompletedMinutes == 485 && sum2.dailyWageVND == 245_000)

        // 3. Morning 3h30 + Afternoon 4h = 7h30 (450m) -> 190,000 VND
        let d3 = WorkDate(year: 2026, month: 12, day: 23)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d3, startMinute: 450, endMinute: 660, shift: .morning, updateShift: true, equipmentId: eq.id)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d3, startMinute: 780, endMinute: 1020, shift: .afternoon, updateShift: true, equipmentId: eq.id)
        let sum3 = PayrollEngine.dailySummary(workerId: w.id, date: d3, sessions: db.sessions)
        #expect(sum3.totalCompletedMinutes == 450 && sum3.dailyWageVND == 190_000)

        // 4. Three full 4h shifts = 12h (720m) -> 360,000 VND
        let d4 = WorkDate(year: 2026, month: 12, day: 24)
        let d4Now = makeVNDate(2026, 12, 24, 23, 0)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d4, startMinute: 450, endMinute: 690, shift: .morning, updateShift: true, equipmentId: eq.id, now: d4Now)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d4, startMinute: 780, endMinute: 1020, shift: .afternoon, updateShift: true, equipmentId: eq.id, now: d4Now)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d4, startMinute: 1080, endMinute: 1320, shift: .evening, updateShift: true, equipmentId: eq.id, now: d4Now)
        let sum4 = PayrollEngine.dailySummary(workerId: w.id, date: d4, sessions: db.sessions)
        #expect(sum4.totalCompletedMinutes == 720 && sum4.dailyWageVND == 360_000)

        // Verify shift comparison reporting reconciles cleanly
        let report = ReportingEngine.generate(query: .week(containing: d1), db: db)
        #expect(report.isReconciled == true)
        #expect(report.totalPayrollVND == 240_000 + 245_000 + 190_000 + 360_000)
        #expect(report.shiftBreakdown.first { $0.shift == .morning }?.participatingCount == 4)
        #expect(report.shiftBreakdown.first { $0.shift == .afternoon }?.participatingCount == 4)
        #expect(report.shiftBreakdown.first { $0.shift == .evening }?.participatingCount == 1)
    }

    @Test("Evening shift per-date config, active session exceeding shift bounds, and bulk check-in/out overrides")
    func eveningConfigActiveExtensionAndBulkOverrides() throws {
        var db = DatabaseSnapshot()
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Phạm Thị Lan", birthYear: 1988).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Đặng Văn Nam", birthYear: 1991).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL01")
        let eq2 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL02")

        let day1 = WorkDate(year: 2026, month: 12, day: 24)
        let day2 = WorkDate(year: 2026, month: 12, day: 25)

        // Evening config on day2 (18:30 -> auto-suggests 22:30) does NOT alter day1 (stays default 18:00-22:00)
        let cfg = try AttendanceService.setEveningShiftSchedule(in: &db, workDate: day2, startMinute: 18 * 60 + 30)
        #expect(cfg.eveningStartMinute == 18 * 60 + 30 && cfg.eveningEndMinute == 22 * 60 + 30)
        #expect(ShiftEngine.window(for: .evening, on: day1, schedules: db.shiftSchedules).startMinute == 18 * 60)
        #expect(ShiftEngine.window(for: .evening, on: day2, schedules: db.shiftSchedules).startMinute == 18 * 60 + 30)

        // Bulk check-in for Morning shift on day1: shared 07:30, individual override 07:45 for w2
        let bulkIn = AttendanceService.bulkCheckIn(
            in: &db,
            workerIds: [w1.id, w2.id],
            equipmentByWorker: [w1.id: eq1.id, w2.id: eq2.id],
            shift: .morning,
            startTime: makeVNDate(2026, 12, 24, 7, 30),
            startTimeByWorker: [w2.id: makeVNDate(2026, 12, 24, 7, 45)],
            now: makeVNDate(2026, 12, 24, 8, 0)
        )
        #expect(bulkIn.failures.isEmpty && bulkIn.succeededWorkerIds.count == 2)

        // Even at 12:15 (past 11:30 standard morning end), active session stays .active and .morning — never auto-closed or reassigned!
        let activeAtNoon = ShiftEngine.workerShiftSummary(
            workerId: w1.id, shift: .morning, date: day1,
            sessions: db.sessions, schedules: db.shiftSchedules,
            now: makeVNDate(2026, 12, 24, 12, 15)
        )
        #expect(activeAtNoon.status == .active)
        #expect(activeAtNoon.completedMinutes == 0)
        #expect(activeAtNoon.provisionalElapsedMinutes == 285)
        #expect(activeAtNoon.netAdjustmentMinutes == nil)

        // Checkout preview before saving does not mutate state
        let sW1 = activeAtNoon.activeSession!
        let preview = ShiftEngine.checkoutPreview(session: sW1, proposedEndMinute: 12 * 60, allDaySessions: db.sessions, schedules: db.shiftSchedules)
        #expect(preview.isValid && preview.sessionDurationMinutes == 270 && preview.netShiftAdjustmentMinutes == 30)

        // Bulk check-out scoped to .morning: shared 11:30, override 12:00 for w1 -> immediately returns BOTH equipment codes!
        let bulkOut = AttendanceService.bulkCheckOut(
            in: &db,
            workerIds: [w1.id, w2.id],
            shift: .morning,
            endTime: makeVNDate(2026, 12, 24, 11, 30),
            endTimeByWorker: [w1.id: makeVNDate(2026, 12, 24, 12, 0)],
            now: makeVNDate(2026, 12, 24, 12, 5)
        )
        #expect(bulkOut.failures.isEmpty && bulkOut.succeededWorkerIds.count == 2)
        #expect(AttendanceService.isEquipmentAvailable(eq1.id, in: db))
        #expect(AttendanceService.isEquipmentAvailable(eq2.id, in: db))
        #expect(ShiftEngine.workerShiftSummary(workerId: w1.id, shift: .morning, date: day1, sessions: db.sessions).netAdjustmentMinutes == 30)  // 4h30 (+30m)
        #expect(ShiftEngine.workerShiftSummary(workerId: w2.id, shift: .morning, date: day1, sessions: db.sessions).netAdjustmentMinutes == -15) // 3h45 (-15m)
    }

    @Test("Backward compatibility: decodes V1 snapshot cleanly, derives unambiguous shifts, and keeps ambiguous spans unclassified")
    func backwardCompatibilityAndConservativeShiftClassification() throws {
        let workerId = UUID()
        let sMorningId = UUID()
        let sAfternoonActiveId = UUID()
        let sAmbiguousId = UUID()

        // Authentic V1 JSON (schemaVersion = 2, NO shiftSchedules key, NO shift key on sessions)
        let v1JSON = """
        {
          "schemaVersion": 2,
          "workers": [
            {"id":"\(workerId.uuidString)","fullName":"Hoàng Văn Đức","birthYear":1980,"notes":"","isActive":true,"createdAt":"2026-12-23T06:00:00Z","updatedAt":"2026-12-23T06:00:00Z","revision":1}
          ],
          "equipment": [],
          "equipmentAssignments": [],
          "sites": [],
          "sessions": [
            {"id":"\(sMorningId.uuidString)","workerId":"\(workerId.uuidString)","workDate":"2026-12-23","startMinute":450,"endMinute":690,"state":"completed","source":"ios_app","notes":"","createdAt":"2026-12-23T06:00:00Z","updatedAt":"2026-12-23T11:30:00Z","revision":1},
            {"id":"\(sAfternoonActiveId.uuidString)","workerId":"\(workerId.uuidString)","workDate":"2026-12-24","startMinute":780,"state":"active","source":"ios_app","notes":"","createdAt":"2026-12-24T06:00:00Z","updatedAt":"2026-12-24T06:00:00Z","revision":1},
            {"id":"\(sAmbiguousId.uuidString)","workerId":"\(workerId.uuidString)","workDate":"2026-12-22","startMinute":480,"endMinute":960,"state":"completed","source":"ios_app","notes":"","createdAt":"2026-12-22T06:00:00Z","updatedAt":"2026-12-22T16:00:00Z","revision":1}
          ],
          "payments": [],
          "payrollRules": [],
          "auditLog": [],
          "pendingMutations": [],
          "conflicts": [],
          "syncMetadata": {"lastSyncSeq": 85}
        }
        """

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-v1-compat-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let store = LocalDatabaseStore(directoryURL: tmpDir)
        try Data(v1JSON.utf8).write(to: store.primaryURL)

        let migrated = try store.load()
        #expect(migrated.schemaVersion == DatabaseSnapshot.currentSchemaVersion)
        #expect(migrated.workers.count == 1 && migrated.sessions.count == 3)
        #expect(migrated.shiftSchedules.isEmpty)
        #expect(migrated.syncMetadata.lastSyncSeq == 85)

        let sMorning = migrated.sessions.first { $0.id == sMorningId }!
        let sAfternoonActive = migrated.sessions.first { $0.id == sAfternoonActiveId }!
        let sAmbiguous = migrated.sessions.first { $0.id == sAmbiguousId }!

        // Unambiguous sessions derive shift cleanly; 08:00-16:00 spanning morning+afternoon stays nil ("Chưa phân ca")!
        #expect(ShiftEngine.resolvedShift(for: sMorning) == .morning)
        #expect(ShiftEngine.resolvedShift(for: sAfternoonActive) == .afternoon)
        #expect(ShiftEngine.resolvedShift(for: sAmbiguous) == nil)

        // Existing exact payroll preserved down to the last VND!
        #expect(PayrollEngine.dailySummary(workerId: workerId, date: WorkDate(year: 2026, month: 12, day: 22), sessions: migrated.sessions).dailyWageVND == 240_000)
        #expect(PayrollEngine.dailySummary(workerId: workerId, date: WorkDate(year: 2026, month: 12, day: 23), sessions: migrated.sessions).dailyWageVND == 100_000)
    }

    @Test("Build 9 P1-2: Prevent checkout into the future across single, bulk overrides, preview, structured & quick-text paths")
    func build9P1_2_futureCheckoutRejectedAcrossAllPaths() throws {
        var db = DatabaseSnapshot()
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn A", birthYear: 1984).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị B", birthYear: 1988).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL01")
        let eq2 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL02")

        let day = WorkDate(year: 2026, month: 12, day: 24)
        let t1300 = makeVNDate(2026, 12, 24, 13, 0)
        let t1450 = makeVNDate(2026, 12, 24, 14, 50)
        let t1500 = makeVNDate(2026, 12, 24, 15, 0)
        let t1700 = makeVNDate(2026, 12, 24, 17, 0)

        let s1 = try AttendanceService.startRealTimeSession(in: &db, workerId: w1.id, equipmentId: eq1.id, shift: .afternoon, startTime: t1300, now: t1300)
        let s2 = try AttendanceService.startRealTimeSession(in: &db, workerId: w2.id, equipmentId: eq2.id, shift: .afternoon, startTime: t1300, now: t1300)
        let mutationsBeforeReject = db.pendingMutations.count

        // 1. At 15:00, checkout preview for 17:00 MUST be invalid with plain-Vietnamese message
        let futurePreview = ShiftEngine.checkoutPreview(session: s1, proposedEndDate: t1700, allDaySessions: db.sessions, schedules: db.shiftSchedules, now: t1500)
        #expect(futurePreview.isValid == false)
        #expect(futurePreview.validationMessage != nil)

        // 2. At 15:00, single checkout at 17:00 MUST be rejected — worker stays active, equipment stays occupied, 0 extra mutations!
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: s1.id, endTime: t1700, now: t1500)
        }
        #expect(db.sessions.first { $0.id == s1.id }?.state == .active)
        #expect(!AttendanceService.isEquipmentAvailable(eq1.id, in: db))
        #expect(db.pendingMutations.count == mutationsBeforeReject)

        // 3. Structured editor completing s1 into 17:00 at 15:00 MUST be rejected
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.upsertStructuredSession(
                in: &db, sessionId: s1.id, workerId: w1.id, workDate: day,
                startMinute: 13 * 60, endMinute: 17 * 60,
                shift: .afternoon, updateShift: true, equipmentId: eq1.id, now: t1500
            )
        }
        #expect(db.sessions.first { $0.id == s1.id }?.state == .active)
        #expect(!AttendanceService.isEquipmentAvailable(eq1.id, in: db))

        // 4. Quick-text completing s1 into 13h-17h at 15:00 MUST be rejected
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.saveDaySessionsFromText(
                in: &db, workerId: w1.id, workDate: day, text: "13h-17h",
                equipmentId: eq1.id, siteId: nil, allowIncomplete: false, now: t1500
            )
        }
        #expect(db.sessions.first { $0.id == s1.id }?.state == .active)
        #expect(!AttendanceService.isEquipmentAvailable(eq1.id, in: db))
        #expect(db.pendingMutations.count == mutationsBeforeReject)

        // 5. Bulk checkout at 15:00: w1 override 14:50 (VALID) + w2 override 17:00 (FUTURE -> REJECTED)
        //    Valid worker succeeds & returns eq1; invalid worker stays active, keeps eq2, zero erroneous mutations!
        let bulkRes = AttendanceService.bulkCheckOut(
            in: &db,
            workerIds: [w1.id, w2.id],
            shift: .afternoon,
            endTime: t1450,
            endTimeByWorker: [w1.id: t1450, w2.id: t1700],
            now: t1500
        )
        #expect(bulkRes.succeededWorkerIds == [w1.id])
        #expect(bulkRes.failures.count == 1 && bulkRes.failures[0].workerId == w2.id)

        // w1 completed at 14:50 (110m -> 50,000 VND) and eq1 immediately available!
        #expect(db.sessions.first { $0.id == s1.id }?.state == .completed)
        #expect(db.sessions.first { $0.id == s1.id }?.durationMinutes == 110)
        #expect(AttendanceService.isEquipmentAvailable(eq1.id, in: db))
        #expect(PayrollEngine.dailySummary(workerId: w1.id, date: day, sessions: db.sessions).dailyWageVND == 50_000)

        // w2 STILL active & holding eq2!
        #expect(db.sessions.first { $0.id == s2.id }?.state == .active)
        #expect(!AttendanceService.isEquipmentAvailable(eq2.id, in: db))

        // 6. At 17:00, standard checkout at 17:00 for w2 IS accepted and returns eq2!
        let validPreview = ShiftEngine.checkoutPreview(session: s2, proposedEndDate: t1700, allDaySessions: db.sessions, schedules: db.shiftSchedules, now: t1700)
        #expect(validPreview.isValid && validPreview.sessionDurationMinutes == 240 && validPreview.netShiftAdjustmentMinutes == 0)
        let closedW2 = try AttendanceService.endRealTimeSession(in: &db, sessionId: s2.id, endTime: t1700, now: t1700)
        #expect(closedW2.count == 1 && closedW2[0].durationMinutes == 240)
        #expect(AttendanceService.isEquipmentAvailable(eq2.id, in: db))
        #expect(PayrollEngine.dailySummary(workerId: w2.id, date: day, sessions: db.sessions).dailyWageVND == 100_000)
    }

    @Test("Build 9 P1-3: Full 4-hour overnight evening shifts, operational vs calendar payroll split, week boundaries, multi-session breaks, bulk checkout & Build 8 upgrade migration")
    func build9P1_3_overnightEveningShiftFullFourHoursAndCalendarPayroll() throws {
        var db = DatabaseSnapshot()
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn A", birthYear: 1984).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Lê Thị C", birthYear: 1990).worker
        let eq43 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL43")
        let eq20 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL20")

        // 1. Configure Dec 24 evening shift at 20:30 -> auto-suggests 00:30 (+1 ngày) = 1470 (NOT clamped at 1440!)
        let dec24 = WorkDate(year: 2026, month: 12, day: 24)
        let dec25 = WorkDate(year: 2026, month: 12, day: 25)
        let cfg24 = try AttendanceService.setEveningShiftSchedule(in: &db, workDate: dec24, startMinute: 20 * 60 + 30)
        #expect(cfg24.eveningStartMinute == 1230 && cfg24.eveningEndMinute == 1470)
        #expect(cfg24.crossesMidnight == true)
        #expect(cfg24.formattedRangeVietnamese == "20h30–00h30 (+1 ngày)")
        #expect(db.pendingMutations.contains(where: { $0.entity == .shiftSchedule && $0.entityId == cfg24.id }))

        // Also check 21:00 -> 01:00 (+1 ngày) = 1500
        let dec26 = WorkDate(year: 2026, month: 12, day: 26)
        let cfg26 = try AttendanceService.setEveningShiftSchedule(in: &db, workDate: dec26, startMinute: 21 * 60)
        #expect(cfg26.eveningStartMinute == 1260 && cfg26.eveningEndMinute == 1500)
        #expect(cfg26.formattedRangeVietnamese == "21h–01h00 (+1 ngày)")

        let win24 = ShiftEngine.window(for: .evening, on: dec24, schedules: db.shiftSchedules)
        #expect(win24.standardDurationMinutes == 240)
        #expect(win24.endMinute - win24.startMinute == 240)

        // 2. Check-in at 20:30 Dec 24 -> still active at 00:15 Dec 25 (provisional elapsed = 225m, continuous eq43 custody)
        let s1 = try AttendanceService.startRealTimeSession(
            in: &db, workerId: w1.id, equipmentId: eq43.id, shift: .evening,
            startTime: makeVNDate(2026, 12, 24, 20, 30), now: makeVNDate(2026, 12, 24, 20, 30)
        )
        let activeAfterMidnight = ShiftEngine.workerShiftSummary(
            workerId: w1.id, shift: .evening, date: dec24,
            sessions: db.sessions, schedules: db.shiftSchedules,
            now: makeVNDate(2026, 12, 25, 0, 15)
        )
        #expect(activeAfterMidnight.status == .active)
        #expect(activeAfterMidnight.provisionalElapsedMinutes == 225)
        #expect(!AttendanceService.isEquipmentAvailable(eq43.id, in: db))

        // At 00:15 Dec 25, checking out at 00:30 Dec 25 (future!) MUST fail
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.endRealTimeSession(
                in: &db, sessionId: s1.id,
                endTime: makeVNDate(2026, 12, 25, 0, 30),
                now: makeVNDate(2026, 12, 25, 0, 15)
            )
        }
        #expect(!AttendanceService.isEquipmentAvailable(eq43.id, in: db))

        // 3. Checkout at 00:30 Dec 25 -> splits cleanly into 210m (Dec 24) + 30m (Dec 25), both .evening + shiftDate = Dec 24!
        let segments = try AttendanceService.endRealTimeSession(
            in: &db, sessionId: s1.id,
            endTime: makeVNDate(2026, 12, 25, 0, 30),
            now: makeVNDate(2026, 12, 25, 0, 30)
        )
        #expect(segments.count == 2)
        #expect(segments[0].workDate == dec24 && segments[0].durationMinutes == 210 && segments[0].shift == .evening && segments[0].shiftDate == dec24)
        #expect(segments[1].workDate == dec25 && segments[1].durationMinutes == 30 && segments[1].shift == .evening && segments[1].shiftDate == dec24)
        #expect(segments[0].splitGroupId != nil && segments[0].splitGroupId == segments[1].splitGroupId)
        #expect(AttendanceService.isEquipmentAvailable(eq43.id, in: db)) // Returned at actual checkout!

        // Operational shift overview: Dec 24 Evening has 1 worker, 240m, net adj 0; Dec 25 Evening & Morning have 0!
        let ov24 = ShiftEngine.shiftOverview(shift: .evening, date: dec24, sessions: db.sessions, schedules: db.shiftSchedules)
        #expect(ov24.participatingWorkerCount == 1 && ov24.completedWorkerCount == 1 && ov24.totalCompletedMinutes == 240)
        let sum24 = ShiftEngine.workerShiftSummary(workerId: w1.id, shift: .evening, date: dec24, sessions: db.sessions, schedules: db.shiftSchedules)
        #expect(sum24.completedMinutes == 240 && sum24.netAdjustmentMinutes == 0 && sum24.internalBreakMinutes == 0)
        #expect(ShiftEngine.formatShiftSessionsDisplay(sum24.sessions, operationalDate: dec24) == "20h30–00h30 (+1 ngày)")

        #expect(ShiftEngine.shiftOverview(shift: .evening, date: dec25, sessions: db.sessions, schedules: db.shiftSchedules).participatingWorkerCount == 0)
        #expect(ShiftEngine.shiftOverview(shift: .morning, date: dec25, sessions: db.sessions, schedules: db.shiftSchedules).participatingWorkerCount == 0)

        // Calendar-day payroll allocates 210m (Dec 24 -> 90,000 VND) and 30m (Dec 25 -> 15,000 VND)
        let pay24 = PayrollEngine.dailySummary(workerId: w1.id, date: dec24, sessions: db.sessions)
        let pay25 = PayrollEngine.dailySummary(workerId: w1.id, date: dec25, sessions: db.sessions)
        #expect(pay24.totalCompletedMinutes == 210 && pay24.dailyWageVND == 90_000)
        #expect(pay25.totalCompletedMinutes == 30 && pay25.dailyWageVND == 15_000)

        // 4. Multi-session + internal break + early arrival + late departure across midnight on Dec 26 (21:00-01:00 (+1))
        //    20:45-23:00 (135m) + 23:30-01:15 (105m -> 30m + 75m) => total 240m, arrival +15, departure +15, break 30, net 0!
        _ = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: w2.id, workDate: dec26,
            startMinute: 20 * 60 + 45, endMinute: 23 * 60,
            shift: .evening, updateShift: true, equipmentId: eq20.id,
            now: makeVNDate(2026, 12, 27, 2, 0)
        )
        _ = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: w2.id, workDate: dec26,
            startMinute: 23 * 60 + 30, endMinute: 75, crossesMidnight: true,
            shift: .evening, updateShift: true, equipmentId: eq43.id,
            now: makeVNDate(2026, 12, 27, 2, 0)
        )
        let sum26 = ShiftEngine.workerShiftSummary(workerId: w2.id, shift: .evening, date: dec26, sessions: db.sessions, schedules: db.shiftSchedules)
        #expect(sum26.completedMinutes == 240)
        #expect(sum26.arrivalDeltaMinutes == 15)
        #expect(sum26.departureDeltaMinutes == 15)
        #expect(sum26.internalBreakMinutes == 30)
        #expect(sum26.netAdjustmentMinutes == 0)

        // 5. Payroll week boundary crossing: Sunday Dec 27 (20:30-24:00 = 210m) -> Monday Dec 28 (00:00-00:30 = 30m)
        let sun27 = WorkDate(year: 2026, month: 12, day: 27)
        let mon28 = WorkDate(year: 2026, month: 12, day: 28)
        _ = try AttendanceService.setEveningShiftSchedule(in: &db, workDate: sun27, startMinute: 20 * 60 + 30)
        let sunBulkIn = AttendanceService.bulkCheckIn(
            in: &db, workerIds: [w1.id, w2.id],
            equipmentByWorker: [w1.id: eq43.id, w2.id: eq20.id],
            shift: .evening,
            startTime: makeVNDate(2026, 12, 27, 20, 30),
            now: makeVNDate(2026, 12, 27, 20, 35)
        )
        #expect(sunBulkIn.failures.isEmpty)

        // Bulk checkout after midnight on Monday Dec 28 with per-worker overrides (00:30 and 00:45)
        let sunBulkOut = AttendanceService.bulkCheckOut(
            in: &db, workerIds: [w1.id, w2.id], shift: .evening,
            endTime: makeVNDate(2026, 12, 28, 0, 30),
            endTimeByWorker: [w2.id: makeVNDate(2026, 12, 28, 0, 45)],
            now: makeVNDate(2026, 12, 28, 0, 50)
        )
        #expect(sunBulkOut.failures.isEmpty && sunBulkOut.succeededWorkerIds.count == 2)
        #expect(AttendanceService.isEquipmentAvailable(eq43.id, in: db))
        #expect(AttendanceService.isEquipmentAvailable(eq20.id, in: db))

        let week1Payroll = PayrollEngine.weeklyPayroll(worker: w1, weekStart: WorkDate(year: 2026, month: 12, day: 21), sessions: db.sessions, payments: [])
        let week2Payroll = PayrollEngine.weeklyPayroll(worker: w1, weekStart: mon28, sessions: db.sessions, payments: [])
        #expect(week1Payroll.dailySummaries.first { $0.workDate == sun27 }?.totalCompletedMinutes == 210)
        #expect(week2Payroll.dailySummaries.first { $0.workDate == mon28 }?.totalCompletedMinutes == 30)
        #expect(ShiftEngine.shiftOverview(shift: .evening, date: sun27, sessions: db.sessions, schedules: db.shiftSchedules).participatingWorkerCount == 2)
        #expect(ShiftEngine.shiftOverview(shift: .evening, date: mon28, sessions: db.sessions, schedules: db.shiftSchedules).participatingWorkerCount == 0)

        // 6. Build 8 -> Build 9 local storage upgrade enqueues pre-existing local shiftSchedules for sync!
        var build8Snap = DatabaseSnapshot(schemaVersion: 3, shiftSchedules: [ShiftScheduleConfig(workDate: dec24, eveningStartMinute: 1110, eveningEndMinute: 1350)])
        build8Snap.pendingMutations = []
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-b8-upgrade-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let localStore = LocalDatabaseStore(directoryURL: tmpDir)
        try localStore.save(build8Snap)
        let upgraded = try localStore.load()
        #expect(upgraded.schemaVersion == 4)
        #expect(upgraded.pendingMutations.count == 1)
        #expect(upgraded.pendingMutations[0].entity == .shiftSchedule && upgraded.pendingMutations[0].baseRevision == 0)
    }

    private func makeVNDate(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int, _ sec: Int = 0) -> Date {
        var c = DateComponents()
        c.year = y; c.month = m; c.day = d; c.hour = h; c.minute = min; c.second = sec
        return Calendar.vietnam.date(from: c)!
    }
}
