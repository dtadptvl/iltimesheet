import Testing
import Foundation
@testable import ILTimesheetCore

@Suite("Payroll & Parser Rules")
struct PayrollAndParserTests {
    @Test("All 11 required daily payroll boundary examples + shared fixture parity")
    func allRequiredDailyPayrollAcceptanceExamples() throws {
        // Universal 1,000 VND rounding acceptance examples (v2.7.5)
        let universalCases: [(minutes: Int, expectedVND: Int, label: String)] = [
            (0, 0, "0h00"),
            (60, 25_000, "1h00"),
            (240, 100_000, "4h00"),
            (245, 103_000, "4h05"),
            (270, 113_000, "4h30"),
            (450, 188_000, "7h30"),
            (479, 200_000, "7h59"),
            (480, 240_000, "8h00"),
            (481, 241_000, "8h01"),
            (485, 243_000, "8h05"),
            (510, 255_000, "8h30"),
            (540, 270_000, "9h00")
        ]

        for c in universalCases {
            #expect(PayrollEngine.dailyWageVND(totalMinutes: c.minutes, rule: .v1Default) == c.expectedVND, "v1Default failed for \(c.label)")
            #expect(PayrollEngine.dailyWageVND(totalMinutes: c.minutes, rule: .v2Default) == c.expectedVND, "v2Default failed for \(c.label)")
        }

        // Also verify shared parity fixture file used by Node backend (custom 5,000 VND step math + universal 1,000 VND step)
        struct SharedFixtures: Decodable {
            struct DailyCase: Decodable {
                let label: String
                let minutes: Int
                let expectedRateVND: Int
                let expectedWageVND: Int
            }
            struct WeeklyCase: Decodable {
                let label: String
                let dailyMinutes: [Int]
                let expectedTotalMinutes: Int
                let expectedWeeklyWageVND: Int
            }
            let dailyCases: [DailyCase]
            let weeklyCases: [WeeklyCase]
            let v2DailyCases: [DailyCase]
        }

        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ILTimesheetCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // ILTimesheetCore
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("backend/shared/payroll_fixtures.json")

        let data = try Data(contentsOf: fixtureURL)
        let fixtures = try JSONDecoder().decode(SharedFixtures.self, from: data)
        #expect(fixtures.dailyCases.count == 11)
        for c in fixtures.dailyCases {
            #expect(PayrollEngine.dailyWageVND(totalMinutes: c.minutes, rule: .v1Default) == c.expectedWageVND)
            #expect(PayrollEngine.hourlyRateVND(totalMinutes: c.minutes, rule: .v1Default) == c.expectedRateVND)
        }
        for w in fixtures.weeklyCases {
            let totalMin = w.dailyMinutes.reduce(0, +)
            let weeklySum = w.dailyMinutes.reduce(0) { $0 + PayrollEngine.dailyWageVND(totalMinutes: $1, rule: .v1Default) }
            #expect(totalMin == w.expectedTotalMinutes)
            #expect(weeklySum == w.expectedWeeklyWageVND)
        }
        for c in fixtures.v2DailyCases {
            #expect(PayrollEngine.dailyWageVND(totalMinutes: c.minutes, rule: .v1Default) == c.expectedWageVND)
            #expect(PayrollEngine.dailyWageVND(totalMinutes: c.minutes, rule: .v2Default) == c.expectedWageVND)
            #expect(PayrollEngine.hourlyRateVND(totalMinutes: c.minutes, rule: .v2Default) == c.expectedRateVND)
        }
    }

    @Test("Required weekly payroll example: Mon 9h + Tue 4h = 13h, 370,000 VND")
    func requiredWeeklyPayrollExample() {
        let worker = Worker(fullName: "Nguyễn Văn An", birthYear: 1985)
        let monday = WorkDate(year: 2026, month: 12, day: 21)
        let tuesday = monday.addingDays(1)

        let sessions = [
            AttendanceSession(workerId: worker.id, workDate: monday, startMinute: 420, endMinute: 720, state: .completed),
            AttendanceSession(workerId: worker.id, workDate: monday, startMinute: 780, endMinute: 1020, state: .completed),
            AttendanceSession(workerId: worker.id, workDate: tuesday, startMinute: 480, endMinute: 720, state: .completed)
        ]

        let weekly = PayrollEngine.weeklyPayroll(worker: worker, weekStart: monday, sessions: sessions, payments: [])
        #expect(weekly.totalMinutes == 13 * 60)
        #expect(weekly.totalWageVND == 370_000)
        #expect(weekly.dailySummaries[0].dailyWageVND == 270_000)
        #expect(weekly.dailySummaries[1].dailyWageVND == 100_000)
    }

