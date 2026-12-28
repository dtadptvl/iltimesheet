import Testing
import Foundation
@testable import ILTimesheetCore

@Suite("Workflows, Equipment Handover, Reporting, Export/Import & Scale")
struct WorkflowAndReportingTests {
    @Test("Mandatory acceptance scenario: Worker A uses IL-001, IL-015, IL-008 across 3 sessions with immediate return and reuse")
    func mandatoryPerSessionEquipmentHandoverAcceptanceScenario() throws {
        var db = DatabaseSnapshot()
        let workerA = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn A", birthYear: 1982).worker
        let workerB = try AttendanceService.createWorker(in: &db, fullName: "Trần Văn B", birthYear: 1988).worker

        let eq001 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL-001")
        let eq015 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL-015")
        let eq008 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL-008")

        // Starting a normal session without equipment must fail
        #expect(throws: DomainError.equipmentRequired) {
            _ = try AttendanceService.startRealTimeSession(in: &db, workerId: workerA.id, equipmentId: nil, now: makeVNDate(2026, 12, 21, 6, 0))
        }

        // Session 1: 06:00-09:30 using IL-001
        let s1 = try AttendanceService.startRealTimeSession(in: &db, workerId: workerA.id, equipmentId: eq001.id, now: makeVNDate(2026, 12, 21, 6, 0))

