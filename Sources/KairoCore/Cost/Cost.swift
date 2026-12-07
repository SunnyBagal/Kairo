import Foundation

/// CONTRACTS.md v1.4 section 3b. One provider (optionally one account) x one day, from `codexbar cost`.
public struct DailyUsage: Codable, Sendable, Hashable {
    public var provider: String
    /// Account email when the series is attributed to one account; nil for a combined or unattributed series.
    public var accountId: String?
    /// YYYY-MM-DD as CodexBar reports it (local day).
    public var date: String
    public var totalTokens: Int
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheReadTokens: Int
    public var cacheCreationTokens: Int
    /// List-price estimate in USD. nil when CodexBar could not price that day: show it as tokens only, never $0.
    public var costUSD: Double?
    /// v1.5: `priced` (every model priced, or a day without usage), `partial` (some models unpriced: `costUSD` is a
    /// lower bound), `unpriced` (tokens but no price; `costUSD` null).
    public var pricing: Pricing = .priced
    /// v1.8: per-model split of the day from CodexBar's `modelBreakdowns` (name, tokens, cost or nil if unpriced).
    /// Empty when CodexBar sends none. Used for the panel's "Top model".
    public var models: [ModelUsage] = []

    public enum Pricing: String, Codable, Sendable { case priced, partial, unpriced }

    public struct ModelUsage: Codable, Sendable, Hashable {
        public var name: String
        public var totalTokens: Int
        public var costUSD: Double?
        public init(name: String, totalTokens: Int, costUSD: Double?) {
            self.name = name; self.totalTokens = totalTokens; self.costUSD = costUSD
        }
    }

    public init(provider: String, accountId: String?, date: String, totalTokens: Int = 0, inputTokens: Int = 0,
                outputTokens: Int = 0, cacheReadTokens: Int = 0, cacheCreationTokens: Int = 0, costUSD: Double? = 0) {
        self.provider = provider
        self.accountId = accountId
        self.date = date
        self.totalTokens = totalTokens
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheCreationTokens = cacheCreationTokens
        self.costUSD = costUSD
    }

    enum CodingKeys: String, CodingKey {
        case provider, accountId, date, totalTokens, inputTokens, outputTokens, cacheReadTokens, cacheCreationTokens, costUSD, pricing
        case models
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decode(String.self, forKey: .provider)
        accountId = try c.decodeIfPresent(String.self, forKey: .accountId)
        date = try c.decode(String.self, forKey: .date)
        totalTokens = try c.decode(Int.self, forKey: .totalTokens)
        inputTokens = try c.decode(Int.self, forKey: .inputTokens)
        outputTokens = try c.decode(Int.self, forKey: .outputTokens)
        cacheReadTokens = try c.decode(Int.self, forKey: .cacheReadTokens)
        cacheCreationTokens = try c.decode(Int.self, forKey: .cacheCreationTokens)
        costUSD = try c.decodeIfPresent(Double.self, forKey: .costUSD)
        pricing = try c.decodeIfPresent(Pricing.self, forKey: .pricing) ?? (costUSD == nil && totalTokens > 0 ? .unpriced : .priced)
        models = (try? c.decodeIfPresent([ModelUsage].self, forKey: .models)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(provider, forKey: .provider)
        try c.encode(accountId, forKey: .accountId)
        try c.encode(date, forKey: .date)
        try c.encode(totalTokens, forKey: .totalTokens)
        try c.encode(inputTokens, forKey: .inputTokens)
        try c.encode(outputTokens, forKey: .outputTokens)
        try c.encode(cacheReadTokens, forKey: .cacheReadTokens)
        try c.encode(cacheCreationTokens, forKey: .cacheCreationTokens)
        try c.encode(costUSD, forKey: .costUSD)
        try c.encode(pricing, forKey: .pricing)
        try c.encode(models, forKey: .models)
    }

    /// Same model name: tokens add up, costs add up (nil only if every part is unpriced).
    static func mergeModels(_ list: [ModelUsage]) -> [ModelUsage] {
        var order: [String] = []
        var by: [String: ModelUsage] = [:]
        for m in list {
            if var cur = by[m.name] {
                cur.totalTokens += m.totalTokens
                cur.costUSD = (cur.costUSD == nil && m.costUSD == nil) ? nil : (cur.costUSD ?? 0) + (m.costUSD ?? 0)
                by[m.name] = cur
            } else {
                order.append(m.name)
                by[m.name] = m
            }
        }
        return order.compactMap { by[$0] }
    }