    @Test("Never applies daily threshold to weekly hours or rounds sessions separately")
    func neverAppliesDailyThresholdToWeeklyTotalOrRoundsSessionsSeparately() {
        let worker = Worker(fullName: "Trần Thị Bình", birthYear: 1990)
        let monday = WorkDate(year: 2026, month: 12, day: 21)
        let tuesday = monday.addingDays(1)
        let wednesday = monday.addingDays(2)

        let eq1 = UUID()
        let eq2 = UUID()
        let site1 = UUID()
        let site2 = UUID()

        let sessions = [
            AttendanceSession(workerId: worker.id, workDate: monday, startMinute: 360, endMinute: 480, state: .completed, equipmentId: eq1, siteId: site1),
            AttendanceSession(workerId: worker.id, workDate: monday, startMinute: 540, endMinute: 660, state: .completed, equipmentId: eq2, siteId: site2),
            AttendanceSession(workerId: worker.id, workDate: tuesday, startMinute: 480, endMinute: 720, state: .completed),
            AttendanceSession(workerId: worker.id, workDate: wednesday, startMinute: 480, endMinute: 720, state: .completed)
        ]

        let weekly = PayrollEngine.weeklyPayroll(worker: worker, weekStart: monday, sessions: sessions, payments: [])
        #expect(weekly.totalMinutes == 720)
        #expect(weekly.totalWageVND == 300_000)

        let thursday = monday.addingDays(3)
        let multiSiteDay = [
            AttendanceSession(workerId: worker.id, workDate: thursday, startMinute: 420, endMinute: 720, state: .completed, equipmentId: eq1, siteId: site1),
            AttendanceSession(workerId: worker.id, workDate: thursday, startMinute: 780, endMinute: 960, state: .completed, equipmentId: eq2, siteId: site2)
        ]
        let summary = PayrollEngine.dailySummary(workerId: worker.id, date: thursday, sessions: multiSiteDay)
        #expect(summary.totalCompletedMinutes == 480)
        #expect(summary.hourlyRateVND == 30_000)
        #expect(summary.dailyWageVND == 240_000)
    }

    @Test("Versioned payroll rules preserve historical wages")
    func versionedPayrollRulesPreserveHistoricalWages() throws {
        var db = DatabaseSnapshot()
        let worker = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn Cường", birthYear: 1988).worker
        let oldDate = WorkDate(year: 2026, month: 12, day: 21)
        let newDate = WorkDate(year: 2027, month: 1, day: 4)

        let addedCustom = try AttendanceService.addPayrollRule(
            in: &db,
            effectiveFrom: WorkDate(year: 2027, month: 1, day: 1),
            thresholdMinutes: 480,
            rateBelowThresholdVND: 30_000,
            rateAtOrAboveThresholdVND: 35_000
        )
        #expect(addedCustom.roundingStepVND == PayrollRule.universalRoundingStepVND)

        let futureNow = WorkDate(year: 2027, month: 1, day: 5).toStartOfDayDate().addingTimeInterval(18 * 3600)
        _ = try AttendanceService.saveDaySessionsFromText(in: &db, workerId: worker.id, workDate: oldDate, text: "8h-12h", now: futureNow)
        _ = try AttendanceService.saveDaySessionsFromText(in: &db, workerId: worker.id, workDate: newDate, text: "8h-12h", now: futureNow)

        let oldSummary = PayrollEngine.dailySummary(workerId: worker.id, date: oldDate, sessions: db.sessions, rules: db.payrollRules)
        let newSummary = PayrollEngine.dailySummary(workerId: worker.id, date: newDate, sessions: db.sessions, rules: db.payrollRules)

        #expect(oldSummary.dailyWageVND == 100_000)
        #expect(newSummary.dailyWageVND == 120_000)
    }

