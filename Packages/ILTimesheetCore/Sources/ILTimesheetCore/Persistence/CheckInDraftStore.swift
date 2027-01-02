import Foundation

/// Preserves an unfinished nested `Thêm người` form inside `Vào ca` across crashes/force-kills.
/// Supports independent `birthYearText` and `cccdText` fields while transparently decoding legacy
/// drafts that persisted a single combined `identifierText`.
public struct NestedNewWorkerDraft: Codable, Sendable, Equatable {
    public var isOpen: Bool
    public var fullName: String
    public var birthYearText: String
    public var cccdText: String
    public var notes: String
    public var equipmentId: UUID?
    public var useCustomTime: Bool
    public var customStartMinute: Int?
    public var customEndMinute: Int?
    public var customIsActive: Bool

    /// Legacy compatibility bridge when older callers inspect combined identity text.
    public var identifierText: String {
        get {
            let trimmedCccd = cccdText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedCccd.isEmpty { return trimmedCccd }
            return birthYearText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        set {
            let (by, cc) = Self.splitLegacyIdentifierText(newValue)
            self.birthYearText = by
            self.cccdText = cc
        }
    }

    public static func splitLegacyIdentifierText(_ raw: String) -> (birthYearText: String, cccdText: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", "") }
        if trimmed.count == 4, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) {
            return (trimmed, "")
        }
        if trimmed.count == 12, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) {
            return ("", trimmed)
        }
        if trimmed.count <= 4, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) {
            return (trimmed, "")
        }
        return ("", trimmed)
    }

    public init(
        isOpen: Bool = false,
        fullName: String = "",
        birthYearText: String = "",
        cccdText: String = "",
        notes: String = "",
        equipmentId: UUID? = nil,
        useCustomTime: Bool = false,
        customStartMinute: Int? = nil,
        customEndMinute: Int? = nil,
        customIsActive: Bool = true
    ) {
        self.isOpen = isOpen
        self.fullName = fullName
        self.birthYearText = birthYearText
        self.cccdText = cccdText
        self.notes = notes
        self.equipmentId = equipmentId
        self.useCustomTime = useCustomTime
        self.customStartMinute = customStartMinute
        self.customEndMinute = customEndMinute
        self.customIsActive = customIsActive
    }

    /// Legacy initializer for callers/tests constructing drafts with combined `identifierText`.
    public init(
        isOpen: Bool = false,
        fullName: String = "",
        identifierText: String,
        notes: String = "",
        equipmentId: UUID? = nil,
        useCustomTime: Bool = false,
        customStartMinute: Int? = nil,
        customEndMinute: Int? = nil,
        customIsActive: Bool = true
    ) {
        let split = Self.splitLegacyIdentifierText(identifierText)
        self.init(
            isOpen: isOpen,
            fullName: fullName,
            birthYearText: split.birthYearText,
            cccdText: split.cccdText,
            notes: notes,
            equipmentId: equipmentId,
            useCustomTime: useCustomTime,
            customStartMinute: customStartMinute,
            customEndMinute: customEndMinute,
            customIsActive: customIsActive
        )
    }

    private enum CodingKeys: String, CodingKey {
        case isOpen, fullName, birthYearText, cccdText, identifierText, notes, equipmentId, useCustomTime, customStartMinute, customEndMinute, customIsActive
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.isOpen = try c.decodeIfPresent(Bool.self, forKey: .isOpen) ?? false
        self.fullName = try c.decodeIfPresent(String.self, forKey: .fullName) ?? ""
        let decodedBirthYear = try c.decodeIfPresent(String.self, forKey: .birthYearText)
        let decodedCccd = try c.decodeIfPresent(String.self, forKey: .cccdText)
        if decodedBirthYear != nil || decodedCccd != nil {
            self.birthYearText = decodedBirthYear ?? ""
            self.cccdText = decodedCccd ?? ""
        } else {
            let legacy = try c.decodeIfPresent(String.self, forKey: .identifierText) ?? ""
            let split = Self.splitLegacyIdentifierText(legacy)
            self.birthYearText = split.birthYearText
            self.cccdText = split.cccdText
        }
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        self.equipmentId = try c.decodeIfPresent(UUID.self, forKey: .equipmentId)
        self.useCustomTime = try c.decodeIfPresent(Bool.self, forKey: .useCustomTime) ?? false
        self.customStartMinute = try c.decodeIfPresent(Int.self, forKey: .customStartMinute)
        self.customEndMinute = try c.decodeIfPresent(Int.self, forKey: .customEndMinute)
        self.customIsActive = try c.decodeIfPresent(Bool.self, forKey: .customIsActive) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(isOpen, forKey: .isOpen)
        try c.encode(fullName, forKey: .fullName)
        try c.encode(birthYearText, forKey: .birthYearText)
        try c.encode(cccdText, forKey: .cccdText)
        try c.encode(notes, forKey: .notes)
        try c.encodeIfPresent(equipmentId, forKey: .equipmentId)
        try c.encode(useCustomTime, forKey: .useCustomTime)
        try c.encodeIfPresent(customStartMinute, forKey: .customStartMinute)
        try c.encodeIfPresent(customEndMinute, forKey: .customEndMinute)
        try c.encode(customIsActive, forKey: .customIsActive)
    }

    public var hasContent: Bool {
        !fullName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !birthYearText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !cccdText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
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
    public let shift: WorkShift?
    public let shiftWindowStartMinute: Int?
    public let shiftWindowEndMinute: Int?
    public let startMinute: Int
    public let endMinute: Int?
    public let equipmentId: UUID?
    public let siteId: UUID?
    public let approvedFutureStartToday: Bool
    public let submittedAt: Date

    public var id: UUID { workerId }

    private enum CodingKeys: String, CodingKey {
        case workerId, workerLabel, sessionId, assignmentId, sessionOperationId, assignmentOperationId
        case workDate, shift, shiftWindowStartMinute, shiftWindowEndMinute
        case startMinute, endMinute, equipmentId, siteId, approvedFutureStartToday, submittedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.workerId = try c.decode(UUID.self, forKey: .workerId)
        self.workerLabel = try c.decode(String.self, forKey: .workerLabel)
        self.sessionId = try c.decode(UUID.self, forKey: .sessionId)
        self.assignmentId = try c.decodeIfPresent(UUID.self, forKey: .assignmentId)
        self.sessionOperationId = try c.decode(UUID.self, forKey: .sessionOperationId)
        self.assignmentOperationId = try c.decodeIfPresent(UUID.self, forKey: .assignmentOperationId)
        self.workDate = try c.decode(WorkDate.self, forKey: .workDate)
        self.shift = try c.decodeIfPresent(WorkShift.self, forKey: .shift)
        self.shiftWindowStartMinute = try c.decodeIfPresent(Int.self, forKey: .shiftWindowStartMinute)
        self.shiftWindowEndMinute = try c.decodeIfPresent(Int.self, forKey: .shiftWindowEndMinute)
        self.startMinute = try c.decode(Int.self, forKey: .startMinute)
        self.endMinute = try c.decodeIfPresent(Int.self, forKey: .endMinute)
        self.equipmentId = try c.decodeIfPresent(UUID.self, forKey: .equipmentId)
        self.siteId = try c.decodeIfPresent(UUID.self, forKey: .siteId)
        self.approvedFutureStartToday = try c.decodeIfPresent(Bool.self, forKey: .approvedFutureStartToday) ?? false
        self.submittedAt = try c.decode(Date.self, forKey: .submittedAt)
    }

    public init(
        workerId: UUID,
        workerLabel: String,
        sessionId: UUID,
        assignmentId: UUID?,
        sessionOperationId: UUID,
        assignmentOperationId: UUID?,
        workDate: WorkDate,
        shift: WorkShift? = nil,
        shiftWindowStartMinute: Int? = nil,
        shiftWindowEndMinute: Int? = nil,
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
        self.shift = shift
        self.shiftWindowStartMinute = shiftWindowStartMinute
        self.shiftWindowEndMinute = shiftWindowEndMinute
        self.startMinute = startMinute
        self.endMinute = endMinute
        self.equipmentId = equipmentId
        self.siteId = siteId
        self.approvedFutureStartToday = approvedFutureStartToday
        self.submittedAt = submittedAt
    }
}

