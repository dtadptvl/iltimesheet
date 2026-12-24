import Testing
import Foundation
@testable import ILTimesheetCore

// MARK: - In-Memory Authoritative Server Mock for Sync Invariants

private actor MockSelfHostedServer: HTTPTransport {
    struct StoredEntity {
        var entity: SyncMutationEntity
        var entityId: UUID
        var revision: Int
        var payload: WireEntityPayload
    }

    var validTokens: Set<String> = ["valid-device-token"]
    var store: [String: StoredEntity] = [:]
    var appliedOps: [UUID: SyncPushOperationResult] = [:]
    var changeLog: [SyncChangeEntry] = []
    var seq: Int64 = 0

    /// Fault injection flags for P0/P1 testing
    var artificialDelayNanoseconds: UInt64 = 0
    var dropNextPushResponseAfterCommit: Bool = false
    var failNextPushBeforeCommit: Bool = false

    func revokeToken(_ token: String) {
        validTokens.remove(token)
    }

    func setDelay(milliseconds: UInt64) {
        artificialDelayNanoseconds = milliseconds * 1_000_000
    }

    func setDropNextPushResponseAfterCommit(_ enabled: Bool) {
        dropNextPushResponseAfterCommit = enabled
    }

    func setFailNextPushBeforeCommit(_ enabled: Bool) {
        failNextPushBeforeCommit = enabled
    }

    func injectRemoteUpdate(entity: SyncMutationEntity, entityId: UUID, payload: WireEntityPayload) {
        let key = "\(entity.rawValue)|\(entityId.uuidString)"
        let nextRev = (store[key]?.revision ?? 0) + 1
        var updatedPayload = payload
        if var w = updatedPayload.worker { w.revision = nextRev; updatedPayload.worker = w }
        if var s = updatedPayload.session { s.revision = nextRev; updatedPayload.session = s }
        store[key] = StoredEntity(entity: entity, entityId: entityId, revision: nextRev, payload: updatedPayload)
        seq += 1
        changeLog.append(SyncChangeEntry(seq: seq, entity: entity, entityId: entityId, revision: nextRev, payload: updatedPayload))
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        if artificialDelayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: artificialDelayNanoseconds)
        }

        let path = request.url?.path ?? ""
        if path == "/health/ready" {
            let body = try JSONSerialization.data(withJSONObject: ["ok": true, "db": "ok"])
            return HTTPResponse(statusCode: 200, body: body)
        }

        guard let auth = request.value(forHTTPHeaderField: "Authorization"),
              auth.hasPrefix("Bearer "),
              validTokens.contains(String(auth.dropFirst(7))) else {
            let body = Data("{\"error\":\"unauthorized\",\"message\":\"Token bị thu hồi hoặc không hợp lệ\"}".utf8)
            return HTTPResponse(statusCode: 401, body: body)
        }

        let decoder = SelfHostedJSONCodec.makeDecoder()
        let encoder = SelfHostedJSONCodec.makeEncoder()

        if path == "/api/v1/sync/push" && request.httpMethod == "POST" {
            if failNextPushBeforeCommit {
                failNextPushBeforeCommit = false
                throw URLError(.networkConnectionLost)
            }

            let pushReq = try decoder.decode(SyncPushRequest.self, from: request.httpBody ?? Data())
            var results: [SyncPushOperationResult] = []

            for op in pushReq.operations {
                if let prev = appliedOps[op.operationId] {
                    results.append(SyncPushOperationResult(
                        operationId: prev.operationId,
                        entity: prev.entity,
                        entityId: prev.entityId,
                        status: .duplicate,
                        serverRevision: prev.serverRevision,
                        seq: prev.seq,
                        reason: nil,
                        serverPayload: nil
                    ))
                    continue
                }

                let key = "\(op.entity.rawValue)|\(op.entityId.uuidString)"
                if let existing = store[key], existing.revision != op.baseRevision {
                    results.append(SyncPushOperationResult(
                        operationId: op.operationId,
                        entity: op.entity,
                        entityId: op.entityId,
                        status: .conflict,
                        serverRevision: existing.revision,
                        seq: nil,
                        reason: "revision_mismatch",
                        serverPayload: existing.payload
                    ))
                    continue
                }

                let newRev = (store[key]?.revision ?? 0) + 1
                var savedPayload = op.payload
                if var w = savedPayload.worker { w.revision = newRev; savedPayload.worker = w }
                if var e = savedPayload.equipment { e.revision = newRev; savedPayload.equipment = e }
                if var a = savedPayload.equipmentAssignment { a.revision = newRev; savedPayload.equipmentAssignment = a }
                if var ws = savedPayload.workSite { ws.revision = newRev; savedPayload.workSite = ws }
                if var s = savedPayload.session { s.revision = newRev; savedPayload.session = s }
                if var p = savedPayload.payment { p.revision = newRev; savedPayload.payment = p }
                if var r = savedPayload.payrollRule { r.revision = newRev; savedPayload.payrollRule = r }

                store[key] = StoredEntity(entity: op.entity, entityId: op.entityId, revision: newRev, payload: savedPayload)
                seq += 1
                changeLog.append(SyncChangeEntry(seq: seq, entity: op.entity, entityId: op.entityId, revision: newRev, payload: savedPayload))

                let res = SyncPushOperationResult(
                    operationId: op.operationId,
                    entity: op.entity,
                    entityId: op.entityId,
                    status: .applied,
                    serverRevision: newRev,
                    seq: seq,
                    reason: nil,
                    serverPayload: nil
                )
                appliedOps[op.operationId] = res
                results.append(res)
            }

            // Simulate lost HTTP response AFTER atomic server commit!
            if dropNextPushResponseAfterCommit {
                dropNextPushResponseAfterCommit = false
                throw URLError(.timedOut)
            }

            let responseObj = SyncPushResponse(results: results, latestSeq: seq, serverTime: Date())
            return HTTPResponse(statusCode: 200, body: try encoder.encode(responseObj))
        }

        if path == "/api/v1/sync/pull" && request.httpMethod == "GET" {
            let comps = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let since = Int64(comps?.queryItems?.first(where: { $0.name == "since" })?.value ?? "0") ?? 0

            if since == 0 {
                let snap = SyncFullSnapshotPayload(
                    workers: store.values.compactMap(\.payload.worker),
                    equipment: store.values.compactMap(\.payload.equipment),
                    equipmentAssignments: store.values.compactMap(\.payload.equipmentAssignment),
                    sites: store.values.compactMap(\.payload.workSite),
                    sessions: store.values.compactMap(\.payload.session),
                    payments: store.values.compactMap(\.payload.payment),
                    payrollRules: store.values.compactMap(\.payload.payrollRule)
                )
                let resp = SyncPullResponse(fullSnapshot: true, snapshot: snap, changes: [], latestSeq: seq, serverTime: Date())
                return HTTPResponse(statusCode: 200, body: try encoder.encode(resp))
            } else {
                let delta = changeLog.filter { $0.seq > since }
                let resp = SyncPullResponse(fullSnapshot: false, snapshot: nil, changes: delta, latestSeq: seq, serverTime: Date())
                return HTTPResponse(statusCode: 200, body: try encoder.encode(resp))
            }
        }

        return HTTPResponse(statusCode: 404, body: Data("{\"error\":\"not_found\"}".utf8))
    }
}

