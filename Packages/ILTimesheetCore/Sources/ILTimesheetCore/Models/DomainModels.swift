import Foundation

public enum RecordSource: String, Codable, Sendable, Equatable {
    case iosApp = "ios_app"
    case server = "server"
    case xlsxImport = "xlsx_import"
    /// Retained only for decoding legacy snapshots/audit events prior to self-hosted migration.
    case googleSheets = "google_sheets"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = RecordSource(rawValue: raw) ?? .server
    }
}

/// Primary operational work shift in IL Timesheet V2.
/// Morning (07:30–11:30) and Afternoon (13:00–17:00) have fixed standard 4-hour reference windows;
/// Evening has a configurable shared start time per calendar date (auto-suggesting end +4 hours).
public enum WorkShift: String, Codable, Sendable, Equatable, CaseIterable, Hashable, Identifiable {
    case morning
    case afternoon
    case evening

    public var id: String { rawValue }

    public var displayNameVietnamese: String {
        switch self {
        case .morning: return "Ca sáng"
        case .afternoon: return "Ca chiều"
        case .evening: return "Ca tối"
        }
    }

    public var shortNameVietnamese: String {
        switch self {
        case .morning: return "Sáng"
        case .afternoon: return "Chiều"
        case .evening: return "Tối"
        }
    }

    public var symbolName: String {
        switch self {
        case .morning: return "sunrise.fill"
        case .afternoon: return "sun.max.fill"
        case .evening: return "moon.stars.fill"
        }
    }

    public var compactIconName: String {
        switch self {
        case .morning: return "sunrise"
        case .afternoon: return "sun.max"
        case .evening: return "moon"
        }
    }

    public var standardDurationMinutes: Int { 240 }
}

/// Per-date configurable schedule for the Evening shift (`Ca tối`).
/// Supports overnight standard 4-hour schedules (`eveningEndMinute > 1440`, e.g., 20:30 -> 00:30 (+1 ngày)).
/// Durable synchronized entity; changing one date never modifies other dates or historical payroll.
public struct ShiftScheduleConfig: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var workDate: WorkDate
    /// Shared evening start minute from 00:00 on `workDate` (12:00...23:45, default 18:00 = 1080).
    public var eveningStartMinute: Int
    /// Shared evening standard end minute relative to `workDate` 00:00 (default `start + 240`; >1440 means next day).
    public var eveningEndMinute: Int
    public var updatedAt: Date
    public var deletedAt: Date?
    public var revision: Int

    public static let defaultEveningStartMinute = 18 * 60 // 18:00
    public static let defaultEveningEndMinute = 22 * 60   // 22:00

    public init(
        id: UUID = UUID(),
        workDate: WorkDate,
        eveningStartMinute: Int = ShiftScheduleConfig.defaultEveningStartMinute,
        eveningEndMinute: Int? = nil,
        updatedAt: Date = Date(),
        deletedAt: Date? = nil,
        revision: Int = 1
    ) {
        let clampedStart = min(max(eveningStartMinute, 12 * 60), 23 * 60 + 45)
        let suggestedEnd = clampedStart + 240
        let maxEnd = clampedStart + 12 * 60
        let resolvedEnd = eveningEndMinute.map { min(maxEnd, max(clampedStart + 15, $0)) } ?? suggestedEnd
        self.id = id
        self.workDate = workDate
        self.eveningStartMinute = clampedStart
        self.eveningEndMinute = resolvedEnd
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.revision = revision
    }

    public var isDeleted: Bool { deletedAt != nil }
    public var crossesMidnight: Bool { eveningEndMinute > 1440 }
    public var endMinuteOfDay: Int { eveningEndMinute > 1440 ? eveningEndMinute - 1440 : eveningEndMinute }

    public var formattedRangeClock: String {
        "\(MinuteFormatter.formatClockColon(eveningStartMinute))–\(MinuteFormatter.formatClockColonWithNextDay(eveningEndMinute))"
    }

    public var formattedRangeVietnamese: String {
        "\(MinuteFormatter.formatClockVietnamese(eveningStartMinute))–\(MinuteFormatter.formatClockVietnameseWithNextDay(eveningEndMinute))"
    }

    private enum CodingKeys: String, CodingKey {
        case id, workDate, eveningStartMinute, eveningEndMinute, updatedAt, deletedAt, revision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.workDate = try c.decode(WorkDate.self, forKey: .workDate)
        self.eveningStartMinute = try c.decode(Int.self, forKey: .eveningStartMinute)
        self.eveningEndMinute = try c.decode(Int.self, forKey: .eveningEndMinute)
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        self.deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        self.revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 1
    }
}

public enum ParsedWorkerIdentifier: Sendable, Equatable {
    case empty
    case birthYear(Int)
    case cccd(String)
}

