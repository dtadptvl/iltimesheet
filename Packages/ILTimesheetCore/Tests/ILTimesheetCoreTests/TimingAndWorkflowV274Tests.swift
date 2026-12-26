import Foundation
import Testing
@testable import ILTimesheetCore

@Suite("v2.7.4 Timing Windows, Authorization Separation, Fast Codec & 20-Worker Flow")
struct TimingAndWorkflowV274Tests {

    @Test("All 60 minutes per hour follow exact two 30-minute checkout suggestion windows (:00 and :30)")
    func allSixtyMinutesPerHour() {
        for hour in [0, 7, 16, 17, 22, 23] {
            for minutePart in 0...59 {
                let actual = hour * 60 + minutePart
                let suggested = MinuteFormatter.suggestedCheckoutMinute(fromMinute: actual)
                let expected: Int
                if minutePart <= 25 {
                    expected = hour * 60
                } else if minutePart <= 55 {
                    expected = hour * 60 + 30
                } else {
                    expected = min((hour + 1) * 60, 1440)
                }
                #expect(suggested == expected, "Failed at \(hour):\(String(format: "%02d", minutePart))")
                // Every automatic suggestion MUST be <= maxAuthorizedEndMinute
                let maxAuth = MinuteFormatter.maxAuthorizedEndMinute(fromMinute: actual)
                #expect(suggested <= maxAuth, "Suggestion exceeded maxAuthorized at \(hour):\(minutePart)")
            }
        }
    }

