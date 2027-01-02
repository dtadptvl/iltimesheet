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
        let morningNow = today.toStartOfDayDate().addingTimeInterval(TimeInterval(8 * 60 * 60))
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
            workerNameById: { _ in w1.fullName },
            now: morningNow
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
            workerNameById: { _ in w1.fullName },
            now: morningNow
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

    @Test("v2.12.1 Case A & E: Universal fixed-shift enforcement, Quick Text enclosing shift & legacy Dec 27 7-day payment fallback")
    func v2121UniversalFixedShiftAndLegacyPaymentCompat() throws {
        var db = DatabaseSnapshot()
        let today = WorkDate(year: 2027, month: 1, day: 2)
        let t0830 = today.toStartOfDayDate().addingTimeInterval(TimeInterval((8 * 60 + 30) * 60))
        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá")
        let w = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn Minh", birthYear: 1990, siteId: site.id).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL01", siteId: site.id)
        let eq2 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL02", siteId: site.id)

        // 1. New ordinary session with enforceFixedShiftForNewSessions=true MUST specify a fixed shift
        #expect(throws: Error.self) {
            _ = try AttendanceService.upsertStructuredSession(
                in: &db,
                sessionId: nil,
                workerId: w.id,
                workDate: today,
                startMinute: 420,
                endMinute: 660,
                shift: nil,
                updateShift: true,
                equipmentId: eq1.id,
                siteId: site.id,
                enforceFixedShiftForNewSessions: true,
                now: t0830
            )
        }

        // 2. Fixed-shift active session cannot be created open-ended (endMinute == nil)
        #expect(throws: Error.self) {
            _ = try AttendanceService.upsertStructuredSession(
                in: &db,
                sessionId: nil,
                workerId: w.id,
                workDate: today,
                startMinute: 420,
                endMinute: nil,
                shift: .morning,
                updateShift: true,
                equipmentId: eq1.id,
                siteId: site.id,
                enforceFixedShiftForNewSessions: true,
                now: t0830
            )
        }

        // 3. Valid fixed-shift Morning check-in (07:00-11:00 at 08:30) creates active + scheduledEnd=660 + snapshotted bounds
        let created = try AttendanceService.upsertStructuredSession(
            in: &db,
            sessionId: nil,
            workerId: w.id,
            workDate: today,
            startMinute: 420,
            endMinute: 660,
            shift: .morning,
            updateShift: true,
            equipmentId: eq1.id,
            siteId: site.id,
            enforceFixedShiftForNewSessions: true,
            now: t0830
        )
        let session = try #require(created.first)
        #expect(session.state == .active)
        #expect(session.shift == .morning)
        #expect(session.shiftWindowStartMinute == 420)
        #expect(session.shiftWindowEndMinute == 660)
        #expect(session.scheduledEndMinute == 660)

        // 4. Cancelling scheduled checkout on fixed-shift session MUST be rejected
        #expect(throws: Error.self) {
            _ = try AttendanceService.cancelScheduledCheckout(in: &db, sessionId: session.id, now: t0830)
        }

        // 5. Stripping shift or clearing scheduledEndMinute via structured edit MUST be rejected
        #expect(throws: Error.self) {
            _ = try AttendanceService.upsertStructuredSession(
                in: &db,
                sessionId: session.id,
                workerId: w.id,
                workDate: today,
                startMinute: 420,
                endMinute: 660,
                shift: nil,
                updateShift: true,
                equipmentId: eq1.id,
                siteId: site.id,
                now: t0830
            )
        }
        #expect(throws: Error.self) {
            _ = try AttendanceService.upsertStructuredSession(
                in: &db,
                sessionId: session.id,
                workerId: w.id,
                workDate: today,
                startMinute: 420,
                endMinute: nil,
                shift: .morning,
                updateShift: false,
                equipmentId: eq1.id,
                siteId: site.id,
                now: t0830
            )
        }

        // 6. Quick Text editing on existing fixed-shift session cannot strip scheduledEndMinute (`7h-`) or exceed bounds (`7h-11h30`)
        #expect(throws: Error.self) {
            _ = try AttendanceService.saveDaySessionsFromText(
                in: &db,
                workerId: w.id,
                workDate: today,
                text: "7h-",
                equipmentId: eq1.id,
                siteId: site.id,
                enforceFixedShiftForNewSessions: true,
                now: t0830
            )
        }
        #expect(throws: Error.self) {
            _ = try AttendanceService.saveDaySessionsFromText(
                in: &db,
                workerId: w.id,
                workDate: today,
                text: "7h-11h30",
                equipmentId: eq1.id,
                siteId: site.id,
                enforceFixedShiftForNewSessions: true,
                now: t0830
            )
        }

        // 7. Quick Text new entry on another worker requires enclosing fixed shift (rejects 10h-14h, accepts 13h-16h -> afternoon)
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị Lan", birthYear: 1991, siteId: site.id).worker
        let yesterday = WorkDate(year: 2027, month: 1, day: 1)
        #expect(throws: Error.self) {
            _ = try AttendanceService.saveDaySessionsFromText(
                in: &db,
                workerId: w2.id,
                workDate: yesterday,
                text: "10h-14h",
                equipmentId: eq2.id,
                siteId: site.id,
                enforceFixedShiftForNewSessions: true,
                now: t0830
            )
        }
        let quickCreated = try AttendanceService.saveDaySessionsFromText(
            in: &db,
            workerId: w2.id,
            workDate: yesterday,
            text: "13h-16h",
            equipmentId: eq2.id,
            siteId: site.id,
            enforceFixedShiftForNewSessions: true,
            now: t0830
        )
        #expect(quickCreated.count == 1)
        #expect(quickCreated[0].shift == .afternoon)
        #expect(quickCreated[0].shiftWindowStartMinute == 780)
        #expect(quickCreated[0].shiftWindowEndMinute == 1020)

        // 8. Legacy classified session without restrictive bounds (e.g. Jan 2 morning 07:00-11:30) remains editable without clamping
        let legacyMorning = AttendanceSession(
            workerId: w2.id,
            workDate: today,
            startMinute: 420,
            endMinute: 690,
            state: .completed,
            shift: .morning,
            shiftDate: today,
            shiftWindowStartMinute: nil,
            shiftWindowEndMinute: nil,
            equipmentId: eq2.id,
            siteId: site.id
        )
        db.sessions.append(legacyMorning)
        let editedLegacy = try AttendanceService.upsertStructuredSession(
            in: &db,
            sessionId: legacyMorning.id,
            workerId: w2.id,
            workDate: today,
            startMinute: 425,
            endMinute: 690,
            shift: .morning,
            updateShift: false,
            equipmentId: eq2.id,
            siteId: site.id,
            now: today.toStartOfDayDate().addingTimeInterval(TimeInterval(12 * 60 * 60))
        )
        #expect(editedLegacy[0].startMinute == 425)
        #expect(editedLegacy[0].endMinute == 690)
        #expect(editedLegacy[0].shiftWindowStartMinute == nil)

        // 9. Case E: Legacy payment record without cycleEnd for 2026-12-27 preserves original 7-day cycleEnd (2027-01-02),
        // while new transitional payment explicitly stores cycleEnd = 2027-01-03.
        let dec27 = WorkDate(year: 2026, month: 12, day: 27)
        let jan02 = WorkDate(year: 2027, month: 1, day: 2)
        let jan03 = WorkDate(year: 2027, month: 1, day: 3)
        let legacyPayment = PaymentRecord(workerId: w.id, weekStart: dec27, cycleEnd: nil, amountVND: 100_000)
        #expect(legacyPayment.effectiveCycleEnd == jan02)
        let newTransitionalPayment = PaymentRecord(workerId: w.id, weekStart: dec27, cycleEnd: jan03, amountVND: 100_000)
        #expect(newTransitionalPayment.effectiveCycleEnd == jan03)
    }

    @Test("v2.12.1 Case D: Immutable shift context in crash-safe CheckInDraft recovery & fixed-shift equipment transfer")
    func v2121ShiftAwareDraftRecoveryAndTransfer() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-v2121-draft-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = LocalDatabaseStore(directoryURL: tmpDir, filename: "db.json")
        let persistence = DurableSnapshotCoordinator(store: store)
        let draftStore = CheckInDraftStore(directoryURL: tmpDir.appendingPathComponent("drafts"))

        var db = DatabaseSnapshot()
        let today = WorkDate(year: 2027, month: 1, day: 2)
        let t0800 = today.toStartOfDayDate().addingTimeInterval(TimeInterval(8 * 60 * 60))
        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá")
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn Một", birthYear: 1988, siteId: site.id).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Trần Văn Hai", birthYear: 1989, siteId: site.id).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL21", siteId: site.id)
        try store.save(db)

        // 1. Pre-commit crash on Morning shift draft persists shift + shiftWindowStart/End in UnresolvedCheckInSubmission
        var morningDraft = CheckInDraft(
            siteId: site.id,
            workDate: today,
            shift: .morning,
            shiftWindowStartMinute: 420,
            shiftWindowEndMinute: 660,
            selectedWorkerIds: [w1.id],
            equipmentByWorkerId: [w1.id: eq1.id],
            sharedStartMinute: 420,
            useCurrentTimeForStart: false,
            sharedEndMinute: 660
        )
        struct SimulatedCrash: Error {}
        #expect(throws: SimulatedCrash.self) {
            _ = try CheckInSubmissionCoordinator.submitDraft(
                morningDraft,
                currentSnapshot: db,
                persistence: persistence,
                draftStore: draftStore,
                now: t0800,
                faultHook: { point in
                    if point == .afterPreCommitDraftSaveBeforeAttendanceCommit { throw SimulatedCrash() }
                }
            )
        }
        let reloaded = try #require(draftStore.load(forSiteId: site.id))
        #expect(reloaded.unresolvedSubmissions.count == 1)
        let firstPlannedId = reloaded.unresolvedSubmissions[0].sessionId
        #expect(reloaded.unresolvedSubmissions[0].shift == .morning)
        #expect(reloaded.unresolvedSubmissions[0].shiftWindowStartMinute == 420)
        #expect(reloaded.unresolvedSubmissions[0].shiftWindowEndMinute == 660)

        // 2. Retry with identical shift & window reuses exact planned sessionId
        let submitOutcome = try CheckInSubmissionCoordinator.submitDraft(
            reloaded,
            currentSnapshot: db,
            persistence: persistence,
            draftStore: draftStore,
            now: t0800
        )
        db = submitOutcome.committedSnapshot
        #expect(submitOutcome.bulkResult.succeededWorkerIds == [w1.id])
        let committedSession = try #require(db.sessions.first(where: { $0.id == firstPlannedId }))
        #expect(committedSession.shift == .morning)
        #expect(committedSession.scheduledEndMinute == 660)
        #expect(committedSession.shiftWindowStartMinute == 420)
        #expect(committedSession.shiftWindowEndMinute == 660)

        // 3. Fixed-shift equipment transfer of occupied IL21 to w2 preserves shift + scheduledEndMinute=660 + bounds
        morningDraft = CheckInDraft(
            siteId: site.id,
            workDate: today,
            shift: .morning,
            shiftWindowStartMinute: 420,
            shiftWindowEndMinute: 660,
            selectedWorkerIds: [w2.id],
            equipmentByWorkerId: [:],
            sharedStartMinute: 480,
            useCurrentTimeForStart: false,
            sharedEndMinute: 660
        )
        let transferOutcome = try CheckInSubmissionCoordinator.transferEquipmentInDraft(
            morningDraft,
            equipmentId: eq1.id,
            targetWorkerId: w2.id,
            startTime: t0800,
            currentSnapshot: db,
            persistence: persistence,
            draftStore: draftStore,
            now: t0800
        )
        #expect(transferOutcome.session.workerId == w2.id)
        #expect(transferOutcome.session.shift == WorkShift.morning)
        #expect(transferOutcome.session.scheduledEndMinute == 660)
        #expect(transferOutcome.session.shiftWindowStartMinute == 420)
        #expect(transferOutcome.session.shiftWindowEndMinute == 660)
    }

    @Test("v2.12.1 Case D Live: Real Swift SelfHostedSyncEngine offline fixed-shift push against isolated Fastify/SQLite server")
    func v2121LiveSwiftToFastifyOfflineSync() async throws {
        guard let urlString = ProcessInfo.processInfo.environment["IL_LIVE_V2121_SYNC_URL"],
              let token = ProcessInfo.processInfo.environment["IL_LIVE_V2121_SYNC_TOKEN"],
              let baseURL = URL(string: urlString) else {
            return // Skipped in ordinary unit-test runs; executed explicitly in v2.12.1 live Case D verification!
        }

        struct StaticBearerToken: BearerTokenProvider {
            let token: String
            func currentBearerToken() async throws -> String { token }
        }
        let client = SelfHostedAPIClient(baseURL: baseURL, tokenProvider: StaticBearerToken(token: token))
        let engine = SelfHostedSyncEngine(api: client)
        let today = WorkDate.today()
        let now = Date()
        let nowMin = MinuteFormatter.minuteOfDay(from: now)

        // 1. Initial pull to hydrate server Site & shiftConfig (or create default Site offline if fresh DB)
        var db = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &db, deviceId: "swift-case-d-1", now: now)
        let site = db.sites.first(where: { !$0.isDeleted }) ?? AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: now)

        // 2. Create worker + equipment + fixed-shift session OFFLINE
        let w = try AttendanceService.createWorker(in: &db, fullName: "Offline Swift Shift Test", birthYear: 1992, siteId: site.id, now: now).worker
        let eq = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL88", siteId: site.id, now: now)
        let shiftToUse: WorkShift = (nowMin < 11 * 60) ? .morning : ((nowMin < 17 * 60) ? .afternoon : .evening)
        let win = AttendanceService.siteShiftConfig(in: db, siteId: site.id).range(for: shiftToUse)
        let saved = try AttendanceService.upsertStructuredSession(
            in: &db,
            sessionId: nil,
            workerId: w.id,
            workDate: today,
            startMinute: win.startMinute,
            endMinute: win.endMinute,
            shift: shiftToUse,
            updateShift: true,
            equipmentId: eq.id,
            siteId: site.id,
            allowFutureStartToday: true,
            enforceFixedShiftForNewSessions: true,
            now: now
        )
        let localSession = try #require(saved.first)
        #expect(localSession.shift == shiftToUse)
        #expect(localSession.shiftWindowStartMinute == win.startMinute)
        #expect(localSession.shiftWindowEndMinute == win.endMinute)

        // 3. Synchronize real Swift wire payload to isolated Fastify/SQLite server
        let syncResult = try await engine.synchronize(db: &db, deviceId: "swift-case-d-1", now: now)
        #expect(syncResult.conflictsDetected == 0)
        #expect(db.pendingMutations.isEmpty)

        // 4. Fresh second client pulls and verifies shift + snapshotted bounds survived round-trip
        var freshDB = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &freshDB, deviceId: "swift-case-d-2", now: now)
        let syncedSession = try #require(freshDB.sessions.first(where: { $0.id == localSession.id && !$0.isDeleted }))
        #expect(syncedSession.shift == shiftToUse)
        #expect(syncedSession.shiftWindowStartMinute == win.startMinute)
        #expect(syncedSession.shiftWindowEndMinute == win.endMinute)
    }
}
