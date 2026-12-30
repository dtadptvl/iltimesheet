import Foundation
import Testing
@testable import ILTimesheetCore

@Suite("v2.7.4 Timing Windows, Authorization Separation, Fast Codec & 20-Worker Flow")
struct TimingAndWorkflowV274Tests {

    @Test("All 60 minutes per hour follow exact 15-minute checkout suggestion windows with 4-minute forward tolerance (v2.11.5)")
    func allSixtyMinutesPerHour() {
        for hour in [0, 7, 16, 17, 22, 23] {
            for minutePart in 0...59 {
                let actual = hour * 60 + minutePart
                let suggested = MinuteFormatter.suggestedCheckoutMinute(fromMinute: actual)
                let expected: Int
                if minutePart <= 10 {
                    expected = hour * 60
                } else if minutePart <= 25 {
                    expected = hour * 60 + 15
                } else if minutePart <= 40 {
                    expected = hour * 60 + 30
                } else if minutePart <= 55 {
                    expected = hour * 60 + 45
                } else {
                    expected = min((hour + 1) * 60, 1440)
                }
                #expect(suggested == expected, "Failed at \(hour):\(String(format: "%02d", minutePart))")
                #expect(suggested == min(((actual + 4) / 15) * 15, 1440))
                // Universal v2.11.6 rule: check-in start suggestion matches checkout suggestion (capped at 23:55 for single-day start!)
                let suggestedStart = MinuteFormatter.suggestedRoundedStartMinute(fromMinute: actual)
                #expect(suggestedStart == min(expected, 23 * 60 + 55), "Start suggestion mismatch at \(hour):\(minutePart)")
                // Every automatic suggestion MUST be <= maxAuthorizedEndMinute
                let maxAuth = MinuteFormatter.maxAuthorizedEndMinute(fromMinute: actual)
                #expect(suggested <= maxAuth, "Suggestion exceeded maxAuthorized at \(hour):\(minutePart)")
            }
        }
    }

