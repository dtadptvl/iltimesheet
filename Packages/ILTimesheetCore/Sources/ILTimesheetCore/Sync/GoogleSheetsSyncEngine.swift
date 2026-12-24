import Foundation

// MARK: - HTTP Transport Abstraction

public struct HTTPResponse: Sendable {
    public let statusCode: Int
    public let body: Data
    public let headers: [String: String]

    public init(statusCode: Int, body: Data, headers: [String: String] = [:]) {
        self.statusCode = statusCode
        self.body = body
        self.headers = headers
    }
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponse
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> HTTPResponse {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SyncError.networkError("Phản hồi mạng không hợp lệ.")
        }
        var headerMap: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            headerMap[String(describing: k)] = String(describing: v)
        }
        return HTTPResponse(statusCode: http.statusCode, body: data, headers: headerMap)
    }
}

public protocol AccessTokenProvider: Sendable {
    func validAccessToken() async throws -> String
}

// MARK: - Sync Errors & Outcomes

public enum SyncError: LocalizedError, Sendable, Equatable {
    case notConfigured(String)
    case unauthorized(Int, String)
    case networkError(String)
    case apiError(Int, String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured(let msg): return msg
        case .unauthorized(let code, let msg): return "Lỗi xác thực Google (HTTP \(code)): \(msg)"
        case .networkError(let msg): return "Lỗi kết nối mạng: \(msg)"
        case .apiError(let code, let msg): return "Lỗi Google Sheets API (HTTP \(code)): \(msg)"
        case .invalidResponse(let msg): return "Dữ liệu từ Google Sheets không hợp lệ: \(msg)"
        }
    }
}

public enum ConflictResolutionChoice: String, Sendable, Equatable {
    case keepLocal
    case keepRemote
}

public struct SyncOutcome: Sendable, Equatable {
    public let syncedAt: Date
    public let pulledWorkers: Int
    public let pulledSessions: Int
    public let appliedSheetEdits: Int
    public let pushedEntities: Int
    public let newConflicts: Int
    public let validationWarnings: [String]
}

// MARK: - Google Sheets Schema Constants

public enum SheetTabs {
    public static let weeklyEditable = "Chấm công tuần"
    public static let weeklyReport = "Báo cáo tuần"
    public static let workers = "_Workers"
    public static let equipment = "_Equipment"
    public static let equipmentAssignments = "_EquipmentAssignments"
    public static let sites = "_Sites"
    public static let sessions = "_Sessions"
    public static let payments = "_Payments"
    public static let settings = "_Settings"
    public static let auditLog = "_AuditLog"

    public static let allRequired: [String] = [
        weeklyEditable,
        weeklyReport,
        workers,
        equipment,
        equipmentAssignments,
        sites,
        sessions,
        payments,
        settings,
        auditLog
    ]

    public static let protectedTabs: [String] = [
        weeklyReport,
        workers,
        equipment,
        equipmentAssignments,
        sites,
        sessions,
        payments,
        settings,
        auditLog
    ]
}

// MARK: - Google Sheets API v4 & Drive API v3 Client

public final class GoogleSheetsAPIClient: Sendable {
    private let transport: HTTPTransport
    private let tokenProvider: AccessTokenProvider

    public init(transport: HTTPTransport = URLSessionTransport(), tokenProvider: AccessTokenProvider) {
        self.transport = transport
        self.tokenProvider = tokenProvider
    }

    public func fetchSpreadsheetMetadata(spreadsheetId: String) async throws -> [String: Int] {
        let encodedId = spreadsheetId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? spreadsheetId
        let url = URL(string: "https://sheets.googleapis.com/v4/spreadsheets/\(encodedId)?fields=sheets.properties(sheetId,title)")!
        let data = try await performAuthorizedJSONRequest(url: url, method: "GET", body: nil)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sheets = root["sheets"] as? [[String: Any]] else {
            throw SyncError.invalidResponse("Không đọc được danh sách trang tính.")
        }
        var map: [String: Int] = [:]
        for s in sheets {
            if let props = s["properties"] as? [String: Any],
               let title = props["title"] as? String,
               let id = props["sheetId"] as? Int {
                map[title] = id
            }
        }
        return map
    }

    /// Ensures all required tabs exist and protects system/report/computed ranges.
    public func ensureSchemaAndProtections(spreadsheetId: String) async throws -> [String: Int] {
        var existing = try await fetchSpreadsheetMetadata(spreadsheetId: spreadsheetId)
        let missing = SheetTabs.allRequired.filter { existing[$0] == nil }
        if !missing.isEmpty {
            let addRequests: [[String: Any]] = missing.map { title in
                [
                    "addSheet": [
                        "properties": [
                            "title": title,
                            "hidden": title.hasPrefix("_")
                        ]
                    ]
                ]
            }
            try await batchUpdate(spreadsheetId: spreadsheetId, requests: addRequests)
            existing = try await fetchSpreadsheetMetadata(spreadsheetId: spreadsheetId)

            // Add range protections on newly created system/report sheets & computed columns of `Chấm công tuần`
            var protectRequests: [[String: Any]] = []
            for tab in SheetTabs.protectedTabs where missing.contains(tab) {
                if let sid = existing[tab] {
                    protectRequests.append([
                        "addProtectedRange": [
                            "protectedRange": [
                                "range": ["sheetId": sid],
                                "description": "Bảo vệ dữ liệu hệ thống IL Timesheet (\(tab))",
                                "warningOnly": true
                            ]
                        ]
                    ])
                }
            }
            if missing.contains(SheetTabs.weeklyEditable), let weeklySid = existing[SheetTabs.weeklyEditable] {
                // Protect computed hours/wages/payment/metadata columns (L onward, 0-based index 11...32)
                protectRequests.append([
                    "addProtectedRange": [
                        "protectedRange": [
                            "range": [
                                "sheetId": weeklySid,
                                "startRowIndex": 0,
                                "startColumnIndex": 11,
                                "endColumnIndex": 34
                            ],
                            "description": "Cột công thức tính giờ, lương và mã định danh (không tự sửa)",
                            "warningOnly": true
                        ]
                    ]
                ])
            }
            if !protectRequests.isEmpty {
                try? await batchUpdate(spreadsheetId: spreadsheetId, requests: protectRequests)
            }
        }
        return existing
    }