public struct Worker: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var fullName: String
    public var birthYear: Int?
    /// Optional 12-digit Vietnamese citizen identification number (CCCD), stored as String to preserve leading zeros.
    public var cccd: String?
    /// Current operational Site membership (UUID of `WorkSite`). Historical attendance retains each session's recorded `siteId`.
    public var siteId: UUID?
    public var notes: String
    public var isActive: Bool
    public var lastUsedAt: Date?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var revision: Int

    public init(
        id: UUID = UUID(),
        fullName: String,
        birthYear: Int? = nil,
        cccd: String? = nil,
        siteId: UUID? = nil,
        notes: String = "",
        isActive: Bool = true,
        lastUsedAt: Date? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        deletedAt: Date? = nil,
        revision: Int = 1
    ) {
        self.id = id
        self.fullName = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.birthYear = birthYear
        self.cccd = Worker.normalizeCCCD(cccd)
        self.siteId = siteId
        self.notes = notes
        self.isActive = isActive
        self.lastUsedAt = lastUsedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.revision = revision
    }

    private enum CodingKeys: String, CodingKey {
        case id, fullName, birthYear, cccd, siteId, notes, isActive, lastUsedAt, createdAt, updatedAt, deletedAt, revision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.fullName = try c.decode(String.self, forKey: .fullName)
        self.birthYear = try c.decodeIfPresent(Int.self, forKey: .birthYear)
        self.cccd = Worker.normalizeCCCD(try c.decodeIfPresent(String.self, forKey: .cccd))
        self.siteId = try c.decodeIfPresent(UUID.self, forKey: .siteId)
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        self.isActive = try c.decodeIfPresent(Bool.self, forKey: .isActive) ?? true
        self.lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        self.deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        self.revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 1
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(fullName, forKey: .fullName)
        // Always encode `birthYear`, `cccd`, and `siteId` explicitly (including JSON `null` when absent)
        // so the server can distinguish older clients (key omitted -> preserve stored server field)
        // from newer clients intentionally clearing or updating each field independently.
        try c.encode(birthYear, forKey: .birthYear)
        try c.encode(cccd, forKey: .cccd)
        try c.encode(siteId, forKey: .siteId)
        try c.encode(notes, forKey: .notes)
        try c.encode(isActive, forKey: .isActive)
        try c.encodeIfPresent(lastUsedAt, forKey: .lastUsedAt)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(deletedAt, forKey: .deletedAt)
        try c.encode(revision, forKey: .revision)
    }

    public static func normalizeCCCD(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func isValidCCCD(_ value: String) -> Bool {
        value.count == 12 && value.allSatisfy(\.isASCII) && value.allSatisfy(\.isNumber)
    }

    public static func parseBirthYear(_ raw: String) -> Result<Int?, DomainError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .success(nil)
        }
        guard trimmed.count == 4, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }), let year = Int(trimmed) else {
            return .failure(.invalidInput("Năm sinh phải gồm đúng 4 chữ số (ví dụ: 1968), hoặc để trống."))
        }
        guard (1920...2026).contains(year) else {
            return .failure(.invalidInput("Năm sinh không hợp lệ (\(year))."))
        }
        return .success(year)
    }

    public static func parseCCCD(_ raw: String) -> Result<String?, DomainError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .success(nil)
        }
        guard isValidCCCD(trimmed) else {
            return .failure(.invalidInput("Số CCCD phải gồm đúng 12 chữ số (giữ nguyên số 0 đầu), hoặc để trống."))
        }
        return .success(trimmed)
    }

    public static func parseIdentifier(_ raw: String) -> Result<ParsedWorkerIdentifier, DomainError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .success(.empty)
        }
        guard trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return .failure(.invalidInput("Năm sinh / CCCD chỉ gồm chữ số: nhập 4 chữ số năm sinh hoặc 12 chữ số CCCD."))
        }
        if trimmed.count == 4, let year = Int(trimmed) {
            guard (1920...2026).contains(year) else {
                return .failure(.invalidInput("Năm sinh không hợp lệ (\(year))."))
            }
            return .success(.birthYear(year))
        }
        if trimmed.count == 12 {
            return .success(.cccd(trimmed))
        }
        return .failure(.invalidInput("Nhập năm sinh (4 chữ số) hoặc số CCCD (12 chữ số), hoặc để trống."))
    }

    public static func maskCCCD(_ cccd: String) -> String {
        let trimmed = cccd.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return "••••" }
        return "••••••••\(trimmed.suffix(4))"
    }

    public var maskedCCCD: String? {
        guard let cccd, !cccd.isEmpty else { return nil }
        return Worker.maskCCCD(cccd)
    }

    /// Ordinary operational identifier (v2.12.7): birth year ONLY — never displays CCCD outside payroll.
    public var displayIdentifier: String? {
        birthYear.map(String.init)
    }

    /// Payroll-scoped identifier (authorized for `Bảng lương` only): includes birth year and masked CCCD.
    public var payrollDisplayIdentifier: String? {
        switch (birthYear, maskedCCCD) {
        case (let year?, let masked?):
            return "\(year) · CCCD \(masked)"
        case (let year?, nil):
            return String(year)
        case (nil, let masked?):
            return "CCCD \(masked)"
        case (nil, nil):
            return nil
        }
    }

    public var editableIdentifierText: String {
        if let cccd, !cccd.isEmpty { return cccd }
        if let birthYear { return String(birthYear) }
        return ""
    }

    /// Identity-only search fields (name, birth year, CCCD) — used by `Ra ca` (`Theo tên`) so
    /// unrelated notes or equipment codes cannot match identity-only queries.
    public var identitySearchableText: String {
        [
            fullName,
            birthYear.map(String.init) ?? "",
            cccd ?? ""
        ].joined(separator: " ")
    }

    public var searchableText: String {
        [
            fullName,
            birthYear.map(String.init) ?? "",
            cccd ?? "",
            notes
        ].joined(separator: " ")
    }

    /// Ordinary operational display name (v2.12.7): full name + optional birth year ONLY (never CCCD).
    public var displayNameWithBirthYear: String {
        if let year = birthYear {
            return "\(fullName) · \(year)"
        }
        return fullName
    }

    /// Payroll-scoped display name (authorized for `Bảng lương` only): may include masked CCCD.
    public var payrollDisplayName: String {
        if let idLabel = payrollDisplayIdentifier {
            return "\(fullName) · \(idLabel)"
        }
        return fullName
    }

    /// Returns a copy with CCCD masked so audit logs never persist raw citizen ID numbers.
    public var redactedForAudit: Worker {
        var copy = self
        if let masked = maskedCCCD {
            copy.cccd = masked
        }
        return copy
    }

    public var isDeleted: Bool { deletedAt != nil }
}

public struct Equipment: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var code: String
    public var normalizedCode: String
    /// Current operational Site membership (UUID of `WorkSite`). Historical sessions/handovers retain their recorded `siteId`.
    public var siteId: UUID?
    public var notes: String
    public var isActive: Bool
    public var lastUsedAt: Date?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var revision: Int

    public init(
        id: UUID = UUID(),
        code: String,
        siteId: UUID? = nil,
        notes: String = "",
        isActive: Bool = true,
        lastUsedAt: Date? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        deletedAt: Date? = nil,
        revision: Int = 1
    ) {
        let canonical = Equipment.normalize(code)
        self.id = id
        self.code = canonical
        self.normalizedCode = canonical
        self.siteId = siteId
        self.notes = notes
        self.isActive = isActive
        self.lastUsedAt = lastUsedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.revision = revision
    }

    private enum CodingKeys: String, CodingKey {
        case id, code, normalizedCode, siteId, notes, isActive, lastUsedAt, createdAt, updatedAt, deletedAt, revision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        let rawCode = try c.decode(String.self, forKey: .code)
        let canonical = Equipment.normalize(rawCode)
        self.code = canonical
        self.normalizedCode = Equipment.normalize(try c.decodeIfPresent(String.self, forKey: .normalizedCode) ?? canonical)
        self.siteId = try c.decodeIfPresent(UUID.self, forKey: .siteId)
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        self.isActive = try c.decodeIfPresent(Bool.self, forKey: .isActive) ?? true
        self.lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        self.deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        self.revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 1
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(code, forKey: .code)
        try c.encode(normalizedCode, forKey: .normalizedCode)
        // Always encode `siteId` explicitly so server preserves existing Site on legacy Build <=19 clients.
        try c.encode(siteId, forKey: .siteId)
        try c.encode(notes, forKey: .notes)
        try c.encode(isActive, forKey: .isActive)
        try c.encodeIfPresent(lastUsedAt, forKey: .lastUsedAt)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(deletedAt, forKey: .deletedAt)
        try c.encode(revision, forKey: .revision)
    }

    public static func normalize(_ raw: String) -> String {
        let collapsed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.uppercased(with: Locale(identifier: "vi_VN"))
    }

    /// Uppercases equipment input text for live paste normalization without stripping trailing spaces or hyphens.
    public static func uppercaseInput(_ raw: String) -> String {
        raw.uppercased(with: Locale(identifier: "vi_VN"))
    }

    public var isDeleted: Bool { deletedAt != nil }
}

