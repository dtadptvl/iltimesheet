import Foundation

// MARK: - Transport & Auth Protocols

public struct HTTPResponse: Sendable {
    public let statusCode: Int
    public let body: Data

    public init(statusCode: Int, body: Data) {
        self.statusCode = statusCode
        self.body = body
    }
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponse
}

public final class URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> HTTPResponse {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SyncError.invalidResponse("Phản hồi HTTP không hợp lệ.")
        }
        return HTTPResponse(statusCode: http.statusCode, body: data)
    }
}

public protocol BearerTokenProvider: Sendable {
    func currentBearerToken() async throws -> String
}

// MARK: - Sync Errors & Outcomes

public enum SyncError: LocalizedError, Sendable, Equatable {
    case notAuthenticated
    case unauthorized(String)
    case upgradeRequired(String)
    case invalidServerURL(String)
    case networkFailure(String)
    case httpError(statusCode: Int, message: String)
    case invalidResponse(String)
    case conflictNotFound
    case invalidConflictResolution(String)

    public var isTransientRetryable: Bool {
        switch self {
        case .networkFailure:
            return true
        case .httpError(let code, _):
            return code == 408 || code == 429 || (500...599).contains(code)
        case .notAuthenticated, .unauthorized, .upgradeRequired, .invalidServerURL, .invalidResponse, .conflictNotFound, .invalidConflictResolution:
            return false
        }
    }

    public var isPermanentAuthFailure: Bool {
        switch self {
        case .notAuthenticated, .unauthorized:
            return true
        case .upgradeRequired, .invalidServerURL, .networkFailure, .httpError, .invalidResponse, .conflictNotFound, .invalidConflictResolution:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .notAuthenticated:
            return "Thiết bị chưa được ghép nối với máy chủ IL Timesheet."
        case .unauthorized(let msg):
            return msg.isEmpty ? "Phiên thiết bị hết hạn hoặc đã bị thu hồi. Vui lòng ghép nối lại." : msg
        case .upgradeRequired(let msg):
            return msg.isEmpty ? "Phiên bản ứng dụng đã cũ. Vui lòng cập nhật IL Timesheet lên bản mới nhất để tiếp tục đồng bộ." : msg
        case .invalidServerURL(let url):
            return "Địa chỉ máy chủ không hợp lệ: \(url)"
        case .networkFailure(let msg):
            return "Không thể kết nối máy chủ: \(msg)"
        case .httpError(let code, let msg):
            return "Lỗi máy chủ (\(code)): \(msg)"
        case .invalidResponse(let msg):
            return "Dữ liệu máy chủ không hợp lệ: \(msg)"
        case .conflictNotFound:
            return "Không tìm thấy xung đột cần xử lý."
        case .invalidConflictResolution(let msg):
            return msg
        }
    }
}

// MARK: - Wire Protocol Models

private final class FallbackISO8601Parser: @unchecked Sendable {
    static let shared = FallbackISO8601Parser()
    private let lock = NSLock()
    private let frac: ISO8601DateFormatter
    private let plain: ISO8601DateFormatter

    private init() {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.frac = f
        let p = ISO8601DateFormatter()
        p.formatOptions = [.withInternetDateTime]
        self.plain = p
    }

    func parse(_ raw: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return frac.date(from: raw) ?? plain.date(from: raw)
    }
}

public enum SelfHostedJSONCodec {
    /// Zero-ICU, thread-safe UTC ISO-8601 formatter matching `ISO8601DateFormatter`
    /// (`YYYY-MM-DDTHH:mm:ss.SSSZ`), ~200x faster than allocating `ISO8601DateFormatter` per `Date`.
    public static func formatISO8601UTC(_ date: Date) -> String {
        let totalMillis = Int64((date.timeIntervalSince1970 * 1000.0).rounded())
        var secs = totalMillis / 1000
        var ms = Int(totalMillis % 1000)
        if ms < 0 {
            ms += 1000
            secs -= 1
        }
        var t = time_t(secs)
        var tmStruct = tm()
        gmtime_r(&t, &tmStruct)
        let year = Int(tmStruct.tm_year) + 1900
        let month = Int(tmStruct.tm_mon) + 1
        let day = Int(tmStruct.tm_mday)
        let hour = Int(tmStruct.tm_hour)
        let minute = Int(tmStruct.tm_min)
        let second = Int(tmStruct.tm_sec)

        var buf = [UInt8](repeating: 0, count: 24)
        @inline(__always) func put2(_ idx: Int, _ val: Int) {
            buf[idx] = UInt8(48 + (val / 10) % 10)
            buf[idx + 1] = UInt8(48 + val % 10)
        }
        @inline(__always) func put4(_ idx: Int, _ val: Int) {
            buf[idx] = UInt8(48 + (val / 1000) % 10)
            buf[idx + 1] = UInt8(48 + (val / 100) % 10)
            buf[idx + 2] = UInt8(48 + (val / 10) % 10)
            buf[idx + 3] = UInt8(48 + val % 10)
        }
        put4(0, year)
        buf[4] = 45 // '-'
        put2(5, month)
        buf[7] = 45 // '-'
        put2(8, day)
        buf[10] = 84 // 'T'
        put2(11, hour)
        buf[13] = 58 // ':'
        put2(14, minute)
        buf[16] = 58 // ':'
        put2(17, second)
        buf[19] = 46 // '.'
        buf[20] = UInt8(48 + (ms / 100) % 10)
        buf[21] = UInt8(48 + (ms / 10) % 10)
        buf[22] = UInt8(48 + ms % 10)
        buf[23] = 90 // 'Z'
        return String(decoding: buf, as: UTF8.self)
    }

    /// Fast zero-ICU parser for standard UTC/offset ISO-8601 strings (`YYYY-MM-DDTHH:mm:ss(.fff)?(Z|+HH:MM|-HH:MM)`),
    /// with automatic fallback to `FallbackISO8601Parser` for any non-standard representation.
    public static func parseISO8601(_ raw: String) -> Date? {
        let bytes = Array(raw.utf8)
        let n = bytes.count
        // Minimum: YYYY-MM-DDTHH:MM:SSZ (20 bytes)
        guard n >= 20,
              bytes[4] == 45, bytes[7] == 45, (bytes[10] == 84 || bytes[10] == 32),
              bytes[13] == 58, bytes[16] == 58 else {
            return FallbackISO8601Parser.shared.parse(raw)
        }
        @inline(__always) func digit(_ i: Int) -> Int? {
            let b = bytes[i]
            guard b >= 48 && b <= 57 else { return nil }
            return Int(b - 48)
        }
        @inline(__always) func two(_ i: Int) -> Int? {
            guard let a = digit(i), let b = digit(i + 1) else { return nil }
            return a * 10 + b
        }
        guard let y1 = digit(0), let y2 = digit(1), let y3 = digit(2), let y4 = digit(3),
              let mon = two(5), let day = two(8),
              let hr = two(11), let min = two(14), let sec = two(17) else {
            return FallbackISO8601Parser.shared.parse(raw)
        }
        let year = y1 * 1000 + y2 * 100 + y3 * 10 + y4
        var idx = 19
        var fracSeconds: Double = 0
        if idx < n && bytes[idx] == 46 { // '.'
            idx += 1
            var scale = 0.1
            while idx < n, let d = digit(idx) {
                fracSeconds += Double(d) * scale
                scale *= 0.1
                idx += 1
            }
        }
        var tzOffsetSeconds = 0
        if idx == n - 1 && (bytes[idx] == 90 || bytes[idx] == 122) { // 'Z' or 'z'
            tzOffsetSeconds = 0
        } else if idx + 6 == n && (bytes[idx] == 43 || bytes[idx] == 45) && bytes[idx + 3] == 58,
                  let tzH = two(idx + 1), let tzM = two(idx + 4) {
            let sign = bytes[idx] == 43 ? 1 : -1
            tzOffsetSeconds = sign * (tzH * 3600 + tzM * 60)
        } else {
            return FallbackISO8601Parser.shared.parse(raw)
        }

        var tmStruct = tm()
        tmStruct.tm_year = Int32(year - 1900)
        tmStruct.tm_mon = Int32(mon - 1)
        tmStruct.tm_mday = Int32(day)
        tmStruct.tm_hour = Int32(hr)
        tmStruct.tm_min = Int32(min)
        tmStruct.tm_sec = Int32(sec)
        let utcSecs = timegm(&tmStruct)
        return Date(timeIntervalSince1970: Double(utcSecs - tzOffsetSeconds) + fracSeconds)
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(SelfHostedJSONCodec.formatISO8601UTC(date))
        }
        return encoder
    }

    /// Fast encoder for local durable snapshot persistence (`LocalDatabaseStore`), omitting `.sortedKeys`
    /// while preserving identical ISO-8601 date strings and full wire/backup schema compatibility.
    public static func makeLocalFastEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(SelfHostedJSONCodec.formatISO8601UTC(date))
        }
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let d = SelfHostedJSONCodec.parseISO8601(raw) {
                return d
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO8601 date: \(raw)")
        }
        return decoder
    }
}

public struct PairDeviceRequest: Codable, Sendable {
    public let pairingCode: String
    public let deviceName: String

    public init(pairingCode: String, deviceName: String) {
        self.pairingCode = pairingCode
        self.deviceName = deviceName
    }
}

public struct PairDeviceResponse: Codable, Sendable, Equatable {
    public let deviceId: String
    public let deviceName: String
    public let token: String
    public let createdAt: Date
}

public struct DeviceIdentityResponse: Codable, Sendable, Equatable {
    public let deviceId: String
    public let deviceName: String
    public let createdAt: Date
    public let lastSeenAt: Date?
}

public struct HealthStatusResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let db: String?
    public let service: String?
    public let version: String?
}

public enum ConnectionCheckFailureKind: String, Sendable, Equatable {
    case networkUnavailable
    case serverError
    case databaseNotReady
    case authenticationInvalid
    case notPaired
}

public struct ConnectionCheckReport: Sendable, Equatable {
    public let isSuccess: Bool
    public let title: String
    public let message: String
    public let failureKind: ConnectionCheckFailureKind?
    public let deviceName: String?
    public let serverVersion: String?
    public let checkedAt: Date

    public init(
        isSuccess: Bool,
        title: String,
        message: String,
        failureKind: ConnectionCheckFailureKind? = nil,
        deviceName: String? = nil,
        serverVersion: String? = nil,
        checkedAt: Date = Date()
    ) {
        self.isSuccess = isSuccess
        self.title = title
        self.message = message
        self.failureKind = failureKind
        self.deviceName = deviceName
        self.serverVersion = serverVersion
        self.checkedAt = checkedAt
    }
}

/// Wire-only wrapper for pushing a newly created `PaymentRecord` together with its transient
/// operator-confirmed `expectedOutstandingVND` guard without polluting permanent `PaymentRecord` history.
private struct WirePaymentPushRecord: Codable, Sendable, Equatable {
    let id: UUID
    let workerId: UUID
    let weekStart: WorkDate
    let cycleEnd: WorkDate?
    let amountVND: Int
    let paidAt: Date
    let note: String
    let idempotencyKey: String
    let allocations: [PaymentDayAllocation]?
    let isVoided: Bool
    let voidedAt: Date?
    let voidReason: String?
    let createdAt: Date
    let updatedAt: Date
    let revision: Int
    let expectedOutstandingVND: Int?

    init(payment: PaymentRecord, expectedOutstandingVND: Int?) {
        self.id = payment.id
        self.workerId = payment.workerId
        self.weekStart = payment.weekStart
        self.cycleEnd = payment.cycleEnd
        self.amountVND = payment.amountVND
        self.paidAt = payment.paidAt
        self.note = payment.note
        self.idempotencyKey = payment.idempotencyKey
        self.allocations = payment.allocations
        self.isVoided = payment.isVoided
        self.voidedAt = payment.voidedAt
        self.voidReason = payment.voidReason
        self.createdAt = payment.createdAt
        self.updatedAt = payment.updatedAt
        self.revision = payment.revision
        self.expectedOutstandingVND = expectedOutstandingVND
    }

    var asPaymentRecord: PaymentRecord {
        PaymentRecord(
            id: id,
            workerId: workerId,
            weekStart: weekStart,
            cycleEnd: cycleEnd,
            amountVND: amountVND,
            paidAt: paidAt,
            note: note,
            idempotencyKey: idempotencyKey,
            allocations: allocations,
            isVoided: isVoided,
            voidedAt: voidedAt,
            voidReason: voidReason,
            createdAt: createdAt,
            updatedAt: updatedAt,
            revision: revision
        )
    }
}

