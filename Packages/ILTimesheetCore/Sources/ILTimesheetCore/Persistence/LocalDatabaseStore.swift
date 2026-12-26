import Foundation

/// Durable atomic local persistence for `DatabaseSnapshot` with rolling backup
/// and forward-compatible schema migration so application upgrades never erase records.
public final class LocalDatabaseStore: Sendable {
    public let primaryURL: URL
    public let backupURL: URL

    public init(directoryURL: URL, filename: String = "il_timesheet_db.json") {
        self.primaryURL = directoryURL.appendingPathComponent(filename)
        self.backupURL = directoryURL.appendingPathComponent("\(filename).bak")
    }

    public func load() throws -> DatabaseSnapshot {
        let fm = FileManager.default
        if fm.fileExists(atPath: primaryURL.path) {
            do {
                let data = try Data(contentsOf: primaryURL)
                return try decodeAndMigrate(data)
            } catch {
                if fm.fileExists(atPath: backupURL.path) {
                    let backupData = try Data(contentsOf: backupURL)
                    return try decodeAndMigrate(backupData)
                }
                throw error
            }
        }
        return DatabaseSnapshot()
    }

    public func save(_ snapshot: DatabaseSnapshot) throws {
        let fm = FileManager.default
        let dir = primaryURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let encoder = SelfHostedJSONCodec.makeLocalFastEncoder()
        let data = try encoder.encode(snapshot)

        if fm.fileExists(atPath: primaryURL.path) {
            try? fm.removeItem(at: backupURL)
            try? fm.copyItem(at: primaryURL, to: backupURL)
        }

        try data.write(to: primaryURL, options: [.atomic])
    }

    private func decodeAndMigrate(_ data: Data) throws -> DatabaseSnapshot {
        let decoder = SelfHostedJSONCodec.makeDecoder()
        var snapshot = try decoder.decode(DatabaseSnapshot.self, from: data)
        snapshot.payrollRules = PayrollRule.ensuringCurrentDefaults(in: snapshot.payrollRules)
        if snapshot.schemaVersion < DatabaseSnapshot.currentSchemaVersion {
            if snapshot.schemaVersion < 4 && !snapshot.shiftSchedules.isEmpty {
                SelfHostedSyncEngine.enqueueUnsyncedLocalShiftSchedules(in: &snapshot)
            }
            snapshot.schemaVersion = DatabaseSnapshot.currentSchemaVersion
        }
        return snapshot
    }
}
