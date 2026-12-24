import Testing
import Foundation
@testable import ILTimesheetCore

final class MockGoogleSheetsServer: HTTPTransport, @unchecked Sendable {
    var authorizedToken: String = "valid-owner-token"
    var sheets: [String: Int] = ["Sheet1": 0]
    var values: [String: [[String]]] = [:]
    var protectedRangesCount: Int = 0

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
        if auth != "Bearer \(authorizedToken)" {
            return HTTPResponse(statusCode: 401, body: Data("{\"error\":{\"code\":401,\"message\":\"Unauthorized\"}}".utf8))
        }

        let urlStr = request.url?.absoluteString ?? ""
        let method = request.httpMethod ?? "GET"

        if method == "GET" && urlStr.contains("fields=sheets.properties") {
            let list = sheets.map { ["properties": ["sheetId": $0.value, "title": $0.key]] }
            let data = try JSONSerialization.data(withJSONObject: ["sheets": list])
            return HTTPResponse(statusCode: 200, body: data)
        }

        if method == "POST" && urlStr.contains(":batchUpdate") && !urlStr.contains("values:batchUpdate") {
            if let body = request.httpBody,
               let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
               let reqs = json["requests"] as? [[String: Any]] {
                for r in reqs {
                    if let add = r["addSheet"] as? [String: Any],
                       let props = add["properties"] as? [String: Any],
                       let title = props["title"] as? String {
                        if sheets[title] == nil {
                            sheets[title] = sheets.count + 100
                        }
                    }
                    if r["addProtectedRange"] != nil {
                        protectedRangesCount += 1
                    }
                }
            }
            return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
        }

        if method == "GET" && urlStr.contains("values:batchGet") {
            let comps = URLComponents(string: urlStr)
            let requested = comps?.queryItems?.filter { $0.name == "ranges" }.compactMap(\.value) ?? []
            let valueRanges: [[String: Any]] = requested.map { range in
                let tab = extractTabName(from: range)
                return ["range": range, "values": values[tab] ?? []]
            }
            let data = try JSONSerialization.data(withJSONObject: ["valueRanges": valueRanges])
            return HTTPResponse(statusCode: 200, body: data)
        }

        if method == "POST" && urlStr.contains("values:batchClear") {
            if let body = request.httpBody,
               let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
               let ranges = json["ranges"] as? [String] {
                for range in ranges {
                    values[extractTabName(from: range)] = []
                }
            }
            return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
        }

        if method == "POST" && urlStr.contains("values:batchUpdate") {
            if let body = request.httpBody,
               let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
               let dataItems = json["data"] as? [[String: Any]] {
                for item in dataItems {
                    if let range = item["range"] as? String,
                       let rows = item["values"] as? [[Any]] {
                        let tab = extractTabName(from: range)
                        values[tab] = rows.map { row in row.map { String(describing: $0) } }
                    }
                }
            }
            return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
        }

        return HTTPResponse(statusCode: 404, body: Data("Not found".utf8))
    }

    private func extractTabName(from range: String) -> String {
        let beforeBang = range.split(separator: "!").first.map(String.init) ?? range
        return beforeBang.trimmingCharacters(in: CharacterSet(charactersIn: "'"))
    }
}

struct StaticTokenProvider: AccessTokenProvider {
    let token: String
    func validAccessToken() async throws -> String { token }
}