    @Test("Multi-session text parsing and equivalent formats")
    func requiredMultiSessionTextParsingAndEquivalentFormats() {
        let res1 = SessionTextParser.parse("6h-9h30, 10h-11h, 11h30-12h15")
        #expect(res1.isValidForCompletePayroll)
        #expect(res1.tokens.count == 3)
        #expect(res1.totalCompletedMinutes == 315)
        #expect(PayrollEngine.dailyWageVND(totalMinutes: res1.totalCompletedMinutes, rule: .v1Default) == 132_000)
        #expect(PayrollEngine.dailyWageVND(totalMinutes: res1.totalCompletedMinutes, rule: .v2Default) == 132_000)

        let equivalentInputs = [
            "06:00-09:30, 10:00-11:00, 11:30-12:15",
            "6h - 9h30 / 10h - 11h / 11h30 - 12h15",
            "6:00–9:30; 10:00–11:00; 11:30–12:15",
            "6h-9h30 10h-11h 11h30-12h15"
        ]
        for input in equivalentInputs {
            let parsed = SessionTextParser.parse(input)
            #expect(parsed.isValidForCompletePayroll, "Should parse cleanly: \(input)")
            #expect(parsed.tokens.count == 3)
            #expect(parsed.totalCompletedMinutes == 315)
        }
    }

    @Test("Parser detects overlaps, invalid times, and incomplete times without inventing endpoints")
    func parserDetectsOverlapsInvalidAndIncompleteWithoutInventingTimes() {
        let overlap = SessionTextParser.parse("6h-10h, 9h30-12h")
        #expect(!overlap.errors.isEmpty)

        let reversed = SessionTextParser.parse("17h-15h")
        #expect(!reversed.errors.isEmpty)

        let badTime = SessionTextParser.parse("25h-26h")
        #expect(!badTime.errors.isEmpty)

        let single = SessionTextParser.parse("17h")
        #expect(single.errors.isEmpty)
        #expect(single.tokens.count == 1)
        #expect(single.tokens[0].isIncomplete)
        #expect(single.tokens[0].startMinute == 17 * 60)
        #expect(single.tokens[0].endMinute == nil)
        #expect(single.totalCompletedMinutes == 0)

        let overnight = SessionTextParser.parse("22h-2h+1")
        #expect(overnight.isValidForCompletePayroll)
        #expect(overnight.tokens.count == 1)
        #expect(overnight.tokens[0].crossesMidnight)
        #expect(overnight.totalCompletedMinutes == 240)
    }

