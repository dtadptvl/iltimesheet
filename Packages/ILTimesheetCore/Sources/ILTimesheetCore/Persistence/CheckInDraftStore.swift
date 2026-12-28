import Foundation

/// Preserves an unfinished nested `Thêm người` form inside `Vào ca` across crashes/force-kills.
public struct NestedNewWorkerDraft: Codable, Sendable, Equatable {
    public var isOpen: Bool
    public var fullName: String
    public var identifierText: String
    public var notes: String
    public var equipmentId: UUID?
    public var useCustomTime: Bool
    public var customStartMinute: Int?
    public var customEndMinute: Int?
    public var customIsActive: Bool

    public init(
        isOpen: Bool = false,
        fullName: String = "",
        identifierText: String = "",
        notes: String = "",
        equipmentId: UUID? = nil,
        useCustomTime: Bool = false,
        customStartMinute: Int? = nil,
        customEndMinute: Int? = nil,
        customIsActive: Bool = true
    ) {
        self.isOpen = isOpen
        self.fullName = fullName
        self.identifierText = identifierText
        self.notes = notes
        self.equipmentId = equipmentId
        self.useCustomTime = useCustomTime
        self.customStartMinute = customStartMinute
        self.customEndMinute = customEndMinute
        self.customIsActive = customIsActive
    }

    public var hasContent: Bool {
        !fullName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !identifierText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        equipmentId != nil ||
        useCustomTime
    }
}

/// Preserves an unfinished custom equipment search/creation input inside `Vào ca`.
public struct NestedEquipmentDraft: Codable, Sendable, Equatable {
    public var targetWorkerId: UUID?
    public var searchText: String
    public var customCodeInput: String
    public var isCustomCodeExpanded: Bool

    public init(
        targetWorkerId: UUID? = nil,
        searchText: String = "",
        customCodeInput: String = "",
        isCustomCodeExpanded: Bool = false
    ) {
        self.targetWorkerId = targetWorkerId
        self.searchText = searchText
        self.customCodeInput = customCodeInput
        self.isCustomCodeExpanded = isCustomCodeExpanded
    }

