import Testing
import Foundation
@testable import ILTimesheetCore

@Suite("Workflows, Reporting, Export/Import & Scale")
struct WorkflowAndReportingTests {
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

    @Test("Equipment deduplication, conflict prevention, break retention, and equipment switching")
    func equipmentDirectoryConflictPreventionBreakRetentionAndSwitch() throws {
        var db = DatabaseSnapshot()
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Phạm Văn Hùng", birthYear: 1980).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Hoàng Văn Nam", birthYear: 1984).worker

        let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "m01")
        let eq1Dup = try AttendanceService.findOrCreateEquipment(in: &db, code: "  M01 ")
        #expect(eq1.id == eq1Dup.id)
        #expect(db.equipment.count == 1)

        let eq2 = try AttendanceService.findOrCreateEquipment(in: &db, code: "M02")

        let s1 = try AttendanceService.startRealTimeSession(in: &db, workerId: w1.id, equipmentId: eq1.id, now: makeVNDate(2026, 12, 21, 7, 0))

        #expect(throws: DomainError.self) {
            _ = try AttendanceService.startRealTimeSession(in: &db, workerId: w2.id, equipmentId: eq1.id, now: makeVNDate(2026, 12, 21, 8, 0))
        }

        // Temporary break retaining equipment
        _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: s1.id, returnEquipment: false, now: makeVNDate(2026, 12, 21, 9, 30))
        let availDuringBreak = AttendanceService.equipmentAvailability(in: db)
        #expect(availDuringBreak.occupied.count == 1)
        #expect(availDuringBreak.occupied[0].equipment.id == eq1.id)
        #expect(availDuringBreak.available.map(\.id) == [eq2.id])

        #expect(throws: DomainError.self) {
            _ = try AttendanceService.assignEquipment(in: &db, equipmentId: eq1.id, to: w2.id, now: makeVNDate(2026, 12, 21, 9, 45))
        }

        // Switch to M02 -> releases M01
        let s2 = try AttendanceService.startRealTimeSession(in: &db, workerId: w1.id, equipmentId: eq2.id, now: makeVNDate(2026, 12, 21, 10, 0))
        _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: s2.id, returnEquipment: true, now: makeVNDate(2026, 12, 21, 12, 0))

        let w2Assign = try AttendanceService.assignEquipment(in: &db, equipmentId: eq1.id, to: w2.id, now: makeVNDate(2026, 12, 21, 12, 15))
        #expect(w2Assign.workerId == w2.id)
        #expect(db.equipmentAssignments.count == 3)
    }

    @Test("Real-time midnight crossing split and bulk check-in/check-out")
    func realTimeMidnightSplitAndBulkOperations() throws {
        var db = DatabaseSnapshot()
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Vũ Văn Khánh", birthYear: 1991).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Bùi Thị Lan", birthYear: 1992).worker

        let checkInRes = AttendanceService.bulkCheckIn(in: &db, workerIds: [w1.id, w2.id], now: makeVNDate(2026, 12, 21, 22, 0))
        #expect(checkInRes.succeededWorkerIds.count == 2)
        #expect(checkInRes.failures.isEmpty)

        let checkOutRes = AttendanceService.bulkCheckOut(in: &db, workerIds: [w1.id, w2.id], now: makeVNDate(2026, 12, 22, 2, 0))
        #expect(checkOutRes.succeededWorkerIds.count == 2)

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

        // Post-payment upward correction (8h -> 9h)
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

        // Post-payment downward correction (9h -> 4h) -> overpaid adjustment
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

    @Test("Multi-site same-day reporting preserves daily 8h threshold and reconciles across periods")
    func multiSiteSameDayReportingPreservesDailyThresholdAndReconciles() throws {
        var db = DatabaseSnapshot()
        let worker = try AttendanceService.createWorker(in: &db, fullName: "Đỗ Văn Phúc", birthYear: 1989).worker
        let siteA = try AttendanceService.findOrCreateSite(in: &db, name: "Khu A")
        let siteB = try AttendanceService.findOrCreateSite(in: &db, name: "Khu B")
        let monday = WorkDate(year: 2026, month: 12, day: 21)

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

        #expect(allReport.totalPayrollVND == 270_000)
        #expect(siteAReport.totalPayrollVND == 150_000)
        #expect(siteBReport.totalPayrollVND == 120_000)
        #expect(siteAReport.totalPayrollVND + siteBReport.totalPayrollVND == allReport.totalPayrollVND)

        let monthReport = ReportingEngine.generate(query: .month(year: 2026, month: 12), db: db)
        let quarterReport = ReportingEngine.generate(query: .quarter(year: 2026, quarter: 4), db: db)
        let yearReport = ReportingEngine.generate(query: .year(2026), db: db)
        #expect(monthReport.totalPayrollVND == 270_000)
        #expect(quarterReport.totalPayrollVND == 270_000)
        #expect(yearReport.totalPayrollVND == 270_000)
        #expect(yearReport.timeSeries.count == 12)
        #expect(monthReport.isReconciled && quarterReport.isReconciled && yearReport.isReconciled)
    }

    @Test("CSV & XLSX export, synthetic XLSX import preserving incomplete times, backup/restore, and persistence")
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
        #expect(csvStr.contains("135000"))

        let xlsxData = ReportExporter.exportWeeklyXLSX(payrolls: payrolls, weekStart: monday)
        #expect(xlsxData.count > 300)
        #expect(xlsxData[0] == 0x50)
        #expect(xlsxData[1] == 0x4B)

        let syntheticWorkbook = SimpleXLSXWriter.buildWorkbook(sheets: [
            (name: "Chấm công", rows: [
                [.string("CHẤM CÔNG & LƯƠNG TUẦN")],
                [.string("Tuần bắt đầu"), .string("21/12/2026")],
                [], [],
                [.string("Họ và tên"), .string("Mã máy"), .string("Thứ 2"), .string("Thứ 3"), .string("Thứ 4"), .string("Thứ 5"), .string("Thứ 6"), .string("Thứ 7"), .string("Chủ nhật")],
                [.string(""), .string(""), .string("21/12"), .string("22/12"), .string("23/12"), .string("24/12"), .string("25/12"), .string("26/12"), .string("27/12")],
                [.string("Trần Văn Mẫu"), .string("M05"), .string("13h30-17h"), .string(""), .string("17h")]
            ])
        ])
        var importedDB = DatabaseSnapshot()
        let importReport = try WeeklyXLSXImporter.importWeeklyWorkbook(data: syntheticWorkbook, into: &importedDB)
        #expect(importReport.importedWorkersCount == 1)
        #expect(importReport.importedSessionsCount == 2)
        #expect(importReport.incompleteSessionsCount == 1)
        let incompleteSession = importedDB.sessions.first { $0.state == .incomplete }
        #expect(incompleteSession?.rawInputText == "17h")
        #expect(incompleteSession?.endMinute == nil)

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

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il_test_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = LocalDatabaseStore(directoryURL: tmpDir)
        try store.save(db)
        let reloaded = try store.load()
        #expect(reloaded.workers.map(\.id) == db.workers.map(\.id))
        #expect(reloaded.workers.map(\.fullName) == db.workers.map(\.fullName))
        #expect(reloaded.sessions.map(\.id) == db.sessions.map(\.id))
        #expect(reloaded.sessions.map(\.durationMinutes) == db.sessions.map(\.durationMinutes))
    }

    @Test("Scale workload: 300 workers x 7 days x 2 sessions")
    func scaleWorkload300Workers() throws {
        var db = DatabaseSnapshot()
        let monday = WorkDate(year: 2026, month: 12, day: 21)
        let site1 = try AttendanceService.findOrCreateSite(in: &db, name: "Xưởng 1")
        let site2 = try AttendanceService.findOrCreateSite(in: &db, name: "Xưởng 2")

        let startTime = Date()
        for i in 1...300 {
            let w = Worker(fullName: "Nhân Công Mẫu \(i)", birthYear: 1965 + (i % 35))
            db.workers.append(w)
            for d in 0..<7 {
                let day = monday.addingDays(d)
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

        let report = ReportingEngine.generate(query: .week(containing: monday), db: db)
        let elapsed = Date().timeIntervalSince(startTime)

        #expect(report.uniqueWorkerCount == 300)
        #expect(report.attendanceDayCount == 2100)
        #expect(report.totalMinutes == 300 * 7 * 510)
        #expect(report.totalPayrollVND == 300 * 7 * 255_000)
        #expect(report.isReconciled)
        #expect(elapsed < 5.0)
    }

    private func makeVNDate(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int, _ sec: Int = 0) -> Date {
        var c = DateComponents()
        c.year = y; c.month = m; c.day = d; c.hour = h; c.minute = min; c.second = sec
        return Calendar.vietnam.date(from: c)!
    }
}