    static func + (a: DailyUsage, b: DailyUsage) -> DailyUsage {
        var r = a
        r.totalTokens += b.totalTokens
        r.inputTokens += b.inputTokens
        r.outputTokens += b.outputTokens
        r.cacheReadTokens += b.cacheReadTokens
        r.cacheCreationTokens += b.cacheCreationTokens
        r.costUSD = (a.costUSD == nil && b.costUSD == nil) ? nil : (a.costUSD ?? 0) + (b.costUSD ?? 0)
        r.models = mergeModels(a.models + b.models)
        let aUsed = a.totalTokens > 0, bUsed = b.totalTokens > 0
        if a.pricing == .partial || b.pricing == .partial || (aUsed && bUsed && a.pricing != b.pricing)
            || (aUsed && a.pricing == .unpriced && r.costUSD != nil) || (bUsed && b.pricing == .unpriced && r.costUSD != nil) {
            r.pricing = .partial
        } else if r.costUSD == nil && r.totalTokens > 0 {
            r.pricing = .unpriced
        } else {
            r.pricing = .priced
        }
        return r
    }
}

/// One chart's worth of data for the panel.
public struct CostSeries: Codable, Sendable, Hashable, Identifiable {
    public enum State: String, Codable, Sendable {
        /// `days` holds the last N days (zero-filled).
        case ok
        /// The provider has no local cost history (Grok). Not an error, not an empty chart: show "no history".
        case noHistory
        /// The run failed; `days` holds the last good series if there is one, `errorMessage` says why.
        case error
    }

    public enum Attribution: String, Codable, Sendable {
        /// Logs come from config dirs that all belong to `accountId`.
        case account
        /// One series for the provider; logs cannot be split by account (shared dir, or the provider has one log).
        case combined
        /// A config dir whose logged-in account could not be read. Not merged into any account.
        case unattributed
    }

    public var provider: String
    public var accountId: String?
    public var label: String
    public var state: State
    public var attribution: Attribution
    public var days: [DailyUsage]
    public var fetchedAt: Date?
    public var errorMessage: String?
    /// Config dir names the series was read from (e.g. ".claude", ".claude-b"). Claude only.
    public var sources: [String]

    public var id: String { "\(provider)|\(accountId ?? attribution.rawValue)|\(sources.joined(separator: ","))" }
    public var totalCostUSD: Double? {
        let priced = days.compactMap(\.costUSD)
        return priced.isEmpty ? nil : priced.reduce(0, +)
    }
    public var totalTokens: Int { days.reduce(0) { $0 + $1.totalTokens } }
    /// v1.5: some days with usage are unpriced or partly priced, so `totalCostUSD` is a lower bound (or nil).
    public var costIsPartial: Bool { days.contains { $0.totalTokens > 0 && $0.pricing != .priced } }

    public init(provider: String, accountId: String?, label: String, state: State, attribution: Attribution,
                days: [DailyUsage] = [], fetchedAt: Date? = nil, errorMessage: String? = nil, sources: [String] = []) {
        self.provider = provider
        self.accountId = accountId
        self.label = label
        self.state = state
        self.attribution = attribution
        self.days = days
        self.fetchedAt = fetchedAt
        self.errorMessage = errorMessage
        self.sources = sources
    }

    enum CodingKeys: String, CodingKey {
        case provider, accountId, label, state, attribution, days, fetchedAt, errorMessage, sources, totalCostUSD, totalTokens
        case costIsPartial
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decode(String.self, forKey: .provider)
        accountId = try c.decodeIfPresent(String.self, forKey: .accountId)
        label = try c.decode(String.self, forKey: .label)
        state = try c.decode(State.self, forKey: .state)
        attribution = try c.decode(Attribution.self, forKey: .attribution)
        days = try c.decodeIfPresent([DailyUsage].self, forKey: .days) ?? []
        fetchedAt = try c.decodeIfPresent(Date.self, forKey: .fetchedAt)
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        sources = try c.decodeIfPresent([String].self, forKey: .sources) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(provider, forKey: .provider)
        try c.encode(accountId, forKey: .accountId)
        try c.encode(label, forKey: .label)
        try c.encode(state, forKey: .state)
        try c.encode(attribution, forKey: .attribution)
        try c.encode(days, forKey: .days)
        try c.encode(fetchedAt, forKey: .fetchedAt)
        try c.encode(errorMessage, forKey: .errorMessage)
        try c.encode(sources, forKey: .sources)
        try c.encode(totalCostUSD, forKey: .totalCostUSD)
        try c.encode(totalTokens, forKey: .totalTokens)
        try c.encode(costIsPartial, forKey: .costIsPartial)
    }
}

/// Parses `codexbar cost --format json --provider <p> --days N` output.
public enum CostParser {
    public struct Parsed: Sendable, Equatable {
        public var days: [DailyUsage]
        public var error: String?
        /// v1.5: CodexBar found no local history at all (`historyCoverageIsEstablished: false`, empty `daily`),
        /// e.g. Antigravity never used or not logged in. Shown as "no history", not as a week of zeros.
        public var noHistory: Bool = false
    }