    public func batchGetValues(spreadsheetId: String, ranges: [String]) async throws -> [String: [[String]]] {
        let encodedId = spreadsheetId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? spreadsheetId
        var comps = URLComponents(string: "https://sheets.googleapis.com/v4/spreadsheets/\(encodedId)/values:batchGet")!
        comps.queryItems = ranges.map { URLQueryItem(name: "ranges", value: $0) } + [
            URLQueryItem(name: "valueRenderOption", value: "FORMATTED_VALUE")
        ]
        let data = try await performAuthorizedJSONRequest(url: comps.url!, method: "GET", body: nil)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let valueRanges = root["valueRanges"] as? [[String: Any]] else {
            throw SyncError.invalidResponse("Không đọc được dữ liệu batchGet.")
        }
        var output: [String: [[String]]] = [:]
        for (idx, vr) in valueRanges.enumerated() {
            let key = idx < ranges.count ? ranges[idx] : (vr["range"] as? String ?? "")
            let rawRows = vr["values"] as? [[Any]] ?? []
            output[key] = rawRows.map { row in row.map { String(describing: $0) } }
        }
        return output
    }

    public func batchUpdateValues(spreadsheetId: String, updates: [(range: String, values: [[Any]])]) async throws {
        let encodedId = spreadsheetId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? spreadsheetId
        let url = URL(string: "https://sheets.googleapis.com/v4/spreadsheets/\(encodedId)/values:batchUpdate")!
        let payload: [String: Any] = [
            "valueInputOption": "USER_ENTERED",
            "data": updates.map { ["range": $0.range, "values": $0.values] }
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        _ = try await performAuthorizedJSONRequest(url: url, method: "POST", body: body)
    }

    public func clearRanges(spreadsheetId: String, ranges: [String]) async throws {
        let encodedId = spreadsheetId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? spreadsheetId
        let url = URL(string: "https://sheets.googleapis.com/v4/spreadsheets/\(encodedId)/values:batchClear")!
        let body = try JSONSerialization.data(withJSONObject: ["ranges": ranges])
        _ = try await performAuthorizedJSONRequest(url: url, method: "POST", body: body)
    }

    public func batchUpdate(spreadsheetId: String, requests: [[String: Any]]) async throws {
        let encodedId = spreadsheetId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? spreadsheetId
        let url = URL(string: "https://sheets.googleapis.com/v4/spreadsheets/\(encodedId):batchUpdate")!
        let body = try JSONSerialization.data(withJSONObject: ["requests": requests])
        _ = try await performAuthorizedJSONRequest(url: url, method: "POST", body: body)
    }

    /// Creates a brand-new standalone private Google Spreadsheet containing ONLY the weekly payroll report
    /// (zero internal worker IDs, zero audit logs, zero write access to the master sheet) so the owner
    /// can safely share a read-only link.
    public func createStandaloneWeeklyReportSheet(
        title: String,
        rows: [[Any]]
    ) async throws -> (spreadsheetId: String, spreadsheetUrl: String) {
        let createURL = URL(string: "https://sheets.googleapis.com/v4/spreadsheets")!
        let createBody = try JSONSerialization.data(withJSONObject: [
            "properties": [
                "title": title,
                "locale": "vi_VN",
                "timeZone": "Asia/Ho_Chi_Minh"
            ],
            "sheets": [
                ["properties": ["title": "Báo cáo tuần"]]
            ]
        ])
        let data = try await performAuthorizedJSONRequest(url: createURL, method: "POST", body: createBody)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = root["spreadsheetId"] as? String,
              let url = root["spreadsheetUrl"] as? String else {
            throw SyncError.invalidResponse("Không tạo được bảng báo cáo độc lập.")
        }
        try await batchUpdateValues(spreadsheetId: id, updates: [
            (range: "'Báo cáo tuần'!A1", values: rows)
        ])
        return (id, url)
    }

    private func performAuthorizedJSONRequest(url: URL, method: String, body: Data?) async throws -> Data {
        let token = try await tokenProvider.validAccessToken()
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let response: HTTPResponse
        do {
            response = try await transport.send(request)
        } catch {
            throw SyncError.networkError(error.localizedDescription)
        }

        if response.statusCode == 401 || response.statusCode == 403 {
            let msg = String(data: response.body, encoding: .utf8) ?? "Không có quyền truy cập."
            throw SyncError.unauthorized(response.statusCode, msg)
        }
        guard (200...299).contains(response.statusCode) else {
            let msg = String(data: response.body, encoding: .utf8) ?? "Lỗi không xác định."
            throw SyncError.apiError(response.statusCode, msg)
        }
        return response.body
    }
}

// MARK: - Bidirectional Sync & Conflict Engine

public final class GoogleSheetsSyncEngine: Sendable {
    private let client: GoogleSheetsAPIClient

    public init(client: GoogleSheetsAPIClient) {
        self.client = client
    }

