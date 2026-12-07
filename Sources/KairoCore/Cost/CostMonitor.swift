import Foundation

/// Runs `codexbar cost --provider <p> --format json --days N` through the read-only sandbox (CONTRACTS v1.4 3b).
public struct CostFetcher: Sendable {
    /// Providers `codexbar cost` has history for. Every other enabled provider gets a `noHistory` series.
    public static let supported: Set<String> = ["claude", "codex", "cursor", "antigravity"]

    public var runner: CommandRunner
    public var codexbarPath: String?
    public var home: String
    /// Base environment for codexbar (the sandbox adds the keychain switch and CLAUDE_CONFIG_DIR). Default: this process's.
    public var environment: [String: String]
    /// Claude dir discovery; injectable for tests.
    public var claudeDirs: @Sendable (PetConfig) -> [ClaudeConfigDir]

    /// `codexbarPath` nil = look it up per run (config, PATH, Homebrew), as UsageFetcher does.
    public init(runner: CommandRunner = ProcessRunner(), codexbarPath: String? = nil,
                home: String = NSHomeDirectory(),
                environment: [String: String] = ProcessInfo.processInfo.environment,
                claudeDirs: (@Sendable (PetConfig) -> [ClaudeConfigDir])? = nil) {
        self.runner = runner
        self.codexbarPath = codexbarPath
        self.home = home
        self.environment = environment
        let env = environment
        self.claudeDirs = claudeDirs ?? { cfg in ClaudeConfigDir.discover(configured: cfg.claudeConfigDirs, environment: env) }
    }

    public static func arguments(provider: String, days: Int) -> [String] {
        ["cost", "--provider", provider, "--format", "json", "--days", String(days)]
    }

    public func fetchAll(_ config: PetConfig, now: Date = Date()) async -> [CostSeries] {
        var out: [CostSeries] = []
        for spec in config.enabledProviders {
            let p = spec.id
            guard Self.supported.contains(p) else {
                out.append(CostSeries(provider: p, accountId: nil, label: ProviderNames.display(p), state: .noHistory,
                                      attribution: .combined, fetchedAt: now))
                continue
            }
            if p == "claude" {
                out += await claude(config, now: now)
            } else {
                out.append(await series(provider: p, accountId: nil, label: ProviderNames.display(p), attribution: .combined,
                                        dirs: [nil], config: config, now: now))
            }
        }
        return out
    }

    func claude(_ config: PetConfig, now: Date) async -> [CostSeries] {
        let dirs = claudeDirs(config)
        if dirs.isEmpty {
            return [await series(provider: "claude", accountId: nil, label: "Claude", attribution: .combined,
                                 dirs: [nil], config: config, now: now)]
        }
        let plan = ClaudeConfigDir.plan(dirs)
        let accountCount = plan.filter { $0.attribution == .account }.count
        var out: [CostSeries] = []
        for group in plan {
            let label: String
            switch group.attribution {
            case .combined:
                label = "Claude"
            case .account:
                if let l = config.label(forEmail: group.accountId) {
                    label = "Claude \(l)"
                } else if accountCount > 1, let local = group.accountId?.split(separator: "@").first {
                    label = "Claude (\(local))"
                } else {
                    label = "Claude"
                }
            case .unattributed:
                label = "Claude (unattributed: \(group.dirs.map(\.name).joined(separator: ", ")))"
            }
            out.append(await series(provider: "claude", accountId: group.accountId, label: label,
                                    attribution: group.attribution, dirs: group.dirs.map(\.path), config: config, now: now))
        }
        // Accounts by label (Personal before Work), unattributed dirs last.
        return out.sorted { ($0.attribution == .unattributed ? 1 : 0, $0.label) < ($1.attribution == .unattributed ? 1 : 0, $1.label) }
    }

