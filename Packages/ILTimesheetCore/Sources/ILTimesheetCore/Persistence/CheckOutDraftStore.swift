import Foundation

/// Preserves display & validation context for a selected attendance session inside a `Ra ca` draft
/// so restored or reconciled rows never lose worker/equipment context even if the session changed remotely.
public struct CheckOutDraftSessionContext: Codable, Sendable, Equatable, Identifiable {
    public let sessionId: UUID
    public let workerId: UUID
    public let workerLabel: String
    public let startMinute: Int?
    public let equipmentId: UUID?
    public let equipmentCode: String?
    public let baseRevision: Int

    public var id: UUID { sessionId }

    public init(
        sessionId: UUID,
        workerId: UUID,
        workerLabel: String,
        startMinute: Int?,
        equipmentId: UUID?,
        equipmentCode: String?,
        baseRevision: Int
    ) {
        self.sessionId = sessionId
        self.workerId = workerId
        self.workerLabel = workerLabel
        self.startMinute = startMinute
        self.equipmentId = equipmentId
        self.equipmentCode = equipmentCode
        self.baseRevision = baseRevision
    }
}

/// Exact submitted checkout intent persisted BEFORE mutating `DatabaseSnapshot`.
/// Once a submission attempt begins, `sessionOperationId`, `assignmentOperationId`, and `targetEndMinute`
/// remain strictly frozen across crashes, restarts, and clock advances so retries NEVER regenerate IDs
/// or shift submitted checkout times.
public struct UnresolvedCheckOutSubmission: Codable, Sendable, Equatable, Identifiable {
    public let sessionId: UUID
    public let workerId: UUID
    public let workerLabel: String
    public let assignmentId: UUID?
    public let sessionOperationId: UUID
    public let assignmentOperationId: UUID?
    public let workDate: WorkDate
    public let siteId: UUID?
    public let startMinute: Int?
    public let targetEndMinute: Int
    public let baseRevision: Int
    public let equipmentId: UUID?
    public let equipmentCode: String?
    public let submittedAt: Date

    public var id: UUID { sessionId }

    public init(
        sessionId: UUID,
        workerId: UUID,
        workerLabel: String,
        assignmentId: UUID?,
        sessionOperationId: UUID,
        assignmentOperationId: UUID?,
        workDate: WorkDate,
        siteId: UUID?,
        startMinute: Int?,
        targetEndMinute: Int,
        baseRevision: Int,
        equipmentId: UUID?,
        equipmentCode: String?,
        submittedAt: Date = Date()
    ) {
        self.sessionId = sessionId
        self.workerId = workerId
        self.workerLabel = workerLabel
        self.assignmentId = assignmentId
        self.sessionOperationId = sessionOperationId
        self.assignmentOperationId = assignmentOperationId
        self.workDate = workDate
        self.siteId = siteId
        self.startMinute = startMinute
        self.targetEndMinute = targetEndMinute
        self.baseRevision = baseRevision
        self.equipmentId = equipmentId
        self.equipmentCode = equipmentCode
        self.submittedAt = submittedAt
    }
}

/// Complete durable checkout draft persisted locally per Site (strictly independent of `CheckInDraft`)
/// so unfinished `Ra ca` work survives crashes, force-kills, restarts, backgrounding, and accidental dismissal.
public struct CheckOutDraft: Codable, Sendable, Equatable, Identifiable {
    public var draftId: UUID
    public var workflowType: String
    public var siteId: UUID?
    public var workDate: WorkDate
    /// Identifies the ACTUAL attendance sessions (`AttendanceSession.id`) being completed — never merely worker IDs.
    public var selectedSessionIds: [UUID]
    public var sessionContextBySessionId: [UUID: CheckOutDraftSessionContext]
    public var sharedEndMinute: Int
    public var useCurrentTime: Bool
    public var didManuallyEditSharedEnd: Bool
    /// Individual checkout-time overrides keyed strictly by `sessionId`.
    public var customEndOverridesBySessionId: [UUID: Int]
    public var unresolvedSubmissions: [UnresolvedCheckOutSubmission]
    public var failedMessagesBySessionId: [UUID: String]
    public var validationMessage: String?
    public var createdAt: Date
    public var updatedAt: Date

    public var id: UUID { draftId }

