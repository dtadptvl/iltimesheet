import Foundation

/// Status of an existing equipment item inside the smart check-in equipment picker.
/// Never hides occupied, draft-selected, or archived equipment as "nonexistent".
public enum SmartEquipmentItemState: Sendable, Equatable {
    case selectedForCurrentWorker
    case available
    case selectedInDraftByOther(workerId: UUID, workerName: String, isUnresolved: Bool = false)
    case occupiedToday(holderName: String, sessionId: UUID)
    case archivedRestorable
}

public struct SmartEquipmentMatch: Identifiable, Sendable, Equatable {
    public let equipment: Equipment
    public let state: SmartEquipmentItemState
    public var id: UUID { equipment.id }

    public init(equipment: Equipment, state: SmartEquipmentItemState) {
        self.equipment = equipment
        self.state = state
    }
}

public struct SmartEquipmentCreationSuggestion: Identifiable, Sendable, Equatable {
    public let canonicalCode: String
    public let derivedPrefix: String?
    public var id: String { canonicalCode }

    public var displayTitle: String { "Thêm \(canonicalCode)" }

    public init(canonicalCode: String, derivedPrefix: String? = nil) {
        self.canonicalCode = canonicalCode
        self.derivedPrefix = derivedPrefix
    }
}

public struct SmartEquipmentPickerResult: Sendable, Equatable {
    public let normalizedQuery: String
    public let detectedPrefixes: [String]
    public let matches: [SmartEquipmentMatch]
    public let creationSuggestions: [SmartEquipmentCreationSuggestion]
    public let showCustomCodeAction: Bool
    public let customCodePrefill: String

    public init(
        normalizedQuery: String,
        detectedPrefixes: [String],
        matches: [SmartEquipmentMatch],
        creationSuggestions: [SmartEquipmentCreationSuggestion],
        showCustomCodeAction: Bool = true,
        customCodePrefill: String
    ) {
        self.normalizedQuery = normalizedQuery
        self.detectedPrefixes = detectedPrefixes
        self.matches = matches
        self.creationSuggestions = creationSuggestions
        self.showCustomCodeAction = showCustomCodeAction
        self.customCodePrefill = customCodePrefill
    }
}

/// Pure, Site-scoped smart equipment search, prefix-derivation, and creation engine.
/// Never hardcodes `IL` or `EX` — dynamically learns prefixes from the selected Site's existing codes.
public enum EquipmentSuggestionEngine {
    /// Extracts unique uppercase alphabetic prefixes (optionally retaining a trailing `-` or `_`
    /// when used consistently before digits, e.g. `IL-020` -> `IL-`, `IL43` -> `IL`, `EX12` -> `EX`)
    /// from the selected Site's existing equipment codes, sorted by frequency desc then alphabetically.
    public static func extractSitePrefixes(from siteEquipment: [Equipment]) -> [String] {
        let activeCodes = siteEquipment.filter { !$0.isDeleted && $0.isActive }.map(\.normalizedCode)
        let pool = activeCodes.isEmpty ? siteEquipment.map(\.normalizedCode) : activeCodes

        var counts: [String: Int] = [:]
        for raw in pool {
            let code = Equipment.normalize(raw)
            guard let prefix = leadingPrefix(of: code) else { continue }
            counts[prefix, default: 0] += 1
        }
        return counts.keys.sorted { lhs, rhs in
            let lc = counts[lhs, default: 0]
            let rc = counts[rhs, default: 0]
            if lc != rc { return lc > rc }
            return lhs < rhs
        }
    }

    /// Extracts a leading alphabetic prefix (including optional `-` or `_` separator before digits).
    /// Returns `nil` for codes without a leading ASCII/Unicode letter followed by at least one digit.
    static func leadingPrefix(of canonicalCode: String) -> String? {
        let chars = Array(canonicalCode)
        var i = 0
        while i < chars.count && chars[i].isLetter {
            i += 1
        }
        guard i > 0, i < chars.count else { return nil }
        var sepEnd = i
        if chars[sepEnd] == "-" || chars[sepEnd] == "_" {
            sepEnd += 1
        }
        guard sepEnd < chars.count, chars[sepEnd].isNumber else { return nil }
        return String(chars[0..<sepEnd])
    }

