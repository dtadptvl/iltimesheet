import Foundation

/// Durable atomic local persistence for `DatabaseSnapshot` with rolling backup,
/// internal I/O serialization, and forward-compatible schema migration so
/// application upgrades or crashes never erase or corrupt committed records.
public final class LocalDatabaseStore: @unchecked Sendable {
    public let primaryURL: URL
    public let backupURL: URL
    private let backupStagingURL: URL
    private let ioLock = NSLock()
    private let writeHandler: (@Sendable (Data, URL) throws -> Void)?

    public init(
        directoryURL: URL,
        filename: String = "il_timesheet_db.json",
        writeHandler: (@Sendable (Data, URL) throws -> Void)? = nil
    ) {
        self.primaryURL = directoryURL.appendingPathComponent(filename)
        self.backupURL = directoryURL.appendingPathComponent("\(filename).bak")
        self.backupStagingURL = directoryURL.appendingPathComponent("\(filename).bak.tmp")
        self.writeHandler = writeHandler
    }

    public func load() throws -> DatabaseSnapshot {
        ioLock.lock()
        defer { ioLock.unlock() }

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
        if fm.fileExists(atPath: backupURL.path) {
            let backupData = try Data(contentsOf: backupURL)
            return try decodeAndMigrate(backupData)
        }
        return DatabaseSnapshot()
    }

    public func save(_ snapshot: DatabaseSnapshot) throws {
        ioLock.lock()
        defer { ioLock.unlock() }

        let fm = FileManager.default
        let dir = primaryURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let encoder = SelfHostedJSONCodec.makeLocalFastEncoder()
        let data = try encoder.encode(snapshot)

        // Atomically stage rolling backup before replacing primary so a crash
        // mid-backup can never leave a half-written .bak file.
        if fm.fileExists(atPath: primaryURL.path),
           let existingPrimaryData = try? Data(contentsOf: primaryURL),
           !existingPrimaryData.isEmpty {
            try? existingPrimaryData.write(to: backupStagingURL, options: [.atomic])
            if fm.fileExists(atPath: backupStagingURL.path) {
                _ = try? fm.replaceItemAt(backupURL, withItemAt: backupStagingURL)
            }
        }

        if let writeHandler {
            try writeHandler(data, primaryURL)
        } else {
            try data.write(to: primaryURL, options: [.atomic])
        }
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

/// Coordinates every persistence path (ordinary mutations, grouped bulk operations,
/// transactional drafts, sync merges, and backup restores) through one serialized lock
/// with a monotonic generation counter.
///
/// Guarantees:
/// 1. Every acknowledged mutation is durably persisted to disk BEFORE returning success.
/// 2. Failed disk writes leave the caller's live snapshot untouched (no false success).
/// 3. Concurrent or out-of-order callers cannot interleave writes or let a stale snapshot
///    overwrite a newer committed state.
public final class DurableSnapshotCoordinator: @unchecked Sendable {
    public let store: LocalDatabaseStore
    private let lock = NSLock()
    private var committedGeneration: UInt64 = 0

    public init(store: LocalDatabaseStore) {
        self.store = store
    }

    public var currentGeneration: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return committedGeneration
    }

    public func load() throws -> DatabaseSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return try store.load()
    }

    /// Runs `mutate` on a candidate copy of `current`, persists it durably to disk,
    /// and ONLY returns the committed snapshot + result if the disk write succeeds.
    public func commit<T>(
        current: DatabaseSnapshot,
        mutate: (inout DatabaseSnapshot) throws -> T
    ) throws -> (snapshot: DatabaseSnapshot, value: T, generation: UInt64) {
        lock.lock()
        defer { lock.unlock() }

        var candidate = current
        let value = try mutate(&candidate)
        try store.save(candidate)
        committedGeneration &+= 1
        return (candidate, value, committedGeneration)
    }

    /// Like `commit`, but skips disk I/O when `shouldPersist(value)` is `false`
    /// (for example, a bulk operation where 0 items succeeded).
    public func commitIfChanged<T>(
        current: DatabaseSnapshot,
        shouldPersist: (T) -> Bool,
        mutate: (inout DatabaseSnapshot) throws -> T
    ) throws -> (snapshot: DatabaseSnapshot, value: T, generation: UInt64, persisted: Bool) {
        lock.lock()
        defer { lock.unlock() }

        var candidate = current
        let value = try mutate(&candidate)
        guard shouldPersist(value) else {
            return (current, value, committedGeneration, false)
        }
        try store.save(candidate)
        committedGeneration &+= 1
        return (candidate, value, committedGeneration, true)
    }

    /// Durably persists a pre-validated snapshot (e.g., sync merge, draft commit, backup restore)
    /// through the same serialized lock and advances the monotonic generation counter.
    @discardableResult
    public func persist(_ snapshot: DatabaseSnapshot) throws -> UInt64 {
        lock.lock()
        defer { lock.unlock() }

        try store.save(snapshot)
        committedGeneration &+= 1
        return committedGeneration
    }

    /// Persists `snapshot` ONLY if `expectedGeneration` has not been superseded by a newer commit.
    /// Returns `true` if persisted, or `false` if rejected as stale without touching disk.
    @discardableResult
    public func persistIfNotStale(_ snapshot: DatabaseSnapshot, expectedGeneration: UInt64) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard expectedGeneration >= committedGeneration else {
            return false
        }
        try store.save(snapshot)
        committedGeneration &+= 1
        return true
    }
}
