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

    @Test("Monday–Sunday regular cycles, one-time 8-day transitional cycle (Dec 27–Jan 3), Monday payday default & custom 7-day cycles (v2.12.0)")
    func flexibleSevenDayCyclesAndSundayPaydayDefault() {
        // One-time 8-day transitional cycle: Sun 27/12/2026 .. Sun 03/01/2027, payday Mon 04/01/2027
        let sun27 = WorkDate(year: 2026, month: 12, day: 27)
        for offset in 0...8 {
            let d = sun27.addingDays(offset) // Dec 27 .. Jan 4 (Monday payday!)
            let defaultStart = WorkDate.defaultPayrollCycleStart(for: d)
            #expect(defaultStart == WorkDate(year: 2026, month: 12, day: 27))
            #expect(defaultStart.cycleEnd == WorkDate(year: 2027, month: 1, day: 3))
            #expect(defaultStart.suggestedPayday == WorkDate(year: 2027, month: 1, day: 4))
            #expect(defaultStart.cycleDays().count == 8)
            #expect(defaultStart.isTransitionalCycleStart == true)
        }

        // First regular Monday–Sunday cycle after transition: Mon 04/01/2027 .. Sun 10/01/2027 (Jan 3 NOT duplicated!)
        let tue05 = WorkDate(year: 2027, month: 1, day: 5)
        let regularStart = WorkDate.defaultPayrollCycleStart(for: tue05)
        #expect(regularStart == WorkDate(year: 2027, month: 1, day: 4))
        #expect(regularStart.cycleEnd == WorkDate(year: 2027, month: 1, day: 10))
        #expect(regularStart.suggestedPayday == WorkDate(year: 2027, month: 1, day: 11))
        #expect(regularStart.cycleDays().count == 7)
        #expect(!regularStart.cycleDays().contains(WorkDate(year: 2027, month: 1, day: 3)))

        // Opening Payroll on regular Monday 11/01/2027 defaults to completed cycle 04/01–10/01
        let mon11 = WorkDate(year: 2027, month: 1, day: 11)
        #expect(WorkDate.defaultPayrollCycleStart(for: mon11) == WorkDate(year: 2027, month: 1, day: 4))

        // Stepping across transitional boundary: Dec 20 <-> Dec 27 <-> Jan 4 <-> Jan 11
        #expect(WorkDate(year: 2026, month: 12, day: 20).nextPayrollCycleStart() == WorkDate(year: 2026, month: 12, day: 27))
        #expect(WorkDate(year: 2026, month: 12, day: 27).nextPayrollCycleStart() == WorkDate(year: 2027, month: 1, day: 4))
        #expect(WorkDate(year: 2027, month: 1, day: 4).previousPayrollCycleStart() == WorkDate(year: 2026, month: 12, day: 27))
        #expect(WorkDate(year: 2026, month: 12, day: 27).previousPayrollCycleStart() == WorkDate(year: 2026, month: 12, day: 20))

        // Custom start Wednesday 23/12/2026 -> 23/12/2026–29/12/2026, payday 30/12/2026 (NEVER snapped to Monday!)
        let wed23 = WorkDate(year: 2026, month: 12, day: 23)
        #expect(wed23.cycleEnd == WorkDate(year: 2026, month: 12, day: 29))
        #expect(wed23.suggestedPayday == WorkDate(year: 2026, month: 12, day: 30))
        #expect(wed23.cycleDays().map(\.isoString) == [
            "2026-12-23", "2026-12-24", "2026-12-25", "2026-12-26", "2026-12-27", "2026-12-28", "2026-12-29"
        ])
    }

    @Test("Universal 1,000 VND daily rounding across all historical, present & future dates + legacy backup/sync normalization")
    func universal1000VNDRoundingAndLegacyBackupNormalization() throws {
        let cases: [(minutes: Int, expectedVND: Int)] = [
            (60, 25_000),   // 1h
            (240, 100_000), // 4h
            (245, 103_000), // 4h05p
            (270, 113_000), // 4h30p
            (450, 188_000), // 7h30p
            (479, 200_000), // 7h59p
            (480, 240_000), // 8h
            (481, 241_000), // 8h01p
            (485, 243_000), // 8h05p
            (510, 255_000), // 8h30p
            (540, 270_000), // 9h
        ]
        for c in cases {
            #expect(PayrollEngine.dailyWageVND(totalMinutes: c.minutes, rule: .v1Default) == c.expectedVND)
            #expect(PayrollEngine.dailyWageVND(totalMinutes: c.minutes, rule: .v2Default) == c.expectedVND)
        }

        // Universal 1,000 VND applies BEFORE, ON, and AFTER 2026-12-20 — even when given a legacy 5,000đ built-in rule!
        var legacyV1 = PayrollRule.v1Default
        legacyV1.roundingStepVND = 5_000
        let legacyRules = [legacyV1, PayrollRule.v2Default]
        for date in [
            WorkDate(year: 2026, month: 12, day: 15),
            WorkDate(year: 2026, month: 12, day: 19),
            WorkDate(year: 2026, month: 12, day: 20),
            WorkDate(year: 2026, month: 12, day: 26),
            WorkDate(year: 2027, month: 1, day: 10)
        ] {
            let applied = PayrollEngine.rule(for: date, rules: legacyRules)
            #expect(applied.roundingStepVND == 1_000)
            #expect(PayrollEngine.dailyWageVND(totalMinutes: 245, rule: applied) == 103_000)
        }

        // Restoring a pre-v2.7.6 backup containing BOTH legacy built-in 5,000đ rule AND a custom 5,000đ rule
        // MUST pass SHA-256 checksum verification AND normalize ALL rules to universal 1,000 VND while preserving custom rates!
        let custom5k = PayrollRule(
            effectiveFrom: WorkDate(year: 2027, month: 2, day: 1),
            thresholdMinutes: 480,
            rateBelowThresholdVND: 28_000,
            rateAtOrAboveThresholdVND: 33_000,
            roundingStepVND: 5_000
        )
        let custom2k = PayrollRule(
            effectiveFrom: WorkDate(year: 2027, month: 3, day: 1),
            thresholdMinutes: 480,
            rateBelowThresholdVND: 25_000,
            rateAtOrAboveThresholdVND: 30_000,
            roundingStepVND: 2_000
        )
        // Direct calculation with custom non-1,000 rule STILL enforces 1,000 VND invariant!
        // 4h05p (245m) @ 28,000/h = 114,333.33 -> ceil to 1,000 = 115,000 (NOT 115,000 by coincidence; test 4h05p @ 25k = 103,000 not 105k or 104k!)
        #expect(PayrollEngine.dailyWageVND(totalMinutes: 245, rule: custom2k) == 103_000)
        #expect(PayrollEngine.dailyWageVND(totalMinutes: 270, rule: custom5k) == 126_000) // 270*28000/60 = 126,000 (exact 1k, would be 130,000 under 5k!)
        #expect(PayrollEngine.rule(for: WorkDate(year: 2027, month: 2, day: 15), rules: [legacyV1, PayrollRule.v2Default, custom5k]).roundingStepVND == 1_000)

        var preV275Snap = DatabaseSnapshot()
        preV275Snap.payrollRules = [legacyV1, PayrollRule.v2Default, custom5k, custom2k]
        let exportedPreV275 = try BackupManager.exportBackup(snapshot: preV275Snap)
        let restored = try BackupManager.restoreBackup(from: exportedPreV275)
        #expect(restored.snapshot.payrollRules.allSatisfy { $0.roundingStepVND == 1_000 })
        let restoredCustom = try #require(restored.snapshot.payrollRules.first(where: { $0.id == custom5k.id }))
        #expect(restoredCustom.rateBelowThresholdVND == 28_000)
        #expect(restoredCustom.rateAtOrAboveThresholdVND == 33_000)
        #expect(restoredCustom.roundingStepVND == 1_000)
        #expect(PayrollEngine.rule(for: WorkDate(year: 2026, month: 12, day: 15), rules: restored.snapshot.payrollRules).roundingStepVND == 1_000)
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

        // 5. Historical Monday–Sunday unallocated payment is preserved untouched under universal 1,000 VND rounding:
        //    4h05p on Dec 15 recalculates to 103,000 VND; actual 105,000 VND payment stays untouched -> -2,000 overpaidAdjustment (no auto-deduction!)
        let histMon = WorkDate(year: 2026, month: 12, day: 14) // Mon 14/12 – Sun 20/12 (pre-v2.6.0)
        let histTue = WorkDate(year: 2026, month: 12, day: 15)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: histTue, startMinute: 450, endMinute: 695, equipmentId: eq.id, siteId: site.id, now: nowLate) // 4h05p on Dec 15 -> 103,000 (universal 1k rounding)
        let legacyPay = PaymentRecord(
            workerId: w.id, weekStart: histMon, cycleEnd: nil, amountVND: 105_000,
            paidAt: makeVNDate(2026, 12, 19, 18, 0), note: "Lịch sử tuần cũ", allocations: nil
        )
        db.payments.append(legacyPay)
        #expect(legacyPay.allocations == nil)
        let histSummary = PayrollEngine.weeklyPayroll(worker: w, weekStart: histMon, sessions: db.sessions, payments: db.payments, rules: db.payrollRules, siteId: site.id)
        #expect(histSummary.totalWageVND == 103_000)
        #expect(histSummary.totalPaidVND == 105_000)
        #expect(histSummary.outstandingVND == -2_000)
        #expect(histSummary.status == .overpaidAdjustment)
        // Subsequent cycle (Dec 20–26) MUST NOT auto-deduct the historical 2,000 VND overpayment
        let nextCycleAfterHist = PayrollEngine.weeklyPayroll(worker: w, weekStart: cycle1Start, sessions: db.sessions, payments: db.payments, rules: db.payrollRules, siteId: site.id)
        #expect(nextCycleAfterHist.outstandingVND == 306_000)
    }

    @Test("Cash Payment Sheet builder & XLSX exporter: dedicated Năm sinh / CCCD column, Vietnamese sort, ordinary & prior-payment layouts, print setup, shifted formulas & zero privacy leakage")
    func cashPaymentSheetBuilderAndXLSXPrintReadyVerification() throws {
        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: makeVNDate(2026, 12, 20, 7, 0))
        // Cover all 5 identity variants + duplicate full names + long Vietnamese name
        let wYearOnly = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1985, siteId: site.id).worker
        let wCccdOnly = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: nil, cccd: "001092012345", siteId: site.id).worker
        let wBoth = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn Dũng", birthYear: 1985, cccd: "001085005678", siteId: site.id).worker
        let wNone = try AttendanceService.createWorker(in: &db, fullName: "Phạm Văn Em", birthYear: nil, cccd: nil, siteId: site.id).worker
        let wLong = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Thị Phương Thanh Huyền", birthYear: 1990, siteId: site.id).worker
        let eq = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL88", siteId: site.id)

        let cycleStart = WorkDate(year: 2026, month: 12, day: 20)
        let nowLate = makeVNDate(2026, 12, 26, 20, 0)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: wYearOnly.id, workDate: WorkDate(year: 2026, month: 12, day: 21), startMinute: 450, endMinute: 690, equipmentId: eq.id, siteId: site.id, now: nowLate) // 4h = 100k
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: wCccdOnly.id, workDate: WorkDate(year: 2026, month: 12, day: 22), startMinute: 450, endMinute: 720, equipmentId: eq.id, siteId: site.id, now: nowLate) // 4h30p = 113k
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: wBoth.id, workDate: WorkDate(year: 2026, month: 12, day: 23), startMinute: 450, endMinute: 690, equipmentId: eq.id, siteId: site.id, now: nowLate) // 4h = 100k
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: wNone.id, workDate: WorkDate(year: 2026, month: 12, day: 24), startMinute: 450, endMinute: 690, equipmentId: eq.id, siteId: site.id, now: nowLate) // 4h = 100k
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: wLong.id, workDate: WorkDate(year: 2026, month: 12, day: 25), startMinute: 450, endMinute: 935, equipmentId: eq.id, siteId: site.id, now: nowLate) // 8h05p = 243k

        let payrollsClean = db.workers.map {
            PayrollEngine.weeklyPayroll(worker: $0, weekStart: cycleStart, sessions: db.sessions, payments: db.payments, rules: db.payrollRules, siteId: site.id)
        }
        // Without prior payments -> hasPriorPayments = false (13 columns A..M)
        let sheetClean = CashPaymentSheetBuilder.build(payrolls: payrollsClean, siteName: site.name, cycleStart: cycleStart)
        #expect(sheetClean.hasPriorPayments == false)
        #expect(sheetClean.rows.count == 5)
        // Vietnamese personal-name sort: An (1985), An (CCCD), Dũng (both), Em (none), Huyền (long)
        // Official payment sheet (v2.12.3): dedicated `CCCD` column displays complete 12-digit CCCD or blank (NEVER birth year or "—")
        #expect(sheetClean.rows[0].displayName == "Nguyễn Văn An")
        #expect(sheetClean.rows[0].cccdDisplay == "")
        #expect(sheetClean.rows[1].displayName == "Nguyễn Văn An")
        #expect(sheetClean.rows[1].cccdDisplay == "001092012345")
        #expect(sheetClean.rows[2].displayName == "Lê Văn Dũng")
        #expect(sheetClean.rows[2].cccdDisplay == "001085005678")
        #expect(sheetClean.rows[3].displayName == "Phạm Văn Em")
        #expect(sheetClean.rows[3].cccdDisplay == "")
        #expect(sheetClean.rows[4].displayName == "Nguyễn Thị Phương Thanh Huyền")
        #expect(sheetClean.rows[4].cccdDisplay == "")
        #expect(sheetClean.totalWageVND == 656_000)
        #expect(sheetClean.totalNetPayableVND == 656_000)

        // Verify ordinary 13-col XLSX structure, shifted formulas, text-formatted CCCD cells & Print_Area
        let xlsxClean = CashPaymentSheetXLSXExporter.export(sheet: sheetClean)
        let cleanEntries = try SimpleZIPReader.extractAll(from: xlsxClean)
        let cleanSheetXML = String(decoding: cleanEntries["xl/worksheets/sheet1.xml"]!, as: UTF8.self)
        let cleanStylesXML = String(decoding: cleanEntries["xl/styles.xml"]!, as: UTF8.self)
        let cleanWorkbookXML = String(decoding: cleanEntries["xl/workbook.xml"]!, as: UTF8.self)
        #expect(cleanSheetXML.contains("r=\"A5\"") && cleanSheetXML.contains(">STT<"))
        #expect(cleanSheetXML.contains("r=\"B5\"") && cleanSheetXML.contains(">Họ và tên<"))
        #expect(cleanSheetXML.contains("r=\"C5\"") && cleanSheetXML.contains(">CCCD<"))
        #expect(!cleanSheetXML.contains("Năm sinh / CCCD"))
        #expect(cleanSheetXML.contains("r=\"K5\"") && cleanSheetXML.contains(">Tổng giờ<"))
        #expect(cleanSheetXML.contains("r=\"L5\"") && cleanSheetXML.contains(">Thực nhận<"))
        #expect(cleanSheetXML.contains("r=\"M5\"") && cleanSheetXML.contains(">Ký nhận<"))
        #expect(cleanSheetXML.contains("<f>SUM(D6:J6)</f>"))
        #expect(cleanSheetXML.contains("<f>SUM(K6:K10)</f>"))
        #expect(cleanSheetXML.contains("<f>SUM(L6:L10)</f>"))
        #expect(cleanSheetXML.contains("ref=\"A11:J11\""))
        #expect(cleanWorkbookXML.contains("_xlnm.Print_Area") && cleanWorkbookXML.contains("$M$"))
        #expect(cleanWorkbookXML.contains("_xlnm.Print_Titles"))
        #expect(cleanStylesXML.contains("numFmtId=\"49\""))
        #expect(cleanSheetXML.contains("<c r=\"C7\" s=\"18\" t=\"inlineStr\"><is><t>001092012345</t></is></c>"))
        #expect(cleanSheetXML.contains("<c r=\"C8\" s=\"18\" t=\"inlineStr\"><is><t>001085005678</t></is></c>"))
        #expect(cleanSheetXML.contains("<c r=\"C6\" s=\"18\"/>"))
        #expect(cleanSheetXML.contains("<c r=\"C9\" s=\"18\"/>"))
        #expect(!cleanSheetXML.contains(">1985<") && !cleanSheetXML.contains(">1990<"))

        // Add partial payment -> hasPriorPayments = true (15 columns A..O), totals reconcile
        _ = try AttendanceService.recordPayment(in: &db, workerId: wLong.id, weekStart: cycleStart, amountVND: 100_000, siteId: site.id, now: nowLate)
        let payrollsPartial = db.workers.map {
            PayrollEngine.weeklyPayroll(worker: $0, weekStart: cycleStart, sessions: db.sessions, payments: db.payments, rules: db.payrollRules, siteId: site.id)
        }
        let sheetPartial = CashPaymentSheetBuilder.build(payrolls: payrollsPartial, siteName: site.name, cycleStart: cycleStart)
        #expect(sheetPartial.hasPriorPayments == true)
        #expect(sheetPartial.totalWageVND == 656_000)
        #expect(sheetPartial.totalPaidVND == 100_000)
        #expect(sheetPartial.totalNetPayableVND == 556_000)

        // Exporting XLSX NEVER creates a payment & produces valid styled A4 landscape workbook without full CCCD or equipment!
        let paymentsBefore = db.payments.count
        let xlsx = CashPaymentSheetXLSXExporter.export(sheet: sheetPartial)
        #expect(db.payments.count == paymentsBefore)
        #expect(xlsx.count > 2000 && xlsx[0] == 0x50 && xlsx[1] == 0x4B)

        // Inspect actual decompressed ZIP XML entries via SimpleZIPReader
        let entries = try SimpleZIPReader.extractAll(from: xlsx)
        let rawText = entries.values.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
        #expect(rawText.contains("BẢNG THANH TOÁN TIỀN CÔNG"))
        #expect(rawText.contains(">CCCD<"))
        #expect(!rawText.contains("Năm sinh / CCCD"))
        #expect(rawText.contains("r=\"L5\"") && rawText.contains(">Tổng lương<"))
        #expect(rawText.contains("r=\"M5\"") && rawText.contains(">Đã trả<"))
        #expect(rawText.contains("r=\"N5\"") && rawText.contains(">Thực nhận<"))
        #expect(rawText.contains("r=\"O5\"") && rawText.contains(">Ký nhận<"))
        #expect(rawText.contains("<f>SUM(D6:J6)</f>"))
        #expect(rawText.contains("<f>SUM(K6:K10)</f>"))
        #expect(rawText.contains("<f>SUM(L6:L10)</f>"))
        #expect(rawText.contains("<f>SUM(M6:M10)</f>"))
        #expect(rawText.contains("<f>SUM(N6:N10)</f>"))
        #expect(rawText.contains("paperSize=\"9\""))
        #expect(rawText.contains("orientation=\"landscape\""))
        #expect(rawText.contains("_xlnm.Print_Area") && rawText.contains("$O$"))
        #expect(rawText.contains("_xlnm.Print_Titles"))
        #expect(rawText.contains("Ký nhận"))
        #expect(rawText.contains("Người lập bảng"))
        #expect(rawText.contains("Người chi tiền"))
        #expect(rawText.contains("001092012345")) // Official payment sheet includes full leading-zero CCCD (v2.12.3)
        #expect(rawText.contains("001085005678"))
        #expect(!rawText.contains("IL88")) // Equipment code NEVER on cash payment sheet!
    }

    @Test("v2.6.1 Build 25: Actual Swift single & bulk payment expectedOutstandingVND persists across restart, serializes on wire JSON, and surfaces stale-balance conflicts")
    func swiftPaymentConfirmationGuardPersistenceWirePayloadAndStaleConflict() throws {
        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: makeVNDate(2026, 12, 20, 7, 0))
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1986, siteId: site.id).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị Bình", birthYear: 1990, siteId: site.id).worker
        let eq = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL12", siteId: site.id)
        let d23 = WorkDate(year: 2026, month: 12, day: 23)
        let d24 = WorkDate(year: 2026, month: 12, day: 24)
        let cycleStart = WorkDate(year: 2026, month: 12, day: 20)
        let nowPay = makeVNDate(2026, 12, 26, 10, 0)

        // w1: Dec 23 4h (100k) + Dec 24 4h (100k) = 200k; w2: Dec 23 4h30p (113k)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w1.id, workDate: d23, startMinute: 450, endMinute: 690, equipmentId: eq.id, siteId: site.id, now: nowPay)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w1.id, workDate: d24, startMinute: 450, endMinute: 690, equipmentId: eq.id, siteId: site.id, now: nowPay)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w2.id, workDate: d23, startMinute: 450, endMinute: 720, equipmentId: eq.id, siteId: site.id, now: nowPay)
        db.pendingMutations.removeAll()

        // 1. Single partial payment for w1 (100k out of 200k) while offline
        let singlePay = try AttendanceService.recordPayment(
            in: &db, workerId: w1.id, weekStart: cycleStart, amountVND: 100_000,
            note: "Tiền mặt lần 1", siteId: site.id, expectedOutstandingVND: 200_000, now: nowPay
        )
        // Confirm transient expectedOutstandingVND lives on PendingMutation (durable outbox), NOT permanent PaymentRecord!
        let mut1 = try #require(db.pendingMutations.first(where: { $0.entity == .payment && $0.entityId == singlePay.id }))
        #expect(mut1.expectedOutstandingVND == 200_000)

        // 2. Bulk pay w2 (113k) while offline
        let bulkRes = AttendanceService.bulkPayOutstanding(
            in: &db, workerIds: [w2.id], weekStart: cycleStart,
            siteId: site.id, expectedAmountsByWorker: [w2.id: 113_000], note: "Trả hàng loạt", now: nowPay
        )
        #expect(bulkRes.succeededWorkerIds == [w2.id])
        let bulkPay = try #require(db.payments.first(where: { $0.workerId == w2.id }))
        let mut2 = try #require(db.pendingMutations.first(where: { $0.entity == .payment && $0.entityId == bulkPay.id }))
        #expect(mut2.expectedOutstandingVND == 113_000)

        // 3. Simulate app close & restart via LocalDatabaseStore persistence!
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-b25-guard-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = LocalDatabaseStore(directoryURL: tmpDir)
        try store.save(db)
        var restarted = try store.load()

        // Even if an extra local attendance session is added before sync, the ORIGINAL expectedOutstandingVND MUST NOT be recomputed or overwritten!
        _ = try AttendanceService.upsertStructuredSession(in: &restarted, workerId: w1.id, workDate: WorkDate(year: 2026, month: 12, day: 25), startMinute: 450, endMinute: 690, equipmentId: eq.id, siteId: site.id, now: nowPay)
        let batch = SelfHostedSyncEngine.prepareSyncBatch(from: restarted, deviceId: "iphone-b25-test")
        let paymentOps = batch.operations.filter { $0.entity == .payment }
        #expect(paymentOps.count == 2)

        // Inspect ACTUAL Swift-encoded SyncPushRequest JSON wire bytes!
        let pushData = try SelfHostedJSONCodec.makeEncoder().encode(SyncPushRequest(deviceId: batch.deviceId, operations: paymentOps))
        let pushObj = try #require(try JSONSerialization.jsonObject(with: pushData) as? [String: Any])
        let rawOps = try #require(pushObj["operations"] as? [[String: Any]])
        let rawOp1 = try #require(rawOps.first(where: { ($0["entityId"] as? String)?.uppercased() == singlePay.id.uuidString.uppercased() }))
        let rawPay1 = try #require((rawOp1["payload"] as? [String: Any])?["payment"] as? [String: Any])
        #expect(rawPay1["expectedOutstandingVND"] as? Int == 200_000)
        #expect((rawPay1["allocations"] as? [[String: Any]])?.count == 1)

        let rawOp2 = try #require(rawOps.first(where: { ($0["entityId"] as? String)?.uppercased() == bulkPay.id.uuidString.uppercased() }))
        let rawPay2 = try #require((rawOp2["payload"] as? [String: Any])?["payment"] as? [String: Any])
        #expect(rawPay2["expectedOutstandingVND"] as? Int == 113_000)

        // 4. Simulate server response: w1's stale payment is REJECTED (Web already paid 50k on Dec 23), while w2's bulk payment SUCCEEDS!
        let op1 = try #require(paymentOps.first(where: { $0.entityId == singlePay.id }))
        let op2 = try #require(paymentOps.first(where: { $0.entityId == bulkPay.id }))
        let pushResp = SyncPushResponse(
            results: [
                SyncPushOperationResult(
                    operationId: op1.operationId,
                    entity: .payment,
                    entityId: singlePay.id,
                    status: .conflict,
                    conflictKind: .businessRuleCrossRecord,
                    conflictingEntityId: nil,
                    serverRevision: 0,
                    conflictingServerRevision: nil,
                    seq: nil,
                    reason: "Số tiền còn phải trả trên máy chủ đã thay đổi (150.000đ thay vì 200.000đ). Vui lòng tải lại bảng lương và đối soát trước khi xác nhận.",
                    serverPayload: nil
                ),
                SyncPushOperationResult(
                    operationId: op2.operationId,
                    entity: .payment,
                    entityId: bulkPay.id,
                    status: .applied,
                    conflictKind: nil,
                    conflictingEntityId: nil,
                    serverRevision: 1,
                    conflictingServerRevision: nil,
                    seq: 10,
                    reason: nil,
                    serverPayload: nil
                )
            ],
            latestSeq: 10,
            serverTime: nowPay
        )
        let pullResp = SyncPullResponse(
            fullSnapshot: false,
            snapshot: nil,
            changes: [],
            shiftSchedules: nil,
            siteOwnershipBackfill: nil,
            latestSeq: 10,
            serverTime: nowPay
        )
        let outcome = SelfHostedSyncEngine.mergeSyncResults(into: &restarted, batch: batch, pushResponse: pushResp, pullResponse: pullResp, now: nowPay)

        #expect(outcome.pushedApplied == 1)
        #expect(outcome.conflictsDetected == 1)
        // Successful bulk payment w2 cleared outbox & preserved allocations
        #expect(!restarted.pendingMutations.contains(where: { $0.entity == .payment && $0.entityId == bulkPay.id }))
        #expect(restarted.payments.first(where: { $0.id == bulkPay.id })?.allocations == [PaymentDayAllocation(workDate: d23, amountVND: 113_000)])
        // Rejected stale payment w1 is NEVER marked synced — visible conflict preserves operator's original amount & expected balance!
        let conflict = try #require(restarted.conflicts.first(where: { $0.entity == .payment && $0.entityId == singlePay.id }))
        #expect(conflict.title.contains("150.000"))
        #expect(conflict.localDescription.contains("100.000"))
        #expect(conflict.localDescription.contains("200.000"))
        #expect(conflict.localPayloadJSON.contains("\"expectedOutstandingVND\":200000"))
        #expect(restarted.payments.contains(where: { $0.id == singlePay.id }))

        // Resolving via discardLocal removes the invalid local payment while preserving recovery JSON in auditLog
        try SelfHostedSyncEngine.resolveConflict(in: &restarted, conflictId: conflict.id, choice: .discardLocal, now: nowPay)
        #expect(!restarted.payments.contains(where: { $0.id == singlePay.id }))
        #expect(restarted.auditLog.contains(where: { $0.entityId == singlePay.id.uuidString && ($0.beforeJSON?.contains("expectedOutstandingVND") ?? false) }))
    }

    @Test("v2.6.1 Build 25 Live E2E (when IL_LIVE_PAYMENT_TEST_URL is set): real Swift SyncEngine <-> real Fastify+SQLite server payment guards & stale conflict")
    func liveSwiftToRealFastifyPaymentIntegrityE2E() async throws {
        guard let urlStr = ProcessInfo.processInfo.environment["IL_LIVE_PAYMENT_TEST_URL"],
              let token = ProcessInfo.processInfo.environment["IL_LIVE_PAYMENT_TOKEN"],
              let baseURL = URL(string: urlStr) else {
            return
        }
        struct StaticTokenProvider: BearerTokenProvider {
            let token: String
            func currentBearerToken() async throws -> String { token }
        }
        let api = SelfHostedAPIClient(baseURL: baseURL, tokenProvider: StaticTokenProvider(token: token))
        let engine = SelfHostedSyncEngine(api: api)

        // Device A seeds Site, Equipment, Worker A (Dec 23 100k + Dec 24 100k = 200k) and Worker B (Dec 23 113k)
        var dbA = DatabaseSnapshot()
        let now = makeVNDate(2026, 12, 26, 10, 0)
        let site = AttendanceService.ensureDefaultSite(in: &dbA, preferredName: "Trịnh Xá", now: now)
        let eq = try AttendanceService.findOrCreateEquipment(in: &dbA, code: "IL25", siteId: site.id, now: now)
        let wA = try AttendanceService.createWorker(in: &dbA, fullName: "Nguyễn Văn An", birthYear: 1988, siteId: site.id, now: now).worker
        let wB = try AttendanceService.createWorker(in: &dbA, fullName: "Trần Thị Bình", birthYear: 1991, siteId: site.id, now: now).worker
        let d23 = WorkDate(year: 2026, month: 12, day: 23)
        let d24 = WorkDate(year: 2026, month: 12, day: 24)
        let cycleStart = WorkDate(year: 2026, month: 12, day: 20)
        _ = try AttendanceService.upsertStructuredSession(in: &dbA, workerId: wA.id, workDate: d23, startMinute: 450, endMinute: 690, equipmentId: eq.id, siteId: site.id, now: now)
        _ = try AttendanceService.upsertStructuredSession(in: &dbA, workerId: wA.id, workDate: d24, startMinute: 450, endMinute: 690, equipmentId: eq.id, siteId: site.id, now: now)
        _ = try AttendanceService.upsertStructuredSession(in: &dbA, workerId: wB.id, workDate: d23, startMinute: 450, endMinute: 720, equipmentId: eq.id, siteId: site.id, now: now)

        let seedOutcome = try await engine.synchronize(db: &dbA, deviceId: "iphone-live-a", now: now)
        #expect(seedOutcome.conflictsDetected == 0, "Seed conflicts: \(dbA.conflicts.map { "\($0.entity.rawValue): \($0.title)" })")

        // Device B pulls full state (so both devices start with Worker A = 200k unpaid)
        var dbB = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &dbB, deviceId: "iphone-live-b", now: now)
        #expect(dbB.workers.count == 2)

        // Device A records & syncs legitimate 50k partial payment (Dec 23) + bulk pays wB (113k)
        let payA = try AttendanceService.recordPayment(in: &dbA, workerId: wA.id, weekStart: cycleStart, amountVND: 50_000, note: "Trả trước 50k", siteId: site.id, expectedOutstandingVND: 200_000, now: now)
        let bulkB = AttendanceService.bulkPayOutstanding(in: &dbA, workerIds: [wB.id], weekStart: cycleStart, siteId: site.id, expectedAmountsByWorker: [wB.id: 113_000], note: "Trả hàng loạt", now: now)
        #expect(bulkB.succeededWorkerIds == [wB.id])
        let syncA = try await engine.synchronize(db: &dbA, deviceId: "iphone-live-a", now: now)
        #expect(syncA.pushedApplied == 2 && syncA.conflictsDetected == 0)

        // Outdated offline Device B (still thinking wA owes 200k!) records 100k allocated to Dec 23, restarts from disk, and syncs!
        let stalePayB = try AttendanceService.recordPayment(in: &dbB, workerId: wA.id, weekStart: cycleStart, amountVND: 100_000, note: "Offline 100k", siteId: site.id, expectedOutstandingVND: 200_000, now: now)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-b25-live-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let storeB = LocalDatabaseStore(directoryURL: tmpDir)
        try storeB.save(dbB)
        var restartedB = try storeB.load()

        let syncB = try await engine.synchronize(db: &restartedB, deviceId: "iphone-live-b", now: now)
        #expect(syncB.pushedApplied == 0)
        #expect(syncB.conflictsDetected == 1)
        let conflict = try #require(restartedB.conflicts.first(where: { $0.entity == .payment && $0.entityId == stalePayB.id }))
        #expect(conflict.title.contains("150.000") || conflict.title.contains("2026-12-23"))
        #expect(conflict.localDescription.contains("100.000"))
        #expect(conflict.localDescription.contains("200.000"))
        // Server still holds ONLY payA + wB bulk payment (ZERO duplicate/corrupted Dec 23 payment!)
        #expect(restartedB.payments.contains(where: { $0.id == payA.id }))
    }

    @Test("v2.6.2 Build 26: Live cumulative wage estimation matches all 7 examples, 7h59/8h/8h01 boundary, invalid/future/historical clamping & leaves official payroll untouched")
    func liveCumulativeWageEstimateAndOfficialPayrollSeparation() throws {
        let day = WorkDate(year: 2026, month: 12, day: 26)
        let rule = PayrollRule.v2Default

        // All 7 owner acceptance examples (single & multi-session cumulative totals):
        // 4h = 100k, 6h15p = 157k, 7h30p = 188k, 7h59p = 200k, 8h = 240k, 8h01p = 241k, 9h = 270k
        let cases: [(completed: Int, activeStart: Int, nowH: Int, nowM: Int, expectedMins: Int, expectedWage: Int, expected8h: Bool)] = [
            (0,   8 * 60, 12, 0,  240, 100_000, false), // 4h
            (240, 13 * 60, 15, 15, 375, 157_000, false), // 4h + 2h15p = 6h15p -> 157,000
            (240, 13 * 60, 16, 30, 450, 188_000, false), // 7h30p -> 188,000
            (240, 13 * 60, 16, 59, 479, 200_000, false), // 7h59p -> 200,000 (below 8h)
            (240, 13 * 60, 17, 0,  480, 240_000, true),  // 8h -> 240,000 + lightning!
            (240, 13 * 60, 17, 1,  481, 241_000, true),  // 8h01p -> 241,000 + lightning!
            (240, 13 * 60, 18, 0,  540, 270_000, true),  // 9h -> 270,000 + lightning!
        ]
        for c in cases {
            let est = PayrollEngine.liveDailyEstimate(
                completedMinutes: c.completed,
                activeStartMinute: c.activeStart,
                workDate: day,
                rule: rule,
                now: makeVNDate(2026, 12, 26, c.nowH, c.nowM)
            )
            #expect(est.cumulativeMinutes == c.expectedMins)
            #expect(est.estimatedWageVND == c.expectedWage)
            #expect(est.reachedThreshold == c.expected8h)
        }

        // Invalid & future active timestamps clamp safely to 0 active minutes
        let futureEst = PayrollEngine.liveDailyEstimate(
            completedMinutes: 240, activeStartMinute: 15 * 60, workDate: day, rule: rule, now: makeVNDate(2026, 12, 26, 14, 0)
        )
        #expect(futureEst.activeElapsedMinutes == 0 && futureEst.cumulativeMinutes == 240 && futureEst.estimatedWageVND == 100_000)

        let invalidEst = PayrollEngine.liveDailyEstimate(
            completedMinutes: 0, activeStartMinute: -10, workDate: day, rule: rule, now: makeVNDate(2026, 12, 26, 14, 0)
        )
        #expect(invalidEst.activeElapsedMinutes == 0 && invalidEst.estimatedWageVND == 0)

        // Historical unclosed active session (from Dec 23 while today is Dec 26) clamps safely to midnight of Dec 23 (1440 - 13*60 = 660m, NOT 72 hours!)
        let historicalEst = PayrollEngine.liveDailyEstimate(
            completedMinutes: 0,
            activeStartMinute: 13 * 60,
            workDate: WorkDate(year: 2026, month: 12, day: 23),
            rule: rule,
            now: makeVNDate(2026, 12, 26, 14, 0)
        )
        #expect(historicalEst.activeElapsedMinutes == 660 && historicalEst.estimatedWageVND == 330_000)

        // Official daily/weekly payroll & cash payment sheet remain strictly based on completed payable sessions ONLY!
        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: makeVNDate(2026, 12, 26, 7, 0))
        let w = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1990, siteId: site.id).worker
        let eq = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL01", siteId: site.id)
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: w.id, workDate: day, startMinute: 7 * 60, endMinute: 11 * 60, equipmentId: eq.id, siteId: site.id, now: makeVNDate(2026, 12, 26, 11, 5))
        _ = try AttendanceService.startRealTimeSession(in: &db, workerId: w.id, equipmentId: eq.id, siteId: site.id, startTime: makeVNDate(2026, 12, 26, 13, 0), now: makeVNDate(2026, 12, 26, 13, 5))

        let officialDay = PayrollEngine.dailySiteSummary(workerId: w.id, date: day, siteId: site.id, allSessions: db.sessions, rules: db.payrollRules)
        #expect(officialDay.totalCompletedMinutes == 240)
        #expect(officialDay.dailyWageVND == 100_000) // Still 100k official while live estimate at 15:15 is ~157k!
        let weekly = PayrollEngine.weeklyPayroll(worker: w, weekStart: WorkDate(year: 2026, month: 12, day: 20), sessions: db.sessions, payments: db.payments, rules: db.payrollRules, siteId: site.id)
        #expect(weekly.totalWageVND == 100_000 && weekly.outstandingVND == 100_000)
    }

    @Test("v2.6.3 Build 27: Future-start override validation, progression, immediate custody, offline restart persistence, bulk/edit/checkout safety & 2h30p formatting")
    func futureStartOverrideDomainPersistenceAndWireSafety() throws {
        let day = WorkDate(year: 2026, month: 12, day: 26)
        let tomorrow = day.addingDays(1)
        let rule = PayrollRule.v2Default
        let t1359 = makeVNDate(2026, 12, 26, 13, 59)
        let t1400 = makeVNDate(2026, 12, 26, 14, 0)
        let t1401 = makeVNDate(2026, 12, 26, 14, 1)
        let t1430 = makeVNDate(2026, 12, 26, 14, 30)

        // 1. Consistent card duration formatting (`2h30p`, `0p`, `54p`, `4h54p`)
        #expect(MinuteFormatter.formatLiveElapsed(0) == "0p")
        #expect(MinuteFormatter.formatLiveElapsed(54) == "54p")
        #expect(MinuteFormatter.formatLiveElapsed(150) == "2h30p")
        #expect(MinuteFormatter.formatLiveElapsed(294) == "4h54p")

        // 2. Future-start live progression table (start = 14:00, no prior completed sessions)
        let progCases: [(Date, Int, Int)] = [
            (t1359, 0, 0),
            (t1400, 0, 0),
            (t1401, 1, 1_000),
            (t1430, 30, 13_000)
        ]
        for (now, expMins, expWage) in progCases {
            let est = PayrollEngine.liveDailyEstimate(completedMinutes: 0, activeStartMinute: 14 * 60, workDate: day, rule: rule, now: now)
            #expect(est.activeElapsedMinutes == expMins)
            #expect(est.cumulativeMinutes == expMins)
            #expect(est.estimatedWageVND == expWage)
        }
        // With earlier 4h completed session: 13:59 -> 4h (100k), 14:30 -> 4h30p (113k)
        let withPrior = PayrollEngine.liveDailyEstimate(completedMinutes: 240, activeStartMinute: 14 * 60, workDate: day, rule: rule, now: t1430)
        #expect(withPrior.cumulativeMinutes == 270 && withPrior.estimatedWageVND == 113_000)

        // 3. Domain validation & approval rules
        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: t1359)
        let wA = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1990, siteId: site.id, now: t1359).worker
        let wB = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị Bình", birthYear: 1988, siteId: site.id, now: t1359).worker
        let wC = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn Cường", birthYear: 1992, siteId: site.id, now: t1359).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL75", siteId: site.id, now: t1359)
        let eq2 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL76", siteId: site.id, now: t1359)
        let eq3 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL77", siteId: site.id, now: t1359)

        // Unapproved 14:00 at 13:59 MUST be rejected
        #expect(throws: Error.self) {
            _ = try AttendanceService.startRealTimeSession(in: &db, workerId: wA.id, equipmentId: eq1.id, siteId: site.id, startTime: t1400, allowFutureStartToday: false, now: t1359)
        }
        // Future calendar date MUST remain rejected even with allowFutureStartToday = true
        #expect(throws: Error.self) {
            _ = try AttendanceService.startRealTimeSession(in: &db, workerId: wA.id, equipmentId: eq1.id, siteId: site.id, startTime: tomorrow.toStartOfDayDate().addingTimeInterval(8 * 3600), allowFutureStartToday: true, now: t1359)
        }
        // Missing equipment MUST remain blocked even with allowFutureStartToday = true
        #expect(throws: Error.self) {
            _ = try AttendanceService.startRealTimeSession(in: &db, workerId: wA.id, equipmentId: nil, siteId: site.id, startTime: t1400, allowFutureStartToday: true, now: t1359)
        }
        // Future range WITHOUT allowFutureStartToday MUST remain blocked!
        #expect(throws: Error.self) {
            _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: wA.id, workDate: day, startMinute: 14 * 60, endMinute: 14 * 60 + 30, equipmentId: eq1.id, siteId: site.id, allowFutureStartToday: false, now: t1359)
        }
        // Future range WITH allowFutureStartToday = true (v2.11.7) creates a scheduled `.active` session (NOT completed, 0 premature wages!)
        var dbFutureRangeCheck = db
        let scheduledFutureRange = try AttendanceService.upsertStructuredSession(in: &dbFutureRangeCheck, workerId: wA.id, workDate: day, startMinute: 14 * 60, endMinute: 14 * 60 + 30, equipmentId: eq1.id, siteId: site.id, allowFutureStartToday: true, now: t1359)
        #expect(scheduledFutureRange.count == 1)
        #expect(scheduledFutureRange[0].state == .active)
        #expect(scheduledFutureRange[0].endMinute == nil)
        #expect(scheduledFutureRange[0].scheduledEndMinute == 14 * 60 + 30)
        #expect(PayrollEngine.dailySiteSummary(workerId: wA.id, date: day, siteId: site.id, allSessions: dbFutureRangeCheck.sessions, rules: dbFutureRangeCheck.payrollRules).totalCompletedMinutes == 0)

        // Explicitly approved 14:00 at 13:59 SUCCEEDS, records exact 14:00 start, immediate custody at 13:59, zero official wages!
        let approvedSession = try AttendanceService.startRealTimeSession(
            in: &db,
            workerId: wA.id,
            equipmentId: eq1.id,
            siteId: site.id,
            startTime: t1400,
            allowFutureStartToday: true,
            now: t1359
        )
        #expect(approvedSession.startMinute == 14 * 60)
        #expect(approvedSession.endMinute == nil && approvedSession.state == .active)
        let assign = try #require(db.equipmentAssignments.first { $0.sessionId == approvedSession.id })
        #expect(assign.returnedAt == nil)
        #expect(assign.assignedAt == t1359) // Immediate custody recorded when saved!

        // Equipment is immediately unavailable to other active workers
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.startRealTimeSession(in: &db, workerId: wB.id, equipmentId: eq1.id, siteId: site.id, startTime: t1359, now: t1359)
        }
        // Zero premature official payable wage
        let officialDay = PayrollEngine.dailySiteSummary(workerId: wA.id, date: day, siteId: site.id, allSessions: db.sessions, rules: db.payrollRules)
        #expect(officialDay.totalCompletedMinutes == 0 && officialDay.dailyWageVND == 0)

        // Worker overlap remains blocked even with allowFutureStartToday = true
        _ = try AttendanceService.upsertStructuredSession(in: &db, workerId: wB.id, workDate: day, startMinute: 8 * 60, endMinute: 11 * 60, equipmentId: eq2.id, siteId: site.id, now: t1359)
        #expect(throws: Error.self) {
            _ = try AttendanceService.startRealTimeSession(in: &db, workerId: wB.id, equipmentId: eq2.id, siteId: site.id, startTime: makeVNDate(2026, 12, 26, 10, 0), allowFutureStartToday: true, now: t1359)
        }

        // Checkout BEFORE 14:00 MUST fail (cannot create negative interval!)
        #expect(throws: Error.self) {
            _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: approvedSession.id, endTime: t1359, now: t1359)
        }

        // 4. Offline persistence & app restart preserve `allowFutureStartToday == true` on PendingMutation and wire JSON
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-b27-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = LocalDatabaseStore(directoryURL: tempDir)
        try store.save(db)
        let reloaded = try store.load()
        let pendingMut = try #require(reloaded.pendingMutations.first { $0.entity == .session && $0.entityId == approvedSession.id })
        #expect(pendingMut.allowFutureStartToday == true)

        let batch = SelfHostedSyncEngine.prepareSyncBatch(from: reloaded, deviceId: "DEV-B27")
        let sessionOp = try #require(batch.operations.first { $0.entity == .session && $0.entityId == approvedSession.id })
        #expect(sessionOp.payload.sessionAllowFutureStartToday == true)
        let wireJSON = String(data: try SelfHostedJSONCodec.makeEncoder().encode(sessionOp), encoding: .utf8) ?? ""
        #expect(wireJSON.contains("\"allowFutureStartToday\":true"))

        // 5. Bulk check-in with approved future start (shared + individual override) succeeds
        let bulkRes = AttendanceService.bulkRecordAttendance(
            in: &db,
            workerIds: [wB.id, wC.id],
            workDate: day,
            equipmentByWorker: [wB.id: eq2.id, wC.id: eq3.id],
            siteId: site.id,
            startMinute: 14 * 60,
            startMinuteByWorker: [wC.id: 14 * 60 + 15],
            allowFutureStartToday: true,
            now: t1359
        )
        #expect(bulkRes.failures.isEmpty && bulkRes.succeededWorkerIds.count == 2)

        // 6. Existing session edit (updating approved future start from 14:00 to 14:10) succeeds with approval and rejects without
        #expect(throws: Error.self) {
            _ = try AttendanceService.upsertStructuredSession(in: &db, sessionId: approvedSession.id, workerId: wA.id, workDate: day, startMinute: 14 * 60 + 10, endMinute: nil, equipmentId: eq1.id, siteId: site.id, allowFutureStartToday: false, now: t1359)
        }
        let edited = try AttendanceService.upsertStructuredSession(in: &db, sessionId: approvedSession.id, workerId: wA.id, workDate: day, startMinute: 14 * 60 + 10, endMinute: nil, equipmentId: eq1.id, siteId: site.id, allowFutureStartToday: true, now: t1359)
        #expect(edited.first?.startMinute == 14 * 60 + 10)

        // 7. Valid checkout after 14:10 (at 14:30) succeeds and immediately releases equipment custody
        let ended = try AttendanceService.endRealTimeSession(in: &db, sessionId: approvedSession.id, endTime: t1430, now: t1430)
        #expect(ended.first?.state == .completed && ended.first?.endMinute == 14 * 60 + 30)
        let closedAssign = try #require(db.equipmentAssignments.first { $0.sessionId == approvedSession.id })
        #expect(closedAssign.returnedAt != nil)
    }

    @Test("v2.6.3 Build 27 Live E2E (when IL_LIVE_FUTURE_TEST_URL is set): real Swift SyncEngine <-> real Fastify+SQLite approved future-start sync & restart recovery")
    func liveSwiftToRealFastifyFutureStartOverrideE2E() async throws {
        guard let urlStr = ProcessInfo.processInfo.environment["IL_LIVE_FUTURE_TEST_URL"],
              let token = ProcessInfo.processInfo.environment["IL_LIVE_FUTURE_TOKEN"],
              let baseURL = URL(string: urlStr) else {
            return
        }
        struct StaticTokenProvider: BearerTokenProvider {
            let token: String
            func currentBearerToken() async throws -> String { token }
        }
        let api = SelfHostedAPIClient(baseURL: baseURL, tokenProvider: StaticTokenProvider(token: token))
        let engine = SelfHostedSyncEngine(api: api)

        let now = Date()
        let today = WorkDate(date: now)
        let nowMin = MinuteFormatter.minuteOfDay(from: now)
        let futureMin = min(1439, nowMin + 20)
        guard futureMin > nowMin + 1 else { return }
        let futureStartDate = today.toStartOfDayDate().addingTimeInterval(TimeInterval(futureMin * 60))

        // Device A creates offline approved future-start session, persists to disk, restarts, and syncs to real Fastify+SQLite!
        var dbA = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &dbA, preferredName: "Trịnh Xá", now: now)
        let eq = try AttendanceService.findOrCreateEquipment(in: &dbA, code: "IL75", siteId: site.id, now: now)
        let wA = try AttendanceService.createWorker(in: &dbA, fullName: "Nguyễn Văn An", birthYear: 1990, siteId: site.id, now: now).worker
        let approved = try AttendanceService.startRealTimeSession(
            in: &dbA,
            workerId: wA.id,
            equipmentId: eq.id,
            siteId: site.id,
            startTime: futureStartDate,
            allowFutureStartToday: true,
            now: now
        )

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-b27-live-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let storeA = LocalDatabaseStore(directoryURL: tmpDir)
        try storeA.save(dbA)
        var restartedA = try storeA.load()
        let outcomeA = try await engine.synchronize(db: &restartedA, deviceId: "iphone-b27-a", now: now)
        #expect(outcomeA.conflictsDetected == 0, "Unexpected conflicts: \(restartedA.conflicts.map { "\($0.entity.rawValue): \($0.title)" })")
        #expect(restartedA.pendingMutations.isEmpty)

        // Fresh Device B pulls from real server and recovers exact approved future-start session & active custody!
        var dbB = DatabaseSnapshot()
        let outcomeB = try await engine.synchronize(db: &dbB, deviceId: "iphone-b27-b", now: now)
        #expect(outcomeB.conflictsDetected == 0)
        let recovered = try #require(dbB.sessions.first { $0.id == approved.id })
        #expect(recovered.startMinute == futureMin && recovered.state == .active && recovered.endMinute == nil)
        let recoveredAssign = try #require(dbB.equipmentAssignments.first { $0.sessionId == approved.id })
        #expect(recoveredAssign.returnedAt == nil)
    }

    @Test("v2.6.4 Build 28: Premature checkout hotfix — exact 6 boundary cases, custody & payroll preservation, bulk/edit/quick-text guards & preview")
    func prematureCheckoutRoundedEndHotfixAllBoundaryCases() throws {
        let day = WorkDate(year: 2026, month: 12, day: 26)
        let t0800 = makeVNDate(2026, 12, 26, 8, 0)
        let t1346 = makeVNDate(2026, 12, 26, 13, 46)
        let t1349 = makeVNDate(2026, 12, 26, 13, 49)
        let t1350 = makeVNDate(2026, 12, 26, 13, 50)
        let t1351 = makeVNDate(2026, 12, 26, 13, 51)
        let t1400 = makeVNDate(2026, 12, 26, 14, 0)
        let t1415 = makeVNDate(2026, 12, 26, 14, 15)

        func makeFixture() throws -> (DatabaseSnapshot, WorkSite, Worker, Equipment, AttendanceSession) {
            var db = DatabaseSnapshot()
            let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: t1346)
            let wA = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1990, siteId: site.id, now: t1346).worker
            let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL75", siteId: site.id, now: t1346)
            let session = try AttendanceService.startRealTimeSession(
                in: &db,
                workerId: wA.id,
                equipmentId: eq1.id,
                siteId: site.id,
                startTime: t1350,
                allowFutureStartToday: true,
                now: t1346
            )
            return (db, site, wA, eq1, session)
        }

        // Exact 6 acceptance cases:
        // 1. 13:46 | start 13:50 | end 14:00 -> REJECT immediate completion (`endRealTimeSession`), while scheduling future checkout (`14:00 > 13:50`) keeps session active & 0 completed wages!
        do {
            var (db, site, wA, _, s) = try makeFixture()
            // Immediate premature checkout preview at current clock (13:46) is rejected:
            let immediatePrev = ShiftEngine.checkoutPreview(session: s, proposedEndDate: t1346, allDaySessions: db.sessions, now: t1346)
            #expect(immediatePrev.isValid == false)
            // Future scheduled checkout preview (14:00) is permitted ONLY as scheduled future:
            let prev = ShiftEngine.checkoutPreview(session: s, proposedEndDate: t1400, allDaySessions: db.sessions, now: t1346)
            #expect(prev.isValid == true)
            #expect(prev.isScheduledFuture == true)

            #expect(throws: Error.self) {
                _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: s.id, endTime: t1400, now: t1346)
            }
            // Active session & equipment custody remain intact; zero official wages!
            let stillActive = try #require(db.sessions.first { $0.id == s.id })
            #expect(stillActive.state == .active && stillActive.endMinute == nil)
            let stillHeld = try #require(db.equipmentAssignments.first { $0.sessionId == s.id })
            #expect(stillHeld.returnedAt == nil)
            let daySum = PayrollEngine.dailySiteSummary(workerId: wA.id, date: day, siteId: site.id, allSessions: db.sessions, rules: db.payrollRules)
            #expect(daySum.totalCompletedMinutes == 0 && daySum.dailyWageVND == 0)

            // Structured editing & quick-text with future end 14:00 at 13:46 schedule checkout — NEVER prematurely complete or release custody!
            let structSched = try AttendanceService.upsertStructuredSession(in: &db, sessionId: s.id, workerId: wA.id, workDate: day, startMinute: 13 * 60 + 50, endMinute: 14 * 60, equipmentId: s.equipmentId, siteId: site.id, allowFutureStartToday: true, now: t1346)
            #expect(structSched.first?.state == .active && structSched.first?.endMinute == nil && structSched.first?.scheduledEndMinute == 14 * 60)
            let quickSched = try AttendanceService.saveDaySessionsFromText(in: &db, workerId: wA.id, workDate: day, text: "13h50-14h", equipmentId: s.equipmentId, siteId: site.id, allowFutureStartToday: true, now: t1346)
            #expect(quickSched.first?.state == .active && quickSched.first?.endMinute == nil && quickSched.first?.scheduledEndMinute == 14 * 60)
            #expect(db.equipmentAssignments.first { $0.sessionId == s.id }?.returnedAt == nil)
            let daySumAfter = PayrollEngine.dailySiteSummary(workerId: wA.id, date: day, siteId: site.id, allSessions: db.sessions, rules: db.payrollRules)
            #expect(daySumAfter.totalCompletedMinutes == 0 && daySumAfter.dailyWageVND == 0)
        }

        // 2. 13:49 | start 13:50 | end 14:00 -> REJECT immediate completion (1 minute before start!)
        do {
            var (db, _, _, _, s) = try makeFixture()
            let immediatePrev = ShiftEngine.checkoutPreview(session: s, proposedEndDate: t1349, allDaySessions: db.sessions, now: t1349)
            #expect(immediatePrev.isValid == false)
            #expect(throws: Error.self) {
                _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: s.id, endTime: t1400, now: t1349)
            }
            #expect(db.sessions.first { $0.id == s.id }?.state == .active)
            #expect(db.equipmentAssignments.first { $0.sessionId == s.id }?.returnedAt == nil)
        }

        // 3. 13:50 | start 13:50 | end 14:00 -> ACCEPT (start arrived; rounding ceiling 14:00 applies; custody released immediately!)
        do {
            var (db, site, wA, _, s) = try makeFixture()
            let prev = ShiftEngine.checkoutPreview(session: s, proposedEndDate: t1400, allDaySessions: db.sessions, now: t1350)
            #expect(prev.isValid == true)
            let ended = try AttendanceService.endRealTimeSession(in: &db, sessionId: s.id, endTime: t1400, now: t1350)
            #expect(ended.first?.state == .completed && ended.first?.endMinute == 14 * 60)
            #expect(db.equipmentAssignments.first { $0.sessionId == s.id }?.returnedAt != nil)
            let daySum = PayrollEngine.dailySiteSummary(workerId: wA.id, date: day, siteId: site.id, allSessions: db.sessions, rules: db.payrollRules)
            #expect(daySum.totalCompletedMinutes == 10 && daySum.dailyWageVND == 5_000)
        }

        // 4. 13:51 | start 13:50 | end 14:00 -> ACCEPT
        do {
            var (db, _, _, _, s) = try makeFixture()
            let ended = try AttendanceService.endRealTimeSession(in: &db, sessionId: s.id, endTime: t1400, now: t1351)
            #expect(ended.first?.state == .completed && ended.first?.endMinute == 14 * 60)
            #expect(db.equipmentAssignments.first { $0.sessionId == s.id }?.returnedAt != nil)
        }

        // 5. 13:51 | start 13:50 | end 13:50 -> REJECT (payable end must exceed start)
        do {
            var (db, _, _, _, s) = try makeFixture()
            #expect(throws: Error.self) {
                _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: s.id, endTime: t1350, now: t1351)
            }
            #expect(db.sessions.first { $0.id == s.id }?.state == .active)
        }

        // 6. 13:51 | start 13:50 | end 14:15 -> REJECT (exceeds authorized rounding ceiling 14:00)
        do {
            var (db, _, _, _, s) = try makeFixture()
            #expect(throws: Error.self) {
                _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: s.id, endTime: t1415, now: t1351)
            }
            #expect(db.sessions.first { $0.id == s.id }?.state == .active)
        }

        // 7. Mixed Bulk Checkout at 13:46: valid 08:00 worker completes cleanly, premature 13:50 worker fails cleanly without corruption!
        do {
            var (db, site, wFuture, _, sFuture) = try makeFixture()
            let wValid = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị Bình", birthYear: 1988, siteId: site.id, now: t0800).worker
            let eqValid = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL76", siteId: site.id, now: t0800)
            let sValid = try AttendanceService.startRealTimeSession(in: &db, workerId: wValid.id, equipmentId: eqValid.id, siteId: site.id, startTime: t0800, now: t0800)

            let bulkRes = AttendanceService.bulkCheckOut(
                in: &db,
                workerIds: [wValid.id, wFuture.id],
                operationalDate: day,
                endTime: t1400,
                now: t1346
            )
            #expect(bulkRes.succeededWorkerIds == [wValid.id])
            #expect(bulkRes.failures.count == 1 && bulkRes.failures[0].workerId == wFuture.id)
            #expect(db.sessions.first { $0.id == sValid.id }?.state == .completed)
            #expect(db.equipmentAssignments.first { $0.sessionId == sValid.id }?.returnedAt != nil)
            #expect(db.sessions.first { $0.id == sFuture.id }?.state == .active)
            #expect(db.equipmentAssignments.first { $0.sessionId == sFuture.id }?.returnedAt == nil)
        }
    }
}
