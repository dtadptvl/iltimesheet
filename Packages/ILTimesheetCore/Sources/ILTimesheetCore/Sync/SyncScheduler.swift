import Foundation

/// Explicit user-visible synchronization lifecycle state.
/// Clearly distinguishes synchronized, pending, syncing, conflicted, unauthorized, offline, and retry-scheduled states.
public enum SyncLifecycleState: Sendable, Equatable {
    case idle
    case offline(pendingCount: Int)
    case pending(count: Int)
    case syncing
    case conflicted(count: Int)
    case unauthorized(message: String)
    case failedRetryScheduled(message: String, attempt: Int, nextRetryAt: Date)
    case failedPermanent(message: String)

    public var displayLabelVietnamese: String {
        switch self {
        case .idle:
            return "Đã đồng bộ"
        case .offline(let pending):
            return pending > 0 ? "Ngoại tuyến (\(pending) thay đổi chờ)" : "Ngoại tuyến"
        case .pending(let count):
            return "Đang chờ đồng bộ (\(count))"
        case .syncing:
            return "Đang đồng bộ..."
        case .conflicted(let count):
            return "Cần xử lý \(count) xung đột"
        case .unauthorized:
            return "Cần ghép nối lại thiết bị"
        case .failedRetryScheduled(_, let attempt, _):
            return "Tạm lỗi kết nối — sẽ tự thử lại (lần \(attempt))"
        case .failedPermanent:
            return "Đồng bộ bị từ chối"
        }
    }
}

public struct SyncBackoffPolicy: Sendable, Equatable {
    public let debounceNanoseconds: UInt64
    public let continuationDelayNanoseconds: UInt64
    public let retryDelaysSeconds: [TimeInterval]

    public init(
        debounceNanoseconds: UInt64 = 1_500_000_000,
        continuationDelayNanoseconds: UInt64 = 250_000_000,
        retryDelaysSeconds: [TimeInterval] = [5, 15, 30, 60, 120]
    ) {
        self.debounceNanoseconds = debounceNanoseconds
        self.continuationDelayNanoseconds = continuationDelayNanoseconds
        self.retryDelaysSeconds = retryDelaysSeconds.isEmpty ? [5, 15, 30, 60, 120] : retryDelaysSeconds
    }

    public static let production = SyncBackoffPolicy()

    public func retryDelay(forAttempt attempt: Int) -> TimeInterval {
        let idx = max(0, min(attempt - 1, retryDelaysSeconds.count - 1))
        return retryDelaysSeconds[idx]
    }
}

/// Deterministic, non-stalling synchronization coordinator.
/// Guarantees while the application is active:
/// 1. Single active sync worker (never overlaps push/pull tasks).
/// 2. Unlimited follow-up convergence whenever valid pending mutations remain after a sync pass
///    (never stalls after 3 passes).
/// 3. Bounded exponential backoff on transient network/5xx outages so MiniPC recovery
///    automatically drains pending mutations even without an `NWPathMonitor` network change.
/// 4. Zero endless retry loops on permanent auth failures (401/403), permanent 4xx errors,
///    or unresolved conflicts.
@MainActor
public final class SyncCoordinator {
    public private(set) var state: SyncLifecycleState = .idle
    public private(set) var consecutiveTransientFailures: Int = 0
    public private(set) var totalAttempts: Int = 0

    private let policy: SyncBackoffPolicy
    private let readSnapshot: @MainActor () -> DatabaseSnapshot
    private let applyMerge: @MainActor (PreparedSyncBatch, SyncPushResponse?, SyncPullResponse, Date) -> SyncRunOutcome
    private let recordFailure: @MainActor (String) -> Void
    private let onUnauthorized: @MainActor (String) -> Void
    private let onStateChange: @MainActor (SyncLifecycleState) -> Void
    private let makeEngine: @MainActor () throws -> (engine: SelfHostedSyncEngine, deviceId: String)
    private let isEligibleToSync: @MainActor () -> (isOnline: Bool, isPaired: Bool, isAppActive: Bool)
    private let onBeforePrepare: (@MainActor (Date) -> Void)?

    private var isSyncing: Bool = false
    private var followUpRequested: Bool = false
    private var scheduledTask: Task<Void, Never>?
    private var activeSyncTask: Task<Void, Never>?