/// Wire-only wrapper for pushing an `AttendanceSession` together with transient operator
/// same-day future-start authorization without polluting stored `AttendanceSession` schema.
private struct WireSessionPushRecord: Codable, Sendable, Equatable {
    let id: UUID
    let workerId: UUID
    let workDate: WorkDate
    let startMinute: Int?
    let endMinute: Int?
    let state: SessionState
    let shift: WorkShift?
    let shiftDate: WorkDate?
    let equipmentId: UUID?
    let siteId: UUID?
    let rawInputText: String?
    let validationIssue: String?
    let splitGroupId: UUID?
    let approvedEquipmentOverlaps: [EquipmentOverlapApproval]?
    let scheduledEndMinute: Int?
    let scheduledCheckoutAt: Date?
    let scheduledCheckoutExecutedAt: Date?
    let source: RecordSource
    let notes: String
    let createdAt: Date
    let updatedAt: Date
    let deletedAt: Date?
    let revision: Int
    let allowFutureStartToday: Bool?
    let offlineScheduledCheckoutAuthorization: OfflineScheduledCheckoutAuthorization?

    init(
        session: AttendanceSession,
        allowFutureStartToday: Bool?,
        offlineScheduledCheckoutAuthorization: OfflineScheduledCheckoutAuthorization? = nil
    ) {
        self.id = session.id
        self.workerId = session.workerId
        self.workDate = session.workDate
        self.startMinute = session.startMinute
        self.endMinute = session.endMinute
        self.state = session.state
        self.shift = session.shift
        self.shiftDate = session.shiftDate
        self.equipmentId = session.equipmentId
        self.siteId = session.siteId
        self.rawInputText = session.rawInputText
        self.validationIssue = session.validationIssue
        self.splitGroupId = session.splitGroupId
        self.approvedEquipmentOverlaps = session.approvedEquipmentOverlaps
        self.scheduledEndMinute = session.scheduledEndMinute
        self.scheduledCheckoutAt = session.scheduledCheckoutAt
        self.scheduledCheckoutExecutedAt = session.scheduledCheckoutExecutedAt
        self.source = session.source
        self.notes = session.notes
        self.createdAt = session.createdAt
        self.updatedAt = session.updatedAt
        self.deletedAt = session.deletedAt
        self.revision = session.revision
        self.allowFutureStartToday = allowFutureStartToday
        self.offlineScheduledCheckoutAuthorization = offlineScheduledCheckoutAuthorization
    }

    var asSessionRecord: AttendanceSession {
        AttendanceSession(
            id: id,
            workerId: workerId,
            workDate: workDate,
            startMinute: startMinute,
            endMinute: endMinute,
            state: state,
            shift: shift,
            shiftDate: shiftDate,
            equipmentId: equipmentId,
            siteId: siteId,
            rawInputText: rawInputText,
            validationIssue: validationIssue,
            splitGroupId: splitGroupId,
            approvedEquipmentOverlaps: approvedEquipmentOverlaps,
            scheduledEndMinute: scheduledEndMinute,
            scheduledCheckoutAt: scheduledCheckoutAt,
            scheduledCheckoutExecutedAt: scheduledCheckoutExecutedAt,
            source: source,
            notes: notes,
            createdAt: createdAt,
            updatedAt: updatedAt,
            deletedAt: deletedAt,
            revision: revision
        )
    }
}

/// Wire-only wrapper for pushing a `WorkSite` together with transient `explicitRestore: true`
/// strictly on intentional operator restoration so stale updates or conflict retries cannot
/// implicitly reactivate an archived Site on the server.
private struct WireWorkSitePushRecord: Codable, Sendable, Equatable {
    let id: UUID
    let name: String
    let normalizedName: String
    let isActive: Bool
    let isLegacyDefault: Bool?
    let lastUsedAt: Date?
    let createdAt: Date
    let updatedAt: Date
    let deletedAt: Date?
    let revision: Int
    let explicitRestore: Bool?

    init(site: WorkSite, explicitRestore: Bool?) {
        self.id = site.id
        self.name = site.name
        self.normalizedName = site.normalizedName
        self.isActive = site.isActive
        self.isLegacyDefault = site.isLegacyDefault
        self.lastUsedAt = site.lastUsedAt
        self.createdAt = site.createdAt
        self.updatedAt = site.updatedAt
        self.deletedAt = site.deletedAt
        self.revision = site.revision
        self.explicitRestore = explicitRestore
    }

    var asWorkSite: WorkSite {
        WorkSite(
            id: id,
            name: name,
            isActive: isActive,
            isLegacyDefault: isLegacyDefault,
            lastUsedAt: lastUsedAt,
            createdAt: createdAt,
            updatedAt: updatedAt,
            deletedAt: deletedAt,
            revision: revision
        )
    }
}

public struct WireEntityPayload: Codable, Sendable, Equatable {
    public var worker: Worker?
    public var equipment: Equipment?
    public var equipmentAssignment: EquipmentAssignment?
    public var workSite: WorkSite?
    /// Transient operator authorization attached strictly when intentionally restoring an archived Site.
    public var workSiteExplicitRestore: Bool?
    public var session: AttendanceSession?
    /// Transient operator approval attached strictly during outbound sync push of approved same-day future-start active sessions.
    public var sessionAllowFutureStartToday: Bool?
    /// Transient operator proof attached strictly during outbound sync push of locally executed offline scheduled checkouts.
    public var sessionOfflineScheduledAuthorization: OfflineScheduledCheckoutAuthorization?
    public var payment: PaymentRecord?
    /// Transient confirmation guard attached strictly during outbound sync push of new payments.
    public var paymentExpectedOutstandingVND: Int?
    public var payrollRule: PayrollRule?
    public var shiftSchedule: ShiftScheduleConfig?

    public init(
        worker: Worker? = nil,
        equipment: Equipment? = nil,
        equipmentAssignment: EquipmentAssignment? = nil,
        workSite: WorkSite? = nil,
        workSiteExplicitRestore: Bool? = nil,
        session: AttendanceSession? = nil,
        sessionAllowFutureStartToday: Bool? = nil,
        sessionOfflineScheduledAuthorization: OfflineScheduledCheckoutAuthorization? = nil,
        payment: PaymentRecord? = nil,
        paymentExpectedOutstandingVND: Int? = nil,
        payrollRule: PayrollRule? = nil,
        shiftSchedule: ShiftScheduleConfig? = nil
    ) {
        self.worker = worker
        self.equipment = equipment
        self.equipmentAssignment = equipmentAssignment
        self.workSite = workSite
        self.workSiteExplicitRestore = workSiteExplicitRestore
        self.session = session
        self.sessionAllowFutureStartToday = sessionAllowFutureStartToday
        self.sessionOfflineScheduledAuthorization = sessionOfflineScheduledAuthorization
        self.payment = payment
        self.paymentExpectedOutstandingVND = paymentExpectedOutstandingVND
        self.payrollRule = payrollRule
        self.shiftSchedule = shiftSchedule
    }

    private enum CodingKeys: String, CodingKey {
        case worker, equipment, equipmentAssignment, workSite, session, payment, payrollRule, shiftSchedule
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.worker = try c.decodeIfPresent(Worker.self, forKey: .worker)
        self.equipment = try c.decodeIfPresent(Equipment.self, forKey: .equipment)
        self.equipmentAssignment = try c.decodeIfPresent(EquipmentAssignment.self, forKey: .equipmentAssignment)
        if let wireSite = try c.decodeIfPresent(WireWorkSitePushRecord.self, forKey: .workSite) {
            self.workSite = wireSite.asWorkSite
            self.workSiteExplicitRestore = wireSite.explicitRestore
        } else {
            self.workSite = nil
            self.workSiteExplicitRestore = nil
        }
        if let wireSession = try c.decodeIfPresent(WireSessionPushRecord.self, forKey: .session) {
            self.session = wireSession.asSessionRecord
            self.sessionAllowFutureStartToday = wireSession.allowFutureStartToday
            self.sessionOfflineScheduledAuthorization = wireSession.offlineScheduledCheckoutAuthorization
        } else {
            self.session = nil
            self.sessionAllowFutureStartToday = nil
            self.sessionOfflineScheduledAuthorization = nil
        }
        if let wirePayment = try c.decodeIfPresent(WirePaymentPushRecord.self, forKey: .payment) {
            self.payment = wirePayment.asPaymentRecord
            self.paymentExpectedOutstandingVND = wirePayment.expectedOutstandingVND
        } else {
            self.payment = nil
            self.paymentExpectedOutstandingVND = nil
        }
        self.payrollRule = try c.decodeIfPresent(PayrollRule.self, forKey: .payrollRule)
        self.shiftSchedule = try c.decodeIfPresent(ShiftScheduleConfig.self, forKey: .shiftSchedule)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(worker, forKey: .worker)
        try c.encodeIfPresent(equipment, forKey: .equipment)
        try c.encodeIfPresent(equipmentAssignment, forKey: .equipmentAssignment)
        if let workSite {
            if workSiteExplicitRestore == true {
                try c.encode(WireWorkSitePushRecord(site: workSite, explicitRestore: true), forKey: .workSite)
            } else {
                try c.encode(workSite, forKey: .workSite)
            }
        }
        if let session {
            if sessionAllowFutureStartToday == true || sessionOfflineScheduledAuthorization != nil {
                try c.encode(
                    WireSessionPushRecord(
                        session: session,
                        allowFutureStartToday: sessionAllowFutureStartToday == true ? true : nil,
                        offlineScheduledCheckoutAuthorization: sessionOfflineScheduledAuthorization
                    ),
                    forKey: .session
                )
            } else {
                try c.encode(session, forKey: .session)
            }
        }
        if let payment {
            if let expected = paymentExpectedOutstandingVND {
                try c.encode(WirePaymentPushRecord(payment: payment, expectedOutstandingVND: expected), forKey: .payment)
            } else {
                try c.encode(payment, forKey: .payment)
            }
        }
        try c.encodeIfPresent(payrollRule, forKey: .payrollRule)
        try c.encodeIfPresent(shiftSchedule, forKey: .shiftSchedule)
    }

    public func entityId(for entity: SyncMutationEntity) -> UUID? {
        switch entity {
        case .worker: return worker?.id
        case .equipment: return equipment?.id
        case .equipmentAssignment: return equipmentAssignment?.id
        case .workSite: return workSite?.id
        case .session: return session?.id
        case .payment: return payment?.id
        case .payrollRule: return payrollRule?.id
        case .shiftSchedule: return shiftSchedule?.id
        }
    }
}

public struct SyncPushOperation: Codable, Sendable, Equatable {
    public let operationId: UUID
    public let entity: SyncMutationEntity
    public let entityId: UUID
    public let baseRevision: Int
    public let payload: WireEntityPayload

    public init(
        operationId: UUID,
        entity: SyncMutationEntity,
        entityId: UUID,
        baseRevision: Int,
        payload: WireEntityPayload
    ) {
        self.operationId = operationId
        self.entity = entity
        self.entityId = entityId
        self.baseRevision = baseRevision
        self.payload = payload
    }
}

public struct SyncPushRequest: Codable, Sendable {
    public let deviceId: String
    public let operations: [SyncPushOperation]

    public init(deviceId: String, operations: [SyncPushOperation]) {
        self.deviceId = deviceId
        self.operations = operations
    }
}

public enum SyncPushOperationStatus: String, Codable, Sendable, Equatable {
    case applied
    case duplicate
    case conflict
}

public struct SyncPushOperationResult: Codable, Sendable, Equatable {
    public let operationId: UUID
    public let entity: SyncMutationEntity
    public let entityId: UUID
    public let status: SyncPushOperationStatus
    public let conflictKind: SyncConflictKind?
    public let conflictingEntityId: UUID?
    public let serverRevision: Int
    public let conflictingServerRevision: Int?
    public let seq: Int64?
    public let reason: String?
    public let serverPayload: WireEntityPayload?