public struct EquipmentAssignment: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var equipmentId: UUID
    public var workerId: UUID
    public var workDate: WorkDate
    /// Links this equipment handover strictly to its work session.
    public var sessionId: UUID?
    public var assignedAt: Date
    /// nil only while the linked work session is actively running. Returned immediately when the session ends.
    public var returnedAt: Date?
    /// Explicit provenance when custody was released administratively rather than via verified physical return
    /// (e.g. `"auto_day_rollover"`, `"auto_orphan_release"`, `"equipment_transfer"`, `"worker_deleted"`).
    /// `nil` indicates a normal physical return at checkout (or still active when `returnedAt == nil`).
    public var releaseReason: String?
    public var siteId: UUID?
    public var notes: String
    public var updatedAt: Date
    public var deletedAt: Date?
    public var revision: Int

    public init(
        id: UUID = UUID(),
        equipmentId: UUID,
        workerId: UUID,
        workDate: WorkDate,
        sessionId: UUID? = nil,
        assignedAt: Date = Date(),
        returnedAt: Date? = nil,
        releaseReason: String? = nil,
        siteId: UUID? = nil,
        notes: String = "",
        updatedAt: Date = Date(),
        deletedAt: Date? = nil,
        revision: Int = 1
    ) {
        self.id = id
        self.equipmentId = equipmentId
        self.workerId = workerId
        self.workDate = workDate
        self.sessionId = sessionId
        self.assignedAt = assignedAt
        self.returnedAt = returnedAt
        self.releaseReason = releaseReason
        self.siteId = siteId
        self.notes = notes
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.revision = revision
    }

    private enum CodingKeys: String, CodingKey {
        case id, equipmentId, workerId, workDate, sessionId, assignedAt, returnedAt, releaseReason, siteId, notes, updatedAt, deletedAt, revision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.equipmentId = try c.decode(UUID.self, forKey: .equipmentId)
        self.workerId = try c.decode(UUID.self, forKey: .workerId)
        self.workDate = try c.decode(WorkDate.self, forKey: .workDate)
        self.sessionId = try c.decodeIfPresent(UUID.self, forKey: .sessionId)
        self.assignedAt = try c.decode(Date.self, forKey: .assignedAt)
        self.returnedAt = try c.decodeIfPresent(Date.self, forKey: .returnedAt)
        self.releaseReason = try c.decodeIfPresent(String.self, forKey: .releaseReason)
        self.siteId = try c.decodeIfPresent(UUID.self, forKey: .siteId)
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        self.deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        self.revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 1
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(equipmentId, forKey: .equipmentId)
        try c.encode(workerId, forKey: .workerId)
        try c.encode(workDate, forKey: .workDate)
        try c.encodeIfPresent(sessionId, forKey: .sessionId)
        try c.encode(assignedAt, forKey: .assignedAt)
        try c.encodeIfPresent(returnedAt, forKey: .returnedAt)
        try c.encodeIfPresent(releaseReason, forKey: .releaseReason)
        try c.encodeIfPresent(siteId, forKey: .siteId)
        try c.encode(notes, forKey: .notes)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(deletedAt, forKey: .deletedAt)
        try c.encode(revision, forKey: .revision)
    }

    public var isActiveCustody: Bool {
        deletedAt == nil && returnedAt == nil
    }
}

public struct ShiftTimeRange: Codable, Sendable, Equatable, Hashable {
    public var startMinute: Int
    public var endMinute: Int

    public init(startMinute: Int, endMinute: Int) {
        self.startMinute = startMinute
        self.endMinute = endMinute
    }

    public var durationMinutes: Int { max(0, endMinute - startMinute) }

    public var formattedRangeVietnamese: String {
        "\(MinuteFormatter.formatClockVietnamese(startMinute))–\(MinuteFormatter.formatClockVietnamese(endMinute))"
    }

    public var formattedWallClockRangeVietnamese: String {
        "\(MinuteFormatter.formatWallClockVietnamese(startMinute))–\(MinuteFormatter.formatWallClockVietnamese(endMinute))"
    }
}

/// Site-scoped configurable three-shift schedule (v2.12.0).
/// Stable shift identities (`morning`, `afternoon`, `evening`) are independent of configured times.
public struct SiteShiftConfig: Codable, Sendable, Equatable, Hashable {
    public var morning: ShiftTimeRange
    public var afternoon: ShiftTimeRange
    public var evening: ShiftTimeRange

    public static let `default` = SiteShiftConfig(
        morning: ShiftTimeRange(startMinute: 7 * 60, endMinute: 11 * 60),    // 07:00–11:00
        afternoon: ShiftTimeRange(startMinute: 13 * 60, endMinute: 17 * 60), // 13:00–17:00
        evening: ShiftTimeRange(startMinute: 18 * 60, endMinute: 22 * 60)    // 18:00–22:00
    )

    public init(
        morning: ShiftTimeRange = SiteShiftConfig.default.morning,
        afternoon: ShiftTimeRange = SiteShiftConfig.default.afternoon,
        evening: ShiftTimeRange = SiteShiftConfig.default.evening
    ) {
        self.morning = morning
        self.afternoon = afternoon
        self.evening = evening
    }

    public func range(for shift: WorkShift) -> ShiftTimeRange {
        switch shift {
        case .morning: return morning
        case .afternoon: return afternoon
        case .evening: return evening
        }
    }

    public mutating func setRange(_ range: ShiftTimeRange, for shift: WorkShift) {
        switch shift {
        case .morning: morning = range
        case .afternoon: afternoon = range
        case .evening: evening = range
        }
    }

    /// Validates 5-minute increments, same-day bounds (00:00..23:55), positive durations, and non-overlapping order.
    public func validationError() -> String? {
        for shift in WorkShift.allCases {
            let r = range(for: shift)
            if r.startMinute < 0 || r.startMinute > 1430 || r.startMinute % 5 != 0 ||
               r.endMinute < 5 || r.endMinute > 1435 || r.endMinute % 5 != 0 {
                return "Giờ \(shift.displayNameVietnamese) phải là bội số 5 phút trong cùng ngày (00:00–23:55)"
            }
            if r.endMinute <= r.startMinute {
                return "Giờ kết thúc \(shift.displayNameVietnamese) phải lớn hơn giờ bắt đầu"
            }
        }
        if morning.endMinute > afternoon.startMinute {
            return "Khung giờ Ca sáng và Ca chiều không được chồng lấn nhau"
        }
        if afternoon.endMinute > evening.startMinute {
            return "Khung giờ Ca chiều và Ca tối không được chồng lấn nhau"
        }
        return nil
    }
}

public struct WorkSite: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var name: String
    public var normalizedName: String
    public var isActive: Bool
    /// Immutable marker identifying the original legacy default Site (formerly "Trịnh Xá")
    /// so legacy historical sessions with `siteId == nil` remain bound to this UUID across
    /// rename, archive, restore, synchronization, reinstall, and former-name reuse.
    public var isLegacyDefault: Bool?
    /// Site-scoped three-shift working hours configuration (v2.12.0). `nil` uses `SiteShiftConfig.default`.
    public var shiftConfig: SiteShiftConfig?
    public var lastUsedAt: Date?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var revision: Int

    public init(
        id: UUID = UUID(),
        name: String,
        isActive: Bool = true,
        isLegacyDefault: Bool? = nil,
        shiftConfig: SiteShiftConfig? = nil,
        lastUsedAt: Date? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        deletedAt: Date? = nil,
        revision: Int = 1
    ) {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = id
        self.name = cleaned
        self.normalizedName = VietnameseSearch.fold(cleaned)
        self.isActive = isActive
        self.isLegacyDefault = isLegacyDefault
        self.shiftConfig = shiftConfig
        self.lastUsedAt = lastUsedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.revision = revision
    }

    public var effectiveShiftConfig: SiteShiftConfig {
        if let cfg = shiftConfig, cfg.validationError() == nil {
            return cfg
        }
        return .default
    }

    public var isDeleted: Bool { deletedAt != nil }
    public var isArchived: Bool { !isDeleted && !isActive }
}

public struct SiteUsageStats: Sendable, Equatable {
    public let activeWorkersCount: Int
    public let activeEquipmentCount: Int
    public let activeSessionsCount: Int
    public let activeCustodyCount: Int
    public let totalHistoricalReferences: Int
    public let otherActiveSitesCount: Int

