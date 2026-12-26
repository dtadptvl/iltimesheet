import Foundation
import Testing
@testable import ILTimesheetCore

@Suite("Performance Benchmark (200 Workers, 200 Equipment, 4,000+ Sessions)")
struct PerformanceBenchmarkTests {

    static func makeLargeWorkload() -> (db: DatabaseSnapshot, siteId: UUID, today: WorkDate) {
        var db = DatabaseSnapshot()
        let site = WorkSite(name: "Trịnh Xá")
        db.sites.append(site)

        let today = WorkDate(year: 2026, month: 12, day: 26)
        let firstNames = ["Nguyễn", "Trần", "Lê", "Phạm", "Hoàng", "Huỳnh", "Phan", "Vũ", "Đặng", "Bùi"]
        let middleNames = ["Văn", "Thị", "Minh", "Quốc", "Thanh", "Ngọc", "Đức", "Hồng", "Xuân", "Hoài"]
        let givenNames = ["An", "Bình", "Châu", "Dũng", "Giang", "Hà", "Hải", "Hằng", "Hiến", "Hoa",
                          "Hùng", "Khánh", "Lan", "Linh", "Long", "Mai", "Nam", "Nga", "Phong", "Quân"]

        var workers: [Worker] = []
        workers.reserveCapacity(200)
        for i in 0..<200 {
            let fn = firstNames[i % firstNames.count]
            let mn = middleNames[(i / 10) % middleNames.count]
            let gn = givenNames[i % givenNames.count]
            let suffix = i >= 20 ? " \(i / 20)" : ""
            let w = Worker(
                fullName: "\(fn) \(mn) \(gn)\(suffix)",
                birthYear: 1965 + (i % 35),
                cccd: i % 3 == 0 ? String(format: "001085%06d", i + 1) : nil,
                siteId: site.id
            )
            workers.append(w)
        }
        db.workers = workers

        var equipment: [Equipment] = []
        equipment.reserveCapacity(200)
        for i in 1...200 {
            equipment.append(Equipment(code: String(format: "IL%02d", i), siteId: site.id))
        }
        db.equipment = equipment

        // 4,000 historical completed sessions (20 days x 200 workers) + 4,000 assignments
        var sessions: [AttendanceSession] = []
        sessions.reserveCapacity(4050)
        var assignments: [EquipmentAssignment] = []
        assignments.reserveCapacity(4050)

        let baseDate = today.toStartOfDayDate()
        for dayOffset in 1...20 {
            let workDate = today.addingDays(-dayOffset)
            let dayStart = workDate.toStartOfDayDate()
            for idx in 0..<200 {
                let w = workers[idx]
                let eq = equipment[idx]
                let startM = 450 + (idx % 4) * 15
                let endM = 930 + (idx % 3) * 30
                let s = AttendanceSession(
                    workerId: w.id,
                    workDate: workDate,
                    startMinute: startM,
                    endMinute: endM,
                    state: .completed,
                    shift: .morning,
                    equipmentId: eq.id,
                    siteId: site.id,
                    source: .iosApp
                )
                sessions.append(s)
                assignments.append(EquipmentAssignment(
                    equipmentId: eq.id,
                    workerId: w.id,
                    workDate: workDate,
                    sessionId: s.id,
                    assignedAt: dayStart.addingTimeInterval(TimeInterval(startM * 60)),
                    returnedAt: dayStart.addingTimeInterval(TimeInterval(endM * 60)),
                    siteId: site.id
                ))
            }
        }

        // 25 active sessions today + 25 active custody assignments
        for idx in 0..<25 {
            let w = workers[idx]
            let eq = equipment[idx]
            let s = AttendanceSession(
                workerId: w.id,
                workDate: today,
                startMinute: 450,
                endMinute: nil,
                state: .active,
                shift: .morning,
                equipmentId: eq.id,
                siteId: site.id,
                source: .iosApp
            )
            sessions.append(s)
            assignments.append(EquipmentAssignment(
                equipmentId: eq.id,
                workerId: w.id,
                workDate: today,
                sessionId: s.id,
                assignedAt: baseDate.addingTimeInterval(450 * 60),
                returnedAt: nil,
                siteId: site.id
            ))
        }

        db.sessions = sessions
        db.equipmentAssignments = assignments
        return (db, site.id, today)
    }