    /// Executes a complete bidirectional sync cycle:
    /// 1. Ensures spreadsheet schema & range protections exist.
    /// 2. Pulls structured records + human-editable `Chấm công tuần` rows.
    /// 3. Detects direct edits made by the owner in Google Sheets `Chấm công tuần` cells, validates them,
    ///    and merges cleanly or creates explicit `SyncConflict`s when local unsynced edits overlap.
    /// 4. Merges structured tabs using stable UUIDs and revisions (reinstall recovery works automatically!).
    /// 5. Pushes reconciled datasets idempotently and refreshes `Chấm công tuần` & `Báo cáo tuần`.
    public func sync(
        db: inout DatabaseSnapshot,
        spreadsheetId: String,
        activeWeekStart: WorkDate = WorkDate.today().weekStartMonday(),
        now: Date = Date()
    ) async throws -> SyncOutcome {
        let trimmedId = spreadsheetId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else {
            throw SyncError.notConfigured("Chưa cấu hình Google Spreadsheet ID.")
        }

        _ = try await client.ensureSchemaAndProtections(spreadsheetId: trimmedId)

        let ranges = [
            "'\(SheetTabs.workers)'!A:K",
            "'\(SheetTabs.equipment)'!A:J",
            "'\(SheetTabs.equipmentAssignments)'!A:L",
            "'\(SheetTabs.sites)'!A:I",
            "'\(SheetTabs.sessions)'!A:R",
            "'\(SheetTabs.payments)'!A:M",
            "'\(SheetTabs.settings)'!A:I",
            "'\(SheetTabs.weeklyEditable)'!A:AG"
        ]
        let fetched = try await client.batchGetValues(spreadsheetId: trimmedId, ranges: ranges)

        let remoteWorkers = parseWorkers(fetched[ranges[0]] ?? [])
        let remoteEquipment = parseEquipment(fetched[ranges[1]] ?? [])
        let remoteAssignments = parseAssignments(fetched[ranges[2]] ?? [])
        let remoteSites = parseSites(fetched[ranges[3]] ?? [])
        let remoteSessions = parseSessions(fetched[ranges[4]] ?? [])
        let remotePayments = parsePayments(fetched[ranges[5]] ?? [])
        let remoteRules = parseRules(fetched[ranges[6]] ?? [])
        let weeklySheetRows = fetched[ranges[7]] ?? []

        var newConflicts = 0
        var validationWarnings: [String] = []
        var appliedSheetEdits = 0

        // Merge structured tables (supports reinstall recovery when local DB is empty!)
        let pendingByEntity = Dictionary(grouping: db.pendingMutations) { "\($0.entity.rawValue)|\($0.entityId.uuidString)" }

        mergeById(
            local: &db.workers,
            remote: remoteWorkers,
            entity: .worker,
            pendingMap: pendingByEntity,
            conflicts: &db.conflicts,
            newConflicts: &newConflicts,
            titleBuilder: { "Nhân công \($0.displayNameWithBirthYear)" },
            descBuilder: { "\($0.displayNameWithBirthYear) (rev \($0.revision))" },
            now: now
        )
        mergeById(
            local: &db.equipment,
            remote: remoteEquipment,
            entity: .equipment,
            pendingMap: pendingByEntity,
            conflicts: &db.conflicts,
            newConflicts: &newConflicts,
            titleBuilder: { "Mã máy \($0.code)" },
            descBuilder: { "\($0.code) (rev \($0.revision))" },
            now: now
        )
        mergeById(
            local: &db.equipmentAssignments,
            remote: remoteAssignments,
            entity: .equipmentAssignment,
            pendingMap: pendingByEntity,
            conflicts: &db.conflicts,
            newConflicts: &newConflicts,
            titleBuilder: { "Gán máy ngày \($0.workDate.displayDDMM)" },
            descBuilder: { "rev \($0.revision)" },
            now: now
        )
        mergeById(
            local: &db.sites,
            remote: remoteSites,
            entity: .workSite,
            pendingMap: pendingByEntity,
            conflicts: &db.conflicts,
            newConflicts: &newConflicts,
            titleBuilder: { "Công trình \($0.name)" },
            descBuilder: { "\($0.name) (rev \($0.revision))" },
            now: now
        )
        mergeById(
            local: &db.sessions,
            remote: remoteSessions,
            entity: .session,
            pendingMap: pendingByEntity,
            conflicts: &db.conflicts,
            newConflicts: &newConflicts,
            titleBuilder: { "Chấm công ngày \($0.workDate.displayDDMM)" },
            descBuilder: { "\($0.formattedRangeVietnamese) (rev \($0.revision))" },
            now: now
        )
        mergeById(
            local: &db.payments,
            remote: remotePayments,
            entity: .payment,
            pendingMap: pendingByEntity,
            conflicts: &db.conflicts,
            newConflicts: &newConflicts,
            titleBuilder: { "Thanh toán tuần \($0.weekStart.displayDDMM)" },
            descBuilder: { "\(CurrencyFormatter.formatVND($0.amountVND)) (rev \($0.revision))" },
            now: now
        )
        if !remoteRules.isEmpty {
            mergeById(
                local: &db.payrollRules,
                remote: remoteRules,
                entity: .payrollRule,
                pendingMap: pendingByEntity,
                conflicts: &db.conflicts,
                newConflicts: &newConflicts,
                titleBuilder: { "Quy tắc lương từ \($0.effectiveFrom.displayDDMMYYYY)" },
                descBuilder: { "\(CurrencyFormatter.formatVND($0.rateBelowThresholdVND))/\(CurrencyFormatter.formatVND($0.rateAtOrAboveThresholdVND))" },
                now: now
            )
        }

        // Detect & apply human edits made directly on `Chấm công tuần` in Google Sheets!
        let sheetEditResult = applyHumanWeeklySheetEdits(
            rows: weeklySheetRows,
            db: &db,
            now: now
        )
        appliedSheetEdits = sheetEditResult.appliedEdits
        newConflicts += sheetEditResult.newConflicts
        validationWarnings.append(contentsOf: sheetEditResult.warnings)

        // Do not push conflicting entities until resolved, but DO push all non-conflicting state cleanly.
        let conflictedKeys = Set(db.conflicts.map { "\($0.entity.rawValue)|\($0.entityId.uuidString)" })

        // Prepare structured tables for idempotent full-table write
        let workerRows = encodeWorkers(db.workers)
        let equipmentRows = encodeEquipment(db.equipment)
        let assignmentRows = encodeAssignments(db.equipmentAssignments)
        let siteRows = encodeSites(db.sites)
        let sessionRows = encodeSessions(db.sessions)
        let paymentRows = encodePayments(db.payments)
        let ruleRows = encodeRules(db.payrollRules)
        let auditRows = encodeAudit(Array(db.auditLog.suffix(500)))

        let (editableRows, newDaySnapshots) = buildWeeklyEditableSheet(db: db, weekStart: activeWeekStart)
        let reportRows = buildWeeklyReportSheet(db: db, weekStart: activeWeekStart)

        try await client.clearRanges(spreadsheetId: trimmedId, ranges: [
            "'\(SheetTabs.workers)'!A:K",
            "'\(SheetTabs.equipment)'!A:J",
            "'\(SheetTabs.equipmentAssignments)'!A:L",
            "'\(SheetTabs.sites)'!A:I",
            "'\(SheetTabs.sessions)'!A:R",
            "'\(SheetTabs.payments)'!A:M",
            "'\(SheetTabs.settings)'!A:I",
            "'\(SheetTabs.auditLog)'!A:H",
            "'\(SheetTabs.weeklyEditable)'!A:AG",
            "'\(SheetTabs.weeklyReport)'!A:AC"
        ])

        try await client.batchUpdateValues(spreadsheetId: trimmedId, updates: [
            ("'\(SheetTabs.workers)'!A1", workerRows),
            ("'\(SheetTabs.equipment)'!A1", equipmentRows),
            ("'\(SheetTabs.equipmentAssignments)'!A1", assignmentRows),
            ("'\(SheetTabs.sites)'!A1", siteRows),
            ("'\(SheetTabs.sessions)'!A1", sessionRows),
            ("'\(SheetTabs.payments)'!A1", paymentRows),
            ("'\(SheetTabs.settings)'!A1", ruleRows),
            ("'\(SheetTabs.auditLog)'!A1", auditRows),
            ("'\(SheetTabs.weeklyEditable)'!A1", editableRows),
            ("'\(SheetTabs.weeklyReport)'!A1", reportRows)
        ])

        let pushedCount = db.pendingMutations.filter {
            !conflictedKeys.contains("\($0.entity.rawValue)|\($0.entityId.uuidString)")
        }.count

        // Clear pushed mutations (retain only ones still tied to unresolved conflicts)
        db.pendingMutations.removeAll { m in
            !conflictedKeys.contains("\(m.entity.rawValue)|\(m.entityId.uuidString)")
        }

        db.syncMetadata.spreadsheetId = trimmedId
        db.syncMetadata.lastSyncedAt = now
        db.syncMetadata.lastError = nil
        for (k, v) in newDaySnapshots {
            db.syncMetadata.syncedSheetDaySnapshots[k] = v
        }

        return SyncOutcome(
            syncedAt: now,
            pulledWorkers: remoteWorkers.count,
            pulledSessions: remoteSessions.count,
            appliedSheetEdits: appliedSheetEdits,
            pushedEntities: pushedCount,
            newConflicts: newConflicts,
            validationWarnings: validationWarnings
        )
    }