    @Test("Exact boundary examples: :25, :26, :55, :56 and midnight")
    func exactBoundaryExamples() {
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 16 * 60 + 25) == 16 * 60)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 16 * 60 + 26) == 16 * 60 + 30)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 16 * 60 + 30) == 16 * 60 + 30)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 16 * 60 + 45) == 16 * 60 + 30)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 16 * 60 + 55) == 16 * 60 + 30)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 16 * 60 + 56) == 17 * 60)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 0) == 17 * 60)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 5) == 17 * 60)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 15) == 17 * 60)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 25) == 17 * 60)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 26) == 17 * 60 + 30)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 30) == 17 * 60 + 30)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 45) == 17 * 60 + 30)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 55) == 17 * 60 + 30)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 56) == 18 * 60)
        // Reported 22:54 case -> 22:30 (divisible by 5, never enables Phút lẻ!)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 22 * 60 + 54) == 22 * 60 + 30)
        // Midnight boundaries
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 0) == 0)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 25) == 0)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 26) == 30)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 23 * 60 + 55) == 23 * 60 + 30)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 23 * 60 + 56) == 1440)
        // Safe single-day picker suggestion at 23:57 stays at 23:55 (never invents future time)
        #expect(MinuteFormatter.safeSuggestedCheckoutMinute(fromMinute: 23 * 60 + 57, startMinute: 20 * 60) == 23 * 60 + 55)
    }

    @Test("Separation of suggestions from manual checkout authorization & recently started fallback")
    func manualCheckoutAuthorizationAndRecentlyStartedFallback() throws {
        var db = DatabaseSnapshot()
        let site = WorkSite(name: "Trịnh Xá")
        db.sites.append(site)
        let worker = Worker(fullName: "Nguyễn Văn A", birthYear: 1985, siteId: site.id)
        db.workers.append(worker)
        let eq = Equipment(code: "IL01", siteId: site.id)
        db.equipment.append(eq)

        let today = WorkDate(year: 2026, month: 12, day: 26)
        let start1300 = today.toStartOfDayDate().addingTimeInterval(13 * 3600)
        let now1720 = today.toStartOfDayDate().addingTimeInterval((17 * 60 + 20) * 60)

        let session = try AttendanceService.startRealTimeSession(
            in: &db, workerId: worker.id, equipmentId: eq.id, siteId: site.id,
            startTime: start1300, now: now1720
        )

        // At 17:20, automatic suggestion is 17:00, but manual checkout at 17:20 MUST remain valid!
        #expect(MinuteFormatter.safeSuggestedCheckoutMinute(fromMinute: 17 * 60 + 20, startMinute: 13 * 60) == 17 * 60)
        #expect(MinuteFormatter.maxAuthorizedEndMinute(fromMinute: 17 * 60 + 20) == 17 * 60 + 30)
        let completed = try AttendanceService.endRealTimeSession(
            in: &db, sessionId: session.id, endTime: now1720, now: now1720
        )
        #expect(completed.first?.endMinute == 17 * 60 + 20)

        // Recently started worker: started 17:00, now 17:18 -> raw suggestion 17:00 <= start -> fallback 17:15 (no invented future time)
        #expect(MinuteFormatter.safeSuggestedCheckoutMinute(fromMinute: 17 * 60 + 18, startMinute: 17 * 60) == 17 * 60 + 15)
        // Started 17:00, now 17:03 -> no 5-min value between 17:00 and 17:03 -> exact 17:03 (never invents 17:05!)
        #expect(MinuteFormatter.safeSuggestedCheckoutMinute(fromMinute: 17 * 60 + 3, startMinute: 17 * 60) == 17 * 60 + 3)
        // Started 22:30, now 22:54 -> raw 22:30 <= start -> fallback 22:50 (5-minute multiple!)
        #expect(MinuteFormatter.safeSuggestedCheckoutMinute(fromMinute: 22 * 60 + 54, startMinute: 22 * 60 + 30) == 22 * 60 + 50)
    }

    @Test("Fast ISO8601 codec round-trip parity & batch weeklyPayrolls equivalence")
    func fastCodecAndBatchPayrollEquivalence() throws {
        let now = Date(timeIntervalSince1970: 1798302408.456)
        let formatted = SelfHostedJSONCodec.formatISO8601UTC(now)
        let referenceFmt = ISO8601DateFormatter()
        referenceFmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        #expect(formatted == referenceFmt.string(from: now))

        let parsed = try #require(SelfHostedJSONCodec.parseISO8601(formatted))
        #expect(abs(parsed.timeIntervalSince1970 - now.timeIntervalSince1970) < 0.001)

        // Also test offset string parsing (+07:00) and plain Z string without fractional seconds
        #expect(SelfHostedJSONCodec.parseISO8601("2026-12-26T23:15:00+07:00") != nil)
        #expect(SelfHostedJSONCodec.parseISO8601("2026-12-26T16:15:00Z") != nil)

        // Batch weeklyPayrolls matches individual weeklyPayroll bit-for-bit
        let (db, siteId, _) = PerformanceBenchmarkTests.makeLargeWorkload()
        let weekStart = WorkDate(year: 2026, month: 12, day: 20)
        let sampleWorkers = Array(db.workers.prefix(25))
        let batch = PayrollEngine.weeklyPayrolls(
            for: sampleWorkers, weekStart: weekStart, sessions: db.sessions,
            payments: db.payments, equipment: db.equipment, sites: db.sites,
            rules: db.payrollRules, siteId: siteId, legacyDefaultSiteId: siteId
        )
        let individual = sampleWorkers.map {
            PayrollEngine.weeklyPayroll(
                worker: $0, weekStart: weekStart, sessions: db.sessions,
                payments: db.payments, equipment: db.equipment, sites: db.sites,
                rules: db.payrollRules, siteId: siteId, legacyDefaultSiteId: siteId
            )
        }
        #expect(batch == individual)
    }

    @Test("20 consecutive worker additions + equipment assignment + bulk check-in without duplicates")
    func twentyConsecutiveWorkerAdditionsAndCheckIn() throws {
        var db = DatabaseSnapshot()
        let site = WorkSite(name: "Trịnh Xá")
        db.sites.append(site)
        var eqIds: [UUID] = []
        for i in 1...25 {
            let eq = Equipment(code: String(format: "IL%02d", i), siteId: site.id)
            db.equipment.append(eq)
            eqIds.append(eq.id)
        }

        let today = WorkDate(year: 2026, month: 12, day: 26)
        let now = today.toStartOfDayDate().addingTimeInterval(8 * 3600)
        var createdIds: [UUID] = []
        var eqByWorker: [UUID: UUID] = [:]

        for i in 1...20 {
            let res = try AttendanceService.createWorker(
                in: &db,
                fullName: "Nhân Công Mới \(i)",
                birthYear: 1980 + (i % 20),
                cccd: nil,
                siteId: site.id,
                notes: ""
            )
            createdIds.insert(res.worker.id, at: 0) // newest-first temporary pinning
            eqByWorker[res.worker.id] = eqIds[i - 1]
        }

        // Verify zero duplicate IDs and newest-first order
        #expect(Set(createdIds).count == 20)
        #expect(db.workers.first(where: { $0.id == createdIds[0] })?.fullName == "Nhân Công Mới 20")

        // Check in all 20 newly created workers with their assigned equipment
        for wid in createdIds {
            _ = try AttendanceService.startRealTimeSession(
                in: &db,
                workerId: wid,
                equipmentId: eqByWorker[wid],
                siteId: site.id,
                startTime: now,
                now: now
            )
        }

        let activeToday = db.sessions.filter { !$0.isDeleted && $0.workDate == today && $0.state == .active }
        #expect(activeToday.count == 20)
        #expect(Set(activeToday.compactMap(\.equipmentId)).count == 20)

        // Universal 1,000 VND daily rounding check across historical & current dates (v2.7.5)
        #expect(PayrollEngine.rule(for: WorkDate(year: 2026, month: 12, day: 19), rules: db.payrollRules).roundingStepVND == 1_000)
        #expect(PayrollEngine.rule(for: WorkDate(year: 2026, month: 12, day: 20), rules: db.payrollRules).roundingStepVND == 1_000)
        #expect(PayrollEngine.rule(for: WorkDate(year: 2026, month: 12, day: 26), rules: db.payrollRules).roundingStepVND == 1_000)
    }

    private struct InlineTokenProvider: BearerTokenProvider {
        let token: String
        func currentBearerToken() async throws -> String { token }
    }

    @Test("Live E2E (when IL_LIVE_TIMING_URL is set): Swift-generated checkout payloads against real Fastify + SQLite")
    func liveE2ESwiftToFastifyTimingValidation() async throws {
        guard let urlStr = ProcessInfo.processInfo.environment["IL_LIVE_TIMING_URL"],
              let pairCode = ProcessInfo.processInfo.environment["IL_LIVE_TIMING_PAIR_CODE"],
              let baseURL = URL(string: urlStr) else {
            return
        }
        let unauth = SelfHostedAPIClient(baseURL: baseURL, tokenProvider: InlineTokenProvider(token: ""))
        let paired = try await unauth.pairDevice(pairingCode: pairCode, deviceName: "Swift-v274-Timing-E2E")
        let api = SelfHostedAPIClient(baseURL: baseURL, tokenProvider: InlineTokenProvider(token: paired.token))
        let engine = SelfHostedSyncEngine(api: api)

        var db = DatabaseSnapshot()
        let site = try AttendanceService.findOrCreateSite(in: &db, name: "Trịnh Xá")
        let eq = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL01", siteId: site.id)
        let w = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Thị Timing", birthYear: 1990, siteId: site.id).worker

        let today = WorkDate.today()
        let now = Date()
        let nowMin = MinuteFormatter.minuteOfDay(from: now)
        let startMin = max(0, min(nowMin - 90, 8 * 60))
        let startDate = today.toStartOfDayDate().addingTimeInterval(TimeInterval(startMin * 60))
        let session = try AttendanceService.startRealTimeSession(
            in: &db, workerId: w.id, equipmentId: eq.id, siteId: site.id,
            startTime: startDate, now: now
        )
        _ = try await engine.synchronize(db: &db, deviceId: paired.deviceId)

        // Manual checkout at actual `nowMin` (even when > suggestedCheckoutMinute) must be accepted by Fastify + SQLite!
        let manualEndMin = max(startMin + 5, nowMin)
        let manualEndDate = today.toStartOfDayDate().addingTimeInterval(TimeInterval(manualEndMin * 60))
        _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: session.id, endTime: manualEndDate, now: now)
        let outcome = try await engine.synchronize(db: &db, deviceId: paired.deviceId)
        #expect(outcome.conflictsDetected == 0)
        #expect(outcome.pushedApplied >= 2)
    }
}