    public init(
        policy: SyncBackoffPolicy = .production,
        readSnapshot: @escaping @MainActor () -> DatabaseSnapshot,
        applyMerge: @escaping @MainActor (PreparedSyncBatch, SyncPushResponse?, SyncPullResponse, Date) -> SyncRunOutcome,
        recordFailure: @escaping @MainActor (String) -> Void,
        onUnauthorized: @escaping @MainActor (String) -> Void,
        onStateChange: @escaping @MainActor (SyncLifecycleState) -> Void,
        makeEngine: @escaping @MainActor () throws -> (engine: SelfHostedSyncEngine, deviceId: String),
        isEligibleToSync: @escaping @MainActor () -> (isOnline: Bool, isPaired: Bool, isAppActive: Bool),
        onBeforePrepare: (@MainActor (Date) -> Void)? = nil
    ) {
        self.policy = policy
        self.readSnapshot = readSnapshot
        self.applyMerge = applyMerge
        self.recordFailure = recordFailure
        self.onUnauthorized = onUnauthorized
        self.onStateChange = onStateChange
        self.makeEngine = makeEngine
        self.isEligibleToSync = isEligibleToSync
        self.onBeforePrepare = onBeforePrepare
    }

    public func cancelAll() {
        scheduledTask?.cancel()
        scheduledTask = nil
        activeSyncTask?.cancel()
        activeSyncTask = nil
        isSyncing = false
        followUpRequested = false
    }

    public func refreshDerivedState() {
        guard !isSyncing else { return }
        let snap = readSnapshot()
        let syncable = SelfHostedSyncEngine.syncablePendingCount(in: snap)
        let conflicts = snap.conflicts.count
        let elig = isEligibleToSync()

        if !elig.isOnline {
            updateState(.offline(pendingCount: syncable))
        } else if !elig.isPaired {
            if case .unauthorized = state { return }
            updateState(syncable > 0 ? .pending(count: syncable) : .idle)
        } else if syncable > 0 {
            if case .failedRetryScheduled = state, scheduledTask != nil { return }
            updateState(.pending(count: syncable))
        } else if conflicts > 0 {
            updateState(.conflicted(count: conflicts))
        } else {
            updateState(.idle)
        }
    }