    public init(
        activeWorkersCount: Int,
        activeEquipmentCount: Int,
        activeSessionsCount: Int,
        activeCustodyCount: Int,
        totalHistoricalReferences: Int,
        otherActiveSitesCount: Int
    ) {
        self.activeWorkersCount = activeWorkersCount
        self.activeEquipmentCount = activeEquipmentCount
        self.activeSessionsCount = activeSessionsCount
        self.activeCustodyCount = activeCustodyCount
        self.totalHistoricalReferences = totalHistoricalReferences
        self.otherActiveSitesCount = otherActiveSitesCount
    }

    public var hasActiveBlockers: Bool {
        activeSessionsCount > 0 || activeCustodyCount > 0
    }

    public var isGenuinelyEmpty: Bool {
        totalHistoricalReferences == 0 && !hasActiveBlockers
    }

    public var canDeleteEmpty: Bool {
        isGenuinelyEmpty && otherActiveSitesCount > 0
    }

    public var canArchive: Bool {
        !hasActiveBlockers && otherActiveSitesCount > 0
    }
}

public enum SessionState: String, Codable, Sendable, Equatable {
    case active
    case completed
    case incomplete
}

/// Durable record of an explicit operator-approved equipment-time overlap exception for a specific
/// conflicting session and equipment code. Scoped strictly to `(conflictingSessionId, equipmentId)`
/// so previously approved check-in exceptions remain valid across app restart, synchronization, and
/// checkout without ever granting a blanket exemption for unrelated future conflicts.
public struct EquipmentOverlapApproval: Codable, Sendable, Equatable, Hashable {
    public let conflictingSessionId: UUID
    public let equipmentId: UUID
    public let approvedAt: Date

    public init(conflictingSessionId: UUID, equipmentId: UUID, approvedAt: Date) {
        self.conflictingSessionId = conflictingSessionId
        self.equipmentId = equipmentId
        self.approvedAt = approvedAt
    }
}

public struct AttendanceSession: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var workerId: UUID
    public var workDate: WorkDate
    /// Minutes from 00:00 (0...1439). nil if missing check-in.
    public var startMinute: Int?
    /// Minutes from 00:00 (1...1440 where 1440 is 24:00). nil if active or missing check-out.
    public var endMinute: Int?
    public var state: SessionState
    /// Explicit shift classification (`Ca sáng`, `Ca chiều`, `Ca tối`).
    /// `nil` for legacy/imported sessions unless explicitly assigned; resolved conservatively by `ShiftEngine`.
    public var shift: WorkShift?
    /// Operational shift date on which the shift began (distinct from calendar `workDate` for post-midnight segments
    /// of an overnight evening shift so payroll stays calendar-day bound while shift views keep one operational shift).
    public var shiftDate: WorkDate?
    /// Configured shift window start minute captured at creation time (v2.12.0) so later shift-settings edits
    /// never retroactively invalidate or alter already-recorded attendance sessions.
    public var shiftWindowStartMinute: Int?
    /// Configured shift window end minute captured at creation time (v2.12.0).
    public var shiftWindowEndMinute: Int?
    public var equipmentId: UUID?
    public var siteId: UUID?
    public var rawInputText: String?
    public var validationIssue: String?
    public var splitGroupId: UUID?
    /// Operator-approved equipment-time overlap exceptions scoped to specific conflicting session IDs.
    /// Optional for 100% backward compatibility with existing local and SQLite `payload_json` records.
    public var approvedEquipmentOverlaps: [EquipmentOverlapApproval]?
    /// Authorized future same-day checkout minute (`1...1435`, strictly `> startMinute`) on an `.active` session.
    /// While present, the session and its equipment custody remain active until this time arrives.
    public var scheduledEndMinute: Int?
    /// Timestamp when the operator authorized or last modified `scheduledEndMinute`.
    public var scheduledCheckoutAt: Date?
    /// Actual wall-clock timestamp when automatic scheduled checkout was processed (distinct from authorized `endMinute`).
    public var scheduledCheckoutExecutedAt: Date?
    public var source: RecordSource
    public var notes: String
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var revision: Int

    private enum CodingKeys: String, CodingKey {
        case id, workerId, workDate, startMinute, endMinute, state
        case shift, shiftDate, shiftWindowStartMinute, shiftWindowEndMinute
        case equipmentId, siteId, rawInputText, validationIssue
        case splitGroupId, approvedEquipmentOverlaps
        case scheduledEndMinute, scheduledCheckoutAt, scheduledCheckoutExecutedAt
        case source, notes, createdAt, updatedAt, deletedAt, revision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.workerId = try c.decode(UUID.self, forKey: .workerId)
        self.workDate = try c.decode(WorkDate.self, forKey: .workDate)
        self.startMinute = try c.decodeIfPresent(Int.self, forKey: .startMinute)
        self.endMinute = try c.decodeIfPresent(Int.self, forKey: .endMinute)
        self.state = try c.decode(SessionState.self, forKey: .state)
        self.shift = try c.decodeIfPresent(WorkShift.self, forKey: .shift)
        self.shiftDate = try c.decodeIfPresent(WorkDate.self, forKey: .shiftDate)
        self.shiftWindowStartMinute = try c.decodeIfPresent(Int.self, forKey: .shiftWindowStartMinute)
        self.shiftWindowEndMinute = try c.decodeIfPresent(Int.self, forKey: .shiftWindowEndMinute)
        self.equipmentId = try c.decodeIfPresent(UUID.self, forKey: .equipmentId)
        self.siteId = try c.decodeIfPresent(UUID.self, forKey: .siteId)
        self.rawInputText = try c.decodeIfPresent(String.self, forKey: .rawInputText)
        self.validationIssue = try c.decodeIfPresent(String.self, forKey: .validationIssue)
        self.splitGroupId = try c.decodeIfPresent(UUID.self, forKey: .splitGroupId)
        self.approvedEquipmentOverlaps = try c.decodeIfPresent([EquipmentOverlapApproval].self, forKey: .approvedEquipmentOverlaps)
        self.scheduledEndMinute = try c.decodeIfPresent(Int.self, forKey: .scheduledEndMinute)
        self.scheduledCheckoutAt = try c.decodeIfPresent(Date.self, forKey: .scheduledCheckoutAt)
        self.scheduledCheckoutExecutedAt = try c.decodeIfPresent(Date.self, forKey: .scheduledCheckoutExecutedAt)
        self.source = try c.decodeIfPresent(RecordSource.self, forKey: .source) ?? .iosApp
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        self.deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        self.revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 1
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(workerId, forKey: .workerId)
        try c.encode(workDate, forKey: .workDate)
        try c.encode(startMinute, forKey: .startMinute)
        try c.encode(endMinute, forKey: .endMinute)
        try c.encode(state, forKey: .state)
        try c.encodeIfPresent(shift, forKey: .shift)
        try c.encodeIfPresent(shiftDate, forKey: .shiftDate)
        try c.encodeIfPresent(shiftWindowStartMinute, forKey: .shiftWindowStartMinute)
        try c.encodeIfPresent(shiftWindowEndMinute, forKey: .shiftWindowEndMinute)
        try c.encode(equipmentId, forKey: .equipmentId)
        try c.encode(siteId, forKey: .siteId)
        try c.encodeIfPresent(rawInputText, forKey: .rawInputText)
        try c.encodeIfPresent(validationIssue, forKey: .validationIssue)
        try c.encodeIfPresent(splitGroupId, forKey: .splitGroupId)
        try c.encodeIfPresent(approvedEquipmentOverlaps, forKey: .approvedEquipmentOverlaps)
        // Explicitly encode `scheduledEndMinute` (including `nil` -> JSON null) so cancellations are unambiguous on the wire.
        try c.encode(scheduledEndMinute, forKey: .scheduledEndMinute)
        try c.encodeIfPresent(scheduledCheckoutAt, forKey: .scheduledCheckoutAt)
        try c.encodeIfPresent(scheduledCheckoutExecutedAt, forKey: .scheduledCheckoutExecutedAt)
        try c.encode(source, forKey: .source)
        try c.encode(notes, forKey: .notes)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(deletedAt, forKey: .deletedAt)
        try c.encode(revision, forKey: .revision)
    }

    public init(
        id: UUID = UUID(),
        workerId: UUID,
        workDate: WorkDate,
        startMinute: Int?,
        endMinute: Int?,
        state: SessionState,
        shift: WorkShift? = nil,
        shiftDate: WorkDate? = nil,
        shiftWindowStartMinute: Int? = nil,
        shiftWindowEndMinute: Int? = nil,
        equipmentId: UUID? = nil,
        siteId: UUID? = nil,
        rawInputText: String? = nil,
        validationIssue: String? = nil,
        splitGroupId: UUID? = nil,
        approvedEquipmentOverlaps: [EquipmentOverlapApproval]? = nil,
        scheduledEndMinute: Int? = nil,
        scheduledCheckoutAt: Date? = nil,
        scheduledCheckoutExecutedAt: Date? = nil,
        source: RecordSource = .iosApp,
        notes: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        deletedAt: Date? = nil,
        revision: Int = 1
    ) {
        self.id = id
        self.workerId = workerId
        self.workDate = workDate
        self.startMinute = startMinute
        self.endMinute = endMinute
        self.state = state
        self.shift = shift
        self.shiftDate = shiftDate
        self.shiftWindowStartMinute = shiftWindowStartMinute
        self.shiftWindowEndMinute = shiftWindowEndMinute
        self.equipmentId = equipmentId
        self.siteId = siteId
        self.rawInputText = rawInputText
        self.validationIssue = validationIssue
        self.splitGroupId = splitGroupId
        self.approvedEquipmentOverlaps = approvedEquipmentOverlaps
        self.scheduledEndMinute = scheduledEndMinute
        self.scheduledCheckoutAt = scheduledCheckoutAt
        self.scheduledCheckoutExecutedAt = scheduledCheckoutExecutedAt
        self.source = source
        self.notes = notes
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.revision = revision
    }

    public var isDeleted: Bool { deletedAt != nil }
    public var hasScheduledCheckout: Bool { !isDeleted && state == .active && scheduledEndMinute != nil }

    /// Operational shift date (falls back to calendar `workDate` for legacy or non-overnight sessions).
    public var effectiveShiftDate: WorkDate { shiftDate ?? workDate }

    /// Returns the set of specific conflicting session IDs previously approved by the operator
    /// for `equipmentId` on this session. Never applies to different equipment codes.
    public func approvedConflictSessionIds(for equipmentId: UUID) -> Set<UUID> {
        guard let approvals = approvedEquipmentOverlaps else { return [] }
        return Set(approvals.filter { $0.equipmentId == equipmentId }.map(\.conflictingSessionId))
    }

    /// Exact duration in minutes only for valid completed sessions.
    public var durationMinutes: Int? {
        guard !isDeleted,
              state == .completed,
              let start = startMinute,
              let end = endMinute,
              start >= 0,
              end <= 1440,
              end > start else {
            return nil
        }
        return end - start
    }

    /// Read-only display string (e.g. "7h30-11h30" or "13h – Đang làm").
    public var formattedRangeVietnamese: String {
        switch state {
        case .completed:
            if let s = startMinute, let e = endMinute {
                return "\(MinuteFormatter.formatClockVietnamese(s))-\(MinuteFormatter.formatClockVietnamese(e))"
            }
            return rawInputText ?? "?"
        case .active:
            if let s = startMinute {
                return "\(MinuteFormatter.formatClockVietnamese(s)) – Đang làm"
            }
            return "Đang làm"
        case .incomplete:
            if let raw = rawInputText, !raw.isEmpty {
                return raw
            }
            if let s = startMinute, endMinute == nil {
                return "\(MinuteFormatter.formatClockVietnamese(s))-?"
            }
            if startMinute == nil, let e = endMinute {
                return "?-\(MinuteFormatter.formatClockVietnamese(e))"
            }
            return "Thiếu giờ"
        }
    }

    /// Concise canonical editable representation that always round-trips through `SessionTextParser`
    /// (e.g. "7h30-11h30", "13h-" for active sessions, "17h-?" for incomplete sessions).
    public var formattedEditableVietnamese: String {
        switch state {
        case .completed:
            if let s = startMinute, let e = endMinute {
                return "\(MinuteFormatter.formatClockVietnamese(s))-\(MinuteFormatter.formatClockVietnamese(e))"
            }
            return rawInputText ?? "?"
        case .active:
            if let s = startMinute {
                if let sched = scheduledEndMinute {
                    return "\(MinuteFormatter.formatClockVietnamese(s))-\(MinuteFormatter.formatClockVietnamese(sched))"
                }
                return "\(MinuteFormatter.formatClockVietnamese(s))-"
            }
            return "Đang làm"
        case .incomplete:
            if let s = startMinute, endMinute == nil {
                return "\(MinuteFormatter.formatClockVietnamese(s))-?"
            }
            if startMinute == nil, let e = endMinute {
                return "?-\(MinuteFormatter.formatClockVietnamese(e))"
            }
            return rawInputText ?? "Thiếu giờ"
        }
    }
}