    @Test("Build 6 flexible Vietnamese time grammar (h, g, :), start-only active tokens, multi-line & canonical round-trip")
    func build6FlexibleTimeGrammarAndRoundTrip() {
        // 1. Completed session equivalents across h, g, : and spacing
        let completedVariants = [
            "7h30-11h30",
            "7g30-11g30",
            "7:30-11:30",
            "07h30 - 11h30",
            "07g30 – 11:30"
        ]
        for input in completedVariants {
            let parsed = SessionTextParser.parse(input)
            #expect(parsed.errors.isEmpty, "Failed to parse \(input): \(parsed.errors)")
            #expect(parsed.tokens.count == 1)
            #expect(parsed.tokens[0].startMinute == 450)
            #expect(parsed.tokens[0].endMinute == 690)
            #expect(parsed.totalCompletedMinutes == 240)
        }

        // 2. Start-only active session equivalents (with and without trailing hyphen)
        let activeVariants = [
            "13h", "13h-", "13h00", "13h00-",
            "13g", "13g-", "13g00", "13g00-",
            "13:00", "13:00-"
        ]
        for input in activeVariants {
            let parsed = SessionTextParser.parse(input)
            #expect(parsed.errors.isEmpty, "Failed to parse active token \(input): \(parsed.errors)")
            #expect(parsed.tokens.count == 1)
            #expect(parsed.tokens[0].startMinute == 780)
            #expect(parsed.tokens[0].endMinute == nil)
            #expect(parsed.tokens[0].isExplicitIncompleteMarker == false)
        }

        // 3. Explicit incomplete marker stays distinguished from active start-only
        let explicitIncomplete = SessionTextParser.parse("13h-?")
        #expect(explicitIncomplete.errors.isEmpty)
        #expect(explicitIncomplete.tokens.count == 1)
        #expect(explicitIncomplete.tokens[0].startMinute == 780)
        #expect(explicitIncomplete.tokens[0].endMinute == nil)
        #expect(explicitIncomplete.tokens[0].isExplicitIncompleteMarker == true)

        // 4. Mixed separators: "7h30-11:30 / 13g" -> 1 completed + 1 active
        let mixed = SessionTextParser.parse("7h30-11:30 / 13g")
        #expect(mixed.errors.isEmpty)
        #expect(mixed.tokens.count == 2)
        #expect(mixed.tokens[0].startMinute == 450 && mixed.tokens[0].endMinute == 690)
        #expect(mixed.tokens[1].startMinute == 780 && mixed.tokens[1].endMinute == nil && !mixed.tokens[1].isExplicitIncompleteMarker)

        // 5. Multi-line text input
        let multiLine = """
        7h30-10h10
        10h30-11h30
        13h-15h30
        15h50-
        """
        let parsedMulti = SessionTextParser.parse(multiLine)
        #expect(parsedMulti.errors.isEmpty)
        #expect(parsedMulti.tokens.count == 4)
        #expect(parsedMulti.totalCompletedMinutes == 160 + 60 + 150)
        #expect(parsedMulti.tokens[3].startMinute == 15 * 60 + 50 && parsedMulti.tokens[3].endMinute == nil)

        // 6. P1-1 Round-trip: canonical editable format, read-only display format, and legacy "13h-đang làm"
        let workerId = UUID()
        let day = WorkDate(year: 2026, month: 12, day: 24)
        let sessions = [
            AttendanceSession(workerId: workerId, workDate: day, startMinute: 450, endMinute: 690, state: .completed),
            AttendanceSession(workerId: workerId, workDate: day, startMinute: 780, endMinute: nil, state: .active)
        ]
        let editable = SessionTextParser.formatSessionsForEditing(sessions)
        #expect(editable == "7h30-11h30\n13h-")
        let reparsedEditable = SessionTextParser.parse(editable)
        #expect(reparsedEditable.errors.isEmpty)
        #expect(reparsedEditable.tokens.count == 2)
        #expect(reparsedEditable.tokens[0].startMinute == 450 && reparsedEditable.tokens[0].endMinute == 690)
        #expect(reparsedEditable.tokens[1].startMinute == 780 && reparsedEditable.tokens[1].endMinute == nil)

        let display = SessionTextParser.formatSessions(sessions)
        #expect(display == "7h30-11h30, 13h – Đang làm")
        let reparsedDisplay = SessionTextParser.parse(display)
        #expect(reparsedDisplay.errors.isEmpty)
        #expect(reparsedDisplay.tokens.count == 2)
        #expect(reparsedDisplay.tokens[1].startMinute == 780 && reparsedDisplay.tokens[1].endMinute == nil)

        let legacyBuild5 = SessionTextParser.parse("7h30-11h30, 13h-đang làm")
        #expect(legacyBuild5.errors.isEmpty)
        #expect(legacyBuild5.tokens.count == 2)
        #expect(legacyBuild5.tokens[1].startMinute == 780 && legacyBuild5.tokens[1].endMinute == nil)
    }