    /// Requests synchronization after a local edit, network restore, or foreground resume.
    public func scheduleSync(immediate: Bool = false) {
        let elig = isEligibleToSync()
        let snap = readSnapshot()
        let syncable = SelfHostedSyncEngine.syncablePendingCount(in: snap)

        if !elig.isOnline {
            scheduledTask?.cancel()
            scheduledTask = nil
            updateState(.offline(pendingCount: syncable))
            return
        }
        guard elig.isPaired && elig.isAppActive else {
            scheduledTask?.cancel()
            scheduledTask = nil
            refreshDerivedState()
            return
        }

        // Do NOT schedule automatic retries if only unresolved conflicts remain (unless caller explicitly requested immediate pull)
        if !immediate && syncable == 0 && !snap.conflicts.isEmpty {
            scheduledTask?.cancel()
            scheduledTask = nil
            updateState(.conflicted(count: snap.conflicts.count))
            return
        }

        if isSyncing {
            followUpRequested = true
            return
        }

        scheduledTask?.cancel()
        if syncable > 0 {
            updateState(.pending(count: syncable))
        }

        let delayNs = immediate ? 0 : policy.debounceNanoseconds
        scheduledTask = Task { @MainActor [weak self] in
            if delayNs > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
            }
            guard !Task.isCancelled else { return }
            self?.scheduledTask = nil
            await self?.runSinglePass(isManual: false)
        }
    }

    /// Explicit manual sync invoked by user tap. Returns the resulting outcome or throws on error.
    @discardableResult
    public func syncNow() async throws -> SyncRunOutcome {
        scheduledTask?.cancel()
        scheduledTask = nil

        if isSyncing {
            followUpRequested = true
            await activeSyncTask?.value
        }

        return try await executePass(isManual: true)
    }

    /// Call when app moves to background so timers don't spin pointlessly.
    public func handleAppBackgrounded() {
        scheduledTask?.cancel()
        scheduledTask = nil
    }

    /// Call when app becomes active: safely revalidates any expired future-start-only conflicts,
    /// then immediately resumes any pending valid mutations or pulls server updates.
    public func handleAppBecameActive() {
        let elig = isEligibleToSync()
        guard elig.isOnline && elig.isPaired else {
            refreshDerivedState()
            return
        }
        onBeforePrepare?(Date())
        let snap = readSnapshot()
        let syncable = SelfHostedSyncEngine.syncablePendingCount(in: snap)
        if syncable > 0 || snap.conflicts.isEmpty {
            consecutiveTransientFailures = 0
            scheduleSync(immediate: true)
        } else {
            refreshDerivedState()
        }
    }

    // MARK: - Internal Single-Worker Engine

    private func runSinglePass(isManual: Bool) async {
        _ = try? await executePass(isManual: isManual)
    }

    private func executePass(isManual: Bool) async throws -> SyncRunOutcome {
        let elig = isEligibleToSync()
        guard elig.isOnline else {
            let syncable = SelfHostedSyncEngine.syncablePendingCount(in: readSnapshot())
            updateState(.offline(pendingCount: syncable))
            throw SyncError.networkFailure("Đang ngoại tuyến. Thay đổi đã lưu cục bộ và sẽ tự đồng bộ khi có mạng.")
        }
        guard elig.isPaired else {
            throw SyncError.notAuthenticated
        }

        // Prevent overlapping sync workers
        if isSyncing {
            followUpRequested = true
            await activeSyncTask?.value
        }

        isSyncing = true
        followUpRequested = false
        totalAttempts += 1
        updateState(.syncing)

        var capturedOutcome: SyncRunOutcome?
        var capturedError: Error?

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                self.onBeforePrepare?(Date())
                let (engine, deviceId) = try self.makeEngine()
                let snapshotBefore = self.readSnapshot()
                let batch = SelfHostedSyncEngine.prepareSyncBatch(from: snapshotBefore, deviceId: deviceId)

                let (pushResp, pullResp) = try await engine.executeNetworkRoundTrip(batch: batch)

                let outcome = self.applyMerge(batch, pushResp, pullResp, Date())
                capturedOutcome = outcome
                self.consecutiveTransientFailures = 0
            } catch {
                capturedError = error
            }
        }
        activeSyncTask = task
        await task.value
        activeSyncTask = nil
        isSyncing = false

        if let err = capturedError {
            handleSyncError(err)
            throw err
        }

        guard let outcome = capturedOutcome else {
            throw SyncError.invalidResponse("Đồng bộ bị hủy.")
        }

        // Post-pass convergence decision (NO 3-pass hard cap!)
        let postSnap = readSnapshot()
        let remainingSyncable = SelfHostedSyncEngine.syncablePendingCount(in: postSnap)

        if remainingSyncable > 0 {
            let madeForwardProgress = outcome.madeProgress || followUpRequested
            if madeForwardProgress {
                // Schedule unbounded continuation pass so concurrent edits NEVER stall!
                scheduleContinuationPass(remainingCount: remainingSyncable)
            } else {
                // Guard against pathological zero-progress busy loops using bounded backoff
                scheduleTransientBackoff(message: "Đang chờ máy chủ xác nhận thay đổi còn lại")
            }
        } else if !postSnap.conflicts.isEmpty {
            // Stop cleanly — do NOT endlessly retry unresolved conflicts!
            scheduledTask?.cancel()
            scheduledTask = nil
            updateState(.conflicted(count: postSnap.conflicts.count))
        } else if followUpRequested {
            // Another pull/check was explicitly requested while syncing
            scheduleContinuationPass(remainingCount: 0)
        } else {
            updateState(.idle)
        }

        return outcome
    }

    private func handleSyncError(_ error: Error) {
        let message = error.localizedDescription
        recordFailure(message)

        if let syncErr = error as? SyncError {
            if syncErr.isPermanentAuthFailure {
                scheduledTask?.cancel()
                scheduledTask = nil
                consecutiveTransientFailures = 0
                onUnauthorized(message)
                updateState(.unauthorized(message: message))
                return
            }
            if !syncErr.isTransientRetryable {
                scheduledTask?.cancel()
                scheduledTask = nil
                updateState(.failedPermanent(message: message))
                return
            }
        }

        // Transient network / server outage: schedule bounded exponential backoff while active!
        scheduleTransientBackoff(message: message)
    }

    private func scheduleContinuationPass(remainingCount: Int) {
        let elig = isEligibleToSync()
        guard elig.isOnline && elig.isPaired && elig.isAppActive else {
            refreshDerivedState()
            return
        }
        scheduledTask?.cancel()
        updateState(remainingCount > 0 ? .pending(count: remainingCount) : .syncing)
        let delayNs = policy.continuationDelayNanoseconds
        scheduledTask = Task { @MainActor [weak self] in
            if delayNs > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
            }
            guard !Task.isCancelled else { return }
            self?.scheduledTask = nil
            await self?.runSinglePass(isManual: false)
        }
    }

    private func scheduleTransientBackoff(message: String) {
        let elig = isEligibleToSync()
        guard elig.isOnline && elig.isPaired && elig.isAppActive else {
            refreshDerivedState()
            return
        }
        let syncable = SelfHostedSyncEngine.syncablePendingCount(in: readSnapshot())
        guard syncable > 0 else {
            // Nothing pending locally to retry endlessly if server is down on a pure pull
            updateState(.failedPermanent(message: message))
            return
        }

        consecutiveTransientFailures += 1
        let delaySeconds = policy.retryDelay(forAttempt: consecutiveTransientFailures)
        let nextAt = Date().addingTimeInterval(delaySeconds)
        updateState(.failedRetryScheduled(message: message, attempt: consecutiveTransientFailures, nextRetryAt: nextAt))

        scheduledTask?.cancel()
        let delayNs = UInt64(max(0.01, delaySeconds) * 1_000_000_000)
        scheduledTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled else { return }
            self?.scheduledTask = nil
            await self?.runSinglePass(isManual: false)
        }
    }

    private func updateState(_ newState: SyncLifecycleState) {
        if state != newState {
            state = newState
            onStateChange(newState)
        }
    }
}