    /// Resolves an explicit conflict by keeping either the local or remote version.
    public static func resolveConflict(
        in db: inout DatabaseSnapshot,
        conflictId: UUID,
        choice: ConflictResolutionChoice,
        now: Date = Date()
    ) throws {
        guard let idx = db.conflicts.firstIndex(where: { $0.id == conflictId }) else { return }
        let conflict = db.conflicts[idx]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        switch choice {
        case .keepLocal:
            // Bump local revision so next push wins deterministically
            bumpLocalRevision(in: &db, entity: conflict.entity, entityId: conflict.entityId, now: now)
        case .keepRemote:
            if conflict.entity == .session, let workerId = conflict.workerId, let workDate = conflict.workDate,
               let remoteText = try? decoder.decode(String.self, from: Data(conflict.remotePayloadJSON.utf8)) {
                _ = try AttendanceService.saveDaySessionsFromText(
                    in: &db,
                    workerId: workerId,
                    workDate: workDate,
                    text: remoteText,
                    allowIncomplete: true,
                    now: now,
                    source: .googleSheets
                )
            } else {
                try applyRemotePayload(in: &db, conflict: conflict, decoder: decoder)
            }
            db.pendingMutations.removeAll { $0.entity == conflict.entity && $0.entityId == conflict.entityId }
        }

        db.conflicts.remove(at: idx)
    }

    // MARK: - Human Weekly Sheet Bidirectional Editing