public struct PaymentDayAllocation: Codable, Sendable, Equatable {
    public let workDate: WorkDate
    public let amountVND: Int

    public init(workDate: WorkDate, amountVND: Int) {
        self.workDate = workDate
        self.amountVND = amountVND
    }
}

public struct PaymentRecord: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var workerId: UUID
    /// Exact cycle start date (`YYYY-MM-DD`). Preserves historical Monday–Sunday payments verbatim
    /// AND supports Sunday–Saturday or arbitrary custom 7-day cycles without normalizing to Monday.
    public var weekStart: WorkDate
    /// Optional explicit inclusive cycle end date (defaults to `weekStart + 6 days`).
    public var cycleEnd: WorkDate?
    public var amountVND: Int
    public var paidAt: Date
    public var note: String
    public var idempotencyKey: String
    /// Deterministic oldest-outstanding-day-first allocation preventing duplicate payment across overlapping cycles.
    /// `nil` on legacy historical payments created before v2.6.0 (preserved without inventing allocations).
    public var allocations: [PaymentDayAllocation]?
    public var isVoided: Bool
    public var voidedAt: Date?
    public var voidReason: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var revision: Int

    public var effectiveCycleEnd: WorkDate {
        // Preserve legacy 7-day semantics for pre-v2.12.0 payment records that omitted explicit `cycleEnd`
        // (e.g. a legacy Dec 27 payment covered Dec 27..Jan 2 = +6 days, NOT the 8-day Dec 27..Jan 3 transitional cycle).
        cycleEnd ?? weekStart.addingDays(6)
    }

    public init(
        id: UUID = UUID(),
        workerId: UUID,
        weekStart: WorkDate,
        cycleEnd: WorkDate? = nil,
        amountVND: Int,
        paidAt: Date = Date(),
        note: String = "",
        idempotencyKey: String = UUID().uuidString,
        allocations: [PaymentDayAllocation]? = nil,
        isVoided: Bool = false,
        voidedAt: Date? = nil,
        voidReason: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        revision: Int = 1
    ) {
        self.id = id
        self.workerId = workerId
        self.weekStart = weekStart
        self.cycleEnd = cycleEnd
        self.amountVND = amountVND
        self.paidAt = paidAt
        self.note = note
        self.idempotencyKey = idempotencyKey
        self.allocations = allocations
        self.isVoided = isVoided
        self.voidedAt = voidedAt
        self.voidReason = voidReason
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.revision = revision
    }
}

