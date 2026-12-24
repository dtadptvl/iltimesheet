import Foundation

public enum VietnameseSearch {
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