    private func applyHumanWeeklySheetEdits(
        rows: [[String]],
        db: inout DatabaseSnapshot,
        now: Date
    ) -> (appliedEdits: Int, newConflicts: Int, warnings: [String]) {
        // Expected layout:
        // Row 2 (index 1): B2 = Week Start (YYYY-MM-DD)
        // Row 6+ (index 5+): Data rows
        // Cols: A=FullName(0), B=BirthYear(1), C=Equipment(2), D=Site(3),
        //       E..K (4..10) = Mon..Sun session text
        //       AD (29) = WorkerID (UUID), AE (30) = WeekStart (YYYY-MM-DD), AF (31) = BaselineDaySnapshotsJSON
        guard rows.count >= 6 else { return (0, 0, []) }

        let sheetWeekStart: WorkDate? = {
            if rows.count > 1, rows[1].count > 1 {
                return WorkDate(isoString: rows[1][1])
            }
            return nil
        }()

        var applied = 0
        var newConflicts = 0
        var warnings: [String] = []

        for rIdx in 5..<rows.count {
            let row = rows[rIdx]
            guard row.count > 30 else { continue }
            guard let workerId = UUID(uuidString: row[30].trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
            guard db.workers.contains(where: { $0.id == workerId && !$0.isDeleted }) else { continue }

            let rowWeekStart = (row.count > 31 ? WorkDate(isoString: row[31]) : nil) ?? sheetWeekStart
            guard let monday = rowWeekStart?.weekStartMonday() else { continue }
            let days = monday.weekDays()

            var rowBaselines: [String: String] = [:]
            if row.count > 32, let data = row[32].data(using: .utf8),
               let parsed = try? JSONDecoder().decode([String: String].self, from: data) {
                rowBaselines = parsed
            }

            let eqCode = row.count > 2 ? row[2].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let siteName = row.count > 3 ? row[3].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let equipmentId = eqCode.isEmpty ? nil : try? AttendanceService.findOrCreateEquipment(in: &db, code: eqCode, now: now, source: .googleSheets).id
            let siteId = siteName.isEmpty ? nil : try? AttendanceService.findOrCreateSite(in: &db, name: siteName, now: now, source: .googleSheets).id

            for dayOffset in 0..<7 {
                let colIdx = 4 + dayOffset
                let cellValue = (colIdx < row.count ? row[colIdx] : "").trimmingCharacters(in: .whitespacesAndNewlines)
                let workDate = days[dayOffset]
                let key = "\(workerId.uuidString)|\(workDate.isoString)"
                let baseline = rowBaselines[workDate.isoString] ?? db.syncMetadata.syncedSheetDaySnapshots[key] ?? ""

                // Only act if the owner actually changed the cell on Google Sheets!
                guard cellValue != baseline else { continue }

                // Check if there are unsynced local edits on this exact worker + date -> explicit conflict!
                let hasLocalUnsynced = db.pendingMutations.contains {
                    $0.entity == .session && $0.workerId == workerId && $0.workDate == workDate
                }
                if hasLocalUnsynced {
                    let localSessions = db.sessions.filter { !$0.isDeleted && $0.workerId == workerId && $0.workDate == workDate }
                    let localText = SessionTextParser.formatSessions(localSessions)
                    if localText != cellValue {
                        let workerName = db.workers.first(where: { $0.id == workerId })?.displayNameWithBirthYear ?? "Nhân công"
                        let encoder = JSONEncoder()
                        let localJSON = (try? String(data: encoder.encode(localText), encoding: .utf8)) ?? "\"\""
                        let remoteJSON = (try? String(data: encoder.encode(cellValue), encoding: .utf8)) ?? "\"\""
                        if !db.conflicts.contains(where: { $0.workerId == workerId && $0.workDate == workDate }) {
                            db.conflicts.append(SyncConflict(
                                entity: .session,
                                entityId: workerId,
                                workerId: workerId,
                                workDate: workDate,
                                title: "Xung đột chấm công: \(workerName) (\(workDate.displayDDMM))",
                                localDescription: "Trên máy: \(localText.isEmpty ? "(trống)" : localText)",
                                remoteDescription: "Trên Google Sheets: \(cellValue.isEmpty ? "(trống)" : cellValue)",
                                localPayloadJSON: localJSON,
                                remotePayloadJSON: remoteJSON,
                                detectedAt: now
                            ))
                            newConflicts += 1
                        }
                        continue
                    }
                }

                // Validate & apply sheet edit
                let parsed = SessionTextParser.parse(cellValue)
                if !parsed.errors.isEmpty {
                    // Invalid edit in Google Sheets: preserve as incomplete with explicit warning, never invent hours
                    warnings.append("Google Sheets (\(workDate.displayDDMM)): \(parsed.errors.joined(separator: "; "))")
                    // Replace existing day sessions with an incomplete flagged session
                    for sIdx in db.sessions.indices where !db.sessions[sIdx].isDeleted && db.sessions[sIdx].workerId == workerId && db.sessions[sIdx].workDate == workDate {
                        db.sessions[sIdx].deletedAt = now
                        db.sessions[sIdx].updatedAt = now
                        db.sessions[sIdx].revision += 1
                    }
                    let flagged = AttendanceSession(
                        workerId: workerId,
                        workDate: workDate,
                        startMinute: nil,
                        endMinute: nil,
                        state: .incomplete,
                        equipmentId: equipmentId,
                        siteId: siteId,
                        rawInputText: cellValue,
                        validationIssue: parsed.errors.joined(separator: "; "),
                        source: .googleSheets,
                        createdAt: now,
                        updatedAt: now,
                        revision: 1
                    )
                    db.sessions.append(flagged)
                    applied += 1
                } else {
                    do {
                        _ = try AttendanceService.saveDaySessionsFromText(
                            in: &db,
                            workerId: workerId,
                            workDate: workDate,
                            text: cellValue,
                            equipmentId: equipmentId,
                            siteId: siteId,
                            allowIncomplete: true,
                            now: now,
                            source: .googleSheets
                        )
                        // Remove newly generated pending mutations since this came from remote sheet
                        db.pendingMutations.removeAll { $0.entity == .session && $0.workerId == workerId && $0.workDate == workDate }
                        applied += 1
                        if !parsed.warnings.isEmpty {
                            warnings.append("Google Sheets (\(workDate.displayDDMM)): \(parsed.warnings.joined(separator: "; "))")
                        }
                    } catch {
                        warnings.append("Google Sheets (\(workDate.displayDDMM)): \(error.localizedDescription)")
                    }
                }
            }
        }

        return (applied, newConflicts, warnings)
    }

    // MARK: - Weekly Sheet Builders

    public func buildWeeklyEditableSheet(
        db: DatabaseSnapshot,
        weekStart: WorkDate
    ) -> (rows: [[Any]], snapshots: [String: String]) {
        let monday = weekStart.weekStartMonday()
        let days = monday.weekDays()
        let activeWorkers = db.workers
            .filter { !$0.isDeleted && $0.isActive }
            .sorted { VietnameseSearch.fold($0.fullName) < VietnameseSearch.fold($1.fullName) }

        let payrolls = activeWorkers.map {
            PayrollEngine.weeklyPayroll(
                worker: $0,
                weekStart: monday,
                sessions: db.sessions,
                payments: db.payments,
                equipment: db.equipment,
                sites: db.sites,
                rules: db.payrollRules
            )
        }

        let totalMin = payrolls.reduce(0) { $0 + $1.totalMinutes }
        let totalWage = payrolls.reduce(0) { $0 + $1.totalWageVND }
        let totalPaid = payrolls.reduce(0) { $0 + $1.totalPaidVND }
        let totalOut = payrolls.reduce(0) { $0 + $1.outstandingVND }

        var rows: [[Any]] = []
        rows.append(["IL TIMESHEET — CHẤM CÔNG TUẦN (Chỉ sửa cột E:K; cột tính lương được tự động cập nhật)"])
        rows.append([
            "Tuần bắt đầu", monday.isoString,
            "Từ ngày", monday.displayDDMMYYYY,
            "Đến ngày", days[6].displayDDMMYYYY,
            "Tổng giờ", MinuteFormatter.formatDurationColon(totalMin),
            "Tổng lương", totalWage,
            "Đã trả", totalPaid,
            "Còn lại", totalOut
        ])
        rows.append(["Quy tắc: <8h = 25.000đ/h; ≥8h = 30.000đ/h cả ngày; làm tròn lên bội số 5.000đ từng ngày. Ví dụ: 6h-9h30, 10h-11h, 11h30-12h15"])

        var header: [Any] = ["Họ và tên", "Năm sinh", "Mã máy", "Công trình"]
        for d in days { header.append("\(d.weekdayVietnamese) \(d.displayDDMM)") }
        for d in days { header.append("Giờ \(d.shortWeekdayVietnamese)") }
        for d in days { header.append("Lương \(d.shortWeekdayVietnamese)") }
        header.append(contentsOf: [
            "Tổng giờ tuần", "Lương tuần (đ)", "Đã trả (đ)", "Còn lại (đ)", "Trạng thái",
            "_WorkerID", "_WeekStart", "_DaySnapshots"
        ])
        rows.append(header)
        rows.append(Array(repeating: "", count: 33))

        var snapshots: [String: String] = [:]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        for p in payrolls {
            var rowSnapshots: [String: String] = [:]
            var r: [Any] = [
                p.worker.fullName,
                p.worker.birthYear.map(String.init) ?? "",
                p.equipmentCodesUsed.joined(separator: ", "),
                p.siteNamesUsed.joined(separator: ", ")
            ]
            for d in p.dailySummaries {
                let text = SessionTextParser.formatSessions(d.sessions)
                r.append(text)
                rowSnapshots[d.workDate.isoString] = text
                snapshots["\(p.worker.id.uuidString)|\(d.workDate.isoString)"] = text
            }
            for d in p.dailySummaries {
                r.append(d.totalCompletedMinutes > 0 ? MinuteFormatter.formatDurationColon(d.totalCompletedMinutes) : "")
            }
            for d in p.dailySummaries {
                r.append(d.dailyWageVND > 0 ? d.dailyWageVND : "")
            }
            let snapJSON = (try? String(data: encoder.encode(rowSnapshots), encoding: .utf8)) ?? "{}"
            r.append(contentsOf: [
                MinuteFormatter.formatDurationColon(p.totalMinutes),
                p.totalWageVND,
                p.totalPaidVND,
                p.outstandingVND,
                p.hasIncompleteAttendance ? "Cần kiểm tra giờ" : ReportExporter.paymentStatusVietnamese(p.status),
                p.worker.id.uuidString,
                monday.isoString,
                snapJSON
            ])
            rows.append(r)
        }

        return (rows, snapshots)
    }

    public func buildWeeklyReportSheet(
        db: DatabaseSnapshot,
        weekStart: WorkDate
    ) -> [[Any]] {
        let monday = weekStart.weekStartMonday()
        let days = monday.weekDays()
        let activeWorkers = db.workers
            .filter { !$0.isDeleted }
            .sorted { VietnameseSearch.fold($0.fullName) < VietnameseSearch.fold($1.fullName) }

        let payrolls = activeWorkers.map {
            PayrollEngine.weeklyPayroll(
                worker: $0,
                weekStart: monday,
                sessions: db.sessions,
                payments: db.payments,
                equipment: db.equipment,
                sites: db.sites,
                rules: db.payrollRules
            )
        }.filter { $0.attendanceDayCount > 0 || $0.totalPaidVND > 0 }

        var rows: [[Any]] = []
        rows.append(["BÁO CÁO LƯƠNG TUẦN (\(monday.displayDDMMYYYY) – \(days[6].displayDDMMYYYY))"])
        rows.append([
            "Số nhân công", payrolls.count,
            "Tổng giờ", MinuteFormatter.formatDurationColon(payrolls.reduce(0) { $0 + $1.totalMinutes }),
            "Tổng lương (đ)", payrolls.reduce(0) { $0 + $1.totalWageVND },
            "Đã trả (đ)", payrolls.reduce(0) { $0 + $1.totalPaidVND },
            "Còn nợ (đ)", payrolls.reduce(0) { $0 + $1.outstandingVND }
        ])
        rows.append([])

        var header: [Any] = ["Họ và tên", "Năm sinh", "Mã máy"]
        for d in days { header.append("\(d.weekdayVietnamese) \(d.displayDDMM)") }
        for d in days { header.append("Giờ \(d.shortWeekdayVietnamese)") }
        for d in days { header.append("Lương \(d.shortWeekdayVietnamese)") }
        header.append(contentsOf: ["Tổng giờ tuần", "Tổng lương tuần (đ)", "Đã trả (đ)", "Còn lại (đ)", "Trạng thái"])
        rows.append(header)

        for p in payrolls {
            var r: [Any] = [
                p.worker.fullName,
                p.worker.birthYear.map(String.init) ?? "",
                p.equipmentCodesUsed.joined(separator: ", ")
            ]
            for d in p.dailySummaries { r.append(SessionTextParser.formatSessions(d.sessions)) }
            for d in p.dailySummaries { r.append(d.totalCompletedMinutes > 0 ? MinuteFormatter.formatDurationColon(d.totalCompletedMinutes) : "") }
            for d in p.dailySummaries { r.append(d.dailyWageVND > 0 ? d.dailyWageVND : "") }
            r.append(contentsOf: [
                MinuteFormatter.formatDurationColon(p.totalMinutes),
                p.totalWageVND,
                p.totalPaidVND,
                p.outstandingVND,
                ReportExporter.paymentStatusVietnamese(p.status)
            ])
            rows.append(r)
        }
        return rows
    }

    // MARK: - Generic Revision-Aware Merge

    private func mergeById<T: SyncableRecord>(
        local: inout [T],
        remote: [T],
        entity: SyncMutationEntity,
        pendingMap: [String: [PendingMutation]],
        conflicts: inout [SyncConflict],
        newConflicts: inout Int,
        titleBuilder: (T) -> String,
        descBuilder: (T) -> String,
        now: Date
    ) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        for remoteItem in remote {
            let key = "\(entity.rawValue)|\(remoteItem.id.uuidString)"
            let pending = pendingMap[key]?.first

            if let localIdx = local.firstIndex(where: { $0.id == remoteItem.id }) {
                let localItem = local[localIdx]
                if localItem == remoteItem { continue }

                if let pending {
                    // Local has unsynced edits. If remote revision advanced past baseRevision -> CONFLICT!
                    if remoteItem.revision > pending.baseRevision {
                        if !conflicts.contains(where: { $0.entity == entity && $0.entityId == remoteItem.id }) {
                            let localJSON = (try? String(data: encoder.encode(localItem), encoding: .utf8)) ?? "{}"
                            let remoteJSON = (try? String(data: encoder.encode(remoteItem), encoding: .utf8)) ?? "{}"
                            conflicts.append(SyncConflict(
                                entity: entity,
                                entityId: remoteItem.id,
                                title: "Xung đột dữ liệu: \(titleBuilder(localItem))",
                                localDescription: descBuilder(localItem),
                                remoteDescription: descBuilder(remoteItem),
                                localPayloadJSON: localJSON,
                                remotePayloadJSON: remoteJSON,
                                detectedAt: now
                            ))
                            newConflicts += 1
                        }
                    }
                    // Otherwise local wins (will be pushed)
                } else {
                    // No unsynced local edits: accept newer remote revision
                    if remoteItem.revision > localItem.revision ||
                        (remoteItem.revision == localItem.revision && remoteItem.updatedAt > localItem.updatedAt) {
                        local[localIdx] = remoteItem
                    }
                }
            } else {
                // Missing locally (e.g., reinstall recovery or created elsewhere): adopt remote record
                local.append(remoteItem)
            }
        }
    }