    @Test("v2.8.1: 7-state mixed attendance daily summaries preserve active+incomplete flags and transitions")
    func sevenStateMixedAttendanceSummaryAndTransitions() {
        let day = WorkDate(year: 2026, month: 12, day: 27)
        let siteId = UUID()
        let rules: [PayrollRule] = [.v1Default, .v2Default]
        let w1 = UUID() // 1. active only
        let w2 = UUID() // 2. completed only
        let w3 = UUID() // 3. incomplete only
        let w4 = UUID() // 4. active + completed
        let w5 = UUID() // 5. active + incomplete
        let w6 = UUID() // 6. active + completed + incomplete
        let w7 = UUID() // 7. completed + incomplete

        let s5Incomplete = AttendanceSession(workerId: w5, workDate: day, startMinute: 450, endMinute: nil, state: .incomplete, siteId: siteId)
        let s5Active = AttendanceSession(workerId: w5, workDate: day, startMinute: 780, endMinute: nil, state: .active, siteId: siteId)

        var sessions: [AttendanceSession] = [
            AttendanceSession(workerId: w1, workDate: day, startMinute: 780, endMinute: nil, state: .active, siteId: siteId),
            AttendanceSession(workerId: w2, workDate: day, startMinute: 450, endMinute: 690, state: .completed, siteId: siteId),
            AttendanceSession(workerId: w3, workDate: day, startMinute: 450, endMinute: nil, state: .incomplete, siteId: siteId),
            AttendanceSession(workerId: w4, workDate: day, startMinute: 450, endMinute: 690, state: .completed, siteId: siteId),
            AttendanceSession(workerId: w4, workDate: day, startMinute: 780, endMinute: nil, state: .active, siteId: siteId),
            s5Incomplete,
            s5Active,
            AttendanceSession(workerId: w6, workDate: day, startMinute: 450, endMinute: 690, state: .completed, siteId: siteId),
            AttendanceSession(workerId: w6, workDate: day, startMinute: 720, endMinute: nil, state: .incomplete, siteId: siteId),
            AttendanceSession(workerId: w6, workDate: day, startMinute: 780, endMinute: nil, state: .active, siteId: siteId),
            AttendanceSession(workerId: w7, workDate: day, startMinute: 450, endMinute: 690, state: .completed, siteId: siteId),
            AttendanceSession(workerId: w7, workDate: day, startMinute: 720, endMinute: nil, state: .incomplete, siteId: siteId),
        ]

        func sum(_ workerId: UUID) -> DailyAttendanceSummary {
            PayrollEngine.dailySummary(workerId: workerId, date: day, sessions: sessions, rules: rules)
        }

        // Verify all 7 combinations
        #expect(sum(w1).hasActiveSession == true && sum(w1).hasIncompleteSession == false)
        #expect(sum(w2).hasActiveSession == false && sum(w2).hasIncompleteSession == false && sum(w2).status == .completed)
        #expect(sum(w3).hasActiveSession == false && sum(w3).hasIncompleteSession == true)
        #expect(sum(w4).hasActiveSession == true && sum(w4).hasIncompleteSession == false)
        #expect(sum(w5).hasActiveSession == true && sum(w5).hasIncompleteSession == true)
        #expect(sum(w6).hasActiveSession == true && sum(w6).hasIncompleteSession == true)
        #expect(sum(w7).hasActiveSession == false && sum(w7).hasIncompleteSession == true)

        // Partition semantics under Thiếu giờ filter: active+incomplete stays active-rendered, incomplete-only stays incomplete-rendered, zero overlap
        let all = [w1, w2, w3, w4, w5, w6, w7].map { ($0, sum($0)) }
        let incompleteActive = all.filter { $0.1.hasActiveSession && $0.1.hasIncompleteSession }.map(\.0)
        let incompleteOnly = all.filter { !$0.1.hasActiveSession && $0.1.hasIncompleteSession }.map(\.0)
        #expect(incompleteActive == [w5, w6])
        #expect(incompleteOnly == [w3, w7])
        #expect(Set(incompleteActive).isDisjoint(with: Set(incompleteOnly)))

        // Transition 1: Checking out w5 moves w5 from active+incomplete -> incomplete-only
        if let idx = sessions.firstIndex(where: { $0.id == s5Active.id }) {
            sessions[idx].endMinute = 900
            sessions[idx].state = .completed
        }
        let w5AfterCheckout = sum(w5)
        #expect(w5AfterCheckout.hasActiveSession == false)
        #expect(w5AfterCheckout.hasIncompleteSession == true)

        // Transition 2: Fixing w5's incomplete session moves w5 to completed (out of Thiếu giờ)
        if let idx = sessions.firstIndex(where: { $0.id == s5Incomplete.id }) {
            sessions[idx].endMinute = 690
            sessions[idx].state = .completed
        }
        let w5AfterFix = sum(w5)
        #expect(w5AfterFix.hasActiveSession == false)
        #expect(w5AfterFix.hasIncompleteSession == false)
        #expect(w5AfterFix.status == .completed)
        #expect(w5AfterFix.totalCompletedMinutes == 360)
    }
}