    private enum CodingKeys: String, CodingKey {
        case draftId, workflowType, siteId, workDate
        case selectedSessionIds, sessionContextBySessionId
        case sharedEndMinute, useCurrentTime, didManuallyEditSharedEnd
        case customEndOverridesBySessionId, unresolvedSubmissions
        case failedMessagesBySessionId, validationMessage, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.draftId = try c.decode(UUID.self, forKey: .draftId)
        self.workflowType = try c.decodeIfPresent(String.self, forKey: .workflowType) ?? "checkout"
        self.siteId = try c.decodeIfPresent(UUID.self, forKey: .siteId)
        self.workDate = try c.decode(WorkDate.self, forKey: .workDate)
        self.selectedSessionIds = try c.decodeIfPresent([UUID].self, forKey: .selectedSessionIds) ?? []
        self.sessionContextBySessionId = try c.decodeIfPresent([UUID: CheckOutDraftSessionContext].self, forKey: .sessionContextBySessionId) ?? [:]
        self.sharedEndMinute = try c.decodeIfPresent(Int.self, forKey: .sharedEndMinute) ?? (17 * 60)
        self.useCurrentTime = try c.decodeIfPresent(Bool.self, forKey: .useCurrentTime) ?? false
        self.didManuallyEditSharedEnd = try c.decodeIfPresent(Bool.self, forKey: .didManuallyEditSharedEnd) ?? false
        self.customEndOverridesBySessionId = try c.decodeIfPresent([UUID: Int].self, forKey: .customEndOverridesBySessionId) ?? [:]
        self.unresolvedSubmissions = try c.decodeIfPresent([UnresolvedCheckOutSubmission].self, forKey: .unresolvedSubmissions) ?? []
        self.failedMessagesBySessionId = try c.decodeIfPresent([UUID: String].self, forKey: .failedMessagesBySessionId) ?? [:]
        self.validationMessage = try c.decodeIfPresent(String.self, forKey: .validationMessage)
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public init(
        draftId: UUID = UUID(),
        workflowType: String = "checkout",
        siteId: UUID?,
        workDate: WorkDate,
        selectedSessionIds: [UUID] = [],
        sessionContextBySessionId: [UUID: CheckOutDraftSessionContext] = [:],
        sharedEndMinute: Int = 17 * 60,
        useCurrentTime: Bool = false,
        didManuallyEditSharedEnd: Bool = false,
        customEndOverridesBySessionId: [UUID: Int] = [:],
        unresolvedSubmissions: [UnresolvedCheckOutSubmission] = [],
        failedMessagesBySessionId: [UUID: String] = [:],
        validationMessage: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.draftId = draftId
        self.workflowType = workflowType
        self.siteId = siteId
        self.workDate = workDate
        self.selectedSessionIds = selectedSessionIds
        self.sessionContextBySessionId = sessionContextBySessionId
        self.sharedEndMinute = sharedEndMinute
        self.useCurrentTime = useCurrentTime
        self.didManuallyEditSharedEnd = didManuallyEditSharedEnd
        self.customEndOverridesBySessionId = customEndOverridesBySessionId
        self.unresolvedSubmissions = unresolvedSubmissions
        self.failedMessagesBySessionId = failedMessagesBySessionId
        self.validationMessage = validationMessage
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var hasUnresolvedSubmissions: Bool {
        !unresolvedSubmissions.isEmpty
    }

    /// True whenever the operator has made meaningful unfinished checkout selections or manual time edits.
    /// Automatically initialized default shared checkout time alone is NEVER treated as dirty.
    public var hasMeaningfulChanges: Bool {
        !selectedSessionIds.isEmpty ||
        didManuallyEditSharedEnd ||
        !customEndOverridesBySessionId.isEmpty ||
        !unresolvedSubmissions.isEmpty
    }

    /// Effective count of distinct sessions tracked in this checkout draft (selected + unresolved).
    public var trackedSessionCount: Int {
        Set(selectedSessionIds).union(unresolvedSubmissions.map(\.sessionId)).count
    }

    /// Discards ONLY ordinary unsent checkout work while preserving every `unresolvedSubmissions` entry.
    /// Returns `nil` when nothing unresolved remains (safe to clear file on disk).
    public func discardingOrdinaryWork(now: Date = Date()) -> CheckOutDraft? {
        guard !unresolvedSubmissions.isEmpty else { return nil }
        let unresolvedIds = unresolvedSubmissions.map(\.sessionId)
        let unresolvedSet = Set(unresolvedIds)
        var keptContexts: [UUID: CheckOutDraftSessionContext] = [:]
        var keptOverrides: [UUID: Int] = [:]
        var keptFailures: [UUID: String] = [:]
        for sub in unresolvedSubmissions {
            if let ctx = sessionContextBySessionId[sub.sessionId] {
                keptContexts[sub.sessionId] = ctx
            } else {
                keptContexts[sub.sessionId] = CheckOutDraftSessionContext(
                    sessionId: sub.sessionId,
                    workerId: sub.workerId,
                    workerLabel: sub.workerLabel,
                    startMinute: sub.startMinute,
                    equipmentId: sub.equipmentId,
                    equipmentCode: sub.equipmentCode,
                    baseRevision: sub.baseRevision
                )
            }
            keptOverrides[sub.sessionId] = sub.targetEndMinute
            if let msg = failedMessagesBySessionId[sub.sessionId] {
                keptFailures[sub.sessionId] = msg
            }
        }
        return CheckOutDraft(
            draftId: draftId,
            workflowType: workflowType,
            siteId: siteId,
            workDate: workDate,
            selectedSessionIds: unresolvedIds.filter { unresolvedSet.contains($0) },
            sessionContextBySessionId: keptContexts,
            sharedEndMinute: sharedEndMinute,
            useCurrentTime: false,
            didManuallyEditSharedEnd: false,
            customEndOverridesBySessionId: keptOverrides,
            unresolvedSubmissions: unresolvedSubmissions,
            failedMessagesBySessionId: keptFailures,
            validationMessage: "Đã hủy các lựa chọn chưa gửi. Vẫn giữ \(unresolvedSubmissions.count) thao tác đã gửi chờ đối chiếu.",
            createdAt: createdAt,
            updatedAt: now
        )
    }
}

public enum CheckOutDraftConflictKind: String, Sendable, Equatable {
    case previousDayDraft
    case completedByAnotherDevice
    case sessionDeleted
    case sessionIncompleteRolledOver
    case sessionEditedRemotely
    case workerStartedNewSession
    case equipmentCustodyChanged
    case syncConflict
}

public struct CheckOutDraftConflict: Identifiable, Sendable, Equatable {
    public let id: String
    public let sessionId: UUID?
    public let kind: CheckOutDraftConflictKind
    public let message: String