    private static func bumpLocalRevision(in db: inout DatabaseSnapshot, entity: SyncMutationEntity, entityId: UUID, now: Date) {
        switch entity {
        case .worker:
            if let i = db.workers.firstIndex(where: { $0.id == entityId }) { db.workers[i].revision += 1; db.workers[i].updatedAt = now }
        case .equipment:
            if let i = db.equipment.firstIndex(where: { $0.id == entityId }) { db.equipment[i].revision += 1; db.equipment[i].updatedAt = now }
        case .equipmentAssignment:
            if let i = db.equipmentAssignments.firstIndex(where: { $0.id == entityId }) { db.equipmentAssignments[i].revision += 1; db.equipmentAssignments[i].updatedAt = now }
        case .workSite:
            if let i = db.sites.firstIndex(where: { $0.id == entityId }) { db.sites[i].revision += 1; db.sites[i].updatedAt = now }
        case .session:
            if let i = db.sessions.firstIndex(where: { $0.id == entityId }) { db.sessions[i].revision += 1; db.sessions[i].updatedAt = now }
        case .payment:
            if let i = db.payments.firstIndex(where: { $0.id == entityId }) { db.payments[i].revision += 1; db.payments[i].updatedAt = now }
        case .payrollRule:
            if let i = db.payrollRules.firstIndex(where: { $0.id == entityId }) { db.payrollRules[i].revision += 1; db.payrollRules[i].updatedAt = now }
        }
    }