public struct PayrollRule: Identifiable, Codable, Sendable, Equatable {
    /// System-wide invariant: upward daily wage rounding is permanently fixed to 1,000 VND
    /// for all historical, present, and future dates, including custom payroll rules (`v2.7.6`).
    public static let universalRoundingStepVND: Int = 1_000

    public let id: UUID
    public var effectiveFrom: WorkDate
    public var thresholdMinutes: Int
    public var rateBelowThresholdVND: Int
    public var rateAtOrAboveThresholdVND: Int
    public var roundingStepVND: Int
    public var createdAt: Date
    public var updatedAt: Date
    public var revision: Int

    public init(
        id: UUID = UUID(),
        effectiveFrom: WorkDate = WorkDate(year: 2020, month: 1, day: 1),
        thresholdMinutes: Int = 480,
        rateBelowThresholdVND: Int = 25_000,
        rateAtOrAboveThresholdVND: Int = 30_000,
        roundingStepVND: Int = 1_000,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        revision: Int = 1
    ) {
        self.id = id
        self.effectiveFrom = effectiveFrom
        self.thresholdMinutes = thresholdMinutes
        self.rateBelowThresholdVND = rateBelowThresholdVND
        self.rateAtOrAboveThresholdVND = rateAtOrAboveThresholdVND
        self.roundingStepVND = roundingStepVND
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.revision = revision
    }

    /// Baseline universal rule (effective 2020-01-01 onward): 25,000 / 30,000 VND/h,
    /// rounded upward to nearest 1,000 VND (v2.7.5 universal rounding policy).
    public static let v1Default = PayrollRule(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
        effectiveFrom: WorkDate(year: 2020, month: 1, day: 1),
        thresholdMinutes: 480,
        rateBelowThresholdVND: 25_000,
        rateAtOrAboveThresholdVND: 30_000,
        roundingStepVND: 1_000,
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
        revision: 1
    )

    /// Active v2.6.0+ rule (effective 2026-12-20 onward): 25,000 / 30,000 VND/h, rounded upward to nearest 1,000 VND.
    public static let v2Default = PayrollRule(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
        effectiveFrom: WorkDate(year: 2026, month: 12, day: 20),
        thresholdMinutes: 480,
        rateBelowThresholdVND: 25_000,
        rateAtOrAboveThresholdVND: 30_000,
        roundingStepVND: 1_000,
        createdAt: Date(timeIntervalSince1970: 1_797_724_800),
        updatedAt: Date(timeIntervalSince1970: 1_797_724_800),
        revision: 1
    )

    public static let defaultRules: [PayrollRule] = [.v1Default, .v2Default]

    /// Normalizes ALL payroll rules (both built-in and custom) so upward daily wage rounding is
    /// strictly fixed to `PayrollRule.universalRoundingStepVND` (1,000 VND) across all dates,
    /// ensuring legacy snapshots, custom rules, backup restores, and stale sync payloads can never
    /// reintroduce a different rounding increment while preserving custom rates and thresholds.
    public static func ensuringCurrentDefaults(in rules: [PayrollRule]) -> [PayrollRule] {
        if rules.isEmpty { return defaultRules }
        let normalized = rules.map { rule -> PayrollRule in
            if rule.roundingStepVND != universalRoundingStepVND {
                var upgraded = rule
                upgraded.roundingStepVND = universalRoundingStepVND
                return upgraded
            }
            return rule
        }
        if normalized.count == 1 && normalized[0].id == v1Default.id {
            return [normalized[0], v2Default]
        }
        return normalized
    }
}

public struct AuditEvent: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var entityType: String
    public var entityId: String
    public var action: String
    public var timestamp: Date
    public var source: RecordSource
    public var summary: String
    public var beforeJSON: String?
    public var afterJSON: String?

    public init(
        id: UUID = UUID(),
        entityType: String,
        entityId: String,
        action: String,
        timestamp: Date = Date(),
        source: RecordSource = .iosApp,
        summary: String,
        beforeJSON: String? = nil,
        afterJSON: String? = nil
    ) {
        self.id = id
        self.entityType = entityType
        self.entityId = entityId
        self.action = action
        self.timestamp = timestamp
        self.source = source
        self.summary = summary
        self.beforeJSON = beforeJSON
        self.afterJSON = afterJSON
    }
}

public enum SyncMutationEntity: String, Codable, Sendable, Equatable, CaseIterable {
    case worker
    case equipment
    case equipmentAssignment
    case workSite
    case session
    case payment
    case payrollRule
    case shiftSchedule
}

/// Outbox entry for a local change awaiting transactional commit to the self-hosted server.
/// Every local write generates a fresh `operationId` while preserving the original `baseRevision`
/// from the last server-acknowledged state so retries are idempotent AND concurrent in-flight edits
/// are never dropped when an older operation completes.
/// Durable authorization proof for an offline-created Scheduled Checkout on a `.session` mutation.
/// Preserved across outbox coalescing ONLY when local execution completes the exact authorized
/// `(workDate, scheduledEndMinute, authorizedAt)` — cleared on cancel, manual edit, or manual checkout
/// so an ordinary historical edit can never masquerade as a previously authorized offline schedule.
public struct OfflineScheduledCheckoutAuthorization: Codable, Sendable, Equatable {
    public let authorizationId: UUID
    public let workDate: WorkDate
    public let scheduledEndMinute: Int
    public let authorizedAt: Date

    public init(
        authorizationId: UUID = UUID(),
        workDate: WorkDate,
        scheduledEndMinute: Int,
        authorizedAt: Date
    ) {
        self.authorizationId = authorizationId
        self.workDate = workDate
        self.scheduledEndMinute = scheduledEndMinute
        self.authorizedAt = authorizedAt
    }
}