    public init(
        operationId: UUID,
        entity: SyncMutationEntity,
        entityId: UUID,
        status: SyncPushOperationStatus,
        conflictKind: SyncConflictKind? = nil,
        conflictingEntityId: UUID? = nil,
        serverRevision: Int,
        conflictingServerRevision: Int? = nil,
        seq: Int64? = nil,
        reason: String? = nil,
        serverPayload: WireEntityPayload? = nil
    ) {
        self.operationId = operationId
        self.entity = entity
        self.entityId = entityId
        self.status = status
        self.conflictKind = conflictKind
        self.conflictingEntityId = conflictingEntityId
        self.serverRevision = serverRevision
        self.conflictingServerRevision = conflictingServerRevision
        self.seq = seq
        self.reason = reason
        self.serverPayload = serverPayload
    }
}

public struct SyncPushResponse: Codable, Sendable, Equatable {
    public let results: [SyncPushOperationResult]
    public let latestSeq: Int64
    public let serverTime: Date
}

public struct SyncChangeEntry: Codable, Sendable, Equatable {
    public let seq: Int64
    public let entity: SyncMutationEntity
    public let entityId: UUID
    public let revision: Int
    public let payload: WireEntityPayload
}

public struct SyncFullSnapshotPayload: Codable, Sendable, Equatable {
    public let workers: [Worker]
    public let equipment: [Equipment]
    public let equipmentAssignments: [EquipmentAssignment]
    public let sites: [WorkSite]
    public let sessions: [AttendanceSession]
    public let payments: [PaymentRecord]
    public let payrollRules: [PayrollRule]
    public let shiftSchedules: [ShiftScheduleConfig]

    public init(
        workers: [Worker] = [],
        equipment: [Equipment] = [],
        equipmentAssignments: [EquipmentAssignment] = [],
        sites: [WorkSite] = [],
        sessions: [AttendanceSession] = [],
        payments: [PaymentRecord] = [],
        payrollRules: [PayrollRule] = [],
        shiftSchedules: [ShiftScheduleConfig] = []
    ) {
        self.workers = workers
        self.equipment = equipment
        self.equipmentAssignments = equipmentAssignments
        self.sites = sites
        self.sessions = sessions
        self.payments = payments
        self.payrollRules = payrollRules
        self.shiftSchedules = shiftSchedules
    }

    private enum CodingKeys: String, CodingKey {
        case workers, equipment, equipmentAssignments, sites, sessions, payments, payrollRules, shiftSchedules
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.workers = try c.decodeIfPresent([Worker].self, forKey: .workers) ?? []
        self.equipment = try c.decodeIfPresent([Equipment].self, forKey: .equipment) ?? []
        self.equipmentAssignments = try c.decodeIfPresent([EquipmentAssignment].self, forKey: .equipmentAssignments) ?? []
        self.sites = try c.decodeIfPresent([WorkSite].self, forKey: .sites) ?? []
        self.sessions = try c.decodeIfPresent([AttendanceSession].self, forKey: .sessions) ?? []
        self.payments = try c.decodeIfPresent([PaymentRecord].self, forKey: .payments) ?? []
        self.payrollRules = try c.decodeIfPresent([PayrollRule].self, forKey: .payrollRules) ?? []
        self.shiftSchedules = try c.decodeIfPresent([ShiftScheduleConfig].self, forKey: .shiftSchedules) ?? []
    }
}

public struct SyncSiteOwnershipBackfillPayload: Codable, Sendable, Equatable {
    public let sites: [WorkSite]
    public let workers: [Worker]
    public let equipment: [Equipment]

    public init(
        sites: [WorkSite] = [],
        workers: [Worker] = [],
        equipment: [Equipment] = []
    ) {
        self.sites = sites
        self.workers = workers
        self.equipment = equipment
    }
}

public struct SyncPullResponse: Codable, Sendable, Equatable {
    public let fullSnapshot: Bool
    public let snapshot: SyncFullSnapshotPayload?
    public let changes: [SyncChangeEntry]
    public let shiftSchedules: [ShiftScheduleConfig]?
    public let siteOwnershipBackfill: SyncSiteOwnershipBackfillPayload?
    public let latestSeq: Int64
    public let serverTime: Date

    public init(
        fullSnapshot: Bool,
        snapshot: SyncFullSnapshotPayload?,
        changes: [SyncChangeEntry],
        shiftSchedules: [ShiftScheduleConfig]? = nil,
        siteOwnershipBackfill: SyncSiteOwnershipBackfillPayload? = nil,
        latestSeq: Int64,
        serverTime: Date
    ) {
        self.fullSnapshot = fullSnapshot
        self.snapshot = snapshot
        self.changes = changes
        self.shiftSchedules = shiftSchedules
        self.siteOwnershipBackfill = siteOwnershipBackfill
        self.latestSeq = latestSeq
        self.serverTime = serverTime
    }
}

public struct PreparedSyncBatch: Sendable {
    public let deviceId: String
    public let sinceSeq: Int64
    public let operations: [SyncPushOperation]
    public let skippedConflictCount: Int
    public let backfillShiftSchedules: Bool
    public let backfillSiteOwnership: Bool

    public init(
        deviceId: String,
        sinceSeq: Int64,
        operations: [SyncPushOperation],
        skippedConflictCount: Int,
        backfillShiftSchedules: Bool = false,
        backfillSiteOwnership: Bool = false
    ) {
        self.deviceId = deviceId
        self.sinceSeq = sinceSeq
        self.operations = operations
        self.skippedConflictCount = skippedConflictCount
        self.backfillShiftSchedules = backfillShiftSchedules
        self.backfillSiteOwnership = backfillSiteOwnership
    }
}

public struct SyncRunOutcome: Sendable, Equatable {
    public let pushedApplied: Int
    public let pushedDuplicates: Int
    public let conflictsDetected: Int
    public let pulledChanges: Int
    public let latestSeq: Int64
    public let remainingSyncablePendingCount: Int
    public let unresolvedConflictCount: Int

    public init(
        pushedApplied: Int,
        pushedDuplicates: Int,
        conflictsDetected: Int,
        pulledChanges: Int,
        latestSeq: Int64,
        remainingSyncablePendingCount: Int,
        unresolvedConflictCount: Int
    ) {
        self.pushedApplied = pushedApplied
        self.pushedDuplicates = pushedDuplicates
        self.conflictsDetected = conflictsDetected
        self.pulledChanges = pulledChanges
        self.latestSeq = latestSeq
        self.remainingSyncablePendingCount = remainingSyncablePendingCount
        self.unresolvedConflictCount = unresolvedConflictCount
    }

    public var hasRemainingPendingMutations: Bool {
        remainingSyncablePendingCount > 0
    }

    public var madeProgress: Bool {
        pushedApplied > 0 || pushedDuplicates > 0 || conflictsDetected > 0 || pulledChanges > 0
    }
}

// MARK: - Self-Hosted API Client

public final class SelfHostedAPIClient: Sendable {
    public static let supportedCapabilities = "shift_schedules,independent_sites,flexible_payroll,scheduled_checkout,fixed_shifts"

    public let baseURL: URL
    private let transport: HTTPTransport
    private let tokenProvider: BearerTokenProvider?

    public init(baseURL: URL, transport: HTTPTransport = URLSessionTransport(), tokenProvider: BearerTokenProvider? = nil) {
        self.baseURL = baseURL
        self.transport = transport
        self.tokenProvider = tokenProvider
    }

    public func checkReady() async throws -> HealthStatusResponse {
        let req = makeRequest(path: "/health/ready", method: "GET")
        let resp = try await sendAndValidate(req)
        return try SelfHostedJSONCodec.makeDecoder().decode(HealthStatusResponse.self, from: resp.body)
    }

    /// Performs a strictly read-only end-to-end connection verification:
    /// 1. HTTPS reachability + backend & SQLite database readiness (`GET /health/ready`),
    /// 2. Device bearer authentication (`GET /api/v1/auth/me`) when `requireAuth` is true.
    /// Never mutates local/remote data, never clears credentials, and never discards pending offline changes.
    public func verifyConnectionAndReadiness(requireAuth: Bool = true, now: Date = Date()) async -> ConnectionCheckReport {
        // Step 1: Verify HTTPS reachability + backend/database readiness
        let readyReq = makeRequest(path: "/health/ready", method: "GET")
        let readyResp: HTTPResponse
        do {
            readyResp = try await transport.send(readyReq)
        } catch {
            return ConnectionCheckReport(
                isSuccess: false,
                title: "Không thể kết nối máy chủ",
                message: "Không thể truy cập máy chủ qua HTTPS. Kiểm tra mạng Wi-Fi/4G hoặc trạng thái máy chủ.",
                failureKind: .networkUnavailable,
                checkedAt: now
            )
        }

        let decodedHealth = try? SelfHostedJSONCodec.makeDecoder().decode(HealthStatusResponse.self, from: readyResp.body)
        if readyResp.statusCode == 503 || (readyResp.statusCode >= 200 && readyResp.statusCode < 300 && (decodedHealth?.ok != true || decodedHealth?.db != "ok")) {
            return ConnectionCheckReport(
                isSuccess: false,
                title: "Cơ sở dữ liệu chưa sẵn sàng",
                message: "Máy chủ phản hồi nhưng cơ sở dữ liệu hiện không sẵn sàng (HTTP \(readyResp.statusCode)).",
                failureKind: .databaseNotReady,
                serverVersion: decodedHealth?.version,
                checkedAt: now
            )
        }
        guard (200..<300).contains(readyResp.statusCode) else {
            return ConnectionCheckReport(
                isSuccess: false,
                title: "Máy chủ gặp sự cố",
                message: "Máy chủ trả về lỗi HTTP \(readyResp.statusCode). Vui lòng thử lại sau.",
                failureKind: .serverError,
                checkedAt: now
            )
        }

        guard requireAuth else {
            return ConnectionCheckReport(
                isSuccess: false,
                title: "Thiết bị chưa ghép nối",
                message: "Máy chủ và cơ sở dữ liệu sẵn sàng, nhưng iPhone này chưa được ghép nối tài khoản đồng bộ.",
                failureKind: .notPaired,
                serverVersion: decodedHealth?.version,
                checkedAt: now
            )
        }

        // Step 2: Verify device authentication without mutating server or local state
        let authReq: URLRequest
        do {
            authReq = try await makeAuthorizedRequest(path: "/api/v1/auth/me", method: "GET")
        } catch {
            return ConnectionCheckReport(
                isSuccess: false,
                title: "Thiết bị chưa ghép nối",
                message: "Máy chủ và cơ sở dữ liệu sẵn sàng, nhưng chưa tìm thấy khóa xác thực trên thiết bị này.",
                failureKind: .notPaired,
                serverVersion: decodedHealth?.version,
                checkedAt: now
            )
        }

        let authResp: HTTPResponse
        do {
            authResp = try await transport.send(authReq)
        } catch {
            return ConnectionCheckReport(
                isSuccess: false,
                title: "Không thể kết nối máy chủ",
                message: "Mất kết nối trong khi kiểm tra xác thực thiết bị. Vui lòng thử lại.",
                failureKind: .networkUnavailable,
                checkedAt: now
            )
        }

        if authResp.statusCode == 401 || authResp.statusCode == 403 {
            return ConnectionCheckReport(
                isSuccess: false,
                title: "Xác thực thiết bị không hợp lệ",
                message: "Khóa kết nối của thiết bị đã hết hạn hoặc bị thu hồi. Dữ liệu trên máy vẫn được giữ nguyên.",
                failureKind: .authenticationInvalid,
                serverVersion: decodedHealth?.version,
                checkedAt: now
            )
        }
        guard (200..<300).contains(authResp.statusCode) else {
            return ConnectionCheckReport(
                isSuccess: false,
                title: "Máy chủ gặp sự cố",
                message: "Không thể xác minh thiết bị (HTTP \(authResp.statusCode)).",
                failureKind: .serverError,
                checkedAt: now
            )
        }

        let identity = try? SelfHostedJSONCodec.makeDecoder().decode(DeviceIdentityResponse.self, from: authResp.body)
        return ConnectionCheckReport(
            isSuccess: true,
            title: "Kết nối thành công",
            message: "Máy chủ và cơ sở dữ liệu sẵn sàng.",
            failureKind: nil,
            deviceName: identity?.deviceName,
            serverVersion: decodedHealth?.version,
            checkedAt: now
        )
    }

