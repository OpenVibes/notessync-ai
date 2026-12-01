import Foundation

public enum SyncState: Equatable, Sendable {
    case synced
    case syncing
    /// The server is unreachable; edits keep queueing locally.
    case offline
    /// Something else is wrong (server error, rejected data, …).
    case error(String)
    /// Tokens are gone or refused: the user must log in again.
    case needsLogin
}

public struct SyncStatus: Equatable, Sendable {
    public var state: SyncState
    public var lastSync: Date?
    public var pending: Int
    public var conflicts: Int

    public init(state: SyncState = .synced, lastSync: Date? = nil, pending: Int = 0, conflicts: Int = 0) {
        self.state = state
        self.lastSync = lastSync
        self.pending = pending
        self.conflicts = conflicts
    }
}

public struct SyncReport: Equatable, Sendable {
    public var state: SyncState
    public var pushed = 0
    public var applied = 0
    public var merged = 0
    public var conflicts = 0
    public var rejected = 0
    public var pulled = 0
}

/// CONTRACT §5.4: push every dirty page, then pull from the cursor. An actor, so two triggers
/// (a debounce and a timer, say) never run two syncs at once: a request that arrives while a sync
/// is running makes it go around once more instead.
public actor SyncEngine {
    public static let pushBatchSize = 100
    public static let pullLimit = 500

    private let store: LocalStore
    private let api: SyncAPI
    private var running = false
    private var rerun = false
    private var statusHandler: (@Sendable (SyncState) -> Void)?

    public init(store: LocalStore, api: SyncAPI) {
        self.store = store
        self.api = api
    }

    public func setStateHandler(_ handler: (@Sendable (SyncState) -> Void)?) { statusHandler = handler }

    /// Runs one full sync (or schedules another pass if one is already running).
    @discardableResult
    public func sync() async -> SyncReport {
        if running {
            rerun = true
            return SyncReport(state: .syncing)
        }
        running = true
        defer { running = false }
        var total = SyncReport(state: .syncing)
        statusHandler?(.syncing)
        var passes = 0
        repeat {
            rerun = false
            passes += 1
            let r = await runOnce()
            total.pushed += r.pushed; total.applied += r.applied; total.merged += r.merged
            total.conflicts += r.conflicts; total.rejected += r.rejected; total.pulled += r.pulled
            total.state = r.state
            if r.state != .synced { rerun = false }
        } while rerun && passes < 4
        if total.state == .synced { store.lastSyncAt = Date() }
        statusHandler?(total.state)
        return total
    }

    private func runOnce() async -> SyncReport {
        var report = SyncReport(state: .synced)
        do {
            try await push(&report)
            try await pull(&report)
        } catch let e as APIError {
            report.state = Self.state(for: e)
        } catch is CancellationError {
            report.state = .synced
        } catch {
            report.state = .error(error.localizedDescription)
        }
        return report
    }

    static func state(for e: APIError) -> SyncState {
        if e.isOffline { return .offline }
        if e.needsLogin { return .needsLogin }
        return .error(e.localizedDescription)
    }

    // MARK: Push

    private func push(_ report: inout SyncReport) async throws {
        let dirty = store.dirtyPages()
        guard !dirty.isEmpty else { return }
        let deviceId = store.deviceId
        var index = 0
        while index < dirty.count {
            let batch = Array(dirty[index..<min(index + Self.pushBatchSize, dirty.count)])
            index += Self.pushBatchSize
            try await push(batch: batch, deviceId: deviceId, isolated: false, &report)
        }
    }

    private func push(batch: [LocalPage], deviceId: String, isolated: Bool, _ report: inout SyncReport) async throws {
        let versions = Dictionary(batch.map { ($0.id, $0.localVersion) }, uniquingKeysWith: { _, b in b })
        let response: PushResponse
        do {
            response = try await api.push(deviceId: deviceId, changes: batch.map(PushChange.init))
        } catch let e as APIError where e.isInvalidRequest {
            // One bad page must not block the others: retry one by one to find it.
            if batch.count > 1 {
                for single in batch { try await push(batch: [single], deviceId: deviceId, isolated: true, &report) }
                return
            }
            let p = batch[0]
            store.recordPushFailure(id: p.id, message: e.localizedDescription, pushedVersion: p.localVersion)
            report.rejected += 1
            return
        }
        report.pushed += batch.count
        for result in response.results {
            guard let version = versions[result.id] else { continue }
            switch result.status {
            case .applied: report.applied += 1
            case .merged: report.merged += 1
            case .conflict: report.conflicts += 1
            case .rejected: report.rejected += 1
            }
            store.applyPushResult(result, pushedVersion: version)
        }
    }

    // MARK: Pull

    private func pull(_ report: inout SyncReport) async throws {
        var since = store.cursor
        while true {
            let batch = try await api.pull(since: since, limit: Self.pullLimit)
            store.applyPulled(batch.pages, cursor: batch.cursor)
            report.pulled += batch.pages.count
            let next = max(batch.cursor, since)
            if !batch.hasMore || (batch.pages.isEmpty && next == since) { break }
            since = next
        }
    }
}

/// Decides *when* to sync: after launch/login, 2 s after the last edit, every 60 s while the app is
/// active, when the network comes back, and on demand. Reports status for the UI.
@MainActor
public final class SyncCoordinator {
    public let engine: SyncEngine
    private let store: LocalStore
    private let debounce: Duration
    private let interval: Duration
    private var debounceTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var monitor: NetworkMonitor?
    private var active = true
    private var running = false
    private var lastState: SyncState = .syncing  // until the first sync has run
    public var onStatus: (@MainActor (SyncStatus) -> Void)?

    public init(engine: SyncEngine, store: LocalStore, debounce: Duration = .seconds(2), interval: Duration = .seconds(60)) {
        self.engine = engine
        self.store = store
        self.debounce = debounce
        self.interval = interval
    }

    public var status: SyncStatus {
        SyncStatus(state: lastState, lastSync: store.lastSyncAt, pending: store.pendingCount(), conflicts: store.conflictCount())
    }

    public func start() {
        stop()
        running = true
        monitor = NetworkMonitor { [weak self] satisfied in
            Task { @MainActor in
                guard let self, self.running, satisfied else { return }
                self.syncNow()
            }
        }
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = self?.interval else { return }
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                if self.active { self.syncNow() }
            }
        }
        syncNow()
    }

    public func stop() {
        running = false
        debounceTask?.cancel()
        timerTask?.cancel()
        monitor?.cancel()
        monitor = nil
        debounceTask = nil
        timerTask = nil
    }

    /// The app moved to the background / foreground (the 60 s timer only fires while active).
    public func setActive(_ active: Bool) {
        let becameActive = active && !self.active
        self.active = active
        if becameActive && running { syncNow() }
    }

    /// Call after every local edit: syncs once things have been quiet for `debounce`.
    public func noteLocalEdit() {
        publish()
        debounceTask?.cancel()
        guard running else { return }
        debounceTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.debounce)
            guard !Task.isCancelled else { return }
            self.syncNow()
        }
    }

    /// Manual "Sync now" and every other trigger.
    public func syncNow() {
        Task { [weak self] in
            guard let self else { return }
            lastState = .syncing
            publish()
            let report = await engine.sync()
            // A request that arrived mid-sync returns `.syncing`; the running sync reports for it.
            if report.state != .syncing { lastState = report.state }
            publish()
        }
    }

    public func publish() { onStatus?(status) }
}
