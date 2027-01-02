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

    @Test("v2.12.2 Cases A–E Live: Full fixed-shift offline lifecycle across real Swift SelfHostedSyncEngine and isolated Fastify/SQLite")
    func v2122LiveSwiftToFastifyOfflineCasesAToE() async throws {
        guard let urlString = ProcessInfo.processInfo.environment["IL_LIVE_V2122_SYNC_URL"],
              let token = ProcessInfo.processInfo.environment["IL_LIVE_V2122_SYNC_TOKEN"],
              let baseURL = URL(string: urlString) else {
            return // Executed explicitly by v2122_verify_live.mjs against isolated Fastify/SQLite server
        }

        struct StaticBearerToken: BearerTokenProvider {
            let token: String
            func currentBearerToken() async throws -> String { token }
        }

        final class DropFirstPushTransport: HTTPTransport, @unchecked Sendable {
            private let inner = URLSessionTransport()
            private let lock = NSLock()
            private var droppedOnce = false
            var seenPushOpIds: [[String]] = []

            func send(_ request: URLRequest) async throws -> HTTPResponse {
                let isPush = request.url?.path.hasSuffix("/sync/push") == true
                if isPush, let body = request.httpBody,
                   let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                   let ops = obj["operations"] as? [[String: Any]] {
                    let ids = ops.compactMap { $0["operationId"] as? String }
                    let shouldDrop = lock.withLock { () -> Bool in
                        seenPushOpIds.append(ids)
                        if !droppedOnce {
                            droppedOnce = true
                            return true
                        }
                        return false
                    }

                    // Forward to REAL Fastify so the server ACTUALLY commits before simulating lost HTTP response!
                    _ = try await inner.send(request)
                    if shouldDrop {
                        throw SyncError.networkFailure("Simulated lost HTTP response after server commit")
                    }
                    // Subsequent retry returns actual server response cleanly
                    return try await inner.send(request)
                }
                return try await inner.send(request)
            }
        }

        func setServerClock(_ iso: String) async throws {
            var req = URLRequest(url: baseURL.appendingPathComponent("__test_clock"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: ["iso": iso])
            let (_, resp) = try await URLSession.shared.data(for: req)
            #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-v2122-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let client = SelfHostedAPIClient(baseURL: baseURL, tokenProvider: StaticBearerToken(token: token))
        let engine = SelfHostedSyncEngine(api: client)

        let jan2 = WorkDate(year: 2027, month: 1, day: 2)
        let t0800 = jan2.toStartOfDayDate().addingTimeInterval(TimeInterval(8 * 60 * 60))   // 2027-01-02 08:00 VN (01:00Z)
        let t1105 = jan2.toStartOfDayDate().addingTimeInterval(TimeInterval((11 * 60 + 5) * 60)) // 11:05 VN (04:05Z)
        let t1400 = jan2.toStartOfDayDate().addingTimeInterval(TimeInterval(14 * 60 * 60))  // 14:00 VN (07:00Z)
        let tJan3_0130 = WorkDate(year: 2027, month: 1, day: 3).toStartOfDayDate().addingTimeInterval(TimeInterval(90 * 60)) // 2027-01-03 01:30 VN

        let isoFmt = ISO8601DateFormatter()
        try await setServerClock(isoFmt.string(from: t0800))

        // Bootstrap Site + Workers + Equipment at 08:00 VN
        var adminDB = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &adminDB, deviceId: "swift-admin", now: t0800)
        let site = adminDB.sites.first(where: { !$0.isDeleted }) ?? AttendanceService.ensureDefaultSite(in: &adminDB, preferredName: "Trịnh Xá", now: t0800)
        let wA = try AttendanceService.createWorker(in: &adminDB, fullName: "Nguyễn Văn A", birthYear: 1986, siteId: site.id, now: t0800).worker
        let wB = try AttendanceService.createWorker(in: &adminDB, fullName: "Trần Thị B", birthYear: 1988, siteId: site.id, now: t0800).worker
        let wExp = try AttendanceService.createWorker(in: &adminDB, fullName: "Lê Văn Mở Rộng", birthYear: 1989, siteId: site.id, now: t0800).worker
        let wNar = try AttendanceService.createWorker(in: &adminDB, fullName: "Phạm Thị Thu Hẹp", birthYear: 1990, siteId: site.id, now: t0800).worker
        let wD = try AttendanceService.createWorker(in: &adminDB, fullName: "Hoàng Văn D", birthYear: 1991, siteId: site.id, now: t0800).worker
        let wHolder = try AttendanceService.createWorker(in: &adminDB, fullName: "Đỗ Văn Giữ Máy", birthYear: 1987, siteId: site.id, now: t0800).worker
        let wConflict = try AttendanceService.createWorker(in: &adminDB, fullName: "Vũ Thị Trùng Máy", birthYear: 1992, siteId: site.id, now: t0800).worker

        let eqA = try AttendanceService.findOrCreateEquipment(in: &adminDB, code: "IL01", siteId: site.id, now: t0800)
        let eqB = try AttendanceService.findOrCreateEquipment(in: &adminDB, code: "IL02", siteId: site.id, now: t0800)
        let eqExp = try AttendanceService.findOrCreateEquipment(in: &adminDB, code: "IL03", siteId: site.id, now: t0800)
        let eqNar = try AttendanceService.findOrCreateEquipment(in: &adminDB, code: "IL04", siteId: site.id, now: t0800)
        let eqD = try AttendanceService.findOrCreateEquipment(in: &adminDB, code: "IL05", siteId: site.id, now: t0800)
        let eqShared = try AttendanceService.findOrCreateEquipment(in: &adminDB, code: "IL90", siteId: site.id, now: t0800)
        let seedOut = try await engine.synchronize(db: &adminDB, deviceId: "swift-admin", now: t0800)
        #expect(seedOut.conflictsDetected == 0)

        // =========================================================================
        // CASE A — First synchronization AFTER local scheduled completion + reload
        // =========================================================================
        let storeA = LocalDatabaseStore(directoryURL: tmpDir, filename: "caseA.json")
        var dbA = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &dbA, deviceId: "swift-case-a", now: t0800)

        let createdA = try AttendanceService.upsertStructuredSession(
            in: &dbA, sessionId: nil, workerId: wA.id, workDate: jan2,
            startMinute: 420, endMinute: 660, shift: .morning, updateShift: true,
            equipmentId: eqA.id, siteId: site.id, enforceFixedShiftForNewSessions: true, now: t0800
        )
        let sessAId = try #require(createdA.first?.id)
        #expect(createdA[0].state == .active && createdA[0].scheduledEndMinute == 660)

        // Scheduled checkout executes locally at 11:05 VN BEFORE first sync, persist & reload from disk!
        _ = AttendanceService.reconcileDueScheduledCheckouts(in: &dbA, now: t1105)
        try storeA.save(dbA)
        var reloadedA = try storeA.load()
        let localCompletedA = try #require(reloadedA.sessions.first(where: { $0.id == sessAId }))
        #expect(localCompletedA.state == .completed && localCompletedA.endMinute == 660)

        try await setServerClock(isoFmt.string(from: t1105))
        let outA = try await engine.synchronize(db: &reloadedA, deviceId: "swift-case-a", now: t1105)
        #expect(outA.conflictsDetected == 0)
        #expect(reloadedA.pendingMutations.isEmpty)

        var verifyA = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &verifyA, deviceId: "swift-verify-a", now: t1105)
        let serverSessionsA = verifyA.sessions.filter { !$0.isDeleted && $0.workerId == wA.id && $0.workDate == jan2 }
        #expect(serverSessionsA.count == 1)
        #expect(serverSessionsA[0].id == sessAId)
        #expect(serverSessionsA[0].shift == .morning)
        #expect(serverSessionsA[0].shiftWindowStartMinute == 420)
        #expect(serverSessionsA[0].shiftWindowEndMinute == 660)
        #expect(serverSessionsA[0].state == .completed)
        #expect(serverSessionsA[0].durationMinutes == 240)
        let openCustodyA = verifyA.equipmentAssignments.filter { $0.deletedAt == nil && $0.equipmentId == eqA.id && $0.returnedAt == nil }
        #expect(openCustodyA.isEmpty)

        // =========================================================================
        // CASE D — Lost HTTP response after server commit + reload + exact replay
        // =========================================================================
        let storeD = LocalDatabaseStore(directoryURL: tmpDir, filename: "caseD.json")
        var dbD = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &dbD, deviceId: "swift-case-d", now: t1105)
        let createdD = try AttendanceService.upsertStructuredSession(
            in: &dbD, sessionId: nil, workerId: wD.id, workDate: jan2,
            startMinute: 420, endMinute: 660, shift: .morning, updateShift: true,
            equipmentId: eqD.id, siteId: site.id, enforceFixedShiftForNewSessions: true, now: t1105
        )
        let sessDId = try #require(createdD.first?.id)
        let originalOpIdsD = dbD.pendingMutations.map(\.operationId.uuidString).sorted()
        try storeD.save(dbD)

        let dropTransport = DropFirstPushTransport()
        let dropClient = SelfHostedAPIClient(baseURL: baseURL, transport: dropTransport, tokenProvider: StaticBearerToken(token: token))
        let dropEngine = SelfHostedSyncEngine(api: dropClient)

        var firstTryCaught = false
        do {
            _ = try await dropEngine.synchronize(db: &dbD, deviceId: "swift-case-d", now: t1105)
        } catch {
            firstTryCaught = true
        }
        #expect(firstTryCaught == true)
        // Reload from durable storage (simulating restart) and retry with normal engine -> exact same opIds!
        var reloadedD = try storeD.load()
        #expect(reloadedD.pendingMutations.map(\.operationId.uuidString).sorted() == originalOpIdsD)
        let retryOutD = try await dropEngine.synchronize(db: &reloadedD, deviceId: "swift-case-d", now: t1105)
        #expect(retryOutD.conflictsDetected == 0)
        #expect(retryOutD.pushedDuplicates >= 1)
        #expect(reloadedD.pendingMutations.isEmpty)
        #expect(dropTransport.seenPushOpIds.count == 2)
        #expect(dropTransport.seenPushOpIds[0].sorted() == dropTransport.seenPushOpIds[1].sorted())

        var verifyD = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &verifyD, deviceId: "swift-verify-d", now: t1105)
        let serverSessionsD = verifyD.sessions.filter { !$0.isDeleted && $0.workerId == wD.id && $0.workDate == jan2 }
        #expect(serverSessionsD.count == 1)
        #expect(serverSessionsD[0].id == sessDId)
        #expect(serverSessionsD[0].shift == .morning)
        #expect(serverSessionsD[0].shiftWindowStartMinute == 420 && serverSessionsD[0].shiftWindowEndMinute == 660)

        // =========================================================================
        // CASE C — Site shift configuration changes while offline (Expanded & Narrowed)
        // =========================================================================
        var dbExp = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &dbExp, deviceId: "swift-case-c-exp", now: t1105)
        var dbNar = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &dbNar, deviceId: "swift-case-c-nar", now: t1105)

        // Both offline devices record Morning 07:00-11:00 under original 420..660 snapshot
        let sExp = try AttendanceService.upsertStructuredSession(
            in: &dbExp, sessionId: nil, workerId: wExp.id, workDate: jan2,
            startMinute: 420, endMinute: 660, shift: .morning, updateShift: true,
            equipmentId: eqExp.id, siteId: site.id, enforceFixedShiftForNewSessions: true, now: t1105
        )[0]
        let sNar = try AttendanceService.upsertStructuredSession(
            in: &dbNar, sessionId: nil, workerId: wNar.id, workDate: jan2,
            startMinute: 420, endMinute: 660, shift: .morning, updateShift: true,
            equipmentId: eqNar.id, siteId: site.id, enforceFixedShiftForNewSessions: true, now: t1105
        )[0]

        // Admin EXPANDS Morning shift on server to 07:00-12:00 (420..720)
        _ = try await engine.synchronize(db: &adminDB, deviceId: "swift-admin", now: t1105)
        _ = try AttendanceService.updateSiteShiftConfig(
            in: &adminDB, siteId: site.id,
            config: SiteShiftConfig(
                morning: ShiftTimeRange(startMinute: 420, endMinute: 720),
                afternoon: ShiftTimeRange(startMinute: 780, endMinute: 1020),
                evening: ShiftTimeRange(startMinute: 1080, endMinute: 1320)
            ),
            now: t1105
        )
        let expSiteOut = try await engine.synchronize(db: &adminDB, deviceId: "swift-admin", now: t1105)
        #expect(expSiteOut.conflictsDetected == 0)

        // Expanded offline sync MUST succeed AND preserve ORIGINAL 420..660 snapshot (NEVER silently replaced by 420..720!)
        let syncExpOut = try await engine.synchronize(db: &dbExp, deviceId: "swift-case-c-exp", now: t1105)
        #expect(syncExpOut.conflictsDetected == 0)
        var verifyExp = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &verifyExp, deviceId: "swift-verify-exp", now: t1105)
        let syncedExp = try #require(verifyExp.sessions.first(where: { $0.id == sExp.id }))
        #expect(syncedExp.shift == .morning)
        #expect(syncedExp.shiftWindowStartMinute == 420)
        #expect(syncedExp.shiftWindowEndMinute == 660)

        // Admin NARROWS Morning shift on server to 08:00-10:00 (480..600)
        _ = try AttendanceService.updateSiteShiftConfig(
            in: &adminDB, siteId: site.id,
            config: SiteShiftConfig(
                morning: ShiftTimeRange(startMinute: 480, endMinute: 600),
                afternoon: ShiftTimeRange(startMinute: 780, endMinute: 1020),
                evening: ShiftTimeRange(startMinute: 1080, endMinute: 1320)
            ),
            now: t1105
        )
        let narSiteOut = try await engine.synchronize(db: &adminDB, deviceId: "swift-admin", now: t1105)
        #expect(narSiteOut.conflictsDetected == 0)

        // Narrowed offline sync MUST produce explicit SyncConflict & preserve existing server attendance `sExp`
        let syncNarOut = try await engine.synchronize(db: &dbNar, deviceId: "swift-case-c-nar", now: t1105)
        #expect(syncNarOut.conflictsDetected == 1)
        #expect(dbNar.conflicts.contains(where: { $0.entityId == sNar.id }))
        #expect(verifyExp.sessions.contains(where: { $0.id == sExp.id && $0.shiftWindowEndMinute == 660 }))

        // Restore Morning to 07:00-11:00 for clean Case E & Case B
        _ = try AttendanceService.updateSiteShiftConfig(
            in: &adminDB, siteId: site.id,
            config: .default,
            now: t1105
        )
        _ = try await engine.synchronize(db: &adminDB, deviceId: "swift-admin", now: t1105)

        // =========================================================================
        // CASE E — Legitimate custody conflict (intervening server active holder)
        // =========================================================================
        try await setServerClock(isoFmt.string(from: t1400))
        _ = try await engine.synchronize(db: &adminDB, deviceId: "swift-admin", now: t1400)
        var dbConflict = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &dbConflict, deviceId: "swift-case-e", now: t1400)

        // Admin checks in wHolder on Afternoon (13:00-17:00) with IL90 and syncs to server
        let holderSess = try AttendanceService.upsertStructuredSession(
            in: &adminDB, sessionId: nil, workerId: wHolder.id, workDate: jan2,
            startMinute: 780, endMinute: 1020, shift: .afternoon, updateShift: true,
            equipmentId: eqShared.id, siteId: site.id, enforceFixedShiftForNewSessions: true, now: t1400
        )[0]
        let holderSync = try await engine.synchronize(db: &adminDB, deviceId: "swift-admin", now: t1400)
        #expect(holderSync.conflictsDetected == 0)

        // Offline device checks in wConflict on Afternoon with SAME IL90
        let conflictSess = try AttendanceService.upsertStructuredSession(
            in: &dbConflict, sessionId: nil, workerId: wConflict.id, workDate: jan2,
            startMinute: 780, endMinute: 1020, shift: .afternoon, updateShift: true,
            equipmentId: eqShared.id, siteId: site.id, enforceFixedShiftForNewSessions: true, now: t1400
        )[0]
        let conflictOut = try await engine.synchronize(db: &dbConflict, deviceId: "swift-case-e", now: t1400)
        #expect(conflictOut.conflictsDetected >= 1)
        #expect(dbConflict.conflicts.contains(where: { $0.entityId == conflictSess.id }))

        // Verify wHolder's active session AND open custody of IL90 on server remain 100% intact!
        var verifyE = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &verifyE, deviceId: "swift-verify-e", now: t1400)
        let intactHolder = try #require(verifyE.sessions.first(where: { $0.id == holderSess.id }))
        #expect(intactHolder.state == .active && intactHolder.equipmentId == eqShared.id)
        let intactCustody = verifyE.equipmentAssignments.filter { $0.deletedAt == nil && $0.equipmentId == eqShared.id && $0.returnedAt == nil }
        #expect(intactCustody.count == 1 && intactCustody[0].workerId == wHolder.id)

        // =========================================================================
        // CASE B — First synchronization AFTER MIDNIGHT (next day 2027-01-03 01:30 VN)
        // =========================================================================
        let storeB = LocalDatabaseStore(directoryURL: tmpDir, filename: "caseB.json")
        var dbB = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &dbB, deviceId: "swift-case-b", now: t1400)
        // Offline morning session created earlier on Jan 2 (07:00-11:00) and auto-completed locally at 11:05
        let createdB = try AttendanceService.upsertStructuredSession(
            in: &dbB, sessionId: nil, workerId: wB.id, workDate: jan2,
            startMinute: 420, endMinute: 660, shift: .morning, updateShift: true,
            equipmentId: eqB.id, siteId: site.id, enforceFixedShiftForNewSessions: true, now: t0800
        )
        let sessBId = try #require(createdB.first?.id)
        _ = AttendanceService.reconcileDueScheduledCheckouts(in: &dbB, now: t1105)
        try storeB.save(dbB)
        var reloadedB = try storeB.load()

        // Advance server clock past midnight to 2027-01-03 01:30 VN before first sync!
        try await setServerClock(isoFmt.string(from: tJan3_0130))
        let outB = try await engine.synchronize(db: &reloadedB, deviceId: "swift-case-b", now: tJan3_0130)
        #expect(outB.conflictsDetected == 0)
        #expect(reloadedB.pendingMutations.isEmpty)

        var verifyB = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &verifyB, deviceId: "swift-verify-b", now: tJan3_0130)
        let serverSessB = try #require(verifyB.sessions.first(where: { $0.id == sessBId && !$0.isDeleted }))
        #expect(serverSessB.workDate == jan2)
        #expect(serverSessB.state == .completed)
        #expect(serverSessB.startMinute == 420 && serverSessB.endMinute == 660)
        #expect(serverSessB.shift == .morning)
        #expect(serverSessB.shiftWindowStartMinute == 420 && serverSessB.shiftWindowEndMinute == 660)
        let openCustodyB = verifyB.equipmentAssignments.filter { $0.deletedAt == nil && $0.equipmentId == eqB.id && $0.returnedAt == nil }
        #expect(openCustodyB.isEmpty)
    }

    @Test("v2.12.3 Build 60 — Case E, G & H.1: Separate birthYear/CCCD, legacy draft decoding, full-CCCD 8-day payment sheet & mixed unresolved/unsubmitted draft shift-config preservation")
    func v2123SeparateIdentityFullCccdAndMixedDraftPreservation() throws {
        // 1. Case E: Independent birthYear & CCCD validation + explicit JSON null encoding
        #expect(try Worker.parseBirthYear("").get() == nil)
        #expect(try Worker.parseBirthYear("1968").get() == 1968)
        #expect(throws: Error.self) { _ = try Worker.parseBirthYear("68").get() }
        #expect(throws: Error.self) { _ = try Worker.parseBirthYear("abcd").get() }

        #expect(try Worker.parseCCCD("").get() == nil)
        #expect(try Worker.parseCCCD("001068012345").get() == "001068012345") // leading zeros preserved!
        #expect(throws: Error.self) { _ = try Worker.parseCCCD("00106801234").get() }
        #expect(throws: Error.self) { _ = try Worker.parseCCCD("00106801234a").get() }

        // Explicit JSON null encoding when birthYear or cccd is cleared
        let clearedWorker = Worker(fullName: "Nguyễn Văn Test", birthYear: nil, cccd: nil)
        let encodedData = try JSONEncoder().encode(clearedWorker)
        let jsonStr = String(decoding: encodedData, as: UTF8.self)
        #expect(jsonStr.contains("\"birthYear\":null"))
        #expect(jsonStr.contains("\"cccd\":null"))

        // Legacy NestedNewWorkerDraft JSON with combined `identifierText` decodes cleanly into separate fields
        let legacyYearJSON = #"{"isOpen":true,"fullName":"Trần Văn Cũ","identifierText":"1975","notes":"","useCustomTime":false,"customIsActive":true}"#
        let decodedYearDraft = try JSONDecoder().decode(NestedNewWorkerDraft.self, from: Data(legacyYearJSON.utf8))
        #expect(decodedYearDraft.birthYearText == "1975" && decodedYearDraft.cccdText == "")

        let legacyCccdJSON = #"{"isOpen":true,"fullName":"Lê Thị Cũ","identifierText":"001090012345","notes":"","useCustomTime":false,"customIsActive":true}"#
        let decodedCccdDraft = try JSONDecoder().decode(NestedNewWorkerDraft.self, from: Data(legacyCccdJSON.utf8))
        #expect(decodedCccdDraft.birthYearText == "" && decodedCccdDraft.cccdText == "001090012345")

        // 2. Case H.1 (10.1): Mixed unresolved (Worker A) + unsubmitted (Worker B) draft under expanded & narrowed shift config!
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-v2123-mixed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = LocalDatabaseStore(directoryURL: tmpDir, filename: "db.json")
        let persistence = DurableSnapshotCoordinator(store: store)
        let draftStore = CheckInDraftStore(directoryURL: tmpDir)
        let today = WorkDate(year: 2027, month: 1, day: 2)
        let t0830 = today.toStartOfDayDate().addingTimeInterval(TimeInterval((8 * 60 + 30) * 60))

        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá")
        let wA = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn A", birthYear: 1968, cccd: "001068012345", siteId: site.id, now: t0830).worker
        let wB = try AttendanceService.createWorker(in: &db, fullName: "Trần Văn B", birthYear: 1972, cccd: nil, siteId: site.id, now: t0830).worker
        let eqA = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL01", siteId: site.id, now: t0830)
        let eqB = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL02", siteId: site.id, now: t0830)

        // Site morning shift originally 07:00-11:00 (420..660), then EXPANDED to 07:00-12:00 (420..720)
        let origSessAId = UUID()
        let origAssignAId = UUID()
        let origSessOpAId = UUID()
        let origAssignOpAId = UUID()
        let unresolvedA = UnresolvedCheckInSubmission(
            workerId: wA.id,
            workerLabel: wA.fullName,
            sessionId: origSessAId,
            assignmentId: origAssignAId,
            sessionOperationId: origSessOpAId,
            assignmentOperationId: origAssignOpAId,
            workDate: today,
            shift: .morning,
            shiftWindowStartMinute: 420,
            shiftWindowEndMinute: 660,
            startMinute: 420,
            endMinute: 660,
            equipmentId: eqA.id,
            siteId: site.id,
            approvedFutureStartToday: false,
            submittedAt: t0830
        )

        // Expand Site shift config to 07:00-12:00 (420..720)
        if let sIdx = db.sites.firstIndex(where: { $0.id == site.id }) {
            db.sites[sIdx].shiftConfig = SiteShiftConfig(
                morning: ShiftTimeRange(startMinute: 420, endMinute: 720),
                afternoon: ShiftTimeRange(startMinute: 780, endMinute: 1020),
                evening: ShiftTimeRange(startMinute: 1080, endMinute: 1320)
            )
        }
        try store.save(db)

        // Mixed draft after operator acknowledged new shift config (420..720) for unsubmitted Worker B:
        // Worker A stays unresolved with original 420..660; Worker B is unsubmitted with reviewed 420..720!
        var mixedDraft = CheckInDraft(
            siteId: site.id,
            workDate: today,
            shift: .morning,
            shiftWindowStartMinute: 420,
            shiftWindowEndMinute: 720,
            selectedWorkerIds: [wA.id, wB.id],
            equipmentByWorkerId: [wA.id: eqA.id, wB.id: eqB.id],
            sharedStartMinute: 420,
            useCurrentTimeForStart: false,
            sharedEndMinute: 660,
            unresolvedSubmissions: [unresolvedA],
            createdAt: t0830,
            updatedAt: t0830
        )
        mixedDraft.setCustomEndOverrides([wB.id: 720]) // Worker B uses expanded 12:00 end

        let submitOutcome = try CheckInSubmissionCoordinator.submitDraft(
            mixedDraft,
            allowEquipmentTimeOverlap: true,
            allowFutureStartToday: false,
            currentSnapshot: db,
            persistence: persistence,
            draftStore: draftStore,
            now: t0830
        )
        #expect(submitOutcome.bulkResult.failures.isEmpty)
        #expect(submitOutcome.bulkResult.succeededWorkerIds.count == 2)

        let committedA = try #require(submitOutcome.committedSnapshot.sessions.first(where: { $0.workerId == wA.id && !$0.isDeleted }))
        let committedB = try #require(submitOutcome.committedSnapshot.sessions.first(where: { $0.workerId == wB.id && !$0.isDeleted }))
        // Worker A MUST keep exact original sessionId AND original immutable 420..660 snapshot!
        #expect(committedA.id == origSessAId)
        #expect(committedA.shiftWindowStartMinute == 420 && committedA.shiftWindowEndMinute == 660)
        // Worker B MUST receive the newly reviewed 420..720 snapshot!
        #expect(committedB.shiftWindowStartMinute == 420 && committedB.shiftWindowEndMinute == 720)
        #expect(committedB.scheduledEndMinute == 720)
        // Pending mutation for Worker A MUST preserve exact original operationId!
        #expect(submitOutcome.committedSnapshot.pendingMutations.contains(where: { $0.operationId == origSessOpAId && $0.entityId == origSessAId }))
    }

    @Test("v2.12.4 Live Swift-to-Fastify Sync Integrity — Cases A, B, C, D, E (Reproduce attendance_session DecodingError, In-Place Repair Without Cursor Reset, Pending Preservation, 1581B9B3 Afternoon Classification)")
    func v2124LiveSwiftToFastifySyncIntegrityCasesAToE() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let urlStr = env["IL_V2124_TEST_SERVER_URL"],
              let token = env["IL_V2124_TEST_TOKEN"],
              let baseURL = URL(string: urlStr) else {
            return
        }

        final class StaticBearerToken: BearerTokenProvider, @unchecked Sendable {
            let token: String
            init(token: String) { self.token = token }
            func currentBearerToken() async throws -> String { token }
        }

        func postAdmin(_ path: String, body: [String: Any] = [:]) async throws -> [String: Any] {
            var req = URLRequest(url: baseURL.appendingPathComponent(path))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, resp) = try await URLSession.shared.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            #expect(status == 200, "Admin endpoint \(path) returned HTTP \(status): \(String(decoding: data, as: UTF8.self))")
            return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-v2124-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let client = SelfHostedAPIClient(baseURL: baseURL, tokenProvider: StaticBearerToken(token: token))
        let engine = SelfHostedSyncEngine(api: client)
        let store = LocalDatabaseStore(directoryURL: tmpDir, filename: "clientA.json")

        let jan2 = WorkDate(year: 2027, month: 1, day: 2)
        let t1500 = jan2.toStartOfDayDate().addingTimeInterval(TimeInterval(15 * 60 * 60))

        // 1. Establish valid pre-migration cursor on paired Swift client
        var db = DatabaseSnapshot()
        let initialOut = try await engine.synchronize(db: &db, deviceId: "swift-v2124-ios60", now: t1500)
        #expect(initialOut.conflictsDetected == 0)
        let cursorBefore = db.syncMetadata.lastSyncSeq
        #expect(cursorBefore > 0)
        let site = try #require(db.sites.first(where: { !$0.isDeleted }))
        let target1581 = try #require(db.sessions.first(where: { $0.id.uuidString.hasPrefix("1581B9B3") }))
        #expect(target1581.shift == nil)
        #expect(target1581.startMinute == 1035 && target1581.endMinute == 1095)

        // Enqueue a legitimate local pending attendance mutation BEFORE migration to prove preservation!
        let localWorker = try #require(db.workers.first(where: { !$0.isDeleted && $0.fullName.contains("LocalPending") }))
        let localEq = try #require(db.equipment.first(where: { !$0.isDeleted && $0.code == "IL88" }))
        let pendingCreated = try AttendanceService.upsertStructuredSession(
            in: &db, sessionId: nil, workerId: localWorker.id, workDate: jan2,
            startMinute: 780, endMinute: 1020, shift: .afternoon, updateShift: true,
            equipmentId: localEq.id, siteId: site.id, enforceFixedShiftForNewSessions: true, now: t1500
        )
        let pendingSessionId = try #require(pendingCreated.first?.id)
        #expect(!db.pendingMutations.isEmpty)
        try store.save(db)

        // =========================================================================
        // CASE A — Execute defective `attendance_session` migration & reproduce REAL Swift DecodingError
        // =========================================================================
        let defectiveRes = try await postAdmin("__test/run_defective_migration")
        let malformedCount = (defectiveRes["malformedCount"] as? Int) ?? 0
        #expect(malformedCount >= 3)

        // Direct HTTP pull from unchanged pre-migration cursor & decode with SelfHostedJSONCodec
        var rawPullReq = URLRequest(url: URL(string: "\(urlStr)/api/v1/sync/pull?since=\(cursorBefore)&capabilities=\(SelfHostedAPIClient.supportedCapabilities)")!)
        rawPullReq.httpMethod = "GET"
        rawPullReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (badBody, badHttp) = try await URLSession.shared.data(for: rawPullReq)
        #expect((badHttp as? HTTPURLResponse)?.statusCode == 200)

        var capturedDecodingSummary = ""
        do {
            _ = try SelfHostedJSONCodec.makeDecoder().decode(SyncPullResponse.self, from: badBody)
            Issue.record("Expected DecodingError on attendance_session entity, but decoding unexpectedly succeeded")
        } catch let err as DecodingError {
            switch err {
            case .dataCorrupted(let ctx):
                let path = ctx.codingPath.map { $0.stringValue }.joined(separator: ".")
                capturedDecodingSummary = "DecodingError.dataCorrupted path=\(path) desc=\(ctx.debugDescription)"
                #expect(path.contains("changes") && path.contains("entity"))
                #expect(ctx.debugDescription.contains("attendance_session"))
            default:
                Issue.record("Unexpected DecodingError variant: \(err)")
            }
        }
        print("V2124_CASE_A_REPRODUCED: \(capturedDecodingSummary)")

        // Confirm engine.synchronize also fails on the malformed pull without losing local state/pending mutations
        var engineThrew = false
        do {
            _ = try await engine.synchronize(db: &db, deviceId: "swift-v2124-ios60", now: t1500)
        } catch {
            engineThrew = true
        }
        #expect(engineThrew)
        // Reload pre-sync persisted state (mirroring failed pull aborting before cursor advance)
        var recoveredDB = try store.load()
        #expect(recoveredDB.syncMetadata.lastSyncSeq == cursorBefore)
        #expect(recoveredDB.pendingMutations.contains(where: { $0.entityId == pendingSessionId }))

        // =========================================================================
        // CASE B & C — Repair change_log in place WITHOUT cursor reset & verify idempotency
        // =========================================================================
        let repairRes = try await postAdmin("__test/run_repair")
        #expect((repairRes["repairedCount"] as? Int) == malformedCount)
        #expect((repairRes["rerunRepairedCount"] as? Int) == 0)
        #expect((repairRes["financialDeltaVND"] as? Int) == 0)
        #expect((repairRes["minutesDelta"] as? Int) == 0)
        #expect((repairRes["seqsPreserved"] as? Bool) == true)

        // Direct HTTP pull from UNCHANGED pre-migration cursor MUST now decode cleanly via SelfHostedJSONCodec
        let (goodBody, goodHttp) = try await URLSession.shared.data(for: rawPullReq)
        #expect((goodHttp as? HTTPURLResponse)?.statusCode == 200)
        let decodedPull = try SelfHostedJSONCodec.makeDecoder().decode(SyncPullResponse.self, from: goodBody)
        #expect(decodedPull.fullSnapshot == false)
        #expect(decodedPull.changes.contains(where: { $0.entity == SyncMutationEntity.session }))
        #expect(decodedPull.changes.contains(where: { $0.entity == SyncMutationEntity.worker }))
        print("V2124_CASE_B_DECODED: fullSnapshot=\(decodedPull.fullSnapshot) changes=\(decodedPull.changes.count) latestSeq=\(decodedPull.latestSeq)")

        // Complete full Swift sync + local persistence lifecycle from unchanged cursor!
        let syncOutB = try await engine.synchronize(db: &recoveredDB, deviceId: "swift-v2124-ios60", now: t1500)
        #expect(syncOutB.conflictsDetected == 0)
        #expect(recoveredDB.syncMetadata.lastSyncSeq >= decodedPull.latestSeq)
        #expect(recoveredDB.pendingMutations.isEmpty) // pending local mutation pushed cleanly!
        #expect(recoveredDB.sessions.contains(where: { $0.id == pendingSessionId && !$0.isDeleted }))

        // Migrated historical shift classifications & CCCD update arrived!
        let histMorning = try #require(recoveredDB.sessions.first(where: { $0.workDate == WorkDate(year: 2026, month: 12, day: 28) && $0.startMinute == 420 }))
        let histAfternoon = try #require(recoveredDB.sessions.first(where: { $0.workDate == WorkDate(year: 2026, month: 12, day: 28) && $0.startMinute == 780 }))
        let histEvening = try #require(recoveredDB.sessions.first(where: { $0.workDate == WorkDate(year: 2026, month: 12, day: 28) && $0.startMinute == 1140 }))
        #expect(histMorning.shift == .morning && histMorning.shiftWindowStartMinute == nil)
        #expect(histAfternoon.shift == .afternoon && histAfternoon.shiftWindowStartMinute == nil)
        #expect(histEvening.shift == .evening && histEvening.shiftWindowStartMinute == nil)
        let cccdWorker = try #require(recoveredDB.workers.first(where: { $0.fullName.contains("MigratedCccd") }))
        #expect(cccdWorker.cccd == "001088012345" && cccdWorker.notes.isEmpty)

        // Persist to disk & simulate app restart + repeated sync
        try store.save(recoveredDB)
        var restartedDB = try store.load()
        #expect(restartedDB.syncMetadata.lastSyncSeq == recoveredDB.syncMetadata.lastSyncSeq)
        let repeatOut = try await engine.synchronize(db: &restartedDB, deviceId: "swift-v2124-ios60", now: t1500)
        #expect(repeatOut.conflictsDetected == 0)

        // =========================================================================
        // CASE E — Owner-authorized afternoon classification of 1581B9B3
        // =========================================================================
        let clsRes = try await postAdmin("__test/classify_1581")
        #expect((clsRes["updated"] as? Bool) == true)
        #expect((clsRes["rerunUpdated"] as? Bool) == false)
        #expect((clsRes["rerunAlreadyClassified"] as? Bool) == true)
        #expect((clsRes["financialDeltaVND"] as? Int) == 0)
        #expect((clsRes["minutesDelta"] as? Int) == 0)

        let seqBefore1581 = restartedDB.syncMetadata.lastSyncSeq
        let outE = try await engine.synchronize(db: &restartedDB, deviceId: "swift-v2124-ios60", now: t1500)
        #expect(outE.conflictsDetected == 0)
        #expect(restartedDB.syncMetadata.lastSyncSeq > seqBefore1581)
        let updated1581 = try #require(restartedDB.sessions.first(where: { $0.id.uuidString.hasPrefix("1581B9B3") && !$0.isDeleted }))
        #expect(updated1581.shift == .afternoon)
        #expect(updated1581.workDate == WorkDate(year: 2026, month: 12, day: 28))
        #expect(updated1581.startMinute == 1035 && updated1581.endMinute == 1095)
        #expect(updated1581.durationMinutes == 60)
        #expect(updated1581.state == .completed)
        #expect(updated1581.shiftWindowStartMinute == nil && updated1581.shiftWindowEndMinute == nil)

        // =========================================================================
        // CASE D — Full-snapshot compatibility for legitimately new Swift client
        // =========================================================================
        var freshDB = DatabaseSnapshot()
        let freshOut = try await engine.synchronize(db: &freshDB, deviceId: "swift-v2124-fresh", now: t1500)
        #expect(freshOut.conflictsDetected == 0)
        #expect(freshDB.syncMetadata.lastSyncSeq == restartedDB.syncMetadata.lastSyncSeq)
        let fresh1581 = try #require(freshDB.sessions.first(where: { $0.id == updated1581.id }))
        #expect(fresh1581.shift == .afternoon && fresh1581.startMinute == 1035 && fresh1581.endMinute == 1095)
        #expect(freshDB.sessions.filter { !$0.isDeleted }.count == restartedDB.sessions.filter { !$0.isDeleted }.count)
        print("V2124_ALL_SWIFT_CASES_A_TO_E_PASSED")
    }

    @Test("v2.12.7 Build 61 — Case C (CCCD Display Privacy Outside Payroll) & Case D (Contextual Ra ca Search Modes)")
    func v2127CccdDisplayPrivacyAndContextualCheckOutSearch() {
        let wWithBoth = Worker(fullName: "Nguyễn Thị Hồng Nhung", birthYear: 1988, cccd: "001088001234", notes: "Ghi chú IL99")
        let wCccdOnly = Worker(fullName: "Lê Văn An", birthYear: nil, cccd: "001092005678", notes: "")
        let wNoId = Worker(fullName: "Trần Văn Bình", birthYear: nil, cccd: nil, notes: "")

        // Case C: Ordinary display hides CCCD completely (even masked); birth year stays visible
        #expect(wWithBoth.displayNameWithBirthYear == "Nguyễn Thị Hồng Nhung · 1988")
        #expect(wWithBoth.displayIdentifier == "1988")
        #expect(wCccdOnly.displayNameWithBirthYear == "Lê Văn An")
        #expect(wCccdOnly.displayIdentifier == nil)
        #expect(wNoId.displayNameWithBirthYear == "Trần Văn Bình")

        // Authorized Payroll display retains masked CCCD
        #expect(wWithBoth.payrollDisplayName == "Nguyễn Thị Hồng Nhung · 1988 · CCCD ••••••••1234")
        #expect(wCccdOnly.payrollDisplayName == "Lê Văn An · CCCD ••••••••5678")

        // Case D: Contextual Ra ca placeholders & search scope
        #expect(CheckOutSortOption.name.searchPlaceholder == "Tìm tên, năm sinh, CCCD...")
        #expect(CheckOutSortOption.equipmentCode.searchPlaceholder == "Tìm mã máy...")

        let rows = [
            CheckOutSortableRow(sessionId: UUID(), worker: wWithBoth, label: wWithBoth.displayNameWithBirthYear, equipmentCode: "IL128", payload: "R1"),
            CheckOutSortableRow(sessionId: UUID(), worker: wCccdOnly, label: wCccdOnly.displayNameWithBirthYear, equipmentCode: "IL09", payload: "R2"),
            CheckOutSortableRow(sessionId: UUID(), worker: wNoId, label: wNoId.displayNameWithBirthYear, equipmentCode: nil, payload: "R3")
        ]

        // `Theo tên`: matches name, birthYear, CCCD — NEVER equipment code or unrelated notes!
        #expect(VietnameseSearch.filterAndSortCheckOutRows(rows, query: "hong nhung", by: .name) == ["R1"])
        #expect(VietnameseSearch.filterAndSortCheckOutRows(rows, query: "1988", by: .name) == ["R1"])
        #expect(VietnameseSearch.filterAndSortCheckOutRows(rows, query: "001092005678", by: .name) == ["R2"])
        #expect(VietnameseSearch.filterAndSortCheckOutRows(rows, query: "IL128", by: .name).isEmpty)
        #expect(VietnameseSearch.filterAndSortCheckOutRows(rows, query: "IL99", by: .name).isEmpty) // notes excluded!

        // `Theo mã máy`: matches session equipment code ONLY — NEVER name, birthYear, CCCD, or notes!
        #expect(VietnameseSearch.filterAndSortCheckOutRows(rows, query: "128", by: .equipmentCode) == ["R1"])
        #expect(VietnameseSearch.filterAndSortCheckOutRows(rows, query: "il09", by: .equipmentCode) == ["R2"])
        #expect(VietnameseSearch.filterAndSortCheckOutRows(rows, query: "IL", by: .equipmentCode) == ["R2", "R1"]) // natural order IL09 < IL128
        #expect(VietnameseSearch.filterAndSortCheckOutRows(rows, query: "Hồng Nhung", by: .equipmentCode).isEmpty)
        #expect(VietnameseSearch.filterAndSortCheckOutRows(rows, query: "1988", by: .equipmentCode).isEmpty)
        #expect(VietnameseSearch.filterAndSortCheckOutRows(rows, query: "001088001234", by: .equipmentCode).isEmpty)
        #expect(VietnameseSearch.filterAndSortCheckOutRows(rows, query: "IL99", by: .equipmentCode).isEmpty)
    }
}
