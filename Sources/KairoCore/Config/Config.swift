import Foundation

public struct ProviderSpec: Codable, Sendable, Hashable {
    public var id: String
    public var allAccounts: Bool
    public var enabled: Bool
    /// v1.5: the provider has one local login and CodexBar sends no identity for it (Antigravity). Exactly one
    /// unidentified account in a run is then accountId "default", so it gets stable alert keys and alerts.
    public var singleAccount: Bool

    public init(id: String, allAccounts: Bool = false, enabled: Bool = true, singleAccount: Bool = false) {
        self.id = id
        self.allAccounts = allAccounts
        self.enabled = enabled
        self.singleAccount = singleAccount
    }

    enum CodingKeys: String, CodingKey { case id, allAccounts, enabled, singleAccount }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        allAccounts = try c.decodeIfPresent(Bool.self, forKey: .allAccounts) ?? false
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        singleAccount = try c.decodeIfPresent(Bool.self, forKey: .singleAccount) ?? false
    }
}

/// v1.6 `pomodoro` block: minutes per phase.
public struct PomodoroConfig: Codable, Sendable, Equatable {
    public var work: Int = 25
    public var rest: Int = 5
    public init(work: Int = 25, rest: Int = 5) { self.work = work; self.rest = rest }
    enum CodingKeys: String, CodingKey { case work, rest = "break" }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        work = min(Pomodoro.workRange.upperBound, max(Pomodoro.workRange.lowerBound, try c.decodeIfPresent(Int.self, forKey: .work) ?? 25))
        rest = min(Pomodoro.breakRange.upperBound, max(Pomodoro.breakRange.lowerBound, try c.decodeIfPresent(Int.self, forKey: .rest) ?? 5))
    }
}

/// v1.6 `calendar` block.
public struct CalendarConfig: Codable, Sendable, Equatable {
    public var enabled: Bool = true
    /// Minutes before start; 1...240, unique, at most 5. Default [15, 5].
    public var reminderMinutes: [Int] = [15, 5]
    public init(enabled: Bool = true, reminderMinutes: [Int] = [15, 5]) { self.enabled = enabled; self.reminderMinutes = reminderMinutes }
    enum CodingKeys: String, CodingKey { case enabled, reminderMinutes }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        var seen = Set<Int>()
        let mins = (try c.decodeIfPresent([Int].self, forKey: .reminderMinutes) ?? [15, 5])
            .filter { (1...240).contains($0) && seen.insert($0).inserted }
        reminderMinutes = Array(mins.sorted(by: >).prefix(5))
    }
}

/// v1.6 `idle` block: minutes without activity before the pet sleeps (UI lane).
public struct IdleConfig: Codable, Sendable, Equatable {
    public var minutes: Int = 10
    public init(minutes: Int = 10) { self.minutes = minutes }
    enum CodingKeys: String, CodingKey { case minutes }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        minutes = min(240, max(1, try c.decodeIfPresent(Int.self, forKey: .minutes) ?? 10))
    }
}

/// v1.8: `history.refreshMinutes`: how often `codexbar cost` runs. Default 60 (one 30-day Claude scan measured
/// 4.7 s on Sunny's Mac, over the 2 s budget for a 15-minute cadence), minimum 5, maximum 1440.
public struct HistoryConfig: Codable, Sendable, Equatable {
    public var refreshMinutes: Int = 60
    public init(refreshMinutes: Int = 60) { self.refreshMinutes = refreshMinutes }
    enum CodingKeys: String, CodingKey { case refreshMinutes }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        refreshMinutes = min(1440, max(5, try c.decodeIfPresent(Int.self, forKey: .refreshMinutes) ?? 60))
    }
}

/// config.json (CONTRACTS.md section 6). Every key optional.
public struct PetConfig: Codable, Sendable, Equatable {
    public var threshold: Double
    public var refreshSeconds: Double
    public var fetchTimeoutSeconds: Double
    public var maxReadingAgeSeconds: Double
    public var labels: [String: String]
    public var providers: [ProviderSpec]
    /// macOS system sound name for high-priority events ("Glass", "Ping", ...) or "none". nil: UI default.
    public var alertSound: String?
    /// v0.2.2: per-notification sounds and volume. See `SoundsConfig`.
    public var sounds = SoundsConfig()
    /// v1.4: Claude Code config dirs to read cost history from. nil: ~/.claude plus every ~/.claude-* with projects/.
    public var claudeConfigDirs: [String]?
    /// v1.7: absolute path to the codexbar CLI. Optional; otherwise PATH, then the Homebrew locations.
    public var codexbarPath: String?
    /// `codexbar cost` refresh interval in seconds. v1.8: from `history.refreshMinutes` (default 60 min); the v1.4 key
    /// `costRefreshSeconds` still wins when set (minimum 300).
    public var costRefreshSeconds: Double = 3600
    /// Days of history per series. v1.8 default 30 (was 7), 1...31.
    public var costDays: Int = 30
    /// v1.8.
    public var history = HistoryConfig()
    /// v1.4: per `codexbar cost` invocation. Default 120 s (a cold log scan is slow), 10...300.
    public var costTimeoutSeconds: Double = 120
    /// v1.6.
    public var pomodoro = PomodoroConfig()
    public var calendar = CalendarConfig()
    public var idle = IdleConfig()

