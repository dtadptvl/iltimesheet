import Foundation
import Testing
@testable import ILTimesheetCore

@Suite("v2.6.0 Build 24: Flexible 7-Day Payroll Cycles, 1,000 VND Rounding, Overlap-Safe Payments & Cash Payment Sheet")
struct FlexiblePayrollAndPaymentSheetTests {
    private func makeVNDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        WorkDate(year: year, month: month, day: day)
            .toStartOfDayDate()
            .addingTimeInterval(TimeInterval((hour * 60 + minute) * 60))
    }

    @Test("Default Sunday–Saturday cycle, Sunday payday opens yesterday-ended cycle, custom 7-day & year-end cycles")
    func flexibleSevenDayCyclesAndSundayPaydayDefault() {
        // Sunday 27/12/2026 -> defaults to completed cycle 20/12/2026–26/12/2026 (payday 27/12/2026)
        let sun27 = WorkDate(year: 2026, month: 12, day: 27)
        let defaultOnSun = WorkDate.defaultPayrollCycleStart(for: sun27)
        #expect(defaultOnSun == WorkDate(year: 2026, month: 12, day: 20))
        #expect(defaultOnSun.cycleEnd == WorkDate(year: 2026, month: 12, day: 26))
        #expect(defaultOnSun.suggestedPayday == WorkDate(year: 2026, month: 12, day: 27))
        #expect(defaultOnSun.cycleDays().count == 7)

        // Monday 28/12/2026 .. Saturday 02/01/2027 -> current Sunday cycle 27/12/2026–02/01/2027 (crosses year-end!)
        for offset in 1...6 {
            let d = sun27.addingDays(offset)
            let cycleStart = WorkDate.defaultPayrollCycleStart(for: d)
            #expect(cycleStart == WorkDate(year: 2026, month: 12, day: 27))
            #expect(cycleStart.cycleEnd == WorkDate(year: 2027, month: 1, day: 2))
            #expect(cycleStart.suggestedPayday == WorkDate(year: 2027, month: 1, day: 3))
        }

        // Custom start Wednesday 23/12/2026 -> 23/12/2026–29/12/2026, payday 30/12/2026 (NEVER snapped to Monday!)
        let wed23 = WorkDate(year: 2026, month: 12, day: 23)
        #expect(wed23.cycleEnd == WorkDate(year: 2026, month: 12, day: 29))
        #expect(wed23.suggestedPayday == WorkDate(year: 2026, month: 12, day: 30))
        #expect(wed23.cycleDays().map(\.isoString) == [
            "2026-12-23", "2026-12-24", "2026-12-25", "2026-12-26", "2026-12-27", "2026-12-28", "2026-12-29"
        ])
    }

    @Test("All 8 owner-specified 1,000 VND daily rounding acceptance examples + historical 5,000 VND preservation")
    func dailyWageRounding1000VNDAndHistorical5000VNDPreservation() {
        let cases: [(minutes: Int, oldV1: Int, newV2: Int)] = [
            (240, 100_000, 100_000), // 4h
            (245, 105_000, 103_000), // 4h05p
            (270, 115_000, 113_000), // 4h30p
            (479, 200_000, 200_000), // 7h59p
            (480, 240_000, 240_000), // 8h
            (481, 245_000, 241_000), // 8h01p
            (485, 245_000, 243_000), // 8h05p
            (510, 255_000, 255_000), // 8h30p
        ]
        for c in cases {
            #expect(PayrollEngine.dailyWageVND(totalMinutes: c.minutes, rule: .v1Default) == c.oldV1)
            #expect(PayrollEngine.dailyWageVND(totalMinutes: c.minutes, rule: .v2Default) == c.newV2)
        }

        // Effective date boundary: 2026-12-19 uses 5,000đ; 2026-12-20 uses 1,000đ
        let rules = PayrollRule.defaultRules
        let ruleBefore = PayrollEngine.rule(for: WorkDate(year: 2026, month: 12, day: 19), rules: rules)
        let ruleOn = PayrollEngine.rule(for: WorkDate(year: 2026, month: 12, day: 20), rules: rules)
        #expect(ruleBefore.roundingStepVND == 5_000)
        #expect(ruleOn.roundingStepVND == 1_000)
        #expect(PayrollEngine.dailyWageVND(totalMinutes: 245, rule: ruleBefore) == 105_000)
        #expect(PayrollEngine.dailyWageVND(totalMinutes: 245, rule: ruleOn) == 103_000)
    }

    @Test("Overlapping cycles prevent duplicate payment via oldest-day-first allocation, partial payments, voids, stale guard & legacy Monday–Sunday preservation")
    func overlappingCyclesDuplicatePaymentPreventionAndLegacyPreservation() throws {
        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: makeVNDate(2026, 12, 20, 7, 0))
        let w = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1988, siteId: site.id).worker
        let eq = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL01", siteId: site.id)

        // Dec 21: 4h (100k), Dec 24: 4h30p (113k), Dec 26: 8h05p (243k), Dec 28: 4h (100k)
        let d21 = WorkDate(year: 2026, month: 12, day: 21)
        let d24 = WorkDate(year: 2026, month: 12, day: 24)
        let d26 = WorkDate(year: 2026, month: 12, day: 26)
        let d28 = WorkDate(year: 2026, month: 12, day: 28)
        let nowLate = makeVNDate(2026, 12, 29, 10, 0)

        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d21, startMinute: 450, endMinute: 690, equipmentId: eq.id, siteId: site.id, now: nowLate)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d24, startMinute: 450, endMinute: 720, equipmentId: eq.id, siteId: site.id, now: nowLate)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d26, startMinute: 450, endMinute: 935, equipmentId: eq.id, siteId: site.id, now: nowLate)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: d28, startMinute: 450, endMinute: 690, equipmentId: eq.id, siteId: site.id, now: nowLate)

        let cycle1Start = WorkDate(year: 2026, month: 12, day: 20) // 20/12 – 26/12 (100k + 113k + 243k = 456,000)
        let cycle2Start = WorkDate(year: 2026, month: 12, day: 23) // 23/12 – 29/12 (113k + 243k + 100k = 456,000, overlaps Dec 24 & 26!)

        let beforePay1 = PayrollEngine.weeklyPayroll(worker: w, weekStart: cycle1Start, sessions: db.sessions, payments: db.payments, rules: db.payrollRules, siteId: site.id)
        #expect(beforePay1.totalWageVND == 456_000)
        #expect(beforePay1.outstandingVND == 456_000)

        // 1. Stale expectedOutstandingVND guard MUST reject when amount disagrees!
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.recordPayment(
                in: &db, workerId: w.id, weekStart: cycle1Start, amountVND: 150_000,
                siteId: site.id, expectedOutstandingVND: 400_000, now: nowLate
            )
        }

        // 2. Partial payment of 150,000 VND in Cycle 1 allocates deterministically oldest-day-first:
        //    Dec 21 gets 100,000 (fully settled), Dec 24 gets 50,000 (63,000 left on Dec 24)
        let pPartial = try AttendanceService.recordPayment(
            in: &db, workerId: w.id, weekStart: cycle1Start, amountVND: 150_000,
            note: "Ứng tiền mặt", siteId: site.id, expectedOutstandingVND: 456_000, now: nowLate
        )
        #expect(pPartial.weekStart == cycle1Start) // NOT snapped to Monday!
        #expect(pPartial.effectiveCycleEnd == WorkDate(year: 2026, month: 12, day: 26))
        #expect(pPartial.allocations == [
            PaymentDayAllocation(workDate: d21, amountVND: 100_000),
            PaymentDayAllocation(workDate: d24, amountVND: 50_000)
        ])

        // Overlapping Cycle 2 (23/12–29/12) immediately sees Dec 24's 50,000 paid!
        let c2AfterPartial = PayrollEngine.weeklyPayroll(worker: w, weekStart: cycle2Start, sessions: db.sessions, payments: db.payments, rules: db.payrollRules, siteId: site.id)
        #expect(c2AfterPartial.totalWageVND == 456_000)
        #expect(c2AfterPartial.totalPaidVND == 50_000)
        #expect(c2AfterPartial.outstandingVND == 406_000)

        // 3. Pay remaining 306,000 VND in Cycle 1 (63k Dec 24 + 243k Dec 26)
        let pRest = try AttendanceService.recordPayment(
            in: &db, workerId: w.id, weekStart: cycle1Start, amountVND: 306_000,
            siteId: site.id, expectedOutstandingVND: 306_000, now: nowLate
        )
        #expect(pRest.allocations == [
            PaymentDayAllocation(workDate: d24, amountVND: 63_000),
            PaymentDayAllocation(workDate: d26, amountVND: 243_000)
        ])

        // Overlapping Cycle 2 now shows 356,000 ALREADY PAID (Dec 24 + Dec 26), leaving ONLY Dec 28 (100,000 VND)!
        let c2AfterFull1 = PayrollEngine.weeklyPayroll(worker: w, weekStart: cycle2Start, sessions: db.sessions, payments: db.payments, rules: db.payrollRules, siteId: site.id)
        #expect(c2AfterFull1.totalPaidVND == 356_000)
        #expect(c2AfterFull1.outstandingVND == 100_000)

        // Attempting to overpay Cycle 2 (> 100,000) is REJECTED!
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.recordPayment(in: &db, workerId: w.id, weekStart: cycle2Start, amountVND: 200_000, siteId: site.id, now: nowLate)
        }

        // 4. Voiding pRest restores 306,000 in Cycle 1 AND 306,000 in Cycle 2!
        try AttendanceService.voidPayment(in: &db, paymentId: pRest.id, reason: "Nhập nhầm", now: nowLate)
        let c1AfterVoid = PayrollEngine.weeklyPayroll(worker: w, weekStart: cycle1Start, sessions: db.sessions, payments: db.payments, rules: db.payrollRules, siteId: site.id)
        let c2AfterVoid = PayrollEngine.weeklyPayroll(worker: w, weekStart: cycle2Start, sessions: db.sessions, payments: db.payments, rules: db.payrollRules, siteId: site.id)
        #expect(c1AfterVoid.outstandingVND == 306_000)
        #expect(c2AfterVoid.outstandingVND == 406_000)

        // 5. Legacy historical Monday–Sunday unallocated payment is preserved untouched (no invented allocations)
        let histMon = WorkDate(year: 2026, month: 12, day: 14) // Mon 14/12 – Sun 20/12 (pre-v2.6.0)
        let histTue = WorkDate(year: 2026, month: 12, day: 15)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: histTue, startMinute: 450, endMinute: 695, equipmentId: eq.id, siteId: site.id, now: nowLate) // 4h05p on Dec 15 -> 105,000 (v1 5k rounding!)
        let legacyPay = PaymentRecord(
            workerId: w.id, weekStart: histMon, cycleEnd: nil, amountVND: 105_000,
            paidAt: makeVNDate(2026, 12, 19, 18, 0), note: "Lịch sử tuần cũ", allocations: nil
        )
        db.payments.append(legacyPay)
        #expect(legacyPay.allocations == nil)
        let histSummary = PayrollEngine.weeklyPayroll(worker: w, weekStart: histMon, sessions: db.sessions, payments: db.payments, rules: db.payrollRules, siteId: site.id)
        #expect(histSummary.totalWageVND == 105_000)
        #expect(histSummary.totalPaidVND == 105_000)
        #expect(histSummary.outstandingVND == 0)
    }

    @Test("Cash Payment Sheet builder & XLSX exporter: Vietnamese sort, duplicate disambiguation, conditional columns, print setup, formulas & zero privacy leakage")
    func cashPaymentSheetBuilderAndXLSXPrintReadyVerification() throws {
        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: makeVNDate(2026, 12, 20, 7, 0))
        let wDup1 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1985, siteId: site.id).worker
        let wDup2 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: nil, cccd: "001092012345", siteId: site.id).worker
        let wLong = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Thị Phương Thanh Huyền", birthYear: 1990, siteId: site.id).worker
        let eq = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL88", siteId: site.id)

        let cycleStart = WorkDate(year: 2026, month: 12, day: 20)
        let nowLate = makeVNDate(2026, 12, 26, 20, 0)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: wDup1.id, workDate: WorkDate(year: 2026, month: 12, day: 21), startMinute: 450, endMinute: 690, equipmentId: eq.id, siteId: site.id, now: nowLate) // 4h = 100k
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: wDup2.id, workDate: WorkDate(year: 2026, month: 12, day: 22), startMinute: 450, endMinute: 720, equipmentId: eq.id, siteId: site.id, now: nowLate) // 4h30p = 113k
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: wLong.id, workDate: WorkDate(year: 2026, month: 12, day: 23), startMinute: 450, endMinute: 935, equipmentId: eq.id, siteId: site.id, now: nowLate) // 8h05p = 243k

        let payrollsClean = db.workers.map {
            PayrollEngine.weeklyPayroll(worker: $0, weekStart: cycleStart, sessions: db.sessions, payments: db.payments, rules: db.payrollRules, siteId: site.id)
        }
        // Without prior payments -> hasPriorPayments = false (no Tổng lương / Đã trả columns)
        let sheetClean = CashPaymentSheetBuilder.build(payrolls: payrollsClean, siteName: site.name, cycleStart: cycleStart)
        #expect(sheetClean.hasPriorPayments == false)
        #expect(sheetClean.rows.count == 3)
        // Vietnamese personal-name sort: An (1985), An (CCCD), Huyền
        #expect(sheetClean.rows[0].displayName == "Nguyễn Văn An (1985)")
        #expect(sheetClean.rows[1].displayName == "Nguyễn Văn An (CCCD ••••••••2345)")
        #expect(sheetClean.rows[2].displayName == "Nguyễn Thị Phương Thanh Huyền") // Unique name -> NO disambiguation suffix!
        #expect(sheetClean.totalWageVND == 456_000)
        #expect(sheetClean.totalNetPayableVND == 456_000)

        // Add partial payment -> hasPriorPayments = true, totals reconcile
        _ = try AttendanceService.recordPayment(in: &db, workerId: wLong.id, weekStart: cycleStart, amountVND: 100_000, siteId: site.id, now: nowLate)
        let payrollsPartial = db.workers.map {
            PayrollEngine.weeklyPayroll(worker: $0, weekStart: cycleStart, sessions: db.sessions, payments: db.payments, rules: db.payrollRules, siteId: site.id)
        }
        let sheetPartial = CashPaymentSheetBuilder.build(payrolls: payrollsPartial, siteName: site.name, cycleStart: cycleStart)
        #expect(sheetPartial.hasPriorPayments == true)
        #expect(sheetPartial.totalWageVND == 456_000)
        #expect(sheetPartial.totalPaidVND == 100_000)
        #expect(sheetPartial.totalNetPayableVND == 356_000)

        // Exporting XLSX NEVER creates a payment & produces valid styled A4 landscape workbook without full CCCD or equipment!
        let paymentsBefore = db.payments.count
        let xlsx = CashPaymentSheetXLSXExporter.export(sheet: sheetPartial)
        #expect(db.payments.count == paymentsBefore)
        #expect(xlsx.count > 2000 && xlsx[0] == 0x50 && xlsx[1] == 0x4B)

        // Inspect actual decompressed ZIP XML entries via SimpleZIPReader
        let entries = try SimpleZIPReader.extractAll(from: xlsx)
        let rawText = entries.values.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
        #expect(rawText.contains("BẢNG THANH TOÁN TIỀN CÔNG"))
        #expect(rawText.contains("paperSize=\"9\""))
        #expect(rawText.contains("orientation=\"landscape\""))
        #expect(rawText.contains("_xlnm.Print_Titles"))
        #expect(rawText.contains("Ký nhận"))
        #expect(rawText.contains("Người lập bảng"))
        #expect(rawText.contains("Người chi tiền"))
        #expect(rawText.contains("<f>SUM("))
        #expect(!rawText.contains("001092012345")) // Full CCCD NEVER leaked!
        #expect(!rawText.contains("IL88")) // Equipment code NEVER on cash payment sheet!
    }
}
