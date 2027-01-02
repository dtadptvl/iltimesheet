import Testing
import Foundation
@testable import ILTimesheetCore

// MARK: - In-Memory Authoritative Server Mock Supporting Cross-Record Conflicts & Outages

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

    // Fault injection & observability
    var artificialDelayNanoseconds: UInt64 = 0
    var dropNextPushResponseAfterCommit: Bool = false
    var failNextPushBeforeCommit: Bool = false
    var serviceOutageActive: Bool = false
    var upgradeRequiredMessage: String? = nil
    var pushRequestCount: Int = 0
    var pullRequestCount: Int = 0
    var requestLog: [String] = []
    var pushedWorkerSiteIds: [UUID: UUID?] = [:]
    var pushedEquipmentSiteIds: [UUID: UUID?] = [:]
    var lastObservedCapabilitiesHeader: String? = nil
    var onPushStart: (@Sendable (Int) async -> Void)? = nil

    func revokeToken(_ token: String) { validTokens.remove(token) }
    func setDelay(milliseconds: UInt64) { artificialDelayNanoseconds = milliseconds * 1_000_000 }
    func setDropNextPushResponseAfterCommit(_ enabled: Bool) { dropNextPushResponseAfterCommit = enabled }
    func setFailNextPushBeforeCommit(_ enabled: Bool) { failNextPushBeforeCommit = enabled }
    func setServiceOutage(_ enabled: Bool) { serviceOutageActive = enabled }
    func setUpgradeRequired(_ message: String?) { upgradeRequiredMessage = message }
    func setOnPushStart(_ hook: (@Sendable (Int) async -> Void)?) { onPushStart = hook }
    func getRequestCounts() -> (pushes: Int, pulls: Int) { (pushRequestCount, pullRequestCount) }
    func getRequestLog() -> [String] { requestLog }
    func getPushedWorkerSiteIds() -> [UUID: UUID?] { pushedWorkerSiteIds }
    func getPushedEquipmentSiteIds() -> [UUID: UUID?] { pushedEquipmentSiteIds }
    func getLastCapabilitiesHeader() -> String? { lastObservedCapabilitiesHeader }

    func injectRemoteUpdate(entity: SyncMutationEntity, entityId: UUID, payload: WireEntityPayload) {
        let key = "\(entity.rawValue)|\(entityId.uuidString)"
        let nextRev = (store[key]?.revision ?? 0) + 1
        var updatedPayload = payload
        if var w = updatedPayload.worker { w.revision = nextRev; updatedPayload.worker = w }
        if var a = updatedPayload.equipmentAssignment { a.revision = nextRev; updatedPayload.equipmentAssignment = a }
        if var s = updatedPayload.session { s.revision = nextRev; updatedPayload.session = s }
        if var p = updatedPayload.payment { p.revision = nextRev; updatedPayload.payment = p }
        if var sc = updatedPayload.shiftSchedule { sc.revision = nextRev; updatedPayload.shiftSchedule = sc }
        store[key] = StoredEntity(entity: entity, entityId: entityId, revision: nextRev, payload: updatedPayload)
        seq += 1
        changeLog.append(SyncChangeEntry(seq: seq, entity: entity, entityId: entityId, revision: nextRev, payload: updatedPayload))
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let path = request.url?.path ?? ""

        if path == "/api/v1/sync/push" && request.httpMethod == "POST" {
            pushRequestCount += 1
            requestLog.append("POST /api/v1/sync/push")
            lastObservedCapabilitiesHeader = request.value(forHTTPHeaderField: "X-IL-Capabilities")
            if let hook = onPushStart {
                await hook(pushRequestCount)
            }
        } else if path == "/api/v1/sync/pull" && request.httpMethod == "GET" {
            pullRequestCount += 1
            requestLog.append("GET \(path)?\(request.url?.query ?? "")")
            lastObservedCapabilitiesHeader = request.value(forHTTPHeaderField: "X-IL-Capabilities")
        }

        if artificialDelayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: artificialDelayNanoseconds)
        }

        if serviceOutageActive {
            return HTTPResponse(statusCode: 503, body: Data("{\"error\":\"unavailable\",\"message\":\"MiniPC temporarily unavailable\"}".utf8))
        }

        if let upgradeMsg = upgradeRequiredMessage, path.hasPrefix("/api/v1/sync/") {
            let body = try JSONSerialization.data(withJSONObject: ["error": "upgrade_required", "message": upgradeMsg])
            return HTTPResponse(statusCode: 426, body: body)
        }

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
            for op in pushReq.operations {
                if op.entity == .worker, let w = op.payload.worker {
                    pushedWorkerSiteIds[w.id] = w.siteId
                }
                if op.entity == .equipment, let e = op.payload.equipment {
                    pushedEquipmentSiteIds[e.id] = e.siteId
                }
            }
            var results: [SyncPushOperationResult] = []

            for op in pushReq.operations {
                if let prev = appliedOps[op.operationId] {
                    results.append(SyncPushOperationResult(
                        operationId: prev.operationId,
                        entity: prev.entity,
                        entityId: prev.entityId,
                        status: .duplicate,
                        serverRevision: prev.serverRevision,
                        seq: prev.seq
                    ))
                    continue
                }

                let key = "\(op.entity.rawValue)|\(op.entityId.uuidString)"
                let existing = store[key]
                let currentRev = existing?.revision ?? 0

                // Same-record optimistic concurrency check
                if let existing, existing.revision != op.baseRevision {
                    results.append(SyncPushOperationResult(
                        operationId: op.operationId,
                        entity: op.entity,
                        entityId: op.entityId,
                        status: .conflict,
                        conflictKind: .sameRecordRevision,
                        conflictingEntityId: op.entityId,
                        serverRevision: existing.revision,
                        conflictingServerRevision: existing.revision,
                        reason: "revision_mismatch",
                        serverPayload: existing.payload
                    ))
                    continue
                }

                // Cross-record business rule checks mirroring backend/server/src/sync.mjs
                if op.entity == .equipment, let eq = op.payload.equipment {
                    let canonical = Equipment.normalize(eq.code)
                    if let dupEq = store.values.first(where: {
                        $0.entity == .equipment &&
                        $0.entityId != op.entityId &&
                        Equipment.normalize($0.payload.equipment?.code ?? "") == canonical
                    }) {
                        results.append(SyncPushOperationResult(
                            operationId: op.operationId,
                            entity: op.entity,
                            entityId: op.entityId,
                            status: .conflict,
                            conflictKind: .businessRuleCrossRecord,
                            conflictingEntityId: dupEq.entityId,
                            serverRevision: currentRev,
                            conflictingServerRevision: dupEq.revision,
                            reason: "Mã máy \(canonical) đã tồn tại trên máy chủ",
                            serverPayload: dupEq.payload
                        ))
                        continue
                    }
                }

                if op.entity == .session, let s = op.payload.session, !s.isDeleted {
                    if let eqId = s.equipmentId, store["equipment|\(eqId.uuidString)"] == nil {
                        results.append(SyncPushOperationResult(
                            operationId: op.operationId,
                            entity: op.entity,
                            entityId: op.entityId,
                            status: .conflict,
                            conflictKind: .rejectedLocalCreation,
                            conflictingEntityId: nil,
                            serverRevision: 0,
                            reason: "Ràng buộc dữ liệu máy chủ (SQLITE_CONSTRAINT_FOREIGNKEY)",
                            serverPayload: nil
                        ))
                        continue
                    }
                }

                if op.entity == .session, let s = op.payload.session, s.state == .active, !s.isDeleted {
                    // Reject FK violation if worker doesn't exist on server (rejected_local_creation)
                    if store["worker|\(s.workerId.uuidString)"] == nil {
                        results.append(SyncPushOperationResult(
                            operationId: op.operationId,
                            entity: op.entity,
                            entityId: op.entityId,
                            status: .conflict,
                            conflictKind: .rejectedLocalCreation,
                            conflictingEntityId: nil,
                            serverRevision: 0,
                            reason: "Ràng buộc dữ liệu máy chủ (SQLITE_CONSTRAINT_FOREIGNKEY)",
                            serverPayload: nil
                        ))
                        continue
                    }

                    if let eqId = s.equipmentId,
                       let eqHolder = store.values.first(where: {
                           $0.entity == .session &&
                           $0.entityId != op.entityId &&
                           $0.payload.session?.state == .active &&
                           $0.payload.session?.deletedAt == nil &&
                           $0.payload.session?.equipmentId == eqId
                       }) {
                        results.append(SyncPushOperationResult(
                            operationId: op.operationId,
                            entity: op.entity,
                            entityId: op.entityId,
                            status: .conflict,
                            conflictKind: .businessRuleCrossRecord,
                            conflictingEntityId: eqHolder.entityId,
                            serverRevision: currentRev,
                            conflictingServerRevision: eqHolder.revision,
                            reason: "Mã máy đang được nhân công khác sử dụng",
                            serverPayload: eqHolder.payload
                        ))
                        continue
                    }

                    if let activeWorker = store.values.first(where: {
                        $0.entity == .session &&
                        $0.entityId != op.entityId &&
                        $0.payload.session?.state == .active &&
                        $0.payload.session?.deletedAt == nil &&
                        $0.payload.session?.workerId == s.workerId
                    }) {
                        results.append(SyncPushOperationResult(
                            operationId: op.operationId,
                            entity: op.entity,
                            entityId: op.entityId,
                            status: .conflict,
                            conflictKind: .businessRuleCrossRecord,
                            conflictingEntityId: activeWorker.entityId,
                            serverRevision: currentRev,
                            conflictingServerRevision: activeWorker.revision,
                            reason: "Nhân công đang có phiên khác chưa kết thúc trên máy chủ",
                            serverPayload: activeWorker.payload
                        ))
                        continue
                    }
                }

                if op.entity == .equipmentAssignment, let a = op.payload.equipmentAssignment {
                    guard let sid = a.sessionId,
                          let parentSession = store["session|\(sid.uuidString)"]?.payload.session else {
                        results.append(SyncPushOperationResult(
                            operationId: op.operationId,
                            entity: op.entity,
                            entityId: op.entityId,
                            status: .conflict,
                            conflictKind: existing == nil ? .rejectedLocalCreation : .sameRecordRevision,
                            conflictingEntityId: existing == nil ? nil : op.entityId,
                            serverRevision: currentRev,
                            conflictingServerRevision: existing?.revision,
                            reason: "Phiên chấm công liên kết chưa được máy chủ chấp nhận nên không thể lưu bản ghi giao/trả máy",
                            serverPayload: existing?.payload
                        ))
                        continue
                    }

                    if parentSession.workerId != a.workerId ||
                        (a.deletedAt == nil && (parentSession.isDeleted || parentSession.equipmentId != a.equipmentId)) ||
                        (a.deletedAt == nil && a.returnedAt == nil && parentSession.state != .active) {
                        results.append(SyncPushOperationResult(
                            operationId: op.operationId,
                            entity: op.entity,
                            entityId: op.entityId,
                            status: .conflict,
                            conflictKind: existing == nil ? .rejectedLocalCreation : .sameRecordRevision,
                            conflictingEntityId: existing == nil ? nil : op.entityId,
                            serverRevision: currentRev,
                            conflictingServerRevision: existing?.revision,
                            reason: "Bản ghi giao/trả máy không khớp phiên chấm công liên kết",
                            serverPayload: existing?.payload
                        ))
                        continue
                    }

                    if a.deletedAt == nil && a.returnedAt == nil,
                       let activeAssign = store.values.first(where: {
                           $0.entity == .equipmentAssignment &&
                           $0.entityId != op.entityId &&
                           $0.payload.equipmentAssignment?.equipmentId == a.equipmentId &&
                           $0.payload.equipmentAssignment?.returnedAt == nil &&
                           $0.payload.equipmentAssignment?.deletedAt == nil
                       }) {
                        results.append(SyncPushOperationResult(
                            operationId: op.operationId,
                            entity: op.entity,
                            entityId: op.entityId,
                            status: .conflict,
                            conflictKind: .businessRuleCrossRecord,
                            conflictingEntityId: activeAssign.entityId,
                            serverRevision: currentRev,
                            conflictingServerRevision: activeAssign.revision,
                            reason: "Mã máy đang có bản ghi giao máy hoạt động khác trên máy chủ",
                            serverPayload: activeAssign.payload
                        ))
                        continue
                    }
                }

                if op.entity == .payment, let p = op.payload.payment,
                   let dupPay = store.values.first(where: {
                       $0.entity == .payment &&
                       $0.entityId != op.entityId &&
                       $0.payload.payment?.idempotencyKey == p.idempotencyKey
                   }) {
                    results.append(SyncPushOperationResult(
                        operationId: op.operationId,
                        entity: op.entity,
                        entityId: op.entityId,
                        status: .conflict,
                        conflictKind: .businessRuleCrossRecord,
                        conflictingEntityId: dupPay.entityId,
                        serverRevision: currentRev,
                        conflictingServerRevision: dupPay.revision,
                        reason: "Khoản thanh toán trùng khóa chống lặp",
                        serverPayload: dupPay.payload
                    ))
                    continue
                }

                if op.entity == .shiftSchedule, let sc = op.payload.shiftSchedule,
                   let dupSched = store.values.first(where: {
                       $0.entity == .shiftSchedule &&
                       $0.entityId != op.entityId &&
                       $0.payload.shiftSchedule?.workDate == sc.workDate
                   }) {
                    results.append(SyncPushOperationResult(
                        operationId: op.operationId,
                        entity: op.entity,
                        entityId: op.entityId,
                        status: .conflict,
                        conflictKind: .businessRuleCrossRecord,
                        conflictingEntityId: dupSched.entityId,
                        serverRevision: currentRev,
                        conflictingServerRevision: dupSched.revision,
                        reason: "Ngày \(sc.workDate.isoString) đã có cấu hình Ca tối khác trên máy chủ",
                        serverPayload: dupSched.payload
                    ))
                    continue
                }

                let newRev = currentRev + 1
                var savedPayload = op.payload
                if var w = savedPayload.worker { w.revision = newRev; savedPayload.worker = w }
                if var e = savedPayload.equipment { e.revision = newRev; savedPayload.equipment = e }
                if var a = savedPayload.equipmentAssignment { a.revision = newRev; savedPayload.equipmentAssignment = a }
                if var ws = savedPayload.workSite { ws.revision = newRev; savedPayload.workSite = ws }
                if var s = savedPayload.session { s.revision = newRev; savedPayload.session = s }
                if var p = savedPayload.payment { p.revision = newRev; savedPayload.payment = p }
                if var r = savedPayload.payrollRule { r.revision = newRev; savedPayload.payrollRule = r }
                if var sc = savedPayload.shiftSchedule { sc.revision = newRev; savedPayload.shiftSchedule = sc }

                store[key] = StoredEntity(entity: op.entity, entityId: op.entityId, revision: newRev, payload: savedPayload)
                seq += 1
                changeLog.append(SyncChangeEntry(seq: seq, entity: op.entity, entityId: op.entityId, revision: newRev, payload: savedPayload))

                let res = SyncPushOperationResult(
                    operationId: op.operationId,
                    entity: op.entity,
                    entityId: op.entityId,
                    status: .applied,
                    serverRevision: newRev,
                    seq: seq
                )
                appliedOps[op.operationId] = res
                results.append(res)
            }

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
                    payrollRules: store.values.compactMap(\.payload.payrollRule),
                    shiftSchedules: store.values.compactMap(\.payload.shiftSchedule)
                )
                let resp = SyncPullResponse(fullSnapshot: true, snapshot: snap, changes: [], latestSeq: seq, serverTime: Date())
                return HTTPResponse(statusCode: 200, body: try encoder.encode(resp))
            } else {
                let delta = changeLog.filter { $0.seq > since }
                let wantsSiteBackfill = comps?.queryItems?.first(where: { $0.name == "backfillSiteOwnership" })?.value == "1"
                let siteBackfill: SyncSiteOwnershipBackfillPayload? = wantsSiteBackfill
                    ? SyncSiteOwnershipBackfillPayload(
                        sites: store.values.compactMap(\.payload.workSite),
                        workers: store.values.compactMap(\.payload.worker),
                        equipment: store.values.compactMap(\.payload.equipment)
                    )
                    : nil
                let resp = SyncPullResponse(
                    fullSnapshot: false,
                    snapshot: nil,
                    changes: delta,
                    siteOwnershipBackfill: siteBackfill,
                    latestSeq: seq,
                    serverTime: Date()
                )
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

@MainActor
private enum CoordinatorHarness {
    static func make(server: MockSelfHostedServer, policy: SyncBackoffPolicy) -> (HarnessBox, SyncCoordinator) {
        let box = HarnessBox(server: server)
        let api = SelfHostedAPIClient(
            baseURL: URL(string: "https://il.esma.eu.org")!,
            transport: server,
            tokenProvider: StaticTokenProvider(token: "valid-device-token")
        )
        let engine = SelfHostedSyncEngine(api: api)
        let coord = SyncCoordinator(
            policy: policy,
            readSnapshot: { box.db },
            applyMerge: { batch, pushResp, pullResp, now in
                SelfHostedSyncEngine.mergeSyncResults(into: &box.db, batch: batch, pushResponse: pushResp, pullResponse: pullResp, now: now)
            },
            recordFailure: { msg in box.db.syncMetadata.lastError = msg },
            onUnauthorized: { _ in
                box.unauthorizedCalled = true
                box.isPaired = false
            },
            onStateChange: { st in box.observedStates.append(st) },
            makeEngine: { (engine, "iphone-test") },
            isEligibleToSync: { (box.isOnline, box.isPaired, box.isAppActive) }
        )
        return (box, coord)
    }
}

@MainActor
private final class HarnessBox {
    var db = DatabaseSnapshot()
    var isOnline = true
    var isPaired = true
    var isAppActive = true
    var unauthorizedCalled = false
    var observedStates: [SyncLifecycleState] = []
    let server: MockSelfHostedServer
    init(server: MockSelfHostedServer) { self.server = server }
}

@Suite("Self-Hosted Synchronization, Retry Scheduling & Cross-Record Conflict Closure")
struct SyncAndConflictTests {
    @Test("P0-2 closure: Concurrent local edits made during delayed in-flight sync are NEVER lost")
    func concurrentLocalEditsDuringDelayedSyncArePreserved() async throws {
        let server = MockSelfHostedServer()
        await server.setDelay(milliseconds: 100)
        let api = SelfHostedAPIClient(baseURL: URL(string: "https://il.esma.eu.org")!, transport: server, tokenProvider: StaticTokenProvider(token: "valid-device-token"))
        let engine = SelfHostedSyncEngine(api: api)

        var liveDB = DatabaseSnapshot()
        let w1 = try AttendanceService.createWorker(in: &liveDB, fullName: "Nguyễn Văn A", birthYear: 1980).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &liveDB, code: "IL-001")
        let s1 = try AttendanceService.startRealTimeSession(in: &liveDB, workerId: w1.id, equipmentId: eq1.id, now: makeVNDate(2026, 12, 21, 7, 0))

        let batch = SelfHostedSyncEngine.prepareSyncBatch(from: liveDB, deviceId: "iphone-1")
        let networkTask = Task {
            try await engine.executeNetworkRoundTrip(batch: batch)
        }

        let w2 = try AttendanceService.createWorker(in: &liveDB, fullName: "Trần Văn Mới", birthYear: 1990).worker
        let eq2 = try AttendanceService.findOrCreateEquipment(in: &liveDB, code: "IL-002")
        _ = try AttendanceService.startRealTimeSession(in: &liveDB, workerId: w2.id, equipmentId: eq2.id, now: makeVNDate(2026, 12, 21, 7, 15))
        _ = try AttendanceService.endRealTimeSession(in: &liveDB, sessionId: s1.id, now: makeVNDate(2026, 12, 21, 9, 30))

        let (pushResp, pullResp) = try await networkTask.value
        let outcome1 = SelfHostedSyncEngine.mergeSyncResults(into: &liveDB, batch: batch, pushResponse: pushResp, pullResponse: pullResp)

        #expect(liveDB.workers.contains(where: { $0.id == w2.id }))
        #expect(liveDB.sessions.first(where: { $0.id == s1.id })?.state == .completed)
        #expect(liveDB.sessions.first(where: { $0.id == s1.id })?.endMinute == 9 * 60 + 30)
        #expect(outcome1.hasRemainingPendingMutations)

        await server.setDelay(milliseconds: 0)
        let outcome2 = try await engine.synchronize(db: &liveDB, deviceId: "iphone-1")
        #expect(!outcome2.hasRemainingPendingMutations)
        #expect(liveDB.pendingMutations.isEmpty)
        #expect(liveDB.conflicts.isEmpty)

        let serverEntries = await server.store
        let serverS1 = serverEntries["session|\(s1.id.uuidString)"]?.payload.session
        #expect(serverS1?.state == .completed)
        #expect(serverS1?.endMinute == 9 * 60 + 30)
        #expect(serverEntries["worker|\(w2.id.uuidString)"] != nil)
    }

    @Test("P1-B closure (1): Local edits injected during 4 successive delayed sync passes NEVER stall (exceeds old 3-pass limit)")
    @MainActor
    func pendingSyncNeverStallsAcrossMoreThanThreeSuccessivePasses() async throws {
        let server = MockSelfHostedServer()
        await server.setDelay(milliseconds: 40)
        let policy = SyncBackoffPolicy(debounceNanoseconds: 10_000_000, continuationDelayNanoseconds: 10_000_000, retryDelaysSeconds: [0.04, 0.08])
        let (box, coord) = CoordinatorHarness.make(server: server, policy: policy)
        defer { coord.cancelAll() }

        _ = try AttendanceService.createWorker(in: &box.db, fullName: "Nhân Công Pass 0", birthYear: 1980)

        // Inject a brand-new local worker during EACH of the first 4 in-flight sync pushes!
        await server.setOnPushStart { pushNum in
            if pushNum <= 4 {
                await MainActor.run {
                    _ = try? AttendanceService.createWorker(in: &box.db, fullName: "Nhân Công Pass \(pushNum)", birthYear: 1980 + pushNum)
                }
            }
        }

        coord.scheduleSync(immediate: true)

        // Wait up to 3s for automatic convergence without ANY further user interaction
        for _ in 0..<60 {
            if box.db.pendingMutations.isEmpty && coord.state == .idle { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        #expect(box.db.pendingMutations.isEmpty)
        #expect(coord.state == .idle)
        #expect(box.db.workers.count == 5)
        let serverStore = await server.store
        #expect(serverStore.values.compactMap(\.payload.worker).count == 5)
        let counts = await server.getRequestCounts()
        #expect(counts.pushes >= 5) // Proves convergence beyond the old 3-pass cap!
    }

    @Test("P1-B closure (2 & 3): Backend outage recovers automatically via bounded backoff WITHOUT network path change or busy loop")
    @MainActor
    func backendOutageRecoversAutomaticallyWithBoundedBackoff() async throws {
        let server = MockSelfHostedServer()
        await server.setServiceOutage(true) // Backend down while Wi-Fi/5G stays connected (isOnline == true!)
        let policy = SyncBackoffPolicy(debounceNanoseconds: 10_000_000, continuationDelayNanoseconds: 10_000_000, retryDelaysSeconds: [0.06, 0.12, 0.24])
        let (box, coord) = CoordinatorHarness.make(server: server, policy: policy)
        defer { coord.cancelAll() }

        _ = try AttendanceService.createWorker(in: &box.db, fullName: "Nguyễn Ngoại Tuyến", birthYear: 1985)
        coord.scheduleSync(immediate: true)

        // Wait 140ms during outage -> should have made only 2 attempts (not a busy loop!) and be in failedRetryScheduled
        try await Task.sleep(nanoseconds: 140_000_000)
        let midCounts = await server.getRequestCounts()
        #expect(midCounts.pushes >= 1 && midCounts.pushes <= 3)
        if case .failedRetryScheduled = coord.state {
            // expected
        } else {
            Issue.record("Expected failedRetryScheduled during outage, got \(coord.state)")
        }

        // Restore MiniPC backend WITHOUT changing box.isOnline or tapping manual sync!
        await server.setServiceOutage(false)
        for _ in 0..<40 {
            if box.db.pendingMutations.isEmpty && coord.state == .idle { break }
            try await Task.sleep(nanoseconds: 40_000_000)
        }

        #expect(box.db.pendingMutations.isEmpty)
        #expect(coord.state == .idle)
        #expect(coord.consecutiveTransientFailures == 0)
        let serverStore = await server.store
        #expect(serverStore.values.compactMap(\.payload.worker).count == 1)
    }

    @Test("P1-B closure (4): Revoked credentials and unresolved conflicts do NOT cause endless retries")
    @MainActor
    func revokedCredentialsAndUnresolvedConflictsStopRetrying() async throws {
        // Part A: Revoked credentials -> stops immediately after 1 unauthorized attempt
        let server1 = MockSelfHostedServer()
        await server1.revokeToken("valid-device-token")
        let policy = SyncBackoffPolicy(debounceNanoseconds: 10_000_000, continuationDelayNanoseconds: 10_000_000, retryDelaysSeconds: [0.03, 0.03])
        let (box1, coord1) = CoordinatorHarness.make(server: server1, policy: policy)
        defer { coord1.cancelAll() }

        _ = try AttendanceService.createWorker(in: &box1.db, fullName: "Test Auth", birthYear: 1988)
        coord1.scheduleSync(immediate: true)
        try await Task.sleep(nanoseconds: 180_000_000)

        #expect(box1.unauthorizedCalled)
        if case .unauthorized = coord1.state { /* expected */ } else { Issue.record("Expected unauthorized, got \(coord1.state)") }
        #expect((await server1.getRequestCounts()).pushes == 1) // Zero retries after 401!

        // Part B: Unresolved conflict -> transitions to .conflicted and stops retrying!
        let server2 = MockSelfHostedServer()
        let (box2, coord2) = CoordinatorHarness.make(server: server2, policy: policy)
        defer { coord2.cancelAll() }

        let w = try AttendanceService.createWorker(in: &box2.db, fullName: "Bản Gốc", birthYear: 1988).worker
        _ = try await coord2.syncNow()

        var remoteW = box2.db.workers[0]
        remoteW.fullName = "Bản Máy Chủ"
        await server2.injectRemoteUpdate(entity: .worker, entityId: w.id, payload: WireEntityPayload(worker: remoteW))

        _ = try AttendanceService.updateWorker(in: &box2.db, workerId: w.id, fullName: "Bản iPhone", birthYear: 1988, notes: "", isActive: true)
        coord2.scheduleSync(immediate: true)
        try await Task.sleep(nanoseconds: 200_000_000)

        let pushesAfterConflict = (await server2.getRequestCounts()).pushes
        #expect(box2.db.conflicts.count == 1)
        #expect(coord2.state == .conflicted(count: 1))
        try await Task.sleep(nanoseconds: 150_000_000)
        // Must remain constant — zero endless retries while conflict awaits owner decision!
        #expect((await server2.getRequestCounts()).pushes == pushesAfterConflict)
    }

    @Test("P1-C closure: Cross-record conflicts (equipment, worker, duplicate payment, rejected creation) resolve cleanly without leaving invalid local records")
    func crossRecordConflictsResolveCleanlyAndConverge() async throws {
        let server = MockSelfHostedServer()
        let api = SelfHostedAPIClient(baseURL: URL(string: "https://il.esma.eu.org")!, transport: server, tokenProvider: StaticTokenProvider(token: "valid-device-token"))
        let engine = SelfHostedSyncEngine(api: api)
        let monday = WorkDate(year: 2026, month: 12, day: 21)

        // Base synced workers & equipment
        var db = DatabaseSnapshot()
        let wA = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn A", birthYear: 1982).worker
        let wB = try AttendanceService.createWorker(in: &db, fullName: "Trần Văn B", birthYear: 1988).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL-001")
        _ = try await engine.synchronize(db: &db, deviceId: "iphone-1")

        // 1. Two DIFFERENT active sessions competing for IL-001
        let serverSessionA = AttendanceSession(
            workerId: wA.id, workDate: monday, startMinute: 360, endMinute: nil,
            state: .active, equipmentId: eq1.id, source: .iosApp
        )
        let serverAssignA = EquipmentAssignment(
            equipmentId: eq1.id, workerId: wA.id, workDate: monday, sessionId: serverSessionA.id,
            assignedAt: makeVNDate(2026, 12, 21, 6, 0), returnedAt: nil
        )
        await server.injectRemoteUpdate(entity: .session, entityId: serverSessionA.id, payload: WireEntityPayload(session: serverSessionA))
        await server.injectRemoteUpdate(entity: .equipmentAssignment, entityId: serverAssignA.id, payload: WireEntityPayload(equipmentAssignment: serverAssignA))

        // Offline local device starts a DIFFERENT session sB for Worker B with IL-001 (creates BOTH session + assignment)
        let localSessionB = try AttendanceService.startRealTimeSession(
            in: &db, workerId: wB.id, equipmentId: eq1.id, now: makeVNDate(2026, 12, 21, 6, 30)
        )
        let localAssignB = db.equipmentAssignments.first { $0.sessionId == localSessionB.id }!

        let eqOutcome = try await engine.synchronize(db: &db, deviceId: "iphone-1")
        #expect(eqOutcome.conflictsDetected == 1)
        // Server MUST NOT commit orphaned localAssignB!
        #expect(await server.store["equipmentAssignment|\(localAssignB.id.uuidString)"] == nil)
        let eqConflict = db.conflicts.first { $0.entityId == localSessionB.id }!
        #expect(eqConflict.conflictKind == .businessRuleCrossRecord)
        #expect(eqConflict.conflictingServerEntityId == serverSessionA.id)
        #expect(eqConflict.serverRevision == 0) // MUST NOT borrow serverSessionA's revision!
        #expect(eqConflict.allowedChoices == [.discardLocalAndAcceptServer])
        // Dependent child assignment is cleanly deferred behind the session conflict (no duplicate conflict card!)
        #expect(db.conflicts.count == 1)
        #expect(SelfHostedSyncEngine.syncablePendingCount(in: db) == 0)

        // Invalid resolution choice (.keepLocal) MUST throw!
        #expect(throws: SyncError.self) {
            try SelfHostedSyncEngine.resolveConflict(in: &db, conflictId: eqConflict.id, choice: .keepLocal)
        }

        // Resolving via .discardLocalAndAcceptServer cleans up localSessionB AND orphaned localAssignB, applies serverSessionA, and logs audit!
        try SelfHostedSyncEngine.resolveConflict(in: &db, conflictId: eqConflict.id, choice: .discardLocalAndAcceptServer)
        #expect(db.conflicts.isEmpty)
        #expect(!db.sessions.contains(where: { $0.id == localSessionB.id }))
        #expect(!db.equipmentAssignments.contains(where: { $0.id == localAssignB.id }))
        #expect(db.sessions.contains(where: { $0.id == serverSessionA.id }))
        #expect(db.pendingMutations.isEmpty)
        let availAfterEq = AttendanceService.equipmentAvailability(in: db, now: monday.toStartOfDayDate().addingTimeInterval(10 * 3600))
        #expect(availAfterEq.occupied.count == 1 && availAfterEq.occupied[0].holder.id == wA.id)
        #expect(db.auditLog.contains(where: { $0.action == "conflict_discard_local_accept_server" && $0.beforeJSON != nil }))

        // 2. Two DIFFERENT active sessions competing for the SAME worker (wA)
        // Simulate offline client starting another session for wA while serverSessionA is already active on server
        let eq2 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL-002")
        _ = try await engine.synchronize(db: &db, deviceId: "iphone-1")
        let rogueWorkerSession = AttendanceSession(
            workerId: wA.id, workDate: monday, startMinute: 420, endMinute: nil,
            state: .active, equipmentId: eq2.id
        )
        db.sessions.append(rogueWorkerSession)
        AttendanceService.recordMutation(in: &db, entity: .session, entityId: rogueWorkerSession.id, baseRevision: 0, now: Date(), workDate: monday, workerId: wA.id)

        _ = try await engine.synchronize(db: &db, deviceId: "iphone-1")
        let workerConflict = db.conflicts.first { $0.entityId == rogueWorkerSession.id }!
        #expect(workerConflict.conflictKind == .businessRuleCrossRecord)
        #expect(workerConflict.conflictingServerEntityId == serverSessionA.id)
        try SelfHostedSyncEngine.resolveConflict(in: &db, conflictId: workerConflict.id, choice: .discardLocalAndAcceptServer)
        #expect(!db.sessions.contains(where: { $0.id == rogueWorkerSession.id }))
        #expect(AttendanceService.isEquipmentAvailable(eq2.id, in: db))

        // 3. Duplicate payment conflict involving two DIFFERENT payment IDs sharing the same idempotencyKey
        let serverPay1 = PaymentRecord(
            workerId: wA.id, weekStart: monday, amountVND: 100_000,
            paidAt: makeVNDate(2026, 12, 21, 18, 0), note: "Server pay", idempotencyKey: "shared-pay-key"
        )
        await server.injectRemoteUpdate(entity: .payment, entityId: serverPay1.id, payload: WireEntityPayload(payment: serverPay1))

        let localPay2 = PaymentRecord(
            workerId: wA.id, weekStart: monday, amountVND: 100_000,
            paidAt: makeVNDate(2026, 12, 21, 18, 1), note: "Local duplicate", idempotencyKey: "shared-pay-key"
        )
        db.payments.append(localPay2)
        AttendanceService.recordMutation(in: &db, entity: .payment, entityId: localPay2.id, baseRevision: 0, now: Date(), workDate: monday, workerId: wA.id)

        _ = try await engine.synchronize(db: &db, deviceId: "iphone-1")
        let payConflict = db.conflicts.first { $0.entityId == localPay2.id }!
        #expect(payConflict.conflictKind == .businessRuleCrossRecord)
        #expect(payConflict.conflictingServerEntityId == serverPay1.id)
        try SelfHostedSyncEngine.resolveConflict(in: &db, conflictId: payConflict.id, choice: .discardLocalAndAcceptServer)
        #expect(!db.payments.contains(where: { $0.id == localPay2.id }))
        #expect(db.payments.filter { !$0.isVoided && $0.workerId == wA.id }.count == 1)
        let payroll = PayrollEngine.weeklyPayroll(worker: wA, weekStart: monday, sessions: db.sessions, payments: db.payments)
        #expect(payroll.totalPaidVND == 100_000) // NOT double-counted!

        // 4. Rejected local creation without an authoritative server counterpart (FK violation)
        let ghostWorkerId = UUID()
        let orphanSession = AttendanceSession(
            workerId: ghostWorkerId, workDate: monday, startMinute: 480, endMinute: nil,
            state: .active, equipmentId: eq2.id
        )
        db.sessions.append(orphanSession)
        AttendanceService.recordMutation(in: &db, entity: .session, entityId: orphanSession.id, baseRevision: 0, now: Date(), workDate: monday, workerId: ghostWorkerId)

        _ = try await engine.synchronize(db: &db, deviceId: "iphone-1")
        let creationConflict = db.conflicts.first { $0.entityId == orphanSession.id }!
        #expect(creationConflict.conflictKind == .rejectedLocalCreation)
        #expect(creationConflict.allowedChoices == [.discardLocal, .retryLocal])
        try SelfHostedSyncEngine.resolveConflict(in: &db, conflictId: creationConflict.id, choice: .discardLocal)
        #expect(!db.sessions.contains(where: { $0.id == orphanSession.id }))
        #expect(db.pendingMutations.isEmpty)
        #expect(db.conflicts.isEmpty)

        // 5. Verify final convergence via sync + fresh reinstall recovery (since=0) — explicitly asserting equipmentAssignments!
        _ = try await engine.synchronize(db: &db, deviceId: "iphone-1")
        #expect(db.equipmentAssignments.map(\.id) == [serverAssignA.id])
        var freshDB = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &freshDB, deviceId: "iphone-reinstalled")
        #expect(freshDB.sessions.map(\.id) == [serverSessionA.id])
        #expect(freshDB.equipmentAssignments.map(\.id) == [serverAssignA.id])
        #expect(!freshDB.equipmentAssignments.contains(where: { $0.id == localAssignB.id }))
        #expect(freshDB.payments.map(\.id) == [serverPay1.id])
    }

    @Test("Live SQLite E2E (when IL_LIVE_TEST_SERVER_URL is set): Tests A, B & C across real Swift SyncEngine and real Fastify+SQLite backend")
    func liveSQLiteAssignmentIntegrityEndToEnd() async throws {
        guard let urlStr = ProcessInfo.processInfo.environment["IL_LIVE_TEST_SERVER_URL"],
              let token = ProcessInfo.processInfo.environment["IL_LIVE_TEST_TOKEN"],
              let baseURL = URL(string: urlStr) else {
            return
        }

        let api = SelfHostedAPIClient(
            baseURL: baseURL,
            transport: URLSessionTransport(),
            tokenProvider: StaticTokenProvider(token: token)
        )
        let engine = SelfHostedSyncEngine(api: api)

        // Device 1: create workers, equipment, and Worker A's active session + assignment on IL-001
        var device1 = DatabaseSnapshot()
        let wA = try AttendanceService.createWorker(in: &device1, fullName: "Nguyễn Văn A", birthYear: 1982).worker
        let wB = try AttendanceService.createWorker(in: &device1, fullName: "Trần Văn B", birthYear: 1988).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &device1, code: "IL-001")
        let sA1 = try AttendanceService.startRealTimeSession(in: &device1, workerId: wA.id, equipmentId: eq1.id, now: makeVNDate(2026, 12, 21, 6, 0))
        let aA1 = device1.equipmentAssignments.first { $0.sessionId == sA1.id }!
        _ = try await engine.synchronize(db: &device1, deviceId: "live-dev-1")

        // Device 2 (stale before sA1): offline starts Worker B on IL-001 (creates sB1 + aB1) and pushes BOTH in one batch
        var device2 = DatabaseSnapshot()
        device2.workers = device1.workers
        device2.equipment = device1.equipment
        let sB1 = try AttendanceService.startRealTimeSession(in: &device2, workerId: wB.id, equipmentId: eq1.id, now: makeVNDate(2026, 12, 21, 6, 30))
        let aB1 = device2.equipmentAssignments.first { $0.sessionId == sB1.id }!

        let batch = SelfHostedSyncEngine.prepareSyncBatch(from: device2, deviceId: "live-dev-2")
        #expect(batch.operations.contains(where: { $0.entity == .session && $0.entityId == sB1.id }))
        #expect(batch.operations.contains(where: { $0.entity == .equipmentAssignment && $0.entityId == aB1.id }))

        let conflictOutcome = try await engine.synchronize(db: &device2, deviceId: "live-dev-2")
        #expect(conflictOutcome.conflictsDetected == 1)
        #expect(device2.conflicts.count == 1)
        let conflict = device2.conflicts[0]
        #expect(conflict.entity == .session && conflict.entityId == sB1.id)
        #expect(conflict.conflictKind == .businessRuleCrossRecord)
        #expect(conflict.conflictingServerEntityId == sA1.id)
        #expect(conflict.serverRevision == 0)

        // Resolve conflict on client & sync again
        try SelfHostedSyncEngine.resolveConflict(in: &device2, conflictId: conflict.id, choice: .discardLocalAndAcceptServer)
        _ = try await engine.synchronize(db: &device2, deviceId: "live-dev-2")
        #expect(device2.sessions.map(\.id) == [sA1.id])
        #expect(device2.equipmentAssignments.map(\.id) == [aA1.id])

        // Test B: Fresh-install recovery from REAL SQLite server (since=0)
        var freshInstall = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &freshInstall, deviceId: "live-fresh")
        #expect(freshInstall.sessions.map(\.id) == [sA1.id])
        #expect(!freshInstall.sessions.contains(where: { $0.id == sB1.id }))
        #expect(freshInstall.equipmentAssignments.map(\.id) == [aA1.id])
        #expect(!freshInstall.equipmentAssignments.contains(where: { $0.id == aB1.id }))

        // Build 6 P1-2: Correct Worker A's active equipment (IL-001 -> IL-020) AND immediately assign freed IL-001 to Worker B!
        let eq20 = try AttendanceService.findOrCreateEquipment(in: &device1, code: "il-020")
        #expect(eq20.code == "IL-020")
        _ = try AttendanceService.upsertStructuredSession(
            in: &device1,
            sessionId: sA1.id,
            workerId: wA.id,
            workDate: sA1.workDate,
            startMinute: 360,
            endMinute: nil,
            equipmentId: eq20.id,
            now: makeVNDate(2026, 12, 21, 6, 45)
        )
        let sB2 = try AttendanceService.startRealTimeSession(
            in: &device1,
            workerId: wB.id,
            equipmentId: eq1.id,
            startTime: makeVNDate(2026, 12, 21, 6, 46),
            now: makeVNDate(2026, 12, 21, 6, 50)
        )
        let aB2 = device1.equipmentAssignments.first { $0.sessionId == sB2.id }!

        let editOutcome = try await engine.synchronize(db: &device1, deviceId: "live-dev-1")
        #expect(editOutcome.conflictsDetected == 0)
        #expect(device1.conflicts.isEmpty)
        #expect(device1.pendingMutations.isEmpty)

        // Fresh-install recovery after active equipment correction & immediate reuse of old code
        var freshAfterEdit = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &freshAfterEdit, deviceId: "live-fresh-after-edit")
        #expect(freshAfterEdit.sessions.filter { !$0.isDeleted }.count == 2)
        let recoveredSA1 = freshAfterEdit.sessions.first { $0.id == sA1.id }!
        let recoveredSB2 = freshAfterEdit.sessions.first { $0.id == sB2.id }!
        #expect(recoveredSA1.state == .active && recoveredSA1.equipmentId == eq20.id)
        #expect(recoveredSB2.state == .active && recoveredSB2.equipmentId == eq1.id)

        let activeRecoveredAssignments = freshAfterEdit.equipmentAssignments.filter { $0.deletedAt == nil }
        #expect(activeRecoveredAssignments.count == 2)
        #expect(activeRecoveredAssignments.first { $0.id == aA1.id }?.equipmentId == eq20.id)
        #expect(activeRecoveredAssignments.first { $0.id == aA1.id }?.returnedAt == nil)
        #expect(activeRecoveredAssignments.first { $0.id == aB2.id }?.equipmentId == eq1.id)
        #expect(activeRecoveredAssignments.first { $0.id == aB2.id }?.returnedAt == nil)

        // Build 7 Test G: Reordered + time-corrected quick text edits survive real SQLite sync, local persistence restart & fresh-install recovery without swapping metadata!
        let histDay = WorkDate(year: 2026, month: 12, day: 20)
        let site1 = try AttendanceService.findOrCreateSite(in: &device1, name: "Xưởng A")
        let site2 = try AttendanceService.findOrCreateSite(in: &device1, name: "Xưởng B")
        let hMorning = try AttendanceService.upsertStructuredSession(
            in: &device1, workerId: wA.id, workDate: histDay,
            startMinute: 450, endMinute: 690,
            equipmentId: eq1.id, siteId: site1.id, notes: "Sáng", now: makeVNDate(2026, 12, 20, 18, 0)
        )[0]
        let hAfternoon = try AttendanceService.upsertStructuredSession(
            in: &device1, workerId: wA.id, workDate: histDay,
            startMinute: 780, endMinute: 930,
            equipmentId: eq20.id, siteId: site2.id, notes: "Chiều", now: makeVNDate(2026, 12, 20, 18, 0)
        )[0]
        _ = try await engine.synchronize(db: &device1, deviceId: "live-dev-1")

        // Reverse order AND correct morning end time (11h30 -> 11h45)
        _ = try AttendanceService.saveDaySessionsFromText(
            in: &device1, workerId: wA.id, workDate: histDay,
            text: "13h-15h30\n7h30-11h45",
            equipmentId: nil, siteId: nil, allowIncomplete: true, now: makeVNDate(2026, 12, 20, 18, 5)
        )
        let b7Sync = try await engine.synchronize(db: &device1, deviceId: "live-dev-1")
        #expect(b7Sync.conflictsDetected == 0)
        #expect(device1.pendingMutations.isEmpty)

        // Simulate app restart via LocalDatabaseStore round-trip
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-b7-restart-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let localStore = LocalDatabaseStore(directoryURL: tmpDir)
        try localStore.save(device1)
        let restarted = try localStore.load()
        let restartedMorning = restarted.sessions.first { $0.id == hMorning.id }!
        let restartedAfternoon = restarted.sessions.first { $0.id == hAfternoon.id }!
        #expect(restartedMorning.endMinute == 705 && restartedMorning.equipmentId == eq1.id && restartedMorning.siteId == site1.id && restartedMorning.notes == "Sáng")
        #expect(restartedAfternoon.endMinute == 930 && restartedAfternoon.equipmentId == eq20.id && restartedAfternoon.siteId == site2.id && restartedAfternoon.notes == "Chiều")

        // Fresh-install recovery from REAL SQLite server (since=0)
        var freshB7 = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &freshB7, deviceId: "live-fresh-b7")
        let recMorning = freshB7.sessions.first { $0.id == hMorning.id }!
        let recAfternoon = freshB7.sessions.first { $0.id == hAfternoon.id }!
        #expect(recMorning.startMinute == 450 && recMorning.endMinute == 705 && recMorning.equipmentId == eq1.id && recMorning.siteId == site1.id && recMorning.notes == "Sáng")
        #expect(recAfternoon.startMinute == 780 && recAfternoon.endMinute == 930 && recAfternoon.equipmentId == eq20.id && recAfternoon.siteId == site2.id && recAfternoon.notes == "Chiều")
        #expect(freshB7.equipmentAssignments.first { $0.sessionId == hMorning.id && $0.deletedAt == nil }?.equipmentId == eq1.id)
        #expect(freshB7.equipmentAssignments.first { $0.sessionId == hAfternoon.id && $0.deletedAt == nil }?.equipmentId == eq20.id)

        // V2 Shift Compatibility: Explicit `shift = .evening` round-trips verbatim through unmodified SQLite server!
        let shiftDay = WorkDate(year: 2026, month: 12, day: 19)
        let eveningSession = try AttendanceService.upsertStructuredSession(
            in: &device1, workerId: wA.id, workDate: shiftDay,
            startMinute: 17 * 60 + 45, endMinute: 22 * 60 + 15,
            shift: .evening, updateShift: true,
            equipmentId: eq20.id, siteId: site2.id, notes: "Ca tối", now: makeVNDate(2026, 12, 19, 22, 20)
        )[0]
        let v2Sync = try await engine.synchronize(db: &device1, deviceId: "live-dev-1")
        #expect(v2Sync.conflictsDetected == 0)
        #expect(device1.pendingMutations.isEmpty)

        // Build 9 P1-1 & P1-3 Live SQLite E2E: Evening shift schedules (including overnight 20:30->00:30 +1)
        // AND overnight evening sessions survive real SQLite sync, offline edit, and fresh-install recovery!
        let dec24 = WorkDate(year: 2026, month: 12, day: 24)
        let dec25 = WorkDate(year: 2026, month: 12, day: 25)
        let dec26 = WorkDate(year: 2026, month: 12, day: 26)
        let sched24 = try AttendanceService.setEveningShiftSchedule(in: &device1, workDate: dec24, startMinute: 18 * 60 + 30)
        let sched25 = try AttendanceService.setEveningShiftSchedule(in: &device1, workDate: dec25, startMinute: 20 * 60 + 30)
        #expect(sched24.eveningEndMinute == 22 * 60 + 30)
        #expect(sched25.eveningEndMinute == 24 * 60 + 30)

        // End sA1 first so wA is free to work overnight evening shift on Dec 25 -> Dec 26
        _ = try AttendanceService.endRealTimeSession(in: &device1, sessionId: sA1.id, endTime: makeVNDate(2026, 12, 21, 10, 0), now: makeVNDate(2026, 12, 21, 10, 0))
        let overnightStart = try AttendanceService.startRealTimeSession(
            in: &device1, workerId: wA.id, equipmentId: eq20.id, shift: .evening,
            startTime: makeVNDate(2026, 12, 25, 20, 30), now: makeVNDate(2026, 12, 25, 20, 30)
        )
        let overnightSegments = try AttendanceService.endRealTimeSession(
            in: &device1, sessionId: overnightStart.id,
            endTime: makeVNDate(2026, 12, 26, 0, 30), now: makeVNDate(2026, 12, 26, 0, 30)
        )
        #expect(overnightSegments.count == 2)

        let b9Sync1 = try await engine.synchronize(db: &device1, deviceId: "live-dev-1")
        #expect(b9Sync1.conflictsDetected == 0)
        #expect(device1.pendingMutations.isEmpty)

        // Offline schedule edit on Dec 24 (18:30 -> 19:00..23:00) then sync
        _ = try AttendanceService.setEveningShiftSchedule(in: &device1, workDate: dec24, startMinute: 19 * 60)
        let b9Sync2 = try await engine.synchronize(db: &device1, deviceId: "live-dev-1")
        #expect(b9Sync2.conflictsDetected == 0 && b9Sync2.pushedApplied == 1)

        // Completely fresh client (no local DB!) recovers BOTH custom schedules + overnight evening segments from REAL SQLite!
        var freshB9 = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &freshB9, deviceId: "live-fresh-b9")
        let recSched24 = freshB9.shiftSchedules.first { $0.workDate == dec24 }
        let recSched25 = freshB9.shiftSchedules.first { $0.workDate == dec25 }
        #expect(recSched24?.eveningStartMinute == 19 * 60 && recSched24?.eveningEndMinute == 23 * 60)
        #expect(recSched25?.eveningStartMinute == 20 * 60 + 30 && recSched25?.eveningEndMinute == 24 * 60 + 30)
        #expect(freshB9.sessions.first { $0.id == eveningSession.id }?.shift == .evening)

        let recOv25 = ShiftEngine.shiftOverview(shift: .evening, date: dec25, sessions: freshB9.sessions, schedules: freshB9.shiftSchedules)
        #expect(recOv25.participatingWorkerCount == 1 && recOv25.totalCompletedMinutes == 240)
        let recSum25 = ShiftEngine.workerShiftSummary(workerId: wA.id, shift: .evening, date: dec25, sessions: freshB9.sessions, schedules: freshB9.shiftSchedules)
        #expect(recSum25.netAdjustmentMinutes == 0 && recSum25.internalBreakMinutes == 0)
        #expect(ShiftEngine.shiftOverview(shift: .evening, date: dec26, sessions: freshB9.sessions, schedules: freshB9.shiftSchedules).participatingWorkerCount == 0)
        #expect(PayrollEngine.dailySummary(workerId: wA.id, date: dec25, sessions: freshB9.sessions).totalCompletedMinutes == 210)
        #expect(PayrollEngine.dailySummary(workerId: wA.id, date: dec26, sessions: freshB9.sessions).totalCompletedMinutes == 30)

        // Build 10 Sec 15C Live SQLite E2E: Simulate a Build 8 client that synced past shift_schedules
        // (so lastSyncSeq == latestSeq, didBackfillShiftSchedules == false, local shiftSchedules == [])
        // and upgrades to Build 10 -> incremental pull with backfillShiftSchedules=1 recovers ALL server schedules
        // WITHOUT resetting lastSyncSeq or discarding local pending mutations!
        var upgradedBuild8 = freshB9
        upgradedBuild8.shiftSchedules = []
        upgradedBuild8.syncMetadata.didBackfillShiftSchedules = false
        let localOnlyWorker = try AttendanceService.createWorker(in: &upgradedBuild8, fullName: "Phạm Văn Mới", birthYear: 1995).worker
        let seqBeforeBackfill = upgradedBuild8.syncMetadata.lastSyncSeq
        #expect(seqBeforeBackfill > 0)

        let backfillOutcome = try await engine.synchronize(db: &upgradedBuild8, deviceId: "live-upgraded-b8")
        #expect(backfillOutcome.conflictsDetected == 0)
        #expect(upgradedBuild8.syncMetadata.didBackfillShiftSchedules == true)
        #expect(upgradedBuild8.shiftSchedules.count == 2)
        #expect(upgradedBuild8.shiftSchedules.first { $0.workDate == dec24 }?.eveningStartMinute == 19 * 60)
        #expect(upgradedBuild8.shiftSchedules.first { $0.workDate == dec25 }?.eveningEndMinute == 24 * 60 + 30)
        #expect(upgradedBuild8.workers.contains(where: { $0.id == localOnlyWorker.id }))

        // Build 10 Sec 7 & 8 Live SQLite E2E: Explicit active camera transfer (no fabricated checkout)
        // + soft-deleted worker & equipment sync cleanly and survive reinstall recovery!
        let dec27 = WorkDate(year: 2026, month: 12, day: 27)
        let activeA = try AttendanceService.startRealTimeSession(
            in: &upgradedBuild8, workerId: wA.id, equipmentId: eq20.id, shift: .morning,
            startTime: makeVNDate(2026, 12, 27, 7, 30), now: makeVNDate(2026, 12, 27, 7, 35)
        )
        _ = try await engine.synchronize(db: &upgradedBuild8, deviceId: "live-upgraded-b8")
        // Transfer IL-020 from active wA to localOnlyWorker without ending wA's session!
        let activeNew = try AttendanceService.transferActiveEquipment(
            in: &upgradedBuild8, equipmentId: eq20.id, toWorkerId: localOnlyWorker.id, shift: .morning,
            startTime: makeVNDate(2026, 12, 27, 8, 0), now: makeVNDate(2026, 12, 27, 8, 5)
        )
        let transferSync = try await engine.synchronize(db: &upgradedBuild8, deviceId: "live-upgraded-b8")
        #expect(transferSync.conflictsDetected == 0 && upgradedBuild8.pendingMutations.isEmpty)

        var freshB10 = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &freshB10, deviceId: "live-fresh-b10")
        let recActiveA = freshB10.sessions.first { $0.id == activeA.id }!
        let recActiveNew = freshB10.sessions.first { $0.id == activeNew.id }!
        #expect(recActiveA.state == .active && recActiveA.equipmentId == nil && recActiveA.endMinute == nil)
        #expect(recActiveNew.state == .active && recActiveNew.equipmentId == eq20.id)
        #expect(dec27.year == 2026)

        // Build 11 P1-2 Live SQLite E2E: Approved equipment-overlap check-in persists verbatim through real SQLite
        // payload_json, survives fresh-install recovery (since=0), and allows normal checkout (allowEquipmentTimeOverlap: false)
        // on the recovered client without re-blocking or leaving orphaned assignments!
        let dec28 = WorkDate(year: 2026, month: 12, day: 28)
        let eq99 = try AttendanceService.findOrCreateEquipment(in: &freshB10, code: "IL99")
        let hist28 = try AttendanceService.upsertStructuredSession(
            in: &freshB10, workerId: wA.id, workDate: dec28,
            startMinute: 7 * 60 + 30, endMinute: 8 * 60 + 5,
            shift: .morning, updateShift: true,
            equipmentId: eq99.id, now: makeVNDate(2026, 12, 28, 8, 10)
        )[0]
        // Close wB's active session on dec21 (sB2) so wB can check in cleanly on dec28
        _ = try AttendanceService.endRealTimeSession(in: &freshB10, sessionId: sB2.id, endTime: makeVNDate(2026, 12, 21, 11, 0), now: makeVNDate(2026, 12, 21, 11, 5))
        let approvedB28 = try AttendanceService.startRealTimeSession(
            in: &freshB10, workerId: wB.id, equipmentId: eq99.id, shift: .morning,
            startTime: makeVNDate(2026, 12, 28, 8, 0),
            allowEquipmentTimeOverlap: true,
            now: makeVNDate(2026, 12, 28, 8, 12)
        )
        #expect(approvedB28.approvedConflictSessionIds(for: eq99.id) == [hist28.id])
        let b11Push = try await engine.synchronize(db: &freshB10, deviceId: "live-b11-dev1")
        #expect(b11Push.conflictsDetected == 0 && freshB10.pendingMutations.isEmpty)

        // Fresh client recovers from REAL SQLite -> approvedEquipmentOverlaps MUST be intact!
        var freshB11 = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &freshB11, deviceId: "live-fresh-b11")
        let recApprovedB28 = freshB11.sessions.first { $0.id == approvedB28.id }!
        #expect(recApprovedB28.approvedConflictSessionIds(for: eq99.id) == [hist28.id])

        // Normal checkout (allowEquipmentTimeOverlap: false!) on recovered fresh client succeeds & syncs cleanly!
        let checkedOutB28 = try AttendanceService.endRealTimeSession(
            in: &freshB11, sessionId: recApprovedB28.id,
            endTime: makeVNDate(2026, 12, 28, 11, 30),
            allowEquipmentTimeOverlap: false,
            now: makeVNDate(2026, 12, 28, 11, 30)
        )
        #expect(checkedOutB28.count == 1 && checkedOutB28[0].durationMinutes == 210)
        #expect(AttendanceService.isEquipmentAvailable(eq99.id, in: freshB11))
        let b11CheckoutSync = try await engine.synchronize(db: &freshB11, deviceId: "live-fresh-b11")
        #expect(b11CheckoutSync.conflictsDetected == 0 && freshB11.pendingMutations.isEmpty)

        // Final fresh recovery confirms completed session, returned assignment, and preserved overlap provenance!
        var freshB11Final = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &freshB11Final, deviceId: "live-fresh-b11-final")
        let finalB28 = freshB11Final.sessions.first { $0.id == approvedB28.id }!
        #expect(finalB28.state == .completed && finalB28.durationMinutes == 210)
        #expect(finalB28.approvedConflictSessionIds(for: eq99.id) == [hist28.id])
        #expect(freshB11Final.equipmentAssignments.first { $0.sessionId == approvedB28.id }?.returnedAt != nil)

        // v2.1.0 Build 12 Live SQLite E2E: Bulk completed historical attendance on Dec 26 for a worker
        // who is actively working on Dec 27 (holding eq20) syncs cleanly and survives fresh-install recovery
        // without touching the live Dec 27 active session or equipment custody!
        let bulkHistB12 = AttendanceService.bulkRecordAttendance(
            in: &freshB11Final,
            workerIds: [localOnlyWorker.id],
            workDate: dec26,
            equipmentByWorker: [localOnlyWorker.id: eq20.id],
            siteId: nil,
            shift: .afternoon,
            startMinute: 13 * 60,
            endMinute: 17 * 60,
            now: makeVNDate(2026, 12, 27, 10, 0)
        )
        #expect(bulkHistB12.succeededWorkerIds == [localOnlyWorker.id] && bulkHistB12.failures.isEmpty)
        let b12Sync = try await engine.synchronize(db: &freshB11Final, deviceId: "live-b12-dev")
        #expect(b12Sync.conflictsDetected == 0 && freshB11Final.pendingMutations.isEmpty)

        var freshB12 = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &freshB12, deviceId: "live-fresh-b12")
        let recLive27 = freshB12.sessions.first { $0.id == activeNew.id }!
        let recHist26 = freshB12.sessions.first { !$0.isDeleted && $0.workerId == localOnlyWorker.id && $0.workDate == dec26 && $0.state == .completed }!
        #expect(recLive27.state == .active && recLive27.equipmentId == eq20.id && recLive27.endMinute == nil)
        #expect(recHist26.durationMinutes == 240 && recHist26.equipmentId == eq20.id)
    }

    @Test("Build 9 P1-1: ShiftScheduleConfig syncs offline edits, retries idempotently, resolves revision & cross-date conflicts, and restores cleanly on fresh install")
    func build9P1_1_shiftScheduleSyncOfflineConflictsAndFreshRecovery() async throws {
        let server = MockSelfHostedServer()
        let api = SelfHostedAPIClient(baseURL: URL(string: "https://il.esma.eu.org")!, transport: server, tokenProvider: StaticTokenProvider(token: "valid-device-token"))
        let engine = SelfHostedSyncEngine(api: api)

        let dec24 = WorkDate(year: 2026, month: 12, day: 24)
        let dec25 = WorkDate(year: 2026, month: 12, day: 25)

        var db = DatabaseSnapshot()
        let sched24 = try AttendanceService.setEveningShiftSchedule(in: &db, workDate: dec24, startMinute: 18 * 60 + 30)
        let sched25 = try AttendanceService.setEveningShiftSchedule(in: &db, workDate: dec25, startMinute: 20 * 60 + 30)

        // Simulate lost response after server commit -> idempotent retry produces duplicate, zero extra records
        await server.setDropNextPushResponseAfterCommit(true)
        do {
            _ = try await engine.synchronize(db: &db, deviceId: "iphone-1")
            Issue.record("Expected timeout on dropped response")
        } catch is SyncError {}
        let retryOutcome = try await engine.synchronize(db: &db, deviceId: "iphone-1")
        #expect(retryOutcome.pushedDuplicates == 2 && db.pendingMutations.isEmpty)

        // Same-record revision conflict on dec24 -> keepRemote restores server version cleanly
        var remote24 = db.shiftSchedules.first { $0.id == sched24.id }!
        remote24.eveningStartMinute = 19 * 60
        remote24.eveningEndMinute = 23 * 60
        await server.injectRemoteUpdate(entity: .shiftSchedule, entityId: sched24.id, payload: WireEntityPayload(shiftSchedule: remote24))
        _ = try AttendanceService.setEveningShiftSchedule(in: &db, workDate: dec24, startMinute: 19 * 60 + 30)

        let confOut = try await engine.synchronize(db: &db, deviceId: "iphone-1")
        #expect(confOut.conflictsDetected == 1 && db.conflicts.count == 1)
        #expect(db.conflicts[0].entity == .shiftSchedule && db.conflicts[0].conflictKind == .sameRecordRevision)
        try SelfHostedSyncEngine.resolveConflict(in: &db, conflictId: db.conflicts[0].id, choice: .keepRemote)
        #expect(db.shiftSchedules.first { $0.id == sched24.id }?.eveningStartMinute == 19 * 60)

        // Fresh-install recovery restores BOTH dec24 (19:00-23:00) and dec25 overnight (20:30-00:30 +1)!
        var fresh = DatabaseSnapshot()
        _ = try await engine.synchronize(db: &fresh, deviceId: "iphone-fresh")
        #expect(fresh.shiftSchedules.count == 2)
        #expect(fresh.shiftSchedules.first { $0.workDate == dec24 }?.eveningStartMinute == 19 * 60)
        #expect(fresh.shiftSchedules.first { $0.workDate == dec25 }?.eveningStartMinute == 20 * 60 + 30)
        #expect(fresh.shiftSchedules.first { $0.workDate == dec25 }?.eveningEndMinute == 24 * 60 + 30)
        #expect(sched25.crossesMidnight == true)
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

        await server.setDropNextPushResponseAfterCommit(true)
        do {
            _ = try await engine.synchronize(db: &db, deviceId: "iphone-1")
            Issue.record("Expected network error on dropped response")
        } catch let err as SyncError {
            if case .networkFailure = err { /* expected */ } else { Issue.record("Unexpected error: \(err)") }
        }
        #expect(!db.pendingMutations.isEmpty)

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

    @Test("Same-record revision conflict supports both keepLocal and keepRemote cleanly")
    func sameRecordRevisionConflictKeepLocalAndKeepRemote() async throws {
        let server = MockSelfHostedServer()
        let api = SelfHostedAPIClient(baseURL: URL(string: "https://il.esma.eu.org")!, transport: server, tokenProvider: StaticTokenProvider(token: "valid-device-token"))
        let engine = SelfHostedSyncEngine(api: api)

        var db = DatabaseSnapshot()
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Phạm Thị Lan", birthYear: 1990).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Đặng Văn Nam", birthYear: 1985).worker
        _ = try await engine.synchronize(db: &db, deviceId: "iphone-1")

        // Inject server updates for both w1 and w2
        var remoteW1 = db.workers[0]; remoteW1.fullName = "Phạm Thị Lan (Server)"
        var remoteW2 = db.workers[1]; remoteW2.fullName = "Đặng Văn Nam (Server)"
        await server.injectRemoteUpdate(entity: .worker, entityId: w1.id, payload: WireEntityPayload(worker: remoteW1))
        await server.injectRemoteUpdate(entity: .worker, entityId: w2.id, payload: WireEntityPayload(worker: remoteW2))

        // Offline edits on both w1 and w2
        _ = try AttendanceService.updateWorker(in: &db, workerId: w1.id, fullName: "Phạm Thị Lan (iPhone)", birthYear: 1990, notes: "", isActive: true)
        _ = try AttendanceService.updateWorker(in: &db, workerId: w2.id, fullName: "Đặng Văn Nam (iPhone)", birthYear: 1985, notes: "", isActive: true)

        let outcome = try await engine.synchronize(db: &db, deviceId: "iphone-1")
        #expect(outcome.conflictsDetected == 2)
        #expect(db.conflicts.count == 2)

        let c1 = db.conflicts.first { $0.entityId == w1.id }!
        let c2 = db.conflicts.first { $0.entityId == w2.id }!
        #expect(c1.conflictKind == .sameRecordRevision && c1.allowedChoices == [.keepLocal, .keepRemote])
        #expect(c2.conflictKind == .sameRecordRevision && c2.allowedChoices == [.keepLocal, .keepRemote])

        // Keep local for w1, keep remote for w2
        try SelfHostedSyncEngine.resolveConflict(in: &db, conflictId: c1.id, choice: .keepLocal)
        try SelfHostedSyncEngine.resolveConflict(in: &db, conflictId: c2.id, choice: .keepRemote)
        #expect(db.conflicts.isEmpty)

        let afterResolve = try await engine.synchronize(db: &db, deviceId: "iphone-1")
        #expect(afterResolve.pushedApplied == 1)
        #expect(db.pendingMutations.isEmpty)
        #expect(db.workers.first { $0.id == w1.id }?.fullName == "Phạm Thị Lan (iPhone)")
        #expect(db.workers.first { $0.id == w2.id }?.fullName == "Đặng Văn Nam (Server)")
        #expect(await server.store["worker|\(w1.id.uuidString)"]?.payload.worker?.fullName == "Phạm Thị Lan (iPhone)")
        #expect(await server.store["worker|\(w2.id.uuidString)"]?.payload.worker?.fullName == "Đặng Văn Nam (Server)")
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

        var freshDB = DatabaseSnapshot()
        let recovery = try await engine.synchronize(db: &freshDB, deviceId: "iphone-reinstalled")
        #expect(recovery.pulledChanges >= 4)
        #expect(freshDB.workers.map(\.fullName) == ["Vũ Văn Toàn"])
        #expect(freshDB.equipment.map(\.code) == ["IL-055"])
        #expect(freshDB.sessions.count == 1)
        #expect(freshDB.sessions[0].durationMinutes == 240)
        #expect(freshDB.equipmentAssignments.count == 1)
        #expect(freshDB.equipmentAssignments[0].returnedAt != nil)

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

        _ = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn Hai", birthYear: 1982)
        await server.setFailNextPushBeforeCommit(true)
        do {
            _ = try await engine.synchronize(db: &db, deviceId: "iphone-1")
            Issue.record("Expected networkFailure")
        } catch let err as SyncError {
            if case .networkFailure = err { /* expected */ } else { Issue.record("Unexpected: \(err)") }
        }

        #expect(await server.store["worker|\(w1.id.uuidString)"] != nil)
        #expect(db.pendingMutations.count == 1)

        let recovered = try await engine.synchronize(db: &db, deviceId: "iphone-1")
        #expect(recovered.pushedApplied == 1)
        #expect(db.pendingMutations.isEmpty)
    }

    @Test("v2.2.2 Build 17: Offline & concurrent duplicate equipment creation converges to single canonical UUID")
    func offlineAndConcurrentDuplicateEquipmentConvergesCleanly() async throws {
        let server = MockSelfHostedServer()
        let api = SelfHostedAPIClient(baseURL: URL(string: "https://il.esma.eu.org")!, transport: server, tokenProvider: StaticTokenProvider(token: "valid-device-token"))
        let engine = SelfHostedSyncEngine(api: api)
        let dec25 = WorkDate(year: 2026, month: 12, day: 25)

        // Device A creates worker + IL43 (canonical UUID U_A) and syncs to server
        var deviceA = DatabaseSnapshot()
        let wA = try AttendanceService.createWorker(in: &deviceA, fullName: "Lê Thị Lan", birthYear: 1988).worker
        let wB = try AttendanceService.createWorker(in: &deviceA, fullName: "Trần Văn Minh", birthYear: 1990).worker
        let eqA = try AttendanceService.findOrCreateEquipment(in: &deviceA, code: "IL43")
        let sA = try AttendanceService.startRealTimeSession(in: &deviceA, workerId: wA.id, equipmentId: eqA.id, now: makeVNDate(2026, 12, 25, 7, 30))
        _ = try AttendanceService.endRealTimeSession(in: &deviceA, sessionId: sA.id, now: makeVNDate(2026, 12, 25, 11, 30))
        _ = try await engine.synchronize(db: &deviceA, deviceId: "iphone-A")

        // Device B starts offline with workers (synced before IL43 existed) and creates " il43 " (different UUID U_B) + session!
        var deviceB = DatabaseSnapshot()
        deviceB.workers = deviceA.workers
        let eqB = try AttendanceService.findOrCreateEquipment(in: &deviceB, code: " il43 ")
        #expect(eqB.id != eqA.id)
        let sB = try AttendanceService.upsertStructuredSession(
            in: &deviceB, workerId: wB.id, workDate: dec25,
            startMinute: 11 * 60 + 25, endMinute: 15 * 60,
            equipmentId: eqB.id, siteId: nil,
            allowEquipmentTimeOverlap: true,
            now: makeVNDate(2026, 12, 25, 15, 0)
        )[0]

        // Pass 1: Device B pushes U_B -> server rejects with canonical U_A -> client remaps U_B -> U_A automatically!
        let pass1 = try await engine.synchronize(db: &deviceB, deviceId: "iphone-B")
        #expect(deviceB.conflicts.isEmpty)
        #expect(deviceB.equipment.filter { $0.normalizedCode == "IL43" }.count == 1)
        #expect(deviceB.equipment.first(where: { $0.normalizedCode == "IL43" })?.id == eqA.id)
        #expect(deviceB.sessions.first(where: { $0.id == sB.id })?.equipmentId == eqA.id)
        #expect(pass1.remainingSyncablePendingCount > 0)

        // Pass 2: Remapped session sB + assignment commit cleanly under canonical U_A!
        let pass2 = try await engine.synchronize(db: &deviceB, deviceId: "iphone-B")
        #expect(pass2.conflictsDetected == 0)
        #expect(deviceB.conflicts.isEmpty)
        #expect(deviceB.pendingMutations.isEmpty)

        // Verify server has ONLY ONE IL43 (eqA.id) and BOTH sessions reference eqA.id
        let serverEqs = await server.store.values.filter { $0.entity == .equipment }
        #expect(serverEqs.count == 1 && serverEqs[0].entityId == eqA.id)
        let serverSessionB = await server.store["session|\(sB.id.uuidString)"]?.payload.session
        #expect(serverSessionB?.equipmentId == eqA.id)
    }

    @Test("v2.2.2 Build 17: Offline creation matching soft-deleted server equipment restores canonical UUID")
    func offlineCreationMatchingSoftDeletedServerEquipmentRestoresCanonicalUUID() async throws {
        let server = MockSelfHostedServer()
        let api = SelfHostedAPIClient(baseURL: URL(string: "https://il.esma.eu.org")!, transport: server, tokenProvider: StaticTokenProvider(token: "valid-device-token"))
        let engine = SelfHostedSyncEngine(api: api)

        // Device A creates and soft-deletes IL04 on server
        var deviceA = DatabaseSnapshot()
        let w = try AttendanceService.createWorker(in: &deviceA, fullName: "Phạm Thị Hoa", birthYear: 1986).worker
        let eq04 = try AttendanceService.findOrCreateEquipment(in: &deviceA, code: "IL04")
        _ = try await engine.synchronize(db: &deviceA, deviceId: "iphone-A")
        _ = try AttendanceService.softDeleteEquipment(in: &deviceA, equipmentId: eq04.id)
        _ = try await engine.synchronize(db: &deviceA, deviceId: "iphone-A")

        // Offline Device B (unaware of IL04) creates "il04" with a new UUID and checks in worker w
        var deviceB = DatabaseSnapshot()
        deviceB.workers = deviceA.workers
        let eqB = try AttendanceService.findOrCreateEquipment(in: &deviceB, code: "il04")
        #expect(eqB.id != eq04.id && eqB.code == "IL04")
        let sB = try AttendanceService.startRealTimeSession(in: &deviceB, workerId: w.id, equipmentId: eqB.id, now: makeVNDate(2026, 12, 25, 8, 0))

        // Pass 1 remaps eqB -> eq04 and schedules restoration of eq04; Pass 2 commits restoration + sB + assignment!
        _ = try await engine.synchronize(db: &deviceB, deviceId: "iphone-B")
        let pass2 = try await engine.synchronize(db: &deviceB, deviceId: "iphone-B")
        #expect(pass2.conflictsDetected == 0)
        #expect(deviceB.conflicts.isEmpty)
        #expect(deviceB.pendingMutations.isEmpty)

        let serverEqs = await server.store.values.filter { $0.entity == .equipment }
        #expect(serverEqs.count == 1)
        #expect(serverEqs[0].entityId == eq04.id)
        #expect(serverEqs[0].payload.equipment?.code == "IL04")
        #expect(serverEqs[0].payload.equipment?.isDeleted == false)
        let serverSB = await server.store["session|\(sB.id.uuidString)"]?.payload.session
        #expect(serverSB?.equipmentId == eq04.id)
    }

    @Test("v2.3.1 Build 19: Actual Swift SyncPullResponse decoding of real backend payloads (full snapshot + incremental) for Build 18 & Build 19")
    func build19SwiftDecodingOfBackendWebPayloads() throws {
        // Run the real Node backend (`db.mjs` + `sync.mjs`) in an isolated temp SQLite DB to generate
        // authentic full-snapshot and incremental SyncPullResponse JSON bytes containing web-created attendance.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ILTimesheetCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // ILTimesheetCore
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
        let serverDir = repoRoot.appendingPathComponent("backend/server")

        let script = """
        import crypto from 'node:crypto';
        import { openDatabase } from './src/db.mjs';
        import { applyPushOperations, pullSince } from './src/sync.mjs';
        const db = openDatabase(':memory:');
        const now = new Date('2026-12-25T05:00:00.000Z');
        const t0 = '2026-12-25T00:30:00.000Z';
        const w1 = crypto.randomUUID().toUpperCase();
        const eq1 = crypto.randomUUID().toUpperCase();
        const s1 = crypto.randomUUID().toUpperCase();
        const a1 = crypto.randomUUID().toUpperCase();
        const seed = applyPushOperations(db, 'web-operator', [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'worker', entityId: w1, baseRevision: 0, payload: { worker: { id: w1, fullName: 'Bùi Văn An', birthYear: null, cccd: '001092012345', notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipment', entityId: eq1, baseRevision: 0, payload: { equipment: { id: eq1, code: 'IL04', normalizedCode: 'IL04', notes: '', isActive: true, createdAt: t0, updatedAt: t0, revision: 1 } } }
        ], { atomic: true, now });
        const webPush = applyPushOperations(db, 'web-operator', [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: s1, baseRevision: 0, payload: { session: { id: s1, workerId: w1, workDate: '2026-12-25', startMinute: 450, endMinute: 690, state: 'completed', equipmentId: eq1, siteId: null, notes: 'Chấm trên web', source: 'web_app', createdAt: t0, updatedAt: t0, revision: 1 } } },
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'equipmentAssignment', entityId: a1, baseRevision: 0, payload: { equipmentAssignment: { id: a1, equipmentId: eq1, workerId: w1, workDate: '2026-12-25', sessionId: s1, assignedAt: t0, returnedAt: t0, siteId: null, notes: '', updatedAt: t0, revision: 1 } } }
        ], { atomic: true, now, trustedImport: true });
        if (webPush.rolledBack) throw new Error('webPush unexpectedly rolled back');

        // Verify string/boolean/fractional/malformed-date wire payloads are rejected and never corrupt the stream
        const badTypePush = applyPushOperations(db, 'web-operator', [
          { operationId: crypto.randomUUID().toUpperCase(), entity: 'session', entityId: crypto.randomUUID().toUpperCase(), baseRevision: 0, payload: { session: { id: crypto.randomUUID().toUpperCase(), workerId: w1, workDate: '2026-12-24', startMinute: '450', endMinute: '690', state: 'completed', equipmentId: eq1, siteId: null, notes: '', source: 'server', createdAt: t0, updatedAt: t0, revision: 1 } } }
        ], { atomic: true, now });
        if (!badTypePush.rolledBack) throw new Error('Expected string minutes to be rejected');

        const fullSnapshot = pullSince(db, 0);
        const incremental = pullSince(db, seed.latestSeq);
        console.log(JSON.stringify({ fullSnapshot, incremental }));
        """

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["node", "--input-type=module", "-e", script]
        proc.currentDirectoryURL = serverDir
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(proc.terminationStatus == 0, "Node backend fixture failed: \(errStr)")

        struct BackendFixtureEnvelope: Decodable {
            let fullSnapshot: SyncPullResponse
            let incremental: SyncPullResponse
        }

        // 1. Strict Build 18 wire compatibility check: raw backend JSON MUST NOT contain unsupported "web_app"!
        let rawJSON = String(data: outData, encoding: .utf8) ?? ""
        #expect(!rawJSON.contains("\"web_app\""))
        #expect(rawJSON.contains("\"source\":\"server\""))

        // 2. Actual Swift SyncPullResponse decoding of BOTH full snapshot & incremental changes
        let decoder = SelfHostedJSONCodec.makeDecoder()
        let envelope = try decoder.decode(BackendFixtureEnvelope.self, from: outData)
        let fullSessions = try #require(envelope.fullSnapshot.snapshot?.sessions)
        #expect(fullSessions.count == 1)
        #expect(fullSessions[0].source == .server)
        #expect(fullSessions[0].durationMinutes == 240)
        #expect(envelope.fullSnapshot.snapshot?.workers.first?.cccd == "001092012345")

        let incSession = try #require(envelope.incremental.changes.first(where: { $0.entity == .session })?.payload.session)
        #expect(incSession.source == .server)
        #expect(incSession.id == fullSessions[0].id)

        // 3. Build 19 forward-compatible RecordSource decoder safely decodes legacy "web_app" -> .server
        let unknownSourceJSON = Data("\"web_app\"".utf8)
        let decodedFallback = try JSONDecoder().decode(RecordSource.self, from: unknownSourceJSON)
        #expect(decodedFallback == .server)
    }

    @Test("v2.5.0 Build 21: Independent Sites, Site-local uniqueness, non-merging equipment reconciliation, independent payroll (4h+4h=200k), Build <=20 upgrade backfill & live elapsed helper")
    func build21IndependentSitesUpgradeBackfillAndLiveElapsed() throws {
        var db = DatabaseSnapshot()
        let t0 = makeVNDate(2026, 12, 25, 7, 30)
        let day = WorkDate(year: 2026, month: 12, day: 25)

        let siteA = try AttendanceService.findOrCreateSite(in: &db, name: "Trịnh Xá", now: t0)
        let siteB = try AttendanceService.findOrCreateSite(in: &db, name: "Đông Anh", now: t0)

        // 1. Site-local uniqueness: identical name, CCCD & equipment code allowed independently in Site A and Site B!
        let wA = try AttendanceService.createWorker(
            in: &db, fullName: "Nguyễn Văn An", birthYear: 1990, cccd: "001090000123", siteId: siteA.id, now: t0
        ).worker
        let wB = try AttendanceService.createWorker(
            in: &db, fullName: "Nguyễn Văn An", birthYear: 1990, cccd: "001090000123", siteId: siteB.id, now: t0
        ).worker
        #expect(wA.id != wB.id)
        #expect(wA.siteId == siteA.id && wB.siteId == siteB.id)

        let eqA = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL04", siteId: siteA.id, now: t0)
        let eqB = try AttendanceService.findOrCreateEquipment(in: &db, code: "il04", siteId: siteB.id, now: t0)
        #expect(eqA.id != eqB.id)
        #expect(eqA.code == "IL04" && eqB.code == "IL04")
        #expect(eqA.siteId == siteA.id && eqB.siteId == siteB.id)

        // Duplicate CCCD within the SAME Site MUST still be rejected
        #expect(throws: DomainError.self) {
            _ = try AttendanceService.createWorker(in: &db, fullName: "Trùng Trong Site", birthYear: 1990, cccd: "001090000123", siteId: siteA.id, now: t0)
        }
        // Soft-deleting & re-creating with same CCCD or equipment code in the SAME Site restores existing UUID!
        _ = try AttendanceService.softDeleteWorker(in: &db, workerId: wB.id, now: t0)
        let restoredWB = try AttendanceService.createWorker(
            in: &db, fullName: "Nguyễn Văn An", birthYear: 1990, cccd: "001090000123", siteId: siteB.id, now: t0
        ).worker
        #expect(restoredWB.id == wB.id && !restoredWB.isDeleted)

        _ = try AttendanceService.softDeleteEquipment(in: &db, equipmentId: eqB.id, now: t0)
        let restoredEqB = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL04", siteId: siteB.id, now: t0)
        #expect(restoredEqB.id == eqB.id && !restoredEqB.isDeleted)

        // Explicit JSON wire encoding includes "siteId" key (Build <=19 omission protection)
        let encodedWorkerJSON = String(data: try SelfHostedJSONCodec.makeEncoder().encode(wA), encoding: .utf8) ?? ""
        #expect(encodedWorkerJSON.contains("\"siteId\""))

        // 2. Global equipment reconciliation MUST NEVER merge identical codes across different Sites!
        let mergedAcrossSites = SelfHostedSyncEngine.reconcileCanonicalEquipment(in: &db, now: t0)
        #expect(mergedAcrossSites == 0)
        #expect(db.equipment.filter { !$0.isDeleted && $0.code == "IL04" }.count == 2)

        // Switching Sites isolates workers & equipment cleanly
        #expect(VietnameseSearch.searchWorkers(query: "", in: db.workers, siteId: siteA.id).map(\.id) == [wA.id])
        #expect(VietnameseSearch.searchWorkers(query: "", in: db.workers, siteId: siteB.id).map(\.id) == [wB.id])
        #expect(VietnameseSearch.searchEquipment(query: "", in: db.equipment, siteId: siteA.id).map(\.id) == [eqA.id])
        #expect(VietnameseSearch.searchEquipment(query: "", in: db.equipment, siteId: siteB.id).map(\.id) == [eqB.id])

        // 3. Independent Site Payroll: 4h at Site A (100,000) + 4h at Site B (100,000) = 200,000 VND (NOT 240,000!)
        _ = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: wA.id, workDate: day,
            startMinute: 7 * 60 + 30, endMinute: 11 * 60 + 30,
            equipmentId: eqA.id, siteId: siteA.id,
            now: makeVNDate(2026, 12, 25, 11, 30)
        )
        _ = try AttendanceService.upsertStructuredSession(
            in: &db, workerId: wB.id, workDate: day,
            startMinute: 13 * 60, endMinute: 17 * 60,
            equipmentId: eqB.id, siteId: siteB.id,
            now: makeVNDate(2026, 12, 25, 17, 0)
        )
        let weekStart = day.weekStartMonday()
        _ = try AttendanceService.recordPayment(
            in: &db, workerId: wA.id, weekStart: weekStart, amountVND: 60_000, note: "Ứng Site A", now: makeVNDate(2026, 12, 25, 18, 0)
        )

        let siteADay = PayrollEngine.dailySiteSummary(workerId: wA.id, date: day, siteId: siteA.id, legacyDefaultSiteId: siteA.id, allSessions: db.sessions, rules: db.payrollRules)
        let siteBDay = PayrollEngine.dailySiteSummary(workerId: wB.id, date: day, siteId: siteB.id, legacyDefaultSiteId: siteA.id, allSessions: db.sessions, rules: db.payrollRules)
        #expect(siteADay.dailyWageVND == 100_000)
        #expect(siteBDay.dailyWageVND == 100_000)

        let wpA = PayrollEngine.weeklyPayroll(worker: wA, weekStart: weekStart, sessions: db.sessions, payments: db.payments, equipment: db.equipment, sites: db.sites, rules: db.payrollRules, siteId: siteA.id, legacyDefaultSiteId: siteA.id)
        let wpB = PayrollEngine.weeklyPayroll(worker: wB, weekStart: weekStart, sessions: db.sessions, payments: db.payments, equipment: db.equipment, sites: db.sites, rules: db.payrollRules, siteId: siteB.id, legacyDefaultSiteId: siteA.id)
        #expect(wpA.totalWageVND == 100_000 && wpA.totalPaidVND == 60_000 && wpA.outstandingVND == 40_000 && !wpA.isMultiSiteWeek)
        #expect(wpB.totalWageVND == 100_000 && wpB.totalPaidVND == 0 && wpB.outstandingVND == 100_000 && !wpB.isMultiSiteWeek)

        let repA = ReportingEngine.generate(query: .week(containing: day, siteId: siteA.id), db: db)
        let repB = ReportingEngine.generate(query: .week(containing: day, siteId: siteB.id), db: db)
        let repAll = ReportingEngine.generate(query: .week(containing: day, siteId: nil), db: db)
        #expect(repA.totalPayrollVND == 100_000 && repB.totalPayrollVND == 100_000 && repAll.totalPayrollVND == 200_000)
        #expect(repAll.totalPaidVND == 60_000 && repAll.outstandingVND == 140_000 && repAll.isReconciled)

        // 4. Build <=20 Upgrade Backfill: client advanced lastSyncSeq past migration while dropping siteId,
        //    has an active session AND an offline pending mutation -> backfill recovers Trịnh Xá without data loss!
        var legacyDB = DatabaseSnapshot()
        var legacyW = wA; legacyW.siteId = nil
        var legacyEq = eqA; legacyEq.siteId = nil
        legacyDB.sites = [siteA]
        legacyDB.workers = [legacyW]
        legacyDB.equipment = [legacyEq]
        legacyDB.syncMetadata.lastSyncSeq = 558
        legacyDB.syncMetadata.didBackfillSiteOwnership = false
        let liveActive = try AttendanceService.startRealTimeSession(
            in: &legacyDB, workerId: legacyW.id, equipmentId: legacyEq.id, siteId: siteA.id,
            startTime: makeVNDate(2026, 12, 26, 7, 0), now: makeVNDate(2026, 12, 26, 7, 5)
        )
        let batch1 = SelfHostedSyncEngine.prepareSyncBatch(from: legacyDB, deviceId: "DEV-UPGRADE")
        #expect(batch1.backfillSiteOwnership == true)
        let pullWithBackfill = SyncPullResponse(
            fullSnapshot: false,
            snapshot: nil,
            changes: [],
            siteOwnershipBackfill: SyncSiteOwnershipBackfillPayload(sites: [siteA], workers: [wA], equipment: [eqA]),
            latestSeq: 558,
            serverTime: makeVNDate(2026, 12, 26, 10, 5)
        )
        _ = SelfHostedSyncEngine.mergeSyncResults(into: &legacyDB, batch: batch1, pushResponse: nil, pullResponse: pullWithBackfill, now: makeVNDate(2026, 12, 26, 10, 5))
        #expect(legacyDB.workers.first(where: { $0.id == wA.id })?.siteId == siteA.id)
        #expect(legacyDB.equipment.first(where: { $0.id == eqA.id })?.siteId == siteA.id)
        #expect(legacyDB.syncMetadata.didBackfillSiteOwnership == true)
        #expect(legacyDB.sessions.contains(where: { $0.id == liveActive.id && $0.state == .active }))
        #expect(legacyDB.pendingMutations.contains(where: { $0.entity == .session && $0.entityId == liveActive.id }))
        let batch2 = SelfHostedSyncEngine.prepareSyncBatch(from: legacyDB, deviceId: "DEV-UPGRADE")
        #expect(batch2.backfillSiteOwnership == false)

        // 5. Live elapsed & 8-hour indicator helper (local-only, future-safe)
        let d26 = WorkDate(year: 2026, month: 12, day: 26)
        let elapsed1 = MinuteFormatter.liveElapsedMinutes(startMinute: 7 * 60, workDate: d26, now: makeVNDate(2026, 12, 26, 10, 5))
        #expect(elapsed1 == 185)
        #expect(MinuteFormatter.formatLiveElapsed(elapsed1) == "3h05p")
        #expect(MinuteFormatter.formatLiveElapsed(0) == "0p")
        #expect(MinuteFormatter.formatLiveElapsed(45) == "45p")
        #expect(MinuteFormatter.formatLiveElapsed(180) == "3h")
        // Future start safely clamps to 0
        #expect(MinuteFormatter.liveElapsedMinutes(startMinute: 12 * 60, workDate: d26, now: makeVNDate(2026, 12, 26, 10, 5)) == 0)
    }

    @Test("v2.5.1 Build 22: Pull-before-push Site ownership backfill preserves offline edits & active custody, 426 upgrade error preserves credentials, and session duration formatting")
    @MainActor
    func build22PullBeforePushSiteBackfillAndUpgradeRequiredSafety() async throws {
        let server = MockSelfHostedServer()
        let t0 = makeVNDate(2026, 12, 26, 7, 0)
        let siteTrinhXa = WorkSite(id: UUID(), name: "Trịnh Xá", createdAt: t0, updatedAt: t0, revision: 1)
        let serverWorker = Worker(id: UUID(), fullName: "Nguyễn Văn An", birthYear: 1990, siteId: siteTrinhXa.id, notes: "", createdAt: t0, updatedAt: t0, revision: 1)
        let serverEq = Equipment(id: UUID(), code: "IL04", siteId: siteTrinhXa.id, notes: "", createdAt: t0, updatedAt: t0, revision: 1)

        await server.injectRemoteUpdate(entity: .workSite, entityId: siteTrinhXa.id, payload: WireEntityPayload(workSite: siteTrinhXa))
        await server.injectRemoteUpdate(entity: .worker, entityId: serverWorker.id, payload: WireEntityPayload(worker: serverWorker))
        await server.injectRemoteUpdate(entity: .equipment, entityId: serverEq.id, payload: WireEntityPayload(equipment: serverEq))

        // Upgraded legacy snapshot (Build <=20): advanced cursor, missing siteId on local worker/equipment,
        // PLUS pending offline edits to worker notes, equipment notes, and an active session + equipment custody!
        let policy = SyncBackoffPolicy(debounceNanoseconds: 10_000_000, continuationDelayNanoseconds: 10_000_000, retryDelaysSeconds: [0.04, 0.08])
        let (box, coord) = CoordinatorHarness.make(server: server, policy: policy)
        defer { coord.cancelAll() }

        var localWorker = serverWorker; localWorker.siteId = nil
        var localEq = serverEq; localEq.siteId = nil
        box.db.sites = [siteTrinhXa]
        box.db.workers = [localWorker]
        box.db.equipment = [localEq]
        box.db.syncMetadata.lastSyncSeq = 3
        box.db.syncMetadata.didBackfillSiteOwnership = false
        box.db.syncMetadata.didBackfillShiftSchedules = true

        // Offline edit to worker notes (while local siteId is still nil!) + active session with custody
        _ = try AttendanceService.updateWorker(
            in: &box.db,
            workerId: localWorker.id,
            fullName: localWorker.fullName,
            birthYear: localWorker.birthYear,
            notes: "Ghi chú sửa offline trước backfill",
            isActive: true,
            now: makeVNDate(2026, 12, 26, 7, 10)
        )
        let activeSession = try AttendanceService.startRealTimeSession(
            in: &box.db,
            workerId: localWorker.id,
            equipmentId: localEq.id,
            siteId: siteTrinhXa.id,
            startTime: makeVNDate(2026, 12, 26, 7, 15),
            now: makeVNDate(2026, 12, 26, 7, 20)
        )

        #expect(box.db.workers.first(where: { $0.id == localWorker.id })?.siteId == nil)
        let hasPendingWorkerBefore = box.db.pendingMutations.contains { $0.entity == .worker && $0.entityId == localWorker.id }
        #expect(hasPendingWorkerBefore)

        // Run actual SyncCoordinator push-and-pull sequence (Pass 1 pull-only backfill -> automatic Pass 2 push)!
        coord.scheduleSync(immediate: true)
        for _ in 0..<60 {
            if box.db.pendingMutations.isEmpty && coord.state == .idle { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        let reqLog = await server.getRequestLog()
        // Pass 1 MUST be pull-only with backfillSiteOwnership=1 (NEVER push before backfill!)
        #expect(reqLog.count >= 2)
        #expect(reqLog[0].hasPrefix("GET /api/v1/sync/pull?"))
        #expect(reqLog[0].contains("backfillSiteOwnership=1"))
        #expect(reqLog[0].contains("independent_sites"))
        // Pass 2 MUST push pending mutations AFTER backfill, with X-IL-Capabilities header!
        #expect(reqLog[1] == "POST /api/v1/sync/push")
        #expect(await server.getLastCapabilitiesHeader() == SelfHostedAPIClient.supportedCapabilities)

        // The pushed worker payload MUST have carried authoritative `siteTrinhXa.id`, NEVER `nil`!
        let pushedSite = await server.getPushedWorkerSiteIds()[localWorker.id] ?? nil
        #expect(pushedSite == siteTrinhXa.id)
        #expect(box.db.pendingMutations.isEmpty)
        #expect(coord.state == .idle)
        #expect(box.db.syncMetadata.didBackfillSiteOwnership == true)
        #expect(box.db.workers.first(where: { $0.id == localWorker.id })?.siteId == siteTrinhXa.id)
        #expect(box.db.workers.first(where: { $0.id == localWorker.id })?.notes == "Ghi chú sửa offline trước backfill")
        #expect(box.db.equipment.first(where: { $0.id == localEq.id })?.siteId == siteTrinhXa.id)
        let hasActiveSession = box.db.sessions.contains { $0.id == activeSession.id && $0.state == .active }
        let hasActiveCustody = box.db.equipmentAssignments.contains { $0.sessionId == activeSession.id && $0.returnedAt == nil }
        #expect(hasActiveSession)
        #expect(hasActiveCustody)

        // 2. HTTP 426 Upgrade Required MUST NOT trigger unauthorized/credential wipe and MUST preserve local pending queue!
        await server.setUpgradeRequired("Vui lòng cập nhật IL Timesheet lên bản mới nhất.")
        _ = try AttendanceService.updateWorker(
            in: &box.db,
            workerId: localWorker.id,
            fullName: localWorker.fullName,
            birthYear: localWorker.birthYear,
            notes: "Thay đổi giữ nguyên khi gặp 426",
            isActive: true,
            now: makeVNDate(2026, 12, 26, 8, 0)
        )
        do {
            _ = try await coord.syncNow()
            Issue.record("Expected SyncError.upgradeRequired on HTTP 426")
        } catch let err as SyncError {
            #expect(err == .upgradeRequired("Vui lòng cập nhật IL Timesheet lên bản mới nhất."))
            #expect(err.isPermanentAuthFailure == false)
            #expect(err.isTransientRetryable == false)
        }
        #expect(box.unauthorizedCalled == false)
        #expect(box.isPaired == true)
        let hasPendingWorkerAfter426 = box.db.pendingMutations.contains { $0.entity == .worker && $0.entityId == localWorker.id }
        #expect(hasPendingWorkerAfter426)
        #expect(box.db.workers.first(where: { $0.id == localWorker.id })?.notes == "Thay đổi giữ nguyên khi gặp 426")

        // 3. Session duration formatting parity: completed (`17h–20h • 3h`) & active (`17h • 1h`, `17h15 • 45p`)
        #expect(MinuteFormatter.formatClockVietnamese(17 * 60) == "17h")
        #expect(MinuteFormatter.formatClockVietnamese(17 * 60 + 15) == "17h15")
        #expect(MinuteFormatter.formatLiveElapsed(3 * 60) == "3h")
        #expect(MinuteFormatter.formatLiveElapsed(3 * 60 + 5) == "3h05p")
        #expect(MinuteFormatter.formatLiveElapsed(45) == "45p")
        #expect(MinuteFormatter.formatLiveElapsed(60) == "1h")
    }

    @Test("v2.7.0 Build 29: Site lifecycle (create, rename preserving ID, empty delete, reject non-empty/active, archive, restore & operational blocks)")
    func siteManagementLifecycleRules() throws {
        var db = DatabaseSnapshot()
        let now = makeVNDate(2026, 12, 26, 9, 0)
        let siteA = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: now)
        let siteEmpty = try AttendanceService.findOrCreateSite(in: &db, name: "Khu Trống", now: now)
        let siteHist = try AttendanceService.findOrCreateSite(in: &db, name: "Khu Cũ", now: now)
        let siteSoftRef = try AttendanceService.findOrCreateSite(in: &db, name: "Khu Đã Xóa NS", now: now)

        let worker = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1990, siteId: siteHist.id, now: now).worker
        let eq = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL29", siteId: siteHist.id, now: now)
        let softWorker = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị Cũ", birthYear: 1985, siteId: siteSoftRef.id, now: now).worker
        _ = try AttendanceService.softDeleteWorker(in: &db, workerId: softWorker.id, now: now)

        // Start active session in siteHist
        let activeSess = try AttendanceService.startRealTimeSession(
            in: &db, workerId: worker.id, equipmentId: eq.id, siteId: siteHist.id, startTime: makeVNDate(2026, 12, 26, 8, 0), now: now
        )

        // 1. Rename preserves immutable UUID & linked records; duplicate name rejected
        let renamed = try AttendanceService.renameSite(in: &db, siteId: siteHist.id, newName: "Khu Cũ Đổi Tên", now: now)
        #expect(renamed.id == siteHist.id)
        #expect(renamed.name == "Khu Cũ Đổi Tên")
        #expect(db.workers.first(where: { $0.id == worker.id })?.siteId == siteHist.id)
        #expect(throws: Error.self) {
            try AttendanceService.renameSite(in: &db, siteId: siteHist.id, newName: "trinh xa", now: now)
        }

        // 2. Empty Site can be deleted; non-empty & soft-deleted-ref Sites CANNOT be deleted
        let emptyStats = AttendanceService.siteUsageStats(for: siteEmpty.id, in: db)
        #expect(emptyStats.canDeleteEmpty == true)
        let deletedEmpty = try AttendanceService.deleteEmptySite(in: &db, siteId: siteEmpty.id, now: now)
        #expect(deletedEmpty.isDeleted == true)

        #expect(AttendanceService.siteUsageStats(for: siteHist.id, in: db).canDeleteEmpty == false)
        #expect(throws: Error.self) {
            try AttendanceService.deleteEmptySite(in: &db, siteId: siteHist.id, now: now)
        }
        #expect(AttendanceService.siteUsageStats(for: siteSoftRef.id, in: db).isGenuinelyEmpty == false)
        #expect(throws: Error.self) {
            try AttendanceService.deleteEmptySite(in: &db, siteId: siteSoftRef.id, now: now)
        }

        // 3. Archival blocked while active session/custody exist
        #expect(AttendanceService.siteUsageStats(for: siteHist.id, in: db).hasActiveBlockers == true)
        #expect(throws: Error.self) {
            try AttendanceService.archiveSite(in: &db, siteId: siteHist.id, now: now)
        }

        // 4. Checkout releases custody -> Archive succeeds while preserving all historical data
        _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: activeSess.id, endTime: now, now: now)
        let archived = try AttendanceService.archiveSite(in: &db, siteId: siteHist.id, now: now)
        #expect(archived.isArchived == true)
        #expect(archived.isDeleted == false)

        // Archived Site excluded from ordinary active-Site searches & blocks new check-ins/workers/equipment
        #expect(!VietnameseSearch.searchSites(query: "", in: db.sites).contains(where: { $0.id == siteHist.id }))
        #expect(throws: Error.self) {
            try AttendanceService.createWorker(in: &db, fullName: "Lê Văn Mới", birthYear: 1995, siteId: siteHist.id, now: now)
        }
        #expect(throws: Error.self) {
            try AttendanceService.findOrCreateEquipment(in: &db, code: "IL88", siteId: siteHist.id, now: now)
        }
        #expect(throws: Error.self) {
            try AttendanceService.startRealTimeSession(in: &db, workerId: worker.id, equipmentId: eq.id, siteId: siteHist.id, startTime: makeVNDate(2026, 12, 26, 9, 5), now: makeVNDate(2026, 12, 26, 9, 10))
        }

        // Historical payroll remains accessible for archived Site
        let payroll = PayrollEngine.weeklyPayroll(
            worker: worker,
            weekStart: WorkDate(year: 2026, month: 12, day: 20),
            sessions: db.sessions,
            payments: db.payments,
            rules: db.payrollRules,
            siteId: siteHist.id,
            legacyDefaultSiteId: siteA.id
        )
        #expect(payroll.scopedWageVND > 0)

        // 5. Restore archived Site succeeds & re-enables operational attendance
        let restored = try AttendanceService.restoreSite(in: &db, siteId: siteHist.id, now: now)
        #expect(restored.isActive == true)
        #expect(VietnameseSearch.searchSites(query: "", in: db.sites).contains(where: { $0.id == siteHist.id }))
    }

    @Test("v2.7.0 Build 29: Read-only connection readiness verification classifies healthy, unreachable, DB 503, server 500, and 401 auth cleanly")
    func connectionReadinessVerificationStates() async {
        final class ScriptedTransport: HTTPTransport, @unchecked Sendable {
            var handler: (URLRequest) throws -> HTTPResponse
            var requestCount = 0
            var methodsSeen: [String] = []
            init(handler: @escaping (URLRequest) throws -> HTTPResponse) { self.handler = handler }
            func send(_ request: URLRequest) async throws -> HTTPResponse {
                requestCount += 1
                methodsSeen.append(request.httpMethod ?? "")
                return try handler(request)
            }
        }
        struct StaticToken: BearerTokenProvider {
            func currentBearerToken() async throws -> String { "test-token" }
        }
        let baseURL = URL(string: "https://il.esma.eu.org")!

        // 1. Healthy authenticated connection
        let healthyTransport = ScriptedTransport { req in
            if req.url?.path == "/health/ready" {
                return HTTPResponse(statusCode: 200, body: Data(#"{"ok":true,"db":"ok","service":"il-timesheet","version":"2.7.0"}"#.utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(#"{"deviceId":"d1","deviceName":"iPhone 16 Pro Max","createdAt":"2026-12-26T00:00:00Z"}"#.utf8))
        }
        let healthy = await SelfHostedAPIClient(baseURL: baseURL, transport: healthyTransport, tokenProvider: StaticToken()).verifyConnectionAndReadiness()
        #expect(healthy.isSuccess == true)
        #expect(healthy.title == "Kết nối thành công")
        #expect(healthy.message == "Máy chủ và cơ sở dữ liệu sẵn sàng.")
        #expect(healthy.deviceName == "iPhone 16 Pro Max")
        #expect(healthyTransport.methodsSeen == ["GET", "GET"])

        // 2. Unreachable server (network failure)
        let offlineTransport = ScriptedTransport { _ in throw URLError(.notConnectedToInternet) }
        let offline = await SelfHostedAPIClient(baseURL: baseURL, transport: offlineTransport, tokenProvider: StaticToken()).verifyConnectionAndReadiness()
        #expect(offline.isSuccess == false)
        #expect(offline.failureKind == .networkUnavailable)

        // 3. Database readiness failure (503)
        let dbFailTransport = ScriptedTransport { _ in
            HTTPResponse(statusCode: 503, body: Data(#"{"ok":false,"db":"unavailable"}"#.utf8))
        }
        let dbFail = await SelfHostedAPIClient(baseURL: baseURL, transport: dbFailTransport, tokenProvider: StaticToken()).verifyConnectionAndReadiness()
        #expect(dbFail.isSuccess == false)
        #expect(dbFail.failureKind == .databaseNotReady)

        // 4. Server error (500)
        let srvFailTransport = ScriptedTransport { _ in
            HTTPResponse(statusCode: 500, body: Data("Internal Error".utf8))
        }
        let srvFail = await SelfHostedAPIClient(baseURL: baseURL, transport: srvFailTransport, tokenProvider: StaticToken()).verifyConnectionAndReadiness()
        #expect(srvFail.isSuccess == false)
        #expect(srvFail.failureKind == .serverError)

        // 5. Invalid device authentication (401)
        let authFailTransport = ScriptedTransport { req in
            if req.url?.path == "/health/ready" {
                return HTTPResponse(statusCode: 200, body: Data(#"{"ok":true,"db":"ok","version":"2.7.0"}"#.utf8))
            }
            return HTTPResponse(statusCode: 401, body: Data(#"{"error":"unauthorized"}"#.utf8))
        }
        let authFail = await SelfHostedAPIClient(baseURL: baseURL, transport: authFailTransport, tokenProvider: StaticToken()).verifyConnectionAndReadiness()
        #expect(authFail.isSuccess == false)
        #expect(authFail.failureKind == .authenticationInvalid)
    }

    @Test("v2.7.1 Build 30: Immutable legacy Site identity across rename/former-name reuse, archive/restore, operational fallback & explicitRestore wire guard")
    func build30ImmutableHistoricalSiteAndArchivedEnforcement() throws {
        var db = DatabaseSnapshot()
        let t0 = makeVNDate(2026, 12, 26, 10, 0)
        let siteA = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: t0)
        #expect(siteA.isLegacyDefault == true)
        let siteB = try AttendanceService.findOrCreateSite(in: &db, name: "Khu B", now: t0)

        let workerA = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1990, siteId: siteA.id, now: t0).worker
        let eqA = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL04", siteId: siteA.id, now: t0)

        // Add one explicitly scoped session (Dec 24: 4h = 100k) and one legacy nil-site session (Dec 23: 5h = 125k)
        _ = try AttendanceService.upsertStructuredSession(
            in: &db, sessionId: nil, workerId: workerA.id, workDate: WorkDate(year: 2026, month: 12, day: 24),
            startMinute: 450, endMinute: 690, equipmentId: eqA.id, siteId: siteA.id, now: t0
        )
        let legacySession = AttendanceSession(
            workerId: workerA.id,
            workDate: WorkDate(year: 2026, month: 12, day: 23),
            startMinute: 480,
            endMinute: 780,
            state: .completed,
            equipmentId: eqA.id,
            siteId: nil,
            source: .xlsxImport,
            createdAt: t0,
            updatedAt: t0,
            revision: 1
        )
        db.sessions.append(legacySession)

        let cycleStart = WorkDate(year: 2026, month: 12, day: 20)
        let baseline = PayrollEngine.weeklyPayroll(
            worker: workerA, weekStart: cycleStart, sessions: db.sessions, payments: db.payments,
            rules: db.payrollRules, siteId: siteA.id, legacyDefaultSiteId: AttendanceService.canonicalLegacyDefaultSiteId(in: db.sites)
        )
        #expect(baseline.scopedWageVND == 225_000)

        // Rename Trịnh Xá -> Trịnh Xá 1 and create brand-new Site named Trịnh Xá
        let renamedA = try AttendanceService.renameSite(in: &db, siteId: siteA.id, newName: "Trịnh Xá 1", now: t0)
        #expect(renamedA.isLegacyDefault == true)
        let newTrinhXa = try AttendanceService.findOrCreateSite(in: &db, name: "Trịnh Xá", now: t0)
        #expect(newTrinhXa.id != siteA.id)
        #expect(newTrinhXa.isLegacyDefault != true)

        let legacyId = AttendanceService.canonicalLegacyDefaultSiteId(in: db.sites)
        #expect(legacyId == siteA.id)

        let afterRenameA = PayrollEngine.weeklyPayroll(
            worker: workerA, weekStart: cycleStart, sessions: db.sessions, payments: db.payments,
            rules: db.payrollRules, siteId: siteA.id, legacyDefaultSiteId: legacyId
        )
        #expect(afterRenameA.scopedWageVND == 225_000)

        let newSitePayroll = PayrollEngine.weeklyPayroll(
            worker: workerA, weekStart: cycleStart, sessions: db.sessions, payments: db.payments,
            rules: db.payrollRules, siteId: newTrinhXa.id, legacyDefaultSiteId: legacyId
        )
        #expect(newSitePayroll.scopedWageVND == 0)

        // Deletion safeguard detects legacy refs on renamed Site A while allowing empty new Trịnh Xá delete
        #expect(AttendanceService.siteUsageStats(for: siteA.id, in: db).canDeleteEmpty == false)
        #expect(AttendanceService.siteUsageStats(for: newTrinhXa.id, in: db).canDeleteEmpty == true)

        // Archive legacy Site A -> ensureOperationalSite rejects nil siteId too, and restoreSite emits explicitSiteRestore
        _ = try AttendanceService.archiveSite(in: &db, siteId: siteA.id, now: t0)
        #expect(throws: Error.self) {
            try AttendanceService.ensureOperationalSite(nil, in: db)
        }
        #expect(AttendanceService.canonicalLegacyDefaultSiteId(in: db.sites) == siteA.id)

        _ = try AttendanceService.restoreSite(in: &db, siteId: siteA.id, now: t0)
        let batch = SelfHostedSyncEngine.prepareSyncBatch(from: db, deviceId: "dev-b30")
        let siteOp = batch.operations.first(where: { $0.entity == .workSite && $0.entityId == siteA.id })
        #expect(siteOp?.payload.workSiteExplicitRestore == true)
        _ = siteB
    }

    @Test("v2.7.1 Build 30: Future-start approval persistence across coalescing, restart, equipment remap, conflict recovery, bulk overrides & Build 28 premature checkout")
    func build30FutureStartApprovalLifecycleUnit() throws {
        let t1555 = makeVNDate(2026, 12, 26, 15, 55)
        let t1556 = makeVNDate(2026, 12, 26, 15, 56)
        let t1600 = makeVNDate(2026, 12, 26, 16, 0)
        let t1605 = makeVNDate(2026, 12, 26, 16, 5)
        let day = WorkDate(year: 2026, month: 12, day: 26)

        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: t1555)
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn A", birthYear: 1990, siteId: site.id, now: t1555).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị B", birthYear: 1992, siteId: site.id, now: t1555).worker
        let w3 = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn C", birthYear: 1988, siteId: site.id, now: t1555).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL01", siteId: site.id, now: t1555)
        let eq2 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL02", siteId: site.id, now: t1555)
        let eq3 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL03", siteId: site.id, now: t1555)

        // 1. Unapproved 16:00 start at 15:55 is rejected
        #expect(throws: Error.self) {
            _ = try AttendanceService.startRealTimeSession(
                in: &db, workerId: w1.id, equipmentId: eq1.id, siteId: site.id,
                startTime: t1600, allowFutureStartToday: false, now: t1555
            )
        }

        // 2. Approved 16:00 start at 15:55 binds approval to (2026-12-26, 960)
        let s1 = try AttendanceService.startRealTimeSession(
            in: &db, workerId: w1.id, equipmentId: eq1.id, siteId: site.id,
            startTime: t1600, allowFutureStartToday: true, now: t1555
        )
        let m1 = try #require(db.pendingMutations.first(where: { $0.entity == .session && $0.entityId == s1.id }))
        #expect(m1.allowFutureStartToday == true)
        #expect(m1.approvedFutureStartWorkDate == day)
        #expect(m1.approvedFutureStartMinute == 960)

        // 3. Non-material edit coalescing (notes update without re-passing allowFutureStartToday) RETAINS bound approval!
        _ = try AttendanceService.upsertStructuredSession(
            in: &db, sessionId: s1.id, workerId: w1.id, workDate: day,
            startMinute: 960, endMinute: nil, equipmentId: eq1.id, siteId: site.id,
            notes: "Ghi chú thêm", allowFutureStartToday: false, now: t1556
        )
        let m1AfterEdit = try #require(db.pendingMutations.first(where: { $0.entity == .session && $0.entityId == s1.id }))
        #expect(m1AfterEdit.isFutureStartApproved(for: db.sessions.first(where: { $0.id == s1.id })!) == true)

        // 4. Changing start time to ANOTHER future time (16:15 = 975) WITHOUT fresh approval is REJECTED and does NOT reuse 16:00 approval!
        #expect(throws: Error.self) {
            _ = try AttendanceService.upsertStructuredSession(
                in: &db, sessionId: s1.id, workerId: w1.id, workDate: day,
                startMinute: 975, endMinute: nil, equipmentId: eq1.id, siteId: site.id,
                notes: "Đổi giờ chưa duyệt", allowFutureStartToday: false, now: t1556
            )
        }

        // 5. Durable disk persistence & restart retains bound approval verbatim
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-b30-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = LocalDatabaseStore(directoryURL: tmpDir)
        try store.save(db)
        var reloaded = try store.load()
        let batchAfterRestart = SelfHostedSyncEngine.prepareSyncBatch(from: reloaded, deviceId: "dev-b30")
        let s1Op = try #require(batchAfterRestart.operations.first(where: { $0.entity == .session && $0.entityId == s1.id }))
        #expect(s1Op.payload.sessionAllowFutureStartToday == true)

        // 6. Equipment canonical reconciliation / remapping preserves bound approval!
        let serverEq1 = Equipment(id: UUID(), code: "IL01", siteId: site.id, createdAt: t1555, updatedAt: t1555, revision: 1)
        reloaded.equipment.append(serverEq1)
        _ = SelfHostedSyncEngine.reconcileCanonicalEquipment(in: &reloaded, now: t1556)
        let batchAfterRemap = SelfHostedSyncEngine.prepareSyncBatch(from: reloaded, deviceId: "dev-b30")
        let s1OpRemapped = try #require(batchAfterRemap.operations.first(where: { $0.entity == .session && $0.entityId == s1.id }))
        #expect(s1OpRemapped.payload.session?.equipmentId == serverEq1.id)
        #expect(s1OpRemapped.payload.sessionAllowFutureStartToday == true)

        // 7. Minute-boundary clock-skew guard: explicit allowFutureStartToday: true at 16:00:11 (iPhone) STILL persists approval!
        let t160011 = makeVNDate(2026, 12, 26, 16, 0, 11)
        let sBoundary = try AttendanceService.startRealTimeSession(
            in: &db, workerId: w2.id, equipmentId: eq2.id, siteId: site.id,
            startTime: t1600, allowFutureStartToday: true, now: t160011
        )
        let mBoundary = try #require(db.pendingMutations.first(where: { $0.entity == .session && $0.entityId == sBoundary.id }))
        #expect(mBoundary.isFutureStartApproved(for: sBoundary) == true)

        // 8. Bulk check-in with individual start-time override preserves bound approval for overridden worker!
        let bulkRes = AttendanceService.bulkRecordAttendance(
            in: &db,
            workerIds: [w3.id],
            workDate: day,
            equipmentByWorker: [w3.id: eq3.id],
            siteId: site.id,
            startMinute: 900,
            useCurrentTimeForStart: false,
            endMinute: nil,
            startMinuteByWorker: [w3.id: 960],
            allowFutureStartToday: true,
            now: t1555
        )
        #expect(bulkRes.succeededWorkerIds == [w3.id])
        let s3 = try #require(db.sessions.first(where: { $0.workerId == w3.id && !$0.isDeleted }))
        let m3 = try #require(db.pendingMutations.first(where: { $0.entity == .session && $0.entityId == s3.id }))
        #expect(m3.isFutureStartApproved(for: s3) == true)

        // 9. Premature checkout before 16:00 (Build 28) remains unconditionally blocked
        #expect(throws: Error.self) {
            _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: s1.id, endTime: makeVNDate(2026, 12, 26, 16, 0), now: t1556)
        }

        // 10. Safe auto-revalidation unlocks an exclusively-expired future-start conflict after 16:00,
        //     while NEVER touching unrelated revision, custody, Site, or payment conflicts!
        var conflictDB = db
        let expiredConflict = SyncConflict(
            entity: .session,
            entityId: s1.id,
            workerId: w1.id,
            workDate: day,
            conflictKind: .rejectedLocalCreation,
            serverRevision: 0,
            title: "Bản ghi bị từ chối (Phiên chấm công): Giờ vào không được lớn hơn giờ hiện tại (15:58)",
            localDescription: "26/12: 16h – Đang làm",
            remoteDescription: "(Không có bản ghi tương ứng trên máy chủ)",
            localPayloadJSON: "{}",
            remotePayloadJSON: "",
            detectedAt: t1555
        )
        let unrelatedPaymentConflict = SyncConflict(
            entity: .payment,
            entityId: UUID(),
            workerId: w1.id,
            workDate: day,
            conflictKind: .businessRuleCrossRecord,
            serverRevision: 0,
            title: "Xung đột quy tắc (Thanh toán lương): Số tiền còn phải trả trên máy chủ đã thay đổi",
            localDescription: "100.000đ",
            remoteDescription: "50.000đ",
            localPayloadJSON: "{}",
            remotePayloadJSON: "{\"payment\":{}}",
            detectedAt: t1555
        )
        conflictDB.conflicts = [expiredConflict, unrelatedPaymentConflict]
        let recoveredCount = SelfHostedSyncEngine.revalidateExpiredFutureStartConflicts(in: &conflictDB, now: t1605)
        #expect(recoveredCount == 1)
        #expect(conflictDB.conflicts.count == 1)
        #expect(conflictDB.conflicts[0].id == unrelatedPaymentConflict.id)
    }

    @Test("v2.7.1 Build 30 Live HTTP E2E (when IL_LIVE_BUILD30_SERVER_URL is set): All 10 future-start regression cases with actual Swift payloads against real Fastify+SQLite")
    func build30LiveHTTPAll10FutureStartCases() async throws {
        guard let urlStr = ProcessInfo.processInfo.environment["IL_LIVE_BUILD30_SERVER_URL"],
              let token = ProcessInfo.processInfo.environment["IL_LIVE_BUILD30_TOKEN"],
              let controlURLStr = ProcessInfo.processInfo.environment["IL_LIVE_BUILD30_CONTROL_URL"],
              let baseURL = URL(string: urlStr),
              let controlURL = URL(string: controlURLStr) else {
            return
        }

        struct EnvTokenProvider: BearerTokenProvider {
            let token: String
            func currentBearerToken() async throws -> String { token }
        }

        func setServerClock(_ iso: String) async throws {
            var req = URLRequest(url: controlURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data(#"{"now":"\#(iso)"}"#.utf8)
            let (_, resp) = try await URLSession.shared.data(for: req)
            #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        }

        let api = SelfHostedAPIClient(baseURL: baseURL, tokenProvider: EnvTokenProvider(token: token))
        let engine = SelfHostedSyncEngine(api: api)

        let day = WorkDate(year: 2026, month: 12, day: 26)
        let t1555 = makeVNDate(2026, 12, 26, 15, 55)
        let t1556 = makeVNDate(2026, 12, 26, 15, 56)
        let t1600 = makeVNDate(2026, 12, 26, 16, 0)
        let t1605 = makeVNDate(2026, 12, 26, 16, 5)
        try await setServerClock("2026-12-26T15:55:00+07:00")

        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: t1555)
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn Một", birthYear: 1990, siteId: site.id, now: t1555).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị Hai", birthYear: 1991, siteId: site.id, now: t1555).worker
        let w3 = try AttendanceService.createWorker(in: &db, fullName: "Lê Văn Ba", birthYear: 1992, siteId: site.id, now: t1555).worker
        let w4 = try AttendanceService.createWorker(in: &db, fullName: "Phạm Thị Bốn", birthYear: 1993, siteId: site.id, now: t1555).worker
        let w5 = try AttendanceService.createWorker(in: &db, fullName: "Hoàng Văn Năm", birthYear: 1994, siteId: site.id, now: t1555).worker
        let w6 = try AttendanceService.createWorker(in: &db, fullName: "Vũ Thị Sáu", birthYear: 1995, siteId: site.id, now: t1555).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL01", siteId: site.id, now: t1555)
        let eq2 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL02", siteId: site.id, now: t1555)
        let eq3 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL03", siteId: site.id, now: t1555)
        let eq4 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL04", siteId: site.id, now: t1555)
        let eq5 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL05", siteId: site.id, now: t1555)
        let eq6 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL06", siteId: site.id, now: t1555)

        // Seed base entities first
        let seedOut = try await engine.synchronize(db: &db, deviceId: "ios-b30", now: t1555)
        #expect(seedOut.conflictsDetected == 0)

        // CASE 1: At 15:55, approve 16:00 start (single check-in) and immediately synchronize -> SUCCEEDS with 0 conflicts!
        let s1 = try AttendanceService.startRealTimeSession(
            in: &db, workerId: w1.id, equipmentId: eq1.id, siteId: site.id,
            startTime: t1600, allowFutureStartToday: true, now: t1555
        )
        let out1 = try await engine.synchronize(db: &db, deviceId: "ios-b30", now: t1555)
        #expect(out1.conflictsDetected == 0)
        #expect(out1.pushedApplied >= 2)
        #expect(db.conflicts.isEmpty)

        // CASE 2: At 15:55, submit same future start WITHOUT approval directly via Swift wire payload -> REJECTED by server!
        let unapprovedSess = AttendanceSession(
            workerId: w2.id, workDate: day, startMinute: 960, endMinute: nil,
            state: .active, equipmentId: eq2.id, siteId: site.id, source: .iosApp,
            createdAt: t1555, updatedAt: t1555, revision: 1
        )
        let unapprovedResp = try await api.push(SyncPushRequest(deviceId: "ios-b30", operations: [
            SyncPushOperation(operationId: UUID(), entity: .session, entityId: unapprovedSess.id, baseRevision: 0, payload: WireEntityPayload(session: unapprovedSess))
        ]))
        #expect(unapprovedResp.results[0].status == .conflict)
        #expect(unapprovedResp.results[0].reason?.contains("Giờ vào không được lớn hơn giờ hiện tại") == true)

        // CASE 3: Approve while offline (Thêm phiên mới via upsertStructuredSession), persist to disk, restart, sync BEFORE 16:00 -> SUCCEEDS!
        let s3Arr = try AttendanceService.upsertStructuredSession(
            in: &db, sessionId: nil, workerId: w2.id, workDate: day,
            startMinute: 960, endMinute: nil, equipmentId: eq2.id, siteId: site.id,
            allowFutureStartToday: true, now: t1555
        )
        let s3 = s3Arr[0]
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("il-live-b30-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = LocalDatabaseStore(directoryURL: tmpDir)
        try store.save(db)
        var restartedDB = try store.load()

        // CASE 4: Perform legitimate non-material update (notes) on s3 before initial sync -> approval RETAINED & syncs cleanly before 16:00!
        _ = try AttendanceService.upsertStructuredSession(
            in: &restartedDB, sessionId: s3.id, workerId: w2.id, workDate: day,
            startMinute: 960, endMinute: nil, equipmentId: eq2.id, siteId: site.id,
            notes: "Ghi chú sau khi tạo", allowFutureStartToday: false, now: t1556
        )
        let out34 = try await engine.synchronize(db: &restartedDB, deviceId: "ios-b30", now: t1556)
        #expect(out34.conflictsDetected == 0)
        #expect(restartedDB.conflicts.isEmpty)
        db = restartedDB

        // CASE 5: Bulk check-in with individual start-time override + offline duplicate equipment reconciliation before 16:00 -> SUCCEEDS!
        // Create a local duplicate UUID for IL03 (already exists on server as eq3) and check in w3 at 16:00 via bulk override
        let dupEq3 = Equipment(id: UUID(), code: "il03", siteId: site.id, createdAt: t1556, updatedAt: t1556, revision: 1)
        db.equipment.append(dupEq3)
        db.pendingMutations.append(PendingMutation(entity: .equipment, entityId: dupEq3.id, baseRevision: 0, localUpdatedAt: t1556))
        let bulkOut = AttendanceService.bulkRecordAttendance(
            in: &db, workerIds: [w3.id], workDate: day, equipmentByWorker: [w3.id: dupEq3.id],
            siteId: site.id, startMinute: 900, useCurrentTimeForStart: false, endMinute: nil,
            startMinuteByWorker: [w3.id: 960], allowFutureStartToday: true, now: t1556
        )
        #expect(bulkOut.succeededWorkerIds == [w3.id])
        // Pass 1 remaps dupEq3 -> eq3; Pass 2 pushes remapped session WITH retained approval!
        _ = try await engine.synchronize(db: &db, deviceId: "ios-b30", now: t1556)
        let out5Pass2 = try await engine.synchronize(db: &db, deviceId: "ios-b30", now: t1556)
        #expect(out5Pass2.conflictsDetected == 0)
        #expect(db.conflicts.isEmpty)
        let syncedS3 = try #require(db.sessions.first(where: { $0.workerId == w3.id && !$0.isDeleted }))
        #expect(syncedS3.equipmentId == eq3.id)

        // CASE 6: Interrupt sync (push succeeds on server, client retries same batch) before 16:00 -> idempotent, zero duplicates, zero approval loss!
        let s4 = try AttendanceService.startRealTimeSession(
            in: &db, workerId: w4.id, equipmentId: eq4.id, siteId: site.id,
            startTime: t1600, allowFutureStartToday: true, now: t1556
        )
        let batchBeforeInterrupt = SelfHostedSyncEngine.prepareSyncBatch(from: db, deviceId: "ios-b30")
        let firstPush = try await api.push(SyncPushRequest(deviceId: "ios-b30", operations: batchBeforeInterrupt.operations))
        #expect(firstPush.results.allSatisfy { $0.status == .applied })
        // Simulate lost HTTP response: client still has pendingMutations untouched and syncs again!
        let retryOut = try await engine.synchronize(db: &db, deviceId: "ios-b30", now: t1556)
        #expect(retryOut.conflictsDetected == 0)
        #expect(retryOut.pushedDuplicates >= 2)
        #expect(db.sessions.filter { $0.workerId == w4.id && !$0.isDeleted }.count == 1)
        #expect(db.equipmentAssignments.filter { $0.sessionId == s4.id && $0.deletedAt == nil }.count == 1)

        // CASE 9: Change approved start time (16:00) to another future time (16:15 = 975) WITHOUT fresh approval -> REJECTED both locally and on server!
        #expect(throws: Error.self) {
            _ = try AttendanceService.upsertStructuredSession(
                in: &db, sessionId: s4.id, workerId: w4.id, workDate: day,
                startMinute: 975, endMinute: nil, equipmentId: eq4.id, siteId: site.id,
                allowFutureStartToday: false, now: t1556
            )
        }
        var tamperedS4 = try #require(db.sessions.first(where: { $0.id == s4.id }))
        tamperedS4.startMinute = 975
        tamperedS4.revision += 1
        let tamperedResp = try await api.push(SyncPushRequest(deviceId: "ios-b30", operations: [
            SyncPushOperation(operationId: UUID(), entity: .session, entityId: tamperedS4.id, baseRevision: s4.revision, payload: WireEntityPayload(session: tamperedS4))
        ]))
        #expect(tamperedResp.results[0].status == .conflict)

        // CASE 10: Attempt premature checkout before 16:00 -> Build 28 safeguards reject both locally and on server!
        #expect(throws: Error.self) {
            _ = try AttendanceService.endRealTimeSession(in: &db, sessionId: s1.id, endTime: t1600, now: t1556)
        }
        var prematureS1 = try #require(db.sessions.first(where: { $0.id == s1.id }))
        prematureS1.state = .completed
        prematureS1.endMinute = 975
        prematureS1.revision += 1
        let prematureResp = try await api.push(SyncPushRequest(deviceId: "ios-b30", operations: [
            SyncPushOperation(operationId: UUID(), entity: .session, entityId: prematureS1.id, baseRevision: s1.revision, payload: WireEntityPayload(session: prematureS1, sessionAllowFutureStartToday: true))
        ]))
        #expect(prematureResp.results[0].status == .conflict)
        #expect(prematureResp.results[0].reason?.contains("Không thể ra ca trước giờ vào") == true)

        // CASE 8: Reproduce owner's exact incident (unapproved/clock-skewed 16:00 rejected at 15:58 -> auto-recovers after 16:00 WITHOUT manual Thử đồng bộ lại!)
        let sIncident = try AttendanceService.startRealTimeSession(
            in: &db, workerId: w5.id, equipmentId: eq5.id, siteId: site.id,
            startTime: t1600, allowFutureStartToday: true, now: t1556
        )
        // Simulate legacy Build 29 state where approval flag had been dropped before 15:58 push
        if let mIdx = db.pendingMutations.firstIndex(where: { $0.entity == .session && $0.entityId == sIncident.id }) {
            db.pendingMutations[mIdx].allowFutureStartToday = nil
            db.pendingMutations[mIdx].approvedFutureStartWorkDate = nil
            db.pendingMutations[mIdx].approvedFutureStartMinute = nil
        }
        let failAt1556 = try await engine.synchronize(db: &db, deviceId: "ios-b30", now: t1556)
        #expect(failAt1556.conflictsDetected == 1)
        #expect(db.conflicts.count == 1)

        // Advance server & client clock to 16:05 -> automatic sync revalidates expired future-start conflict & commits WITHOUT tapping Thử đồng bộ lại!
        try await setServerClock("2026-12-26T16:05:00+07:00")
        let autoRecovered = try await engine.synchronize(db: &db, deviceId: "ios-b30", now: t1605)
        #expect(autoRecovered.conflictsDetected == 0)
        #expect(autoRecovered.pushedApplied >= 2)
        #expect(db.conflicts.isEmpty)

        // CASE 7: Normal check-in & sync after 16:00 converges cleanly
        _ = try AttendanceService.startRealTimeSession(
            in: &db, workerId: w6.id, equipmentId: eq6.id, siteId: site.id,
            startTime: t1600, allowFutureStartToday: false, now: t1605
        )
        let outAfter16 = try await engine.synchronize(db: &db, deviceId: "ios-b30", now: t1605)
        #expect(outAfter16.conflictsDetected == 0)
        #expect(db.conflicts.isEmpty)
        #expect(db.pendingMutations.isEmpty)
    }

    @Test("v2.7.2 Build 31: Unified Vào ca workflow (1-worker, multi-worker, nested worker profile creation without premature attendance, mixed normal + future-start, partial failure isolation & Ra ca checkout)")
    func build31UnifiedCheckInAndCheckOutWorkflow() throws {
        let day = WorkDate(year: 2026, month: 12, day: 26)
        let t1555 = makeVNDate(2026, 12, 26, 15, 55)
        let t1630 = makeVNDate(2026, 12, 26, 16, 30)

        var db = DatabaseSnapshot()
        let site = AttendanceService.ensureDefaultSite(in: &db, preferredName: "Trịnh Xá", now: t1555)
        let w1 = try AttendanceService.createWorker(in: &db, fullName: "Nguyễn Văn An", birthYear: 1990, siteId: site.id, now: t1555).worker
        let w2 = try AttendanceService.createWorker(in: &db, fullName: "Trần Thị Bình", birthYear: 1992, siteId: site.id, now: t1555).worker
        let eq1 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL01", siteId: site.id, now: t1555)
        let eq2 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL02", siteId: site.id, now: t1555)
        let eq3 = try AttendanceService.findOrCreateEquipment(in: &db, code: "IL03", siteId: site.id, now: t1555)

        // 1. Nested worker creation ("Thêm người"): creates profile ONLY in selected operational Site, zero premature sessions!
        let createdNew = try AttendanceService.createWorker(
            in: &db, fullName: "Lê Văn Mới", birthYear: 1995, siteId: site.id, now: t1555
        ).worker
        #expect(createdNew.siteId == site.id)
        #expect(db.sessions.isEmpty)

        // 2. Single-worker check-in via unified bulkRecordAttendance (1 selected worker)
        let oneRes = AttendanceService.bulkRecordAttendance(
            in: &db, workerIds: [w1.id], workDate: day,
            equipmentByWorker: [w1.id: eq1.id], siteId: site.id,
            startMinute: 930, endMinute: nil, allowFutureStartToday: false, now: t1555
        )
        #expect(oneRes.succeededWorkerIds == [w1.id])
        #expect(oneRes.failures.isEmpty)

        // 3. Multi-worker mixed normal + future-start check-in (w2 at 15:45 normal, createdNew at 16:00 future override) + partial failure isolation
        //    First verify duplicate equipment fails ONLY the second worker without duplicating the first!
        let dupEqRes = AttendanceService.bulkRecordAttendance(
            in: &db, workerIds: [w2.id, createdNew.id], workDate: day,
            equipmentByWorker: [w2.id: eq2.id, createdNew.id: eq2.id], siteId: site.id,
            startMinute: 945, endMinute: nil,
            startMinuteByWorker: [createdNew.id: 960],
            allowFutureStartToday: true, now: t1555
        )
        #expect(dupEqRes.succeededWorkerIds == [w2.id])
        #expect(dupEqRes.failures.count == 1)
        #expect(dupEqRes.failures[0].0 == createdNew.id)

        // 4. Retry ONLY failed worker (createdNew) with free eq3 & 16:00 future override -> succeeds with bound approval & 0 duplicates!
        let retryNew = AttendanceService.bulkRecordAttendance(
            in: &db, workerIds: [createdNew.id], workDate: day,
            equipmentByWorker: [createdNew.id: eq3.id], siteId: site.id,
            startMinute: 945, endMinute: nil,
            startMinuteByWorker: [createdNew.id: 960],
            allowFutureStartToday: true, now: t1555
        )
        #expect(retryNew.succeededWorkerIds == [createdNew.id])
        #expect(db.sessions.filter { !$0.isDeleted && $0.state == .active }.count == 3)
        let sNew = try #require(db.sessions.first(where: { $0.workerId == createdNew.id && !$0.isDeleted }))
        let mNew = try #require(db.pendingMutations.first(where: { $0.entity == .session && $0.entityId == sNew.id }))
        #expect(mNew.isFutureStartApproved(for: sNew) == true)

        // 5. Unified Ra ca checkout supports single OR multiple selected workers & returns equipment immediately
        let outRes = AttendanceService.bulkCheckOut(
            in: &db, workerIds: [w1.id, createdNew.id], operationalDate: day,
            endTime: t1630, now: t1630
        )
        #expect(Set(outRes.succeededWorkerIds) == Set([w1.id, createdNew.id]))
        #expect(db.sessions.filter { !$0.isDeleted && $0.state == .active }.count == 1)
        #expect(db.equipmentAssignments.filter { $0.isActiveCustody }.count == 1)
    }

    private func makeVNDate(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int, _ sec: Int = 0) -> Date {
        var c = DateComponents()
        c.year = y; c.month = m; c.day = d; c.hour = h; c.minute = min; c.second = sec
        return Calendar.vietnam.date(from: c)!
    }
}