    /// One series: one codexbar run per dir (nil = no CLAUDE_CONFIG_DIR), summed by day. Any failed run fails the series.
    func series(provider: String, accountId: String?, label: String, attribution: CostSeries.Attribution,
                dirs: [String?], config: PetConfig, now: Date) async -> CostSeries {
        let sources = dirs.compactMap { $0.map { ($0 as NSString).lastPathComponent } }
        func failed(_ msg: String) -> CostSeries {
            CostSeries(provider: provider, accountId: accountId, label: label, state: .error, attribution: attribution,
                       fetchedAt: now, errorMessage: msg, sources: sources)
        }
        guard let bin = codexbarPath ?? CodexBarLocator.path(config: config, environment: environment),
              FileManager.default.isExecutableFile(atPath: bin) else {
            return failed("codexbar not found (set CODEXBAR_PATH)")
        }
        var lists: [[DailyUsage]] = []
        var noHistoryRuns = 0
        for dir in dirs {
            var env = ReadOnlyLaunch.environment(base: environment)
            env["CLAUDE_CONFIG_DIR"] = nil
            if let dir { env["CLAUDE_CONFIG_DIR"] = dir }
            guard let (exe, args) = ReadOnlyLaunch.wrap(bin: bin, arguments: Self.arguments(provider: provider, days: config.costDays),
                                                        home: home, environment: env,
                                                        extraWritable: ReadOnlyLaunch.costCachePaths(home: home)) else {
                return failed("read-only sandbox unavailable; codexbar not run")
            }
            let r = await runner.run(executable: exe, arguments: args, environment: env, timeout: config.costTimeoutSeconds)
            let where_ = dir.map { " (\(($0 as NSString).lastPathComponent))" } ?? ""
            if let e = r.launchError { return failed(Redact.message(e) + where_) }
            if r.timedOut { return failed("timed out after \(Int(config.costTimeoutSeconds))s\(where_)") }
            let parsed = CostParser.parse(r.stdout, provider: provider, accountId: accountId)
            if let e = parsed.error { return failed(e + where_) }
            if r.exitCode != 0 { return failed("codexbar cost exited \(r.exitCode)\(where_)") }
            if parsed.noHistory { noHistoryRuns += 1 }
            lists.append(parsed.days)
        }
        if noHistoryRuns == dirs.count {
            return CostSeries(provider: provider, accountId: accountId, label: label, state: .noHistory,
                              attribution: attribution, fetchedAt: now, sources: sources)
        }
        let days = CostParser.fill(CostParser.sum(lists, provider: provider, accountId: accountId),
                                   provider: provider, accountId: accountId, count: config.costDays, today: now)
        return CostSeries(provider: provider, accountId: accountId, label: label, state: .ok, attribution: attribution,
                          days: days, fetchedAt: now, sources: sources)
    }
}

/// Persisted cost history (cost.json, 0600, atomic) so the panel has charts right after launch.
public struct CostState: Codable, Sendable, Equatable {
    public var version = 1
    public var series: [CostSeries]
    public var lastRefresh: Date?

    public init(series: [CostSeries] = [], lastRefresh: Date? = nil) {
        self.series = series
        self.lastRefresh = lastRefresh
    }
}

/// Refreshes cost every `costRefreshSeconds` (default 15 min). Separate from UsageMonitor: a log scan must never
/// delay a usage refresh or an alert.
public actor CostMonitor {
    public private(set) var series: [CostSeries]
    public private(set) var lastRefresh: Date?
    public private(set) var isRefreshing = false
    /// v1.8: wall time of the last scan (for `kairo stats`).
    public private(set) var lastScanSeconds: Double?
    private let paths: PetPaths
    private let fetcher: CostFetcher
    private let clock: @Sendable () -> Date
    private var loop: Task<Void, Never>?
    private var onUpdate: (@Sendable ([CostSeries]) async -> Void)?

    public init(paths: PetPaths, fetcher: CostFetcher = CostFetcher(), clock: @escaping @Sendable () -> Date = Date.init) {
        self.paths = paths
        self.fetcher = fetcher
        self.clock = clock
        let saved = (try? Data(contentsOf: paths.costURL)).flatMap { try? PetJSON.decoder().decode(CostState.self, from: $0) }
        series = saved?.series ?? []
        lastRefresh = saved?.lastRefresh
    }

    public func setOnUpdate(_ f: @escaping @Sendable ([CostSeries]) async -> Void) { onUpdate = f }

    public func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                let wait = PetConfig.load(paths: self.paths, createIfMissing: false).0.costRefreshSeconds
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    /// A failed series keeps its last good days (state stays `error`, with the reason). Returns nil if busy.
    @discardableResult
    public func refresh() async -> [CostSeries]? {
        guard !isRefreshing else { return nil }
        isRefreshing = true
        defer { isRefreshing = false }
        let (cfg, _) = PetConfig.load(paths: paths, createIfMissing: false)
        let now = clock()
        let began = Date()
        let fresh = await fetcher.fetchAll(cfg, now: now)
        lastScanSeconds = Date().timeIntervalSince(began)
        let previous = Dictionary(series.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        series = fresh.map { s in
            guard s.state == .error, let old = previous[s.id], !old.days.isEmpty else { return s }
            var kept = s
            kept.days = old.days
            kept.fetchedAt = old.fetchedAt
            return kept
        }
        lastRefresh = now
        try? AtomicFile.write(PetJSON.encoder(pretty: true).encode(CostState(series: series, lastRefresh: now)), to: paths.costURL)
        await onUpdate?(series)
        return series
    }
}