    @Test("Exact v2.11.5 boundary examples (:10/:11, :25/:26, :40/:41, :55/:56), check-in floor, midnight & Scheduled Checkout at 17:42 -> 17:45")
    func exactBoundaryExamples() throws {
        // Owner-approved examples
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 9) == 17 * 60)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 10) == 17 * 60)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 11) == 17 * 60 + 15)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 14) == 17 * 60 + 15)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 25) == 17 * 60 + 15)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 26) == 17 * 60 + 30)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 40) == 17 * 60 + 30)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 41) == 17 * 60 + 45)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 42) == 17 * 60 + 45)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 55) == 17 * 60 + 45)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 56) == 18 * 60)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 17 * 60 + 59) == 18 * 60)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 22 * 60 + 54) == 22 * 60 + 45)
        // Universal v2.11.6 check-in start suggestions (identical 15-min + 4-min forward tolerance, capped at 23:55)
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 7 * 60 + 9) == 7 * 60)
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 7 * 60 + 10) == 7 * 60)
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 7 * 60 + 11) == 7 * 60 + 15)
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 7 * 60 + 14) == 7 * 60 + 15)
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 7 * 60 + 25) == 7 * 60 + 15)
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 7 * 60 + 26) == 7 * 60 + 30)
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 13 * 60 + 28) == 13 * 60 + 30)
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 17 * 60 + 42) == 17 * 60 + 45)
        // Exact owner-reported scenario: at 23:28, Vào ca MUST suggest 23:30 (NOT 23:15)!
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 23 * 60 + 28) == 23 * 60 + 30)
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 23 * 60 + 55) == 23 * 60 + 45)
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 23 * 60 + 56) == 23 * 60 + 55)
        #expect(MinuteFormatter.suggestedRoundedStartMinute(fromMinute: 23 * 60 + 59) == 23 * 60 + 55)
        // Midnight boundaries
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 0) == 0)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 10) == 0)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 11) == 15)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 23 * 60 + 55) == 23 * 60 + 45)
        #expect(MinuteFormatter.suggestedCheckoutMinute(fromMinute: 23 * 60 + 56) == 1440)
        // Safe single-day picker suggestion at 23:57 stays at 23:55 (never invents midnight / overnight time)
        #expect(MinuteFormatter.safeSuggestedCheckoutMinute(fromMinute: 23 * 60 + 57, startMinute: 20 * 60) == 23 * 60 + 55)

        // Owner scenario at 23:28 -> suggested start 23:30 still enforces explicit future-start approval (NO silent bypass!)
        var db2328 = DatabaseSnapshot()
        let site2328 = WorkSite(name: "Trịnh Xá")
        db2328.sites.append(site2328)
        let w2328 = Worker(fullName: "Nguyễn Văn A", birthYear: 1990, siteId: site2328.id)
        db2328.workers.append(w2328)
        let eq2328 = Equipment(code: "IL01", siteId: site2328.id)
        db2328.equipment.append(eq2328)
        let day2328 = WorkDate(year: 2026, month: 12, day: 30)
        let t2328 = day2328.toStartOfDayDate().addingTimeInterval((23 * 60 + 28) * 60)
        let suggestedStart2328 = AttendanceService.suggestedRoundedStartMinute(forWorker: w2328.id, on: day2328, in: db2328, now: t2328)
        #expect(suggestedStart2328 == 23 * 60 + 30)
        let t2330 = day2328.toStartOfDayDate().addingTimeInterval(Double(suggestedStart2328 * 60))
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.startRealTimeSession(
                in: &db2328, workerId: w2328.id, equipmentId: eq2328.id, siteId: site2328.id,
                startTime: t2330, allowFutureStartToday: false, now: t2328
            )
        }
        let approved2330 = try AttendanceService.startRealTimeSession(
            in: &db2328, workerId: w2328.id, equipmentId: eq2328.id, siteId: site2328.id,
            startTime: t2330, allowFutureStartToday: true, now: t2328
        )
        #expect(approved2330.state == .active)
        #expect(approved2330.startMinute == 23 * 60 + 30)

        // Case D: Invalid intermediate interval (13:00-12:00) MUST NOT authorize transfer or live custody!
        let invalidCtx = EquipmentPickerAttendanceContext.resolve(
            workDate: day2328,
            effectiveStartMinute: 13 * 60,
            effectiveEndMinute: 12 * 60,
            supportsActiveTransfer: true,
            now: t2328
        )
        #expect(invalidCtx.hasInvalidInterval == true)
        #expect(invalidCtx.isEffectiveActive == false)
        #expect(invalidCtx.isEffectiveScheduledFuture == false)
        #expect(invalidCtx.requiresLiveCustody == false)
        #expect(invalidCtx.allowTransferOccupied == false)
        #expect(invalidCtx.allowSelectingOccupied == false)

        // Case E — Controlled-clock Scheduled Checkout integration: at 17:42, suggested checkout is 17:45;
        // submitting schedules checkout (keeping session active & equipment occupied) until 17:45 arrives!
        var db = DatabaseSnapshot()
        let site = WorkSite(name: "Trịnh Xá")
        db.sites.append(site)
        let worker = Worker(fullName: "Nguyễn Văn A", birthYear: 1985, siteId: site.id)
        db.workers.append(worker)
        let eq = Equipment(code: "IL01", siteId: site.id)
        db.equipment.append(eq)
        let day = WorkDate(year: 2026, month: 12, day: 30)
        let t1300 = day.toStartOfDayDate().addingTimeInterval(13 * 3600)
        let t1742 = day.toStartOfDayDate().addingTimeInterval((17 * 60 + 42) * 60)
        let t1745 = day.toStartOfDayDate().addingTimeInterval((17 * 60 + 45) * 60)
        let active = try AttendanceService.startRealTimeSession(
            in: &db, workerId: worker.id, equipmentId: eq.id, siteId: site.id, startTime: t1300, now: t1300
        )
        let suggestedAt1742 = MinuteFormatter.safeSuggestedCheckoutMinute(from: t1742, startMinute: active.startMinute)
        #expect(suggestedAt1742 == 17 * 60 + 45)
        let schedResult = try AttendanceService.checkoutOrScheduleSession(
            in: &db, sessionId: active.id, targetEndMinute: suggestedAt1742, now: t1742
        )
        guard case .scheduled = schedResult else {
            Issue.record("Expected .scheduled when submitting 17:45 at 17:42")
            return
        }
        let beforeDue = try #require(db.sessions.first(where: { $0.id == active.id }))
        #expect(beforeDue.state == .active)
        #expect(beforeDue.scheduledEndMinute == 17 * 60 + 45)
        #expect(db.equipmentAssignments.first(where: { $0.sessionId == active.id })?.returnedAt == nil)
        // Advance to 17:45 -> reconciles to exact 17:45 completion & releases custody!
        let execResult = AttendanceService.reconcileDueScheduledCheckouts(in: &db, now: t1745)
        #expect(execResult.executedSessionIds == [active.id])
        let afterDue = try #require(db.sessions.first(where: { $0.id == active.id }))
        #expect(afterDue.state == .completed)
        #expect(afterDue.endMinute == 17 * 60 + 45)
        #expect(afterDue.scheduledEndMinute == nil)
        #expect(db.equipmentAssignments.first(where: { $0.sessionId == active.id })?.returnedAt != nil)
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

        // At 17:20, automatic suggestion is 17:15, and manual checkout at 17:20 MUST remain valid!
        #expect(MinuteFormatter.safeSuggestedCheckoutMinute(fromMinute: 17 * 60 + 20, startMinute: 13 * 60) == 17 * 60 + 15)
        #expect(MinuteFormatter.maxAuthorizedEndMinute(fromMinute: 17 * 60 + 20) == 17 * 60 + 30)
        let completed = try AttendanceService.endRealTimeSession(
            in: &db, sessionId: session.id, endTime: now1720, now: now1720
        )
        #expect(completed.first?.endMinute == 17 * 60 + 20)

        // Recently started worker: started 17:00, now 17:08 -> raw suggestion 17:00 <= start -> fallback 17:05 (no invented future time)
        #expect(MinuteFormatter.safeSuggestedCheckoutMinute(fromMinute: 17 * 60 + 8, startMinute: 17 * 60) == 17 * 60 + 5)
        // Started 17:00, now 17:18 -> raw suggestion 17:15 > start -> 17:15
        #expect(MinuteFormatter.safeSuggestedCheckoutMinute(fromMinute: 17 * 60 + 18, startMinute: 17 * 60) == 17 * 60 + 15)
        // Started 17:00, now 17:03 -> no 5-min value between 17:00 and 17:03 -> exact 17:03 (never invents 17:05!)
        #expect(MinuteFormatter.safeSuggestedCheckoutMinute(fromMinute: 17 * 60 + 3, startMinute: 17 * 60) == 17 * 60 + 3)
        // Started 22:30, now 22:54 -> raw 22:45 > 22:30 -> 22:45 (5-minute multiple!)
        #expect(MinuteFormatter.safeSuggestedCheckoutMinute(fromMinute: 22 * 60 + 54, startMinute: 22 * 60 + 30) == 22 * 60 + 45)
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