@Suite("Google Sheets Bidirectional Sync & Conflicts")
struct SyncAndConflictTests {
    @Test("Offline sync, idempotent retry, bidirectional sheet edit, explicit conflict resolution, and reinstall recovery")
    func offlineSyncIdempotentRetryBidirectionalSheetEditConflictAndReinstallRecovery() async throws {
        let server = MockGoogleSheetsServer()
        let client = GoogleSheetsAPIClient(transport: server, tokenProvider: StaticTokenProvider(token: "valid-owner-token"))
        let engine = GoogleSheetsSyncEngine(client: client)
        let monday = WorkDate(year: 2026, month: 12, day: 21)

        var localDB = DatabaseSnapshot()
        let worker = try AttendanceService.createWorker(in: &localDB, fullName: "Nguyễn Văn Sơn", birthYear: 1983).worker
        let eq = try AttendanceService.findOrCreateEquipment(in: &localDB, code: "M09")
        _ = try AttendanceService.saveDaySessionsFromText(
            in: &localDB, workerId: worker.id, workDate: monday, text: "8h-12h", equipmentId: eq.id
        )
        #expect(!localDB.pendingMutations.isEmpty)

        let outcome1 = try await engine.sync(db: &localDB, spreadsheetId: "sheet-123", activeWeekStart: monday)
        #expect(outcome1.newConflicts == 0)
        #expect(localDB.pendingMutations.isEmpty)
        #expect(server.protectedRangesCount > 0)
        #expect(server.values[SheetTabs.weeklyEditable] != nil)
        #expect(server.values[SheetTabs.weeklyReport] != nil)

        // Idempotent retry
        let workerCountBefore = localDB.workers.count
        let sessionCountBefore = localDB.sessions.filter { !$0.isDeleted }.count
        _ = try await engine.sync(db: &localDB, spreadsheetId: "sheet-123", activeWeekStart: monday)
        #expect(localDB.workers.count == workerCountBefore)
        #expect(localDB.sessions.filter { !$0.isDeleted }.count == sessionCountBefore)

        // Bidirectional edit directly on Google Sheets `Chấm công tuần`
        var sheetRows = server.values[SheetTabs.weeklyEditable]!
        sheetRows[5][4] = "8h-17h"
        server.values[SheetTabs.weeklyEditable] = sheetRows

        let outcome2 = try await engine.sync(db: &localDB, spreadsheetId: "sheet-123", activeWeekStart: monday)
        #expect(outcome2.appliedSheetEdits == 1)
        #expect(outcome2.newConflicts == 0)
        let updatedMonday = PayrollEngine.dailySummary(workerId: worker.id, date: monday, sessions: localDB.sessions)
        #expect(updatedMonday.totalCompletedMinutes == 540)
        #expect(updatedMonday.dailyWageVND == 270_000)

        // Explicit conflict: both local offline & Google Sheet edit Tuesday
        let tuesday = monday.addingDays(1)
        _ = try AttendanceService.saveDaySessionsFromText(
            in: &localDB, workerId: worker.id, workDate: tuesday, text: "7h-11h", equipmentId: eq.id
        )
        var sheetRowsConflict = server.values[SheetTabs.weeklyEditable]!
        sheetRowsConflict[5][5] = "8h-13h"
        server.values[SheetTabs.weeklyEditable] = sheetRowsConflict

        let outcome3 = try await engine.sync(db: &localDB, spreadsheetId: "sheet-123", activeWeekStart: monday)
        #expect(outcome3.newConflicts == 1)
        #expect(localDB.conflicts.count == 1)
        let tuesdayBeforeResolve = PayrollEngine.dailySummary(workerId: worker.id, date: tuesday, sessions: localDB.sessions)
        #expect(tuesdayBeforeResolve.totalCompletedMinutes == 240)

        try GoogleSheetsSyncEngine.resolveConflict(in: &localDB, conflictId: localDB.conflicts[0].id, choice: .keepRemote)
        #expect(localDB.conflicts.isEmpty)
        let tuesdayAfterResolve = PayrollEngine.dailySummary(workerId: worker.id, date: tuesday, sessions: localDB.sessions)
        #expect(tuesdayAfterResolve.totalCompletedMinutes == 300)

        _ = try await engine.sync(db: &localDB, spreadsheetId: "sheet-123", activeWeekStart: monday)

        // Reinstall recovery into empty database
        var freshReinstalledDB = DatabaseSnapshot()
        let recovery = try await engine.sync(db: &freshReinstalledDB, spreadsheetId: "sheet-123", activeWeekStart: monday)
        #expect(recovery.pulledWorkers == 1)
        #expect(freshReinstalledDB.workers.first?.fullName == "Nguyễn Văn Sơn")
        #expect(freshReinstalledDB.equipment.first?.code == "M09")
        let recoveredMonday = PayrollEngine.dailySummary(workerId: worker.id, date: monday, sessions: freshReinstalledDB.sessions)
        #expect(recoveredMonday.dailyWageVND == 270_000)
    }

    @Test("Unauthorized Google API access rejected with HTTP 401")
    func unauthorizedAccessRejected() async {
        let server = MockGoogleSheetsServer()
        let unauthorizedClient = GoogleSheetsAPIClient(transport: server, tokenProvider: StaticTokenProvider(token: "invalid-token"))
        let engine = GoogleSheetsSyncEngine(client: unauthorizedClient)
        var db = DatabaseSnapshot()

        do {
            _ = try await engine.sync(db: &db, spreadsheetId: "sheet-123")
            Issue.record("Expected unauthorized error")
        } catch let err as SyncError {
            if case .unauthorized(let code, _) = err {
                #expect(code == 401)
            } else {
                Issue.record("Expected SyncError.unauthorized, got \(err)")
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}