    public init(id: String, sessionId: UUID? = nil, kind: CheckOutDraftConflictKind, message: String) {
        self.id = id
        self.sessionId = sessionId
        self.kind = kind
        self.message = message
    }
}

public struct CheckOutDraftRevalidation: Sendable, Equatable {
    public let isPreviousDayDraft: Bool
    public let confirmedCompletedSessionIds: [UUID]
    public let externallyCompletedSessionIds: [UUID]
    public let unavailableSessionIds: [UUID]
    public let conflicts: [CheckOutDraftConflict]

    public init(
        isPreviousDayDraft: Bool,
        confirmedCompletedSessionIds: [UUID],
        externallyCompletedSessionIds: [UUID],
        unavailableSessionIds: [UUID],
        conflicts: [CheckOutDraftConflict]
    ) {
        self.isPreviousDayDraft = isPreviousDayDraft
        self.confirmedCompletedSessionIds = confirmedCompletedSessionIds
        self.externallyCompletedSessionIds = externallyCompletedSessionIds
        self.unavailableSessionIds = unavailableSessionIds
        self.conflicts = conflicts
    }
}

/// Durable atomic local persistence for unfinished checkout drafts (`Drafts/checkout_draft_<site>.json`),
/// strictly independent of `CheckInDraftStore` (`Drafts/checkin_draft_<site>.json`).
public final class CheckOutDraftStore: @unchecked Sendable {
    private let directoryURL: URL
    private let fileManager: FileManager
    private let queue = DispatchQueue(label: "com.dtadptvl.iltimesheet.checkoutdraft.serial")
    private let writeHandler: (@Sendable (Data, URL) throws -> Void)?
    private let clearHandler: (@Sendable (URL) throws -> Void)?

    public init(
        directoryURL: URL,
        fileManager: FileManager = .default,
        writeHandler: (@Sendable (Data, URL) throws -> Void)? = nil,
        clearHandler: (@Sendable (URL) throws -> Void)? = nil
    ) {
        self.directoryURL = directoryURL.appendingPathComponent("Drafts", isDirectory: true)
        self.fileManager = fileManager
        self.writeHandler = writeHandler
        self.clearHandler = clearHandler
    }

    public func fileURL(forSiteId siteId: UUID?) -> URL {
        let key = siteId?.uuidString.lowercased() ?? "default"
        return directoryURL.appendingPathComponent("checkout_draft_\(key).json")
    }