    /// Validates a newly entered custom equipment code for the smart check-in workflow.
    /// Rejects empty or numeric-only codes while preserving leading zeros and supported separators.
    public static func validateNewCode(_ raw: String) -> Result<String, DomainError> {
        let canonical = Equipment.normalize(raw)
        guard !canonical.isEmpty else {
            return .failure(.invalidInput("Mã máy không được để trống."))
        }
        let hasLetter = canonical.contains(where: { $0.isLetter })
        if !hasLetter {
            return .failure(.invalidInput("Mã máy cần có tiền tố chữ (VD: IL36, EX05). Không tạo mã máy chỉ gồm chữ số."))
        }
        return .success(canonical)
    }

    /// Evaluates the full picker state for a worker inside `Vào ca`.
    public static func evaluatePicker(
        query: String,
        siteEquipment: [Equipment],
        occupiedTodayByEquipmentId: [UUID: (holderName: String, sessionId: UUID)],
        draftSelectedByEquipmentId: [UUID: (workerId: UUID, workerName: String)],
        unresolvedDraftEquipmentIds: Set<UUID> = [],
        currentWorkerId: UUID?,
        currentEquipmentId: UUID?
    ) -> SmartEquipmentPickerResult {
        let trimmedRaw = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedQuery = Equipment.normalize(trimmedRaw)
        let detectedPrefixes = extractSitePrefixes(from: siteEquipment)

        // Canonical lookup across ALL equipment in this Site (available, occupied, draft-selected, AND deleted)
        // so creation suggestions NEVER duplicate an occupied or soft-deleted machine!
        let existingCanonicalCodes = Set(siteEquipment.map(\.normalizedCode))

        // Classify all equipment in the Site
        let classified: [SmartEquipmentMatch] = siteEquipment
            .sorted(by: VietnameseSearch.compareEquipment)
            .compactMap { eq in
                if !trimmedRaw.isEmpty {
                    let matchesCode = VietnameseSearch.matches(query: trimmedRaw, target: eq.code)
                    let matchesNotes = !eq.notes.isEmpty && VietnameseSearch.matches(query: trimmedRaw, target: eq.notes)
                    let holderMatches: Bool = {
                        if let occ = occupiedTodayByEquipmentId[eq.id] {
                            return VietnameseSearch.matches(query: trimmedRaw, target: occ.holderName)
                        }
                        return false
                    }()
                    guard matchesCode || matchesNotes || holderMatches else { return nil }
                }

                let state: SmartEquipmentItemState
                if eq.isDeleted {
                    // Only surface deleted equipment when searching or matching code directly (never clutter empty browse list)
                    guard !trimmedRaw.isEmpty else { return nil }
                    state = .archivedRestorable
                } else if !eq.isActive {
                    return nil
                } else if let occ = occupiedTodayByEquipmentId[eq.id] {
                    state = .occupiedToday(holderName: occ.holderName, sessionId: occ.sessionId)
                } else if eq.id == currentEquipmentId {
                    state = .selectedForCurrentWorker
                } else if let draftHolder = draftSelectedByEquipmentId[eq.id], draftHolder.workerId != currentWorkerId {
                    state = .selectedInDraftByOther(
                        workerId: draftHolder.workerId,
                        workerName: draftHolder.workerName,
                        isUnresolved: unresolvedDraftEquipmentIds.contains(eq.id)
                    )
                } else {
                    state = .available
                }
                return SmartEquipmentMatch(equipment: eq, state: state)
            }

        // Order sections naturally: current selection -> available -> in-draft by other -> occupied today -> restorable
        func rank(_ state: SmartEquipmentItemState) -> Int {
            switch state {
            case .selectedForCurrentWorker: return 0
            case .available: return 1
            case .selectedInDraftByOther: return 2
            case .occupiedToday: return 3
            case .archivedRestorable: return 4
            }
        }
        let sortedMatches = classified.sorted { lhs, rhs in
            let lr = rank(lhs.state)
            let rr = rank(rhs.state)
            if lr != rr { return lr < rr }
            return VietnameseSearch.compareEquipment(lhs.equipment, rhs.equipment)
        }

        // Build intelligent prefix-based creation suggestions
        var suggestions: [SmartEquipmentCreationSuggestion] = []
        if !normalizedQuery.isEmpty {
            let isPureDigits = normalizedQuery.allSatisfy(\.isNumber)
            if isPureDigits {
                for prefix in detectedPrefixes {
                    let candidate = Equipment.normalize("\(prefix)\(normalizedQuery)")
                    guard !existingCanonicalCodes.contains(candidate) else { continue }
                    if !suggestions.contains(where: { $0.canonicalCode == candidate }) {
                        suggestions.append(SmartEquipmentCreationSuggestion(canonicalCode: candidate, derivedPrefix: prefix))
                    }
                }
            } else if normalizedQuery.contains(where: { $0.isLetter }) {
                if !existingCanonicalCodes.contains(normalizedQuery) {
                    suggestions.append(SmartEquipmentCreationSuggestion(canonicalCode: normalizedQuery, derivedPrefix: leadingPrefix(of: normalizedQuery)))
                }
            }
        }

        return SmartEquipmentPickerResult(
            normalizedQuery: normalizedQuery,
            detectedPrefixes: detectedPrefixes,
            matches: sortedMatches,
            creationSuggestions: suggestions,
            showCustomCodeAction: true,
            customCodePrefill: normalizedQuery
        )
    }