    @Test("Benchmark 200w / 200eq / 4025s + 20 consecutive worker additions")
    func benchmarkRepresentativeWorkload() throws {
        var (db, siteId, today) = Self.makeLargeWorkload()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("il-perf-bench-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = LocalDatabaseStore(directoryURL: tempDir)
        let clock = ContinuousClock()

        func ms(_ d: Duration) -> Double {
            Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15
        }

        // 1. Initial save + cold load
        let initialSaveDur = try clock.measure {
            try store.save(db)
        }
        print(String(format: "[BENCH] 1. Initial save(db): %.2f ms", ms(initialSaveDur))); fflush(stdout)
        let coldLoadDur = try clock.measure {
            _ = try store.load()
        }
        print(String(format: "[BENCH] 2. Cold load(db): %.2f ms", ms(coldLoadDur))); fflush(stdout)

        // 2. 20 consecutive worker creations + durable save (mirrors AppStore.createWorkerResult)
        var createSaveDurations: [Double] = []
        let total20CreateSaveDur = try clock.measure {
            for i in 1...20 {
                let d = try clock.measure {
                    _ = try AttendanceService.createWorker(
                        in: &db,
                        fullName: "Nguyễn Mới \(i)",
                        birthYear: 1990 + (i % 10),
                        cccd: nil,
                        siteId: siteId,
                        notes: ""
                    )
                    try store.save(db)
                }
                createSaveDurations.append(ms(d))
            }
        }
        print(String(format: "[BENCH] 3. 20x createWorker + save(db): %.2f ms", ms(total20CreateSaveDur))); fflush(stdout)

        // 3. Equipment availability lookup (single call vs 23 calls simulating old uncached BulkCheckIn row scan)
        let singleAvailDur = clock.measure {
            _ = AttendanceService.equipmentAvailability(in: db, siteId: siteId)
        }
        print(String(format: "[BENCH] 4. equipmentAvailability (1x): %.2f ms", ms(singleAvailDur))); fflush(stdout)
        let repeated23AvailDur = clock.measure {
            for _ in 0..<23 {
                _ = AttendanceService.equipmentAvailability(in: db, siteId: siteId)
            }
        }
        print(String(format: "[BENCH] 5. equipmentAvailability (23x): %.2f ms", ms(repeated23AvailDur))); fflush(stdout)

        // 4. VietnameseSearch over 220 workers
        let searchWorkersDur = clock.measure {
            _ = VietnameseSearch.searchWorkers(query: "", in: db.workers, siteId: siteId)
        }
        print(String(format: "[BENCH] 6. VietnameseSearch (220w): %.2f ms", ms(searchWorkersDur))); fflush(stdout)

        // 5. Payroll weekly calculation across all 220 workers (batch pre-indexed O(S+P+W))
        let weekStart = WorkDate(year: 2026, month: 12, day: 20)
        let payrollAllWorkersDur = clock.measure {
            _ = PayrollEngine.weeklyPayrolls(
                for: db.workers,
                weekStart: weekStart,
                sessions: db.sessions,
                payments: db.payments,
                equipment: db.equipment,
                sites: db.sites,
                rules: db.payrollRules,
                siteId: siteId,
                legacyDefaultSiteId: siteId
            )
        }
        print(String(format: "[BENCH] 7. Payroll weekly batch (220w, 1x): %.2f ms", ms(payrollAllWorkersDur))); fflush(stdout)

        // 6. Daily attendance snapshot (200 workers on yesterday, single-pass grouped)
        let yesterday = today.addingDays(-1)
        let dailySnapshotDur = clock.measure {
            let daySessions = db.sessions.filter { !$0.isDeleted && $0.workDate == yesterday }
            let byWorker = Dictionary(grouping: daySessions, by: \.workerId)
            let candidates = db.workers.filter { byWorker[$0.id] != nil }
            _ = candidates.map { w in
                PayrollEngine.dailySummary(
                    workerId: w.id,
                    date: yesterday,
                    sessions: byWorker[w.id] ?? [],
                    rules: db.payrollRules
                )
            }
        }
        print(String(format: "[BENCH] 8. Daily summary (200w day): %.2f ms", ms(dailySnapshotDur))); fflush(stdout)

        let fileSizeKB = (try? FileManager.default.attributesOfItem(atPath: store.primaryURL.path)[.size] as? Int).map { Double($0) / 1024.0 } ?? 0
        let avgCreateSave = createSaveDurations.reduce(0, +) / Double(createSaveDurations.count)
        let p95CreateSave = createSaveDurations.sorted()[Int(Double(createSaveDurations.count - 1) * 0.95)]

        print(String(format: """
        === PERF_BENCHMARK_RESULT ===
        Dataset: %d workers, %d equipment, %d sessions, %d assignments, JSON=%.1f KB
        1. Initial save(db):              %.2f ms
        2. Cold load(db):                 %.2f ms
        3. 20x createWorker + save(db):   %.2f ms total (avg %.2f ms/op, p95 %.2f ms/op)
        4. equipmentAvailability (1x):    %.2f ms
        5. equipmentAvailability (23x):   %.2f ms  [old BulkCheckIn 20-selected redraw]
        6. VietnameseSearch (220w):       %.2f ms
        7. Payroll weekly (220w, 1x):     %.2f ms  [old PayrollTabView did 8x = %.2f ms/render]
        8. Daily summary (200w day):      %.2f ms
        =============================
        """,
        db.workers.count, db.equipment.count, db.sessions.count, db.equipmentAssignments.count, fileSizeKB,
        ms(initialSaveDur),
        ms(coldLoadDur),
        ms(total20CreateSaveDur), avgCreateSave, p95CreateSave,
        ms(singleAvailDur),
        ms(repeated23AvailDur),
        ms(searchWorkersDur),
        ms(payrollAllWorkersDur), ms(payrollAllWorkersDur) * 8.0,
        ms(dailySnapshotDur)))

        #expect(db.workers.count >= 202)
    }
}
