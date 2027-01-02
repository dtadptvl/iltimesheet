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
            (1, [(420, 660, eq43.id)], 240, 0),                              // 07:00-11:00 -> 4h00, 0
            (2, [(430, 660, eq43.id)], 230, -10),                            // 07:10-11:00 -> 3h50, -10m
            (3, [(420, 645, eq43.id)], 225, -15),                            // 07:00-10:45 -> 3h45, -15m
            (4, [(405, 660, eq43.id)], 255, +15),                            // 06:45-11:00 (unclassified) -> 4h15, +15m
            (5, [(410, 675, eq43.id)], 265, +25),                            // 06:50-11:15 (unclassified) -> 4h25, +25m
            (6, [(420, 540, eq43.id), (570, 660, eq20.id)], 210, -30)        // 07:00-09:00 + 09:30-11:00 -> 3h30, -30m
        ]

        for c in cases {
            let date = WorkDate(year: 2026, month: 12, day: c.day)
            let isWithinFixedMorning = c.intervals.allSatisfy { $0.0 >= 420 && $0.1 <= 660 }
            for (start, end, eqId) in c.intervals {
                let created = try AttendanceService.upsertStructuredSession(
                    in: &db, workerId: w1.id, workDate: date,
                    startMinute: start, endMinute: end,
                    shift: isWithinFixedMorning ? .morning : nil, updateShift: true,
                    equipmentId: eqId
                )
                if !isWithinFixedMorning, let idx = db.sessions.firstIndex(where: { $0.id == created[0].id }) {
                    db.sessions[idx].shift = .morning
                }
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

        // 1. Morning 4h (07:00-11:00) + Afternoon 4h (13:00-17:00) = 8h -> 240,000 VND
        let d1 = WorkDate(year: 2026, month: 12, day: 21)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d1, startMinute: 420, endMinute: 660, shift: .morning, updateShift: true, equipmentId: eq.id)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d1, startMinute: 780, endMinute: 1020, shift: .afternoon, updateShift: true, equipmentId: eq.id)
        #expect(PayrollEngine.dailySummary(workerId: w.id, date: d1, sessions: db.sessions).dailyWageVND == 240_000)

        // 2. Morning 3h50 (07:10-11:00) + Afternoon 4h15 (unclassified 12:45-17:00) = 8h05 (485m) -> 243,000 VND (v2.6.0 1,000đ rounding)
        let d2 = WorkDate(year: 2026, month: 12, day: 22)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d2, startMinute: 430, endMinute: 660, shift: .morning, updateShift: true, equipmentId: eq.id)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d2, startMinute: 765, endMinute: 1020, shift: nil, updateShift: true, equipmentId: eq.id)
        let sum2 = PayrollEngine.dailySummary(workerId: w.id, date: d2, sessions: db.sessions)
        #expect(sum2.totalCompletedMinutes == 485 && sum2.dailyWageVND == 243_000)

        // 3. Morning 3h30 (07:00-10:30) + Afternoon 4h (13:00-17:00) = 7h30 (450m) -> 188,000 VND (v2.6.0 1,000đ rounding)
        let d3 = WorkDate(year: 2026, month: 12, day: 23)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d3, startMinute: 420, endMinute: 630, shift: .morning, updateShift: true, equipmentId: eq.id)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d3, startMinute: 780, endMinute: 1020, shift: .afternoon, updateShift: true, equipmentId: eq.id)
        let sum3 = PayrollEngine.dailySummary(workerId: w.id, date: d3, sessions: db.sessions)
        #expect(sum3.totalCompletedMinutes == 450 && sum3.dailyWageVND == 188_000)

        // 4. Three full 4h shifts = 12h (720m) -> 360,000 VND
        let d4 = WorkDate(year: 2026, month: 12, day: 24)
        let d4Now = makeVNDate(2026, 12, 24, 23, 0)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d4, startMinute: 420, endMinute: 660, shift: .morning, updateShift: true, equipmentId: eq.id, now: d4Now)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d4, startMinute: 780, endMinute: 1020, shift: .afternoon, updateShift: true, equipmentId: eq.id, now: d4Now)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d4, startMinute: 1080, endMinute: 1320, shift: .evening, updateShift: true, equipmentId: eq.id, now: d4Now)
        let sum4 = PayrollEngine.dailySummary(workerId: w.id, date: d4, sessions: db.sessions)
        #expect(sum4.totalCompletedMinutes == 720 && sum4.dailyWageVND == 360_000)

        // Verify shift comparison reporting reconciles cleanly
        let report = ReportingEngine.generate(query: .week(containing: d1), db: db)
        #expect(report.isReconciled == true)
        #expect(report.totalPayrollVND == 240_000 + 243_000 + 188_000 + 360_000)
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

        // 1. At 15:00, checkout preview for 17:00 is valid ONLY as a scheduled future checkout (`isScheduledFuture == true`)
        let futurePreview = ShiftEngine.checkoutPreview(session: s1, proposedEndDate: t1700, allDaySessions: db.sessions, schedules: db.shiftSchedules, now: t1500)
        #expect(futurePreview.isValid == true)
        #expect(futurePreview.isScheduledFuture == true)
        #expect(futurePreview.validationMessage == nil)

        // 2. At 15:00, immediate endRealTimeSession at 17:00 MUST still be rejected — worker stays active, equipment stays occupied, 0 extra mutations!
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: s1.id, endTime: t1700, now: t1500)
        }
        #expect(db.sessions.first { $0.id == s1.id }?.state == .active)
        #expect(!AttendanceService.isEquipmentAvailable(eq1.id, in: db, now: t1500))
        #expect(db.pendingMutations.count == mutationsBeforeReject)

        // 3. Quick-text setting 13h-17h at 15:00 (v2.11.7) saves a SCHEDULED checkout (NOT completed, custody STILL active, 0 completed wages!)
        let quickSched = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: w1.id, workDate: day, text: "13h-17h",
            equipmentId: eq1.id, siteId: nil, allowIncomplete: false, now: t1500
        )
        #expect(quickSched.count == 1)
        #expect(quickSched[0].state == .active)
        #expect(quickSched[0].endMinute == nil)
        #expect(quickSched[0].scheduledEndMinute == 17 * 60)
        #expect(db.sessions.first { $0.id == s1.id }?.state == .active)
        #expect(!AttendanceService.isEquipmentAvailable(eq1.id, in: db, now: t1500))
        #expect(PayrollEngine.dailySummary(workerId: w1.id, date: day, sessions: db.sessions).totalCompletedMinutes == 0)

        // 4. Structured editor setting endMinute = 17:00 on active s1 at 15:00 saves a SCHEDULED checkout (NOT completed, custody STILL active, 0 completed wages!)
        let schedSaved = try AttendanceService.upsertStructuredSession(
            in: &db, sessionId: s1.id, workerId: w1.id, workDate: day,
            startMinute: 13 * 60, endMinute: 17 * 60,
            shift: .afternoon, updateShift: true, equipmentId: eq1.id, now: t1500
        )
        #expect(schedSaved.count == 1)
        #expect(schedSaved[0].state == .active)
        #expect(schedSaved[0].endMinute == nil)
        #expect(schedSaved[0].scheduledEndMinute == 17 * 60)
        #expect(!AttendanceService.isEquipmentAvailable(eq1.id, in: db, now: t1500))
        #expect(PayrollEngine.dailySummary(workerId: w1.id, date: day, sessions: db.sessions).totalCompletedMinutes == 0)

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

        // w1 completed at 14:50 (110m -> 46,000 VND under v2.6.0 1,000đ rounding) and eq1 immediately available!
        #expect(db.sessions.first { $0.id == s1.id }?.state == .completed)
        #expect(db.sessions.first { $0.id == s1.id }?.durationMinutes == 110)
        #expect(AttendanceService.isEquipmentAvailable(eq1.id, in: db))
        #expect(PayrollEngine.dailySummary(workerId: w1.id, date: day, sessions: db.sessions).dailyWageVND == 46_000)

        // w2 STILL active & holding eq2!
        #expect(db.sessions.first { $0.id == s2.id }?.state == .active)
        #expect(!AttendanceService.isEquipmentAvailable(eq2.id, in: db, now: t1500))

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

        // 2. Check-in at 20:30 Dec 24 -> occupied on Dec 24; once Dec 25 starts (no-overnight-work policy v2.9.0),
        //    previous-day active session is stale and no longer locks equipment on Dec 25.
        let s1 = try AttendanceService.startRealTimeSession(
            in: &db, workerId: w1.id, equipmentId: eq43.id, shift: .evening,
            startTime: makeVNDate(2026, 12, 24, 20, 30), now: makeVNDate(2026, 12, 24, 20, 30)
        )
        #expect(!AttendanceService.isEquipmentAvailable(eq43.id, in: db, now: makeVNDate(2026, 12, 24, 22, 0)))
        let activeAfterMidnight = ShiftEngine.workerShiftSummary(
            workerId: w1.id, shift: .evening, date: dec24,
            sessions: db.sessions, schedules: db.shiftSchedules,
            now: makeVNDate(2026, 12, 25, 0, 15)
        )
        #expect(activeAfterMidnight.status == .active)
        #expect(activeAfterMidnight.provisionalElapsedMinutes == 225)
        #expect(ShiftEngine.isStalePreviousDayActive(s1, schedules: db.shiftSchedules, now: makeVNDate(2026, 12, 25, 0, 15)) == true)

        // At 00:15 Dec 25, checking out at 00:30 Dec 25 (future!) MUST fail
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.endRealTimeSession(
                in: &db, sessionId: s1.id,
                endTime: makeVNDate(2026, 12, 25, 0, 30),
                now: makeVNDate(2026, 12, 25, 0, 15)
            )
        }
        #expect(!AttendanceService.isEquipmentAvailable(eq43.id, in: db, now: makeVNDate(2026, 12, 24, 23, 59)))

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

        // Calendar-day payroll allocates 210m (Dec 24 -> 88,000 VND) and 30m (Dec 25 -> 13,000 VND) under v2.6.0 1,000đ rounding
        let pay24 = PayrollEngine.dailySummary(workerId: w1.id, date: dec24, sessions: db.sessions)
        let pay25 = PayrollEngine.dailySummary(workerId: w1.id, date: dec25, sessions: db.sessions)
        #expect(pay24.totalCompletedMinutes == 210 && pay24.dailyWageVND == 88_000)
        #expect(pay25.totalCompletedMinutes == 30 && pay25.dailyWageVND == 13_000)

        // 4. Multi-session + internal break + early arrival + late departure across midnight on Dec 26 (21:00-01:00 (+1))
        //    20:45-23:00 (135m) + 23:30-01:15 (105m -> 30m + 75m) => total 240m, arrival +15, departure +15, break 30, net 0!
        //    (Legacy Build 9 overnight records use shift: nil at write time, then tag .evening to verify historical summary math.)
        let ov1 = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: w2.id, workDate: dec26,
            startMinute: 20 * 60 + 45, endMinute: 23 * 60,
            shift: nil, updateShift: true, equipmentId: eq20.id,
            now: makeVNDate(2026, 12, 27, 2, 0)
        )
        let ov2 = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: w2.id, workDate: dec26,
            startMinute: 23 * 60 + 30, endMinute: 75, crossesMidnight: true,
            shift: nil, updateShift: true, equipmentId: eq43.id,
            now: makeVNDate(2026, 12, 27, 2, 0)
        )
        for seg in (ov1 + ov2) {
            if let idx = db.sessions.firstIndex(where: { $0.id == seg.id }) {
                db.sessions[idx].shift = .evening
            }
        }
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

    @Test("Build 10 Sec 3: Unified compact Vietnamese duration formatter matches all 16 examples and nonzero adjustment rules")
    func build10DurationFormattingAndNonzeroAdjustments() throws {
        let cases: [(Int, String)] = [
            (5, "5p"), (15, "15p"), (30, "0.5h"), (40, "40p"),
            (60, "1h"), (80, "1h20p"), (90, "1.5h"), (120, "2h"),
            (130, "2h10p"), (150, "2.5h"), (180, "3h"), (210, "3.5h"),
            (240, "4h"), (270, "4.5h"), (485, "8h5p"), (510, "8.5h")
        ]
        for (mins, expected) in cases {
            #expect(MinuteFormatter.formatDurationShortVietnamese(mins) == expected, "Expected \(mins)m -> \(expected)")
        }

        // Signed adjustment notation & exact clock times untouched
        #expect(ShiftEngine.formatSignedMinutes(-150) == "−2.5h")
        #expect(ShiftEngine.formatSignedMinutes(-30) == "−0.5h")
        #expect(ShiftEngine.formatSignedMinutes(130) == "+2h10p")
        #expect(MinuteFormatter.formatClockVietnamese(7 * 60 + 30) == "7h30")
        #expect(MinuteFormatter.formatClockVietnamese(13 * 60 + 30) == "13h30")

        // Verify exact 4h shift produces nil formattedNetAdjustmentVietnamese (no "(Đúng giờ)")
        // and nonzero adjustments format as "Sớm 0.5h", "Muộn 15p", "Về sớm 1.5h", "Về muộn 2h10p"
        var db = DatabaseSnapshot()
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn Một", birthYear: 1980).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị Hai", birthYear: 1985).worker
        let w3 = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn Ba", birthYear: 1990).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL01")
        let eq2 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL02")
        let eq3 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL03")
        let day = WorkDate(year: 2026, month: 12, day: 24)
        let now = makeVNDate(2026, 12, 24, 22, 0)

        let s1Created = try AttendanceService.upsertStructuredSession(in: &db, workerId: w1.id, workDate: day, startMinute: 420, endMinute: 660, shift: .morning, updateShift: true, equipmentId: eq1.id, now: now)
        let s2Created = try AttendanceService.upsertStructuredSession(in: &db, workerId: w2.id, workDate: day, startMinute: 390, endMinute: 570, shift: nil, updateShift: true, equipmentId: eq2.id, now: now)
        let s3Created = try AttendanceService.upsertStructuredSession(in: &db, workerId: w3.id, workDate: day, startMinute: 435, endMinute: 790, shift: nil, updateShift: true, equipmentId: eq3.id, now: now)
        _ = s1Created
        for seg in (s2Created + s3Created) {
            if let idx = db.sessions.firstIndex(where: { $0.id == seg.id }) {
                db.sessions[idx].shift = .morning
            }
        }

        let s1 = ShiftEngine.workerShiftSummary(workerId: w1.id, shift: .morning, date: day, sessions: db.sessions)
        #expect(s1.netAdjustmentMinutes == 0)
        #expect(s1.formattedNetAdjustmentVietnamese == nil)
        #expect(s1.adjustmentHighlightsVietnamese.isEmpty)

        let s2 = ShiftEngine.workerShiftSummary(workerId: w2.id, shift: .morning, date: day, sessions: db.sessions)
        #expect(s2.adjustmentHighlightsVietnamese.contains("Sớm 0.5h"))
        #expect(s2.adjustmentHighlightsVietnamese.contains("Về sớm 1.5h"))
        #expect(s2.formattedNetAdjustmentVietnamese == "−1h")

        let s3 = ShiftEngine.workerShiftSummary(workerId: w3.id, shift: .morning, date: day, sessions: db.sessions)
        #expect(s3.adjustmentHighlightsVietnamese.contains("Muộn 15p"))
        #expect(s3.adjustmentHighlightsVietnamese.contains("Về muộn 2h10p"))
    }

    @Test("Build 10 Sec 7, 8, 9, 10, 11 & 15A/15B: Cross-date independence, overlap override, camera transfer, soft-delete, default Site, overnight reporting & bulk checkout scope")
    func build10OperationalIntegritySuite() throws {
        var db = DatabaseSnapshot()
        let dec23 = WorkDate(year: 2026, month: 12, day: 23)
        let dec24 = WorkDate(year: 2026, month: 12, day: 24)
        let dec25 = WorkDate(year: 2026, month: 12, day: 25)

        // Sec 11: Default Site "Trịnh Xá" creation and zero-duplicate reuse
        let site1 = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: makeVNDate(2026, 12, 24, 7, 0))
        let site2 = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: makeVNDate(2026, 12, 24, 7, 5))
        #expect(site1.id == site2.id)
        #expect(db.sites.filter { !$0.isDeleted }.count == 1)

        let wA = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1980).worker
        let wB = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị Bình", birthYear: 1986).worker
        let wC = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn Cường", birthYear: 1991).worker
        let eq43 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL43")
        let eq50 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL50")

        // Sec 7: Stale previous-day active session on Dec 24 (13:00, never checked out) MUST NOT block Dec 25 check-in!
        let staleDec24 = try AttendanceService.startRealTimeSession(
            in: &db, workerId: wA.id, equipmentId: eq43.id, siteId: site1.id, shift: .afternoon,
            startTime: makeVNDate(2026, 12, 24, 13, 0), now: makeVNDate(2026, 12, 24, 13, 5)
        )
        #expect(ShiftEngine.isStalePreviousDayActive(staleDec24, schedules: db.shiftSchedules, now: makeVNDate(2026, 12, 25, 7, 30)) == true)

        // Authoritative v2.9.0 no-overnight-work policy: even an evening session from Dec 24 is stale at 00:25 on Dec 25!
        _ = try AttendanceService.setEveningShiftSchedule(in: &db, workDate: dec24, startMinute: 20 * 60 + 30)
        let overnightDec24 = try AttendanceService.startRealTimeSession(
            in: &db, workerId: wC.id, equipmentId: eq50.id, siteId: site1.id, shift: .evening,
            startTime: makeVNDate(2026, 12, 24, 20, 30), now: makeVNDate(2026, 12, 24, 20, 35)
        )
        #expect(ShiftEngine.isStalePreviousDayActive(overnightDec24, schedules: db.shiftSchedules, now: makeVNDate(2026, 12, 25, 0, 25)) == true)

        // Check in Worker A on Dec 25 morning with SAME IL43 -> automatically transitions Dec 24 stale session to .incomplete (endMinute == nil!)
        let todayA = try AttendanceService.startRealTimeSession(
            in: &db, workerId: wA.id, equipmentId: eq43.id, siteId: site1.id, shift: .morning,
            startTime: makeVNDate(2026, 12, 25, 7, 30), now: makeVNDate(2026, 12, 25, 7, 35)
        )
        let updatedStale = db.sessions.first { $0.id == staleDec24.id }!
        #expect(updatedStale.state == .incomplete)
        #expect(updatedStale.endMinute == nil) // Never fabricated!
        #expect(todayA.state == .active && todayA.workDate == dec25)

        // While Worker A is active today (Dec 25), adding a completed historical session on Dec 23 MUST succeed!
        let histDec23 = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: wA.id, workDate: dec23,
            startMinute: 7 * 60, endMinute: 11 * 60,
            shift: .morning, updateShift: true, equipmentId: eq43.id, siteId: site1.id,
            now: makeVNDate(2026, 12, 25, 7, 40)
        )
        #expect(histDec23.count == 1 && histDec23[0].durationMinutes == 240)

        // Sec 15B: Bulk checkout scoped to operationalDate == dec25 NEVER touches Dec 24 overnight session!
        // First let's verify Dec 24 overnight checkout works with operationalDate == dec24
        let overnightBulkOut = AttendanceService.bulkCheckOut(
            in: &db, workerIds: [wA.id, wC.id], operationalDate: dec24, shift: .evening,
            endTime: makeVNDate(2026, 12, 25, 0, 30), now: makeVNDate(2026, 12, 25, 0, 35)
        )
        #expect(overnightBulkOut.succeededWorkerIds == [wC.id])
        #expect(overnightBulkOut.failures.count == 1) // wA is on dec25, not dec24!

        // Sec 15A: Overnight reporting date scope: Dec 24 report shows full 240m / 0 adj for Evening shift,
        // while Dec 24 calendar payroll stays 210m (90,000 VND) and Dec 25 report shows 0 evening participations!
        let repDec24 = ReportingEngine.generate(query: ReportQuery(periodKind: .custom, startDate: dec24, endDate: dec24), db: db)
        let repDec25 = ReportingEngine.generate(query: ReportQuery(periodKind: .custom, startDate: dec25, endDate: dec25), db: db)
        let eveRow24 = repDec24.shiftBreakdown.first { $0.shift == .evening }!
        let eveRow25 = repDec25.shiftBreakdown.first { $0.shift == .evening }!
        #expect(eveRow24.participatingCount == 1)
        #expect(eveRow24.totalCompletedMinutes == 240)
        #expect(eveRow24.totalNetAdjustmentMinutes == 0)
        #expect(repDec24.totalMinutes == 210 && repDec24.totalPayrollVND == 88_000)
        #expect(eveRow25.participatingCount == 0 && eveRow25.totalCompletedMinutes == 0)
        #expect(repDec25.totalMinutes == 30 && repDec25.totalPayrollVND == 13_000)

        // Sec 8a: Explicit active equipment transfer (Worker A holds IL43 -> transfer to Worker B without closing Worker A!)
        let todayB = try AttendanceService.transferActiveEquipment(
            in: &db, equipmentId: eq43.id, toWorkerId: wB.id, siteId: site1.id, shift: .morning,
            startTime: makeVNDate(2026, 12, 25, 8, 0), now: makeVNDate(2026, 12, 25, 8, 5)
        )
        let detachedA = db.sessions.first { $0.id == todayA.id }!
        #expect(detachedA.state == .active) // Still active!
        #expect(detachedA.endMinute == nil) // Never fabricated checkout!
        #expect(detachedA.equipmentId == nil)
        #expect(todayB.equipmentId == eq43.id && todayB.state == .active)
        #expect(db.auditLog.contains(where: { $0.action == "equipment_transfer" }))

        // End Worker B at 09:05 on IL43, then try starting Worker C at 08:20 (45m historical overlap!)
        _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: todayB.id, endTime: makeVNDate(2026, 12, 25, 9, 5), now: makeVNDate(2026, 12, 25, 9, 10))
        // Default rejects with equipmentTimeConflict
        do {
            _ = try AttendanceService.startRealTimeSession(
                in: &db, workerId: wC.id, equipmentId: eq43.id, siteId: site1.id, shift: .morning,
                startTime: makeVNDate(2026, 12, 25, 8, 20), allowEquipmentTimeOverlap: false, now: makeVNDate(2026, 12, 25, 9, 15)
            )
            Issue.record("Expected equipmentTimeConflict without explicit override")
        } catch let err as DomainError {
            if case .equipmentTimeConflict(let code, _, _) = err {
                #expect(code == "IL43")
            } else {
                Issue.record("Unexpected DomainError: \(err)")
            }
        }
        // Confirmed override succeeds regardless of overlap size (45m) and records audit!
        let overrideC = try AttendanceService.startRealTimeSession(
            in: &db, workerId: wC.id, equipmentId: eq43.id, siteId: site1.id, shift: .morning,
            startTime: makeVNDate(2026, 12, 25, 8, 20), allowEquipmentTimeOverlap: true, now: makeVNDate(2026, 12, 25, 9, 15)
        )
        #expect(overrideC.equipmentId == eq43.id)
        #expect(db.auditLog.contains(where: { $0.action == "equipment_overlap_override" }))

        // Sec 10: Equipment soft-delete rejects while occupied, succeeds after checkout, and restores original UUID on re-add
        do {
            _ = try AttendanceService.softDeleteEquipment(in: &db, equipmentId: eq43.id, now: makeVNDate(2026, 12, 25, 9, 20))
            Issue.record("Expected equipmentOccupied when deleting occupied equipment")
        } catch let err as DomainError {
            if case .equipmentOccupied = err { /* expected */ } else { Issue.record("Unexpected: \(err)") }
        }
        _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: overrideC.id, endTime: makeVNDate(2026, 12, 25, 9, 30), allowEquipmentTimeOverlap: true, now: makeVNDate(2026, 12, 25, 9, 35))
        let deletedEq = try AttendanceService.softDeleteEquipment(in: &db, equipmentId: eq43.id, now: makeVNDate(2026, 12, 25, 9, 40))
        #expect(deletedEq.isDeleted)
        #expect(!AttendanceService.equipmentAvailability(in: db).available.contains(where: { $0.id == eq43.id }))
        let restoredEq = try AttendanceService.findOrCreateEquipment(in: &db, code: "il43", now: makeVNDate(2026, 12, 25, 9, 45))
        #expect(restoredEq.id == eq43.id && !restoredEq.isDeleted)

        // Sec 9: Worker soft-delete removes from active search, releases active session to .incomplete, preserves historical payroll & reports, and allows payment + restore!
        _ = try AttendanceService.softDeleteWorker(in: &db, workerId: wA.id, now: makeVNDate(2026, 12, 25, 9, 50))
        #expect(!VietnameseSearch.searchWorkers(query: "", in: db.workers).contains(where: { $0.id == wA.id }))
        #expect(db.sessions.first { $0.id == todayA.id }?.state == .incomplete)
        #expect(db.sessions.first { $0.id == todayA.id }?.endMinute == nil)
        let weekMon = dec23.weekStartMonday()
        let payrollDeleted = PayrollEngine.weeklyPayroll(worker: db.workers.first { $0.id == wA.id }!, weekStart: weekMon, sessions: db.sessions, payments: db.payments)
        #expect(payrollDeleted.totalMinutes == 240 && payrollDeleted.totalWageVND == 100_000)
        // Owner can still record final payment for soft-deleted worker's unpaid balance!
        let payFinal = try AttendanceService.recordPayment(in: &db, workerId: wA.id, weekStart: weekMon, amountVND: 100_000, now: makeVNDate(2026, 12, 25, 9, 55))
        #expect(payFinal.amountVND == 100_000)
        _ = try AttendanceService.restoreWorker(in: &db, workerId: wA.id, now: makeVNDate(2026, 12, 25, 10, 0))
        #expect(VietnameseSearch.searchWorkers(query: "", in: db.workers).contains(where: { $0.id == wA.id }))
    }

    @Test("Build 11 P1-2: Approved equipment-overlap check-in persists across restart, allows normal single & bulk checkout, and still guards genuinely NEW conflicts")
    func build11P1_2_equipmentOverlapOverrideFullLifecycle() throws {
        var db = DatabaseSnapshot()
        let day = WorkDate(year: 2026, month: 12, day: 25)
        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: makeVNDate(2026, 12, 25, 7, 0))
        let wA = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1980).worker
        let wB = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị Bình", birthYear: 1985).worker
        let wC = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn Cường", birthYear: 1990).worker
        let wD = try AttendanceService.createWorker(in: &db, fullName: "Phạm Thị Dung", birthYear: 1988).worker
        let eq43 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL43")
        let eq50 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL50")
        let eq60 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL60")

        // 1. Worker A uses IL43 from 07:30 until 08:05 and returns it cleanly.
        let sA = try AttendanceService.startRealTimeSession(
            in: &db, workerId: wA.id, equipmentId: eq43.id, siteId: site.id, shift: .morning,
            startTime: makeVNDate(2026, 12, 25, 7, 30), now: makeVNDate(2026, 12, 25, 7, 35)
        )
        _ = try AttendanceService.endRealTimeSession(
            in: &db, sessionId: sA.id, endTime: makeVNDate(2026, 12, 25, 8, 5), now: makeVNDate(2026, 12, 25, 8, 10)
        )

        // 2. Worker B receives IL43 starting at 08:00 (overlaps 07:30-08:05 by 5m).
        // Without approval, check-in is rejected with equipmentTimeConflict.
        do {
            _ = try AttendanceService.startRealTimeSession(
                in: &db, workerId: wB.id, equipmentId: eq43.id, siteId: site.id, shift: .morning,
                startTime: makeVNDate(2026, 12, 25, 8, 0), allowEquipmentTimeOverlap: false, now: makeVNDate(2026, 12, 25, 8, 12)
            )
            Issue.record("Expected equipmentTimeConflict before explicit check-in approval")
        } catch let err as DomainError {
            if case .equipmentTimeConflict(let code, _, _) = err {
                #expect(code == "IL43")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        // Owner approves "Vẫn cấp máy" -> session persists approvedEquipmentOverlaps for sA + audit record!
        let sB = try AttendanceService.startRealTimeSession(
            in: &db, workerId: wB.id, equipmentId: eq43.id, siteId: site.id, shift: .morning,
            startTime: makeVNDate(2026, 12, 25, 8, 0), allowEquipmentTimeOverlap: true, now: makeVNDate(2026, 12, 25, 8, 12)
        )
        #expect(sB.approvedConflictSessionIds(for: eq43.id) == [sA.id])
        #expect(db.auditLog.contains(where: { $0.action == "equipment_overlap_override" && $0.entityId == eq43.id.uuidString }))

        // 3. Simulate full app restart via LocalDatabaseStore round-trip!
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-b11-restart-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let localStore = LocalDatabaseStore(directoryURL: tmpDir)
        try localStore.save(db)
        var restarted = try localStore.load()
        #expect(restarted.sessions.first { $0.id == sB.id }?.approvedConflictSessionIds(for: eq43.id) == [sA.id])

        // 4. Future checkout MUST STILL be rejected even with approved overlap!
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.endRealTimeSession(
                in: &restarted, sessionId: sB.id,
                endTime: makeVNDate(2026, 12, 25, 11, 30),
                allowEquipmentTimeOverlap: false,
                now: makeVNDate(2026, 12, 25, 10, 0)
            )
        }

        // 5. At 11:00, NORMAL single checkout (allowEquipmentTimeOverlap: FALSE!) MUST SUCCEED without re-blocking!
        let completedB = try AttendanceService.endRealTimeSession(
            in: &restarted, sessionId: sB.id,
            endTime: makeVNDate(2026, 12, 25, 11, 0),
            allowEquipmentTimeOverlap: false,
            now: makeVNDate(2026, 12, 25, 11, 0)
        )
        #expect(completedB.count == 1)
        #expect(completedB[0].state == .completed && completedB[0].durationMinutes == 180)
        #expect(AttendanceService.isEquipmentAvailable(eq43.id, in: restarted))
        #expect(restarted.equipmentAssignments.first { $0.sessionId == sB.id }?.returnedAt != nil)
        let payB = PayrollEngine.dailySummary(workerId: wB.id, date: day, sessions: restarted.sessions)
        #expect(payB.totalCompletedMinutes == 180 && payB.dailyWageVND == 75_000)

        // 6. Verify NO blanket exemption: a genuinely NEW unapproved historical conflict inserted after check-in
        // MUST STILL trigger equipmentTimeConflict at checkout until explicitly confirmed!
        let sB2 = try AttendanceService.startRealTimeSession(
            in: &restarted, workerId: wB.id, equipmentId: eq43.id, siteId: site.id, shift: .afternoon,
            startTime: makeVNDate(2026, 12, 25, 13, 0), now: makeVNDate(2026, 12, 25, 13, 5)
        )
        let sC = try AttendanceService.startRealTimeSession(
            in: &restarted, workerId: wC.id, equipmentId: eq50.id, siteId: site.id, shift: .afternoon,
            startTime: makeVNDate(2026, 12, 25, 13, 0), now: makeVNDate(2026, 12, 25, 13, 5)
        )
        let sD = try AttendanceService.startRealTimeSession(
            in: &restarted, workerId: wD.id, equipmentId: eq60.id, siteId: site.id, shift: .afternoon,
            startTime: makeVNDate(2026, 12, 25, 13, 0), now: makeVNDate(2026, 12, 25, 13, 5)
        )
        // Worker A had a historical session on eq60 15:00-16:00 added later via override (so sD does NOT have approval for it!)
        let newHistA = try AttendanceService.upsertStructuredSession(
            in: &restarted, workerId: wA.id, workDate: day,
            startMinute: 15 * 60, endMinute: 16 * 60,
            shift: .afternoon, updateShift: true,
            equipmentId: eq60.id, siteId: site.id,
            allowEquipmentTimeOverlap: true,
            now: makeVNDate(2026, 12, 25, 16, 30)
        )[0]
        // Also Worker A had a historical session on eq43 12:30-13:10 that sB2 explicitly approved (simulate via direct historical + approved check-in)
        _ = sB2
        _ = sC
        _ = sD

        // Bulk checkout at 17:00 without override:
        // - wB & wC succeed immediately
        // - wD fails with typed equipmentOverlapConflictWorkerIds == [wD.id] (genuinely new conflict with newHistA!)
        let bulkRes1 = AttendanceService.bulkCheckOut(
            in: &restarted,
            workerIds: [wB.id, wC.id, wD.id],
            operationalDate: day,
            shift: .afternoon,
            endTime: makeVNDate(2026, 12, 25, 17, 0),
            allowEquipmentTimeOverlap: false,
            now: makeVNDate(2026, 12, 25, 17, 0)
        )
        #expect(Set(bulkRes1.succeededWorkerIds) == Set([wB.id, wC.id]))
        #expect(bulkRes1.equipmentOverlapConflictWorkerIds == [wD.id])
        #expect(restarted.sessions.first { $0.id == sD.id }?.state == .active) // Still active!
        #expect(!AttendanceService.isEquipmentAvailable(eq60.id, in: restarted, now: makeVNDate(2026, 12, 25, 17, 0))) // Custody preserved!

        // Retry ONLY failed conflicting worker wD with explicit override -> succeeds, persists approval for newHistA, returns eq60!
        let bulkRes2 = AttendanceService.bulkCheckOut(
            in: &restarted,
            workerIds: bulkRes1.equipmentOverlapConflictWorkerIds,
            operationalDate: day,
            shift: .afternoon,
            endTime: makeVNDate(2026, 12, 25, 17, 0),
            allowEquipmentTimeOverlap: true,
            now: makeVNDate(2026, 12, 25, 17, 0)
        )
        #expect(bulkRes2.succeededWorkerIds == [wD.id])
        #expect(bulkRes2.failures.isEmpty)
        let finalizedD = restarted.sessions.first { $0.id == sD.id }!
        #expect(finalizedD.state == .completed && finalizedD.durationMinutes == 240)
        #expect(finalizedD.approvedConflictSessionIds(for: eq60.id).contains(newHistA.id))
        #expect(AttendanceService.isEquipmentAvailable(eq60.id, in: restarted))

        // Verify bulk checkout ALSO succeeds without override when worker previously approved overlap at check-in!
        let sE_hist = try AttendanceService.upsertStructuredSession(
            in: &restarted, workerId: wA.id, workDate: day,
            startMinute: 17 * 60 + 30, endMinute: 18 * 60 + 10,
            shift: nil, updateShift: true,
            equipmentId: eq43.id, siteId: site.id,
            now: makeVNDate(2026, 12, 25, 18, 12)
        )[0]
        let sC_eve = try AttendanceService.startRealTimeSession(
            in: &restarted, workerId: wC.id, equipmentId: eq43.id, siteId: site.id, shift: .evening,
            startTime: makeVNDate(2026, 12, 25, 18, 0), allowEquipmentTimeOverlap: true, now: makeVNDate(2026, 12, 25, 18, 15)
        )
        #expect(sC_eve.approvedConflictSessionIds(for: eq43.id) == [sE_hist.id])
        let bulkResApproved = AttendanceService.bulkCheckOut(
            in: &restarted,
            workerIds: [wC.id],
            operationalDate: day,
            shift: .evening,
            endTime: makeVNDate(2026, 12, 25, 22, 0),
            allowEquipmentTimeOverlap: false,
            now: makeVNDate(2026, 12, 25, 22, 0)
        )
        #expect(bulkResApproved.succeededWorkerIds == [wC.id])
        #expect(bulkResApproved.failures.isEmpty)
        #expect(AttendanceService.isEquipmentAvailable(eq43.id, in: restarted))
    }

    @Test("v2.1.0 Build 12: Historical attendance independence (single & bulk), non-overlapping defaults after 07:00-10:08, active/completed edit & exact-minute preservation")
    func build12HistoricalIndependenceAndUnifiedEntry() throws {
        var db = DatabaseSnapshot()
        let dec24 = WorkDate(year: 2026, month: 12, day: 24)
        let dec25 = WorkDate(year: 2026, month: 12, day: 25)
        let dec26 = WorkDate(year: 2026, month: 12, day: 26)
        let nowDec25 = makeVNDate(2026, 12, 25, 10, 35)

        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: nowDec25)
        let wA = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1980, now: nowDec25).worker
        let wB = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị Bình", birthYear: 1985, now: nowDec25).worker
        let wC = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn Cường", birthYear: 1990, now: nowDec25).worker
        let eq43 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL43", now: nowDec25)
        let eq50 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL50", now: nowDec25)

        // 1. Worker A & Worker B are ACTIVELY working today (Dec 25) holding IL43 and IL50.
        let activeA = try AttendanceService.startRealTimeSession(
            in: &db, workerId: wA.id, equipmentId: eq43.id, siteId: site.id, shift: .morning,
            startTime: makeVNDate(2026, 12, 25, 7, 30), now: nowDec25
        )
        let activeB = try AttendanceService.startRealTimeSession(
            in: &db, workerId: wB.id, equipmentId: eq50.id, siteId: site.id, shift: .morning,
            startTime: makeVNDate(2026, 12, 25, 7, 35), now: nowDec25
        )
        #expect(!AttendanceService.isEquipmentAvailable(eq43.id, in: db, now: nowDec25))
        #expect(!AttendanceService.isEquipmentAvailable(eq50.id, in: db, now: nowDec25))

        // 2. Single historical completed entry on Dec 24 (13:00-17:00) for active Worker A using SAME IL43 -> SUCCEEDS without touching Dec 25!
        let histA = try AttendanceService.upsertStructuredSession(
            in: &db, sessionId: nil, workerId: wA.id, workDate: dec24,
            startMinute: 13 * 60, endMinute: 17 * 60, crossesMidnight: false,
            shift: .afternoon, updateShift: true,
            equipmentId: eq43.id, siteId: site.id, now: nowDec25
        )
        #expect(histA.count == 1 && histA[0].state == .completed && histA[0].durationMinutes == 240)
        // Dec 25 active session & live custody remain 100% untouched!
        let stillActiveA = db.sessions.first { $0.id == activeA.id }!
        #expect(stillActiveA.state == .active && stillActiveA.endMinute == nil && stillActiveA.equipmentId == eq43.id)
        #expect(!AttendanceService.isEquipmentAvailable(eq43.id, in: db, now: nowDec25))

        // 3. Bulk completed historical entry on Dec 24 (07:00-11:00) for BOTH active workers (wA & wB) using their same today equipment -> SUCCEEDS!
        let bulkHist = AttendanceService.bulkRecordAttendance(
            in: &db,
            workerIds: [wA.id, wB.id],
            workDate: dec24,
            equipmentByWorker: [wA.id: eq43.id, wB.id: eq50.id],
            siteId: site.id,
            shift: .morning,
            startMinute: 7 * 60,
            endMinute: 11 * 60,
            now: nowDec25
        )
        #expect(Set(bulkHist.succeededWorkerIds) == Set([wA.id, wB.id]))
        #expect(bulkHist.failures.isEmpty)
        #expect(db.sessions.first { $0.id == activeA.id }?.state == .active)
        #expect(db.sessions.first { $0.id == activeB.id }?.state == .active)
        // Dec 24 payroll for wA: 4h morning + 4h afternoon = 8h -> 240,000 VND!
        let payA24 = PayrollEngine.dailySummary(workerId: wA.id, date: dec24, sessions: db.sessions)
        #expect(payA24.totalCompletedMinutes == 480 && payA24.dailyWageVND == 240_000)

        // Future date rejected in bulkRecordAttendance
        let futureBulk = AttendanceService.bulkRecordAttendance(
            in: &db, workerIds: [wC.id], workDate: dec26,
            equipmentByWorker: [wC.id: eq43.id], siteId: site.id, shift: .morning,
            startMinute: 7 * 60 + 30, endMinute: 11 * 60 + 30, now: nowDec25
        )
        #expect(futureBulk.succeededWorkerIds.isEmpty && futureBulk.failures.count == 1)

        // 4. Structured session defaults & overlap validation (Acceptance: existing 07:00-10:08)
        let eq60 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL60", now: nowDec25)
        let completedC = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: wC.id, workDate: dec25,
            startMinute: 7 * 60, endMinute: 10 * 60 + 8, crossesMidnight: false,
            shift: .morning, updateShift: true,
            equipmentId: eq60.id, siteId: site.id, now: nowDec25
        )[0]
        #expect(completedC.startMinute == 420 && completedC.endMinute == 608)

        // Suggested non-overlapping start minute after 07:00-10:08 MUST be 10:10 (610), NOT 07:30 (450)!
        let suggested = AttendanceService.suggestedNonOverlappingStartMinute(
            workerId: wC.id, workDate: dec25, shift: .morning, in: db, now: nowDec25
        )
        #expect(suggested == 10 * 60 + 10)

        // Starting a new active session at 10:00 MUST be rejected due to overlap with 07:00-10:08
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.upsertStructuredSession(
                in: &db, workerId: wC.id, workDate: dec25,
                startMinute: 10 * 60, endMinute: nil,
                shift: .morning, updateShift: true,
                equipmentId: eq60.id, siteId: site.id, now: nowDec25
            )
        }

        // Starting a new active session at 10:30 with Giờ ra = Đang làm (endMinute == nil) MUST SUCCEED and remain active!
        let activeC2 = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: wC.id, workDate: dec25,
            startMinute: 10 * 60 + 30, endMinute: nil,
            shift: .morning, updateShift: true,
            equipmentId: eq60.id, siteId: site.id, now: nowDec25
        )[0]
        #expect(activeC2.state == .active && activeC2.endMinute == nil && activeC2.startMinute == 10 * 60 + 30)
        #expect(!AttendanceService.isEquipmentAvailable(eq60.id, in: db, now: nowDec25))

        // 5. Editing active session: change start time (10:30 -> 10:25) while keeping Giờ ra = Đang làm -> stays active!
        let editedActiveC2 = try AttendanceService.upsertStructuredSession(
            in: &db, sessionId: activeC2.id, workerId: wC.id, workDate: dec25,
            startMinute: 10 * 60 + 25, endMinute: nil,
            shift: .morning, updateShift: true,
            equipmentId: eq60.id, siteId: site.id, now: nowDec25
        )[0]
        #expect(editedActiveC2.state == .active && editedActiveC2.endMinute == nil && editedActiveC2.startMinute == 10 * 60 + 25)

        // Select concrete end time (10:35) -> completes & immediately returns eq60!
        let completedC2 = try AttendanceService.upsertStructuredSession(
            in: &db, sessionId: activeC2.id, workerId: wC.id, workDate: dec25,
            startMinute: 10 * 60 + 25, endMinute: 10 * 60 + 35,
            shift: .morning, updateShift: true,
            equipmentId: eq60.id, siteId: site.id, now: nowDec25
        )[0]
        #expect(completedC2.state == .completed && completedC2.durationMinutes == 10)
        #expect(AttendanceService.isEquipmentAvailable(eq60.id, in: db))

        // 6. Exact-minute preservation: open 07:00-10:08, update notes without changing times -> exact 07:00 & 10:08 preserved!
        let exactPreserved = try AttendanceService.upsertStructuredSession(
            in: &db, sessionId: completedC.id, workerId: wC.id, workDate: dec25,
            startMinute: 420, endMinute: 608,
            shift: .morning, updateShift: true,
            equipmentId: eq60.id, siteId: site.id, notes: "Giữ nguyên phút lẻ", now: nowDec25
        )[0]
        #expect(exactPreserved.startMinute == 420 && exactPreserved.endMinute == 608 && exactPreserved.notes == "Giữ nguyên phút lẻ")
    }

    @Test("Build 14: Vietnamese given-name-first worker sorting (Tên → Tên đệm → Họ → năm sinh) & natural equipment sorting")
    func alphabeticalWorkersAndNaturalEquipmentSorting() throws {
        var db = DatabaseSnapshot()
        // Synthetic names testing: Given name (Tên) primary, Vietnamese diacritics & Đ, middle name tie-break, family name tie-break, birth year tie-break
        let wHoa = Worker(fullName: "Phạm Văn Hoa", birthYear: 1988)
        let wHien = Worker(fullName: "Lê Văn Hiến", birthYear: 1986)
        let wHang = Worker(fullName: "Trần Thị Hằng", birthYear: 1991)
        let wHai = Worker(fullName: "Vũ Thị Hải", birthYear: 1993)
        let wDat = Worker(fullName: "Hoàng Văn Đạt", birthYear: 1989)
        let wDung = Worker(fullName: "Đặng Thị Dung", birthYear: 1992)
        let wCuong = Worker(fullName: "An Văn Cường", birthYear: 1985)
        let wBinh = Worker(fullName: "Trần Thị Bình", birthYear: 1990)
        let wAnOlder = Worker(fullName: "Bùi Thị An", birthYear: 1984)
        let wAnYounger = Worker(fullName: "Bùi Thị An", birthYear: 1995)
        let wAnFamilyTie = Worker(fullName: "Đỗ Thị An", birthYear: 1987)
        let wAnMiddleTie = Worker(fullName: "Dương Văn An", birthYear: 1988)
        let wAnh = Worker(fullName: "Nguyễn Thị Ánh", birthYear: 1991)

        db.workers = [wHoa, wHien, wHang, wHai, wDat, wDung, wCuong, wBinh, wAnYounger, wAnMiddleTie, wAnFamilyTie, wAnOlder, wAnh]

        let sortedWorkers = VietnameseSearch.searchWorkers(query: "", in: db.workers)
        let namesAndYears = sortedWorkers.map { "\($0.fullName) (\($0.birthYear ?? 0))" }
        #expect(namesAndYears == [
            "Bùi Thị An (1984)",      // Tên: An, Đệm: Thị, Họ: Bùi, 1984
            "Bùi Thị An (1995)",      // Tên: An, Đệm: Thị, Họ: Bùi, 1995
            "Đỗ Thị An (1987)",       // Tên: An, Đệm: Thị, Họ: Đỗ
            "Dương Văn An (1988)",    // Tên: An, Đệm: Văn
            "Nguyễn Thị Ánh (1991)",  // Tên: Ánh
            "Trần Thị Bình (1990)",   // Tên: Bình
            "An Văn Cường (1985)",    // Tên: Cường (even though family name is "An"!)
            "Đặng Thị Dung (1992)",   // Tên: Dung (D < Đ)
            "Hoàng Văn Đạt (1989)",   // Tên: Đạt
            "Vũ Thị Hải (1993)",      // Tên: Hải (a < ă in vi_VN)
            "Trần Thị Hằng (1991)",   // Tên: Hằng
            "Lê Văn Hiến (1986)",     // Tên: Hiến
            "Phạm Văn Hoa (1988)"     // Tên: Hoa
        ])

        // Search results also sort by given-name-first (not family-name prefix)
        let searchAn = VietnameseSearch.searchWorkers(query: "an", in: db.workers)
        #expect(searchAn.first?.fullName == "Bùi Thị An")
        let idxGivenAn = try #require(searchAn.firstIndex(where: { $0.fullName == "Dương Văn An" }))
        let idxFamilyAn = try #require(searchAn.firstIndex(where: { $0.fullName == "An Văn Cường" }))
        #expect(idxGivenAn < idxFamilyAn)

        // Natural ascending equipment order regardless of lastUsedAt or preferredEquipmentIds
        let rawCodes = ["IL148", "IL13", "IL04", "IL116", "IL09", "IL75", "IL129", "IL43"]
        let now = makeVNDate(2026, 12, 25, 11, 55)
        db.equipment = rawCodes.enumerated().map { idx, code in
            var eq = Equipment(code: code)
            eq.lastUsedAt = now.addingTimeInterval(Double(idx) * 3600)
            return eq
        }

        let preferredIds = [db.equipment[0].id, db.equipment[3].id] // IL148, IL116 — must NOT jump to front!
        let sortedEq = VietnameseSearch.searchEquipment(query: "", in: db.equipment, preferredEquipmentIds: preferredIds)
        #expect(sortedEq.map(\.code) == ["IL04", "IL09", "IL13", "IL43", "IL75", "IL116", "IL129", "IL148"])

        let avail = AttendanceService.equipmentAvailability(in: db).available
        #expect(avail.map(\.code) == ["IL04", "IL09", "IL13", "IL43", "IL75", "IL116", "IL129", "IL148"])
    }

    @Test("Build 13: Automatic shift classification from actual interval without splitting continuous attendance")
    func automaticShiftClassification() throws {
        let dec25 = WorkDate(year: 2026, month: 12, day: 25)
        let schedules = [
            ShiftScheduleConfig(workDate: dec25, eveningStartMinute: 18 * 60, eveningEndMinute: 22 * 60)
        ]

        #expect(ShiftEngine.classifyShift(startMinute: 7 * 60, endMinute: 11 * 60, on: dec25, schedules: schedules) == .morning)
        #expect(ShiftEngine.classifyShift(startMinute: 13 * 60, endMinute: 17 * 60, on: dec25, schedules: schedules) == .afternoon)
        #expect(ShiftEngine.classifyShift(startMinute: 12 * 60 + 45, endMinute: 17 * 60, on: dec25, schedules: schedules) == .afternoon)
        #expect(ShiftEngine.classifyShift(startMinute: 12 * 60 + 5, endMinute: 16 * 60 + 30, on: dec25, schedules: schedules) == .afternoon)
        #expect(ShiftEngine.classifyShift(startMinute: 18 * 60, endMinute: 21 * 60, on: dec25, schedules: schedules) == .evening)
        // Continuous session spanning morning + afternoon must NOT be split and returns nil (unclassified)
        #expect(ShiftEngine.classifyShift(startMinute: 8 * 60, endMinute: 16 * 60, on: dec25, schedules: schedules) == nil)
    }

    @Test("Build 13: Unified draft commit (Xong), atomic rollback on error, concurrent-sync guard, and quick-text reconciliation")
    func unifiedDraftCommitAndRollback() throws {
        var db = DatabaseSnapshot()
        let dec24 = WorkDate(year: 2026, month: 12, day: 24)
        let dec25 = WorkDate(year: 2026, month: 12, day: 25)
        let nowDec25 = makeVNDate(2026, 12, 25, 11, 55)

        let worker = try AttendanceService.createWorker(in: &db, fullName: "Lê Minh Đức", birthYear: 1986).worker
        let otherWorker = try AttendanceService.createWorker(in: &db, fullName: "Phạm Thị Lan", birthYear: 1991).worker
        let eq04 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL04")
        let eq09 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL09")
        let site = try AttendanceService.findOrCreateSite(in: &db, name: "Trịnh Xá")

        // Worker is actively working TODAY (Dec 25) using IL04 — must NOT block Dec 24 draft commits!
        _ = try AttendanceService.startRealTimeSession(
            in: &db, workerId: worker.id, equipmentId: eq04.id, siteId: site.id,
            shift: .morning, startTime: makeVNDate(2026, 12, 25, 7, 30), now: nowDec25
        )
        // Other worker worked Dec 24 afternoon with IL09 (13:00-17:00) for equipment overlap test
        _ = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: otherWorker.id, workDate: dec24,
            startMinute: 13 * 60, endMinute: 17 * 60,
            shift: .afternoon, updateShift: true,
            equipmentId: eq09.id, siteId: site.id, now: nowDec25
        )

        // Seed Dec 24 morning session with exact minute (07:03-10:58) + afternoon (13:00-17:00)
        let s1 = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: worker.id, workDate: dec24,
            startMinute: 7 * 60 + 3, endMinute: 10 * 60 + 58,
            shift: .morning, updateShift: true,
            equipmentId: eq04.id, siteId: site.id, notes: "Sáng gốc", now: nowDec25
        )[0]
        let s2 = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: worker.id, workDate: dec24,
            startMinute: 13 * 60, endMinute: 17 * 60,
            shift: .afternoon, updateShift: true,
            equipmentId: eq04.id, siteId: site.id, notes: "Chiều gốc", now: nowDec25
        )[0]

        let baseline = [s1.id: s1.revision, s2.id: s2.revision]
        let pendingBeforeFailure = db.pendingMutations.count

        // 1. Validation failure (overlapping sessions in draft) -> ZERO partial persistence!
        var invalidDraft = [s1] // deletes s2 in draft, adds overlapping 10:00-12:00
        invalidDraft.append(AttendanceSession(
            workerId: worker.id, workDate: dec24,
            startMinute: 10 * 60, endMinute: 12 * 60,
            state: .completed, shift: nil, equipmentId: eq04.id, siteId: site.id
        ))
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.applyWorkerDayDraft(
                in: &db, workerId: worker.id, workDate: dec24,
                draftSessions: invalidDraft, baselineRevisions: baseline, now: nowDec25
            )
        }
        // s2 must STILL exist (delete did NOT partially commit!) and pendingMutations unchanged
        #expect(db.sessions.filter { !$0.isDeleted && $0.workerId == worker.id && $0.workDate == dec24 }.count == 2)
        #expect(db.pendingMutations.count == pendingBeforeFailure)

        // 2. Equipment overlap rejection -> ZERO partial persistence until allowEquipmentTimeOverlap = true
        var overlapEqDraft = [s1]
        overlapEqDraft.append(AttendanceSession(
            workerId: worker.id, workDate: dec24,
            startMinute: 13 * 60, endMinute: 16 * 60,
            state: .completed, shift: nil, equipmentId: eq09.id, siteId: site.id
        ))
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.applyWorkerDayDraft(
                in: &db, workerId: worker.id, workDate: dec24,
                draftSessions: overlapEqDraft, baselineRevisions: baseline,
                allowEquipmentTimeOverlap: false, now: nowDec25
            )
        }
        #expect(db.sessions.contains(where: { $0.id == s2.id && !$0.isDeleted }))
        #expect(db.pendingMutations.count == pendingBeforeFailure)

        // 3. Atomic multi-operation commit (keep s1 untouched with 07:03-10:58, delete s2, add evening 18:00-21:00)
        var validDraft = [s1]
        validDraft.append(AttendanceSession(
            workerId: worker.id, workDate: dec24,
            startMinute: 18 * 60, endMinute: 21 * 60,
            state: .completed, shift: .evening, equipmentId: eq04.id, siteId: site.id, notes: "Tối mới"
        ))
        let committed = try AttendanceService.applyWorkerDayDraft(
            in: &db, workerId: worker.id, workDate: dec24,
            draftSessions: validDraft, baselineRevisions: baseline, now: nowDec25
        )
        #expect(committed.count == 2)
        // s1 stayed untouched (same id, exact 07:03-10:58, same revision!)
        let keptS1 = try #require(committed.first(where: { $0.id == s1.id }))
        #expect(keptS1.startMinute == 7 * 60 + 3 && keptS1.endMinute == 10 * 60 + 58 && keptS1.revision == s1.revision)
        // New evening session preserved as .evening
        let newEve = try #require(committed.first(where: { $0.id != s1.id }))
        #expect(newEve.shift == WorkShift.evening)
        #expect(newEve.startMinute == 18 * 60)
        #expect(newEve.endMinute == 21 * 60)
        // s2 soft-deleted; today's active session on Dec 25 still intact!
        #expect(db.sessions.first(where: { $0.id == s2.id })?.isDeleted == true)
        #expect(db.sessions.contains(where: { !$0.isDeleted && $0.workerId == worker.id && $0.workDate == dec25 && $0.state == .active }))

        // 4. Concurrent background-sync revision guard: stale baseline MUST fail without overwriting newer data
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.applyWorkerDayDraft(
                in: &db, workerId: worker.id, workDate: dec24,
                draftSessions: committed, baselineRevisions: baseline, now: nowDec25
            )
        }

        // 5. Order-independent quick-text draft reconciliation preserves IDs, equipment, site, notes
        let reversedQuickText = "18h-21h\n7h03-10h58"
        let reconciled = try AttendanceService.applyQuickTextToDraft(
            text: reversedQuickText,
            existingDraft: committed,
            workerId: worker.id,
            workDate: dec24,
            defaultEquipmentId: nil,
            defaultSiteId: nil,
            schedules: db.shiftSchedules,
            now: nowDec25
        )
        #expect(reconciled.count == 2)
        let morningTarget = 7 * 60 + 3
        let eveningTarget = 18 * 60
        let recMorning = try #require(reconciled.first(where: { $0.startMinute == morningTarget }))
        let recEvening = try #require(reconciled.first(where: { $0.startMinute == eveningTarget }))
        #expect(recMorning.id == s1.id)
        #expect(recMorning.notes == "Sáng gốc")
        #expect(recMorning.shift == WorkShift.morning)
        #expect(recEvening.id == newEve.id)
        #expect(recEvening.notes == "Tối mới")
        #expect(recEvening.shift == WorkShift.evening)
    }

    @Test("Build 14: Insert completed session in gap between completed (07:00-11:00) and active (12:40-Đang làm) sessions")
    func insertCompletedSessionBetweenCompletedAndActive() throws {
        var db = DatabaseSnapshot()
        let dec25 = WorkDate(year: 2026, month: 12, day: 25)
        let nowDec25 = makeVNDate(2026, 12, 25, 13, 30)

        let worker = try AttendanceService.createWorker(in: &db, fullName: "Phạm Quốc Bảo", birthYear: 1989).worker
        let eq04 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL04")
        let site = try AttendanceService.findOrCreateSite(in: &db, name: "Trịnh Xá")

        // Morning completed: 07:00–11:00 (240 min)
        let morning = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: worker.id, workDate: dec25,
            startMinute: 7 * 60, endMinute: 11 * 60,
            shift: .morning, updateShift: true,
            equipmentId: eq04.id, siteId: site.id, now: nowDec25
        )[0]
        // Afternoon active: 12:40–Đang làm
        let activeAfternoon = try AttendanceService.startRealTimeSession(
            in: &db, workerId: worker.id, equipmentId: eq04.id, siteId: site.id,
            shift: .afternoon, startTime: makeVNDate(2026, 12, 25, 12, 40), now: nowDec25
        )

        let baseline = [morning.id: morning.revision, activeAfternoon.id: activeAfternoon.revision]

        // 1. Overlapping gap session (11:05–12:45 crosses 12:40 active start) MUST be rejected!
        let overlappingGap = AttendanceSession(
            workerId: worker.id, workDate: dec25,
            startMinute: 11 * 60 + 5, endMinute: 12 * 60 + 45,
            state: .completed, shift: nil, equipmentId: eq04.id, siteId: site.id
        )
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.applyWorkerDayDraft(
                in: &db, workerId: worker.id, workDate: dec25,
                draftSessions: [morning, overlappingGap, activeAfternoon],
                baselineRevisions: baseline, now: nowDec25
            )
        }

        // 2. Valid gap session (11:05–12:30, 85 min) before active 12:40 MUST SUCCEED!
        let validGap = AttendanceSession(
            workerId: worker.id, workDate: dec25,
            startMinute: 11 * 60 + 5, endMinute: 12 * 60 + 30,
            state: .completed, shift: nil, equipmentId: eq04.id, siteId: site.id
        )
        let saved = try AttendanceService.applyWorkerDayDraft(
            in: &db, workerId: worker.id, workDate: dec25,
            draftSessions: [morning, validGap, activeAfternoon],
            baselineRevisions: baseline, now: nowDec25
        )
        #expect(saved.count == 3)
        let gapStart = 11 * 60 + 5
        let gapEnd = 12 * 60 + 30
        let activeStart = 12 * 60 + 40
        let inserted = try #require(saved.first(where: { $0.startMinute == gapStart }))
        #expect(inserted.endMinute == gapEnd)
        #expect(inserted.state == SessionState.completed)
        let keptActive = try #require(saved.first(where: { $0.id == activeAfternoon.id }))
        #expect(keptActive.state == SessionState.active)
        #expect(keptActive.startMinute == activeStart)

        // Payroll includes both completed sessions (240 + 85 = 325 min) while active session stays active
        let summary = PayrollEngine.dailySummary(workerId: worker.id, date: dec25, sessions: db.sessions, rules: db.payrollRules)
        #expect(summary.totalCompletedMinutes == 325)
        #expect(summary.status == .active)
    }

    @Test("Build 14: Empty and single completed-interval draft handling (no 1..<0 crash)")
    func emptyAndSingleCompletedIntervalDrafts() throws {
        var db = DatabaseSnapshot()
        let dec25 = WorkDate(year: 2026, month: 12, day: 25)
        let nowDec25 = makeVNDate(2026, 12, 25, 13, 30)

        let worker = try AttendanceService.createWorker(in: &db, fullName: "Võ Thanh Tùng", birthYear: 1994).worker
        let eq09 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL09")
        let site = try AttendanceService.findOrCreateSite(in: &db, name: "Trịnh Xá")

        // Case 1: Adding the first active session (0 completed intervals!)
        let firstActive = AttendanceSession(
            workerId: worker.id, workDate: dec25,
            startMinute: 8 * 60, endMinute: nil,
            state: .active, shift: nil, equipmentId: eq09.id, siteId: site.id
        )
        let afterAddActive = try AttendanceService.applyWorkerDayDraft(
            in: &db, workerId: worker.id, workDate: dec25,
            draftSessions: [firstActive], baselineRevisions: [:], now: nowDec25
        )
        #expect(afterAddActive.count == 1 && afterAddActive[0].state == .active)

        // Case 2: Editing a day containing ONLY an active session (0 completed intervals!)
        var editedActive = afterAddActive[0]
        editedActive.startMinute = 8 * 60 + 15
        let afterEditActive = try AttendanceService.applyWorkerDayDraft(
            in: &db, workerId: worker.id, workDate: dec25,
            draftSessions: [editedActive],
            baselineRevisions: [afterAddActive[0].id: afterAddActive[0].revision],
            now: nowDec25
        )
        #expect(afterEditActive.count == 1 && afterEditActive[0].startMinute == 8 * 60 + 15 && afterEditActive[0].state == .active)

        // Case 3: Saving an empty draft after deleting all sessions (0 completed, 0 active!)
        let afterDeleteAll = try AttendanceService.applyWorkerDayDraft(
            in: &db, workerId: worker.id, workDate: dec25,
            draftSessions: [],
            baselineRevisions: [afterEditActive[0].id: afterEditActive[0].revision],
            now: nowDec25
        )
        #expect(afterDeleteAll.isEmpty)
        #expect(AttendanceService.isEquipmentAvailable(eq09.id, in: db))

        // Case 4: Day containing exactly ONE completed session (1 completed interval!)
        let singleCompleted = AttendanceSession(
            workerId: worker.id, workDate: dec25,
            startMinute: 7 * 60 + 30, endMinute: 11 * 60 + 30,
            state: .completed, shift: nil, equipmentId: eq09.id, siteId: site.id
        )
        let afterSingleCompleted = try AttendanceService.applyWorkerDayDraft(
            in: &db, workerId: worker.id, workDate: dec25,
            draftSessions: [singleCompleted], baselineRevisions: [:], now: nowDec25
        )
        #expect(afterSingleCompleted.count == 1 && afterSingleCompleted[0].durationMinutes == 240)
    }

    @Test("Build 14: Local persistence failure rolls back completely without corrupting DB, payroll, or sync queue")
    func localPersistenceFailureRollsBackCleanly() throws {
        struct SimulatedDiskError: LocalizedError {
            var errorDescription: String? { "Ổ đĩa đầy" }
        }

        var db = DatabaseSnapshot()
        let dec24 = WorkDate(year: 2026, month: 12, day: 24)
        let nowDec25 = makeVNDate(2026, 12, 25, 13, 30)

        let worker = try AttendanceService.createWorker(in: &db, fullName: "Ngô Minh Quân", birthYear: 1990).worker
        let eq13 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL13")
        let site = try AttendanceService.findOrCreateSite(in: &db, name: "Trịnh Xá")

        let originalSession = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: worker.id, workDate: dec24,
            startMinute: 7 * 60, endMinute: 11 * 60,
            shift: .morning, updateShift: true,
            equipmentId: eq13.id, siteId: site.id, now: nowDec25
        )[0]

        let originalPendingCount = db.pendingMutations.count
        let originalPayroll = PayrollEngine.dailySummary(workerId: worker.id, date: dec24, sessions: db.sessions, rules: db.payrollRules)
        let baseline = [originalSession.id: originalSession.revision]

        // Draft adds afternoon 13:00–17:00
        let addedAfternoon = AttendanceSession(
            workerId: worker.id, workDate: dec24,
            startMinute: 13 * 60, endMinute: 17 * 60,
            state: .completed, shift: nil, equipmentId: eq13.id, siteId: site.id
        )
        let draft = [originalSession, addedAfternoon]

        // 1. Persistence fails -> MUST throw error AND preserve original DB, payroll, and sync outbox!
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.commitWorkerDayDraft(
                in: &db, workerId: worker.id, workDate: dec24,
                draftSessions: draft, baselineRevisions: baseline, now: nowDec25,
                persistSnapshot: { _ in throw SimulatedDiskError() }
            )
        }
        #expect(db.sessions.filter { !$0.isDeleted && $0.workerId == worker.id && $0.workDate == dec24 }.count == 1)
        #expect(db.pendingMutations.count == originalPendingCount)
        let payrollAfterFailure = PayrollEngine.dailySummary(workerId: worker.id, date: dec24, sessions: db.sessions, rules: db.payrollRules)
        #expect(payrollAfterFailure.totalCompletedMinutes == originalPayroll.totalCompletedMinutes)
        #expect(payrollAfterFailure.dailyWageVND == originalPayroll.dailyWageVND)

        // 2. Retry when persistence succeeds -> commits cleanly to both store and in-memory DB!
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-build14-persist-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = LocalDatabaseStore(directoryURL: tmpDir)

        let committed = try AttendanceService.commitWorkerDayDraft(
            in: &db, workerId: worker.id, workDate: dec24,
            draftSessions: draft, baselineRevisions: baseline, now: nowDec25,
            persistSnapshot: { candidate in try store.save(candidate) }
        )
        #expect(committed.count == 2)
        let reloaded = try store.load()
        #expect(reloaded.sessions.filter { !$0.isDeleted && $0.workerId == worker.id && $0.workDate == dec24 }.count == 2)
        let payrollAfterSuccess = PayrollEngine.dailySummary(workerId: worker.id, date: dec24, sessions: reloaded.sessions, rules: reloaded.payrollRules)
        #expect(payrollAfterSuccess.totalCompletedMinutes == 480)
        #expect(payrollAfterSuccess.dailyWageVND == 240_000)
    }

    @Test("v2.2.0 Build 15: Worker-friendly time rounding (incl. 16:45 -> 17:00), 8h payroll boundary, and immediate equipment reuse")
    func dayFirstRoundingPayrollAndImmediateEquipmentReuse() throws {
        // 1. Universal 15-minute start-time suggestion (4-minute forward tolerance, v2.11.6)
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 7 * 60 + 38) == 7 * 60 + 30)   // 07:38 -> 07:30
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 13 * 60 + 10) == 13 * 60)      // 13:10 -> 13:00
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 13 * 60 + 14) == 13 * 60 + 15) // 13:14 -> 13:15
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 13 * 60 + 22) == 13 * 60 + 15) // 13:22 -> 13:15
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 13 * 60 + 30) == 13 * 60 + 30) // 13:30 -> 13:30
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 13 * 60 + 59) == 14 * 60)      // 13:59 -> 14:00
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 23 * 60 + 28) == 23 * 60 + 30) // 23:28 -> 23:30 (owner scenario!)

        // 2. End-time rounding: round upward to next 15-minute boundary + explicit HH:45 -> (HH+1):00
        #expect(MinuteFormatter.suggestedRoundedEndMinute(fromMinute: 11 * 60 + 26) == 11 * 60 + 30)   // 11:26 -> 11:30
        #expect(MinuteFormatter.suggestedRoundedEndMinute(fromMinute: 16 * 60 + 42) == 16 * 60 + 45)   // 16:42 -> 16:45
        #expect(MinuteFormatter.suggestedRoundedEndMinute(fromMinute: 16 * 60 + 45) == 17 * 60)        // 16:45 -> 17:00 (explicit!)
        #expect(MinuteFormatter.suggestedRoundedEndMinute(fromMinute: 16 * 60 + 53) == 17 * 60)        // 16:53 -> 17:00
        #expect(MinuteFormatter.suggestedRoundedEndMinute(fromMinute: 17 * 60) == 17 * 60)             // 17:00 -> 17:00
        #expect(MinuteFormatter.suggestedRoundedEndMinute(fromMinute: 17 * 60 + 15) == 17 * 60 + 15)   // 17:15 -> 17:15

        // 3. Full 8-hour payroll boundary walkthrough (Section 9) + authorized rounded checkout + arbitrary future rejection
        var db = DatabaseSnapshot()
        let dec25 = WorkDate(year: 2026, month: 12, day: 25)
        let wA = try AttendanceService.createWorker(in: &db, fullName: "Lê Thị Lan", birthYear: 1988).worker
        let wB = try AttendanceService.createWorker(in: &db, fullName: "Trần Văn Minh", birthYear: 1990).worker
        let wC = try AttendanceService.createWorker(in: &db, fullName: "Phạm Thị Nga", birthYear: 1992).worker
        let eq43 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL43")
        // Canonical uppercase deduplication: il43 resolves to exact same equipment ID
        let eq43Dup = try AttendanceService.findOrCreateEquipment(in: &db, code: "il43")
        #expect(eq43Dup.id == eq43.id)
        let site = try AttendanceService.findOrCreateSite(in: &db, name: "Trịnh Xá")

        // Morning: actual check-in 07:38 -> suggested start 07:30
        let now0738 = makeVNDate(2026, 12, 25, 7, 38)
        let start1 = AttendanceService.suggestedRoundedStartMinute(forWorker: wA.id, on: dec25, in: db, now: now0738)
        #expect(start1 == 7 * 60 + 30)
        let s1 = try AttendanceService.startRealTimeSession(
            in: &db, workerId: wA.id, equipmentId: eq43.id, siteId: site.id,
            startTime: makeVNDate(2026, 12, 25, 7, 30), now: now0738
        )

        // Worker A physically returns IL43 at 11:25 -> receives rounded payable attendance through 11:30!
        let now1125 = makeVNDate(2026, 12, 25, 11, 25)
        let end1Suggested = MinuteFormatter.suggestedRoundedEndMinute(from: now1125)
        #expect(end1Suggested == 11 * 60 + 30)
        let s1Ended = try AttendanceService.endRealTimeSession(
            in: &db, sessionId: s1.id, endTime: makeVNDate(2026, 12, 25, 11, 30), now: now1125
        )[0]
        #expect(s1Ended.state == .completed && s1Ended.endMinute == 11 * 60 + 30)
        // Equipment is IMMEDIATELY available (returnedAt == 11:25)
        #expect(AttendanceService.isEquipmentAvailable(eq43.id, in: db))
        let returnedAssign = try #require(db.equipmentAssignments.first(where: { $0.sessionId == s1.id }))
        #expect(returnedAssign.returnedAt == now1125)

        // Section 7: Worker B immediately receives IL43 at 11:25 (even though Worker A's payable end is 11:30) -> PERMITTED!
        let sB = try AttendanceService.startRealTimeSession(
            in: &db, workerId: wB.id, equipmentId: eq43.id, siteId: site.id,
            startTime: now1125, now: now1125
        )
        #expect(sB.state == .active && sB.equipmentId == eq43.id)

        // While Worker B physically holds IL43, Worker C MUST still be blocked with equipmentOccupied ("Máy đang bận")!
        do {
            _ = try AttendanceService.startRealTimeSession(
                in: &db, workerId: wC.id, equipmentId: eq43.id, siteId: site.id,
                startTime: makeVNDate(2026, 12, 25, 11, 30), now: makeVNDate(2026, 12, 25, 11, 30)
            )
            Issue.record("Expected equipmentOccupied while Worker B actively holds IL43")
        } catch let err as DomainError {
            if case .equipmentOccupied(let code, _) = err {
                #expect(code == "IL43")
            } else {
                Issue.record("Unexpected DomainError: \(err)")
            }
        }

        // Overlap-safe rounded start: if Worker A returned at 11:28 (rounded 11:15 overlaps 07:30-11:30), suggest 11:30 (never double-count!)
        let nonOverlapSuggestion = AttendanceService.suggestedRoundedStartMinute(
            forWorker: wA.id, on: dec25, in: db, now: makeVNDate(2026, 12, 25, 11, 28)
        )
        #expect(nonOverlapSuggestion >= 11 * 60 + 28)

        // Worker B checks out at 12:30 returning IL43
        _ = try AttendanceService.endRealTimeSession(
            in: &db, sessionId: sB.id, endTime: makeVNDate(2026, 12, 25, 12, 30), now: makeVNDate(2026, 12, 25, 12, 30)
        )

        // Worker A returns at 13:10 -> suggested start 13:00 (and at 13:14 -> 13:15 under v2.11.6 universal rule!)
        let now1310 = makeVNDate(2026, 12, 25, 13, 10)
        let start2 = AttendanceService.suggestedRoundedStartMinute(forWorker: wA.id, on: dec25, in: db, now: now1310)
        #expect(start2 == 13 * 60)
        let startAt1314 = AttendanceService.suggestedRoundedStartMinute(forWorker: wA.id, on: dec25, in: db, now: makeVNDate(2026, 12, 25, 13, 14))
        #expect(startAt1314 == 13 * 60 + 15)
        let s2 = try AttendanceService.startRealTimeSession(
            in: &db, workerId: wA.id, equipmentId: eq43.id, siteId: site.id,
            startTime: makeVNDate(2026, 12, 25, 13, 0), now: now1310
        )

        // At 16:45, arbitrary future 17:05 MUST still be rejected!
        let now1645 = makeVNDate(2026, 12, 25, 16, 45)
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.endRealTimeSession(
                in: &db, sessionId: s2.id, endTime: makeVNDate(2026, 12, 25, 17, 5), now: now1645
            )
        }
        // At 16:45, approved rounded checkout 17:00 MUST SUCCEED and release IL43 immediately!
        let s2Ended = try AttendanceService.endRealTimeSession(
            in: &db, sessionId: s2.id, endTime: makeVNDate(2026, 12, 25, 17, 0), now: now1645
        )[0]
        #expect(s2Ended.state == .completed && s2Ended.endMinute == 17 * 60)
        #expect(AttendanceService.isEquipmentAvailable(eq43.id, in: db))

        // Daily payroll for Worker A: 07:30-11:30 (240m) + 13:00-17:00 (240m) = 480m (8h) -> 240,000 VND!
        let daily = PayrollEngine.dailySummary(workerId: wA.id, date: dec25, sessions: db.sessions, rules: db.payrollRules)
        #expect(daily.totalCompletedMinutes == 480)
        #expect(daily.hourlyRateVND == 30_000)
        #expect(daily.dailyWageVND == 240_000)
    }

    @Test("v2.2.2 Build 17: Stale quick-text save is rejected without overwriting concurrent or newly synced sessions")
    func staleQuickTextSaveProtection() throws {
        var db = DatabaseSnapshot()
        let dec24 = WorkDate(year: 2026, month: 12, day: 24)
        let now = makeVNDate(2026, 12, 25, 10, 0)
        let worker = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Thị An", birthYear: 1991, now: now).worker
        let eq14 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL14", now: now)
        let site = try AttendanceService.findOrCreateSite(in: &db, name: "Trịnh Xá", now: now)

        let s1 = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: worker.id, workDate: dec24,
            startMinute: 7 * 60 + 30, endMinute: 11 * 60 + 30,
            equipmentId: eq14.id, siteId: site.id, now: now
        )[0]

        // Capture baseline revision map when Nhập nhanh opens
        let baseline: [UUID: Int] = [s1.id: s1.revision]

        // 1. Unchanged baseline -> normal save succeeds!
        let saved = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: worker.id, workDate: dec24,
            text: "7h30-11h45",
            equipmentId: eq14.id, siteId: site.id,
            expectedBaselineRevisions: baseline, now: now
        )
        #expect(saved.count == 1 && saved[0].id == s1.id && saved[0].endMinute == 11 * 60 + 45)
        let newBaseline: [UUID: Int] = [saved[0].id: saved[0].revision]

        // 2. Simulate newly synchronized afternoon session arriving while Nhập nhanh is open
        let s2Synced = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: worker.id, workDate: dec24,
            startMinute: 13 * 60, endMinute: 17 * 60,
            equipmentId: eq14.id, siteId: site.id, now: now
        )[0]
        let pendingCountBeforeStaleAttempt = db.pendingMutations.count

        // Stale save carrying old baseline MUST throw and MUST NOT delete s2Synced or mutate s1
        do {
            _ = try AttendanceService.saveDaySessionsFromText(
                in: &db, workerId: worker.id, workDate: dec24,
                text: "7h30-11h30",
                equipmentId: eq14.id, siteId: site.id,
                expectedBaselineRevisions: newBaseline, now: now
            )
            Issue.record("Expected stale quick-text save to throw DomainError.invalidInput")
        } catch let err as DomainError {
            if case .invalidInput(let msg) = err {
                #expect(msg.contains("đã thay đổi"))
            } else {
                Issue.record("Unexpected DomainError: \(err)")
            }
        }

        let liveDaySessions = db.sessions.filter { !$0.isDeleted && $0.workerId == worker.id && $0.workDate == dec24 }
        let keptSynced = liveDaySessions.first(where: { $0.id == s2Synced.id })
        let keptFirst = liveDaySessions.first(where: { $0.id == s1.id })
        #expect(liveDaySessions.count == 2)
        #expect(keptSynced?.startMinute == 13 * 60)
        #expect(keptSynced?.endMinute == 17 * 60)
        #expect(keptFirst?.endMinute == 11 * 60 + 45)
        #expect(db.pendingMutations.count == pendingCountBeforeStaleAttempt)
    }

    @Test("v2.2.2 Build 17: Canonical equipment uniqueness, leading zeros, and soft-delete restoration reuse UUID")
    func equipmentCanonicalUniquenessAndRestoration() throws {
        var db = DatabaseSnapshot()
        let now = makeVNDate(2026, 12, 25, 10, 0)

        let eq43 = try AttendanceService.findOrCreateEquipment(in: &db, code: "  il43  ", now: now)
        #expect(eq43.code == "IL43" && eq43.normalizedCode == "IL43")
        let eq43Upper = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL43", now: now)
        let eq43Mixed = try AttendanceService.findOrCreateEquipment(in: &db, code: "Il43\n", now: now)
        #expect(eq43Upper.id == eq43.id && eq43Mixed.id == eq43.id)

        // Leading zero preservation: IL04 != IL4, IL04 keeps exact "IL04"
        let eq04 = try AttendanceService.findOrCreateEquipment(in: &db, code: " il04 ", now: now)
        #expect(eq04.code == "IL04" && eq04.normalizedCode == "IL04")
        #expect(db.equipment.count == 2)

        // Soft-delete IL43 then recreate with lowercase + spaces -> MUST restore original UUID!
        _ = try AttendanceService.softDeleteEquipment(in: &db, equipmentId: eq43.id, now: now)
        #expect(db.equipment.first(where: { $0.id == eq43.id })?.isDeleted == true)

        let restoredViaFindOrCreate = try AttendanceService.findOrCreateEquipment(in: &db, code: " il43 ", now: now)
        #expect(restoredViaFindOrCreate.id == eq43.id)
        #expect(restoredViaFindOrCreate.isDeleted == false)
        #expect(restoredViaFindOrCreate.code == "IL43")
        #expect(db.equipment.count == 2)
    }

    @Test("v2.3.0 Build 18: Năm sinh / CCCD parsing, leading zeros, masking, duplicate prevention, search & backward-compat encoding")
    func workerIdentifierCCCDAndBirthYear() throws {
        // 1. Single-field parsing
        #expect(try Worker.parseIdentifier("").get() == .empty)
        #expect(try Worker.parseIdentifier("1988").get() == .birthYear(1988))
        #expect(try Worker.parseIdentifier("001088012345").get() == .cccd("001088012345"))
        if case .success = Worker.parseIdentifier("12345") {
            Issue.record("Expected 5-digit input to fail")
        }
        if case .success = Worker.parseIdentifier("00108801234A") {
            Issue.record("Expected non-numeric input to fail")
        }

        var db = DatabaseSnapshot()
        let now = makeVNDate(2026, 12, 25, 10, 0)
        let wCccd = try AttendanceService.createWorker(
            in: &db,
            fullName: "Lê Văn An",
            birthYear: nil,
            cccd: "001088012345",
            now: now
        ).worker
        #expect(wCccd.cccd == "001088012345") // preserves leading zeros
        #expect(wCccd.maskedCCCD == "••••••••2345")
        #expect(wCccd.displayNameWithBirthYear == "Lê Văn An")
        #expect(wCccd.payrollDisplayName == "Lê Văn An · CCCD ••••••••2345")

        // Search by full CCCD and last 4 digits works
        #expect(VietnameseSearch.searchWorkers(query: "001088012345", in: db.workers).map(\.id) == [wCccd.id])
        #expect(VietnameseSearch.searchWorkers(query: "2345", in: db.workers).map(\.id) == [wCccd.id])

        // Duplicate CCCD MUST be rejected
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn Khác", birthYear: nil, cccd: "001088012345", now: now)
        }

        // Adding CCCD to an existing birth-year worker preserves its UUID & birthYear
        let wYear = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị Bình", birthYear: 1990, now: now).worker
        let updated = try AttendanceService.updateWorker(
            in: &db,
            workerId: wYear.id,
            fullName: wYear.fullName,
            birthYear: wYear.birthYear,
            cccd: "002090098765",
            updateCCCD: true,
            notes: "",
            isActive: true,
            now: now
        )
        #expect(updated.id == wYear.id)
        #expect(updated.birthYear == 1990)
        #expect(updated.cccd == "002090098765")
        #expect(updated.displayNameWithBirthYear == "Trần Thị Bình · 1990")
        #expect(updated.payrollDisplayName == "Trần Thị Bình · 1990 · CCCD ••••••••8765")

        // Explicit JSON encoding includes `"cccd":null` when cleared so server distinguishes Build 18+ from Build <=17
        let cleared = try AttendanceService.updateWorker(
            in: &db,
            workerId: wYear.id,
            fullName: wYear.fullName,
            birthYear: 1990,
            cccd: nil,
            updateCCCD: true,
            notes: "",
            isActive: true,
            now: now
        )
        let encodedJSON = String(data: try SelfHostedJSONCodec.makeEncoder().encode(cleared), encoding: .utf8) ?? ""
        #expect(encodedJSON.contains("\"cccd\":null"))
    }

    private func makeVNDate(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int, _ sec: Int = 0) -> Date {
        var c = DateComponents()
        c.year = y; c.month = m; c.day = d; c.hour = h; c.minute = min; c.second = sec
        return Calendar.vietnam.date(from: c)!
    }
}