public struct PendingMutation: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var operationId: UUID
    public var entity: SyncMutationEntity
    public var entityId: UUID
    public var baseRevision: Int
    public var localUpdatedAt: Date
    public var workDate: WorkDate?
    public var workerId: UUID?
    /// Transient outbox confirmation guard for newly created `.payment` records:
    /// captures the exact outstanding balance confirmed by the operator so offline/restarted
    /// synchronization submits it intact to the server without polluting `PaymentRecord` history.
    public var expectedOutstandingVND: Int?
    /// Transient outbox operator approval flag for same-day future-start `.session` records:
    /// persists explicit operator authorization across offline storage, coalescing, and app restarts
    /// bound to the exact authorized `(approvedFutureStartWorkDate, approvedFutureStartMinute)`.
    public var allowFutureStartToday: Bool?
    public var approvedFutureStartWorkDate: WorkDate?
    public var approvedFutureStartMinute: Int?
    /// Transient outbox flag sent strictly on intentional `.workSite` restoration so stale offline
    /// edits or conflict retries can never implicitly reactivate an archived Site on the server.
    public var explicitSiteRestore: Bool?
    /// Durable authorization evidence for an offline Scheduled Checkout preserved across coalescing
    /// so server reconciliation after automatic midnight rollover can distinguish authorized schedules
    /// from ordinary historical attendance edits without trusting raw execution timestamps alone.
    public var offlineScheduledAuthorization: OfflineScheduledCheckoutAuthorization?

    public init(
        id: UUID = UUID(),
        operationId: UUID = UUID(),
        entity: SyncMutationEntity,
        entityId: UUID,
        baseRevision: Int,
        localUpdatedAt: Date = Date(),
        workDate: WorkDate? = nil,
        workerId: UUID? = nil,
        expectedOutstandingVND: Int? = nil,
        allowFutureStartToday: Bool? = nil,
        approvedFutureStartWorkDate: WorkDate? = nil,
        approvedFutureStartMinute: Int? = nil,
        explicitSiteRestore: Bool? = nil,
        offlineScheduledAuthorization: OfflineScheduledCheckoutAuthorization? = nil
    ) {
        self.id = id
        self.operationId = operationId
        self.entity = entity
        self.entityId = entityId
        self.baseRevision = baseRevision
        self.localUpdatedAt = localUpdatedAt
        self.workDate = workDate
        self.workerId = workerId
        self.expectedOutstandingVND = expectedOutstandingVND
        self.allowFutureStartToday = allowFutureStartToday
        self.approvedFutureStartWorkDate = approvedFutureStartWorkDate
        self.approvedFutureStartMinute = approvedFutureStartMinute
        self.explicitSiteRestore = explicitSiteRestore
        self.offlineScheduledAuthorization = offlineScheduledAuthorization
    }

    /// Returns `true` ONLY when this mutation carries valid offline scheduled-checkout authorization
    /// matching the live completed session's exact `(workDate, endMinute, scheduledCheckoutAt)`.
    public func isOfflineScheduledAuthorizationValid(for session: AttendanceSession) -> Bool {
        guard entity == .session,
              let auth = offlineScheduledAuthorization,
              !session.isDeleted,
              session.state == .completed,
              session.workDate == auth.workDate,
              session.endMinute == auth.scheduledEndMinute,
              session.scheduledCheckoutAt == auth.authorizedAt,
              session.scheduledCheckoutExecutedAt != nil else {
            return false
        }
        return true
    }

    /// Returns `true` only when this mutation holds valid future-start approval bound to the
    /// exact active session timing (or legacy Build 27–29 persisted outbox approval).
    public func isFutureStartApproved(for session: AttendanceSession) -> Bool {
        guard entity == .session,
              allowFutureStartToday == true,
              !session.isDeleted,
              session.state == .active,
              let startMin = session.startMinute else {
            return false
        }
        if let boundDate = approvedFutureStartWorkDate, let boundMin = approvedFutureStartMinute {
            return session.workDate == boundDate && startMin == boundMin
        }
        return true
    }

    private enum CodingKeys: String, CodingKey {
        case id, operationId, entity, entityId, baseRevision, localUpdatedAt, workDate, workerId, expectedOutstandingVND, allowFutureStartToday, approvedFutureStartWorkDate, approvedFutureStartMinute, explicitSiteRestore, offlineScheduledAuthorization
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(UUID.self, forKey: .id)
        self.id = id
        self.operationId = try c.decodeIfPresent(UUID.self, forKey: .operationId) ?? id
        self.entity = try c.decode(SyncMutationEntity.self, forKey: .entity)
        self.entityId = try c.decode(UUID.self, forKey: .entityId)
        self.baseRevision = try c.decode(Int.self, forKey: .baseRevision)
        self.localUpdatedAt = try c.decode(Date.self, forKey: .localUpdatedAt)
        self.workDate = try c.decodeIfPresent(WorkDate.self, forKey: .workDate)
        self.workerId = try c.decodeIfPresent(UUID.self, forKey: .workerId)
        self.expectedOutstandingVND = try c.decodeIfPresent(Int.self, forKey: .expectedOutstandingVND)
        self.allowFutureStartToday = try c.decodeIfPresent(Bool.self, forKey: .allowFutureStartToday)
        self.approvedFutureStartWorkDate = try c.decodeIfPresent(WorkDate.self, forKey: .approvedFutureStartWorkDate)
        self.approvedFutureStartMinute = try c.decodeIfPresent(Int.self, forKey: .approvedFutureStartMinute)
        self.explicitSiteRestore = try c.decodeIfPresent(Bool.self, forKey: .explicitSiteRestore)
        self.offlineScheduledAuthorization = try c.decodeIfPresent(OfflineScheduledCheckoutAuthorization.self, forKey: .offlineScheduledAuthorization)
    }
}

public enum SyncConflictKind: String, Codable, Sendable, Equatable {
    case sameRecordRevision = "same_record_revision"
    case businessRuleCrossRecord = "business_rule_cross_record"
    case rejectedLocalCreation = "rejected_local_creation"
    case invalidRemotePayload = "invalid_remote_payload"
}

public enum ConflictResolutionChoice: String, Codable, Sendable, Equatable {
    case keepLocal
    case keepRemote
    case discardLocalAndAcceptServer
    case discardLocal
    case retryLocal

    public var displayTitleVietnamese: String {
        switch self {
        case .keepLocal: return "Giữ bản trên iPhone"
        case .keepRemote: return "Áp dụng bản máy chủ"
        case .discardLocalAndAcceptServer: return "Hủy bản lỗi cục bộ & nhận máy chủ"
        case .discardLocal: return "Gỡ bản cục bộ (lưu nhật ký)"
        case .retryLocal: return "Thử đồng bộ lại"
        }
    }
}

public struct SyncConflict: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var entity: SyncMutationEntity
    public var entityId: UUID
    public var workerId: UUID?
    public var workDate: WorkDate?
    public var conflictKind: SyncConflictKind
    public var conflictingServerEntityId: UUID?
    /// Authoritative revision of THIS `entityId` on the server (0 for cross-record conflicts or rejected creations).
    public var serverRevision: Int
    public var title: String
    public var localDescription: String
    public var remoteDescription: String
    public var localPayloadJSON: String
    public var remotePayloadJSON: String
    public var detectedAt: Date

    public init(
        id: UUID = UUID(),
        entity: SyncMutationEntity,
        entityId: UUID,
        workerId: UUID? = nil,
        workDate: WorkDate? = nil,
        conflictKind: SyncConflictKind = .sameRecordRevision,
        conflictingServerEntityId: UUID? = nil,
        serverRevision: Int = 0,
        title: String,
        localDescription: String,
        remoteDescription: String,
        localPayloadJSON: String,
        remotePayloadJSON: String,
        detectedAt: Date = Date()
    ) {
        self.id = id
        self.entity = entity
        self.entityId = entityId
        self.workerId = workerId
        self.workDate = workDate
        self.conflictKind = conflictKind
        self.conflictingServerEntityId = conflictingServerEntityId
        self.serverRevision = serverRevision
        self.title = title
        self.localDescription = localDescription
        self.remoteDescription = remoteDescription
        self.localPayloadJSON = localPayloadJSON
        self.remotePayloadJSON = remotePayloadJSON
        self.detectedAt = detectedAt
    }

    public var hasValidRemotePayload: Bool {
        let trimmed = remotePayloadJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != "{}" && trimmed != "null"
    }

    /// Valid resolution options for this specific conflict type.
    public var allowedChoices: [ConflictResolutionChoice] {
        switch conflictKind {
        case .sameRecordRevision:
            return hasValidRemotePayload ? [.keepLocal, .keepRemote] : [.keepLocal]
        case .businessRuleCrossRecord:
            return hasValidRemotePayload ? [.discardLocalAndAcceptServer] : [.discardLocal]
        case .rejectedLocalCreation:
            return [.discardLocal, .retryLocal]
        case .invalidRemotePayload:
            return serverRevision > 0 ? [.keepLocal, .discardLocal] : [.discardLocal]
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, entity, entityId, workerId, workDate, conflictKind, conflictingServerEntityId, serverRevision, title, localDescription, remoteDescription, localPayloadJSON, remotePayloadJSON, detectedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.entity = try c.decode(SyncMutationEntity.self, forKey: .entity)
        let eid = try c.decode(UUID.self, forKey: .entityId)
        self.entityId = eid
        self.workerId = try c.decodeIfPresent(UUID.self, forKey: .workerId)
        self.workDate = try c.decodeIfPresent(WorkDate.self, forKey: .workDate)
        let conflictingId = try c.decodeIfPresent(UUID.self, forKey: .conflictingServerEntityId)
        self.conflictingServerEntityId = conflictingId
        if let kind = try c.decodeIfPresent(SyncConflictKind.self, forKey: .conflictKind) {
            self.conflictKind = kind
        } else if let conflictingId, conflictingId != eid {
            self.conflictKind = .businessRuleCrossRecord
        } else {
            self.conflictKind = .sameRecordRevision
        }
        self.serverRevision = try c.decodeIfPresent(Int.self, forKey: .serverRevision) ?? 0
        self.title = try c.decode(String.self, forKey: .title)
        self.localDescription = try c.decode(String.self, forKey: .localDescription)
        self.remoteDescription = try c.decode(String.self, forKey: .remoteDescription)
        self.localPayloadJSON = try c.decode(String.self, forKey: .localPayloadJSON)
        self.remotePayloadJSON = try c.decode(String.self, forKey: .remotePayloadJSON)
        self.detectedAt = try c.decode(Date.self, forKey: .detectedAt)
    }
}