    public func pairDevice(pairingCode: String, deviceName: String) async throws -> PairDeviceResponse {
        var req = makeRequest(path: "/api/v1/auth/pair", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try SelfHostedJSONCodec.makeEncoder().encode(
            PairDeviceRequest(pairingCode: pairingCode.trimmingCharacters(in: .whitespacesAndNewlines), deviceName: deviceName)
        )
        let resp = try await sendAndValidate(req)
        return try SelfHostedJSONCodec.makeDecoder().decode(PairDeviceResponse.self, from: resp.body)
    }

    public func fetchMe() async throws -> DeviceIdentityResponse {
        let req = try await makeAuthorizedRequest(path: "/api/v1/auth/me", method: "GET")
        let resp = try await sendAndValidate(req)
        return try SelfHostedJSONCodec.makeDecoder().decode(DeviceIdentityResponse.self, from: resp.body)
    }

    public func revokeCurrentDevice(deviceId: String? = nil) async throws {
        var req = try await makeAuthorizedRequest(path: "/api/v1/auth/revoke", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        struct RevokeBody: Encodable { let deviceId: String? }
        req.httpBody = try SelfHostedJSONCodec.makeEncoder().encode(RevokeBody(deviceId: deviceId))
        _ = try await sendAndValidate(req)
    }

    public func push(_ requestBody: SyncPushRequest) async throws -> SyncPushResponse {
        var req = try await makeAuthorizedRequest(path: "/api/v1/sync/push", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try SelfHostedJSONCodec.makeEncoder().encode(requestBody)
        let resp = try await sendAndValidate(req)
        return try SelfHostedJSONCodec.makeDecoder().decode(SyncPushResponse.self, from: resp.body)
    }

    public func pull(
        since seq: Int64,
        backfillShiftSchedules: Bool = false,
        backfillSiteOwnership: Bool = false
    ) async throws -> SyncPullResponse {
        let clamped = max(0, seq)
        var path = "/api/v1/sync/pull?since=\(clamped)&capabilities=\(Self.supportedCapabilities)"
        if clamped > 0 && backfillShiftSchedules {
            path += "&backfillShiftSchedules=1"
        }
        if clamped > 0 && backfillSiteOwnership {
            path += "&backfillSiteOwnership=1"
        }
        let req = try await makeAuthorizedRequest(path: path, method: "GET")
        let resp = try await sendAndValidate(req)
        return try SelfHostedJSONCodec.makeDecoder().decode(SyncPullResponse.self, from: resp.body)
    }

    private func makeRequest(path: String, method: String) -> URLRequest {
        let baseStr = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let fullURL = URL(string: baseStr + path) ?? baseURL
        var req = URLRequest(url: fullURL)
        req.httpMethod = method
        req.timeoutInterval = 25
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return req
    }

    private func makeAuthorizedRequest(path: String, method: String) async throws -> URLRequest {
        guard let provider = tokenProvider else {
            throw SyncError.notAuthenticated
        }
        let token = try await provider.currentBearerToken()
        guard !token.isEmpty else { throw SyncError.notAuthenticated }
        var req = makeRequest(path: path, method: method)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(Self.supportedCapabilities, forHTTPHeaderField: "X-IL-Capabilities")
        return req
    }

    private func sendAndValidate(_ request: URLRequest) async throws -> HTTPResponse {
        let response: HTTPResponse
        do {
            response = try await transport.send(request)
        } catch let err as SyncError {
            throw err
        } catch {
            throw SyncError.networkFailure(error.localizedDescription)
        }

        if (200...299).contains(response.statusCode) {
            return response
        }

        let serverMessage = extractServerMessage(from: response.body)
        if response.statusCode == 401 || response.statusCode == 403 {
            throw SyncError.unauthorized(serverMessage)
        }
        if response.statusCode == 426 {
            throw SyncError.upgradeRequired(serverMessage)
        }
        throw SyncError.httpError(statusCode: response.statusCode, message: serverMessage)
    }

    private func extractServerMessage(from data: Data) -> String {
        struct ErrPayload: Decodable { let message: String?; let error: String? }
        if let decoded = try? JSONDecoder().decode(ErrPayload.self, from: data) {
            return decoded.message ?? decoded.error ?? "Lỗi không xác định"
        }
        return String(data: data, encoding: .utf8) ?? "Lỗi không xác định"
    }
}

// MARK: - Non-Destructive Transactional Outbox Sync Engine

public final class SelfHostedSyncEngine: Sendable {
    public let api: SelfHostedAPIClient

    public init(api: SelfHostedAPIClient) {
        self.api = api
    }

    /// One-time Build 8 -> Build 9 upgrade migration: enqueues any pre-existing device-local
    /// `ShiftScheduleConfig` records that were saved before shift schedule synchronization existed.
    @discardableResult
    public static func enqueueUnsyncedLocalShiftSchedules(
        in db: inout DatabaseSnapshot,
        now: Date = Date()
    ) -> Int {
        var added = 0
        for idx in db.shiftSchedules.indices where !db.shiftSchedules[idx].isDeleted {
            let sched = db.shiftSchedules[idx]
            let alreadyQueued = db.pendingMutations.contains { $0.entity == .shiftSchedule && $0.entityId == sched.id }
            let alreadyConflicted = db.conflicts.contains { $0.entity == .shiftSchedule && $0.entityId == sched.id }
            if !alreadyQueued && !alreadyConflicted {
                db.pendingMutations.append(PendingMutation(
                    operationId: UUID(),
                    entity: .shiftSchedule,
                    entityId: sched.id,
                    baseRevision: 0,
                    localUpdatedAt: now,
                    workDate: sched.workDate
                ))
                added += 1
            }
        }
        return added
    }

    /// Counts pending mutations that are NOT blocked by unresolved conflicts (and therefore eligible to sync).
    public static func syncablePendingCount(in db: DatabaseSnapshot) -> Int {
        let conflictedKeys = Set(db.conflicts.map { entityKey($0.entity, $0.entityId) })
        let conflictedSessionIds = Set(db.conflicts.filter { $0.entity == .session }.map(\.entityId))
        return db.pendingMutations.filter { m in
            if conflictedKeys.contains(entityKey(m.entity, m.entityId)) { return false }
            if m.entity == .equipmentAssignment,
               let assign = db.equipmentAssignments.first(where: { $0.id == m.entityId }),
               let sid = assign.sessionId,
               conflictedSessionIds.contains(sid) {
                return false
            }
            return true
        }.count
    }

    /// Phase 1 (Synchronous on live DB): Prepares a deterministic outbox batch to push.
    /// - Skips any entity currently in `db.conflicts` AND any `equipmentAssignment` belonging to a conflicted session.
    /// - Orders parent entities before children (`worker`, `equipment`, `workSite`, `payrollRule`, `session`, `equipmentAssignment`, `payment`).
    public static func prepareSyncBatch(from db: DatabaseSnapshot, deviceId: String) -> PreparedSyncBatch {
        let conflictedKeys = Set(db.conflicts.map { entityKey($0.entity, $0.entityId) })
        let conflictedSessionIds = Set(db.conflicts.filter { $0.entity == .session }.map(\.entityId))
        var skipped = 0
        var ops: [SyncPushOperation] = []

        let orderedMutations = db.pendingMutations.sorted { lhs, rhs in
            let lo = entityOrder(lhs.entity)
            let ro = entityOrder(rhs.entity)
            if lo != ro { return lo < ro }
            // Within sessions and equipment assignments, release/close/delete operations ALWAYS precede active acquisitions,
            // and updates to existing active records (baseRevision > 0, e.g. equipment code corrections) precede new creations
            // so same-millisecond equipment handovers or corrections never collide on server unique active indexes.
            let la = isActiveAcquisition(entity: lhs.entity, entityId: lhs.entityId, in: db)
            let ra = isActiveAcquisition(entity: rhs.entity, entityId: rhs.entityId, in: db)
            if la != ra { return !la && ra }
            if la && ra {
                let lUpdate = lhs.baseRevision > 0
                let rUpdate = rhs.baseRevision > 0
                if lUpdate != rUpdate { return lUpdate && !rUpdate }
            }
            return lhs.localUpdatedAt < rhs.localUpdatedAt
        }

        for m in orderedMutations {
            if conflictedKeys.contains(entityKey(m.entity, m.entityId)) {
                skipped += 1
                continue
            }
            if m.entity == .equipmentAssignment,
               let assign = db.equipmentAssignments.first(where: { $0.id == m.entityId }),
               let sid = assign.sessionId,
               conflictedSessionIds.contains(sid) {
                skipped += 1
                continue
            }
            guard var payload = extractPayload(entity: m.entity, entityId: m.entityId, from: db) else {
                continue
            }
            if m.entity == .payment && m.baseRevision == 0 {
                payload.paymentExpectedOutstandingVND = m.expectedOutstandingVND
            }
            if m.entity == .session, let session = payload.session {
                if m.isFutureStartApproved(for: session) {
                    payload.sessionAllowFutureStartToday = true
                }
                if m.isOfflineScheduledAuthorizationValid(for: session) {
                    payload.sessionOfflineScheduledAuthorization = m.offlineScheduledAuthorization
                }
            }
            if m.entity == .workSite, let site = payload.workSite, m.explicitSiteRestore == true, !site.isDeleted, site.isActive {
                payload.workSiteExplicitRestore = true
            }
            ops.append(SyncPushOperation(
                operationId: m.operationId,
                entity: m.entity,
                entityId: m.entityId,
                baseRevision: m.baseRevision,
                payload: payload
            ))
        }

        return PreparedSyncBatch(
            deviceId: deviceId,
            sinceSeq: db.syncMetadata.lastSyncSeq,
            operations: ops,
            skippedConflictCount: skipped,
            backfillShiftSchedules: db.syncMetadata.lastSyncSeq > 0 && !db.syncMetadata.didBackfillShiftSchedules,
            backfillSiteOwnership: db.syncMetadata.lastSyncSeq > 0 && !db.syncMetadata.didBackfillSiteOwnership
        )
    }

    /// Phase 2 (Async off-MainActor): Executes network push (if non-empty) and delta/full pull.
    /// Safety (D032): When `backfillSiteOwnership` is required on an upgraded legacy snapshot,
    /// NEVER push pending mutations before recovering authoritative Site ownership from the server.
    /// Run a pull-only backfill pass first so pending local workers/equipment inherit their
    /// authoritative `siteId`, then push them cleanly on the immediate follow-up pass.
    public func executeNetworkRoundTrip(
        batch: PreparedSyncBatch
    ) async throws -> (pushResponse: SyncPushResponse?, pullResponse: SyncPullResponse) {
        var pushResp: SyncPushResponse? = nil
        if !batch.operations.isEmpty && !batch.backfillSiteOwnership {
            pushResp = try await api.push(SyncPushRequest(deviceId: batch.deviceId, operations: batch.operations))
        }
        let pullResp = try await api.pull(
            since: batch.sinceSeq,
            backfillShiftSchedules: batch.backfillShiftSchedules,
            backfillSiteOwnership: batch.backfillSiteOwnership
        )
        return (pushResp, pullResp)
    }

    /// Phase 3 (Synchronous on LIVE DB): Non-destructively merges server push/pull results into live local state.
    public static func mergeSyncResults(
        into liveDB: inout DatabaseSnapshot,
        batch: PreparedSyncBatch,
        pushResponse: SyncPushResponse?,
        pullResponse: SyncPullResponse,
        now: Date = Date()
    ) -> SyncRunOutcome {
        var appliedCount = 0
        var duplicateCount = 0
        var conflictsDetected = 0
        let encoder = SelfHostedJSONCodec.makeEncoder()

        let sentOpsById = Dictionary(uniqueKeysWithValues: batch.operations.map { ($0.operationId, $0) })
        var serverAcknowledgedKeys = Set<String>()
        var remappedDuplicateEquipmentIds: [UUID: UUID] = [:]

        if let pushResponse {
            for res in pushResponse.results {
                let key = entityKey(res.entity, res.entityId)
                switch res.status {
                case .applied, .duplicate:
                    if res.status == .applied { appliedCount += 1 } else { duplicateCount += 1 }
                    serverAcknowledgedKeys.insert(key)

                    if let mIdx = liveDB.pendingMutations.firstIndex(where: { $0.entity == res.entity && $0.entityId == res.entityId }) {
                        if liveDB.pendingMutations[mIdx].operationId == res.operationId {
                            liveDB.pendingMutations.remove(at: mIdx)
                            updateLocalRevision(in: &liveDB, entity: res.entity, entityId: res.entityId, serverRevision: res.serverRevision)
                        } else {
                            // Concurrent local edit arrived while sync was in flight!
                            // Preserve the newer edit and advance its baseRevision to the committed server revision.
                            liveDB.pendingMutations[mIdx].baseRevision = res.serverRevision
                        }
                    } else {
                        updateLocalRevision(in: &liveDB, entity: res.entity, entityId: res.entityId, serverRevision: res.serverRevision)
                    }

                case .conflict:
                    let sentOp = sentOpsById[res.operationId]
                    let localPayload = sentOp?.payload ?? extractPayload(entity: res.entity, entityId: res.entityId, from: liveDB)
                    let localJSON = (try? encoder.encode(localPayload)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                    let remoteJSON: String
                    if let rp = res.serverPayload, let encoded = try? encoder.encode(rp), let str = String(data: encoded, encoding: .utf8) {
                        remoteJSON = str
                    } else {
                        remoteJSON = ""
                    }

                    // Classify conflict accurately so cross-record conflicts NEVER borrow another record's revision!
                    let payloadId = res.serverPayload?.entityId(for: res.entity)
                    let resolvedConflictingId = res.conflictingEntityId ?? payloadId
                    let resolvedKind: SyncConflictKind
                    let resolvedSelfServerRevision: Int

                    if let explicit = res.conflictKind {
                        if explicit == .sameRecordRevision && res.serverPayload == nil {
                            resolvedKind = .invalidRemotePayload
                            resolvedSelfServerRevision = res.serverRevision
                        } else if explicit == .businessRuleCrossRecord || (resolvedConflictingId != nil && resolvedConflictingId != res.entityId) {
                            resolvedKind = .businessRuleCrossRecord
                            // Never treat another record's revision as this rejected record's revision!
                            resolvedSelfServerRevision = (resolvedConflictingId == res.entityId) ? res.serverRevision : 0
                        } else {
                            resolvedKind = explicit
                            resolvedSelfServerRevision = (explicit == .rejectedLocalCreation) ? 0 : res.serverRevision
                        }
                    } else if let cid = resolvedConflictingId, cid != res.entityId {
                        resolvedKind = .businessRuleCrossRecord
                        resolvedSelfServerRevision = 0
                    } else if res.serverPayload == nil {
                        if (sentOp?.baseRevision ?? 0) == 0 && res.serverRevision == 0 {
                            resolvedKind = .rejectedLocalCreation
                            resolvedSelfServerRevision = 0
                        } else {
                            resolvedKind = .invalidRemotePayload
                            resolvedSelfServerRevision = res.serverRevision
                        }
                    } else {
                        resolvedKind = .sameRecordRevision
                        resolvedSelfServerRevision = res.serverRevision
                    }

                    // If an equipment creation collided with an existing canonical equipment code on server
                    // (e.g. offline/concurrent creation of `il43` vs authoritative `IL43`), automatically coalesce
                    // the duplicate local UUID into the authoritative server UUID and refresh dependent child ops
                    // so the next pass pushes them cleanly with zero duplicate UUIDs and zero orphaned records.
                    if res.entity == .equipment,
                       resolvedKind == .businessRuleCrossRecord,
                       let canonicalServerEq = res.serverPayload?.equipment,
                       canonicalServerEq.id != res.entityId {
                        let localEq = liveDB.equipment.first(where: { $0.id == res.entityId }) ?? localPayload?.equipment
                        let serverCode = Equipment.normalize(canonicalServerEq.code)
                        let localCode = localEq.map { Equipment.normalize($0.code) } ?? serverCode
                        // Strictly Site-local remap: NEVER coalesce equipment across different Sites!
                        let sameSite = localEq?.siteId == canonicalServerEq.siteId
                        if sameSite && !serverCode.isEmpty && serverCode == localCode {
                            let wantsActive = localEq.map { !$0.isDeleted } ?? true
                            remapEquipmentIdentity(
                                from: res.entityId,
                                to: canonicalServerEq,
                                restoreIfServerDeleted: wantsActive,
                                in: &liveDB,
                                now: now
                            )
                            remappedDuplicateEquipmentIds[res.entityId] = canonicalServerEq.id
                            continue
                        }
                    }

                    // If a child session or equipmentAssignment in the SAME batch failed FK solely because
                    // its newly-created local equipment UUID was just remapped to the canonical server UUID,
                    // skip creating a false conflict card — its refreshed pending mutation will push on pass 2.
                    if resolvedKind == .rejectedLocalCreation {
                        if res.entity == .session,
                           let sentEqId = localPayload?.session?.equipmentId,
                           remappedDuplicateEquipmentIds[sentEqId] != nil {
                            continue
                        }
                        if res.entity == .equipmentAssignment,
                           let sentEqId = localPayload?.equipmentAssignment?.equipmentId,
                           remappedDuplicateEquipmentIds[sentEqId] != nil {
                            continue
                        }
                    }

                    // If an equipmentAssignment operation was rejected solely because its parent session
                    // is already conflicted (e.g. rejected earlier in the same push batch, including P1-1
                    // parent-session custody coherence guards), keep the assignment deferred behind the
                    // parent session conflict instead of surfacing a duplicate child conflict card.
                    if res.entity == .equipmentAssignment,
                       let linkedSessionId = localPayload?.equipmentAssignment?.sessionId,
                       (resolvedKind == .rejectedLocalCreation ||
                        (resolvedKind == .businessRuleCrossRecord && resolvedConflictingId == linkedSessionId)),
                       liveDB.conflicts.contains(where: { $0.entity == .session && $0.entityId == linkedSessionId }) {
                        continue
                    }

                    conflictsDetected += 1

                    let conflict = SyncConflict(
                        entity: res.entity,
                        entityId: res.entityId,
                        workerId: workerIdFromPayload(localPayload) ?? workerIdFromPayload(res.serverPayload),
                        workDate: workDateFromPayload(localPayload) ?? workDateFromPayload(res.serverPayload),
                        conflictKind: resolvedKind,
                        conflictingServerEntityId: resolvedConflictingId,
                        serverRevision: resolvedSelfServerRevision,
                        title: conflictTitle(entity: res.entity, kind: resolvedKind, reason: res.reason),
                        localDescription: describePayload(entity: res.entity, payload: localPayload, in: liveDB),
                        remoteDescription: describePayload(entity: res.entity, payload: res.serverPayload, in: liveDB),
                        localPayloadJSON: localJSON,
                        remotePayloadJSON: remoteJSON,
                        detectedAt: now
                    )
                    if let existingIdx = liveDB.conflicts.firstIndex(where: { $0.entity == res.entity && $0.entityId == res.entityId }) {
                        liveDB.conflicts[existingIdx] = conflict
                    } else {
                        liveDB.conflicts.append(conflict)
                    }
                }
            }
        }

        // Apply pulled remote state non-destructively
        var pulledCount = 0
        let pendingKeysNow = Set(liveDB.pendingMutations.map { entityKey($0.entity, $0.entityId) })
        let conflictedKeysNow = Set(liveDB.conflicts.map { entityKey($0.entity, $0.entityId) })

        if pullResponse.fullSnapshot, let snap = pullResponse.snapshot {
            pulledCount += applyFullSnapshotNonDestructively(
                snap,
                into: &liveDB,
                protectedKeys: pendingKeysNow.union(conflictedKeysNow)
            )
            liveDB.syncMetadata.didBackfillShiftSchedules = true
            liveDB.syncMetadata.didBackfillSiteOwnership = true
        } else {
            let protectedKeys = pendingKeysNow.union(conflictedKeysNow)
            if let backfilledSchedules = pullResponse.shiftSchedules {
                for sched in backfilledSchedules where !protectedKeys.contains(entityKey(.shiftSchedule, sched.id)) {
                    upsert(sched, into: &liveDB.shiftSchedules)
                    pulledCount += 1
                }
                liveDB.syncMetadata.didBackfillShiftSchedules = true
            }
            if let siteBackfill = pullResponse.siteOwnershipBackfill {
                for site in siteBackfill.sites where !protectedKeys.contains(entityKey(.workSite, site.id)) {
                    upsert(site, into: &liveDB.sites)
                    pulledCount += 1
                }
                for serverWorker in siteBackfill.workers {
                    let key = entityKey(.worker, serverWorker.id)
                    if protectedKeys.contains(key) {
                        // Preserve offline local edits while restoring authoritative server Site ownership if local was nil.
                        // Refresh the pending mutation operationId so the follow-up push submits the recovered siteId cleanly.
                        if let idx = liveDB.workers.firstIndex(where: { $0.id == serverWorker.id }),
                           liveDB.workers[idx].siteId == nil,
                           let authoritativeSite = serverWorker.siteId {
                            liveDB.workers[idx].siteId = authoritativeSite
                            if let mIdx = liveDB.pendingMutations.firstIndex(where: { $0.entity == .worker && $0.entityId == serverWorker.id }) {
                                liveDB.pendingMutations[mIdx].operationId = UUID()
                            }
                            pulledCount += 1
                        }
                    } else if let idx = liveDB.workers.firstIndex(where: { $0.id == serverWorker.id }) {
                        if liveDB.workers[idx].siteId == nil || serverWorker.revision >= liveDB.workers[idx].revision {
                            liveDB.workers[idx] = serverWorker
                            pulledCount += 1
                        }
                    } else {
                        liveDB.workers.append(serverWorker)
                        pulledCount += 1
                    }
                }
                for serverEq in siteBackfill.equipment {
                    let key = entityKey(.equipment, serverEq.id)
                    if protectedKeys.contains(key) {
                        if let idx = liveDB.equipment.firstIndex(where: { $0.id == serverEq.id }),
                           liveDB.equipment[idx].siteId == nil,
                           let authoritativeSite = serverEq.siteId {
                            liveDB.equipment[idx].siteId = authoritativeSite
                            if let mIdx = liveDB.pendingMutations.firstIndex(where: { $0.entity == .equipment && $0.entityId == serverEq.id }) {
                                liveDB.pendingMutations[mIdx].operationId = UUID()
                            }
                            pulledCount += 1
                        }
                    } else if let idx = liveDB.equipment.firstIndex(where: { $0.id == serverEq.id }) {
                        if liveDB.equipment[idx].siteId == nil || serverEq.revision >= liveDB.equipment[idx].revision {
                            liveDB.equipment[idx] = serverEq
                            pulledCount += 1
                        }
                    } else {
                        liveDB.equipment.append(serverEq)
                        pulledCount += 1
                    }
                }
                liveDB.syncMetadata.didBackfillSiteOwnership = true
                // Ensure the SyncCoordinator immediately schedules the follow-up pass to push any
                // pending mutations that were intentionally deferred until Site ownership backfill completed.
                if batch.backfillSiteOwnership && !batch.operations.isEmpty && pulledCount == 0 {
                    pulledCount = 1
                }
            }
            for change in pullResponse.changes {
                let key = entityKey(change.entity, change.entityId)
                if conflictedKeysNow.contains(key) {
                    continue
                }
                if let pending = liveDB.pendingMutations.first(where: { $0.entity == change.entity && $0.entityId == change.entityId }) {
                    if change.revision > pending.baseRevision && !serverAcknowledgedKeys.contains(key) {
                        conflictsDetected += 1
                        let localPayload = extractPayload(entity: change.entity, entityId: change.entityId, from: liveDB)
                        let localJSON = (try? encoder.encode(localPayload)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                        let remoteJSON = (try? encoder.encode(change.payload)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
                        let conflict = SyncConflict(
                            entity: change.entity,
                            entityId: change.entityId,
                            workerId: workerIdFromPayload(localPayload) ?? workerIdFromPayload(change.payload),
                            workDate: workDateFromPayload(localPayload) ?? workDateFromPayload(change.payload),
                            conflictKind: .sameRecordRevision,
                            conflictingServerEntityId: change.entityId,
                            serverRevision: change.revision,
                            title: conflictTitle(entity: change.entity, kind: .sameRecordRevision, reason: "Dữ liệu máy chủ đã thay đổi song song"),
                            localDescription: describePayload(entity: change.entity, payload: localPayload, in: liveDB),
                            remoteDescription: describePayload(entity: change.entity, payload: change.payload, in: liveDB),
                            localPayloadJSON: localJSON,
                            remotePayloadJSON: remoteJSON,
                            detectedAt: now
                        )
                        if let existingIdx = liveDB.conflicts.firstIndex(where: { $0.entity == change.entity && $0.entityId == change.entityId }) {
                            liveDB.conflicts[existingIdx] = conflict
                        } else {
                            liveDB.conflicts.append(conflict)
                        }
                    }
                    continue
                }

                applyRemotePayload(entity: change.entity, payload: change.payload, into: &liveDB)
                pulledCount += 1
            }
        }

        let newLatestSeq = max(liveDB.syncMetadata.lastSyncSeq, max(pushResponse?.latestSeq ?? 0, pullResponse.latestSeq))
        liveDB.syncMetadata.lastSyncSeq = newLatestSeq
        liveDB.syncMetadata.lastSyncedAt = now
        liveDB.syncMetadata.lastError = nil

        liveDB.payrollRules = PayrollRule.ensuringCurrentDefaults(in: liveDB.payrollRules)

        _ = reconcileCanonicalEquipment(in: &liveDB, now: now)
        _ = revalidateExpiredFutureStartConflicts(in: &liveDB, now: pullResponse.serverTime)

        let remainingSyncable = syncablePendingCount(in: liveDB)

        return SyncRunOutcome(
            pushedApplied: appliedCount,
            pushedDuplicates: duplicateCount,
            conflictsDetected: conflictsDetected,
            pulledChanges: pulledCount,
            latestSeq: newLatestSeq,
            remainingSyncablePendingCount: remainingSyncable,
            unresolvedConflictCount: liveDB.conflicts.count
        )
    }

    /// Safely revalidates existing conflicts that relate EXCLUSIVELY to a now-expired same-day
    /// future-start restriction (or a previously conflicted session whose pending mutation carries
    /// valid bound operator approval). Never auto-resolves revision, equipment custody, Site ownership,
    /// archival, premature-checkout, or payment conflicts.
    @discardableResult
    public static func revalidateExpiredFutureStartConflicts(
        in db: inout DatabaseSnapshot,
        now: Date = Date()
    ) -> Int {
        var recoveredIds: [UUID] = []
        for conflict in db.conflicts {
            guard conflict.entity == .session,
                  conflict.conflictKind == .rejectedLocalCreation,
                  conflict.serverRevision == 0,
                  !conflict.hasValidRemotePayload,
                  conflict.title.contains("Giờ vào không được lớn hơn giờ hiện tại"),
                  !conflict.title.contains("Không thể ra ca trước giờ vào") else {
                continue
            }
            guard let session = db.sessions.first(where: { $0.id == conflict.entityId && !$0.isDeleted && $0.state == .active }),
                  let startMin = session.startMinute else {
                continue
            }
            let hasArrived = AttendanceService.hasSessionStartArrived(workDate: session.workDate, startMinute: startMin, relativeTo: now)
            let existingMutation = db.pendingMutations.first(where: { $0.entity == .session && $0.entityId == session.id })
            let hasValidBoundApproval = existingMutation?.isFutureStartApproved(for: session) == true
            guard hasArrived || hasValidBoundApproval else {
                continue
            }
            // Verify no other active session for the same worker or same equipment exists locally
            let hasWorkerConflict = db.sessions.contains(where: {
                !$0.isDeleted && $0.id != session.id && $0.workerId == session.workerId && $0.state == .active
            })
            let hasEquipmentConflict = session.equipmentId.map { eqId in
                db.sessions.contains(where: {
                    !$0.isDeleted && $0.id != session.id && $0.equipmentId == eqId && $0.state == .active
                })
            } ?? false
            guard !hasWorkerConflict && !hasEquipmentConflict else {
                continue
            }

            if let mIdx = db.pendingMutations.firstIndex(where: { $0.entity == .session && $0.entityId == session.id }) {
                db.pendingMutations[mIdx].baseRevision = 0
                db.pendingMutations[mIdx].operationId = UUID()
                db.pendingMutations[mIdx].localUpdatedAt = now
                if !db.pendingMutations[mIdx].isFutureStartApproved(for: session) {
                    db.pendingMutations[mIdx].allowFutureStartToday = nil
                    db.pendingMutations[mIdx].approvedFutureStartWorkDate = nil
                    db.pendingMutations[mIdx].approvedFutureStartMinute = nil
                }
            } else {
                db.pendingMutations.append(PendingMutation(
                    operationId: UUID(),
                    entity: .session,
                    entityId: session.id,
                    baseRevision: 0,
                    localUpdatedAt: now,
                    workDate: session.workDate,
                    workerId: session.workerId
                ))
            }
            db.auditLog.append(AuditEvent(
                entityType: "sync_conflict",
                entityId: session.id.uuidString,
                action: "auto_revalidate_expired_future_start",
                timestamp: now,
                source: .iosApp,
                summary: "Tự động mở khóa đồng bộ cho phiên \(session.formattedRangeVietnamese) sau khi điều kiện giờ vào đã hợp lệ"
            ))
            recoveredIds.append(conflict.id)
        }
        if !recoveredIds.isEmpty {
            let recoveredSet = Set(recoveredIds)
            db.conflicts.removeAll { recoveredSet.contains($0.id) }
        }
        return recoveredIds.count
    }

    /// Convenience sync for tests and background helpers when caller owns `db`.
    /// When Pass 1 defers pending pushes to complete Site ownership backfill first, automatically
    /// executes Pass 2 so pending offline mutations are pushed with their recovered Site ownership.
    public func synchronize(db: inout DatabaseSnapshot, deviceId: String, now: Date = Date()) async throws -> SyncRunOutcome {
        _ = Self.revalidateExpiredFutureStartConflicts(in: &db, now: now)
        let batch1 = Self.prepareSyncBatch(from: db, deviceId: deviceId)
        let (pushResp1, pullResp1) = try await executeNetworkRoundTrip(batch: batch1)
        let outcome1 = Self.mergeSyncResults(into: &db, batch: batch1, pushResponse: pushResp1, pullResponse: pullResp1, now: now)

        if batch1.backfillSiteOwnership && !batch1.operations.isEmpty && outcome1.hasRemainingPendingMutations && db.syncMetadata.didBackfillSiteOwnership {
            let batch2 = Self.prepareSyncBatch(from: db, deviceId: deviceId)
            let (pushResp2, pullResp2) = try await executeNetworkRoundTrip(batch: batch2)
            let outcome2 = Self.mergeSyncResults(into: &db, batch: batch2, pushResponse: pushResp2, pullResponse: pullResp2, now: now)
            return SyncRunOutcome(
                pushedApplied: outcome1.pushedApplied + outcome2.pushedApplied,
                pushedDuplicates: outcome1.pushedDuplicates + outcome2.pushedDuplicates,
                conflictsDetected: outcome1.conflictsDetected + outcome2.conflictsDetected,
                pulledChanges: outcome1.pulledChanges + outcome2.pulledChanges,
                latestSeq: max(outcome1.latestSeq, outcome2.latestSeq),
                remainingSyncablePendingCount: outcome2.remainingSyncablePendingCount,
                unresolvedConflictCount: outcome2.unresolvedConflictCount
            )
        }
        return outcome1
    }

    /// Resolves an explicit conflict safely according to `conflict.conflictKind` and `conflict.allowedChoices`.
    /// - Same-record conflicts support `.keepLocal` and `.keepRemote` (validated to match `conflict.entityId`).
    /// - Cross-record business-rule conflicts support `.discardLocalAndAcceptServer` (applies authoritative server
    ///   record, removes the rejected local record + any orphaned equipment assignments + their pending mutations,
    ///   and preserves the rejected local payload in `db.auditLog` for recovery).
    /// - Rejected local creations support `.discardLocal` (clean removal + audit trail) or `.retryLocal`.
    public static func resolveConflict(
        in db: inout DatabaseSnapshot,
        conflictId: UUID,
        choice: ConflictResolutionChoice,
        now: Date = Date()
    ) throws {
        guard let idx = db.conflicts.firstIndex(where: { $0.id == conflictId }) else {
            throw SyncError.conflictNotFound
        }
        let conflict = db.conflicts[idx]
        guard conflict.allowedChoices.contains(choice) else {
            throw SyncError.invalidConflictResolution("Lựa chọn xử lý xung đột không hợp lệ cho loại xung đột này.")
        }

        let decoder = SelfHostedJSONCodec.makeDecoder()

        switch choice {
        case .keepLocal:
            guard conflict.serverRevision > 0 else {
                throw SyncError.invalidConflictResolution("Không có phiên bản máy chủ hợp lệ để ghi đè cục bộ.")
            }
            let restoredFutureApproval = Self.recoveredFutureApproval(for: conflict, in: db, decoder: decoder)
            if let mIdx = db.pendingMutations.firstIndex(where: { $0.entity == conflict.entity && $0.entityId == conflict.entityId }) {
                db.pendingMutations[mIdx].baseRevision = conflict.serverRevision
                db.pendingMutations[mIdx].operationId = UUID()
                db.pendingMutations[mIdx].localUpdatedAt = now
                if conflict.entity == .workSite {
                    // Conflict retry MUST NEVER implicitly reactivate an archived Site
                    db.pendingMutations[mIdx].explicitSiteRestore = nil
                }
                if conflict.entity == .session, let liveSession = db.sessions.first(where: { $0.id == conflict.entityId }) {
                    if !db.pendingMutations[mIdx].isFutureStartApproved(for: liveSession) {
                        if let restored = restoredFutureApproval {
                            db.pendingMutations[mIdx].allowFutureStartToday = true
                            db.pendingMutations[mIdx].approvedFutureStartWorkDate = restored.workDate
                            db.pendingMutations[mIdx].approvedFutureStartMinute = restored.startMinute
                        } else {
                            db.pendingMutations[mIdx].allowFutureStartToday = nil
                            db.pendingMutations[mIdx].approvedFutureStartWorkDate = nil
                            db.pendingMutations[mIdx].approvedFutureStartMinute = nil
                        }
                    }
                }
            } else {
                db.pendingMutations.append(PendingMutation(
                    operationId: UUID(),
                    entity: conflict.entity,
                    entityId: conflict.entityId,
                    baseRevision: conflict.serverRevision,
                    localUpdatedAt: now,
                    workDate: conflict.workDate,
                    workerId: conflict.workerId,
                    allowFutureStartToday: restoredFutureApproval != nil ? true : nil,
                    approvedFutureStartWorkDate: restoredFutureApproval?.workDate,
                    approvedFutureStartMinute: restoredFutureApproval?.startMinute
                ))
            }
            db.auditLog.append(AuditEvent(
                entityType: "sync_conflict",
                entityId: conflict.entityId.uuidString,
                action: "resolve_keep_local",
                timestamp: now,
                source: .iosApp,
                summary: "Giữ bản trên iPhone cho: \(conflict.title)",
                beforeJSON: conflict.remotePayloadJSON.isEmpty ? nil : conflict.remotePayloadJSON,
                afterJSON: conflict.localPayloadJSON
            ))

        case .keepRemote:
            guard let data = conflict.remotePayloadJSON.data(using: .utf8),
                  let remotePayload = try? decoder.decode(WireEntityPayload.self, from: data),
                  remotePayload.entityId(for: conflict.entity) == conflict.entityId else {
                throw SyncError.invalidConflictResolution("Bản máy chủ không khớp mã bản ghi — hãy chọn xử lý xung đột khác bản ghi.")
            }
            applyRemotePayload(entity: conflict.entity, payload: remotePayload, into: &db)
            db.pendingMutations.removeAll { $0.entity == conflict.entity && $0.entityId == conflict.entityId }
            db.auditLog.append(AuditEvent(
                entityType: "sync_conflict",
                entityId: conflict.entityId.uuidString,
                action: "resolve_keep_remote",
                timestamp: now,
                source: .server,
                summary: "Áp dụng bản máy chủ cho: \(conflict.title)",
                beforeJSON: conflict.localPayloadJSON,
                afterJSON: conflict.remotePayloadJSON
            ))

        case .discardLocalAndAcceptServer:
            if let data = conflict.remotePayloadJSON.data(using: .utf8),
               let remotePayload = try? decoder.decode(WireEntityPayload.self, from: data),
               remotePayload.entityId(for: conflict.entity) != nil {
                applyRemotePayload(entity: conflict.entity, payload: remotePayload, into: &db)
            }
            discardRejectedLocalEntity(entity: conflict.entity, entityId: conflict.entityId, from: &db)
            db.auditLog.append(AuditEvent(
                entityType: "sync_conflict",
                entityId: conflict.entityId.uuidString,
                action: "conflict_discard_local_accept_server",
                timestamp: now,
                source: .server,
                summary: "Hủy bản xung đột cục bộ & nhận bản máy chủ: \(conflict.title)",
                beforeJSON: conflict.localPayloadJSON,
                afterJSON: conflict.remotePayloadJSON.isEmpty ? nil : conflict.remotePayloadJSON
            ))

        case .discardLocal:
            discardRejectedLocalEntity(entity: conflict.entity, entityId: conflict.entityId, from: &db)
            db.auditLog.append(AuditEvent(
                entityType: "sync_conflict",
                entityId: conflict.entityId.uuidString,
                action: "conflict_discard_local",
                timestamp: now,
                source: .iosApp,
                summary: "Gỡ bản cục bộ chưa hợp lệ (đã lưu nhật ký khôi phục): \(conflict.title)",
                beforeJSON: conflict.localPayloadJSON,
                afterJSON: nil
            ))

        case .retryLocal:
            let restoredFutureApproval = Self.recoveredFutureApproval(for: conflict, in: db, decoder: decoder)
            if let mIdx = db.pendingMutations.firstIndex(where: { $0.entity == conflict.entity && $0.entityId == conflict.entityId }) {
                db.pendingMutations[mIdx].baseRevision = 0
                db.pendingMutations[mIdx].operationId = UUID()
                db.pendingMutations[mIdx].localUpdatedAt = now
                if conflict.entity == .session, let liveSession = db.sessions.first(where: { $0.id == conflict.entityId }) {
                    if !db.pendingMutations[mIdx].isFutureStartApproved(for: liveSession) {
                        if let restored = restoredFutureApproval {
                            db.pendingMutations[mIdx].allowFutureStartToday = true
                            db.pendingMutations[mIdx].approvedFutureStartWorkDate = restored.workDate
                            db.pendingMutations[mIdx].approvedFutureStartMinute = restored.startMinute
                        } else {
                            db.pendingMutations[mIdx].allowFutureStartToday = nil
                            db.pendingMutations[mIdx].approvedFutureStartWorkDate = nil
                            db.pendingMutations[mIdx].approvedFutureStartMinute = nil
                        }
                    }
                }
            } else {
                db.pendingMutations.append(PendingMutation(
                    operationId: UUID(),
                    entity: conflict.entity,
                    entityId: conflict.entityId,
                    baseRevision: 0,
                    localUpdatedAt: now,
                    workDate: conflict.workDate,
                    workerId: conflict.workerId,
                    allowFutureStartToday: restoredFutureApproval != nil ? true : nil,
                    approvedFutureStartWorkDate: restoredFutureApproval?.workDate,
                    approvedFutureStartMinute: restoredFutureApproval?.startMinute
                ))
            }
            db.auditLog.append(AuditEvent(
                entityType: "sync_conflict",
                entityId: conflict.entityId.uuidString,
                action: "conflict_retry_local",
                timestamp: now,
                source: .iosApp,
                summary: "Thử đồng bộ lại bản cục bộ: \(conflict.title)",
                beforeJSON: conflict.localPayloadJSON,
                afterJSON: conflict.localPayloadJSON
            ))
        }

        db.conflicts.remove(at: idx)
    }

    // MARK: - Canonical Equipment Deduplication & Remapping

    /// Coalesces any duplicate equipment records sharing the same canonical code (`Equipment.normalize(code)`)
    /// into a single authoritative UUID while preserving all local sessions, assignments, and pending sync ops.
    @discardableResult
    public static func reconcileCanonicalEquipment(
        in db: inout DatabaseSnapshot,
        now: Date = Date()
    ) -> Int {
        // Normalize stored codes first
        for idx in db.equipment.indices {
            let canonical = Equipment.normalize(db.equipment[idx].code)
            if !canonical.isEmpty {
                db.equipment[idx].code = canonical
                db.equipment[idx].normalizedCode = canonical
            }
        }

        struct SiteCodeKey: Hashable {
            let siteId: UUID?
            let code: String
        }
        let grouped = Dictionary(grouping: db.equipment, by: {
            SiteCodeKey(siteId: $0.siteId, code: Equipment.normalize($0.code))
        })
        let unpushedEquipmentIds = Set(
            db.pendingMutations
                .filter { $0.entity == .equipment && $0.baseRevision == 0 }
                .map(\.entityId)
        )
        var mergedCount = 0

        for (groupKey, group) in grouped where !groupKey.code.isEmpty && group.count > 1 {
            // Pick authoritative keeper:
            // 1. Server-acknowledged (not an unpushed baseRevision==0 local creation)
            // 2. Non-deleted over soft-deleted
            // 3. Higher reference count across sessions + assignments
            // 4. Earlier createdAt
            // 5. Deterministic UUID tie-breaker
            let refCounts: [UUID: Int] = Dictionary(uniqueKeysWithValues: group.map { eq in
                let sCount = db.sessions.filter { $0.equipmentId == eq.id }.count
                let aCount = db.equipmentAssignments.filter { $0.equipmentId == eq.id }.count
                return (eq.id, sCount + aCount)
            })
            let sorted = group.sorted { lhs, rhs in
                let lLocalOnly = unpushedEquipmentIds.contains(lhs.id)
                let rLocalOnly = unpushedEquipmentIds.contains(rhs.id)
                if lLocalOnly != rLocalOnly { return !lLocalOnly && rLocalOnly }
                if lhs.isDeleted != rhs.isDeleted { return !lhs.isDeleted && rhs.isDeleted }
                let lRefs = refCounts[lhs.id] ?? 0
                let rRefs = refCounts[rhs.id] ?? 0
                if lRefs != rRefs { return lRefs > rRefs }
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            guard let keeper = sorted.first else { continue }
            for dup in sorted.dropFirst() {
                let wantsActive = !dup.isDeleted && unpushedEquipmentIds.contains(dup.id)
                remapEquipmentIdentity(
                    from: dup.id,
                    to: keeper,
                    restoreIfServerDeleted: wantsActive,
                    in: &db,
                    now: now
                )
                mergedCount += 1
            }
        }

        return mergedCount
    }

    private static func remapEquipmentIdentity(
        from duplicateId: UUID,
        to canonicalEquipment: Equipment,
        restoreIfServerDeleted: Bool,
        in db: inout DatabaseSnapshot,
        now: Date
    ) {
        var canonical = canonicalEquipment
        let normalized = Equipment.normalize(canonical.code)
        if !normalized.isEmpty {
            canonical.code = normalized
            canonical.normalizedCode = normalized
        }

        // Ensure canonical record is present in db.equipment
        if let existingIdx = db.equipment.firstIndex(where: { $0.id == canonical.id }) {
            if canonical.revision >= db.equipment[existingIdx].revision {
                db.equipment[existingIdx] = canonical
            } else {
                canonical = db.equipment[existingIdx]
            }
        } else {
            db.equipment.append(canonical)
        }

        // If the authoritative server equipment was soft-deleted while the local device actively created/used it,
        // restore the authoritative equipment UUID in place instead of spawning a second UUID!
        if restoreIfServerDeleted && canonical.isDeleted,
           let idx = db.equipment.firstIndex(where: { $0.id == canonical.id }) {
            let baseRev = db.equipment[idx].revision
            db.equipment[idx].deletedAt = nil
            db.equipment[idx].isActive = true
            db.equipment[idx].lastUsedAt = now
            db.equipment[idx].updatedAt = now
            db.equipment[idx].revision = baseRev + 1
            if let mIdx = db.pendingMutations.firstIndex(where: { $0.entity == .equipment && $0.entityId == canonical.id }) {
                db.pendingMutations[mIdx].operationId = UUID()
                db.pendingMutations[mIdx].localUpdatedAt = now
            } else {
                db.pendingMutations.append(PendingMutation(
                    operationId: UUID(),
                    entity: .equipment,
                    entityId: canonical.id,
                    baseRevision: baseRev,
                    localUpdatedAt: now
                ))
            }
        }

        // Remap all sessions referencing duplicateId -> canonical.id
        var remappedSessionIds = Set<UUID>()
        for idx in db.sessions.indices where db.sessions[idx].equipmentId == duplicateId {
            db.sessions[idx].equipmentId = canonical.id
            remappedSessionIds.insert(db.sessions[idx].id)
        }

        // Remap all equipmentAssignments referencing duplicateId -> canonical.id
        var remappedAssignmentIds = Set<UUID>()
        for idx in db.equipmentAssignments.indices where db.equipmentAssignments[idx].equipmentId == duplicateId {
            db.equipmentAssignments[idx].equipmentId = canonical.id
            remappedAssignmentIds.insert(db.equipmentAssignments[idx].id)
        }

        // Refresh pending mutations on remapped children so next sync pass pushes them with the canonical UUID
        for idx in db.pendingMutations.indices {
            let m = db.pendingMutations[idx]
            if (m.entity == .session && remappedSessionIds.contains(m.entityId))
                || (m.entity == .equipmentAssignment && remappedAssignmentIds.contains(m.entityId)) {
                db.pendingMutations[idx].operationId = UUID()
                db.pendingMutations[idx].localUpdatedAt = now
            }
        }

        // Remove temporary rejectedLocalCreation conflicts on remapped children (caused solely by missing duplicate FK)
        db.conflicts.removeAll { c in
            c.conflictKind == .rejectedLocalCreation && (
                (c.entity == .session && remappedSessionIds.contains(c.entityId))
                || (c.entity == .equipmentAssignment && remappedAssignmentIds.contains(c.entityId))
            )
        }

        // Remove duplicate equipment record, its pending mutation, and any conflict on it
        db.equipment.removeAll { $0.id == duplicateId }
        db.pendingMutations.removeAll { $0.entity == .equipment && $0.entityId == duplicateId }
        db.conflicts.removeAll { $0.entity == .equipment && $0.entityId == duplicateId }

        db.auditLog.append(AuditEvent(
            entityType: "equipment",
            entityId: canonical.id.uuidString,
            action: "equipment_canonical_remap",
            timestamp: now,
            source: .server,
            summary: "Hợp nhất mã máy trùng \(canonical.code) về định danh chuẩn (\(remappedSessionIds.count) phiên, \(remappedAssignmentIds.count) lượt giao máy)"
        ))
    }

    // MARK: - Private Merge, Discard & Extraction Helpers

    /// Recovers bound future-start approval from `conflict.localPayloadJSON` ONLY when the original
    /// rejected payload explicitly carried `sessionAllowFutureStartToday == true` AND the live local
    /// session is still `.active`, non-deleted, and matches the exact `(workDate, startMinute)`.
    private static func recoveredFutureApproval(
        for conflict: SyncConflict,
        in db: DatabaseSnapshot,
        decoder: JSONDecoder
    ) -> (workDate: WorkDate, startMinute: Int)? {
        guard conflict.entity == .session,
              let liveSession = db.sessions.first(where: { $0.id == conflict.entityId && !$0.isDeleted && $0.state == .active }),
              let liveStart = liveSession.startMinute,
              let data = conflict.localPayloadJSON.data(using: .utf8),
              let decoded = try? decoder.decode(WireEntityPayload.self, from: data),
              decoded.sessionAllowFutureStartToday == true,
              let origSession = decoded.session,
              origSession.workDate == liveSession.workDate,
              origSession.startMinute == liveStart else {
            return nil
        }
        return (liveSession.workDate, liveStart)
    }

    /// Removes a rejected local entity cleanly AND cleans up any orphaned child `EquipmentAssignment`
    /// and pending outbox mutations so payroll, equipment availability, and server state converge cleanly.
    private static func discardRejectedLocalEntity(entity: SyncMutationEntity, entityId: UUID, from db: inout DatabaseSnapshot) {
        switch entity {
        case .worker:
            db.workers.removeAll { $0.id == entityId }
        case .equipment:
            db.equipment.removeAll { $0.id == entityId }
        case .equipmentAssignment:
            db.equipmentAssignments.removeAll { $0.id == entityId }
        case .workSite:
            db.sites.removeAll { $0.id == entityId }
        case .session:
            db.sessions.removeAll { $0.id == entityId }
            // Also clean up any orphaned EquipmentAssignment tied to this rejected local session!
            let orphanedAssignmentIds = Set(db.equipmentAssignments.filter { $0.sessionId == entityId }.map(\.id))
            if !orphanedAssignmentIds.isEmpty {
                db.equipmentAssignments.removeAll { orphanedAssignmentIds.contains($0.id) }
                db.pendingMutations.removeAll { $0.entity == .equipmentAssignment && orphanedAssignmentIds.contains($0.entityId) }
                db.conflicts.removeAll { $0.entity == .equipmentAssignment && orphanedAssignmentIds.contains($0.entityId) }
            }
        case .payment:
            db.payments.removeAll { $0.id == entityId }
        case .payrollRule:
            db.payrollRules.removeAll { $0.id == entityId }
            if db.payrollRules.isEmpty { db.payrollRules = [.v1Default] }
        case .shiftSchedule:
            db.shiftSchedules.removeAll { $0.id == entityId }
        }
        db.pendingMutations.removeAll { $0.entity == entity && $0.entityId == entityId }
    }

    private static func entityKey(_ entity: SyncMutationEntity, _ id: UUID) -> String {
        "\(entity.rawValue)|\(id.uuidString)"
    }

    private static func entityOrder(_ entity: SyncMutationEntity) -> Int {
        switch entity {
        case .workSite: return 0
        case .worker: return 1
        case .equipment: return 2
        case .payrollRule: return 3
        case .shiftSchedule: return 4
        case .session: return 5
        case .equipmentAssignment: return 6
        case .payment: return 7
        }
    }

    private static func isActiveAcquisition(entity: SyncMutationEntity, entityId: UUID, in db: DatabaseSnapshot) -> Bool {
        switch entity {
        case .session:
            guard let s = db.sessions.first(where: { $0.id == entityId }) else { return false }
            return !s.isDeleted && s.state == .active
        case .equipmentAssignment:
            guard let a = db.equipmentAssignments.first(where: { $0.id == entityId }) else { return false }
            return a.deletedAt == nil && a.returnedAt == nil
        default:
            return false
        }
    }

    private static func extractPayload(entity: SyncMutationEntity, entityId: UUID, from db: DatabaseSnapshot) -> WireEntityPayload? {
        switch entity {
        case .worker:
            return db.workers.first(where: { $0.id == entityId }).map { WireEntityPayload(worker: $0) }
        case .equipment:
            return db.equipment.first(where: { $0.id == entityId }).map { WireEntityPayload(equipment: $0) }
        case .equipmentAssignment:
            return db.equipmentAssignments.first(where: { $0.id == entityId }).map { WireEntityPayload(equipmentAssignment: $0) }
        case .workSite:
            return db.sites.first(where: { $0.id == entityId }).map { WireEntityPayload(workSite: $0) }
        case .session:
            return db.sessions.first(where: { $0.id == entityId }).map { WireEntityPayload(session: $0) }
        case .payment:
            return db.payments.first(where: { $0.id == entityId }).map { WireEntityPayload(payment: $0) }
        case .payrollRule:
            return db.payrollRules.first(where: { $0.id == entityId }).map { WireEntityPayload(payrollRule: $0) }
        case .shiftSchedule:
            return db.shiftSchedules.first(where: { $0.id == entityId }).map { WireEntityPayload(shiftSchedule: $0) }
        }
    }

    private static func updateLocalRevision(in db: inout DatabaseSnapshot, entity: SyncMutationEntity, entityId: UUID, serverRevision: Int) {
        switch entity {
        case .worker:
            if let i = db.workers.firstIndex(where: { $0.id == entityId }) { db.workers[i].revision = serverRevision }
        case .equipment:
            if let i = db.equipment.firstIndex(where: { $0.id == entityId }) { db.equipment[i].revision = serverRevision }
        case .equipmentAssignment:
            if let i = db.equipmentAssignments.firstIndex(where: { $0.id == entityId }) { db.equipmentAssignments[i].revision = serverRevision }
        case .workSite:
            if let i = db.sites.firstIndex(where: { $0.id == entityId }) { db.sites[i].revision = serverRevision }
        case .session:
            if let i = db.sessions.firstIndex(where: { $0.id == entityId }) { db.sessions[i].revision = serverRevision }
        case .payment:
            if let i = db.payments.firstIndex(where: { $0.id == entityId }) { db.payments[i].revision = serverRevision }
        case .payrollRule:
            if let i = db.payrollRules.firstIndex(where: { $0.id == entityId }) { db.payrollRules[i].revision = serverRevision }
        case .shiftSchedule:
            if let i = db.shiftSchedules.firstIndex(where: { $0.id == entityId }) { db.shiftSchedules[i].revision = serverRevision }
        }
    }

    private static func applyFullSnapshotNonDestructively(
        _ snap: SyncFullSnapshotPayload,
        into db: inout DatabaseSnapshot,
        protectedKeys: Set<String>
    ) -> Int {
        var count = 0
        for item in snap.workers {
            if protectedKeys.contains(entityKey(.worker, item.id)) {
                if let idx = db.workers.firstIndex(where: { $0.id == item.id }),
                   db.workers[idx].siteId == nil,
                   let authoritativeSite = item.siteId {
                    db.workers[idx].siteId = authoritativeSite
                    if let mIdx = db.pendingMutations.firstIndex(where: { $0.entity == .worker && $0.entityId == item.id }) {
                        db.pendingMutations[mIdx].operationId = UUID()
                    }
                    count += 1
                }
            } else {
                upsert(item, into: &db.workers); count += 1
            }
        }
        for item in snap.equipment {
            if protectedKeys.contains(entityKey(.equipment, item.id)) {
                if let idx = db.equipment.firstIndex(where: { $0.id == item.id }),
                   db.equipment[idx].siteId == nil,
                   let authoritativeSite = item.siteId {
                    db.equipment[idx].siteId = authoritativeSite
                    if let mIdx = db.pendingMutations.firstIndex(where: { $0.entity == .equipment && $0.entityId == item.id }) {
                        db.pendingMutations[mIdx].operationId = UUID()
                    }
                    count += 1
                }
            } else {
                upsert(item, into: &db.equipment); count += 1
            }
        }
        for item in snap.sites where !protectedKeys.contains(entityKey(.workSite, item.id)) {
            upsert(item, into: &db.sites); count += 1
        }
        for item in snap.payrollRules where !protectedKeys.contains(entityKey(.payrollRule, item.id)) {
            upsert(item, into: &db.payrollRules); count += 1
        }
        for item in snap.shiftSchedules where !protectedKeys.contains(entityKey(.shiftSchedule, item.id)) {
            upsert(item, into: &db.shiftSchedules); count += 1
        }
        for item in snap.sessions where !protectedKeys.contains(entityKey(.session, item.id)) {
            upsert(item, into: &db.sessions); count += 1
        }
        for item in snap.equipmentAssignments where !protectedKeys.contains(entityKey(.equipmentAssignment, item.id)) {
            upsert(item, into: &db.equipmentAssignments); count += 1
        }
        for item in snap.payments where !protectedKeys.contains(entityKey(.payment, item.id)) {
            upsert(item, into: &db.payments); count += 1
        }
        return count
    }

    private static func applyRemotePayload(entity: SyncMutationEntity, payload: WireEntityPayload, into db: inout DatabaseSnapshot) {
        switch entity {
        case .worker:
            if let v = payload.worker { upsert(v, into: &db.workers) }
        case .equipment:
            if let v = payload.equipment { upsert(v, into: &db.equipment) }
        case .equipmentAssignment:
            if let v = payload.equipmentAssignment { upsert(v, into: &db.equipmentAssignments) }
        case .workSite:
            if let v = payload.workSite { upsert(v, into: &db.sites) }
        case .session:
            if let v = payload.session { upsert(v, into: &db.sessions) }
        case .payment:
            if let v = payload.payment { upsert(v, into: &db.payments) }
        case .payrollRule:
            if let v = payload.payrollRule { upsert(v, into: &db.payrollRules) }
        case .shiftSchedule:
            if let v = payload.shiftSchedule { upsert(v, into: &db.shiftSchedules) }
        }
    }

    private static func upsert<T: Identifiable>(_ item: T, into array: inout [T]) {
        if let idx = array.firstIndex(where: { $0.id == item.id }) {
            array[idx] = item
        } else {
            array.append(item)
        }
    }

    private static func workerIdFromPayload(_ payload: WireEntityPayload?) -> UUID? {
        payload?.worker?.id ?? payload?.session?.workerId ?? payload?.equipmentAssignment?.workerId ?? payload?.payment?.workerId
    }

    private static func workDateFromPayload(_ payload: WireEntityPayload?) -> WorkDate? {
        payload?.session?.workDate ?? payload?.equipmentAssignment?.workDate ?? payload?.payment?.weekStart ?? payload?.shiftSchedule?.workDate
    }

    private static func conflictTitle(entity: SyncMutationEntity, kind: SyncConflictKind, reason: String?) -> String {
        let label: String
        switch entity {
        case .worker: label = "Nhân công"
        case .equipment: label = "Mã máy"
        case .equipmentAssignment: label = "Giao/trả máy"
        case .workSite: label = "Công trình"
        case .session: label = "Phiên chấm công"
        case .payment: label = "Thanh toán lương"
        case .payrollRule: label = "Quy tắc lương"
        case .shiftSchedule: label = "Lịch Ca tối"
        }
        let kindPrefix: String
        switch kind {
        case .sameRecordRevision: kindPrefix = "Xung đột phiên bản"
        case .businessRuleCrossRecord: kindPrefix = "Xung đột quy tắc"
        case .rejectedLocalCreation: kindPrefix = "Bản ghi bị từ chối"
        case .invalidRemotePayload: kindPrefix = "Xung đột dữ liệu"
        }
        if let reason, !reason.isEmpty {
            return "\(kindPrefix) (\(label)): \(reason)"
        }
        return "\(kindPrefix): \(label)"
    }

    private static func describePayload(entity: SyncMutationEntity, payload: WireEntityPayload?, in db: DatabaseSnapshot) -> String {
        guard let payload else { return "(Không có bản ghi tương ứng trên máy chủ)" }
        switch entity {
        case .worker:
            return payload.worker?.displayNameWithBirthYear ?? "?"
        case .equipment:
            return payload.equipment?.code ?? "?"
        case .workSite:
            return payload.workSite?.name ?? "?"
        case .session:
            if let s = payload.session {
                let eqCode = s.equipmentId.flatMap { id in db.equipment.first(where: { $0.id == id })?.code }
                let eqStr = eqCode.map { " · máy \($0)" } ?? ""
                return "\(s.workDate.displayDDMM): \(s.formattedRangeVietnamese)\(eqStr) (rev \(s.revision))"
            }
            return "?"
        case .equipmentAssignment:
            if let a = payload.equipmentAssignment {
                let eqCode = db.equipment.first(where: { $0.id == a.equipmentId })?.code ?? a.equipmentId.uuidString.prefix(6).description
                return "Máy \(eqCode) · \(a.returnedAt == nil ? "đang giữ" : "đã trả") (rev \(a.revision))"
            }
            return "?"
        case .payment:
            if let p = payload.payment {
                let workerLabel = db.workers.first(where: { $0.id == p.workerId })?.displayNameWithBirthYear ?? ""
                let prefix = workerLabel.isEmpty ? "" : "\(workerLabel) · "
                let range = "\(p.weekStart.displayDDMM)–\(p.effectiveCycleEnd.displayDDMM)"
                var desc = "\(prefix)Kỳ \(range): \(CurrencyFormatter.formatVND(p.amountVND))\(p.isVoided ? " (đã hủy)" : "")"
                if let expected = payload.paymentExpectedOutstandingVND {
                    desc += " · Số dư lúc xác nhận: \(CurrencyFormatter.formatVND(expected))"
                }
                if !p.note.isEmpty {
                    desc += " · \(p.note)"
                }
                return desc
            }
            return "?"
        case .payrollRule:
            if let r = payload.payrollRule {
                return "Từ \(r.effectiveFrom.displayDDMMYYYY): \(r.rateBelowThresholdVND)/\(r.rateAtOrAboveThresholdVND)"
            }
            return "?"
        case .shiftSchedule:
            if let sc = payload.shiftSchedule {
                return "Ngày \(sc.workDate.displayDDMMYYYY): \(sc.formattedRangeVietnamese) (rev \(sc.revision))"
            }
            return "?"
        }
    }
}