private struct StaticTokenProvider: BearerTokenProvider {
    let token: String
    func currentBearerToken() async throws -> String { token }
}

@Suite("Self-Hosted Synchronization, Concurrency, Idempotency & Conflict Closure")
struct SyncAndConflictTests {
    @Test("P0-2 closure: Concurrent local edits made during delayed in-flight sync are NEVER lost")
    func concurrentLocalEditsDuringDelayedSyncArePreserved() async throws {
        let server = MockSelfHostedServer()
        await server.setDelay(milliseconds: 120)
        let api = SelfHostedAPIClient(baseURL: URL(string: "https://il.esma.eu.org")!, transport: server, tokenProvider: StaticTokenProvider(token: "valid-device-token"))
        let engine = SelfHostedSyncEngine(api: api)

        var liveDB = DatabaseSnapshot()
        let w1 = try AttendanceService.createWorker(in: &liveDB, fullName: "Nguyễn Văn A", birthYear: 1980).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &liveDB, code: "IL-001")
        let s1 = try AttendanceService.startRealTimeSession(in: &liveDB, workerId: w1.id, equipmentId: eq1.id, now: makeVNDate(2026, 12, 21, 7, 0))

        // Phase 1: Capture batch to send while sync starts
        let batch = SelfHostedSyncEngine.prepareSyncBatch(from: liveDB, deviceId: "iphone-1")
        let networkTask = Task {
            try await engine.executeNetworkRoundTrip(batch: batch)
        }

