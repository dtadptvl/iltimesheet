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

    @Test("v2.11.1 Build 48: Offline Scheduled Checkout authorization survives outbox coalescing & restart, clears on cancel/manual edit")
    func testOfflineScheduledAuthorizationCoalescingAndClearing() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-v2111-auth-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let localStore = LocalDatabaseStore(directoryURL: tmpDir)

        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db)
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1990, siteId: site.id).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị Bình", birthYear: 1991, siteId: site.id).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL04", siteId: site.id)
        let eq2 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL09", siteId: site.id)

        let t0800 = vnDate(2026, 12, 29, 8, 0)
        let t1139 = vnDate(2026, 12, 29, 11, 39)
        let t1200 = vnDate(2026, 12, 29, 12, 0)
        let t1700 = vnDate(2026, 12, 29, 17, 0)

        let s1 = try AttendanceService.startRealTimeSession(in: &db, workerId: w1.id, equipmentId: eq1.id, siteId: site.id, startTime: t0800, now: t0800)
        let s2 = try AttendanceService.startRealTimeSession(in: &db, workerId: w2.id, equipmentId: eq2.id, siteId: site.id, startTime: t0800, now: t0800)
        // Simulate both already synced at revision 1
        db.pendingMutations.removeAll()

        // 1. Offline schedule s1 for 17:00 -> attaches OfflineScheduledCheckoutAuthorization
        _ = try AttendanceService.scheduleCheckout(in: &db, sessionId: s1.id, scheduledEndMinute: 17 * 60, now: t1139)
        let mAfterSched = db.pendingMutations.first(where: { $0.entity == .session && $0.entityId == s1.id })!
        #expect(mAfterSched.baseRevision == 1)
        #expect(mAfterSched.offlineScheduledAuthorization?.scheduledEndMinute == 17 * 60)
        let origAuthId = mAfterSched.offlineScheduledAuthorization?.authorizationId
        #expect(origAuthId != nil)

        // 2. Local due execution at 17:00 coalesces onto PendingMutation while PRESERVING baseRevision=1 and authorizationId!
        _ = AttendanceService.reconcileDueScheduledCheckouts(in: &db, now: t1700)
        try localStore.save(db)
        let reloaded = try localStore.load()

        let mAfterExec = reloaded.pendingMutations.first(where: { $0.entity == .session && $0.entityId == s1.id })!
        #expect(mAfterExec.baseRevision == 1)
        #expect(mAfterExec.offlineScheduledAuthorization?.authorizationId == origAuthId)
        let batch = SelfHostedSyncEngine.prepareSyncBatch(from: reloaded, deviceId: "DEV-48")
        let s1Op = batch.operations.first(where: { $0.entity == .session && $0.entityId == s1.id })!
        #expect(s1Op.baseRevision == 1)
        #expect(s1Op.payload.sessionOfflineScheduledAuthorization?.authorizationId == origAuthId)
        #expect(s1Op.payload.sessionOfflineScheduledAuthorization?.scheduledEndMinute == 17 * 60)

        // 3. Offline schedule s2 for 17:00 then cancel -> MUST clear offlineScheduledAuthorization!
        _ = try AttendanceService.scheduleCheckout(in: &db, sessionId: s2.id, scheduledEndMinute: 17 * 60, now: t1139)
        #expect(db.pendingMutations.first(where: { $0.entity == .session && $0.entityId == s2.id })?.offlineScheduledAuthorization != nil)
        _ = try AttendanceService.cancelScheduledCheckout(in: &db, sessionId: s2.id, now: t1200)
        #expect(db.pendingMutations.first(where: { $0.entity == .session && $0.entityId == s2.id })?.offlineScheduledAuthorization == nil)
    }

    @Test("v2.11.1 Live Swift-to-Fastify/SQLite E2E (when IL_LIVE_V2111_SERVER_URL is set): Cases C, D, E (restart + lost-response retry) & F using real Swift wire payloads")
    func testLiveSwiftToFastify_CasesA_through_F() async throws {
        guard let urlStr = ProcessInfo.processInfo.environment["IL_LIVE_V2111_SERVER_URL"],
              let pairingCode = ProcessInfo.processInfo.environment["IL_LIVE_V2111_PAIRING_CODE"],
              let baseURL = URL(string: urlStr) else {
            return
        }

        func setServerVNTime(_ dayISO: String, _ hh: Int, _ mm: Int) async throws {
            var req = URLRequest(url: baseURL.appendingPathComponent("__test/set-vn-time"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: ["dayISO": dayISO, "hh": hh, "mm": mm])
            let (_, resp) = try await URLSession.shared.data(for: req)
            #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-v2111-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let localStore = LocalDatabaseStore(directoryURL: tmpDir)

        struct StaticTokenProvider: BearerTokenProvider {
            let token: String
            func currentBearerToken() async throws -> String { token }
        }

        let unauthClient = SelfHostedAPIClient(baseURL: baseURL)
        let paired = try await unauthClient.pairDevice(pairingCode: pairingCode, deviceName: "Swift Live E2E B48")
        let api = SelfHostedAPIClient(baseURL: baseURL, tokenProvider: StaticTokenProvider(token: paired.token))
        let engine = SelfHostedSyncEngine(api: api)

        // Start on 2026-12-29 08:00 VN
        try await setServerVNTime("2026-12-29", 8, 0)
        let t0800 = vnDate(2026, 12, 29, 8, 0)
        let t1139 = vnDate(2026, 12, 29, 11, 39)
        let t1400 = vnDate(2026, 12, 29, 14, 0)
        let t1700 = vnDate(2026, 12, 29, 17, 0)
        let t1830 = vnDate(2026, 12, 29, 18, 30)
        let tNext0800 = vnDate(2026, 12, 30, 8, 0)

        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, now: t0800)
        let wC = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn C", birthYear: 1990, siteId: site.id, now: t0800).worker
        let wD = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị D", birthYear: 1991, siteId: site.id, now: t0800).worker
        let wE = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn E", birthYear: 1992, siteId: site.id, now: t0800).worker
        let eqC = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL31", siteId: site.id, now: t0800)
        let eqD = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL32", siteId: site.id, now: t0800)
        let eqE = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL33", siteId: site.id, now: t0800)

        let sC = try AttendanceService.startRealTimeSession(in: &db, workerId: wC.id, equipmentId: eqC.id, siteId: site.id, startTime: t0800, now: t0800)
        let sD = try AttendanceService.startRealTimeSession(in: &db, workerId: wD.id, equipmentId: eqD.id, siteId: site.id, startTime: t0800, now: t0800)
        let sE = try AttendanceService.startRealTimeSession(in: &db, workerId: wE.id, equipmentId: eqE.id, siteId: site.id, startTime: t0800, now: t0800)

        // Initial sync at 08:00 so all 3 sessions & assignments are authoritative rev=1 on server!
        let initBatch = SelfHostedSyncEngine.prepareSyncBatch(from: db, deviceId: paired.deviceId)
        let initRT = try await engine.executeNetworkRoundTrip(batch: initBatch)
        let initMerge = SelfHostedSyncEngine.mergeSyncResults(into: &db, batch: initBatch, pushResponse: initRT.pushResponse, pullResponse: initRT.pullResponse, now: t0800)
        #expect(initMerge.conflictsDetected == 0)
        #expect(db.pendingMutations.isEmpty)

        // === CASE C: Offline schedule sC for 17:00 at 11:39, reconnect BEFORE due time (14:00) ===
        _ = try AttendanceService.scheduleCheckout(in: &db, sessionId: sC.id, scheduledEndMinute: 17 * 60, now: t1139)
        try await setServerVNTime("2026-12-29", 14, 0)
        let batchC = SelfHostedSyncEngine.prepareSyncBatch(from: db, deviceId: paired.deviceId)
        let rtC = try await engine.executeNetworkRoundTrip(batch: batchC)
        let mergeC = SelfHostedSyncEngine.mergeSyncResults(into: &db, batch: batchC, pushResponse: rtC.pushResponse, pullResponse: rtC.pullResponse, now: t1400)
        #expect(mergeC.conflictsDetected == 0)
        #expect(db.pendingMutations.isEmpty)
        #expect(db.sessions.first(where: { $0.id == sC.id })?.state == .active)
        #expect(db.sessions.first(where: { $0.id == sC.id })?.scheduledEndMinute == 17 * 60)

        // === CASE D: Offline schedule sD for 17:00 at 11:39, execute locally at 17:00, reconnect SAME DAY at 18:30 ===
        _ = try AttendanceService.scheduleCheckout(in: &db, sessionId: sD.id, scheduledEndMinute: 17 * 60, now: t1139)
        // Also offline schedule sE for 17:00 at 11:39, execute locally at 17:00, but DO NOT sync sE until next day!
        var dbOfflineE = db
        _ = try AttendanceService.scheduleCheckout(in: &dbOfflineE, sessionId: sE.id, scheduledEndMinute: 17 * 60, now: t1139)
        _ = AttendanceService.reconcileDueScheduledCheckouts(in: &dbOfflineE, now: t1700)
        // Keep ONLY sE's pending mutations in dbOfflineE (simulate second offline device or isolated sE snapshot surviving app restart!)
        let eAssignIds = Set(dbOfflineE.equipmentAssignments.filter { $0.sessionId == sE.id }.map(\.id))
        dbOfflineE.pendingMutations = dbOfflineE.pendingMutations.filter { m in
            m.entityId == sE.id || eAssignIds.contains(m.entityId)
        }
        try localStore.save(dbOfflineE)

        // Sync sD at 18:30 same day (server also executes sC at 17:00!)
        _ = AttendanceService.reconcileDueScheduledCheckouts(in: &db, now: t1700)
        try await setServerVNTime("2026-12-29", 18, 30)
        let batchD = SelfHostedSyncEngine.prepareSyncBatch(from: db, deviceId: paired.deviceId)
        let rtD = try await engine.executeNetworkRoundTrip(batch: batchD)
        let mergeD = SelfHostedSyncEngine.mergeSyncResults(into: &db, batch: batchD, pushResponse: rtD.pushResponse, pullResponse: rtD.pullResponse, now: t1830)
        #expect(mergeD.conflictsDetected == 0)
        #expect(db.pendingMutations.isEmpty)
        #expect(db.sessions.first(where: { $0.id == sC.id })?.state == .completed)
        #expect(db.sessions.first(where: { $0.id == sC.id })?.endMinute == 17 * 60)
        #expect(db.sessions.first(where: { $0.id == sD.id })?.state == .completed)
        #expect(db.sessions.first(where: { $0.id == sD.id })?.endMinute == 17 * 60)

        // === CASE E: Advance server past midnight to 2026-12-30 08:00 (server rolls sE -> incomplete, auto_day_rollover!) ===
        // Reload dbOfflineE from disk (simulating app restart!), push REAL Swift batchE, simulate LOST RESPONSE, retry SAME batchE, then merge!
        try await setServerVNTime("2026-12-30", 8, 0)
        // Trigger server midnight rollover via pull before offline device reconnects
        _ = try await api.pull(since: 0)

        var reloadedE = try localStore.load()
        let batchE = SelfHostedSyncEngine.prepareSyncBatch(from: reloadedE, deviceId: paired.deviceId)
        #expect(batchE.operations.count == 2)
        let sEOp = batchE.operations.first(where: { (op: SyncPushOperation) in op.entity == SyncMutationEntity.session && op.entityId == sE.id })!
        #expect(sEOp.baseRevision == 1)
        #expect(sEOp.payload.sessionOfflineScheduledAuthorization?.scheduledEndMinute == 17 * 60)

        // 1st push commits on server, simulate lost HTTP response (do NOT merge into reloadedE!)
        let lostRT = try await engine.executeNetworkRoundTrip(batch: batchE)
        let lostResults = lostRT.pushResponse?.results ?? []
        let lostSessionStatus = lostResults.first(where: { (r: SyncPushOperationResult) in r.entityId == sE.id })?.status
        let lostAssignStatus = lostResults.first(where: { (r: SyncPushOperationResult) in r.entity == SyncMutationEntity.equipmentAssignment })?.status
        #expect(lostSessionStatus == SyncPushOperationStatus.applied)
        #expect(lostAssignStatus == SyncPushOperationStatus.duplicate)

        // 2nd push retries EXACT SAME batchE (same operationIds!) -> BOTH converge as duplicate!
        let retryRT = try await engine.executeNetworkRoundTrip(batch: batchE)
        let retryResults = retryRT.pushResponse?.results ?? []
        #expect(retryResults.count == 2)
        #expect(retryResults.allSatisfy { (res: SyncPushOperationResult) in res.status == SyncPushOperationStatus.duplicate })
        let mergeE = SelfHostedSyncEngine.mergeSyncResults(into: &reloadedE, batch: batchE, pushResponse: retryRT.pushResponse, pullResponse: retryRT.pullResponse, now: tNext0800)
        #expect(mergeE.conflictsDetected == 0)
        #expect(reloadedE.pendingMutations.isEmpty)
        let finalSE = reloadedE.sessions.first(where: { $0.id == sE.id })!
        #expect(finalSE.state == .completed)
        #expect(finalSE.endMinute == 17 * 60)
        #expect(PayrollEngine.dailySummary(workerId: wE.id, date: WorkDate(year: 2026, month: 12, day: 29), sessions: reloadedE.sessions).dailyWageVND == 270_000)
    }

    @Test("v2.11.7 Cases A & B: Complete same-day future shift range (00:06 -> 07:30-11:30), immediate custody, progression, execution & guards")
    func testV2117_CaseA_and_CaseB_CompleteFutureShiftRange() throws {
        let day = WorkDate(year: 2026, month: 12, day: 31)
        let tomorrow = WorkDate(year: 2027, month: 1, day: 1)
        let t0006 = vnDate(2026, 12, 31, 0, 6)
        let t0729 = vnDate(2026, 12, 31, 7, 29)
        let t0730 = vnDate(2026, 12, 31, 7, 30)
        let t0930 = vnDate(2026, 12, 31, 9, 30)
        let t1130 = vnDate(2026, 12, 31, 11, 30)

        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, now: t0006)
        let wA = try AttendanceService.createWorker(in: &db, fullName: "Lê Thị Anh", birthYear: 1984, siteId: site.id, now: t0006).worker
        let wB = try AttendanceService.createWorker(in: &db, fullName: "Trần Văn Bình", birthYear: 1990, siteId: site.id, now: t0006).worker
        let wC = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Thị Cúc", birthYear: 1988, siteId: site.id, now: t0006).worker
        let eq04 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL04", siteId: site.id, now: t0006)
        let eq05 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL05", siteId: site.id, now: t0006)
        let eq06 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL06", siteId: site.id, now: t0006)

        // 1. Unapproved future range (allowFutureStartToday: false) MUST be rejected
        let unapprovedBulk = AttendanceService.bulkRecordAttendance(
            in: &db,
            workerIds: [wA.id],
            workDate: day,
            equipmentByWorker: [wA.id: eq04.id],
            siteId: site.id,
            startMinute: 450,
            endMinute: 690,
            startMinuteByWorker: [wA.id: 450],
            endMinuteByWorker: [wA.id: 690],
            allowFutureStartToday: false,
            now: t0006
        )
        #expect(unapprovedBulk.succeededWorkerIds.isEmpty)
        #expect(unapprovedBulk.failures.count == 1)
        // Invalid range (11:30 -> 07:30) MUST fail
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.upsertStructuredSession(
                in: &db, workerId: wA.id, workDate: day,
                startMinute: 690, endMinute: 450, equipmentId: eq04.id, siteId: site.id,
                allowFutureStartToday: true, now: t0006
            )
        }
        // Future calendar date MUST fail even with allowFutureStartToday: true
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.upsertStructuredSession(
                in: &db, workerId: wA.id, workDate: tomorrow,
                startMinute: 450, endMinute: 690, equipmentId: eq04.id, siteId: site.id,
                allowFutureStartToday: true, now: t0006
            )
        }
        // Missing equipment MUST fail for complete same-day future shift
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.upsertStructuredSession(
                in: &db, workerId: wA.id, workDate: day,
                startMinute: 450, endMinute: 690, equipmentId: nil, siteId: site.id,
                allowFutureStartToday: true, now: t0006
            )
        }

        // 2. Approved 07:30–11:30 at 00:06 via bulkRecordAttendance (shared + individual override) SUCCEEDS!
        let bulkRes = AttendanceService.bulkRecordAttendance(
            in: &db,
            workerIds: [wA.id, wB.id],
            workDate: day,
            equipmentByWorker: [wA.id: eq04.id, wB.id: eq05.id],
            siteId: site.id,
            startMinute: 450,
            endMinute: 690,
            startMinuteByWorker: [wB.id: 480],
            endMinuteByWorker: [wB.id: 720],
            allowFutureStartToday: true,
            now: t0006
        )
        #expect(bulkRes.failures.isEmpty)
        #expect(bulkRes.succeededWorkerIds.count == 2)
        let sA = try #require(db.sessions.first(where: { $0.workerId == wA.id && $0.deletedAt == nil }))
        let sB = try #require(db.sessions.first(where: { $0.workerId == wB.id && $0.deletedAt == nil }))
        #expect(sA.state == .active && sA.startMinute == 450 && sA.endMinute == nil && sA.scheduledEndMinute == 690)
        #expect(sB.state == .active && sB.startMinute == 480 && sB.endMinute == nil && sB.scheduledEndMinute == 720)

        // Immediate equipment reservation: IL04 is occupied and blocks conflicting active/scheduled worker!
        let assignA = try #require(db.equipmentAssignments.first(where: { $0.sessionId == sA.id && $0.deletedAt == nil }))
        #expect(assignA.returnedAt == nil)
        #expect(!AttendanceService.isEquipmentAvailable(eq04.id, in: db, now: t0006))
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.upsertStructuredSession(
                in: &db, workerId: wC.id, workDate: day,
                startMinute: 450, endMinute: 690, equipmentId: eq04.id, siteId: site.id,
                allowFutureStartToday: true, now: t0006
            )
        }

        // Pending mutation carries BOTH allowFutureStartToday AND offlineScheduledAuthorization!
        let mutA = try #require(db.pendingMutations.first(where: { $0.entity == .session && $0.entityId == sA.id }))
        #expect(mutA.allowFutureStartToday == true)
        #expect(mutA.offlineScheduledAuthorization?.scheduledEndMinute == 690)

        // Elapsed duration & live wage remain 0 before 07:30, start at 07:30, 120m at 09:30!
        let dayRule = PayrollEngine.rule(for: day, rules: db.payrollRules)
        let est0006 = PayrollEngine.liveDailyEstimate(completedMinutes: 0, activeStartMinute: 450, workDate: day, rule: dayRule, now: t0006, scheduledEndMinute: 690)
        #expect(est0006.activeElapsedMinutes == 0 && est0006.estimatedWageVND == 0)
        let est0729 = PayrollEngine.liveDailyEstimate(completedMinutes: 0, activeStartMinute: 450, workDate: day, rule: dayRule, now: t0729, scheduledEndMinute: 690)
        #expect(est0729.activeElapsedMinutes == 0 && est0729.estimatedWageVND == 0)
        let est0730 = PayrollEngine.liveDailyEstimate(completedMinutes: 0, activeStartMinute: 450, workDate: day, rule: dayRule, now: t0730, scheduledEndMinute: 690)
        #expect(est0730.activeElapsedMinutes == 0 && est0730.estimatedWageVND == 0)
        let est0930 = PayrollEngine.liveDailyEstimate(completedMinutes: 0, activeStartMinute: 450, workDate: day, rule: dayRule, now: t0930, scheduledEndMinute: 690)
        #expect(est0930.activeElapsedMinutes == 120 && est0930.estimatedWageVND == 50_000)

        // Case B: Premature immediate completion before 07:30 STILL throws!
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: sA.id, endTime: t0730, now: t0006)
        }
        // Modifying schedule 11:30 -> 12:30 before 07:30 works cleanly; cancelling keeps active + custody!
        let modifiedB = try AttendanceService.scheduleCheckout(in: &db, sessionId: sB.id, scheduledEndMinute: 750, now: t0006)
        #expect(modifiedB.state == .active && modifiedB.scheduledEndMinute == 750)
        let cancelledB = try AttendanceService.cancelScheduledCheckout(in: &db, sessionId: sB.id, now: t0006)
        #expect(cancelledB.state == .active && cancelledB.scheduledEndMinute == nil && cancelledB.startMinute == 480)
        #expect(!AttendanceService.isEquipmentAvailable(eq05.id, in: db, now: t0006))

        // Deleting a future scheduled session retires reservation & schedule cleanly
        let sC = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: wC.id, workDate: day,
            startMinute: 450, endMinute: 690, equipmentId: eq06.id, siteId: site.id,
            allowFutureStartToday: true, now: t0006
        )[0]
        #expect(!AttendanceService.isEquipmentAvailable(eq06.id, in: db, now: t0006))
        try AttendanceService.deleteSession(in: &db, sessionId: sC.id, now: t0006)
        #expect(AttendanceService.isEquipmentAvailable(eq06.id, in: db, now: t0006))

        // At 11:30, scheduled checkout executes once: 240 min, 100,000 VND, releases IL04!
        let executed = AttendanceService.reconcileDueScheduledCheckouts(in: &db, now: t1130)
        #expect(executed.executedSessionIds.count == 1)
        let doneA = try #require(db.sessions.first(where: { $0.id == sA.id }))
        #expect(doneA.state == .completed && doneA.startMinute == 450 && doneA.endMinute == 690 && doneA.scheduledEndMinute == nil)
        #expect(AttendanceService.isEquipmentAvailable(eq04.id, in: db, now: t1130))
        let finalPay = PayrollEngine.dailySiteSummary(workerId: wA.id, date: day, siteId: site.id, allSessions: db.sessions, rules: db.payrollRules)
        #expect(finalPay.totalCompletedMinutes == 240 && finalPay.dailyWageVND == 100_000)
        // Idempotent second call executes 0
        #expect(AttendanceService.reconcileDueScheduledCheckouts(in: &db, now: t1130).executedSessionIds.isEmpty)
    }

    @Test("v2.11.7 Live Swift-to-Fastify/SQLite Case C (when IL_LIVE_V2117_SERVER_URL is set): 00:06 -> 07:30-11:30 sync convergence across before-start, active, after-end & post-midnight rollover")
    func testV2117_LiveSwiftToFastify_CaseC_FutureShiftOfflineConvergence() async throws {
        guard let urlStr = ProcessInfo.processInfo.environment["IL_LIVE_V2117_SERVER_URL"],
              let pairingCode = ProcessInfo.processInfo.environment["IL_LIVE_V2117_PAIRING_CODE"],
              let baseURL = URL(string: urlStr) else {
            return
        }

        func setServerVNTime(_ dayISO: String, _ hh: Int, _ mm: Int) async throws {
            var req = URLRequest(url: baseURL.appendingPathComponent("__test/set-vn-time"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: ["dayISO": dayISO, "hh": hh, "mm": mm])
            let (_, resp) = try await URLSession.shared.data(for: req)
            #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-v2117-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let localStore = LocalDatabaseStore(directoryURL: tmpDir)

        struct StaticTokenProvider: BearerTokenProvider {
            let token: String
            func currentBearerToken() async throws -> String { token }
        }

        let unauthClient = SelfHostedAPIClient(baseURL: baseURL)
        let paired = try await unauthClient.pairDevice(pairingCode: pairingCode, deviceName: "Swift Live E2E B53")
        let api = SelfHostedAPIClient(baseURL: baseURL, tokenProvider: StaticTokenProvider(token: paired.token))
        let engine = SelfHostedSyncEngine(api: api)

        let day = WorkDate(year: 2026, month: 12, day: 31)
        let t0006 = vnDate(2026, 12, 31, 0, 6)
        let t0600 = vnDate(2026, 12, 31, 6, 0)
        let t0930 = vnDate(2026, 12, 31, 9, 30)
        let t1130 = vnDate(2026, 12, 31, 11, 30)
        let t1230 = vnDate(2026, 12, 31, 12, 30)
        let tNext0800 = vnDate(2027, 1, 1, 8, 0)

        try await setServerVNTime("2026-12-31", 0, 6)
        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, now: t0006)
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Lê Thị Anh", birthYear: 1984, siteId: site.id, now: t0006).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Trần Văn Bình", birthYear: 1990, siteId: site.id, now: t0006).worker
        let w3 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Thị Cúc", birthYear: 1988, siteId: site.id, now: t0006).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL04", siteId: site.id, now: t0006)
        let eq2 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL05", siteId: site.id, now: t0006)
        let eq3 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL06", siteId: site.id, now: t0006)

        // Seed directory on server at 00:06
        let seedBatch = SelfHostedSyncEngine.prepareSyncBatch(from: db, deviceId: paired.deviceId)
        let seedRT = try await engine.executeNetworkRoundTrip(batch: seedBatch)
        let seedMerge = SelfHostedSyncEngine.mergeSyncResults(into: &db, batch: seedBatch, pushResponse: seedRT.pushResponse, pullResponse: seedRT.pullResponse, now: t0006)
        #expect(seedMerge.conflictsDetected == 0)

        // (1) Create w1 (07:30-11:30, IL04) offline at 00:06, reconnect BEFORE start (06:00) -> stays active+scheduled on server!
        let s1 = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: w1.id, workDate: day,
            startMinute: 450, endMinute: 690, equipmentId: eq1.id, siteId: site.id,
            allowFutureStartToday: true, now: t0006
        )[0]
        // Also prepare w3 (07:30, IL06) created & pushed at 00:06 WITHOUT scheduled end, then scheduled offline on isolated snapshot to test Case C(4) midnight rollover convergence!
        let s3 = try AttendanceService.startRealTimeSession(
            in: &db, workerId: w3.id, equipmentId: eq3.id, siteId: site.id,
            startTime: vnDate(2026, 12, 31, 7, 30), allowFutureStartToday: true, now: t0006
        )

        try await setServerVNTime("2026-12-31", 6, 0)
        let b1 = SelfHostedSyncEngine.prepareSyncBatch(from: db, deviceId: paired.deviceId)
        let rt1 = try await engine.executeNetworkRoundTrip(batch: b1)
        let m1 = SelfHostedSyncEngine.mergeSyncResults(into: &db, batch: b1, pushResponse: rt1.pushResponse, pullResponse: rt1.pullResponse, now: t0600)
        #expect(m1.conflictsDetected == 0)
        #expect(db.sessions.first(where: { $0.id == s1.id })?.state == .active)
        #expect(db.sessions.first(where: { $0.id == s1.id })?.scheduledEndMinute == 690)

        // Snapshot offline device for s3 BEFORE midnight rollover: schedules s3 for 11:30 at 00:06 (BEFORE 07:30 start!), executes locally at 11:30, persists to disk!
        var dbOffline3 = db
        _ = try AttendanceService.scheduleCheckout(in: &dbOffline3, sessionId: s3.id, scheduledEndMinute: 690, now: t0006)
        _ = AttendanceService.reconcileDueScheduledCheckouts(in: &dbOffline3, now: t1130)
        try localStore.save(dbOffline3)

        // (2) Create w2 (07:30-11:30, IL05) offline at 00:06, reconnect DURING shift (09:30) -> active+scheduled, 120 min live!
        let s2 = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: w2.id, workDate: day,
            startMinute: 450, endMinute: 690, equipmentId: eq2.id, siteId: site.id,
            allowFutureStartToday: true, now: t0006
        )[0]
        try await setServerVNTime("2026-12-31", 9, 30)
        let b2 = SelfHostedSyncEngine.prepareSyncBatch(from: db, deviceId: paired.deviceId)
        let rt2 = try await engine.executeNetworkRoundTrip(batch: b2)
        let m2 = SelfHostedSyncEngine.mergeSyncResults(into: &db, batch: b2, pushResponse: rt2.pushResponse, pullResponse: rt2.pullResponse, now: t0930)
        #expect(m2.conflictsDetected == 0)
        #expect(db.sessions.first(where: { $0.id == s2.id })?.state == .active)
        #expect(db.sessions.first(where: { $0.id == s2.id })?.scheduledEndMinute == 690)

        // (3) Advance server past 11:30 (12:30) -> pull confirms s1 & s2 auto-completed (240m, 100,000 VND, equipment released)!
        try await setServerVNTime("2026-12-31", 12, 30)
        let b3 = SelfHostedSyncEngine.prepareSyncBatch(from: db, deviceId: paired.deviceId)
        let rt3 = try await engine.executeNetworkRoundTrip(batch: b3)
        let m3 = SelfHostedSyncEngine.mergeSyncResults(into: &db, batch: b3, pushResponse: rt3.pushResponse, pullResponse: rt3.pullResponse, now: t1230)
        #expect(m3.conflictsDetected == 0)
        #expect(db.sessions.first(where: { $0.id == s1.id })?.state == .completed)
        #expect(db.sessions.first(where: { $0.id == s1.id })?.endMinute == 690)
        #expect(db.sessions.first(where: { $0.id == s2.id })?.state == .completed)
        #expect(db.sessions.first(where: { $0.id == s2.id })?.endMinute == 690)
        #expect(AttendanceService.isEquipmentAvailable(eq1.id, in: db, now: t1230))
        #expect(AttendanceService.isEquipmentAvailable(eq2.id, in: db, now: t1230))

        // (4) Advance server past midnight to 2027-01-01 08:00 (server rolls s3 -> incomplete, auto_day_rollover!)
        // Reload dbOffline3 from disk (authorized at 00:06 < 07:30 start!), push + lost-response retry -> converges cleanly to completed 07:30-11:30!
        try await setServerVNTime("2027-01-01", 8, 0)
        _ = try await api.pull(since: 0)
        var reloaded3 = try localStore.load()
        let b4 = SelfHostedSyncEngine.prepareSyncBatch(from: reloaded3, deviceId: paired.deviceId)
        let lostRT = try await engine.executeNetworkRoundTrip(batch: b4)
        #expect(lostRT.pushResponse?.results.first(where: { $0.entityId == s3.id })?.status == .applied)
        let retryRT = try await engine.executeNetworkRoundTrip(batch: b4)
        #expect(retryRT.pushResponse?.results.allSatisfy { $0.status == .duplicate } == true)
        let m4 = SelfHostedSyncEngine.mergeSyncResults(into: &reloaded3, batch: b4, pushResponse: retryRT.pushResponse, pullResponse: retryRT.pullResponse, now: tNext0800)
        #expect(m4.conflictsDetected == 0)
        #expect(reloaded3.pendingMutations.isEmpty)
        let final3 = try #require(reloaded3.sessions.first(where: { $0.id == s3.id }))
        #expect(final3.state == .completed && final3.startMinute == 450 && final3.endMinute == 690)
    }

    @Test("v2.11.8 Case A: Quick Text preserves scheduled checkout, session identity, custody, no-op on unchanged/reordered, deliberate modify/cancel & ambiguity guard")
    func testV2118_CaseA_QuickTextPreservesScheduledCheckout() throws {
        let day = WorkDate(year: 2026, month: 12, day: 31)
        let t0108 = vnDate(2026, 12, 31, 1, 8)
        let t1130 = vnDate(2026, 12, 31, 11, 30)
        let t1200 = vnDate(2026, 12, 31, 12, 0)

        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, now: t0108)
        let worker = try AttendanceService.createWorker(in: &db, fullName: "Lê Thị Anh", birthYear: 1984, siteId: site.id, now: t0108).worker
        let eq04 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL04", siteId: site.id, now: t0108)
        let eq09 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL09", siteId: site.id, now: t0108)

        // Create completed 00h00-01h00 (IL09) and scheduled future 07h30-11h30 (IL04)
        let s1 = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: worker.id, workDate: day,
            startMinute: 0, endMinute: 60, equipmentId: eq09.id, siteId: site.id,
            notes: "Ca đêm ngắn", now: t0108
        )[0]
        let s2 = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: worker.id, workDate: day,
            startMinute: 450, endMinute: 690, equipmentId: eq04.id, siteId: site.id,
            notes: "Ca sáng hẹn giờ", allowFutureStartToday: true, now: t0108
        )[0]
        #expect(s2.state == .active && s2.endMinute == nil && s2.scheduledEndMinute == 690)
        let origSchedAt = s2.scheduledCheckoutAt
        let origRev2 = s2.revision
        let origAssign2 = try #require(db.equipmentAssignments.first(where: { $0.sessionId == s2.id && $0.deletedAt == nil }))
        #expect(origAssign2.returnedAt == nil)

        // 1. Opening Quick Text accurately represents scheduled end time (`7h30-11h30`, NOT `7h30-`)!
        let daySessions = db.sessions.filter { !$0.isDeleted && $0.workerId == worker.id && $0.workDate == day }
        let formatted = SessionTextParser.formatSessionsForEditing(daySessions)
        #expect(formatted == "0h-1h\n7h30-11h30")

        // 2. Saving unchanged Quick Text is a true NO-OP (0 mutations, rev unchanged, custody untouched)!
        let mutCountBeforeNoOp = db.pendingMutations.count
        _ = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: worker.id, workDate: day, text: formatted,
            allowFutureStartToday: false, now: t0108
        )
        #expect(db.pendingMutations.count == mutCountBeforeNoOp)
        let afterNoOp2 = try #require(db.sessions.first(where: { $0.id == s2.id }))
        #expect(afterNoOp2.revision == origRev2 && afterNoOp2.scheduledEndMinute == 690 && afterNoOp2.scheduledCheckoutAt == origSchedAt)

        // 3. Editing ONLY the completed session (`0h-1h` -> `0h-1h05`) preserves s2's exact UUID, scheduledEndMinute, auth, notes & custody!
        _ = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: worker.id, workDate: day, text: "0h-1h05\n7h30-11h30",
            allowFutureStartToday: false, now: t0108
        )
        let edited1 = try #require(db.sessions.first(where: { $0.id == s1.id }))
        let untouched2 = try #require(db.sessions.first(where: { $0.id == s2.id }))
        #expect(edited1.endMinute == 65 && edited1.equipmentId == eq09.id)
        #expect(untouched2.revision == origRev2)
        #expect(untouched2.state == .active && untouched2.endMinute == nil && untouched2.scheduledEndMinute == 690)
        #expect(untouched2.scheduledCheckoutAt == origSchedAt && untouched2.equipmentId == eq04.id && untouched2.notes == "Ca sáng hẹn giờ")
        #expect(db.equipmentAssignments.first(where: { $0.id == origAssign2.id })?.returnedAt == nil)

        // 4. Reordering with equivalent notation (`07:30-11:30\n00:00-01:05`) is a true NO-OP preserving both identities!
        let mutCountBeforeReorder = db.pendingMutations.count
        _ = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: worker.id, workDate: day, text: "07:30-11:30\n00:00-01:05",
            allowFutureStartToday: false, now: t0108
        )
        #expect(db.pendingMutations.count == mutCountBeforeReorder)

        // 5. Ambiguous multi-session edits (changing BOTH intervals without unique anchors) MUST be rejected!
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.saveDaySessionsFromText(
                in: &db, workerId: worker.id, workDate: day, text: "0h10-0h50\n8h-12h",
                allowFutureStartToday: true, now: t0108
            )
        }

        // 6. Explicit valid schedule modification (`7h30-11h30` -> `7h30-12h`) updates scheduledEndMinute = 720 while keeping custody open!
        _ = try AttendanceService.saveDaySessionsFromText(
            in: &db, workerId: worker.id, workDate: day, text: "0h-1h05\n7h30-12h",
            allowFutureStartToday: false, now: t0108
        )
        let mod2 = try #require(db.sessions.first(where: { $0.id == s2.id }))
        #expect(mod2.state == .active && mod2.endMinute == nil && mod2.scheduledEndMinute == 720 && mod2.equipmentId == eq04.id)
        #expect(db.equipmentAssignments.first(where: { $0.sessionId == s2.id && $0.deletedAt == nil })?.returnedAt == nil)

        // 7. Scheduled checkout does NOT run early at 11:30 (modified to 12:00!), and executes cleanly at 12:00 releasing IL04!
        #expect(AttendanceService.reconcileDueScheduledCheckouts(in: &db, now: t1130).executedSessionIds.isEmpty)
        let exec = AttendanceService.reconcileDueScheduledCheckouts(in: &db, now: t1200)
        #expect(exec.executedSessionIds == [s2.id])
        let done2 = try #require(db.sessions.first(where: { $0.id == s2.id }))
        #expect(done2.state == .completed && done2.startMinute == 450 && done2.endMinute == 720 && done2.scheduledEndMinute == nil)
        #expect(AttendanceService.isEquipmentAvailable(eq04.id, in: db, now: t1200))
    }

    @Test("v2.11.8 Live Swift-to-Fastify/SQLite Case D (when IL_LIVE_V2118_SERVER_URL is set): Entire future shift created offline and FIRST synced after scheduled end AND after midnight")
    func testV2118_LiveSwiftToFastify_CaseD_FullyOfflineFirstSyncAfterEndAndAfterMidnight() async throws {
        guard let urlStr = ProcessInfo.processInfo.environment["IL_LIVE_V2118_SERVER_URL"],
              let pairingCode = ProcessInfo.processInfo.environment["IL_LIVE_V2118_PAIRING_CODE"],
              let baseURL = URL(string: urlStr) else {
            return
        }

        func setServerVNTime(_ dayISO: String, _ hh: Int, _ mm: Int) async throws {
            var req = URLRequest(url: baseURL.appendingPathComponent("__test/set-vn-time"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: ["dayISO": dayISO, "hh": hh, "mm": mm])
            let (_, resp) = try await URLSession.shared.data(for: req)
            #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-v2118-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let storeD1 = LocalDatabaseStore(directoryURL: tmpDir.appendingPathComponent("d1"))
        let storeD2 = LocalDatabaseStore(directoryURL: tmpDir.appendingPathComponent("d2"))
        let storeD3 = LocalDatabaseStore(directoryURL: tmpDir.appendingPathComponent("d3"))

        struct StaticTokenProvider: BearerTokenProvider {
            let token: String
            func currentBearerToken() async throws -> String { token }
        }

        let unauthClient = SelfHostedAPIClient(baseURL: baseURL)
        let paired = try await unauthClient.pairDevice(pairingCode: pairingCode, deviceName: "Swift Live E2E B54")
        let api = SelfHostedAPIClient(baseURL: baseURL, tokenProvider: StaticTokenProvider(token: paired.token))
        let engine = SelfHostedSyncEngine(api: api)

        let day = WorkDate(year: 2026, month: 12, day: 31)
        let nextDay = WorkDate(year: 2027, month: 1, day: 1)
        let t0006 = vnDate(2026, 12, 31, 0, 6)
        let t1130 = vnDate(2026, 12, 31, 11, 30)
        let t1200 = vnDate(2026, 12, 31, 12, 0)
        let t1230 = vnDate(2026, 12, 31, 12, 30)
        let tNext0730 = vnDate(2027, 1, 1, 7, 30)
        let tNext0800 = vnDate(2027, 1, 1, 8, 0)

        // Seed shared directory (Site, workers, equipment) at 00:06 — NO attendance sessions yet!
        try await setServerVNTime("2026-12-31", 0, 6)
        var dbBase = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &dbBase, now: t0006)
        let wD1 = try AttendanceService.createWorker(in: &dbBase, fullName: "Lê Thị Anh", birthYear: 1984, siteId: site.id, now: t0006).worker
        let wD2 = try AttendanceService.createWorker(in: &dbBase, fullName: "Trần Văn Bình", birthYear: 1990, siteId: site.id, now: t0006).worker
        let wD3 = try AttendanceService.createWorker(in: &dbBase, fullName: "Nguyễn Thị Cúc", birthYear: 1988, siteId: site.id, now: t0006).worker
        let wOther = try AttendanceService.createWorker(in: &dbBase, fullName: "Phạm Văn Dũng", birthYear: 1991, siteId: site.id, now: t0006).worker
        let eq04 = try AttendanceService.findOrCreateEquipment(in: &dbBase, code: "IL04", siteId: site.id, now: t0006)
        let eq05 = try AttendanceService.findOrCreateEquipment(in: &dbBase, code: "IL05", siteId: site.id, now: t0006)
        let eq06 = try AttendanceService.findOrCreateEquipment(in: &dbBase, code: "IL06", siteId: site.id, now: t0006)

        let seedBatch = SelfHostedSyncEngine.prepareSyncBatch(from: dbBase, deviceId: paired.deviceId)
        let seedRT = try await engine.executeNetworkRoundTrip(batch: seedBatch)
        let seedMerge = SelfHostedSyncEngine.mergeSyncResults(into: &dbBase, batch: seedBatch, pushResponse: seedRT.pushResponse, pullResponse: seedRT.pullResponse, now: t0006)
        #expect(seedMerge.conflictsDetected == 0)

        // === SCENARIO D1: Entire future shift (07:30-11:30, IL04) created OFFLINE at 00:06, completed locally at 11:30, persisted & reloaded, FIRST synced at 12:30 ===
        var dbOffline1 = dbBase
        let sD1 = try AttendanceService.upsertStructuredSession(
            in: &dbOffline1, workerId: wD1.id, workDate: day,
            startMinute: 450, endMinute: 690, equipmentId: eq04.id, siteId: site.id,
            allowFutureStartToday: true, now: t0006
        )[0]
        #expect(sD1.state == .active && sD1.scheduledEndMinute == 690)
        #expect(!AttendanceService.isEquipmentAvailable(eq04.id, in: dbOffline1, now: t0006))
        let exec1 = AttendanceService.reconcileDueScheduledCheckouts(in: &dbOffline1, now: t1130)
        #expect(exec1.executedSessionIds == [sD1.id])
        try storeD1.save(dbOffline1)

        // === SCENARIO D2: Entire future shift (07:30-11:30, IL05) created OFFLINE at 00:06, completed locally at 11:30, persisted & reloaded, FIRST synced AFTER MIDNIGHT ===
        var dbOffline2 = dbBase
        let sD2 = try AttendanceService.upsertStructuredSession(
            in: &dbOffline2, workerId: wD2.id, workDate: day,
            startMinute: 450, endMinute: 690, equipmentId: eq05.id, siteId: site.id,
            allowFutureStartToday: true, now: t0006
        )[0]
        let exec2 = AttendanceService.reconcileDueScheduledCheckouts(in: &dbOffline2, now: t1130)
        #expect(exec2.executedSessionIds == [sD2.id])
        try storeD2.save(dbOffline2)

        // === SCENARIO D3: Offline shift for wD3 (07:30-11:30, IL06) colliding with an authoritative server session (08:00-10:00) -> MUST preserve conflict! ===
        var dbOffline3 = dbBase
        let sD3 = try AttendanceService.upsertStructuredSession(
            in: &dbOffline3, workerId: wD3.id, workDate: day,
            startMinute: 450, endMinute: 690, equipmentId: eq06.id, siteId: site.id,
            allowFutureStartToday: true, now: t0006
        )[0]
        _ = AttendanceService.reconcileDueScheduledCheckouts(in: &dbOffline3, now: t1130)
        try storeD3.save(dbOffline3)

        // On server at 12:00: wOther legitimately starts an active session using IL04, AND wD3 has an authoritative completed session 08:00-10:00!
        try await setServerVNTime("2026-12-31", 12, 0)
        var dbServerSide = dbBase
        let sOtherSameDay = try AttendanceService.startRealTimeSession(
            in: &dbServerSide, workerId: wOther.id, equipmentId: eq04.id, siteId: site.id,
            startTime: t1200, now: t1200
        )
        _ = try AttendanceService.upsertStructuredSession(
            in: &dbServerSide, workerId: wD3.id, workDate: day,
            startMinute: 480, endMinute: 600, equipmentId: nil, siteId: site.id,
            now: t1200
        )
        let srvBatch = SelfHostedSyncEngine.prepareSyncBatch(from: dbServerSide, deviceId: paired.deviceId)
        let srvRT = try await engine.executeNetworkRoundTrip(batch: srvBatch)
        let srvMerge = SelfHostedSyncEngine.mergeSyncResults(into: &dbServerSide, batch: srvBatch, pushResponse: srvRT.pushResponse, pullResponse: srvRT.pullResponse, now: t1200)
        #expect(srvMerge.conflictsDetected == 0)

        // Connect D1 for the VERY FIRST TIME at 12:30 (+ lost-response retry!)
        try await setServerVNTime("2026-12-31", 12, 30)
        var reloadedD1 = try storeD1.load()
        let batchD1 = SelfHostedSyncEngine.prepareSyncBatch(from: reloadedD1, deviceId: paired.deviceId)
        #expect(batchD1.operations.count == 2)
        // First push commits; simulate lost HTTP response (do NOT merge yet), then retry exact same batch!
        let d1LostRT = try await engine.executeNetworkRoundTrip(batch: batchD1)
        #expect(d1LostRT.pushResponse?.results.allSatisfy { $0.status == .applied } == true)
        let d1RetryRT = try await engine.executeNetworkRoundTrip(batch: batchD1)
        #expect(d1RetryRT.pushResponse?.results.allSatisfy { $0.status == .duplicate } == true)
        let d1Merge = SelfHostedSyncEngine.mergeSyncResults(into: &reloadedD1, batch: batchD1, pushResponse: d1RetryRT.pushResponse, pullResponse: d1RetryRT.pullResponse, now: t1230)
        #expect(d1Merge.conflictsDetected == 0)
        #expect(reloadedD1.pendingMutations.isEmpty)
        let finalD1 = try #require(reloadedD1.sessions.first(where: { $0.id == sD1.id }))
        #expect(finalD1.state == .completed && finalD1.startMinute == 450 && finalD1.endMinute == 690 && finalD1.scheduledEndMinute == nil)
        #expect(PayrollEngine.dailySiteSummary(workerId: wD1.id, date: day, siteId: site.id, allSessions: reloadedD1.sessions, rules: reloadedD1.payrollRules).dailyWageVND == 100_000)
        // Legitimate intervening IL04 custody held by wOther at 12:00 MUST remain active & untouched!
        #expect(reloadedD1.sessions.first(where: { $0.id == sOtherSameDay.id })?.state == .active)
        #expect(reloadedD1.equipmentAssignments.filter { $0.deletedAt == nil && $0.equipmentId == eq04.id && $0.returnedAt == nil }.map(\.sessionId) == [sOtherSameDay.id])

        // Connect D3 at 12:30 -> MUST return legitimate conflict (overlap with wD3's 08:00-10:00), NEVER bypassed!
        let reloadedD3 = try storeD3.load()
        let batchD3 = SelfHostedSyncEngine.prepareSyncBatch(from: reloadedD3, deviceId: paired.deviceId)
        let d3RT = try await engine.executeNetworkRoundTrip(batch: batchD3)
        let d3SessRes = try #require(d3RT.pushResponse?.results.first(where: { $0.entityId == sD3.id }))
        #expect(d3SessRes.status == .conflict)

        // Advance past midnight to 2027-01-01 07:30: sync dbNextDay with server rollover, then wOther legitimately starts using IL05 on the new day!
        try await setServerVNTime("2027-01-01", 7, 30)
        var dbNextDay = reloadedD1
        let pullBatch = SelfHostedSyncEngine.prepareSyncBatch(from: dbNextDay, deviceId: paired.deviceId)
        let pullRT = try await engine.executeNetworkRoundTrip(batch: pullBatch)
        _ = SelfHostedSyncEngine.mergeSyncResults(into: &dbNextDay, batch: pullBatch, pushResponse: pullRT.pushResponse, pullResponse: pullRT.pullResponse, now: tNext0730)
        let sOtherNextDay = try AttendanceService.startRealTimeSession(
            in: &dbNextDay, workerId: wOther.id, equipmentId: eq05.id, siteId: site.id,
            startTime: tNext0730, now: tNext0730
        )
        let nextBatch = SelfHostedSyncEngine.prepareSyncBatch(from: dbNextDay, deviceId: paired.deviceId)
        let nextRT = try await engine.executeNetworkRoundTrip(batch: nextBatch)
        let nextMerge = SelfHostedSyncEngine.mergeSyncResults(into: &dbNextDay, batch: nextBatch, pushResponse: nextRT.pushResponse, pullResponse: nextRT.pullResponse, now: tNext0730)
        #expect(nextMerge.conflictsDetected == 0)

        // Connect D2 for the VERY FIRST TIME AFTER MIDNIGHT (2027-01-01 08:00) + lost-response retry!
        try await setServerVNTime("2027-01-01", 8, 0)
        var reloadedD2 = try storeD2.load()
        let batchD2 = SelfHostedSyncEngine.prepareSyncBatch(from: reloadedD2, deviceId: paired.deviceId)
        #expect(batchD2.operations.count == 2)
        let d2LostRT = try await engine.executeNetworkRoundTrip(batch: batchD2)
        #expect(d2LostRT.pushResponse?.results.allSatisfy { $0.status == .applied } == true)
        let d2RetryRT = try await engine.executeNetworkRoundTrip(batch: batchD2)
        #expect(d2RetryRT.pushResponse?.results.allSatisfy { $0.status == .duplicate } == true)
        let d2Merge = SelfHostedSyncEngine.mergeSyncResults(into: &reloadedD2, batch: batchD2, pushResponse: d2RetryRT.pushResponse, pullResponse: d2RetryRT.pullResponse, now: tNext0800)
        #expect(d2Merge.conflictsDetected == 0)
        #expect(reloadedD2.pendingMutations.isEmpty)
        let finalD2 = try #require(reloadedD2.sessions.first(where: { $0.id == sD2.id }))
        #expect(finalD2.workDate == day && finalD2.state == .completed && finalD2.startMinute == 450 && finalD2.endMinute == 690 && finalD2.scheduledEndMinute == nil)
        #expect(PayrollEngine.dailySiteSummary(workerId: wD2.id, date: day, siteId: site.id, allSessions: reloadedD2.sessions, rules: reloadedD2.payrollRules).dailyWageVND == 100_000)
        // Intervening 2027-01-01 active IL05 assignment for wOther MUST remain active & untouched!
        #expect(reloadedD2.equipmentAssignments.filter { $0.deletedAt == nil && $0.equipmentId == eq05.id && $0.returnedAt == nil }.map(\.sessionId) == [sOtherNextDay.id])
        // Zero duplicate sessions or assignments!
        #expect(reloadedD2.sessions.filter { !$0.isDeleted && $0.workerId == wD1.id && $0.workDate == day }.count == 1)
        #expect(reloadedD2.sessions.filter { !$0.isDeleted && $0.workerId == wD2.id && $0.workDate == day }.count == 1)
        #expect(reloadedD2.equipmentAssignments.filter { $0.deletedAt == nil && $0.sessionId == sD1.id }.count == 1)
        #expect(reloadedD2.equipmentAssignments.filter { $0.deletedAt == nil && $0.sessionId == sD2.id }.count == 1)
        #expect(reloadedD2.equipmentAssignments.first(where: { $0.sessionId == sD1.id })?.returnedAt != nil)
        #expect(reloadedD2.equipmentAssignments.first(where: { $0.sessionId == sD2.id })?.returnedAt != nil)
        _ = nextDay
    }
}