public enum PendingDraftDirectoryOperationKind: String, Codable, Sendable, Equatable {
    case createWorker
    case createOrRestoreEquipment
}

/// Pre-committed directory registration intent persisted into `CheckInDraftStore` BEFORE mutating
/// `DatabaseSnapshot` so crashes between durable worker/equipment creation (or restoration) and
/// parent draft association recover the exact original identity without duplicates.
public struct PendingDraftDirectoryOperation: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let kind: PendingDraftDirectoryOperationKind
    public let plannedEntityId: UUID
    public let siteId: UUID?
    public let workerFullName: String?
    public let workerBirthYear: Int?
    public let workerCCCD: String?
    public let workerNotes: String?
    public let intendedEquipmentId: UUID?
    public let intendedUseCustomTime: Bool
    public let intendedCustomStartMinute: Int?
    public let intendedCustomEndMinute: Int?
    public let keepAdding: Bool
    public let canonicalEquipmentCode: String?
    public let targetWorkerId: UUID?
    public let targetsNestedNewWorker: Bool
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        kind: PendingDraftDirectoryOperationKind,
        plannedEntityId: UUID = UUID(),
        siteId: UUID?,
        workerFullName: String? = nil,
        workerBirthYear: Int? = nil,
        workerCCCD: String? = nil,
        workerNotes: String? = nil,
        intendedEquipmentId: UUID? = nil,
        intendedUseCustomTime: Bool = false,
        intendedCustomStartMinute: Int? = nil,
        intendedCustomEndMinute: Int? = nil,
        keepAdding: Bool = false,
        canonicalEquipmentCode: String? = nil,
        targetWorkerId: UUID? = nil,
        targetsNestedNewWorker: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.plannedEntityId = plannedEntityId
        self.siteId = siteId
        self.workerFullName = workerFullName
        self.workerBirthYear = workerBirthYear
        self.workerCCCD = workerCCCD
        self.workerNotes = workerNotes
        self.intendedEquipmentId = intendedEquipmentId
        self.intendedUseCustomTime = intendedUseCustomTime
        self.intendedCustomStartMinute = intendedCustomStartMinute
        self.intendedCustomEndMinute = intendedCustomEndMinute
        self.keepAdding = keepAdding
        self.canonicalEquipmentCode = canonicalEquipmentCode
        self.targetWorkerId = targetWorkerId
        self.targetsNestedNewWorker = targetsNestedNewWorker
        self.createdAt = createdAt
    }
}