    static let datePattern = "^[0-9]{4}-[0-9]{2}-[0-9]{2}$"

    public static func parse(_ data: Data, provider: String, accountId: String?) -> Parsed {
        guard !data.isEmpty, let json = try? JSONSerialization.jsonObject(with: data) else {
            return Parsed(days: [], error: "no output from codexbar cost")
        }
        let entries: [[String: Any]] = (json as? [[String: Any]]) ?? ((json as? [String: Any]).map { [$0] } ?? [])
        guard !entries.isEmpty else { return Parsed(days: [], error: "unexpected codexbar cost output") }
        // Prefer the entry for this provider; CodexBar's "unsupported" error comes back as provider "cli".
        let entry = entries.first { ($0["provider"] as? String)?.lowercased() == provider } ?? entries[0]
        if let err = entry["error"] as? [String: Any] {
            let msg = (err["message"] as? String).map(Redact.message) ?? "codexbar cost failed"
            return Parsed(days: [], error: msg)
        }
        if let cur = entry["currencyCode"] as? String, cur.uppercased() != "USD" {
            return Parsed(days: [], error: "unsupported currency \(Redact.message(cur))")
        }
        guard let daily = entry["daily"] as? [[String: Any]] else {
            return Parsed(days: [], error: "codexbar cost output has no daily list")
        }
        if daily.isEmpty, (entry["historyCoverageIsEstablished"] as? Bool) == false {
            return Parsed(days: [], error: nil, noHistory: true)
        }
        var byDate: [String: DailyUsage] = [:]
        for d in daily {
            guard let date = d["date"] as? String, date.range(of: datePattern, options: .regularExpression) != nil else { continue }
            // JSON numbers only: no numeric strings, no booleans.
            func num(_ any: Any?) -> Double? { any is String ? nil : CodexBarParser.number(any) }
            func int(_ key: String) -> Int {
                guard let v = num(d[key]), v >= 0, v < 1e15 else { return 0 }
                return Int(v)
            }
            var cost = num(d["totalCost"] ?? d["costUSD"]).flatMap { $0 >= 0 && $0 < 1e9 ? $0 : nil }
            let input = int("inputTokens"), output = int("outputTokens")
            let read = int("cacheReadTokens"), create = int("cacheCreationTokens")
            var total = int("totalTokens")
            if total == 0 { total = input + output + read + create }
            // Unknown models stay unpriced (Antigravity): a model without a cost, or an unpriced count, makes the
            // day partial; no priced model at all (or $0 with tokens) makes it unpriced, never $0.
            let models = (d["modelBreakdowns"] as? [[String: Any]]) ?? []
            let unpricedModels = models.filter { m in num(m["cost"]) == nil && (num(m["totalTokens"]) ?? 1) > 0 }.count
            let unpricedCount = (num(d["unpricedRequestCount"]) ?? 0) + (num((d["coverage"] as? [String: Any])?["unpriced"]) ?? 0)
            var pricing = DailyUsage.Pricing.priced
            if total > 0 {
                if cost == nil || (cost == 0 && (unpricedModels > 0 || unpricedCount > 0 || !models.isEmpty && models.allSatisfy { num($0["cost"]) == nil })) {
                    cost = nil
                    pricing = .unpriced
                } else if unpricedModels > 0 || unpricedCount > 0 {
                    pricing = .partial
                }
            }
            var row = DailyUsage(provider: provider, accountId: accountId, date: date, totalTokens: total,
                                 inputTokens: input, outputTokens: output, cacheReadTokens: read,
                                 cacheCreationTokens: create, costUSD: cost)
            row.pricing = pricing
            row.models = DailyUsage.mergeModels(models.compactMap { m in
                guard let name = CodexBarParser.validTitle(m["modelName"]) else { return nil }
                let t = num(m["totalTokens"]).map { $0 >= 0 && $0 < 1e15 ? Int($0) : 0 } ?? 0
                return DailyUsage.ModelUsage(name: name, totalTokens: t, costUSD: num(m["cost"]).flatMap { $0 >= 0 && $0 < 1e9 ? $0 : nil })
            })
            byDate[date] = byDate[date].map { $0 + row } ?? row
        }
        return Parsed(days: byDate.values.sorted { $0.date < $1.date }, error: nil)
    }

    /// Last `count` local days ending `today`, zero-filled; days CodexBar reported outside that range are kept.
    public static func fill(_ days: [DailyUsage], provider: String, accountId: String?, count: Int,
                            today: Date, calendar: Calendar = .current) -> [DailyUsage] {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        var byDate = Dictionary(days.map { ($0.date, $0) }, uniquingKeysWith: +)
        for i in 0..<max(0, count) {
            guard let d = calendar.date(byAdding: .day, value: -i, to: today) else { continue }
            let key = f.string(from: d)
            if byDate[key] == nil { byDate[key] = DailyUsage(provider: provider, accountId: accountId, date: key) }
        }
        return byDate.values.sorted { $0.date < $1.date }
    }