    /// Computes the live draft equipment reservation map for `BulkShiftCheckInSheet` (v2.11.10).
    /// Immediately releases old equipment when reassigned (`128 -> 138`) or cleared, while retaining
    /// unresolved submitted operations until server/local reconciliation completes.
    public static func buildEffectiveDraftEquipmentMap(
        excludingWorkerId: UUID?,
        targetRequiresLiveCustody: Bool,
        workDate: WorkDate,
        sharedStartMinute: Int,
        useCurrentTimeForStart: Bool,
        sharedEndMinute: Int?,
        equipmentByWorker: [UUID: UUID],
        customStartOverrides: [UUID: Int],
        customEndOverrides: [UUID: Int?],
        workerNameById: (UUID) -> String,
        unresolvedSubmissions: [UnresolvedCheckInSubmission] = [],
        nestedNewWorkerEquipmentId: UUID? = nil,
        nestedNewWorkerName: String? = nil,
        nestedNewWorkerRequiresLiveCustody: Bool = false,
        excludingNestedNewWorker: Bool = false,
        now: Date = Date()
    ) -> (reservations: [UUID: (workerId: UUID, workerName: String)], unresolvedEquipmentIds: Set<UUID>) {
        guard targetRequiresLiveCustody else { return ([:], []) }
        var map: [UUID: (workerId: UUID, workerName: String)] = [:]
        var unresolvedEqIds = Set<UUID>()

        for (wid, eqId) in equipmentByWorker where wid != excludingWorkerId {
            let ctx = EquipmentPickerAttendanceContext.resolveForDraftWorker(
                workerId: wid,
                workDate: workDate,
                sharedStartMinute: sharedStartMinute,
                useCurrentTimeForStart: useCurrentTimeForStart,
                sharedEndMinute: sharedEndMinute,
                customStartOverrides: customStartOverrides,
                customEndOverrides: customEndOverrides,
                supportsActiveTransfer: false,
                now: now
            )
            guard ctx.requiresLiveCustody else { continue }
            map[eqId] = (wid, workerNameById(wid))
        }

        if !excludingNestedNewWorker,
           nestedNewWorkerRequiresLiveCustody,
           let nestedEqId = nestedNewWorkerEquipmentId,
           map[nestedEqId] == nil {
            let sentinelId = UUID(uuidString: "00000000-0000-0000-0000-0000000000FE") ?? UUID()
            let label = (nestedNewWorkerName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "Nhân công mới"
            map[nestedEqId] = (sentinelId, label)
        }

        for sub in unresolvedSubmissions {
            guard let eqId = sub.equipmentId, sub.workerId != excludingWorkerId else { continue }
            let subCtx = EquipmentPickerAttendanceContext.resolve(
                workDate: sub.workDate,
                effectiveStartMinute: sub.startMinute,
                effectiveEndMinute: sub.endMinute,
                supportsActiveTransfer: false,
                now: now
            )
            guard subCtx.requiresLiveCustody else { continue }
            if map[eqId] == nil {
                map[eqId] = (sub.workerId, sub.workerLabel.isEmpty ? workerNameById(sub.workerId) : sub.workerLabel)
                unresolvedEqIds.insert(eqId)
            }
        }

        return (map, unresolvedEqIds)
    }
}

/// Authoritative per-worker effective attendance context for the Universal Smart Equipment Picker
/// and transfer execution guards (v2.11.4).
/// Evaluates the target worker's actual effective work date, start/end times (explicit individual
/// override taking precedence over shared hours, accurately distinguishing an absent override key
/// from an explicit `nil` active override), and current clock for same-day scheduled checkouts.
public struct EquipmentPickerAttendanceContext: Sendable, Equatable {
    public let workDate: WorkDate
    public let today: WorkDate
    public let effectiveStartMinute: Int
    public let effectiveEndMinute: Int?
    public let isToday: Bool
    public let hasInvalidInterval: Bool
    public let isEffectiveActive: Bool
    public let isEffectiveScheduledFuture: Bool
    public let requiresLiveCustody: Bool
    public let allowTransferOccupied: Bool
    public let allowSelectingOccupied: Bool

