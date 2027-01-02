import Foundation
import Testing
@testable import ILTimesheetCore

@Suite("v2.12.0 Build 57: Fixed Three-Shift Attendance, Shift Bounds, Monday Payroll & 8-Day Transitional Cycle")
struct FixedShiftAndMondayPayrollTests {
    private func makeVNDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        WorkDate(year: year, month: month, day: day)
            .toStartOfDayDate()
            .addingTimeInterval(TimeInterval((hour * 60 + minute) * 60))
    }

    @Test("Case A & C: Fixed three-shift configuration validation, non-retroactivity & bounds enforcement")
    func fixedShiftConfigValidationAndNonRetroactivity() throws {
        var db = DatabaseSnapshot()
        let dec30 = WorkDate(year: 2026, month: 12, day: 30)
        let nowDec30 = makeVNDate(2026, 12, 30, 8, 0)

        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: nowDec30)
        let worker = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1985, siteId: site.id, now: nowDec30).worker
        let eq = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL01", siteId: site.id, now: nowDec30)

        // Default Site shift config: 07:00–11:00, 13:00–17:00, 18:00–22:00
        let defaultCfg = AttendanceService.siteShiftConfig(in: db, siteId: site.id)
        #expect(defaultCfg == SiteShiftConfig.default)
        #expect(defaultCfg.morning == ShiftTimeRange(startMinute: 420, endMinute: 660))
        #expect(defaultCfg.afternoon == ShiftTimeRange(startMinute: 780, endMinute: 1020))
        #expect(defaultCfg.evening == ShiftTimeRange(startMinute: 1080, endMinute: 1320))

        // Check in for Morning shift (07:00–11:00 at 08:00 -> active with scheduledEndMinute = 11:00 & snapshotted bounds 420..660)
        let morningRes = AttendanceService.bulkRecordAttendance(
            in: &db,
            workerIds: [worker.id],
            workDate: dec30,
            equipmentByWorker: [worker.id: eq.id],
            siteId: site.id,
            shift: .morning,
            startMinute: 420,
            endMinute: 660,
            now: nowDec30
        )
        #expect(morningRes.failures.isEmpty)
        let createdSession = try #require(db.sessions.first { !$0.isDeleted && $0.workerId == worker.id })
        #expect(createdSession.state == .active)
        #expect(createdSession.shift == .morning)
        #expect(createdSession.scheduledEndMinute == 660)
        #expect(createdSession.shiftWindowStartMinute == 420)
        #expect(createdSession.shiftWindowEndMinute == 660)

        // Reject overlapping shift config (Morning 07:00–13:30 overlaps Afternoon 13:00–17:00)
        let overlappingCfg = SiteShiftConfig(
            morning: ShiftTimeRange(startMinute: 420, endMinute: 810),
            afternoon: ShiftTimeRange(startMinute: 780, endMinute: 1020),
            evening: ShiftTimeRange(startMinute: 1080, endMinute: 1320)
        )
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.updateSiteShiftConfig(in: &db, siteId: site.id, config: overlappingCfg, now: nowDec30)
        }

        // Reject non-5-minute increment
        let badIncrementCfg = SiteShiftConfig(
            morning: ShiftTimeRange(startMinute: 423, endMinute: 660),
            afternoon: ShiftTimeRange(startMinute: 780, endMinute: 1020),
            evening: ShiftTimeRange(startMinute: 1080, endMinute: 1320)
        )
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.updateSiteShiftConfig(in: &db, siteId: site.id, config: badIncrementCfg, now: nowDec30)
        }

        // Valid config update (Morning 07:30–11:30) succeeds and NEVER retroactively alters existing session or scheduledEndMinute!
        let newCfg = SiteShiftConfig(
            morning: ShiftTimeRange(startMinute: 450, endMinute: 690),
            afternoon: ShiftTimeRange(startMinute: 780, endMinute: 1020),
            evening: ShiftTimeRange(startMinute: 1080, endMinute: 1320)
        )
        _ = try AttendanceService.updateSiteShiftConfig(in: &db, siteId: site.id, config: newCfg, now: nowDec30)
        #expect(AttendanceService.siteShiftConfig(in: db, siteId: site.id) == newCfg)

        let existingAfterCfgChange = try #require(db.sessions.first { $0.id == createdSession.id })
        #expect(existingAfterCfgChange.startMinute == 420)
        #expect(existingAfterCfgChange.scheduledEndMinute == 660)
        #expect(existingAfterCfgChange.shiftWindowStartMinute == 420)
        #expect(existingAfterCfgChange.shiftWindowEndMinute == 660)

        // New worker checking into Morning shift after config update must obey 07:30–11:30 (07:00 rejected, 07:30–11:30 accepted)
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị Bình", birthYear: 1990, siteId: site.id, now: nowDec30).worker
        let eq2 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL02", siteId: site.id, now: nowDec30)
        let outOfBoundsRes = AttendanceService.bulkRecordAttendance(
            in: &db,
            workerIds: [w2.id],
            workDate: dec30,
            equipmentByWorker: [w2.id: eq2.id],
            siteId: site.id,
            shift: .morning,
            startMinute: 420,
            endMinute: 660,
            now: nowDec30
        )
        #expect(!outOfBoundsRes.failures.isEmpty)

        let validNewRes = AttendanceService.bulkRecordAttendance(
            in: &db,
            workerIds: [w2.id],
            workDate: dec30,
            equipmentByWorker: [w2.id: eq2.id],
            siteId: site.id,
            shift: .morning,
            startMinute: 450,
            endMinute: 690,
            now: nowDec30
        )
        #expect(validNewRes.failures.isEmpty)
    }

    @Test("Section 11: All 7 daily wage examples across fixed shifts, late arrivals & early departures")
    func allSevenDailyWageExamples() throws {
        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá")
        let eq = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL05", siteId: site.id)
        let w = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn Cường", birthYear: 1988, siteId: site.id).worker

        let examples: [(day: Int, sessions: [(WorkShift, Int, Int)], expectedMins: Int, expectedVND: Int)] = [
            // 1. Morning 4h (07:00–11:00) -> 100,000 VND
            (1, [(.morning, 420, 660)], 240, 100_000),
            // 2. Morning 4h + Afternoon 4h = 8h -> 240,000 VND
            (2, [(.morning, 420, 660), (.afternoon, 780, 1020)], 480, 240_000),
            // 3. Morning 07:30–11:00 (3h30) + Afternoon 4h = 7h30 (450m) -> 188,000 VND
            (3, [(.morning, 450, 660), (.afternoon, 780, 1020)], 450, 188_000),
            // 4. Morning 4h + Afternoon 13:00–16:30 (3h30) + Evening 18:00–19:30 (1h30) = 9h (540m) -> 270,000 VND
            (4, [(.morning, 420, 660), (.afternoon, 780, 990), (.evening, 1080, 1170)], 540, 270_000),
            // 5. Three full 4h shifts = 12h (720m) -> 360,000 VND
            (5, [(.morning, 420, 660), (.afternoon, 780, 1020), (.evening, 1080, 1320)], 720, 360_000),
            // 6. Morning 07:05–11:00 (3h55) + Afternoon 13:00–17:00 (4h) = 7h55 (475m < 8h) -> 198,000 VND
            (6, [(.morning, 425, 660), (.afternoon, 780, 1020)], 475, 198_000),
            // 7. Morning 07:00–11:00 (4h) + Afternoon 13:00–17:00 (4h) + Evening 18:00–18:05 (5m) = 8h05 (485m) -> 243,000 VND
            (7, [(.morning, 420, 660), (.afternoon, 780, 1020), (.evening, 1080, 1085)], 485, 243_000)
        ]

        let nowPast = makeVNDate(2026, 12, 20, 23, 0)
        for ex in examples {
            let date = WorkDate(year: 2026, month: 12, day: ex.day)
            for (sh, st, en) in ex.sessions {
                _ = try AttendanceService.upsertStructuredSession(
                    in: &db, workerId: w.id, workDate: date,
                    startMinute: st, endMinute: en,
                    shift: sh, updateShift: true,
                    equipmentId: eq.id, siteId: site.id, now: nowPast
                )
            }
            let summary = PayrollEngine.dailySummary(workerId: w.id, date: date, sessions: db.sessions, rules: db.payrollRules)
            #expect(summary.totalCompletedMinutes == ex.expectedMins, "Example \(ex.day) minutes mismatch")
            #expect(summary.dailyWageVND == ex.expectedVND, "Example \(ex.day) wage mismatch")
        }
    }

    @Test("Case E: One-time 8-day transitional cycle (Dec 27–Jan 3) payroll, payments & 8-column XLSX Cash Payment Sheet")
    func eightDayTransitionalCycleAndCashPaymentSheet() throws {
        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá")
        let eq = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL10", siteId: site.id)
        let w = try AttendanceService.createWorker(in: &db, fullName: "Phạm Thị Hoa", birthYear: 1991, siteId: site.id).worker

        let dec27 = WorkDate(year: 2026, month: 12, day: 27)
        let jan03 = WorkDate(year: 2027, month: 1, day: 3)
        let jan04 = WorkDate(year: 2027, month: 1, day: 4)
        let nowJan05 = makeVNDate(2027, 1, 5, 10, 0)

        // Work 4h on Sun Dec 27 (100k), 8h on Sun Jan 3 (240k), and 4h on Mon Jan 4 (100k)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: dec27, startMinute: 420, endMinute: 660, shift: .morning, updateShift: true, equipmentId: eq.id, siteId: site.id, now: nowJan05)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: jan03, startMinute: 420, endMinute: 660, shift: .morning, updateShift: true, equipmentId: eq.id, siteId: site.id, now: nowJan05)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: jan03, startMinute: 780, endMinute: 1020, shift: .afternoon, updateShift: true, equipmentId: eq.id, siteId: site.id, now: nowJan05)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: jan04, startMinute: 420, endMinute: 660, shift: .morning, updateShift: true, equipmentId: eq.id, siteId: site.id, now: nowJan05)

        // 1. Transitional 8-day cycle (Dec 27..Jan 3) includes Dec 27 + Jan 3 = 340,000 VND (NOT Jan 4!)
        let transPayroll = PayrollEngine.weeklyPayroll(worker: w, weekStart: dec27, sessions: db.sessions, payments: db.payments, rules: db.payrollRules)
        #expect(transPayroll.dailySummaries.count == 8)
        #expect(transPayroll.weekEnd == jan03)
        #expect(transPayroll.weekStart.suggestedPayday == jan04)
        #expect(transPayroll.totalWageVND == 340_000)

        // 2. First regular Mon–Sun cycle (Jan 4..Jan 10) includes ONLY Jan 4 = 100,000 VND (Jan 3 NOT double-counted!)
        let regPayroll = PayrollEngine.weeklyPayroll(worker: w, weekStart: jan04, sessions: db.sessions, payments: db.payments, rules: db.payrollRules)
        #expect(regPayroll.dailySummaries.count == 7)
        #expect(regPayroll.totalWageVND == 100_000)

        // 3. Recording full payment for the 8-day transitional cycle allocates Dec 27 (100k) + Jan 3 (240k) cleanly
        let payment = try AttendanceService.recordPayment(
            in: &db,
            workerId: w.id,
            weekStart: dec27,
            amountVND: 340_000,
            siteId: site.id,
            now: nowJan05
        )
        #expect(payment.effectiveCycleEnd == jan03)
        let allocs = try #require(payment.allocations)
        #expect(allocs.count == 2)
        #expect(allocs[0].workDate == dec27 && allocs[0].amountVND == 100_000)
        #expect(allocs[1].workDate == jan03 && allocs[1].amountVND == 240_000)

        // 4. Cash Payment Sheet builds 8 daily columns and exports valid XLSX archive
        let sheet = CashPaymentSheetBuilder.build(
            payrolls: [transPayroll],
            siteName: site.name,
            cycleStart: dec27
        )
        #expect(sheet.days.count == 8)
        #expect(sheet.cycleEnd == jan03)
        #expect(sheet.payday == jan04)
        #expect(sheet.rows.count == 1)
        #expect(sheet.rows[0].dailyCompletedMinutes.count == 8)
        #expect(sheet.rows[0].dailyCompletedMinutes[0] == 240)
        #expect(sheet.rows[0].dailyCompletedMinutes[7] == 480)
        #expect(sheet.totalWageVND == 340_000)
        let xlsxData = CashPaymentSheetXLSXExporter.export(sheet: sheet)
        #expect(xlsxData.count > 1000)
    }

    @Test("Case B & D: Draft equipment release (128 -> 138 -> 128) & clamped suggested checkout inside shift")
    func draftEquipmentRegressionAndClampedCheckout() throws {
        var db = DatabaseSnapshot()
        let today = WorkDate(year: 2027, month: 1, day: 2)
        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá")
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn A", birthYear: 1984, siteId: site.id).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Trần Văn B", birthYear: 1986, siteId: site.id).worker
        let eq128 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL128", siteId: site.id)
        let eq138 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL138", siteId: site.id)

        // Worker 1 initially picks IL128, then switches to IL138 -> IL128 MUST be immediately free for Worker 2!
        var eqByWorker: [UUID: UUID] = [w1.id: eq128.id]
        let mapBeforeSwitch = EquipmentSuggestionEngine.buildEffectiveDraftEquipmentMap(
            excludingWorkerId: w2.id,
            targetRequiresLiveCustody: true,
            workDate: today,
            sharedStartMinute: 420,
            useCurrentTimeForStart: false,
            sharedEndMinute: 660,
            equipmentByWorker: eqByWorker,
            customStartOverrides: [:],
            customEndOverrides: [:],
            workerNameById: { _ in w1.fullName }
        )
        #expect(mapBeforeSwitch.reservations[eq128.id]?.workerId == w1.id)

        eqByWorker[w1.id] = eq138.id
        let mapAfterSwitch = EquipmentSuggestionEngine.buildEffectiveDraftEquipmentMap(
            excludingWorkerId: w2.id,
            targetRequiresLiveCustody: true,
            workDate: today,
            sharedStartMinute: 420,
            useCurrentTimeForStart: false,
            sharedEndMinute: 660,
            equipmentByWorker: eqByWorker,
            customStartOverrides: [:],
            customEndOverrides: [:],
            workerNameById: { _ in w1.fullName }
        )
        #expect(mapAfterSwitch.reservations[eq128.id] == nil)
        #expect(mapAfterSwitch.reservations[eq138.id]?.workerId == w1.id)

        // Clamped suggested checkout inside Morning shift (07:00–11:00):
        // At 09:28 -> 09:30 (within shift); at 12:00 -> clamped to 11:00 (shift end)
        let sug0928 = ShiftEngine.clampedSuggestedCheckoutMinute(nowMinute: 9 * 60 + 28, startMinute: 7 * 60, shiftEndMinute: 11 * 60)
        #expect(sug0928 == 9 * 60 + 30)
        let sug1200 = ShiftEngine.clampedSuggestedCheckoutMinute(nowMinute: 12 * 60, startMinute: 7 * 60, shiftEndMinute: 11 * 60)
        #expect(sug1200 == 11 * 60)
    }
}
