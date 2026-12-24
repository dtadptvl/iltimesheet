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
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d4, startMinute: 450, endMinute: 690, shift: .morning, updateShift: true, equipmentId: eq.id)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d4, startMinute: 780, endMinute: 1020, shift: .afternoon, updateShift: true, equipmentId: eq.id)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d4, startMinute: 1080, endMinute: 1320, shift: .evening, updateShift: true, equipmentId: eq.id)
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

    private func makeVNDate(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int, _ sec: Int = 0) -> Date {
        var c = DateComponents()
        c.year = y; c.month = m; c.day = d; c.hour = h; c.minute = min; c.second = sec
        return Calendar.vietnam.date(from: c)!
    }
}