    public static func resolve(
        workDate: WorkDate,
        effectiveStartMinute: Int,
        effectiveEndMinute: Int?,
        supportsActiveTransfer: Bool = true,
        now: Date = Date()
    ) -> EquipmentPickerAttendanceContext {
        let today = WorkDate(date: now)
        let nowMin = MinuteFormatter.minuteOfDay(from: now)
        let isToday = (workDate == today)
        let hasInvalidInterval = effectiveEndMinute.map { $0 <= effectiveStartMinute } ?? false
        let isEffectiveActive = !hasInvalidInterval && isToday && (effectiveEndMinute == nil)
        let isEffectiveScheduledFuture = !hasInvalidInterval && isToday && (effectiveEndMinute.map { $0 > nowMin } ?? false)
        let requiresLiveCustody = isEffectiveActive || isEffectiveScheduledFuture
        return EquipmentPickerAttendanceContext(
            workDate: workDate,
            today: today,
            effectiveStartMinute: effectiveStartMinute,
            effectiveEndMinute: effectiveEndMinute,
            isToday: isToday,
            hasInvalidInterval: hasInvalidInterval,
            isEffectiveActive: isEffectiveActive,
            isEffectiveScheduledFuture: isEffectiveScheduledFuture,
            requiresLiveCustody: requiresLiveCustody,
            allowTransferOccupied: supportsActiveTransfer && isEffectiveActive,
            allowSelectingOccupied: !hasInvalidInterval && !requiresLiveCustody
        )
    }

    public static func resolveForDraftWorker(
        workerId: UUID,
        workDate: WorkDate,
        sharedStartMinute: Int,
        useCurrentTimeForStart: Bool,
        sharedEndMinute: Int?,
        customStartOverrides: [UUID: Int],
        customEndOverrides: [UUID: Int?],
        supportsActiveTransfer: Bool = true,
        now: Date = Date()
    ) -> EquipmentPickerAttendanceContext {
        let today = WorkDate(date: now)
        let nowMin = MinuteFormatter.minuteOfDay(from: now)
        let effSharedStart = (workDate == today && useCurrentTimeForStart) ? nowMin : sharedStartMinute
        let effStart = customStartOverrides[workerId] ?? effSharedStart
        let effEnd: Int? = customEndOverrides.keys.contains(workerId)
            ? (customEndOverrides[workerId] ?? nil)
            : sharedEndMinute
        return resolve(
            workDate: workDate,
            effectiveStartMinute: effStart,
            effectiveEndMinute: effEnd,
            supportsActiveTransfer: supportsActiveTransfer,
            now: now
        )
    }
}