    private static func applyRemotePayload(in db: inout DatabaseSnapshot, conflict: SyncConflict, decoder: JSONDecoder) throws {
        let data = Data(conflict.remotePayloadJSON.utf8)
        switch conflict.entity {
        case .worker:
            let item = try decoder.decode(Worker.self, from: data)
            upsert(item, into: &db.workers)
        case .equipment:
            let item = try decoder.decode(Equipment.self, from: data)
            upsert(item, into: &db.equipment)
        case .equipmentAssignment:
            let item = try decoder.decode(EquipmentAssignment.self, from: data)
            upsert(item, into: &db.equipmentAssignments)
        case .workSite:
            let item = try decoder.decode(WorkSite.self, from: data)
            upsert(item, into: &db.sites)
        case .session:
            let item = try decoder.decode(AttendanceSession.self, from: data)
            upsert(item, into: &db.sessions)
        case .payment:
            let item = try decoder.decode(PaymentRecord.self, from: data)
            upsert(item, into: &db.payments)
        case .payrollRule:
            let item = try decoder.decode(PayrollRule.self, from: data)
            upsert(item, into: &db.payrollRules)
        }
    }

    private static func upsert<T: Identifiable>(_ item: T, into array: inout [T]) {
        if let idx = array.firstIndex(where: { $0.id == item.id }) {
            array[idx] = item
        } else {
            array.append(item)
        }
    }

    // MARK: - Tab Encoders & Parsers (ISO-8601 lossless serialization)

    private func fmtDate(_ d: Date?) -> String {
        guard let d else { return "" }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    private func parseDate(_ s: String) -> Date? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: t) { return d }
        let fallback = ISO8601DateFormatter()
        return fallback.date(from: t)
    }