        // CONCURRENT MUTATIONS while Phase 2 HTTP request is delayed in flight:
        // (a) A brand-new worker + equipment + session is created
        let w2 = try AttendanceService.createWorker(in: &liveDB, fullName: "Trần Văn Mới", birthYear: 1990).worker
        let eq2 = try AttendanceService.findOrCreateEquipment(in: &liveDB, code: "IL-002")
        _ = try AttendanceService.startRealTimeSession(in: &liveDB, workerId: w2.id, equipmentId: eq2.id, now: makeVNDate(2026, 12, 21, 7, 15))
        // (b) The EXACT SAME session `s1` that is currently being pushed is ALSO ended locally!
        _ = try AttendanceService.endRealTimeSession(in: &liveDB, sessionId: s1.id, now: makeVNDate(2026, 12, 21, 9, 30))

        // Phase 2 finishes -> Phase 3 merges into liveDB
        let (pushResp, pullResp) = try await networkTask.value
        let outcome1 = SelfHostedSyncEngine.mergeSyncResults(into: &liveDB, batch: batch, pushResponse: pushResp, pullResponse: pullResp)

        // Verify ZERO local edits were lost!
        #expect(liveDB.workers.contains(where: { $0.id == w2.id }))
        #expect(liveDB.sessions.first(where: { $0.id == s1.id })?.state == .completed)
        #expect(liveDB.sessions.first(where: { $0.id == s1.id })?.endMinute == 9 * 60 + 30)
        #expect(outcome1.hasRemainingPendingMutations)

        // Follow-up sync flushes both the new worker/session AND the completed edit to s1 cleanly!
        await server.setDelay(milliseconds: 0)
        let outcome2 = try await engine.synchronize(db: &liveDB, deviceId: "iphone-1")
        #expect(!outcome2.hasRemainingPendingMutations)
        #expect(liveDB.pendingMutations.isEmpty)
        #expect(liveDB.conflicts.isEmpty)