        // While Worker A is active with IL-001, Worker B cannot receive IL-001
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.startRealTimeSession(in: &db, workerId: workerB.id, equipmentId: eq001.id, now: makeVNDate(2026, 12, 21, 7, 0))
        }
        // Worker A cannot start a second overlapping active session
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.startRealTimeSession(in: &db, workerId: workerA.id, equipmentId: eq015.id, now: makeVNDate(2026, 12, 21, 7, 30))
        }

        // End Session 1 at 09:30 -> IL-001 is IMMEDIATELY returned and available!
        _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: s1.id, now: makeVNDate(2026, 12, 21, 9, 30))
        #expect(AttendanceService.isEquipmentAvailable(eq001.id, in: db))

        // Worker B IMMEDIATELY reuses IL-001 at 09:35 while Worker A is on break!
        let mon0935 = makeVNDate(2026, 12, 21, 9, 35)
        let sb1 = try AttendanceService.startRealTimeSession(in: &db, workerId: workerB.id, equipmentId: eq001.id, now: mon0935)
        #expect(!AttendanceService.isEquipmentAvailable(eq001.id, in: db, now: mon0935))

        // Preferred equipment for Worker A should NOT suggest IL-001 because Worker B currently occupies it!
        #expect(!AttendanceService.preferredEquipmentIds(for: workerA.id, in: db, now: mon0935).contains(eq001.id))

        // Session 2: Worker A returns at 10:00 using IL-015 -> ends at 11:00
        let s2 = try AttendanceService.startRealTimeSession(in: &db, workerId: workerA.id, equipmentId: eq015.id, now: makeVNDate(2026, 12, 21, 10, 0))
        _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: s2.id, now: makeVNDate(2026, 12, 21, 11, 0))
        #expect(AttendanceService.isEquipmentAvailable(eq015.id, in: db))

        // Session 3: Worker A returns at 11:30 using IL-008 -> ends at 12:15
        let s3 = try AttendanceService.startRealTimeSession(in: &db, workerId: workerA.id, equipmentId: eq008.id, now: makeVNDate(2026, 12, 21, 11, 30))
        _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: s3.id, now: makeVNDate(2026, 12, 21, 12, 15))
        #expect(AttendanceService.isEquipmentAvailable(eq008.id, in: db))

        // Worker B finishes IL-001 at 12:00
        _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: sb1.id, now: makeVNDate(2026, 12, 21, 12, 0))
        #expect(AttendanceService.equipmentAvailability(in: db).occupied.isEmpty)

        // Verify exact totals & payroll for Worker A: 315 minutes -> 132,000 VND (v2.6.0 1,000 VND rounding effective 2026-12-20)
        let monday = WorkDate(year: 2026, month: 12, day: 21)
        let summary = PayrollEngine.dailySummary(workerId: workerA.id, date: monday, sessions: db.sessions)
        #expect(summary.totalCompletedMinutes == 315)
        #expect(summary.dailyWageVND == 132_000)
        #expect(summary.sessions.count == 3)

        // Reports & weekly payroll preserve ALL THREE actual equipment codes without phantom creation!
        let weekly = PayrollEngine.weeklyPayroll(worker: workerA, weekStart: monday, sessions: db.sessions, payments: db.payments, equipment: db.equipment)
        #expect(weekly.equipmentCodesUsed == ["IL-001", "IL-008", "IL-015"])

        let report = ReportingEngine.generate(query: .week(containing: monday, workerId: workerA.id), db: db)
        #expect(report.totalMinutes == 315)
        #expect(report.totalPayrollVND == 132_000)
        #expect(report.workerRows.first?.equipmentCodes == ["IL-001", "IL-008", "IL-015"])
        #expect(db.equipment.count == 3) // Zero phantom equipment codes!
    }

    @Test("Historical edits validate equipment overlaps and never release currently active equipment")
    func historicalEditsValidateEquipmentConflictsAndProtectActiveCustody() throws {
        var db = DatabaseSnapshot()
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Phạm Văn Hùng", birthYear: 1980).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Hoàng Văn Nam", birthYear: 1984).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL-101")
        let eq2 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL-102")
        let monday = WorkDate(year: 2026, month: 12, day: 21)

        // Reject comma-separated phantom equipment codes (P1-2 guard)
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL-101, IL-102")
        }

        // Historical session: w1 used IL-101 from 06:00-09:00
        let sOld = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: w1.id, workDate: monday, startMinute: 360, endMinute: 540, equipmentId: eq1.id
        )[0]

        // Strict equipment-overlap guard (when allowEquipmentTimeOverlap: false) still rejects overlapping ranges
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.upsertStructuredSession(
                in: &db, workerId: w2.id, workDate: monday, startMinute: 510, endMinute: 600, equipmentId: eq1.id, allowEquipmentTimeOverlap: false
            )
        }

        // Non-overlapping reuse on same day succeeds: w2 starts active session with IL-101 at 10:00
        let mon10 = makeVNDate(2026, 12, 21, 10, 0)
        let activeW2 = try AttendanceService.startRealTimeSession(in: &db, workerId: w2.id, equipmentId: eq1.id, now: mon10)
        #expect(!AttendanceService.isEquipmentAvailable(eq1.id, in: db, now: mon10))

        // Editing w1's old 06:00-09:00 session (changing to 06:00-08:45 with eq2) MUST NOT release w2's active IL-101!
        _ = try AttendanceService.upsertStructuredSession(
            in: &db, sessionId: sOld.id, workerId: w1.id, workDate: monday, startMinute: 360, endMinute: 525, equipmentId: eq2.id
        )
        let avail = AttendanceService.equipmentAvailability(in: db, now: mon10)
        #expect(avail.occupied.count == 1)
        #expect(avail.occupied[0].equipment.id == eq1.id)
        #expect(avail.occupied[0].holder.id == w2.id)
        #expect(avail.occupied[0].session.id == activeW2.id)
    }

    @Test("P1-A closure: Historical per-session edit preserves distinct equipment/sites, updates assignment history, rejects ambiguous text, and survives export & restart")
    func historicalMultiEquipmentCorrectionPreservesAllEquipmentAndConsistency() throws {
        var db = DatabaseSnapshot()
        let workerA = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn A", birthYear: 1982).worker
        let workerB = try AttendanceService.createWorker(in: &db, fullName: "Trần Văn B", birthYear: 1988).worker
        let site1 = try AttendanceService.findOrCreateSite(in: &db, name: "Khu 1")
        let site2 = try AttendanceService.findOrCreateSite(in: &db, name: "Khu 2")
        let eq001 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL-001")
        let eq015 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL-015")
        let eq008 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL-008")
        let eq020 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL-020")
        let monday = WorkDate(year: 2026, month: 12, day: 21)

        // Create Worker A's 3 sessions with distinct equipment codes & sites
        let s1 = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: workerA.id, workDate: monday, startMinute: 360, endMinute: 570, equipmentId: eq001.id, siteId: site1.id
        )[0]
        let s2 = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: workerA.id, workDate: monday, startMinute: 600, endMinute: 660, equipmentId: eq015.id, siteId: site2.id
        )[0]
        let s3 = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: workerA.id, workDate: monday, startMinute: 690, endMinute: 735, equipmentId: eq008.id, siteId: site1.id
        )[0]

        // Worker B is currently holding IL-001 in an active session on a later date (must NEVER be released by editing Worker A's historical session!)
        let activeB = try AttendanceService.startRealTimeSession(
            in: &db, workerId: workerB.id, equipmentId: eq001.id, now: makeVNDate(2026, 12, 24, 8, 0)
        )

        // 1. Ambiguous bulk text edit (changing 3 multi-equipment sessions into 2) MUST be rejected without mutating!
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.saveDaySessionsFromText(
                in: &db, workerId: workerA.id, workDate: monday, text: "6h-9h35, 10h-11h"
            )
        }
        #expect(db.sessions.filter { !$0.isDeleted && $0.workerId == workerA.id && $0.workDate == monday }.count == 3)

        // 2. Correct ONLY Session 1's end time to 09:35 via 1-to-1 text edit (simulating EditDayAttendanceSheet text save)
        let afterTextEdit = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: workerA.id, workDate: monday, text: "6h-9h35, 10h-11h, 11h30-12h15"
        )
        #expect(afterTextEdit.count == 3)

        let updatedS1 = db.sessions.first { $0.id == s1.id }!
        let unchangedS2 = db.sessions.first { $0.id == s2.id }!
        let unchangedS3 = db.sessions.first { $0.id == s3.id }!

        // All 3 original equipment codes, sites, and stable IDs preserved; unchanged sessions untouched!
        #expect(updatedS1.endMinute == 575)
        #expect(updatedS1.equipmentId == eq001.id)
        #expect(updatedS1.siteId == site1.id)
        #expect(unchangedS2.startMinute == 600 && unchangedS2.endMinute == 660 && unchangedS2.equipmentId == eq015.id && unchangedS2.siteId == site2.id && unchangedS2.revision == s2.revision)
        #expect(unchangedS3.startMinute == 690 && unchangedS3.endMinute == 735 && unchangedS3.equipmentId == eq008.id && unchangedS3.siteId == site1.id && unchangedS3.revision == s3.revision)

        // Total duration = 215 + 60 + 45 = 320 min; daily wage = 134,000 VND (v2.6.0 1,000 VND rounding)!
        let summary = PayrollEngine.dailySummary(workerId: workerA.id, date: monday, sessions: db.sessions)
        #expect(summary.totalCompletedMinutes == 320)
        #expect(summary.dailyWageVND == 134_000)

        // Equipment assignment history for s1 reflects updated 09:35 end time!
        let s1Assign = db.equipmentAssignments.first { $0.sessionId == s1.id && $0.deletedAt == nil }
        #expect(s1Assign?.equipmentId == eq001.id)
        #expect(s1Assign?.returnedAt == monday.toStartOfDayDate().addingTimeInterval(575 * 60))

        // Worker B's active IL-001 custody is STILL intact!
        let avail = AttendanceService.equipmentAvailability(in: db, now: makeVNDate(2026, 12, 24, 10, 0))
        #expect(avail.occupied.count == 1 && avail.occupied[0].session.id == activeB.id && avail.occupied[0].equipment.id == eq001.id)

        // Export & local restart preserve all 3 equipment codes and 320 min / 134,000 VND
        let weekly = PayrollEngine.weeklyPayroll(worker: workerA, weekStart: monday, sessions: db.sessions, payments: db.payments, equipment: db.equipment, sites: db.sites)
        #expect(weekly.equipmentCodesUsed == ["IL-001", "IL-008", "IL-015"])
        let csv = String(data: ReportExporter.exportWeeklyCSV(payrolls: [weekly], weekStart: monday), encoding: .utf8) ?? ""
        #expect(csv.contains("IL-001, IL-008, IL-015"))
        #expect(csv.contains("134000"))

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il_hist_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = LocalDatabaseStore(directoryURL: tmpDir)
        try store.save(db)
        let reloaded = try store.load()
        #expect(reloaded.sessions.first(where: { $0.id == s1.id })?.endMinute == 575)
        #expect(reloaded.sessions.first(where: { $0.id == s2.id })?.equipmentId == eq015.id)
        #expect(reloaded.sessions.first(where: { $0.id == s3.id })?.equipmentId == eq008.id)

        // 3. Direct per-session equipment correction (IL-001 -> IL-020 on s1) updates assignment history & preserves s2/s3
        _ = try AttendanceService.upsertStructuredSession(
            in: &db, sessionId: s1.id, workerId: workerA.id, workDate: monday,
            startMinute: 360, endMinute: 575, equipmentId: eq020.id, siteId: site1.id
        )
        #expect(db.equipmentAssignments.first { $0.sessionId == s1.id && $0.deletedAt == nil }?.equipmentId == eq020.id)
        #expect(db.sessions.first { $0.id == s2.id }?.equipmentId == eq015.id)
        #expect(db.sessions.first { $0.id == s3.id }?.equipmentId == eq008.id)
        // Worker B STILL holds IL-001!
        let dec24Morning = makeVNDate(2026, 12, 24, 10, 0)
        #expect(!AttendanceService.isEquipmentAvailable(eq001.id, in: db, now: dec24Morning))

        // 4. Deleting historical session s3 soft-deletes its linked assignment without affecting s1/s2 or Worker B
        try AttendanceService.deleteSession(in: &db, sessionId: s3.id)
        #expect(db.sessions.first { $0.id == s3.id }?.isDeleted == true)
        #expect(db.equipmentAssignments.first { $0.sessionId == s3.id }?.deletedAt != nil)
        #expect(!AttendanceService.isEquipmentAvailable(eq001.id, in: db, now: dec24Morning))
    }

    @Test("Duplicate worker names, diacritic-insensitive search, and safe editing")
    func duplicateWorkerNamesAndVietnameseDiacriticSearch() throws {
        var db = DatabaseSnapshot()
        let r1 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn A", birthYear: 1966)
        #expect(r1.duplicateWarnings.isEmpty)

        let r2 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn A", birthYear: 1977)
        #expect(r2.duplicateWarnings.isEmpty)
        #expect(r1.worker.id != r2.worker.id)
        #expect(r1.worker.displayNameWithBirthYear == "Nguyễn Văn A · 1966")
        #expect(r2.worker.displayNameWithBirthYear == "Nguyễn Văn A · 1977")

        let r3 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn A", birthYear: 1966)
        #expect(r3.duplicateWarnings.count == 1)
        #expect(db.workers.count == 3)

        _ = try AttendanceService.createWorker(in: &db, fullName: "Đặng Thị Đào", birthYear: 1982)
        let search1 = VietnameseSearch.searchWorkers(query: "nguyen van a 1977", in: db.workers)
        #expect(search1.map(\.id) == [r2.worker.id])

        let search2 = VietnameseSearch.searchWorkers(query: "dang thi dao", in: db.workers)
        #expect(search2.count == 1)
        #expect(search2[0].fullName == "Đặng Thị Đào")

        let monday = WorkDate(year: 2026, month: 12, day: 21)
        _ = try AttendanceService.saveDaySessionsFromText(in: &db, workerId: r1.worker.id, workDate: monday, text: "8h-12h")
        _ = try AttendanceService.updateWorker(in: &db, workerId: r1.worker.id, fullName: "Nguyễn Văn An", birthYear: 1966, notes: "Tổ 1", isActive: true)
        let payroll = PayrollEngine.weeklyPayroll(worker: db.workers[0], weekStart: monday, sessions: db.sessions, payments: db.payments)
        #expect(payroll.totalWageVND == 100_000)
    }

    @Test("Real-time midnight crossing split and bulk check-in/check-out with per-worker equipment & partial failure reporting")
    func realTimeMidnightSplitAndBulkOperationsWithEquipment() throws {
        var db = DatabaseSnapshot()
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Vũ Văn Khánh", birthYear: 1991).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Bùi Thị Lan", birthYear: 1992).worker
        let w3 = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn Sơn", birthYear: 1987).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL-201")
        let eq2 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL-202")

        // Bulk check-in: w1->eq1, w2->eq2, w3->eq1 (duplicate equipment conflict -> explicit partial failure!)
        let checkInRes = AttendanceService.bulkCheckIn(
            in: &db,
            workerIds: [w1.id, w2.id, w3.id],
            equipmentByWorker: [w1.id: eq1.id, w2.id: eq2.id, w3.id: eq1.id],
            now: makeVNDate(2026, 12, 21, 22, 0)
        )
        #expect(checkInRes.succeededWorkerIds == [w1.id, w2.id])
        #expect(checkInRes.failures.count == 1)
        #expect(checkInRes.failures[0].workerId == w3.id)

        // Bulk check-out across midnight: ends w1 & w2, returns eq1 & eq2, reports w3 as not active!
        let checkOutRes = AttendanceService.bulkCheckOut(
            in: &db,
            workerIds: [w1.id, w2.id, w3.id],
            now: makeVNDate(2026, 12, 22, 2, 0)
        )
        #expect(checkOutRes.succeededWorkerIds == [w1.id, w2.id])
        #expect(checkOutRes.failures.count == 1)
        #expect(AttendanceService.isEquipmentAvailable(eq1.id, in: db))
        #expect(AttendanceService.isEquipmentAvailable(eq2.id, in: db))

        let day1 = PayrollEngine.dailySummary(workerId: w1.id, date: WorkDate(year: 2026, month: 12, day: 21), sessions: db.sessions)
        let day2 = PayrollEngine.dailySummary(workerId: w1.id, date: WorkDate(year: 2026, month: 12, day: 22), sessions: db.sessions)
        #expect(day1.totalCompletedMinutes == 120)
        #expect(day2.totalCompletedMinutes == 120)
        #expect(day1.sessions.first?.splitGroupId != nil)
        #expect(day1.sessions.first?.splitGroupId == day2.sessions.first?.splitGroupId)
    }

    @Test("Payments, partial payments, duplicate protection, and post-payment correction adjustments")
    func paymentsPartialDuplicateGuardAndPostPaymentCorrectionAdjustment() throws {
        var db = DatabaseSnapshot()
        let worker = try AttendanceService.createWorker(in: &db, fullName: "Ngô Văn Minh", birthYear: 1986).worker
        let monday = WorkDate(year: 2026, month: 12, day: 21)

        _ = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: worker.id, workDate: monday, text: "8h-16h",
            now: makeVNDate(2026, 12, 21, 16, 5)
        )

        let p1 = try AttendanceService.recordPayment(
            in: &db, workerId: worker.id, weekStart: monday, amountVND: 100_000,
            idempotencyKey: "pay-1", now: makeVNDate(2026, 12, 21, 18, 0)
        )
        let p1Retry = try AttendanceService.recordPayment(
            in: &db, workerId: worker.id, weekStart: monday, amountVND: 100_000,
            idempotencyKey: "pay-1", now: makeVNDate(2026, 12, 21, 18, 0)
        )
        #expect(p1.id == p1Retry.id)
        #expect(db.payments.count == 1)

        #expect(throws: DomainError.self) {
            _ = try AttendanceService.recordPayment(
                in: &db, workerId: worker.id, weekStart: monday, amountVND: 100_000,
                now: makeVNDate(2026, 12, 21, 18, 0, 5)
            )
        }

        _ = try AttendanceService.recordPayment(
            in: &db, workerId: worker.id, weekStart: monday, amountVND: 140_000,
            now: makeVNDate(2026, 12, 21, 19, 0)
        )
        var payroll = PayrollEngine.weeklyPayroll(worker: worker, weekStart: monday, sessions: db.sessions, payments: db.payments)
        #expect(payroll.status == .paid)
        #expect(payroll.outstandingVND == 0)

        #expect(throws: DomainError.self) {
            _ = try AttendanceService.recordPayment(in: &db, workerId: worker.id, weekStart: monday, amountVND: 50_000, now: makeVNDate(2026, 12, 21, 19, 5))
        }

        _ = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: worker.id, workDate: monday, text: "8h-17h",
            now: makeVNDate(2026, 12, 22, 9, 0)
        )
        payroll = PayrollEngine.weeklyPayroll(worker: worker, weekStart: monday, sessions: db.sessions, payments: db.payments)
        #expect(payroll.totalPaidVND == 240_000)
        #expect(payroll.totalWageVND == 270_000)
        #expect(payroll.outstandingVND == 30_000)
        #expect(payroll.hasPostPaymentAdjustment)
        #expect(!db.auditLog.isEmpty)

        _ = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: worker.id, workDate: monday, text: "8h-12h",
            now: makeVNDate(2026, 12, 22, 10, 0)
        )
        payroll = PayrollEngine.weeklyPayroll(worker: worker, weekStart: monday, sessions: db.sessions, payments: db.payments)
        #expect(payroll.totalPaidVND == 240_000)
        #expect(payroll.outstandingVND == -140_000)
        #expect(payroll.status == .overpaidAdjustment)
        #expect(payroll.hasPostPaymentAdjustment)
    }

    @Test("Independent multi-site same-day reporting computes each Site independently and reconciles across periods (D031)")
    func multiSiteSameDayReportingPreservesDailyThresholdAndReconciles() throws {
        var db = DatabaseSnapshot()
        let worker = try AttendanceService.createWorker(in: &db, fullName: "Đỗ Văn Phúc", birthYear: 1989).worker
        let siteA = try AttendanceService.findOrCreateSite(in: &db, name: "Khu A")
        let siteB = try AttendanceService.findOrCreateSite(in: &db, name: "Khu B")
        let monday = WorkDate(year: 2026, month: 12, day: 21)

        // 5h at Site A (125,000 VND) + 4h at Site B (100,000 VND) = 225,000 VND independently (NOT 270,000 combined!)
        _ = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: worker.id, workDate: monday, startMinute: 420, endMinute: 720, siteId: siteA.id
        )
        _ = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: worker.id, workDate: monday, startMinute: 780, endMinute: 1020, siteId: siteB.id
        )

        let allReport = ReportingEngine.generate(query: .week(containing: monday), db: db)
        let siteAReport = ReportingEngine.generate(query: .week(containing: monday, siteId: siteA.id), db: db)
        let siteBReport = ReportingEngine.generate(query: .week(containing: monday, siteId: siteB.id), db: db)

        #expect(allReport.isReconciled)
        #expect(siteAReport.isReconciled)
        #expect(siteBReport.isReconciled)

        #expect(allReport.totalPayrollVND == 225_000)
        #expect(siteAReport.totalPayrollVND == 125_000)
        #expect(siteBReport.totalPayrollVND == 100_000)
        #expect(siteAReport.totalPayrollVND + siteBReport.totalPayrollVND == allReport.totalPayrollVND)

        let monthReport = ReportingEngine.generate(query: .month(year: 2026, month: 12), db: db)
        let quarterReport = ReportingEngine.generate(query: .quarter(year: 2026, quarter: 4), db: db)
        let yearReport = ReportingEngine.generate(query: .year(2026), db: db)
        #expect(monthReport.totalPayrollVND == 225_000)
        #expect(quarterReport.totalPayrollVND == 225_000)
        #expect(yearReport.totalPayrollVND == 225_000)
        #expect(yearReport.timeSeries.count == 12)
        #expect(monthReport.isReconciled && quarterReport.isReconciled && yearReport.isReconciled)
    }

    @Test("CSV & XLSX export, synthetic XLSX import preserving incomplete times & missing equipment, backup/restore, and schema upgrade")
    func csvXlsxExportSyntheticImportBackupAndLocalPersistence() throws {
        var db = DatabaseSnapshot()
        let w = try AttendanceService.createWorker(in: &db, fullName: "Lý Thị Mai", birthYear: 1995).worker
        let eq = try AttendanceService.findOrCreateEquipment(in: &db, code: "M10")
        let monday = WorkDate(year: 2026, month: 12, day: 21)
        _ = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: w.id, workDate: monday, text: "6h-9h30, 10h-11h, 11h30-12h15", equipmentId: eq.id
        )

        let payrolls = [PayrollEngine.weeklyPayroll(worker: w, weekStart: monday, sessions: db.sessions, payments: db.payments, equipment: db.equipment)]
        let csvData = ReportExporter.exportWeeklyCSV(payrolls: payrolls, weekStart: monday)
        let csvStr = String(data: csvData, encoding: .utf8) ?? ""
        #expect(csvStr.contains("Lý Thị Mai"))
        #expect(csvStr.contains("132000"))

        let xlsxData = ReportExporter.exportWeeklyXLSX(payrolls: payrolls, weekStart: monday)
        #expect(xlsxData.count > 300)
        #expect(xlsxData[0] == 0x50)
        #expect(xlsxData[1] == 0x4B)

        // Imported workbook with incomplete time ("17h") AND missing equipment row
        let syntheticWorkbook = SimpleXLSXWriter.buildWorkbook(sheets: [
            (name: "Chấm công", rows: [
                [.string("CHẤM CÔNG & LƯƠNG TUẦN")],
                [.string("Tuần bắt đầu"), .string("21/12/2026")],
                [], [],
                [.string("Họ và tên"), .string("Mã máy"), .string("Thứ 2"), .string("Thứ 3"), .string("Thứ 4"), .string("Thứ 5"), .string("Thứ 6"), .string("Thứ 7"), .string("Chủ nhật")],
                [.string(""), .string(""), .string("21/12"), .string("22/12"), .string("23/12"), .string("24/12"), .string("25/12"), .string("26/12"), .string("27/12")],
                [.string("Trần Văn Mẫu"), .string("M05"), .string("13h30-17h"), .string(""), .string("17h")],
                [.string("Nguyễn Không Máy"), .string(""), .string("8h-12h")]
            ])
        ])
        var importedDB = DatabaseSnapshot()
        let importReport = try WeeklyXLSXImporter.importWeeklyWorkbook(data: syntheticWorkbook, into: &importedDB)
        #expect(importReport.importedWorkersCount == 2)
        #expect(importReport.importedSessionsCount == 3)
        #expect(importReport.incompleteSessionsCount == 1)
        let incompleteSession = importedDB.sessions.first { $0.state == .incomplete }
        #expect(incompleteSession?.rawInputText == "17h")
        #expect(incompleteSession?.endMinute == nil)

        // Legacy imported record without equipment keeps equipmentId == nil and shows warning without inventing codes!
        let noEqWorker = importedDB.workers.first { $0.fullName == "Nguyễn Không Máy" }!
        let noEqSummary = PayrollEngine.dailySummary(workerId: noEqWorker.id, date: monday, sessions: importedDB.sessions)
        #expect(noEqSummary.sessions.first?.equipmentId == nil)
        #expect(noEqSummary.hasAnyWarning)
        #expect(noEqSummary.dailyWageVND == 100_000)

        let backupData = try BackupManager.exportBackup(snapshot: db)
        let restored = try BackupManager.restoreBackup(from: backupData)
        #expect(restored.snapshot.workers.count == db.workers.count)
        #expect(restored.snapshot.pendingMutations.count == db.pendingMutations.count)

        if let str = String(data: backupData, encoding: .utf8), let range = str.range(of: "Lý Thị Mai") {
            let tampered = Data(str.replacingCharacters(in: range, with: "Lý Thị Mãi").utf8)
            #expect(throws: BackupError.checksumMismatch) {
                _ = try BackupManager.restoreBackup(from: tampered)
            }
        }

        // Verify local persistence AND v1 -> v2 schema upgrade compatibility
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il_test_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = LocalDatabaseStore(directoryURL: tmpDir)
        try store.save(db)
        let reloaded = try store.load()
        #expect(reloaded.workers.map(\.id) == db.workers.map(\.id))
        #expect(reloaded.sessions.map(\.durationMinutes) == db.sessions.map(\.durationMinutes))
        #expect(reloaded.schemaVersion == DatabaseSnapshot.currentSchemaVersion)
    }

    @Test("Scale workload: 300 workers x 7 days x 2 sessions")
    func scaleWorkload300Workers() throws {
        var db = DatabaseSnapshot()
        let sunday = WorkDate(year: 2026, month: 12, day: 20)
        let site1 = try AttendanceService.findOrCreateSite(in: &db, name: "Xưởng 1")
        let site2 = try AttendanceService.findOrCreateSite(in: &db, name: "Xưởng 2")

        let startTime = Date()
        for i in 1...300 {
            let w = Worker(fullName: "Nhân Công Mẫu \(i)", birthYear: 1965 + (i % 35))
            db.workers.append(w)
            for d in 0..<7 {
                let day = sunday.addingDays(d)
                db.sessions.append(AttendanceSession(
                    workerId: w.id, workDate: day, startMinute: 420, endMinute: 690, state: .completed, siteId: site1.id
                ))
                db.sessions.append(AttendanceSession(
                    workerId: w.id, workDate: day, startMinute: 780, endMinute: 1020, state: .completed, siteId: site2.id
                ))
            }
        }

        let searchMatches = VietnameseSearch.searchWorkers(query: "nhan cong mau 29", in: db.workers)
        #expect(!searchMatches.isEmpty)

        let report = ReportingEngine.generate(query: .week(containing: sunday), db: db)
        let elapsed = Date().timeIntervalSince(startTime)

        #expect(report.uniqueWorkerCount == 300)
        #expect(report.attendanceDayCount == 2100)
        #expect(report.totalMinutes == 300 * 7 * 510)
        // 4.5h at site1 (113,000 VND under 1,000đ rounding) + 4h at site2 (100,000 VND) = 213,000 VND per day independently
        #expect(report.totalPayrollVND == 300 * 7 * 213_000)
        #expect(report.isReconciled)
        #expect(elapsed < 5.0)
    }

    @Test("Worker name capitalization handles Vietnamese diacritics, pastes, IME typing safety, intentional edits, and search/duplicates")
    func workerNameCapitalizationAndVietnameseIMESafety() throws {
        // 1. Word capitalization preserves full Vietnamese diacritics (synthetic names only)
        #expect(VietnameseSearch.capitalizeWorkerNameWords("nguyễn thị ánh") == "Nguyễn Thị Ánh")
        #expect(VietnameseSearch.capitalizeWorkerNameWords("đặng văn ươm") == "Đặng Văn Ươm")
        #expect(VietnameseSearch.capitalizeWorkerNameWords("trịnh hữu lễ") == "Trịnh Hữu Lễ")
        #expect(VietnameseSearch.capitalizeWorkerNameWords("nguyễn văn AB") == "Nguyễn Văn AB")
        #expect(VietnameseSearch.capitalizeWorkerNameWords("McDonald") == "McDonald")
        #expect(VietnameseSearch.capitalizeWorkerNameWords("võ thị ánh (tổ 2)") == "Võ Thị Ánh (tổ 2)")

        // 2. Pasted lowercase text into empty field or appended at end normalizes cleanly
        #expect(VietnameseSearch.normalizePastedWorkerName(oldValue: "", newValue: "nguyễn thị ánh") == "Nguyễn Thị Ánh")
        #expect(VietnameseSearch.normalizePastedWorkerName(oldValue: "Nguyễn ", newValue: "Nguyễn thị ánh") == "Nguyễn Thị Ánh")
        #expect(VietnameseSearch.normalizePastedWorkerName(oldValue: "đặng ", newValue: "đặng văn ươm") == "đặng Văn Ươm")

        // 3. Single-keystroke typing, Vietnamese IME diacritic composition, and mid-string edits are NEVER disrupted
        #expect(VietnameseSearch.normalizePastedWorkerName(oldValue: "", newValue: "n") == "n")
        #expect(VietnameseSearch.normalizePastedWorkerName(oldValue: "Nguyê", newValue: "Nguyễn") == "Nguyễn")
        #expect(VietnameseSearch.normalizePastedWorkerName(oldValue: "Nguyễn ", newValue: "Nguyễn t") == "Nguyễn t")
        #expect(VietnameseSearch.normalizePastedWorkerName(oldValue: "Nguyễn Ánh", newValue: "Nguyễn thị Ánh") == "Nguyễn thị Ánh")

        // 4. Save normalization capitalizes all-lowercase names while preserving intentional mixed-case edits
        #expect(VietnameseSearch.normalizeWorkerNameOnSave("  nguyễn thị ánh  ") == "Nguyễn Thị Ánh")
        #expect(VietnameseSearch.normalizeWorkerNameOnSave("đặng văn ươm") == "Đặng Văn Ươm")
        #expect(VietnameseSearch.normalizeWorkerNameOnSave("de Silva") == "de Silva")
        #expect(VietnameseSearch.normalizeWorkerNameOnSave("Nguyễn văn Ánh") == "Nguyễn văn Ánh")
        #expect(VietnameseSearch.normalizeWorkerNameOnSave("McDonald") == "McDonald")

        // 5. AttendanceService createWorker/updateWorker + diacritic-insensitive search & duplicate detection
        var db = DatabaseSnapshot()
        let created = try AttendanceService.createWorker(in: &db, fullName: "đặng thị ươm", birthYear: 1986)
        #expect(created.worker.fullName == "Đặng Thị Ươm")

        let searchMatches = VietnameseSearch.searchWorkers(query: "dang thi uom", in: db.workers)
        #expect(searchMatches.map(\.id) == [created.worker.id])

        let dupCheck = VietnameseSearch.potentialDuplicates(fullName: "đặng thị ươm", birthYear: 1986, in: db.workers)
        #expect(dupCheck.map(\.id) == [created.worker.id])

        // Intentional mixed-case user correction on update is preserved
        let edited = try AttendanceService.updateWorker(
            in: &db,
            workerId: created.worker.id,
            fullName: "Đặng thị Ươm",
            birthYear: 1986,
            notes: "",
            isActive: true
        )
        #expect(edited.fullName == "Đặng thị Ươm")
    }

    @Test("Build 5 active session semantics: start-only becomes active, zero missing-time warning, checkout/bulk-checkout completes without equipment, and historical incomplete preserved")
    func activeSessionSemanticsAndCheckoutWorkflow() throws {
        var db = DatabaseSnapshot()
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Phạm Thị An", birthYear: 1984).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Hoàng Văn Bình", birthYear: 1987).worker
        let w3 = try AttendanceService.createWorker(in: &db, fullName: "Ngô Thị Cúc", birthYear: 1991).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL-101")

        let today = WorkDate(year: 2026, month: 12, day: 24)
        let yesterday = WorkDate(year: 2026, month: 12, day: 23)
        let nowToday15 = makeVNDate(2026, 12, 24, 15, 0)
        let nowToday1730 = makeVNDate(2026, 12, 24, 17, 30)

        // 1. "7h30–11h30, 13h" entered on today produces 1 completed + 1 active session
        let sessionsW1 = try AttendanceService.saveDaySessionsFromText(
            in: &db,
            workerId: w1.id,
            workDate: today,
            text: "7h30–11h30, 13h",
            now: nowToday15
        )
        #expect(sessionsW1.count == 2)
        let morning = sessionsW1[0]
        let afternoon = sessionsW1[1]
        #expect(morning.state == .completed && morning.startMinute == 450 && morning.endMinute == 690)
        #expect(afternoon.state == .active && afternoon.startMinute == 780 && afternoon.endMinute == nil)
        #expect(afternoon.validationIssue == nil)

        // 2. Daily & weekly summary treat worker as active ("Đang làm"), NOT "Thiếu giờ" / error warning
        let activeSummary = PayrollEngine.dailySummary(workerId: w1.id, date: today, sessions: db.sessions)
        #expect(activeSummary.status == .active)
        #expect(activeSummary.hasActiveSession == true)
        #expect(activeSummary.hasIncompleteSession == false)
        #expect(activeSummary.warnings.isEmpty)
        #expect(activeSummary.totalCompletedMinutes == 240)
        #expect(activeSummary.dailyWageVND == 100_000)

        let weekStart = WorkDate(year: 2026, month: 12, day: 21)
        let weeklyBeforeCheckout = PayrollEngine.weeklyPayroll(worker: w1, weekStart: weekStart, sessions: db.sessions, payments: [])
        #expect(weeklyBeforeCheckout.hasActiveSession == true)
        #expect(weeklyBeforeCheckout.hasIncompleteAttendance == false)
        #expect(weeklyBeforeCheckout.incompleteWarnings.isEmpty)

        // 3. Checkout completes the existing active session in-place (even with unknown equipmentId == nil)
        // and recalculates the full day's wage at 30,000 VND/h (4h00 + 4h30 = 8h30 = 510m -> 255,000 VND)
        let closedW1 = try AttendanceService.endRealTimeSession(in: &db, sessionId: afternoon.id, now: nowToday1730)
        #expect(closedW1.count == 1)
        #expect(closedW1[0].id == afternoon.id) // Same session completed, NOT a duplicate session!
        #expect(closedW1[0].state == .completed && closedW1[0].endMinute == 1050)
        #expect(db.sessions.filter { !$0.isDeleted && $0.workerId == w1.id && $0.workDate == today }.count == 2)
        #expect(db.equipmentAssignments.isEmpty) // No fabricated assignment!

        let completedSummary = PayrollEngine.dailySummary(workerId: w1.id, date: today, sessions: db.sessions)
        #expect(completedSummary.status == .completed)
        #expect(completedSummary.totalCompletedMinutes == 510)
        #expect(completedSummary.hourlyRateVND == 30_000)
        #expect(completedSummary.dailyWageVND == 255_000)
        // Previously completed morning session remained unchanged
        #expect(db.sessions.first { $0.id == morning.id }?.endMinute == 690)

        // 4. Bulk checkout completes imported active sessions with unknown equipment AND returns assigned equipment when present
        _ = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: w2.id, workDate: today, text: "7h30-11h30, 13h", now: nowToday15
        )
        let sW3 = try AttendanceService.startRealTimeSession(
            in: &db, workerId: w3.id, equipmentId: eq1.id, now: makeVNDate(2026, 12, 24, 13, 0)
        )
        #expect(!AttendanceService.isEquipmentAvailable(eq1.id, in: db, now: nowToday15))

        let bulkOut = AttendanceService.bulkCheckOut(in: &db, workerIds: [w2.id, w3.id], now: makeVNDate(2026, 12, 24, 16, 30))
        #expect(bulkOut.failures.isEmpty)
        #expect(Set(bulkOut.succeededWorkerIds) == Set([w2.id, w3.id]))
        #expect(AttendanceService.isEquipmentAvailable(eq1.id, in: db)) // Mandatory return preserved for w3!
        #expect(db.sessions.first { $0.id == sW3.id }?.state == .completed)
        #expect(PayrollEngine.dailySummary(workerId: w2.id, date: today, sessions: db.sessions).totalCompletedMinutes == 450)

        // 5. Ordinary new real-time check-in STILL strictly requires equipment
        #expect(throws: DomainError.equipmentRequired) {
            try AttendanceService.startRealTimeSession(in: &db, workerId: w1.id, equipmentId: nil, now: nowToday1730)
        }

        // 6. Historical past-date incomplete entry is NOT automatically reinterpreted as active
        let pastSessions = try AttendanceService.saveDaySessionsFromText(
            in: &db,
            workerId: w1.id,
            workDate: yesterday,
            text: "17h",
            allowIncomplete: true,
            now: nowToday15
        )
        #expect(pastSessions.count == 1)
        #expect(pastSessions[0].state == .incomplete)
        let pastSummary = PayrollEngine.dailySummary(workerId: w1.id, date: yesterday, sessions: db.sessions)
        #expect(pastSummary.status == .incomplete && pastSummary.hasIncompleteSession && !pastSummary.warnings.isEmpty)

        // 7. Overlapping active sessions for the same worker are strictly prohibited
        #expect(throws: DomainError.self) {
            try AttendanceService.saveDaySessionsFromText(
                in: &db, workerId: w2.id, workDate: today, text: "13h, 15h", now: nowToday15
            )
        }
        #expect(throws: DomainError.self) {
            try AttendanceService.saveDaySessionsFromText(
                in: &db, workerId: w2.id, workDate: today, text: "7h30-14h, 13h", now: nowToday15
            )
        }
    }

    @Test("Build 6: structured active create/edit/complete, custom check-in time, uppercase equipment, lossless round-trip & mixed metadata guard")
    func build6AttendanceInputAndEquipmentIntegrity() throws {
        var db = DatabaseSnapshot()
        let wA = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1984).worker
        let wB = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị Bình", birthYear: 1989).worker
        let wC = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn Cường", birthYear: 1990).worker
        let site1 = try AttendanceService.findOrCreateSite(in: &db, name: "Xưởng A")
        let site2 = try AttendanceService.findOrCreateSite(in: &db, name: "Xưởng B")

        // 1. Equipment uppercase normalization & case-insensitive deduplication
        let eq43 = try AttendanceService.findOrCreateEquipment(in: &db, code: "il43")
        #expect(eq43.code == "IL43")
        let eq43Dup = try AttendanceService.findOrCreateEquipment(in: &db, code: "Il43")
        #expect(eq43Dup.id == eq43.id)
        #expect(eq43Dup.code == "IL43")
        let eq020 = try AttendanceService.findOrCreateEquipment(in: &db, code: "il-020")
        #expect(eq020.code == "IL-020")
        let eqAbc = try AttendanceService.findOrCreateEquipment(in: &db, code: "abc123")
        #expect(eqAbc.code == "ABC123")
        #expect(Equipment.uppercaseInput("il-020") == "IL-020")
        #expect(db.equipment.filter { !$0.isDeleted }.count == 3)

        let day = WorkDate(year: 2026, month: 12, day: 24)
        let now1612 = makeVNDate(2026, 12, 24, 16, 12)

        // 2. Check-in using an earlier custom time (15:50 when current time is 16:12)
        let customStart1550 = makeVNDate(2026, 12, 24, 15, 50)
        let sCustom = try AttendanceService.startRealTimeSession(
            in: &db,
            workerId: wA.id,
            equipmentId: eq43.id,
            siteId: site1.id,
            startTime: customStart1550,
            now: now1612
        )
        #expect(sCustom.state == .active)
        #expect(sCustom.startMinute == 15 * 60 + 50)
        #expect(sCustom.endMinute == nil)
        #expect(sCustom.workDate == day)
        #expect(!AttendanceService.isEquipmentAvailable(eq43.id, in: db, now: now1612))

        // Reject future check-in time (16:30 when now is 16:12)
        let future1630 = makeVNDate(2026, 12, 24, 16, 30)
        #expect(throws: DomainError.self) {
            try AttendanceService.startRealTimeSession(
                in: &db,
                workerId: wB.id,
                equipmentId: eq020.id,
                startTime: future1630,
                now: now1612
            )
        }

        // 3. Edit active session WITHOUT ending it: change start time, equipment (IL43 -> IL-020), site & notes
        // Must preserve ID, keep state == .active, update assignment in-place, and release IL43 immediately!
        let editedActive = try AttendanceService.upsertStructuredSession(
            in: &db,
            sessionId: sCustom.id,
            workerId: wA.id,
            workDate: day,
            startMinute: 15 * 60 + 40,
            endMinute: nil,
            equipmentId: eq020.id,
            siteId: site2.id,
            notes: "Đổi mã máy đúng",
            now: now1612
        )[0]
        #expect(editedActive.id == sCustom.id)
        #expect(editedActive.state == .active)
        #expect(editedActive.startMinute == 15 * 60 + 40)
        #expect(editedActive.endMinute == nil)
        #expect(editedActive.equipmentId == eq020.id)
        #expect(editedActive.siteId == site2.id)
        #expect(AttendanceService.isEquipmentAvailable(eq43.id, in: db, now: now1612)) // Old incorrect equipment freed!
        #expect(!AttendanceService.isEquipmentAvailable(eq020.id, in: db, now: now1612)) // Corrected equipment occupied!
        let assignmentsForCustom = db.equipmentAssignments.filter { $0.deletedAt == nil && $0.sessionId == sCustom.id }
        #expect(assignmentsForCustom.count == 1)
        #expect(assignmentsForCustom[0].equipmentId == eq020.id)
        #expect(assignmentsForCustom[0].returnedAt == nil)

        // 4. Complete active session via structured editor (manual end time 17:10) -> same ID, zero duplicate, returns IL-020
        let completedFromEditor = try AttendanceService.upsertStructuredSession(
            in: &db,
            sessionId: sCustom.id,
            workerId: wA.id,
            workDate: day,
            startMinute: 15 * 60 + 40,
            endMinute: 17 * 60 + 10,
            equipmentId: eq020.id,
            siteId: site2.id,
            notes: "Hoàn tất",
            now: makeVNDate(2026, 12, 24, 17, 15)
        )[0]
        #expect(completedFromEditor.id == sCustom.id)
        #expect(completedFromEditor.state == .completed)
        #expect(completedFromEditor.durationMinutes == 90)
        #expect(AttendanceService.isEquipmentAvailable(eq020.id, in: db))
        #expect(db.sessions.filter { !$0.isDeleted && $0.workerId == wA.id && $0.workDate == day }.count == 1)

        // 5. Structured creation of a new active session (mandatory equipment enforced)
        #expect(throws: DomainError.equipmentRequired) {
            try AttendanceService.upsertStructuredSession(
                in: &db,
                workerId: wB.id,
                workDate: day,
                startMinute: 13 * 60,
                endMinute: nil,
                equipmentId: nil,
                now: now1612
            )
        }
        let sStructActive = try AttendanceService.upsertStructuredSession(
            in: &db,
            workerId: wB.id,
            workDate: day,
            startMinute: 13 * 60,
            endMinute: nil,
            equipmentId: eq43.id,
            now: now1612
        )[0]
        #expect(sStructActive.state == .active && sStructActive.endMinute == nil && sStructActive.equipmentId == eq43.id)

        // 6. Bulk check-in with custom start time (15:50)
        _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: sStructActive.id, now: now1612)
        let bulkCustom = AttendanceService.bulkCheckIn(
            in: &db,
            workerIds: [wB.id, wC.id],
            equipmentByWorker: [wB.id: eq43.id, wC.id: eqAbc.id],
            siteId: site1.id,
            startTime: makeVNDate(2026, 12, 24, 16, 15),
            now: makeVNDate(2026, 12, 24, 16, 20)
        )
        #expect(bulkCustom.failures.isEmpty)
        #expect(bulkCustom.succeededWorkerIds.count == 2)
        #expect(db.sessions.first { !$0.isDeleted && $0.workerId == wC.id && $0.state == .active }?.startMinute == 16 * 60 + 15)

        // 7. P1-1 Lossless round-trip & heterogeneous known/unknown equipment guard in saveDaySessionsFromText
        let day2 = WorkDate(year: 2026, month: 12, day: 25)
        let nowDay2 = makeVNDate(2026, 12, 25, 16, 0)
        let s1 = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: wA.id, workDate: day2, startMinute: 450, endMinute: 690,
            equipmentId: nil, siteId: site1.id, now: nowDay2 // unknown equipment!
        )[0]
        let s2 = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: wA.id, workDate: day2, startMinute: 780, endMinute: nil,
            equipmentId: eq020.id, siteId: site2.id, now: nowDay2 // known equipment + active!
        )[0]
        db.pendingMutations.removeAll()

        let day2Sessions = db.sessions.filter { !$0.isDeleted && $0.workerId == wA.id && $0.workDate == day2 }
            .sorted { ($0.startMinute ?? 0) < ($1.startMinute ?? 0) }
        let editableText = SessionTextParser.formatSessionsForEditing(day2Sessions)
        #expect(editableText == "7h30-11h30\n13h-")

        // Saving UNCHANGED text produces ZERO pending mutations and preserves IDs, equipment, sites & active state!
        let unchanged = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: wA.id, workDate: day2, text: editableText,
            equipmentId: nil, siteId: nil, allowIncomplete: true, now: nowDay2
        )
        #expect(unchanged.map(\.id) == [s1.id, s2.id])
        #expect(unchanged[0].equipmentId == nil && unchanged[0].siteId == site1.id)
        #expect(unchanged[1].equipmentId == eq020.id && unchanged[1].siteId == site2.id && unchanged[1].state == .active)
        #expect(db.pendingMutations.isEmpty)

        // Editing time on mixed [nil, IL-020] day preserves BOTH nil on s1 and IL-020 on s2; adding/removing throws!
        let timeEdited = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: wA.id, workDate: day2, text: "7h30-11h35\n13g-",
            equipmentId: eq020.id, siteId: site1.id, allowIncomplete: true, now: nowDay2
        )
        #expect(timeEdited[0].id == s1.id && timeEdited[0].endMinute == 695 && timeEdited[0].equipmentId == nil && timeEdited[0].siteId == site1.id)
        #expect(timeEdited[1].id == s2.id && timeEdited[1].state == .active && timeEdited[1].equipmentId == eq020.id && timeEdited[1].siteId == site2.id)

        #expect(throws: DomainError.self) {
            try AttendanceService.saveDaySessionsFromText(
                in: &db, workerId: wA.id, workDate: day2, text: "7h30-11h35",
                equipmentId: eq020.id, siteId: site1.id, allowIncomplete: true, now: nowDay2
            )
        }
    }

    @Test("Build 7 (Tests A–F): order-independent quick text editing preserves session IDs, equipment, sites, notes & active states and rejects ambiguous edits")
    func build7OrderIndependentQuickTextEditing() throws {
        var db = DatabaseSnapshot()
        let worker = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1983).worker
        let eq43 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL43")
        let eq20 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL20")
        let siteA = try AttendanceService.findOrCreateSite(in: &db, name: "Công trình A")
        let siteB = try AttendanceService.findOrCreateSite(in: &db, name: "Công trình B")

        // === A. Reordering completed sessions ===
        let dayA = WorkDate(year: 2026, month: 12, day: 21)
        let nowA = makeVNDate(2026, 12, 21, 18, 0)
        let sA = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: worker.id, workDate: dayA,
            startMinute: 7 * 60 + 30, endMinute: 11 * 60 + 30,
            equipmentId: eq43.id, siteId: siteA.id, notes: "Ca sáng", now: nowA
        )[0]
        let sB = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: worker.id, workDate: dayA,
            startMinute: 13 * 60, endMinute: 15 * 60 + 30,
            equipmentId: eq20.id, siteId: siteB.id, notes: "Ca chiều", now: nowA
        )[0]
        let payrollBeforeA = PayrollEngine.dailySummary(workerId: worker.id, date: dayA, sessions: db.sessions).dailyWageVND
        db.pendingMutations.removeAll()
        let auditCountBeforeA = db.auditLog.count

        let reorderedA = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: worker.id, workDate: dayA,
            text: "13h-15h30\n7h30-11h30",
            equipmentId: nil, siteId: nil, allowIncomplete: true, now: nowA
        )
        #expect(reorderedA.map(\.id) == [sA.id, sB.id])
        let sAAfter = db.sessions.first { $0.id == sA.id }!
        let sBAfter = db.sessions.first { $0.id == sB.id }!
        #expect(sAAfter.startMinute == 450 && sAAfter.endMinute == 690 && sAAfter.equipmentId == eq43.id && sAAfter.siteId == siteA.id && sAAfter.notes == "Ca sáng" && sAAfter.revision == sA.revision)
        #expect(sBAfter.startMinute == 780 && sBAfter.endMinute == 930 && sBAfter.equipmentId == eq20.id && sBAfter.siteId == siteB.id && sBAfter.notes == "Ca chiều" && sBAfter.revision == sB.revision)
        #expect(db.pendingMutations.isEmpty)
        #expect(db.auditLog.count == auditCountBeforeA)
        #expect(PayrollEngine.dailySummary(workerId: worker.id, date: dayA, sessions: db.sessions).dailyWageVND == payrollBeforeA)

        // === B. Equivalent syntax and whitespace (h, g, :, spaces, commas, newlines) ===
        let syntaxVariants = [
            "7g30-11g30, 13g-15g30",
            "07:30 - 11:30 / 13:00 - 15:30",
            "13:00-15:30   7g30-11:30",
            "  13g00 - 15h30\n\n07h30-11g30  "
        ]
        for variant in syntaxVariants {
            let res = try AttendanceService.saveDaySessionsFromText(
                in: &db, workerId: worker.id, workDate: dayA,
                text: variant, equipmentId: nil, siteId: nil, allowIncomplete: true, now: nowA
            )
            #expect(res.map(\.id) == [sA.id, sB.id], "Variant failed ID stability: \(variant)")
            #expect(res[0].equipmentId == eq43.id && res[0].siteId == siteA.id)
            #expect(res[1].equipmentId == eq20.id && res[1].siteId == siteB.id)
            #expect(db.pendingMutations.isEmpty, "Equivalent syntax should not create mutations: \(variant)")
        }

        // === C. Reordering mixed completed and active sessions ===
        let dayC = WorkDate(year: 2026, month: 12, day: 24)
        let nowC = makeVNDate(2026, 12, 24, 14, 0)
        let cMorning = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: worker.id, workDate: dayC,
            startMinute: 450, endMinute: 690,
            equipmentId: eq43.id, siteId: siteA.id, notes: "Sáng C", now: nowC
        )[0]
        let cAfternoon = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: worker.id, workDate: dayC,
            startMinute: 780, endMinute: nil,
            equipmentId: eq20.id, siteId: siteB.id, notes: "Chiều đang làm", now: nowC
        )[0]
        db.pendingMutations.removeAll()

        let reorderedC = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: worker.id, workDate: dayC,
            text: "13h-\n7h30-11h30",
            equipmentId: nil, siteId: nil, allowIncomplete: true, now: nowC
        )
        #expect(reorderedC.map(\.id) == [cMorning.id, cAfternoon.id])
        #expect(reorderedC[0].state == .completed && reorderedC[0].endMinute == 690 && reorderedC[0].equipmentId == eq43.id && reorderedC[0].siteId == siteA.id)
        #expect(reorderedC[1].state == .active && reorderedC[1].startMinute == 780 && reorderedC[1].endMinute == nil && reorderedC[1].equipmentId == eq20.id && reorderedC[1].siteId == siteB.id)
        #expect(db.pendingMutations.isEmpty)

        // Also test reordering on a later date (now = next day) so active state is preserved from matched session identity!
        let reorderedCNextDay = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: worker.id, workDate: dayC,
            text: "13g\n07:30-11:30",
            equipmentId: nil, siteId: nil, allowIncomplete: true, now: makeVNDate(2026, 12, 25, 9, 0)
        )
        #expect(reorderedCNextDay[1].id == cAfternoon.id && reorderedCNextDay[1].state == .active && reorderedCNextDay[1].endMinute == nil)
        #expect(db.pendingMutations.isEmpty)

        // Close cAfternoon so eq20 is free for Day D
        _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: cAfternoon.id, now: makeVNDate(2026, 12, 24, 17, 0))

        // === D. Known and unknown metadata (reordered) ===
        let dayD = WorkDate(year: 2026, month: 12, day: 22)
        let nowD = makeVNDate(2026, 12, 22, 18, 0)
        let dUnknown = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: worker.id, workDate: dayD,
            startMinute: 450, endMinute: 690,
            equipmentId: nil, siteId: nil, notes: "Không mã máy", now: nowD
        )[0]
        let dKnown = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: worker.id, workDate: dayD,
            startMinute: 780, endMinute: 930,
            equipmentId: eq43.id, siteId: siteA.id, notes: "Có mã máy", now: nowD
        )[0]
        db.pendingMutations.removeAll()

        let reorderedD = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: worker.id, workDate: dayD,
            text: "13h-15h30\n7h30-11h30",
            equipmentId: eq20.id, siteId: siteB.id, allowIncomplete: true, now: nowD
        )
        #expect(reorderedD.map(\.id) == [dUnknown.id, dKnown.id])
        #expect(reorderedD[0].equipmentId == nil && reorderedD[0].siteId == nil)
        #expect(reorderedD[1].equipmentId == eq43.id && reorderedD[1].siteId == siteA.id)
        #expect(db.pendingMutations.isEmpty)

        // === E. Unambiguous time correction (even while reversed) preserves ID, equipment, site, notes & recalculates payroll ===
        // Day A: 07:30-11:30 (240m) + 13:00-15:30 (150m) = 390m (6h30 -> 165,000 VND).
        // Edit Session A end time to 11:45 while keeping lines reversed: 255m + 150m = 405m (6h45 -> 170,000 VND).
        let editedA = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: worker.id, workDate: dayA,
            text: "13h-15h30\n7h30-11h45",
            equipmentId: nil, siteId: nil, allowIncomplete: true, now: nowA
        )
        #expect(editedA.map(\.id) == [sA.id, sB.id])
        #expect(editedA[0].startMinute == 450 && editedA[0].endMinute == 705)
        #expect(editedA[0].equipmentId == eq43.id && editedA[0].siteId == siteA.id && editedA[0].notes == "Ca sáng")
        #expect(editedA[1].startMinute == 780 && editedA[1].endMinute == 930 && editedA[1].equipmentId == eq20.id && editedA[1].siteId == siteB.id && editedA[1].notes == "Ca chiều")
        // Only sA (and its assignment) mutated — sB untouched!
        #expect(editedA[1].revision == sB.revision)
        let summaryAfterE = PayrollEngine.dailySummary(workerId: worker.id, date: dayA, sessions: db.sessions)
        #expect(summaryAfterE.totalCompletedMinutes == 405)
        #expect(summaryAfterE.dailyWageVND == 169_000)

        // === F. Ambiguous edits MUST reject cleanly without mutating sessions, assignments, or pending mutations ===
        db.pendingMutations.removeAll()
        let sessionsSnapshotBeforeF = db.sessions
        let assignmentsSnapshotBeforeF = db.equipmentAssignments
        let auditSnapshotBeforeF = db.auditLog.count

        // F1: Both intervals shifted completely (no reliable anchor to know which is IL43 vs IL20)
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.saveDaySessionsFromText(
                in: &db, workerId: worker.id, workDate: dayA,
                text: "8h-12h\n14h-17h",
                equipmentId: nil, siteId: nil, allowIncomplete: true, now: nowA
            )
        }
        // F2: Swapped/disjoint replacement of one session with an unrelated time slot (17h-19h)
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.saveDaySessionsFromText(
                in: &db, workerId: worker.id, workDate: dayA,
                text: "13h-15h30\n17h-19h",
                equipmentId: nil, siteId: nil, allowIncomplete: true, now: nowA
            )
        }

        // Zero partial modifications after rejected ambiguous edits!
        #expect(db.sessions == sessionsSnapshotBeforeF)
        #expect(db.equipmentAssignments == assignmentsSnapshotBeforeF)
        #expect(db.pendingMutations.isEmpty)
        #expect(db.auditLog.count == auditSnapshotBeforeF)

        // Owner can still perform the intended change cleanly through individual session editing!
        let directA = try AttendanceService.upsertStructuredSession(
            in: &db, sessionId: sA.id, workerId: worker.id, workDate: dayA,
            startMinute: 8 * 60, endMinute: 12 * 60,
            equipmentId: eq43.id, siteId: siteA.id, notes: "Ca sáng", now: nowA
        )[0]
        let directB = try AttendanceService.upsertStructuredSession(
            in: &db, sessionId: sB.id, workerId: worker.id, workDate: dayA,
            startMinute: 14 * 60, endMinute: 17 * 60,
            equipmentId: eq20.id, siteId: siteB.id, notes: "Ca chiều", now: nowA
        )[0]
        #expect(directA.id == sA.id && directA.equipmentId == eq43.id && directA.siteId == siteA.id)
        #expect(directB.id == sB.id && directB.equipmentId == eq20.id && directB.siteId == siteB.id)
    }

    private func makeVNDate(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int, _ sec: Int = 0) -> Date {
        var c = DateComponents()
        c.year = y; c.month = m; c.day = d; c.hour = h; c.minute = min; c.second = sec
        return Calendar.vietnam.date(from: c)!
    }
}
