import Foundation

/// Owns config, state and the fetcher. Refreshes every `refreshSeconds` plus on demand, keeps the last
/// good reading, persists state BEFORE reporting alerts, and reports partial panel updates as each
/// provider finishes so a slow source never delays the others.
public actor UsageMonitor {
    public struct Update: Sendable {
        public var readings: [UsageReading]
        public var alertEvent: PetEvent?
        public var isFinal: Bool
        public var threshold: Double
        public var lastRefresh: Date?
    }

    public private(set) var config: PetConfig
    public private(set) var state: PetState
    public private(set) var readings: [UsageReading]
    public private(set) var configError: String?
    public private(set) var isRefreshing = false
    private let store: StateStore
    private let fetcher: UsageFetcher
    private let paths: PetPaths
    private let clock: @Sendable () -> Date
    private var loop: Task<Void, Never>?
    private var onUpdate: (@Sendable (Update) async -> Void)?

    public init(paths: PetPaths, fetcher: UsageFetcher = UsageFetcher(), clock: @escaping @Sendable () -> Date = Date.init) {
        self.paths = paths
        try? paths.ensureDirectory()
        let (cfg, err) = PetConfig.load(paths: paths)
        config = cfg
        configError = err
        store = StateStore(url: paths.stateURL)
        let st = store.load()
        state = st
        readings = UsageEngine.readingsFromState(st, config: cfg)
        self.fetcher = fetcher
        self.clock = clock
    }

    public func setOnUpdate(_ f: @escaping @Sendable (Update) async -> Void) { onUpdate = f }

    /// Starts the periodic loop: refresh now, then every `refreshSeconds` (re-read from config each time).
    public func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                _ = await self.refresh()
                let secs = await self.config.refreshSeconds
                try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    /// Manual or scheduled refresh. Returns nil if one is already running.
    @discardableResult
    public func refresh() async -> UsageEngine.Output? {
        guard !isRefreshing else { return nil }
        isRefreshing = true
        defer { isRefreshing = false }
        let (cfg, err) = PetConfig.load(paths: paths)
        config = cfg
        configError = err

        let partial = PartialCollector()
        let results = await fetcher.fetchAll(cfg, now: clock) { [weak self] r in
            guard let self else { return }
            let soFar = partial.add(r)
            await self.publishPartial(soFar)
        }
        let out = UsageEngine.run(previous: state, results: results, config: cfg, now: clock())
        state = out.state
        readings = out.readings
        try? store.save(state)  // fired keys hit disk before anyone hears the roar
        await onUpdate?(Update(readings: out.readings, alertEvent: out.alertEvent, isFinal: true,
                               threshold: cfg.threshold, lastRefresh: state.lastRefresh))
        return out
    }

    /// Readings for providers that answered so far; previous readings for the rest. No alerts, no state change.
    private func publishPartial(_ soFar: [FetchResult]) async {
        let done = Set(soFar.map(\.provider))
        var cfg = config
        cfg.providers = cfg.providers.map { var p = $0; p.enabled = p.enabled && done.contains(p.id); return p }
        let fresh = UsageEngine.run(previous: state, results: soFar, config: cfg, now: clock()).readings
        let rest = readings.filter { !done.contains($0.provider) }
        let merged = UsageEngine.sorted(fresh + rest, config: config)
        readings = merged
        await onUpdate?(Update(readings: merged, alertEvent: nil, isFinal: false,
                               threshold: config.threshold, lastRefresh: state.lastRefresh))
    }

    /// Current panel data without fetching (cached readings on startup).
    public func snapshot() -> Update {
        Update(readings: readings, alertEvent: nil, isFinal: true, threshold: config.threshold, lastRefresh: state.lastRefresh)
    }

    public func status(startedAt: Date) -> PetStatus {
        PetStatus(version: agentPetVersion, pid: ProcessInfo.processInfo.processIdentifier,
                  uptimeSeconds: Int(clock().timeIntervalSince(startedAt)), lastRefresh: state.lastRefresh,
                  accounts: Set(readings.filter { $0.accountId != "unknown" }.map(\.accountKey)).count,
                  threshold: config.threshold)
    }
}

private final class PartialCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [FetchResult] = []
    func add(_ r: FetchResult) -> [FetchResult] {
        lock.lock(); defer { lock.unlock() }
        results.append(r)
        return results
    }
}