    public static let defaultProviders: [ProviderSpec] = [
        .init(id: "claude", allAccounts: true),
        .init(id: "codex", allAccounts: true),
        .init(id: "grok", allAccounts: true),
        .init(id: "antigravity", singleAccount: true),
        // v1.5: off by default. Re-enable with "enabled": true in config.json.
        .init(id: "cursor", allAccounts: true, enabled: false),
        .init(id: "gemini", enabled: false),
        .init(id: "devin", enabled: false),
    ]

    public init(threshold: Double = 90, refreshSeconds: Double = 300, fetchTimeoutSeconds: Double = 20,
                maxReadingAgeSeconds: Double = 900, labels: [String: String] = [:],
                providers: [ProviderSpec] = PetConfig.defaultProviders) {
        self.threshold = threshold
        self.refreshSeconds = refreshSeconds
        self.fetchTimeoutSeconds = fetchTimeoutSeconds
        self.maxReadingAgeSeconds = maxReadingAgeSeconds
        self.labels = labels
        self.providers = providers
    }

    enum CodingKeys: String, CodingKey {
        case threshold, refreshSeconds, fetchTimeoutSeconds, maxReadingAgeSeconds, labels, providers, alertSound
        case claudeConfigDirs, costRefreshSeconds, costDays, costTimeoutSeconds, codexbarPath
        case pomodoro, calendar, idle, history, sounds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PetConfig()
        threshold = min(100, max(1, try c.decodeIfPresent(Double.self, forKey: .threshold) ?? d.threshold))
        refreshSeconds = max(30, try c.decodeIfPresent(Double.self, forKey: .refreshSeconds) ?? d.refreshSeconds)
        // 20 s is the spec's per-fetch limit: lower is allowed, higher is capped.
        fetchTimeoutSeconds = min(20, max(1, try c.decodeIfPresent(Double.self, forKey: .fetchTimeoutSeconds) ?? d.fetchTimeoutSeconds))
        maxReadingAgeSeconds = try c.decodeIfPresent(Double.self, forKey: .maxReadingAgeSeconds) ?? d.maxReadingAgeSeconds
        labels = try c.decodeIfPresent([String: String].self, forKey: .labels) ?? d.labels
        alertSound = try c.decodeIfPresent(String.self, forKey: .alertSound)
        sounds = (try? c.decodeIfPresent(SoundsConfig.self, forKey: .sounds)) ?? SoundsConfig()
        claudeConfigDirs = try c.decodeIfPresent([String].self, forKey: .claudeConfigDirs)
        codexbarPath = try c.decodeIfPresent(String.self, forKey: .codexbarPath)
        history = try c.decodeIfPresent(HistoryConfig.self, forKey: .history) ?? HistoryConfig()
        if let legacy = try c.decodeIfPresent(Double.self, forKey: .costRefreshSeconds) {
            costRefreshSeconds = max(300, legacy)
        } else {
            costRefreshSeconds = Double(history.refreshMinutes) * 60
        }
        costDays = min(31, max(1, try c.decodeIfPresent(Int.self, forKey: .costDays) ?? 30))
        costTimeoutSeconds = min(300, max(10, try c.decodeIfPresent(Double.self, forKey: .costTimeoutSeconds) ?? 120))
        pomodoro = try c.decodeIfPresent(PomodoroConfig.self, forKey: .pomodoro) ?? PomodoroConfig()
        calendar = try c.decodeIfPresent(CalendarConfig.self, forKey: .calendar) ?? CalendarConfig()
        idle = try c.decodeIfPresent(IdleConfig.self, forKey: .idle) ?? IdleConfig()
        // Duplicate provider ids: first one wins.
        var seen = Set<String>()
        providers = (try c.decodeIfPresent([ProviderSpec].self, forKey: .providers) ?? d.providers)
            .filter { seen.insert($0.id.lowercased()).inserted }
    }

    public var enabledProviders: [ProviderSpec] { providers.filter(\.enabled) }