    public var hasContent: Bool {
        !customCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Exact submitted check-in intent whose outcome is not yet confirmed (e.g. interrupted mid-submission
/// or pending offline sync). Preserves original operation/entity IDs across restarts so retries
/// NEVER generate duplicate sessions or custody records.
public struct UnresolvedCheckInSubmission: Codable, Sendable, Equatable, Identifiable {
    public let workerId: UUID
    public let workerLabel: String
    public let sessionId: UUID
    public let assignmentId: UUID?
    public let sessionOperationId: UUID
    public let assignmentOperationId: UUID?
    public let workDate: WorkDate
    public let startMinute: Int
    public let endMinute: Int?
    public let equipmentId: UUID?
    public let siteId: UUID?
    public let approvedFutureStartToday: Bool
    public let submittedAt: Date

    public var id: UUID { workerId }

    public init(
        workerId: UUID,
        workerLabel: String,
        sessionId: UUID,
        assignmentId: UUID?,
        sessionOperationId: UUID,
        assignmentOperationId: UUID?,
        workDate: WorkDate,
        startMinute: Int,
        endMinute: Int?,
        equipmentId: UUID?,
        siteId: UUID?,
        approvedFutureStartToday: Bool,
        submittedAt: Date = Date()
    ) {
        self.workerId = workerId
        self.workerLabel = workerLabel
        self.sessionId = sessionId
        self.assignmentId = assignmentId
        self.sessionOperationId = sessionOperationId
        self.assignmentOperationId = assignmentOperationId
        self.workDate = workDate
        self.startMinute = startMinute
        self.endMinute = endMinute
        self.equipmentId = equipmentId
        self.siteId = siteId
        self.approvedFutureStartToday = approvedFutureStartToday
        self.submittedAt = submittedAt
    }
}

/// Complete durable check-in draft persisted locally per Site so unfinished `Vào ca` work
/// survives app crash, force-kill, restart, accidental dismissal, and backgrounding.
public struct CheckInDraft: Codable, Sendable, Equatable, Identifiable {
    public var draftId: UUID
    public var siteId: UUID?
    public var workDate: WorkDate
    public var selectedWorkerIds: [UUID]
    public var equipmentByWorkerId: [UUID: UUID]
    public var sharedStartMinute: Int
    public var useCurrentTimeForStart: Bool
    public var sharedEndMinute: Int?
    public var didManuallyEditStart: Bool
    public var didManuallyEditEnd: Bool
    public var customStartOverrides: [UUID: Int]
    /// Encodes per-worker end override: `nil` inside dictionary value means explicitly active (`Đang làm`),
    /// whereas absence of key means inherit `sharedEndMinute`.
    public var customEndOverrideKeys: [UUID]
    public var customEndOverrideMinutes: [UUID: Int]
    public var recentlyCreatedWorkerIds: [UUID]
    public var workerSearchQuery: String
    public var nestedNewWorker: NestedNewWorkerDraft
    public var nestedEquipment: NestedEquipmentDraft
    public var approvedFutureStartWorkerIds: [UUID]
    public var unresolvedSubmissions: [UnresolvedCheckInSubmission]
    public var validationMessage: String?
    public var createdAt: Date
    public var updatedAt: Date

    public var id: UUID { draftId }

    public init(
        draftId: UUID = UUID(),
        siteId: UUID?,
        workDate: WorkDate,
        selectedWorkerIds: [UUID] = [],
        equipmentByWorkerId: [UUID: UUID] = [:],
        sharedStartMinute: Int = 7 * 60 + 30,
        useCurrentTimeForStart: Bool = false,
        sharedEndMinute: Int? = nil,
        didManuallyEditStart: Bool = false,
        didManuallyEditEnd: Bool = false,
        customStartOverrides: [UUID: Int] = [:],
        customEndOverrideKeys: [UUID] = [],
        customEndOverrideMinutes: [UUID: Int] = [:],
        recentlyCreatedWorkerIds: [UUID] = [],
        workerSearchQuery: String = "",
        nestedNewWorker: NestedNewWorkerDraft = NestedNewWorkerDraft(),
        nestedEquipment: NestedEquipmentDraft = NestedEquipmentDraft(),
        approvedFutureStartWorkerIds: [UUID] = [],
        unresolvedSubmissions: [UnresolvedCheckInSubmission] = [],
        validationMessage: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.draftId = draftId
        self.siteId = siteId
        self.workDate = workDate
        self.selectedWorkerIds = selectedWorkerIds
        self.equipmentByWorkerId = equipmentByWorkerId
        self.sharedStartMinute = sharedStartMinute
        self.useCurrentTimeForStart = useCurrentTimeForStart
        self.sharedEndMinute = sharedEndMinute
        self.didManuallyEditStart = didManuallyEditStart
        self.didManuallyEditEnd = didManuallyEditEnd
        self.customStartOverrides = customStartOverrides
        self.customEndOverrideKeys = customEndOverrideKeys
        self.customEndOverrideMinutes = customEndOverrideMinutes
        self.recentlyCreatedWorkerIds = recentlyCreatedWorkerIds
        self.workerSearchQuery = workerSearchQuery
        self.nestedNewWorker = nestedNewWorker
        self.nestedEquipment = nestedEquipment
        self.approvedFutureStartWorkerIds = approvedFutureStartWorkerIds
        self.unresolvedSubmissions = unresolvedSubmissions
        self.validationMessage = validationMessage
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var assignedEquipmentCount: Int {
        selectedWorkerIds.filter { equipmentByWorkerId[$0] != nil }.count
    }

    public var hasUnresolvedSubmissions: Bool {
        !unresolvedSubmissions.isEmpty
    }

    /// True whenever the operator has entered meaningful unfinished work that requires
    /// explicit confirmation before discarding (`Hủy`, swipe, backdrop, Escape).
    public var hasMeaningfulChanges: Bool {
        !selectedWorkerIds.isEmpty ||
        !equipmentByWorkerId.isEmpty ||
        didManuallyEditStart ||
        didManuallyEditEnd ||
        !customStartOverrides.isEmpty ||
        !customEndOverrideKeys.isEmpty ||
        nestedNewWorker.hasContent ||
        nestedEquipment.hasContent ||
        !unresolvedSubmissions.isEmpty
    }

    /// Reconstructs `[UUID: Int?]` matching `BulkShiftCheckInSheet.customEndOverrides`.
    public func decodedCustomEndOverrides() -> [UUID: Int?] {
        var out: [UUID: Int?] = [:]
        for wid in customEndOverrideKeys {
            out[wid] = customEndOverrideMinutes[wid]
        }
        return out
    }

    public mutating func setCustomEndOverrides(_ dict: [UUID: Int?]) {
        customEndOverrideKeys = Array(dict.keys).sorted { $0.uuidString < $1.uuidString }
        var mins: [UUID: Int] = [:]
        for (k, v) in dict {
            if let v { mins[k] = v }
        }
        customEndOverrideMinutes = mins
    }
}

public struct CheckInDraftConflict: Identifiable, Sendable, Equatable {
    public let id: String
    public let workerId: UUID?
    public let message: String

    public init(id: String, workerId: UUID? = nil, message: String) {
        self.id = id
        self.workerId = workerId
        self.message = message
    }
}

public struct CheckInDraftRevalidation: Sendable, Equatable {
    public let isPreviousDayDraft: Bool
    public let requiresHistoricalEndTime: Bool
    public let confirmedSubmittedWorkerIds: [UUID]
    public let conflicts: [CheckInDraftConflict]

    public init(
        isPreviousDayDraft: Bool,
        requiresHistoricalEndTime: Bool,
        confirmedSubmittedWorkerIds: [UUID],
        conflicts: [CheckInDraftConflict]
    ) {
        self.isPreviousDayDraft = isPreviousDayDraft
        self.requiresHistoricalEndTime = requiresHistoricalEndTime
        self.confirmedSubmittedWorkerIds = confirmedSubmittedWorkerIds
        self.conflicts = conflicts
    }
}

/// Durable atomic local persistence for unfinished check-in drafts scoped by local app directory and Site.
/// Never logs personal information or credentials.
public final class CheckInDraftStore: @unchecked Sendable {
    private let directoryURL: URL
    private let fileManager: FileManager
    private let queue = DispatchQueue(label: "com.dtadptvl.iltimesheet.checkindraft.serial")
    private let writeHandler: (@Sendable (Data, URL) throws -> Void)?

    public init(
        directoryURL: URL,
        fileManager: FileManager = .default,
        writeHandler: (@Sendable (Data, URL) throws -> Void)? = nil
    ) {
        self.directoryURL = directoryURL.appendingPathComponent("Drafts", isDirectory: true)
        self.fileManager = fileManager
        self.writeHandler = writeHandler
    }

    public func fileURL(forSiteId siteId: UUID?) -> URL {
        let key = siteId?.uuidString.lowercased() ?? "default"
        return directoryURL.appendingPathComponent("checkin_draft_\(key).json")
    }

    public func save(_ draft: CheckInDraft) throws {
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

    public func load(forSiteId siteId: UUID?) -> CheckInDraft? {
        queue.sync {
            let target = fileURL(forSiteId: siteId)
            guard let data = try? Data(contentsOf: target) else { return nil }
            return try? SelfHostedJSONCodec.makeDecoder().decode(CheckInDraft.self, from: data)
        }
    }

    public func clear(forSiteId siteId: UUID?) throws {
        try queue.sync {
            let target = fileURL(forSiteId: siteId)
            if fileManager.fileExists(atPath: target.path) {
                try fileManager.removeItem(at: target)
            }
        }
    }

    /// Revalidates a restored draft against current authoritative `DatabaseSnapshot` and `now`
    /// WITHOUT silently dropping the operator's selections or creating a stale previous-day active session.
    public static func revalidate(
        draft: CheckInDraft,
        against db: DatabaseSnapshot,
        now: Date = Date()
    ) -> CheckInDraftRevalidation {
        let today = WorkDate(date: now)
        let isPreviousDay = draft.workDate < today
        let endOverrides = draft.decodedCustomEndOverrides()

        // Detect if any selected worker intends `.active` on a previous day
        let hasActiveIntentOnPastDay: Bool = {
            guard isPreviousDay else { return false }
            if draft.selectedWorkerIds.isEmpty {
                return draft.sharedEndMinute == nil
            }
            return draft.selectedWorkerIds.contains { wid in
                let wEnd: Int? = endOverrides.keys.contains(wid) ? (endOverrides[wid] ?? nil) : draft.sharedEndMinute
                return wEnd == nil
            }
        }()

        var confirmedWorkerIds: [UUID] = []
        var conflicts: [CheckInDraftConflict] = []

        if hasActiveIntentOnPastDay {
            conflicts.append(CheckInDraftConflict(
                id: "previous_day_active",
                workerId: nil,
                message: "Bản nháp thuộc ngày \(draft.workDate.displayDDMMYYYY) (ngày trước). Không thể tạo phiên Đang làm cho ngày cũ — hãy chọn giờ ra cụ thể hoặc đổi sang ngày hôm nay."
            ))
        }

        // Reconcile unresolved submissions against durable local DB (prevent duplicate creation after restart)
        let sessionsById = Dictionary(uniqueKeysWithValues: db.sessions.map { ($0.id, $0) })
        let pendingSessionIds = Set(db.pendingMutations.filter { $0.entity == .session }.map(\.entityId))
        for sub in draft.unresolvedSubmissions {
            if let existing = sessionsById[sub.sessionId], !existing.isDeleted {
                // Already durably committed locally (and either synced or in durable outbox)
                if !pendingSessionIds.contains(sub.sessionId) || existing.revision >= 1 {
                    confirmedWorkerIds.append(sub.workerId)
                }
            }
        }

        let workersById = Dictionary(uniqueKeysWithValues: db.workers.map { ($0.id, $0) })
        let eqById = Dictionary(uniqueKeysWithValues: db.equipment.map { ($0.id, $0) })
        let avail = AttendanceService.equipmentAvailability(in: db, siteId: draft.siteId, now: now)
        let occupiedByEqId = Dictionary(uniqueKeysWithValues: avail.occupied.map { ($0.equipment.id, $0) })
        let activeTodayWorkers = Set(
            db.sessions
                .filter { !$0.isDeleted && $0.state == .active && $0.workDate >= today && $0.effectiveShiftDate >= today }
                .map(\.workerId)
        )

        for wid in draft.selectedWorkerIds {
            if confirmedWorkerIds.contains(wid) { continue }
            guard let worker = workersById[wid], !worker.isDeleted else {
                conflicts.append(CheckInDraftConflict(
                    id: "missing_worker_\(wid.uuidString)",
                    workerId: wid,
                    message: "Một nhân công trong bản nháp không còn hoạt động tại Site này."
                ))
                continue
            }
            let wEnd: Int? = endOverrides.keys.contains(wid) ? (endOverrides[wid] ?? nil) : draft.sharedEndMinute
            if wEnd == nil && !isPreviousDay && activeTodayWorkers.contains(wid) {
                conflicts.append(CheckInDraftConflict(
                    id: "already_active_\(wid.uuidString)",
                    workerId: wid,
                    message: "\(worker.fullName) đã có phiên đang làm hôm nay."
                ))
            }
            if let eqId = draft.equipmentByWorkerId[wid] {
                if let eq = eqById[eqId], eq.isDeleted {
                    conflicts.append(CheckInDraftConflict(
                        id: "deleted_eq_\(wid.uuidString)",
                        workerId: wid,
                        message: "Mã máy \(eq.code) gán cho \(worker.fullName) đã bị xóa."
                    ))
                } else if wEnd == nil && !isPreviousDay, let occ = occupiedByEqId[eqId], occ.holder.id != wid {
                    conflicts.append(CheckInDraftConflict(
                        id: "occupied_eq_\(wid.uuidString)",
                        workerId: wid,
                        message: "Mã máy \(occ.equipment.code) (chọn cho \(worker.fullName)) hiện đang được \(occ.holder.fullName) giữ hôm nay."
                    ))
                }
            }
        }

        return CheckInDraftRevalidation(
            isPreviousDayDraft: isPreviousDay,
            requiresHistoricalEndTime: hasActiveIntentOnPastDay,
            confirmedSubmittedWorkerIds: confirmedWorkerIds,
            conflicts: conflicts
        )
    }
}
