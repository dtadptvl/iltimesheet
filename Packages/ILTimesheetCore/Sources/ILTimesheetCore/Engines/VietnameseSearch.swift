import Foundation

public enum VietnameseSearch {
    private static let vietnameseLocale = Locale(identifier: "vi_VN")

    /// Capitalizes the first letter of each whitespace-delimited word using the Vietnamese locale,
    /// preserving all Vietnamese diacritics, internal spacing, punctuation, and subsequent character casing.
    public static func capitalizeWorkerNameWords(_ input: String) -> String {
        var result = ""
        result.reserveCapacity(input.count)
        var atWordStart = true

        for ch in input {
            if ch.isWhitespace {
                result.append(ch)
                atWordStart = true
            } else if atWordStart {
                if ch.isLetter {
                    result.append(String(ch).uppercased(with: vietnameseLocale))
                } else {
                    result.append(ch)
                }
                atWordStart = false
            } else {
                result.append(ch)
            }
        }
        return result
    }

    /// Safely normalizes multi-character pasted lowercase worker names without ever interfering with
    /// single-keystroke typing, cursor position during mid-string edits, or Vietnamese Telex/VNI IME composition.
    public static func normalizePastedWorkerName(oldValue: String, newValue: String) -> String {
        guard newValue.count - oldValue.count >= 2 else {
            return newValue
        }
        if oldValue.isEmpty {
            return capitalizeWorkerNameWords(newValue)
        }
        guard newValue.hasPrefix(oldValue) else {
            return newValue
        }
        let suffix = String(newValue.dropFirst(oldValue.count))
        let startsAfterSpace = oldValue.last?.isWhitespace ?? true
        if startsAfterSpace {
            return oldValue + capitalizeWorkerNameWords(suffix)
        }
        if let firstSpace = suffix.firstIndex(where: \.isWhitespace) {
            let head = String(suffix[..<firstSpace])
            let tail = String(suffix[firstSpace...])
            return oldValue + head + capitalizeWorkerNameWords(tail)
        }
        return newValue
    }

    /// Trims whitespace and capitalizes all-lowercase names on save while preserving intentional mixed-case
    /// user corrections (e.g. "McDonald", "de Silva", "Nguyễn Văn AB").
    public static func normalizeWorkerNameOnSave(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let hasLetters = trimmed.contains(where: \.isLetter)
        if hasLetters && trimmed == trimmed.lowercased(with: vietnameseLocale) {
            return capitalizeWorkerNameWords(trimmed)
        }
        return trimmed
    }

