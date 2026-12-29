import Foundation
import Testing
@testable import ILTimesheetCore

@Suite("v2.11.0 Build 47: Scheduled Checkout & Exact-Minute Picker Preservation")
struct ScheduledCheckoutTests {

    private func vnDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        var comps = DateComponents()
        comps.calendar = .vietnam
        comps.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return comps.date!
    }

    @Test("Case A + C: Future checkout retains custody, live elapsed clamps at schedule, modify/cancel/early checkout work cleanly")
    func testCaseA_and_C_futureScheduleModifyCancelEarly() throws {
        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db)
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1990, siteId: site.id).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị Bình", birthYear: 1992, siteId: site.id).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL04", siteId: site.id)
        let eq2 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL09", siteId: site.id)

        let t0730 = vnDate(2026, 12, 29, 7, 30)
        let t1139 = vnDate(2026, 12, 29, 11, 39)
        let t1500 = vnDate(2026, 12, 29, 15, 0)
        let t1705 = vnDate(2026, 12, 29, 17, 5)
        let day = WorkDate(year: 2026, month: 12, day: 29)

        let s1 = try AttendanceService.startRealTimeSession(in: &db, workerId: w1.id, equipmentId: eq1.id, siteId: site.id, startTime: t0730, now: t0730)
        let s2 = try AttendanceService.startRealTimeSession(in: &db, workerId: w2.id, equipmentId: eq2.id, siteId: site.id, startTime: t0730, now: t0730)

        // Schedule s1 for 17:00 at 11:39
        let outcome = try AttendanceService.checkoutOrScheduleSession(in: &db, sessionId: s1.id, targetEndMinute: 17 * 60, now: t1139)
        guard case .scheduled(let scheduled1) = outcome else {
            Issue.record("Expected .scheduled outcome for 17:00 at 11:39")
            return
        }
        #expect(scheduled1.state == .active)
        #expect(scheduled1.endMinute == nil)
        #expect(scheduled1.scheduledEndMinute == 17 * 60)
        #expect(scheduled1.hasScheduledCheckout)
        #expect(!AttendanceService.isEquipmentAvailable(eq1.id, in: db, now: t1139))
        #expect(PayrollEngine.dailySummary(workerId: w1.id, date: day, sessions: db.sessions).totalCompletedMinutes == 0)

        // Live elapsed MUST clamp at scheduledEndMinute (17:00 = 570m from 07:30) even at 17:05 before execution!
        let rule = PayrollEngine.rule(for: day, rules: db.payrollRules)
        let clampedEst = PayrollEngine.liveDailyEstimate(
            completedMinutes: 0,
            activeStartMinute: 7 * 60 + 30,
            workDate: day,
            rule: rule,
            now: t1705,
            scheduledEndMinute: 17 * 60
        )
        #expect(clampedEst.activeElapsedMinutes == 570)
        #expect(clampedEst.estimatedWageVND == PayrollEngine.dailyWageVND(totalMinutes: 570, rule: rule))

        // Modify s1 schedule 17:00 -> 18:00, then cancel -> remains active & eq1 still occupied!
        let mod = try AttendanceService.scheduleCheckout(in: &db, sessionId: s1.id, scheduledEndMinute: 18 * 60, now: t1139)
        #expect(mod.scheduledEndMinute == 18 * 60)
        let cancelled = try AttendanceService.cancelScheduledCheckout(in: &db, sessionId: s1.id, now: t1139)
        #expect(cancelled.state == .active)
        #expect(cancelled.scheduledEndMinute == nil)
        #expect(!AttendanceService.isEquipmentAvailable(eq1.id, in: db, now: t1139))

        // Schedule s2 for 17:00 at 11:39, then complete early at 15:00 -> retires old schedule & releases eq2 immediately!
        _ = try AttendanceService.checkoutOrScheduleSession(in: &db, sessionId: s2.id, targetEndMinute: 17 * 60, now: t1139)
        let earlyOutcome = try AttendanceService.checkoutOrScheduleSession(in: &db, sessionId: s2.id, targetEndMinute: 15 * 60, now: t1500)
        guard case .completedImmediately(let ended) = earlyOutcome else {
            Issue.record("Expected .completedImmediately for 15:00 at 15:00")
            return
        }
        #expect(ended.first?.state == .completed)
        #expect(ended.first?.endMinute == 15 * 60)
        #expect(ended.first?.scheduledEndMinute == nil)
        #expect(AttendanceService.isEquipmentAvailable(eq2.id, in: db, now: t1500))
    }

    @Test("Case D + E + F: Offline durable persistence, restart recovery, midnight ordering (scheduled BEFORE incomplete), mixed bulk checkout & sync wire JSON")
    func testCaseDEF_offlineRestartMidnightOrderingAndMixedBulk() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-v2110-swift-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let localStore = LocalDatabaseStore(directoryURL: tmpDir)
        let persistence = DurableSnapshotCoordinator(store: localStore)
        let draftStore = CheckOutDraftStore(directoryURL: tmpDir)

        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db)
        let wSched = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn A", birthYear: 1990, siteId: site.id).worker
        let wImm = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị B", birthYear: 1991, siteId: site.id).worker
        let wUnsched = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn C", birthYear: 1992, siteId: site.id).worker
        let eqA = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL01", siteId: site.id)
        let eqB = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL02", siteId: site.id)
        let eqC = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL03", siteId: site.id)

        let t0730 = vnDate(2026, 12, 29, 7, 30)
        let t1139 = vnDate(2026, 12, 29, 11, 39)
        let tNextDay0010 = vnDate(2026, 12, 30, 0, 10)
        let day = WorkDate(year: 2026, month: 12, day: 29)

        let sA = try AttendanceService.startRealTimeSession(in: &db, workerId: wSched.id, equipmentId: eqA.id, siteId: site.id, startTime: t0730, now: t0730)
        let sB = try AttendanceService.startRealTimeSession(in: &db, workerId: wImm.id, equipmentId: eqB.id, siteId: site.id, startTime: t0730, now: t0730)
        let sC = try AttendanceService.startRealTimeSession(in: &db, workerId: wUnsched.id, equipmentId: eqC.id, siteId: site.id, startTime: t0730, now: t0730)

        // Mixed bulk checkout draft at 11:39: sA -> 17:00 (scheduled!), sB -> 11:30 (immediate!)
        let mixedDraft = CheckOutDraft(
            siteId: site.id,
            workDate: day,
            selectedSessionIds: [sA.id, sB.id],
            sessionContextBySessionId: [
                sA.id: CheckOutDraftStore.captureSessionContext(sessionId: sA.id, in: db)!,
                sB.id: CheckOutDraftStore.captureSessionContext(sessionId: sB.id, in: db)!
            ],
            sharedEndMinute: 11 * 60 + 30,
            didManuallyEditSharedEnd: true,
            customEndOverridesBySessionId: [sA.id: 17 * 60]
        )

        let bulkOutcome = try CheckOutSubmissionCoordinator.submitDraft(
            mixedDraft,
            currentSnapshot: db,
            persistence: persistence,
            draftStore: draftStore,
            now: t1139
        )
        #expect(bulkOutcome.failures.isEmpty)
        #expect(bulkOutcome.completedSessionIds == [sB.id])
        #expect(bulkOutcome.scheduledSessionIds == [sA.id])
        #expect(bulkOutcome.didClearDraft)

        // Simulate app restart from disk!
        var reloaded = try localStore.load()
        let reloadedA = reloaded.sessions.first(where: { $0.id == sA.id })!
        let reloadedB = reloaded.sessions.first(where: { $0.id == sB.id })!
        #expect(reloadedA.state == .active && reloadedA.scheduledEndMinute == 17 * 60)
        #expect(reloadedB.state == .completed && reloadedB.endMinute == 11 * 60 + 30)

        // Verify SelfHostedAPIClient advertises `scheduled_checkout` capability and serializes `scheduledEndMinute`!
        #expect(SelfHostedAPIClient.supportedCapabilities.contains("scheduled_checkout"))
        let batch = SelfHostedSyncEngine.prepareSyncBatch(from: reloaded, deviceId: "TEST-DEV-47")
        let sAOp = batch.operations.first(where: { $0.entityId == sA.id })
        #expect(sAOp?.payload.session?.scheduledEndMinute == 17 * 60)
        let wireData = try SelfHostedJSONCodec.makeEncoder().encode(batch.operations)
        let wireStr = String(data: wireData, encoding: .utf8)!
        #expect(wireStr.contains("\"scheduledEndMinute\":1020"))

        // Midnight ordering at 2026-12-30 00:10:
        // - sA (scheduled for 17:00 on 2026-12-29) MUST complete with EXACT 17:00 and `auto_scheduled_checkout`
        // - sC (unscheduled active on 2026-12-29) MUST transition to `.incomplete` with `auto_day_rollover`
        let reconcile = AttendanceService.reconcileStalePreviousDaySessions(in: &reloaded, now: tNextDay0010)
        #expect(reconcile.didMutate)
        #expect(reconcile.executedScheduledSessionIds == [sA.id])
        #expect(reconcile.transitionedSessionIds == [sC.id])

        let finalA = reloaded.sessions.first(where: { $0.id == sA.id })!
        #expect(finalA.state == .completed)
        #expect(finalA.endMinute == 17 * 60)
        #expect(finalA.scheduledEndMinute == nil)
        let assignA = reloaded.equipmentAssignments.first(where: { $0.sessionId == sA.id })!
        #expect(assignA.releaseReason == "auto_scheduled_checkout")

        let finalC = reloaded.sessions.first(where: { $0.id == sC.id })!
        #expect(finalC.state == .incomplete)
        #expect(finalC.endMinute == nil)
        let assignC = reloaded.equipmentAssignments.first(where: { $0.sessionId == sC.id })!
        #expect(assignC.releaseReason == "auto_day_rollover")
    }

    @Test("Section 8 (Build 46 Picker Fix): Opening historical exact timestamps (08:03, 11:17) preserves exact minute when confirmed without moving wheels")
    func testBuild46NativePickerExactMinutePreservation() {
        let standardFiveMinutes: (Int) -> [Int] = { hour in
            stride(from: 0, through: 55, by: 5).map { hour * 60 + $0 }
        }

        // 1. Opening 08:03 (483) — NOT hour 7! Previously `.onAppear` mutated selectedHour 7->8 and snapped 08:03 -> 08:05!
        var state0803 = TimePickerWheelState(
            initialMinute: 8 * 60 + 3,
            existingExactMinute: 8 * 60 + 3,
            fiveMinuteProvider: standardFiveMinutes
        )
        #expect(state0803.selectedHour == 8)
        #expect(state0803.selectedMinuteInHour == 3)
        #expect(state0803.totalMinute == 8 * 60 + 3, "Untouched 08:03 MUST remain 483 (08:03) verbatim")
        // Same-hour no-op change must NOT snap either
        state0803.applyHourChange(from: 8, to: 8, existingExactMinute: 8 * 60 + 3, fiveMinuteProvider: standardFiveMinutes)
        #expect(state0803.totalMinute == 8 * 60 + 3)
        // Actively moving hour wheel 8 -> 9 DOES snap minute to nearest 5-min increment (05)
        state0803.applyHourChange(from: 8, to: 9, existingExactMinute: 8 * 60 + 3, fiveMinuteProvider: standardFiveMinutes)
        #expect(state0803.totalMinute == 9 * 60 + 5)

        // 2. Opening 11:17 (677) and confirming without moving wheels MUST preserve 677 verbatim!
        let state1117 = TimePickerWheelState(
            initialMinute: 11 * 60 + 17,
            existingExactMinute: 11 * 60 + 17,
            fiveMinuteProvider: standardFiveMinutes
        )
        #expect(state1117.selectedHour == 11)
        #expect(state1117.selectedMinuteInHour == 17)
        #expect(state1117.totalMinute == 11 * 60 + 17)
    }
}