    /// Sums several series (one per config dir) day by day.
    public static func sum(_ lists: [[DailyUsage]], provider: String, accountId: String?) -> [DailyUsage] {
        var byDate: [String: DailyUsage] = [:]
        for list in lists {
            for var d in list {
                d.provider = provider
                d.accountId = accountId
                byDate[d.date] = byDate[d.date].map { $0 + d } ?? d
            }
        }
        return byDate.values.sorted { $0.date < $1.date }
    }
}

/// A Claude Code config dir and the account logged in there (read-only: one field of its .claude.json).
public struct ClaudeConfigDir: Sendable, Hashable {
    public var path: String
    public var accountEmail: String?

    public init(path: String, accountEmail: String?) {
        self.path = path
        self.accountEmail = accountEmail
    }

    public var name: String { (path as NSString).lastPathComponent }

    /// Where to look for Claude config dirs. `KAIRO_CLAUDE_HOME` if set; nil (no discovery) when `KAIRO_HOME`
    /// is set without it, so dev and test runs never read the real logins; else the real home.
    public static func discoveryHome(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let h = KairoEnv.value("CLAUDE_HOME", in: environment) { return h }
        if KairoEnv.value("HOME", in: environment) != nil { return nil }
        return NSHomeDirectory()
    }

    /// `discover` with the dev/test guard: configured dirs are always used; auto-discovery needs a discovery home.
    public static func discover(configured: [String]?, environment: [String: String] = ProcessInfo.processInfo.environment) -> [ClaudeConfigDir] {
        if let configured, !configured.isEmpty {
            return discover(home: discoveryHome(environment: environment) ?? NSHomeDirectory(), configured: configured)
        }
        guard let home = discoveryHome(environment: environment) else { return [] }
        return discover(home: home)
    }

    /// `configured` (config.json `claudeConfigDirs`) wins; otherwise ~/.claude plus every ~/.claude-* dir that
    /// has a projects/ folder (where Claude Code writes the logs `codexbar cost` reads).
    public static func discover(home: String, configured: [String]? = nil) -> [ClaudeConfigDir] {
        let fm = FileManager.default
        var dirs: [String] = []
        if let configured, !configured.isEmpty {
            dirs = configured.map { ($0 as NSString).expandingTildeInPath }
        } else {
            let names = ((try? fm.contentsOfDirectory(atPath: home)) ?? []).filter { $0 == ".claude" || $0.hasPrefix(".claude-") }
            for n in names.sorted() {
                var isDir: ObjCBool = false
                let p = "\(home)/\(n)"
                if fm.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue,
                   fm.fileExists(atPath: "\(p)/projects") {
                    dirs.append(p)
                }
            }
        }
        return dirs.map { ClaudeConfigDir(path: $0, accountEmail: accountEmail(dir: $0, home: home)) }
    }

    /// ~/.claude's account is in ~/.claude.json; a CLAUDE_CONFIG_DIR's is in <dir>/.claude.json.
    static func accountEmail(dir: String, home: String) -> String? {
        let std = (home as NSString).appendingPathComponent(".claude")
        let file = (dir as NSString).standardizingPath == (std as NSString).standardizingPath
            ? (home as NSString).appendingPathComponent(".claude.json")
            : (dir as NSString).appendingPathComponent(".claude.json")
        guard let data = FileManager.default.contents(atPath: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = json["oauthAccount"] as? [String: Any] else { return nil }
        return CodexBarParser.validEmail(account["emailAddress"] as? String)
    }

    /// Groups dirs into series. One dir: one combined series. Several dirs: one series per account; dirs whose
    /// account is unknown stay separate and unattributed. Never guesses.
    public static func plan(_ dirs: [ClaudeConfigDir]) -> [(accountId: String?, attribution: CostSeries.Attribution, dirs: [ClaudeConfigDir])] {
        guard dirs.count > 1 else { return [(nil, .combined, dirs)] }
        var byAccount: [String: [ClaudeConfigDir]] = [:]
        var unknown: [ClaudeConfigDir] = []
        for d in dirs {
            if let e = d.accountEmail { byAccount[e, default: []].append(d) } else { unknown.append(d) }
        }
        var out: [(String?, CostSeries.Attribution, [ClaudeConfigDir])] = byAccount.keys.sorted().map { ($0, .account, byAccount[$0]!) }
        out += unknown.map { (nil, .unattributed, [$0]) }
        return out
    }
}