/// Complete durable check-in draft persisted locally per Site so unfinished `Vào ca` work
/// survives app crash, force-kill, restart, accidental dismissal, and backgrounding.
public struct CheckInDraft: Codable, Sendable, Equatable, Identifiable {
    public var draftId: UUID
    public var siteId: UUID?
    public var workDate: WorkDate
    /// Fixed shift context captured when creating the draft (v2.12.0). `nil` on pre-v2.12.0 drafts.
    public var shift: WorkShift?
    /// Snapshot of configured shift bounds when the draft was started so settings edits never silently reinterpret drafts.
    public var shiftWindowStartMinute: Int?
    public var shiftWindowEndMinute: Int?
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
    public var pendingDirectoryOperations: [PendingDraftDirectoryOperation]
    public var validationMessage: String?
    public var createdAt: Date
    public var updatedAt: Date

    public var id: UUID { draftId }

    private enum CodingKeys: String, CodingKey {
        case draftId, siteId, workDate, shift, shiftWindowStartMinute, shiftWindowEndMinute
        case selectedWorkerIds, equipmentByWorkerId
        case sharedStartMinute, useCurrentTimeForStart, sharedEndMinute
        case didManuallyEditStart, didManuallyEditEnd
        case customStartOverrides, customEndOverrideKeys, customEndOverrideMinutes
        case recentlyCreatedWorkerIds, workerSearchQuery
        case nestedNewWorker, nestedEquipment, approvedFutureStartWorkerIds
        case unresolvedSubmissions, pendingDirectoryOperations
        case validationMessage, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.draftId = try c.decode(UUID.self, forKey: .draftId)
        self.siteId = try c.decodeIfPresent(UUID.self, forKey: .siteId)
        self.workDate = try c.decode(WorkDate.self, forKey: .workDate)
        self.shift = try c.decodeIfPresent(WorkShift.self, forKey: .shift)
        self.shiftWindowStartMinute = try c.decodeIfPresent(Int.self, forKey: .shiftWindowStartMinute)
        self.shiftWindowEndMinute = try c.decodeIfPresent(Int.self, forKey: .shiftWindowEndMinute)
        self.selectedWorkerIds = try c.decodeIfPresent([UUID].self, forKey: .selectedWorkerIds) ?? []
        self.equipmentByWorkerId = try c.decodeIfPresent([UUID: UUID].self, forKey: .equipmentByWorkerId) ?? [:]
        self.sharedStartMinute = try c.decodeIfPresent(Int.self, forKey: .sharedStartMinute) ?? (7 * 60 + 30)
        self.useCurrentTimeForStart = try c.decodeIfPresent(Bool.self, forKey: .useCurrentTimeForStart) ?? false
        self.sharedEndMinute = try c.decodeIfPresent(Int.self, forKey: .sharedEndMinute)
        self.didManuallyEditStart = try c.decodeIfPresent(Bool.self, forKey: .didManuallyEditStart) ?? false
        self.didManuallyEditEnd = try c.decodeIfPresent(Bool.self, forKey: .didManuallyEditEnd) ?? false
        self.customStartOverrides = try c.decodeIfPresent([UUID: Int].self, forKey: .customStartOverrides) ?? [:]
        self.customEndOverrideKeys = try c.decodeIfPresent([UUID].self, forKey: .customEndOverrideKeys) ?? []
        self.customEndOverrideMinutes = try c.decodeIfPresent([UUID: Int].self, forKey: .customEndOverrideMinutes) ?? [:]
        self.recentlyCreatedWorkerIds = try c.decodeIfPresent([UUID].self, forKey: .recentlyCreatedWorkerIds) ?? []
        self.workerSearchQuery = try c.decodeIfPresent(String.self, forKey: .workerSearchQuery) ?? ""
        self.nestedNewWorker = try c.decodeIfPresent(NestedNewWorkerDraft.self, forKey: .nestedNewWorker) ?? NestedNewWorkerDraft()
        self.nestedEquipment = try c.decodeIfPresent(NestedEquipmentDraft.self, forKey: .nestedEquipment) ?? NestedEquipmentDraft()
        self.approvedFutureStartWorkerIds = try c.decodeIfPresent([UUID].self, forKey: .approvedFutureStartWorkerIds) ?? []
        self.unresolvedSubmissions = try c.decodeIfPresent([UnresolvedCheckInSubmission].self, forKey: .unresolvedSubmissions) ?? []
        self.pendingDirectoryOperations = try c.decodeIfPresent([PendingDraftDirectoryOperation].self, forKey: .pendingDirectoryOperations) ?? []
        self.validationMessage = try c.decodeIfPresent(String.self, forKey: .validationMessage)
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public init(
        draftId: UUID = UUID(),
        siteId: UUID?,
        workDate: WorkDate,
        shift: WorkShift? = nil,
        shiftWindowStartMinute: Int? = nil,
        shiftWindowEndMinute: Int? = nil,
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
        pendingDirectoryOperations: [PendingDraftDirectoryOperation] = [],
        validationMessage: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.draftId = draftId
        self.siteId = siteId
        self.workDate = workDate
        self.shift = shift
        self.shiftWindowStartMinute = shiftWindowStartMinute
        self.shiftWindowEndMinute = shiftWindowEndMinute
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
        self.pendingDirectoryOperations = pendingDirectoryOperations
        self.validationMessage = validationMessage
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var assignedEquipmentCount: Int {
        selectedWorkerIds.filter { equipmentByWorkerId[$0] != nil }.count
    }

    public var hasUnresolvedSubmissions: Bool {
        !unresolvedSubmissions.isEmpty || !pendingDirectoryOperations.isEmpty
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
        !unresolvedSubmissions.isEmpty ||
        !pendingDirectoryOperations.isEmpty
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
            if let clearHandler {
                try clearHandler(target)
            } else if fileManager.fileExists(atPath: target.path) {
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

        // Reconcile unresolved submissions against durable local DB (prevent duplicate creation after restart).
        // A durably committed local session is committed whether synced OR awaiting sync in the durable outbox!
        let sessionsById = Dictionary(uniqueKeysWithValues: db.sessions.map { ($0.id, $0) })
        for sub in draft.unresolvedSubmissions {
            if let existing = sessionsById[sub.sessionId], !existing.isDeleted {
                confirmedWorkerIds.append(sub.workerId)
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

        let nowMin = MinuteFormatter.minuteOfDay(from: now)
        let effSharedStart = (draft.workDate == today && draft.useCurrentTimeForStart) ? nowMin : draft.sharedStartMinute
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
            let wStart = draft.customStartOverrides[wid] ?? effSharedStart
            let wEnd: Int? = endOverrides.keys.contains(wid) ? (endOverrides[wid] ?? nil) : draft.sharedEndMinute
            let requiresLiveCustody = !isPreviousDay && draft.workDate == today && (wEnd == nil || (wEnd! > wStart && wEnd! > nowMin))
            if requiresLiveCustody && activeTodayWorkers.contains(wid) {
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
                } else if requiresLiveCustody, let occ = occupiedByEqId[eqId], occ.holder.id != wid {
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