public struct SyncMetadata: Codable, Sendable, Equatable {
    public var serverBaseURL: String?
    public var deviceId: String?
    public var lastSyncSeq: Int64
    public var lastSyncedAt: Date?
    public var lastError: String?
    /// Build 10 (Sec 15C): Tracks whether an existing Build 8/9 client has performed its one-time
    /// shift-schedule backfill pull so previously skipped `shift_schedules` are recovered without resetting `lastSyncSeq`.
    public var didBackfillShiftSchedules: Bool
    /// Build 21 (v2.5.0): Tracks whether a client upgraded from Build <=20 (whose sync cursor may have
    /// already passed server Site-ownership migration entries before decoding `siteId`) has backfilled
    /// authoritative `siteId` values from the server without resetting `lastSyncSeq` or losing local edits.
    public var didBackfillSiteOwnership: Bool

    public init(
        serverBaseURL: String? = nil,
        deviceId: String? = nil,
        lastSyncSeq: Int64 = 0,
        lastSyncedAt: Date? = nil,
        lastError: String? = nil,
        didBackfillShiftSchedules: Bool = false,
        didBackfillSiteOwnership: Bool = false
    ) {
        self.serverBaseURL = serverBaseURL
        self.deviceId = deviceId
        self.lastSyncSeq = lastSyncSeq
        self.lastSyncedAt = lastSyncedAt
        self.lastError = lastError
        self.didBackfillShiftSchedules = didBackfillShiftSchedules
        self.didBackfillSiteOwnership = didBackfillSiteOwnership
    }

    private enum CodingKeys: String, CodingKey {
        case serverBaseURL, deviceId, lastSyncSeq, lastSyncedAt, lastError, didBackfillShiftSchedules, didBackfillSiteOwnership
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.serverBaseURL = try c.decodeIfPresent(String.self, forKey: .serverBaseURL)
        self.deviceId = try c.decodeIfPresent(String.self, forKey: .deviceId)
        self.lastSyncSeq = try c.decodeIfPresent(Int64.self, forKey: .lastSyncSeq) ?? 0
        self.lastSyncedAt = try c.decodeIfPresent(Date.self, forKey: .lastSyncedAt)
        self.lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        self.didBackfillShiftSchedules = try c.decodeIfPresent(Bool.self, forKey: .didBackfillShiftSchedules) ?? false
        self.didBackfillSiteOwnership = try c.decodeIfPresent(Bool.self, forKey: .didBackfillSiteOwnership) ?? false
    }
}

public struct DatabaseSnapshot: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 4

    public var schemaVersion: Int
    public var workers: [Worker]
    public var equipment: [Equipment]
    public var equipmentAssignments: [EquipmentAssignment]
    public var sites: [WorkSite]
    public var sessions: [AttendanceSession]
    public var payments: [PaymentRecord]
    public var payrollRules: [PayrollRule]
    public var shiftSchedules: [ShiftScheduleConfig]
    public var auditLog: [AuditEvent]
    public var pendingMutations: [PendingMutation]
    public var conflicts: [SyncConflict]
    public var syncMetadata: SyncMetadata

    public init(
        schemaVersion: Int = DatabaseSnapshot.currentSchemaVersion,
        workers: [Worker] = [],
        equipment: [Equipment] = [],
        equipmentAssignments: [EquipmentAssignment] = [],
        sites: [WorkSite] = [],
        sessions: [AttendanceSession] = [],
        payments: [PaymentRecord] = [],
        payrollRules: [PayrollRule] = PayrollRule.defaultRules,
        shiftSchedules: [ShiftScheduleConfig] = [],
        auditLog: [AuditEvent] = [],
        pendingMutations: [PendingMutation] = [],
        conflicts: [SyncConflict] = [],
        syncMetadata: SyncMetadata = SyncMetadata()
    ) {
        self.schemaVersion = schemaVersion
        self.workers = workers
        self.equipment = equipment
        self.equipmentAssignments = equipmentAssignments
        self.sites = sites
        self.sessions = sessions
        self.payments = payments
        self.payrollRules = PayrollRule.ensuringCurrentDefaults(in: payrollRules)
        self.shiftSchedules = shiftSchedules
        self.auditLog = auditLog
        self.pendingMutations = pendingMutations
        self.conflicts = conflicts
        self.syncMetadata = syncMetadata
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, workers, equipment, equipmentAssignments, sites, sessions, payments, payrollRules, shiftSchedules, auditLog, pendingMutations, conflicts, syncMetadata
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.workers = try c.decodeIfPresent([Worker].self, forKey: .workers) ?? []
        self.equipment = try c.decodeIfPresent([Equipment].self, forKey: .equipment) ?? []
        self.equipmentAssignments = try c.decodeIfPresent([EquipmentAssignment].self, forKey: .equipmentAssignments) ?? []
        self.sites = try c.decodeIfPresent([WorkSite].self, forKey: .sites) ?? []
        self.sessions = try c.decodeIfPresent([AttendanceSession].self, forKey: .sessions) ?? []
        self.payments = try c.decodeIfPresent([PaymentRecord].self, forKey: .payments) ?? []
        let rules = try c.decodeIfPresent([PayrollRule].self, forKey: .payrollRules) ?? []
        self.payrollRules = rules.isEmpty ? PayrollRule.defaultRules : rules
        self.shiftSchedules = try c.decodeIfPresent([ShiftScheduleConfig].self, forKey: .shiftSchedules) ?? []
        self.auditLog = try c.decodeIfPresent([AuditEvent].self, forKey: .auditLog) ?? []
        self.pendingMutations = try c.decodeIfPresent([PendingMutation].self, forKey: .pendingMutations) ?? []
        self.conflicts = try c.decodeIfPresent([SyncConflict].self, forKey: .conflicts) ?? []
        self.syncMetadata = try c.decodeIfPresent(SyncMetadata.self, forKey: .syncMetadata) ?? SyncMetadata()
    }
}