    /// Folds Vietnamese text to lowercase ASCII-equivalent without diacritics,
    /// explicitly converting đ/Đ -> d and collapsing whitespace.
    public static func fold(_ input: String) -> String {
        let replacedD = input
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "d")
        let folded = replacedD
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: vietnameseLocale)
            .lowercased()
        return folded
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    public static func matches(query: String, target: String) -> Bool {
        let q = fold(query)
        if q.isEmpty { return true }
        let t = fold(target)
        if t.contains(q) { return true }
        let tokens = q.split(separator: " ")
        return tokens.allSatisfy { t.contains($0) }
    }

    /// Extracts `(givenName, middleName, familyName)` from a Vietnamese full name.
    /// - 1 word: `("An", "", "")`
    /// - 2 words: `("An", "", "Nguyễn")`
    /// - 3+ words: `("Hằng", "Thị", "Nguyễn")` or `("Linh", "Thị Ngọc", "Trần")`
    public static func vietnameseNameParts(_ fullName: String) -> (given: String, middle: String, family: String) {
        let words = fullName.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let given = words.last else { return ("", "", "") }
        if words.count == 1 { return (given, "", "") }
        let family = words.first ?? ""
        let middle = words.count > 2 ? words[1..<(words.count - 1)].joined(separator: " ") : ""
        return (given, middle, family)
    }

    /// Vietnamese personal-name collation comparator for workers:
    /// 1. Given name (Tên)
    /// 2. Middle name (Tên đệm)
    /// 3. Family name (Họ)
    /// 4. Full name, birth year, and stable UUID as final tie-breakers.
    public static func compareWorkers(_ lhs: Worker, _ rhs: Worker) -> Bool {
        let lp = vietnameseNameParts(lhs.fullName)
        let rp = vietnameseNameParts(rhs.fullName)
        for (a, b) in [(lp.given, rp.given), (lp.middle, rp.middle), (lp.family, rp.family), (lhs.fullName, rhs.fullName)] {
            let cmp = a.compare(b, options: [.caseInsensitive, .numeric], range: nil, locale: vietnameseLocale)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
        }
        let ly = lhs.birthYear ?? Int.max
        let ry = rhs.birthYear ?? Int.max
        if ly != ry { return ly < ry }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    /// Natural ascending alphanumeric comparator for equipment codes
    /// (e.g. IL04 < IL09 < IL13 < IL43 < IL75 < IL116 < IL129 < IL148).
    public static func compareEquipment(_ lhs: Equipment, _ rhs: Equipment) -> Bool {
        compareEquipmentCodes(lhs.code, rhs.code)
    }

    public static func compareEquipmentCodes(_ lhs: String, _ rhs: String) -> Bool {
        let cmp = lhs.compare(rhs, options: [.numeric, .caseInsensitive], range: nil, locale: vietnameseLocale)
        if cmp != .orderedSame {
            return cmp == .orderedAscending
        }
        return lhs < rhs
    }

    /// Sorts workers in Vietnamese personal-name collation order (`Tên -> Tên đệm -> Họ -> fullName -> birthYear -> UUID`)
    /// using pre-extracted name components to avoid O(N log N) repeated whitespace splitting.
    public static func sortWorkers(_ workers: [Worker]) -> [Worker] {
        guard workers.count > 1 else { return workers }
        let decorated = workers.map { worker -> (worker: Worker, given: String, middle: String, family: String) in
            let parts = vietnameseNameParts(worker.fullName)
            return (worker, parts.given, parts.middle, parts.family)
        }
        return decorated.sorted { lhs, rhs in
            let c1 = lhs.given.compare(rhs.given, options: [.caseInsensitive, .numeric], range: nil, locale: vietnameseLocale)
            if c1 != .orderedSame { return c1 == .orderedAscending }
            let c2 = lhs.middle.compare(rhs.middle, options: [.caseInsensitive, .numeric], range: nil, locale: vietnameseLocale)
            if c2 != .orderedSame { return c2 == .orderedAscending }
            let c3 = lhs.family.compare(rhs.family, options: [.caseInsensitive, .numeric], range: nil, locale: vietnameseLocale)
            if c3 != .orderedSame { return c3 == .orderedAscending }
            let c4 = lhs.worker.fullName.compare(rhs.worker.fullName, options: [.caseInsensitive, .numeric], range: nil, locale: vietnameseLocale)
            if c4 != .orderedSame { return c4 == .orderedAscending }
            let ly = lhs.worker.birthYear ?? Int.max
            let ry = rhs.worker.birthYear ?? Int.max
            if ly != ry { return ly < ry }
            return lhs.worker.id.uuidString < rhs.worker.id.uuidString
        }.map(\.worker)
    }

    public static func searchWorkers(
        query: String,
        in workers: [Worker],
        includeInactive: Bool = false,
        siteId: UUID? = nil
    ) -> [Worker] {
        let active = workers.filter {
            !$0.isDeleted &&
            (includeInactive || $0.isActive) &&
            (siteId == nil || $0.siteId == siteId)
        }
        let q = fold(query)

        let filtered: [Worker]
        if q.isEmpty {
            filtered = active
        } else {
            let tokens = q.split(separator: " ")
            filtered = active.filter { worker in
                let t = fold(worker.searchableText)
                if t.contains(q) { return true }
                return tokens.allSatisfy { t.contains($0) }
            }
        }

        return sortWorkers(filtered)
    }

    /// Finds potential duplicate workers within the target Site (or globally when `siteId == nil`)
    /// without blocking creation. Exact Site-local CCCD collisions are handled directly in `AttendanceService`.
    public static func potentialDuplicates(
        fullName: String,
        birthYear: Int?,
        cccd: String? = nil,
        excludingId: UUID? = nil,
        siteId: UUID? = nil,
        in workers: [Worker]
    ) -> [Worker] {
        let foldedName = fold(fullName)
        guard !foldedName.isEmpty else { return [] }
        let normalizedCccd = Worker.normalizeCCCD(cccd)
        return workers.filter { worker in
            guard !worker.isDeleted, worker.id != excludingId else { return false }
            if let siteId, worker.siteId != siteId { return false }
            let sameName = fold(worker.fullName) == foldedName
            if !sameName { return false }
            // Different non-nil CCCDs belong to different individuals even if names match.
            if let c1 = normalizedCccd, let c2 = worker.cccd, c1 != c2 {
                return false
            }
            if let birthYear, let existingYear = worker.birthYear {
                return birthYear == existingYear
            }
            return true
        }
    }

    /// Returns active equipment sorted strictly in natural ascending alphanumeric order
    /// (never reordered unpredictably by recent usage).
    public static func searchEquipment(
        query: String,
        in equipment: [Equipment],
        preferredEquipmentIds: [UUID] = [],
        siteId: UUID? = nil
    ) -> [Equipment] {
        _ = preferredEquipmentIds
        let active = equipment.filter {
            !$0.isDeleted &&
            $0.isActive &&
            (siteId == nil || $0.siteId == siteId)
        }
        let q = fold(query)

        let filtered = q.isEmpty ? active : active.filter { eq in
            matches(query: q, target: "\(eq.code) \(eq.notes)")
        }

        return filtered.sorted { lhs, rhs in
            compareEquipment(lhs, rhs)
        }
    }

    public static func searchSites(
        query: String,
        in sites: [WorkSite]
    ) -> [WorkSite] {
        let active = sites.filter { !$0.isDeleted && $0.isActive }
        let q = fold(query)
        let filtered = q.isEmpty ? active : active.filter { matches(query: q, target: $0.name) }
        return filtered.sorted { lhs, rhs in
            let cmp = lhs.name.compare(rhs.name, options: [.caseInsensitive, .numeric], range: nil, locale: vietnameseLocale)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.normalizedName < rhs.normalizedName
        }
    }

    /// Compares two fallback display labels using Vietnamese personal-name order (`Tên -> Tên đệm -> Họ -> full label`).
    public static func compareWorkerLabels(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let lp = vietnameseNameParts(lhs)
        let rp = vietnameseNameParts(rhs)
        for (a, b) in [(lp.given, rp.given), (lp.middle, rp.middle), (lp.family, rp.family), (lhs, rhs)] {
            let cmp = a.compare(b, options: [.caseInsensitive, .numeric], range: nil, locale: vietnameseLocale)
            if cmp != .orderedSame {
                return cmp
            }
        }
        return .orderedSame
    }

    /// Sorts bulk-checkout rows strictly for display using the owner-approved 2-option sort (`Theo tên` / `Theo mã máy`).
    /// Never mutates session identities, selections, or overrides.
    public static func sortCheckOutRows<Payload>(
        _ rows: [CheckOutSortableRow<Payload>],
        by option: CheckOutSortOption
    ) -> [Payload] {
        guard rows.count > 1 else { return rows.map(\.payload) }

        func compareByName(_ lhs: CheckOutSortableRow<Payload>, _ rhs: CheckOutSortableRow<Payload>) -> Bool {
            if let lw = lhs.worker, let rw = rhs.worker {
                if lw.id != rw.id {
                    return compareWorkers(lw, rw)
                }
                return lhs.sessionId.uuidString < rhs.sessionId.uuidString
            }
            let lName = lhs.worker?.fullName ?? lhs.label
            let rName = rhs.worker?.fullName ?? rhs.label
            let cmp = compareWorkerLabels(lName, rName)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.sessionId.uuidString < rhs.sessionId.uuidString
        }

        return rows.sorted { lhs, rhs in
            switch option {
            case .name:
                return compareByName(lhs, rhs)
            case .equipmentCode:
                let lCode = lhs.equipmentCode?.trimmingCharacters(in: .whitespacesAndNewlines)
                let rCode = rhs.equipmentCode?.trimmingCharacters(in: .whitespacesAndNewlines)
                let lHas = !(lCode?.isEmpty ?? true)
                let rHas = !(rCode?.isEmpty ?? true)
                if lHas != rHas {
                    return lHas // Valid equipment codes always appear BEFORE missing equipment codes
                }
                if let lc = lCode, let rc = rCode, lHas && rHas {
                    let cmp = lc.compare(rc, options: [.numeric, .caseInsensitive], range: nil, locale: vietnameseLocale)
                    if cmp != .orderedSame {
                        return cmp == .orderedAscending
                    }
                    if lc != rc {
                        return lc < rc
                    }
                }
                return compareByName(lhs, rhs)
            }
        }.map(\.payload)
    }

    /// Context-sensitive bulk-checkout (`Ra ca`, v2.12.7) search + sort strictly scoped to `option`:
    /// - `.name`: matches ONLY worker identity fields (`fullName`, `birthYear`, `cccd`, or fallback `label`);
    ///   never matches `equipmentCode` or unrelated notes.
    /// - `.equipmentCode`: matches ONLY the actual checkout session's `equipmentCode`;
    ///   never matches worker name, birth year, CCCD, or notes.
    public static func filterAndSortCheckOutRows<Payload>(
        _ rows: [CheckOutSortableRow<Payload>],
        query: String,
        by option: CheckOutSortOption
    ) -> [Payload] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching: [CheckOutSortableRow<Payload>]
        if q.isEmpty {
            matching = rows
        } else {
            switch option {
            case .name:
                matching = rows.filter { row in
                    if let worker = row.worker {
                        return matches(query: q, target: worker.identitySearchableText)
                    }
                    return matches(query: q, target: row.label)
                }
            case .equipmentCode:
                let normalizedQ = Equipment.normalize(q)
                matching = rows.filter { row in
                    guard let eq = row.equipmentCode?.trimmingCharacters(in: .whitespacesAndNewlines), !eq.isEmpty else {
                        return false
                    }
                    let normalizedEq = Equipment.normalize(eq)
                    return normalizedEq.contains(normalizedQ) || matches(query: q, target: eq)
                }
            }
        }
        return sortCheckOutRows(matching, by: option)
    }
}

/// Two owner-approved sorting choices inside bulk checkout (`Ra ca`, v2.11.4).
public enum CheckOutSortOption: String, CaseIterable, Sendable, Equatable {
    case name = "name"
    case equipmentCode = "equipment"

    public static let userDefaultsKey = "il_bulk_checkout_sort_option_v1"

    public var displayTitle: String {
        switch self {
        case .name: return "Theo tên"
        case .equipmentCode: return "Theo mã máy"
        }
    }

    public var searchPlaceholder: String {
        switch self {
        case .name: return "Tìm tên, năm sinh, CCCD..."
        case .equipmentCode: return "Tìm mã máy..."
        }
    }
}

public struct CheckOutSortableRow<Payload> {
    public let sessionId: UUID
    public let worker: Worker?
    public let label: String
    public let equipmentCode: String?
    public let payload: Payload

    public init(
        sessionId: UUID,
        worker: Worker?,
        label: String,
        equipmentCode: String?,
        payload: Payload
    ) {
        self.sessionId = sessionId
        self.worker = worker
        self.label = label
        self.equipmentCode = equipmentCode
        self.payload = payload
    }
}