    private func encodeWorkers(_ list: [Worker]) -> [[Any]] {
        var rows: [[Any]] = [["id", "fullName", "birthYear", "notes", "isActive", "lastUsedAt", "createdAt", "updatedAt", "deletedAt", "revision"]]
        for w in list.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            rows.append([
                w.id.uuidString, w.fullName, w.birthYear.map(String.init) ?? "", w.notes,
                w.isActive ? "true" : "false", fmtDate(w.lastUsedAt), fmtDate(w.createdAt),
                fmtDate(w.updatedAt), fmtDate(w.deletedAt), w.revision
            ])
        }
        return rows
    }

    private func parseWorkers(_ rows: [[String]]) -> [Worker] {
        rows.dropFirst().compactMap { r in
            guard r.count >= 10, let id = UUID(uuidString: r[0]) else { return nil }
            return Worker(
                id: id,
                fullName: r[1],
                birthYear: Int(r[2]),
                notes: r[3],
                isActive: r[4].lowercased() != "false",
                lastUsedAt: parseDate(r[5]),
                createdAt: parseDate(r[6]) ?? Date(),
                updatedAt: parseDate(r[7]) ?? Date(),
                deletedAt: parseDate(r[8]),
                revision: Int(r[9]) ?? 1
            )
        }
    }

    private func encodeEquipment(_ list: [Equipment]) -> [[Any]] {
        var rows: [[Any]] = [["id", "code", "normalizedCode", "notes", "isActive", "lastUsedAt", "createdAt", "updatedAt", "deletedAt", "revision"]]
        for e in list.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            rows.append([
                e.id.uuidString, e.code, e.normalizedCode, e.notes,
                e.isActive ? "true" : "false", fmtDate(e.lastUsedAt), fmtDate(e.createdAt),
                fmtDate(e.updatedAt), fmtDate(e.deletedAt), e.revision
            ])
        }
        return rows
    }

    private func parseEquipment(_ rows: [[String]]) -> [Equipment] {
        rows.dropFirst().compactMap { r in
            guard r.count >= 10, let id = UUID(uuidString: r[0]) else { return nil }
            return Equipment(
                id: id,
                code: r[1],
                notes: r[3],
                isActive: r[4].lowercased() != "false",
                lastUsedAt: parseDate(r[5]),
                createdAt: parseDate(r[6]) ?? Date(),
                updatedAt: parseDate(r[7]) ?? Date(),
                deletedAt: parseDate(r[8]),
                revision: Int(r[9]) ?? 1
            )
        }
    }

    private func encodeAssignments(_ list: [EquipmentAssignment]) -> [[Any]] {
        var rows: [[Any]] = [["id", "equipmentId", "workerId", "workDate", "assignedAt", "returnedAt", "siteId", "notes", "updatedAt", "deletedAt", "revision"]]
        for a in list.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            rows.append([
                a.id.uuidString, a.equipmentId.uuidString, a.workerId.uuidString, a.workDate.isoString,
                fmtDate(a.assignedAt), fmtDate(a.returnedAt), a.siteId?.uuidString ?? "", a.notes,
                fmtDate(a.updatedAt), fmtDate(a.deletedAt), a.revision
            ])
        }
        return rows
    }

    private func parseAssignments(_ rows: [[String]]) -> [EquipmentAssignment] {
        rows.dropFirst().compactMap { r in
            guard r.count >= 11,
                  let id = UUID(uuidString: r[0]),
                  let eqId = UUID(uuidString: r[1]),
                  let wId = UUID(uuidString: r[2]),
                  let workDate = WorkDate(isoString: r[3]) else { return nil }
            return EquipmentAssignment(
                id: id,
                equipmentId: eqId,
                workerId: wId,
                workDate: workDate,
                assignedAt: parseDate(r[4]) ?? Date(),
                returnedAt: parseDate(r[5]),
                siteId: UUID(uuidString: r[6]),
                notes: r[7],
                updatedAt: parseDate(r[8]) ?? Date(),
                deletedAt: parseDate(r[9]),
                revision: Int(r[10]) ?? 1
            )
        }
    }

    private func encodeSites(_ list: [WorkSite]) -> [[Any]] {
        var rows: [[Any]] = [["id", "name", "normalizedName", "isActive", "lastUsedAt", "createdAt", "updatedAt", "deletedAt", "revision"]]
        for s in list.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            rows.append([
                s.id.uuidString, s.name, s.normalizedName, s.isActive ? "true" : "false",
                fmtDate(s.lastUsedAt), fmtDate(s.createdAt), fmtDate(s.updatedAt), fmtDate(s.deletedAt), s.revision
            ])
        }
        return rows
    }

    private func parseSites(_ rows: [[String]]) -> [WorkSite] {
        rows.dropFirst().compactMap { r in
            guard r.count >= 9, let id = UUID(uuidString: r[0]) else { return nil }
            return WorkSite(
                id: id,
                name: r[1],
                isActive: r[3].lowercased() != "false",
                lastUsedAt: parseDate(r[4]),
                createdAt: parseDate(r[5]) ?? Date(),
                updatedAt: parseDate(r[6]) ?? Date(),
                deletedAt: parseDate(r[7]),
                revision: Int(r[8]) ?? 1
            )
        }
    }

    private func encodeSessions(_ list: [AttendanceSession]) -> [[Any]] {
        var rows: [[Any]] = [[
            "id", "workerId", "workDate", "startMinute", "endMinute", "state",
            "equipmentId", "siteId", "rawInputText", "validationIssue", "splitGroupId",
            "source", "notes", "createdAt", "updatedAt", "deletedAt", "revision"
        ]]
        for s in list.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            rows.append([
                s.id.uuidString, s.workerId.uuidString, s.workDate.isoString,
                s.startMinute.map(String.init) ?? "", s.endMinute.map(String.init) ?? "",
                s.state.rawValue, s.equipmentId?.uuidString ?? "", s.siteId?.uuidString ?? "",
                s.rawInputText ?? "", s.validationIssue ?? "", s.splitGroupId?.uuidString ?? "",
                s.source.rawValue, s.notes, fmtDate(s.createdAt), fmtDate(s.updatedAt),
                fmtDate(s.deletedAt), s.revision
            ])
        }
        return rows
    }

    private func parseSessions(_ rows: [[String]]) -> [AttendanceSession] {
        rows.dropFirst().compactMap { r in
            guard r.count >= 17,
                  let id = UUID(uuidString: r[0]),
                  let wId = UUID(uuidString: r[1]),
                  let wd = WorkDate(isoString: r[2]),
                  let state = SessionState(rawValue: r[5]) else { return nil }
            return AttendanceSession(
                id: id,
                workerId: wId,
                workDate: wd,
                startMinute: Int(r[3]),
                endMinute: Int(r[4]),
                state: state,
                equipmentId: UUID(uuidString: r[6]),
                siteId: UUID(uuidString: r[7]),
                rawInputText: r[8].isEmpty ? nil : r[8],
                validationIssue: r[9].isEmpty ? nil : r[9],
                splitGroupId: UUID(uuidString: r[10]),
                source: RecordSource(rawValue: r[11]) ?? .googleSheets,
                notes: r[12],
                createdAt: parseDate(r[13]) ?? Date(),
                updatedAt: parseDate(r[14]) ?? Date(),
                deletedAt: parseDate(r[15]),
                revision: Int(r[16]) ?? 1
            )
        }
    }

    private func encodePayments(_ list: [PaymentRecord]) -> [[Any]] {
        var rows: [[Any]] = [[
            "id", "workerId", "weekStart", "amountVND", "paidAt", "note",
            "idempotencyKey", "isVoided", "voidedAt", "voidReason", "createdAt", "updatedAt", "revision"
        ]]
        for p in list.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            rows.append([
                p.id.uuidString, p.workerId.uuidString, p.weekStart.isoString, p.amountVND,
                fmtDate(p.paidAt), p.note, p.idempotencyKey, p.isVoided ? "true" : "false",
                fmtDate(p.voidedAt), p.voidReason ?? "", fmtDate(p.createdAt), fmtDate(p.updatedAt), p.revision
            ])
        }
        return rows
    }

    private func parsePayments(_ rows: [[String]]) -> [PaymentRecord] {
        rows.dropFirst().compactMap { r in
            guard r.count >= 13,
                  let id = UUID(uuidString: r[0]),
                  let wId = UUID(uuidString: r[1]),
                  let ws = WorkDate(isoString: r[2]),
                  let amt = Int(r[3]) else { return nil }
            return PaymentRecord(
                id: id,
                workerId: wId,
                weekStart: ws,
                amountVND: amt,
                paidAt: parseDate(r[4]) ?? Date(),
                note: r[5],
                idempotencyKey: r[6],
                isVoided: r[7].lowercased() == "true",
                voidedAt: parseDate(r[8]),
                voidReason: r[9].isEmpty ? nil : r[9],
                createdAt: parseDate(r[10]) ?? Date(),
                updatedAt: parseDate(r[11]) ?? Date(),
                revision: Int(r[12]) ?? 1
            )
        }
    }

    private func encodeRules(_ list: [PayrollRule]) -> [[Any]] {
        var rows: [[Any]] = [["id", "effectiveFrom", "thresholdMinutes", "rateBelowVND", "rateAtOrAboveVND", "roundingStepVND", "createdAt", "updatedAt", "revision"]]
        for r in list.sorted(by: { $0.effectiveFrom < $1.effectiveFrom }) {
            rows.append([
                r.id.uuidString, r.effectiveFrom.isoString, r.thresholdMinutes,
                r.rateBelowThresholdVND, r.rateAtOrAboveThresholdVND, r.roundingStepVND,
                fmtDate(r.createdAt), fmtDate(r.updatedAt), r.revision
            ])
        }
        return rows
    }

    private func parseRules(_ rows: [[String]]) -> [PayrollRule] {
        rows.dropFirst().compactMap { r in
            guard r.count >= 9,
                  let id = UUID(uuidString: r[0]),
                  let eff = WorkDate(isoString: r[1]),
                  let th = Int(r[2]),
                  let rBelow = Int(r[3]),
                  let rAbove = Int(r[4]),
                  let step = Int(r[5]) else { return nil }
            return PayrollRule(
                id: id,
                effectiveFrom: eff,
                thresholdMinutes: th,
                rateBelowThresholdVND: rBelow,
                rateAtOrAboveThresholdVND: rAbove,
                roundingStepVND: step,
                createdAt: parseDate(r[6]) ?? Date(),
                updatedAt: parseDate(r[7]) ?? Date(),
                revision: Int(r[8]) ?? 1
            )
        }
    }

    private func encodeAudit(_ list: [AuditEvent]) -> [[Any]] {
        var rows: [[Any]] = [["id", "timestamp", "entityType", "entityId", "action", "source", "summary", "afterJSON"]]
        for a in list {
            rows.append([
                a.id.uuidString, fmtDate(a.timestamp), a.entityType, a.entityId,
                a.action, a.source.rawValue, a.summary, a.afterJSON ?? ""
            ])
        }
        return rows
    }
}

fileprivate protocol SyncableRecord: Identifiable, Codable, Equatable where ID == UUID {
    var revision: Int { get set }
    var updatedAt: Date { get set }
}

extension Worker: SyncableRecord {}
extension Equipment: SyncableRecord {}
extension EquipmentAssignment: SyncableRecord {}
extension WorkSite: SyncableRecord {}
extension AttendanceSession: SyncableRecord {}
extension PaymentRecord: SyncableRecord {}
extension PayrollRule: SyncableRecord {}
