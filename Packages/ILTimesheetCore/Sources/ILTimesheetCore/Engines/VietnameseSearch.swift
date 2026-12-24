import Foundation

public enum VietnameseSearch {
    private static let vietnameseLocale = Locale(identifier: "vi_VN")

    /// Capitalizes the first letter of each whitespace-delimited word using the Vietnamese locale,
    /// preserving all Vietnamese diacritics, internal spacing, punctuation, and subsequent character casing
    /// (e.g. "nguyễn thị ánh" -> "Nguyễn Thị Ánh", "đặng văn ươm" -> "Đặng Văn Ươm", "Nguyễn Văn AB" -> "Nguyễn Văn AB").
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
        // Only normalize pasted suffixes appended at the end so mid-string edits never jump the cursor.
        guard newValue.hasPrefix(oldValue) else {
            return newValue
        }
        let suffix = String(newValue.dropFirst(oldValue.count))
        let startsAfterSpace = oldValue.last?.isWhitespace ?? true
        if startsAfterSpace {
            return oldValue + capitalizeWorkerNameWords(suffix)
        }
        // If pasted directly onto an existing word fragment, capitalize only words after any space in the pasted chunk.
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
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "vi_VN"))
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

    public static func searchWorkers(
        query: String,
        in workers: [Worker],
        includeInactive: Bool = false
    ) -> [Worker] {
        let active = workers.filter { !$0.isDeleted && (includeInactive || $0.isActive) }
        let q = fold(query)

        let filtered: [Worker]
        if q.isEmpty {
            filtered = active
        } else {
            filtered = active.filter { worker in
                let searchable = [
                    worker.fullName,
                    worker.birthYear.map(String.init) ?? "",
                    worker.notes
                ].joined(separator: " ")
                return matches(query: q, target: searchable)
            }
        }

        return filtered.sorted { lhs, rhs in
            if !q.isEmpty {
                let lhsName = fold(lhs.fullName)
                let rhsName = fold(rhs.fullName)
                let lhsPrefix = lhsName.hasPrefix(q)
                let rhsPrefix = rhsName.hasPrefix(q)
                if lhsPrefix != rhsPrefix { return lhsPrefix }
            }
            let lhsUsed = lhs.lastUsedAt ?? .distantPast
            let rhsUsed = rhs.lastUsedAt ?? .distantPast
            if lhsUsed != rhsUsed { return lhsUsed > rhsUsed }
            let lhsFolded = fold(lhs.fullName)
            let rhsFolded = fold(rhs.fullName)
            if lhsFolded != rhsFolded { return lhsFolded < rhsFolded }
            return (lhs.birthYear ?? 0) < (rhs.birthYear ?? 0)
        }
    }

    /// Finds potential duplicate workers without blocking creation.
    public static func potentialDuplicates(
        fullName: String,
        birthYear: Int?,
        excludingId: UUID? = nil,
        in workers: [Worker]
    ) -> [Worker] {
        let foldedName = fold(fullName)
        guard !foldedName.isEmpty else { return [] }
        return workers.filter { worker in
            guard !worker.isDeleted, worker.id != excludingId else { return false }
            let sameName = fold(worker.fullName) == foldedName
            if !sameName { return false }
            if let birthYear, let existingYear = worker.birthYear {
                return birthYear == existingYear
            }
            return true
        }
    }

    public static func searchEquipment(
        query: String,
        in equipment: [Equipment],
        preferredEquipmentIds: [UUID] = []
    ) -> [Equipment] {
        let active = equipment.filter { !$0.isDeleted && $0.isActive }
        let q = fold(query)
        let preferredSet = Set(preferredEquipmentIds)

        let filtered = q.isEmpty ? active : active.filter { eq in
            matches(query: q, target: "\(eq.code) \(eq.notes)")
        }

        return filtered.sorted { lhs, rhs in
            let lhsPref = preferredSet.contains(lhs.id)
            let rhsPref = preferredSet.contains(rhs.id)
            if lhsPref != rhsPref { return lhsPref }

            if !q.isEmpty {
                let lhsPrefix = fold(lhs.code).hasPrefix(q)
                let rhsPrefix = fold(rhs.code).hasPrefix(q)
                if lhsPrefix != rhsPrefix { return lhsPrefix }
            }

            let lhsUsed = lhs.lastUsedAt ?? .distantPast
            let rhsUsed = rhs.lastUsedAt ?? .distantPast
            if lhsUsed != rhsUsed { return lhsUsed > rhsUsed }
            return lhs.normalizedCode < rhs.normalizedCode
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
            let lhsUsed = lhs.lastUsedAt ?? .distantPast
            let rhsUsed = rhs.lastUsedAt ?? .distantPast
            if lhsUsed != rhsUsed { return lhsUsed > rhsUsed }
            return lhs.normalizedName < rhs.normalizedName
        }
    }
}