    public func save(_ draft: CheckOutDraft) throws {
        try queue.sync {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let target = fileURL(forSiteId: draft.siteId)
            let data = try SelfHostedJSONCodec.makeLocalFastEncoder().encode(draft)
            if let writeHandler {
                try writeHandler(data, target)
            } else {
                try data.write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
    }

    public func load(forSiteId siteId: UUID?) -> CheckOutDraft? {
        queue.sync {
            let target = fileURL(forSiteId: siteId)
            guard let data = try? Data(contentsOf: target) else { return nil }
            return try? SelfHostedJSONCodec.makeDecoder().decode(CheckOutDraft.self, from: data)
        }
    }

    public func clear(forSiteId siteId: UUID?) throws {
        try queue.sync {
            let target = fileURL(forSiteId: siteId)
            if let clearHandler {
                try clearHandler(target)
            } else if fileManager.fileExists(atPath: target.path) {
                try fileManager.removeItem(at: target)
            }
        }
    }

    /// Revalidates a restored checkout draft against authoritative `DatabaseSnapshot` and `now`.
    /// Checks each selected/unresolved entry strictly by `sessionId` — NEVER closing a newer session
    /// started by the same worker and NEVER recreating active sessions on a previous day.
    public static func revalidate(
        draft: CheckOutDraft,
        against db: DatabaseSnapshot,
        now: Date = Date()
    ) -> CheckOutDraftRevalidation {
        let today = WorkDate(date: now)
        let isPreviousDay = draft.workDate < today
        let sessionsById = Dictionary(uniqueKeysWithValues: db.sessions.map { ($0.id, $0) })
        let workersById = Dictionary(uniqueKeysWithValues: db.workers.map { ($0.id, $0) })
        let eqById = Dictionary(uniqueKeysWithValues: db.equipment.map { ($0.id, $0) })
        let pendingSessionMutations = Dictionary(
            db.pendingMutations
                .filter { $0.entity == .session }
                .map { ($0.entityId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let conflictsBySessionId = Dictionary(
            db.conflicts
                .filter { $0.entity == .session }
                .map { ($0.entityId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let unresolvedBySessionId = Dictionary(
            draft.unresolvedSubmissions.map { ($0.sessionId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        var confirmedCompleted: [UUID] = []
        var externallyCompleted: [UUID] = []
        var unavailable: [UUID] = []
        var conflicts: [CheckOutDraftConflict] = []

        if isPreviousDay {
            conflicts.append(CheckOutDraftConflict(
                id: "previous_day_checkout",
                sessionId: nil,
                kind: .previousDayDraft,
                message: "Bản nháp Ra ca thuộc ngày \(draft.workDate.displayDDMMYYYY) (ngày trước). Phiên chưa chốt của ngày cũ đã được chuyển sang Chưa chốt giờ — hãy mở Chi tiết chấm công ngày \(draft.workDate.displayDDMMYYYY) để bổ sung giờ ra thực tế."
            ))
        }

        let orderedIds: [UUID] = {
            var seen = Set<UUID>()
            var result: [UUID] = []
            for sid in draft.selectedSessionIds where seen.insert(sid).inserted {
                result.append(sid)
            }
            for sub in draft.unresolvedSubmissions where seen.insert(sub.sessionId).inserted {
                result.append(sub.sessionId)
            }
            return result
        }()

        for sid in orderedIds {
            let ctx = draft.sessionContextBySessionId[sid]
            let sub = unresolvedBySessionId[sid]
            let workerId = sub?.workerId ?? ctx?.workerId
            let workerName = workerId.flatMap { workersById[$0]?.fullName } ?? sub?.workerLabel ?? ctx?.workerLabel ?? "Nhân công"

            if let syncConflict = conflictsBySessionId[sid] {
                let desc = syncConflict.remoteDescription.isEmpty ? syncConflict.title : syncConflict.remoteDescription
                conflicts.append(CheckOutDraftConflict(
                    id: "sync_conflict_\(sid.uuidString)",
                    sessionId: sid,
                    kind: .syncConflict,
                    message: "\(workerName): \(desc)"
                ))
                continue
            }

            guard let session = sessionsById[sid], !session.isDeleted else {
                unavailable.append(sid)
                conflicts.append(CheckOutDraftConflict(
                    id: "deleted_\(sid.uuidString)",
                    sessionId: sid,
                    kind: .sessionDeleted,
                    message: "Phiên chấm công của \(workerName) đã bị xóa."
                ))
                continue
            }

            let newerActiveForSameWorker = db.sessions.first {
                !$0.isDeleted && $0.workerId == session.workerId && $0.id != sid && $0.state == .active && $0.workDate == draft.workDate
            }

            switch session.state {
            case .completed:
                let endText = session.endMinute.map { MinuteFormatter.formatWallClockVietnamese($0) } ?? "?"
                if let sub {
                    let hasOurPendingMutation = pendingSessionMutations[sid]?.operationId == sub.sessionOperationId
                    let matchesOurSubmittedEnd = session.endMinute == sub.targetEndMinute && session.revision > sub.baseRevision
                    if hasOurPendingMutation || matchesOurSubmittedEnd {
                        confirmedCompleted.append(sid)
                    } else {
                        externallyCompleted.append(sid)
                        let newSessionNote = newerActiveForSameWorker != nil
                            ? " Nhân công hiện đã vào một phiên mới khác (không tự đóng phiên mới)."
                            : ""
                        conflicts.append(CheckOutDraftConflict(
                            id: "completed_by_other_\(sid.uuidString)",
                            sessionId: sid,
                            kind: .completedByAnotherDevice,
                            message: "Phiên của \(workerName) đã được thiết bị khác chốt giờ ra lúc \(endText).\(newSessionNote)"
                        ))
                    }
                } else {
                    externallyCompleted.append(sid)
                    if newerActiveForSameWorker != nil {
                        conflicts.append(CheckOutDraftConflict(
                            id: "worker_new_session_\(sid.uuidString)",
                            sessionId: sid,
                            kind: .workerStartedNewSession,
                            message: "Phiên cũ của \(workerName) đã kết thúc lúc \(endText) và nhân công đã vào phiên mới khác. Phiên mới sẽ không bị tự đóng."
                        ))
                    } else {
                        conflicts.append(CheckOutDraftConflict(
                            id: "already_completed_\(sid.uuidString)",
                            sessionId: sid,
                            kind: .completedByAnotherDevice,
                            message: "Phiên của \(workerName) đã được chốt giờ ra lúc \(endText)."
                        ))
                    }
                }

            case .incomplete:
                unavailable.append(sid)
                conflicts.append(CheckOutDraftConflict(
                    id: "incomplete_\(sid.uuidString)",
                    sessionId: sid,
                    kind: .sessionIncompleteRolledOver,
                    message: "Phiên của \(workerName) đã chuyển sang Chưa chốt giờ (máy đã được tự trả). Hãy bổ sung giờ ra trong Chi tiết chấm công."
                ))

            case .active:
                // Still active — check equipment custody, start time, and revision changes remotely
                let expectedEqId = sub?.equipmentId ?? ctx?.equipmentId
                let activeCustodyEqId = db.equipmentAssignments
                    .first(where: { $0.isActiveCustody && $0.sessionId == sid })?
                    .equipmentId ?? session.equipmentId
                var detectedMaterialEdit = false
                if expectedEqId != session.equipmentId || expectedEqId != activeCustodyEqId {
                    let latestEqCode = activeCustodyEqId.flatMap { eqById[$0]?.code }
                        ?? session.equipmentId.flatMap { eqById[$0]?.code }
                        ?? "chưa gán máy"
                    conflicts.append(CheckOutDraftConflict(
                        id: "eq_changed_\(sid.uuidString)",
                        sessionId: sid,
                        kind: .equipmentCustodyChanged,
                        message: "Mã máy của \(workerName) đã thay đổi (hiện tại: \(latestEqCode))."
                    ))
                    detectedMaterialEdit = true
                }
                let expectedStart = sub?.startMinute ?? ctx?.startMinute
                if let expectedStart, let actualStart = session.startMinute, expectedStart != actualStart {
                    conflicts.append(CheckOutDraftConflict(
                        id: "edited_start_\(sid.uuidString)",
                        sessionId: sid,
                        kind: .sessionEditedRemotely,
                        message: "Giờ vào của \(workerName) đã được chỉnh sang \(MinuteFormatter.formatWallClockVietnamese(actualStart))."
                    ))
                    detectedMaterialEdit = true
                }
                let expectedRevision = sub?.baseRevision ?? ctx?.baseRevision
                if let expectedRevision, expectedRevision > 0, session.revision != expectedRevision, !detectedMaterialEdit {
                    conflicts.append(CheckOutDraftConflict(
                        id: "edited_rev_\(sid.uuidString)",
                        sessionId: sid,
                        kind: .sessionEditedRemotely,
                        message: "Phiên chấm công của \(workerName) đã được chỉnh sửa từ thiết bị khác. Hãy kiểm tra lại trước khi ra ca."
                    ))
                }
            }
        }

        return CheckOutDraftRevalidation(
            isPreviousDayDraft: isPreviousDay,
            confirmedCompletedSessionIds: confirmedCompleted,
            externallyCompletedSessionIds: externallyCompleted,
            unavailableSessionIds: unavailable,
            conflicts: conflicts
        )
    }
}