        // Verify server holds the exact final completed state for s1 and w2
        let serverEntries = await server.store
        let serverS1 = serverEntries["session|\(s1.id.uuidString)"]?.payload.session
        #expect(serverS1?.state == .completed)
        #expect(serverS1?.endMinute == 9 * 60 + 30)
        #expect(serverEntries["worker|\(w2.id.uuidString)"] != nil)
    }

    @Test("Lost HTTP response after server commit & retry produces ZERO duplicate records")
    func lostResponseAfterCommitRetryIsIdempotent() async throws {
        let server = MockSelfHostedServer()
        let api = SelfHostedAPIClient(baseURL: URL(string: "https://il.esma.eu.org")!, transport: server, tokenProvider: StaticTokenProvider(token: "valid-device-token"))
        let engine = SelfHostedSyncEngine(api: api)

        var db = DatabaseSnapshot()
        let w = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn Hùng", birthYear: 1985).worker
        let monday = WorkDate(year: 2026, month: 12, day: 21)
        _ = try AttendanceService.saveDaySessionsFromText(in: &db, workerId: w.id, workDate: monday, text: "8h-12h")
        _ = try AttendanceService.recordPayment(in: &db, workerId: w.id, weekStart: monday, amountVND: 100_000, now: makeVNDate(2026, 12, 21, 18, 0))

        // Server commits push, then network drops BEFORE response reaches iPhone!
        await server.setDropNextPushResponseAfterCommit(true)
        do {
            _ = try await engine.synchronize(db: &db, deviceId: "iphone-1")
            Issue.record("Expected network error on dropped response")
        } catch let err as SyncError {
            if case .networkFailure = err { /* expected */ } else { Issue.record("Unexpected error: \(err)") }
        }
        // Pending mutations are still safely queued locally with their original operationIds
        #expect(!db.pendingMutations.isEmpty)

        // Retry sync -> server recognizes all operationIds as `duplicate` without double-applying!
        let retryOutcome = try await engine.synchronize(db: &db, deviceId: "iphone-1")
        #expect(retryOutcome.pushedDuplicates == 3)
        #expect(retryOutcome.pushedApplied == 0)
        #expect(db.pendingMutations.isEmpty)
        #expect(db.payments.count == 1)

        let serverStore = await server.store
        let serverPayments = serverStore.values.compactMap(\.payload.payment)
        #expect(serverPayments.count == 1)
        #expect(serverPayments[0].amountVND == 100_000)
    }

    @Test("P1-1 closure: Conflicting records are NOT overwritten before resolution and resolve cleanly")
    func conflictHandlingNeverOverwritesBeforeResolution() async throws {
        let server = MockSelfHostedServer()
        let api = SelfHostedAPIClient(baseURL: URL(string: "https://il.esma.eu.org")!, transport: server, tokenProvider: StaticTokenProvider(token: "valid-device-token"))
        let engine = SelfHostedSyncEngine(api: api)

        var db = DatabaseSnapshot()
        let w = try AttendanceService.createWorker(in: &db, fullName: "Phạm Thị Lan", birthYear: 1990).worker
        _ = try await engine.synchronize(db: &db, deviceId: "iphone-1")
        #expect(db.pendingMutations.isEmpty)

        // Simulate concurrent remote update on server (rev 1 -> rev 2)
        var remoteWorker = db.workers[0]
        remoteWorker.fullName = "Phạm Thị Lan (Máy chủ)"
        await server.injectRemoteUpdate(entity: .worker, entityId: w.id, payload: WireEntityPayload(worker: remoteWorker))

        // Local offline edit on iPhone (still based on rev 1!)
        _ = try AttendanceService.updateWorker(in: &db, workerId: w.id, fullName: "Phạm Thị Lan (iPhone)", birthYear: 1990, notes: "Sửa offline", isActive: true)

        // Sync detects conflict -> server does NOT overwrite, local edit is preserved, conflict is surfaced!
        let outcome = try await engine.synchronize(db: &db, deviceId: "iphone-1")
        #expect(outcome.conflictsDetected == 1)
        #expect(db.conflicts.count == 1)
        #expect(db.workers[0].fullName == "Phạm Thị Lan (iPhone)")

        // Server still holds rev 2 untouched!
        let serverBeforeResolve = await server.store["worker|\(w.id.uuidString)"]?.payload.worker
        #expect(serverBeforeResolve?.fullName == "Phạm Thị Lan (Máy chủ)")

        // Running another sync while conflict is unresolved MUST skip the conflicted entity (never force-push!)
        let batchWhileConflicted = SelfHostedSyncEngine.prepareSyncBatch(from: db, deviceId: "iphone-1")
        #expect(batchWhileConflicted.operations.isEmpty)
        #expect(batchWhileConflicted.skippedConflictCount == 1)

        // Owner chooses `.keepLocal` -> advances baseRevision to 2 and commits cleanly on next sync!
        try SelfHostedSyncEngine.resolveConflict(in: &db, conflictId: db.conflicts[0].id, choice: .keepLocal)
        #expect(db.conflicts.isEmpty)

        let afterResolve = try await engine.synchronize(db: &db, deviceId: "iphone-1")
        #expect(afterResolve.pushedApplied == 1)
        #expect(db.pendingMutations.isEmpty)
        let serverAfterResolve = await server.store["worker|\(w.id.uuidString)"]?.payload.worker
        #expect(serverAfterResolve?.fullName == "Phạm Thị Lan (iPhone)")
        #expect(serverAfterResolve?.revision == 3)
    }

    @Test("Reinstallation recovery restores full authoritative server dataset and revoked token returns 401")
    func reinstallRecoveryAndUnauthorizedRejection() async throws {
        let server = MockSelfHostedServer()
        let api = SelfHostedAPIClient(baseURL: URL(string: "https://il.esma.eu.org")!, transport: server, tokenProvider: StaticTokenProvider(token: "valid-device-token"))
        let engine = SelfHostedSyncEngine(api: api)

        var device1DB = DatabaseSnapshot()
        let w = try AttendanceService.createWorker(in: &device1DB, fullName: "Vũ Văn Toàn", birthYear: 1984).worker
        let eq = try AttendanceService.findOrCreateEquipment(in: &device1DB, code: "IL-055")
        let s = try AttendanceService.startRealTimeSession(in: &device1DB, workerId: w.id, equipmentId: eq.id, now: makeVNDate(2026, 12, 21, 7, 0))
        _ = try AttendanceService.endRealTimeSession(in: &device1DB, sessionId: s.id, now: makeVNDate(2026, 12, 21, 11, 0))
        _ = try await engine.synchronize(db: &device1DB, deviceId: "iphone-old")

        // Fresh reinstall: completely empty local database (lastSyncSeq == 0)
        var freshDB = DatabaseSnapshot()
        let recovery = try await engine.synchronize(db: &freshDB, deviceId: "iphone-reinstalled")
        #expect(recovery.pulledChanges >= 4)
        #expect(freshDB.workers.map(\.fullName) == ["Vũ Văn Toàn"])
        #expect(freshDB.equipment.map(\.code) == ["IL-055"])
        #expect(freshDB.sessions.count == 1)
        #expect(freshDB.sessions[0].durationMinutes == 240)
        #expect(freshDB.equipmentAssignments.count == 1)
        #expect(freshDB.equipmentAssignments[0].returnedAt != nil)

        // Revoked token MUST be rejected with SyncError.unauthorized
        await server.revokeToken("valid-device-token")
        do {
            _ = try await engine.synchronize(db: &freshDB, deviceId: "iphone-reinstalled")
            Issue.record("Expected SyncError.unauthorized after token revocation")
        } catch let err as SyncError {
            if case .unauthorized = err { /* expected */ } else { Issue.record("Expected unauthorized, got \(err)") }
        }
    }

    @Test("Network interruption before server commit preserves both server data and local outbox")
    func networkInterruptionBeforeCommitPreservesIntegrity() async throws {
        let server = MockSelfHostedServer()
        let api = SelfHostedAPIClient(baseURL: URL(string: "https://il.esma.eu.org")!, transport: server, tokenProvider: StaticTokenProvider(token: "valid-device-token"))
        let engine = SelfHostedSyncEngine(api: api)

        var db = DatabaseSnapshot()
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn Một", birthYear: 1981).worker
        _ = try await engine.synchronize(db: &db, deviceId: "iphone-1")

        // Next mutation fails mid-network before reaching server
        _ = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn Hai", birthYear: 1982)
        await server.setFailNextPushBeforeCommit(true)
        do {
            _ = try await engine.synchronize(db: &db, deviceId: "iphone-1")
            Issue.record("Expected networkFailure")
        } catch let err as SyncError {
            if case .networkFailure = err { /* expected */ } else { Issue.record("Unexpected: \(err)") }
        }

        // Committed w1 on server is completely intact; local w2 remains safely queued and syncs on retry!
        #expect(await server.store["worker|\(w1.id.uuidString)"] != nil)
        #expect(db.pendingMutations.count == 1)

        let recovered = try await engine.synchronize(db: &db, deviceId: "iphone-1")
        #expect(recovered.pushedApplied == 1)
        #expect(db.pendingMutations.isEmpty)
    }

    private func makeVNDate(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int, _ sec: Int = 0) -> Date {
        var c = DateComponents()
        c.year = y; c.month = m; c.day = d; c.hour = h; c.minute = min; c.second = sec
        return Calendar.vietnam.date(from: c)!
    }
}