    /// Case-insensitive label lookup by email.
    public func label(forEmail email: String?) -> String? {
        guard let email = email?.lowercased() else { return nil }
        return labels.first { $0.key.lowercased() == email }?.value
    }

    /// Loads config.json. Missing: writes the default (the app never overwrites an existing file).
    /// Broken: defaults plus the parse error.
    public static func load(paths: PetPaths, createIfMissing: Bool = true) -> (PetConfig, String?) {
        let url = paths.configURL
        guard let data = try? Data(contentsOf: url) else {
            let def = PetConfig()
            if createIfMissing, !FileManager.default.fileExists(atPath: url.path) {
                try? paths.ensureDirectory()
                try? AtomicFile.write(PetJSON.encoder(pretty: true).encode(def), to: url)
            }
            return (def, nil)
        }
        do {
            return (try JSONDecoder().decode(PetConfig.self, from: data), nil)
        } catch {
            return (PetConfig(), "config.json is invalid, using defaults")
        }
    }
}

public struct PetPaths: Sendable {
    public var root: URL

    public init(root: URL) { self.root = root }

    /// `KAIRO_HOME` (or, for one release, `AGENTPET_HOME`) if set, else ~/Library/Application Support/Kairo.
    public static func `default`(environment: [String: String] = ProcessInfo.processInfo.environment) -> PetPaths {
        if let home = KairoEnv.value("HOME", in: environment) {
            return PetPaths(root: URL(fileURLWithPath: home, isDirectory: true))
        }
        return PetPaths(root: applicationSupport.appendingPathComponent("Kairo", isDirectory: true))
    }

    /// v0.1.2 rename: where AgentPet kept its data (~/Library/Application Support/AgentPet). Read only, for the
    /// one-time migration and the CLI's fallback socket. Never written or deleted.
    public static var legacy: PetPaths {
        PetPaths(root: applicationSupport.appendingPathComponent("AgentPet", isDirectory: true))
    }

    static var applicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    /// v0.1.2: `kairo.sock`. AgentPet used `pet.sock` (see `legacySocketURL`).
    public var socketURL: URL { root.appendingPathComponent("kairo.sock") }
    /// AgentPet's socket name, for the CLI's one-shot fallback while an old AgentPet still runs.
    public var legacySocketURL: URL { root.appendingPathComponent("pet.sock") }
    public var configURL: URL { root.appendingPathComponent("config.json") }
    public var stateURL: URL { root.appendingPathComponent("state.json") }
    public var logURL: URL { root.appendingPathComponent("logs/kairo.log") }
    public var costURL: URL { root.appendingPathComponent("cost.json") }
    public var pomodoroURL: URL { root.appendingPathComponent("pomodoro.json") }
    /// v0.2.3: finished and stopped focus blocks (the Pomodoro tab's log and chart).
    public var pomodoroLogURL: URL { root.appendingPathComponent("pomodoro-log.json") }
    public var calendarURL: URL { root.appendingPathComponent("calendar.json") }

    public func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }
}

/// v0.1.2 rename: environment variables are `KAIRO_<NAME>`; the old `AGENTPET_<NAME>` still works for one release.
public enum KairoEnv {
    public static func value(_ name: String, in environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        for key in ["KAIRO_\(name)", "AGENTPET_\(name)"] {
            if let v = environment[key], !v.isEmpty { return v }
        }
        return nil
    }
}

/// config.json "sounds" (v0.2.2). Every key optional:
///
///     "sounds": {
///       "volume": 0.35,                       // 0...1 for every Kairo sound (default 1)
///       "high": "~/Sounds/big.wav",           // by priority: high, normal, low
///       "normal": "Pop",                      // a file path or a macOS system sound name, or "none"
///       "click": "~/Sounds/click.wav",        // clicking the pet
///       "usage.alert": "Glass"                // by event type (wins over priority)
///     }
///
/// Without an entry, high-priority events play `alertSound` and the others stay silent (as before).
public struct SoundsConfig: Codable, Sendable, Equatable {
    public var volume: Double = 1
    /// Key (event type, priority, or "click") to sound (file path, system sound name, or "none").
    public var clips: [String: String] = [:]

    public init(volume: Double = 1, clips: [String: String] = [:]) {
        self.volume = min(1, max(0, volume))
        self.clips = clips
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        for key in c.allKeys {
            if key.stringValue == "volume" {
                volume = min(1, max(0, (try? c.decode(Double.self, forKey: key)) ?? 1))
            } else if let value = try? c.decode(String.self, forKey: key) {
                clips[key.stringValue] = value
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(volume, forKey: Key(stringValue: "volume"))
        for (k, v) in clips { try c.encode(v, forKey: Key(stringValue: k)) }
    }
}
