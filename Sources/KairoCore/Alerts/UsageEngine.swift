import Foundation

/// One crossing of the threshold by one account window.
public struct Crossing: Sendable, Hashable {
    public var key: String
    public var reading: UsageReading
    public var message: String
}

/// Pure core of Phase 1 (CONTRACTS.md section 3): merges fetch results, decides freshness, labels
/// accounts, fires alerts, builds panel readings, and returns the next persisted state.
/// No I/O and no clock: `now` is passed in.
public enum UsageEngine {
    public struct Output: Sendable {
        public var readings: [UsageReading]
        public var state: PetState
        public var crossings: [Crossing]
        /// ONE event for all crossings of this refresh, or nil.
        public var alertEvent: PetEvent?
    }

    /// Panel badge for data that went stale, typically because a token expired inside the read-only sandbox
    /// and only the CodexBar app can refresh it (Phase 2 decision 4).
    public static let staleOpenCodexBar = "stale, open CodexBar"

    /// Error text for a stale row: auth-looking errors become "stale, open CodexBar: <error>".
    static func staleReason(_ error: String?) -> String? {
        guard let error else { return nil }
        let e = error.lowercased()
        let auth = ["expired", "unauthorized", "401", "403", "token", "sign in", "log in", "login", "session", "credential", "auth"]
        return auth.contains(where: e.contains) ? "\(staleOpenCodexBar): \(error)" : error
    }

    /// No-reset windows re-arm only after a fresh reading below threshold minus this margin.
    public static let rearmMargin: Double = 10

    // MARK: keys, messages, labels

    public static func alertKey(provider: String, accountId: String, windowKind: String, resetsAt: Date?) -> String {
        "\(provider)|\(accountId)|\(windowKind)|\(resetsAt.map(ISO8601.minute) ?? "none")"
    }

    public static func message(label: String, usedPercent: Double, windowKind: String, windowLabel: String? = nil) -> String {
        // Plain kinds keep the v1 wording ("5-hour", "weekly"); grouped windows name their group ("Gemini 5-hour").
        let name = windowKind.contains("-") && !windowKind.hasSuffix("-primary") && !windowKind.hasSuffix("-secondary")
            && !windowKind.hasSuffix("-tertiary") ? (windowLabel ?? WindowKind.humanName(windowKind)) : WindowKind.humanName(windowKind)
        return "\(label) has used \(Int(usedPercent.rounded(.down)))% of its \(name) limit"
    }

    /// "<Provider> <Label>" if config maps the email, else "<Provider>"; duplicates get " (<local part>)".
    public static func labels(for accounts: [(provider: String, accountId: String, email: String?)], config: PetConfig) -> [String: String] {
        var base: [String: String] = [:]
        for a in accounts {
            let p = ProviderNames.display(a.provider)
            let email = a.email ?? (a.accountId.contains("@") ? a.accountId : nil)
            base["\(a.provider)|\(a.accountId)"] = config.label(forEmail: email).map { "\(p) \($0)" } ?? p
        }
        var counts: [String: Int] = [:]
        for name in base.values { counts[name, default: 0] += 1 }
        var out: [String: String] = [:]
        for (key, name) in base {
            if counts[name]! > 1 {
                let id = String(key.split(separator: "|", maxSplits: 1).last ?? "")
                let local = id.split(separator: "@").first.map(String.init) ?? id
                out[key] = "\(name) (\(local))"
            } else {
                out[key] = name
            }
        }
        return out
    }

    // MARK: merge

    struct MergedWindow {
        var kind: String
        var usedPercent: Double
        var resetsAt: Date?
        var fresh: Bool
        var updatedAt: Date?
        var slot: String? = nil
        var title: String? = nil
        var group: String? = nil
    }

    struct MergedAccount {
        var provider: String
        var accountId: String
        var email: String?
        var windows: [String: MergedWindow] = [:]
        var billing: String?
        var billingFresh = false
        var updatedAt: Date?
        var anyFresh = false
        var plan: String?
        var key: String { "\(provider)|\(accountId)" }
    }

    /// Positive evidence only: successful invocation, not cached, an updatedAt that is present, not more
    /// than 5 min in the future and not older than maxAge, and any reported age within maxAge.
    static func isFresh(_ a: RawAccount, result: FetchResult, now: Date, maxAge: TimeInterval) -> Bool {
        guard result.succeeded, !a.cached, let u = a.updatedAt else { return false }
        let age = now.timeIntervalSince(u)
        guard age >= -300, age <= maxAge else { return false }
        if let reported = a.ageSeconds, reported > maxAge { return false }
        return now.timeIntervalSince(result.fetchedAt) <= maxAge
    }

    /// Fresh beats stale; then newer updatedAt; then higher percent.
    static func better(_ a: MergedWindow, than b: MergedWindow) -> Bool {
        if a.fresh != b.fresh { return a.fresh }
        let au = a.updatedAt ?? .distantPast, bu = b.updatedAt ?? .distantPast
        if au != bu { return au > bu }
        return a.usedPercent > b.usedPercent
    }

    /// Same account seen through several invocations becomes one account.
    static func merge(_ results: [FetchResult], now: Date, maxAge: TimeInterval) -> [String: MergedAccount] {
        var out: [String: MergedAccount] = [:]
        for result in results {
            for a in result.accounts {
                let fresh = isFresh(a, result: result, now: now, maxAge: maxAge)
                let key = "\(a.provider)|\(a.accountId)"
                var m = out[key] ?? MergedAccount(provider: a.provider, accountId: a.accountId, email: a.email)
                m.email = m.email ?? a.email
                if let p = a.plan, m.plan == nil || fresh { m.plan = p }
                m.anyFresh = m.anyFresh || fresh
                if let u = a.updatedAt, m.updatedAt.map({ u > $0 }) ?? true { m.updatedAt = u }
                if let b = a.billingDetail, m.billing == nil || (fresh && !m.billingFresh) {
                    m.billing = b
                    m.billingFresh = fresh
                }
                for w in a.windows {
                    let cand = MergedWindow(kind: w.kind, usedPercent: w.usedPercent, resetsAt: w.resetsAt, fresh: fresh, updatedAt: a.updatedAt, slot: w.slot, title: w.title, group: w.group)
                    if let cur = m.windows[w.kind], !better(cand, than: cur) { continue }
                    m.windows[w.kind] = cand
                }
                out[key] = m
            }
        }
        return out
    }

    // MARK: run

    /// Learns org -> email aliases and rewrites org-only accounts to their email identity.
    static func applyAliases(_ results: [FetchResult], known: [String: String]) -> ([FetchResult], [String: String]) {
        var aliases = known
        for r in results {
            for a in r.accounts {
                if let email = a.email, let org = a.orgId { aliases["\(a.provider)|org:\(org)"] = email }
            }
        }
        let rewritten = results.map { r -> FetchResult in
            var r = r
            r.accounts = r.accounts.map { a in
                var a = a
                if a.email == nil, let email = aliases["\(a.provider)|\(a.accountId)"] {
                    a.accountId = email
                    a.email = email
                }
                return a
            }
            return r
        }
        return (rewritten, aliases)
    }

    /// An account we know exists locally (e.g. a Claude config dir's login) that CodexBar may not report yet.
    public struct ExpectedAccount: Sendable, Hashable {
        public var provider: String
        public var accountId: String
        public init(provider: String, accountId: String) {
            self.provider = provider
            self.accountId = accountId.lowercased()
        }
    }

    /// Panel text for an expected account CodexBar does not report (CONTRACTS v1.4).
    public static let notSetUp = "not set up, see docs/claude-two-accounts.md"

    public static func run(previous: PetState, results rawResults: [FetchResult], config: PetConfig, now: Date,
                           expectedAccounts: [ExpectedAccount] = []) -> Output {
        let maxAge = config.maxReadingAgeSeconds
        let single = Set(config.providers.filter(\.singleAccount).map(\.id))
        let identified = rawResults.map { r -> FetchResult in
            guard single.contains(r.provider), r.accounts.count == 1, r.accounts[0].accountId == RawAccount.unidentified else { return r }
            var r = r
            r.accounts[0].accountId = "default"
            return r
        }
        let (results, aliases) = applyAliases(identified, known: previous.aliases ?? [:])
        let merged = merge(results, now: now, maxAge: maxAge)
        let enabled = config.enabledProviders.map(\.id)
        let fetchedProviders = Set(results.map(\.provider))
        var state = previous
        state.lastRefresh = now
        state.aliases = aliases.isEmpty ? nil : aliases

        var providerErrors: [String: [String]] = [:]
        for r in results where !r.errors.isEmpty { providerErrors[r.provider, default: []].append(contentsOf: r.errors) }

        // Last good of accounts not seen this time, for enabled providers. Kept until the account comes back.
        let carried = previous.lastGood.filter { merged[$0.accountKey] == nil && enabled.contains($0.provider) }
        let lastGoodByID = Dictionary(previous.lastGood.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.fetchedAt > b.fetchedAt ? a : b })

        var accountList: [(provider: String, accountId: String, email: String?)] = merged.values.map { ($0.provider, $0.accountId, $0.email) }
        var seenCarried = Set<String>()
        for r in carried where seenCarried.insert(r.accountKey).inserted {
            accountList.append((r.provider, r.accountId, nil))
        }
        let names = labels(for: accountList, config: config)

        // Alerts: fresh, numeric, >= threshold, reset in the future, key never fired.
        // Windows with no resetsAt are edge-triggered on key "...|none": a fresh reading >= threshold fires and
        // disarms (key stored); only a fresh reading < threshold - rearmMargin re-arms (key removed). Persisted.
        var crossings: [Crossing] = []
        for m in merged.values where m.accountId != RawAccount.unidentified {
            let label = names[m.key] ?? ProviderNames.display(m.provider)
            for w in m.windows.values where w.fresh {
                let key = alertKey(provider: m.provider, accountId: m.accountId, windowKind: w.kind, resetsAt: w.resetsAt)
                if w.resetsAt == nil, w.usedPercent < config.threshold - rearmMargin {
                    state.firedAlerts[key] = nil  // re-arm
                    continue
                }
                guard w.usedPercent >= config.threshold else { continue }
                if let reset = w.resetsAt, reset <= now { continue }
                guard state.firedAlerts[key] == nil else { continue }
                state.firedAlerts[key] = now
                let reading = UsageReading(provider: m.provider, accountId: m.accountId, label: label, windowKind: w.kind,
                                           usedPercent: w.usedPercent, resetsAt: w.resetsAt, fetchedAt: now, freshness: .fresh,
                                           slot: w.slot, slotLabel: w.title, windowGroup: w.group)
                crossings.append(Crossing(key: key, reading: reading,
                                          message: message(label: label, usedPercent: w.usedPercent, windowKind: w.kind,
                                                           windowLabel: reading.windowLabel)))
            }
        }
        crossings.sort { ($0.reading.label, WindowKind.sortRank($0.reading.windowKind)) < ($1.reading.label, WindowKind.sortRank($1.reading.windowKind)) }

        // Prune fired keys 8 days after their reset. Edge-trigger keys ("none") are only removed by re-arming.
        state.firedAlerts = state.firedAlerts.filter { key, _ in
            guard let reset = key.split(separator: "|").last.flatMap({ ISO8601.parseMinute(String($0)) }) else { return true }
            return now.timeIntervalSince(reset) < 8 * 86400
        }

        // Panel readings.
        var readings: [UsageReading] = []
        for m in merged.values {
            let label = names[m.key] ?? ProviderNames.display(m.provider)
            let ageNote = staleOpenCodexBar
            for w in m.windows.values {
                let why = staleReason(providerErrors[m.provider]?.first) ?? ageNote
                if !w.fresh, var lg = lastGoodByID["\(m.key)|\(w.kind)"] {
                    // Not fresh now: show the last good value with its original time and the current error.
                    lg.label = label
                    lg.slot = lg.slot ?? w.slot
                    lg.slotLabel = lg.slotLabel ?? w.title
                    lg.windowGroup = lg.windowGroup ?? w.group
                    lg.freshness = .stale
                    lg.errorMessage = why
                    readings.append(lg)
                    continue
                }
                readings.append(UsageReading(
                    provider: m.provider, accountId: m.accountId, label: label, windowKind: w.kind,
                    usedPercent: w.usedPercent, resetsAt: w.resetsAt,
                    fetchedAt: w.fresh ? now : (w.updatedAt ?? now),
                    freshness: w.fresh ? .fresh : .stale,
                    errorMessage: w.fresh ? (m.accountId == RawAccount.unidentified ? "no account identity: alerts off" : nil) : why,
                    slot: w.slot, slotLabel: w.title, windowGroup: w.group))
            }
            if let b = m.billing {
                readings.append(UsageReading(
                    provider: m.provider, accountId: m.accountId, label: label, windowKind: WindowKind.billing,
                    usedPercent: nil, resetsAt: nil, fetchedAt: m.billingFresh ? now : (m.updatedAt ?? now),
                    freshness: m.billingFresh ? .fresh : .stale, detail: b,
                    errorMessage: m.billingFresh ? nil : (staleReason(providerErrors[m.provider]?.first) ?? ageNote)))
            }
        }
        for var r in carried {
            r.label = names[r.accountKey] ?? r.label
            r.freshness = .stale
            r.errorMessage = staleReason(providerErrors[r.provider]?.first)
                ?? (fetchedProviders.contains(r.provider) ? "not returned in last refresh" : "not fetched yet")
            readings.append(r)
        }
        let providersWithRows = Set(readings.map(\.provider))
        for p in enabled where !providersWithRows.contains(p) {
            guard let err = providerErrors[p]?.first else { continue }
            readings.append(UsageReading(provider: p, accountId: "unknown", label: ProviderNames.display(p),
                                         windowKind: WindowKind.none, usedPercent: nil, resetsAt: nil,
                                         fetchedAt: now, freshness: .error, errorMessage: err))
        }
        // Expected accounts with no row at all: one "not set up" card each. No percent, so never an alert,
        // and not fresh, so never saved as last good.
        let accountsWithRows = Set(readings.map(\.accountKey))
        let expectedMissing = Set(expectedAccounts).filter {
            enabled.contains($0.provider) && !accountsWithRows.contains("\($0.provider)|\($0.accountId)")
        }
        if !expectedMissing.isEmpty {
            let all = Set(readings.filter { $0.accountId != "unknown" }.map { ($0.provider, $0.accountId) }.map { "\($0.0)|\($0.1)" })
                .union(expectedMissing.map { "\($0.provider)|\($0.accountId)" })
            let names = labels(for: all.sorted().map { k in
                let parts = k.split(separator: "|", maxSplits: 1).map(String.init)
                return (parts[0], parts[1], parts[1].contains("@") ? parts[1] : nil)
            }, config: config)
            for e in expectedMissing.sorted(by: { $0.accountId < $1.accountId }) {
                readings.append(UsageReading(provider: e.provider, accountId: e.accountId,
                                             label: names["\(e.provider)|\(e.accountId)"] ?? ProviderNames.display(e.provider),
                                             windowKind: WindowKind.none, usedPercent: nil, resetsAt: nil, fetchedAt: now,
                                             freshness: .error, detail: "notSetUp", errorMessage: notSetUp))
            }
        }
        readings = sorted(readings, config: config)

        // Last good, per account x window: fresh windows replace their entry; everything else is kept.
        let freshNow = readings.filter { $0.freshness == .fresh }.map { r -> UsageReading in var r = r; r.errorMessage = nil; return r }
        let freshIDs = Set(freshNow.map(\.id))
        let allProviders = Set(config.providers.map(\.id))
        state.lastGood = (previous.lastGood.filter { !freshIDs.contains($0.id) } + freshNow)
            .filter { allProviders.contains($0.provider) }
        state.lastGood = sorted(state.lastGood, config: config)

        // v1.8: the plan CodexBar reported for the account (header of the provider page).
        for i in readings.indices where readings[i].plan == nil {
            readings[i].plan = merged[readings[i].accountKey]?.plan
        }
        return Output(readings: readings, state: state, crossings: crossings, alertEvent: alertEvent(crossings, now: now))
    }

    /// CONTRACTS.md section 2: one usage.alert event per refresh.
    public static func alertEvent(_ crossings: [Crossing], now: Date) -> PetEvent? {
        guard !crossings.isEmpty else { return nil }
        return PetEvent(type: "usage.alert", source: "usage", title: "Usage limit",
                        body: crossings.map(\.message).joined(separator: "\n"),
                        anim: .roar, priority: .high,
                        dedupeKey: crossings.map { dedupePart($0, now: now) }.sorted().joined(separator: ","), ttlSeconds: 3600)
    }

    /// Edge-triggered ("|none") crossings can legitimately repeat after re-arming, so their dedupe part carries
    /// the firing time. Reset-bound keys are unique per window already.
    static func dedupePart(_ c: Crossing, now: Date) -> String {
        c.key.hasSuffix("|none") ? "\(c.key)@\(Int64((now.timeIntervalSince1970 * 1000).rounded()))" : c.key
    }

    /// Readings from persisted state only (app start, or `pet usage` with the app down). Never fresh.
    public static func readingsFromState(_ state: PetState, config: PetConfig) -> [UsageReading] {
        let accounts = Dictionary(grouping: state.lastGood, by: \.accountKey).values.compactMap(\.first)
            .map { (provider: $0.provider, accountId: $0.accountId, email: String?.none) }
        let names = labels(for: accounts, config: config)
        return sorted(state.lastGood.map { r in
            var r = r
            r.freshness = .stale
            r.label = names[r.accountKey] ?? r.label
            return r
        }, config: config)
    }

    static func sorted(_ rs: [UsageReading], config: PetConfig) -> [UsageReading] {
        let order = Dictionary(config.providers.map(\.id).enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return rs.sorted {
            (order[$0.provider] ?? 99, $0.label, WindowKind.sortRank($0.windowKind)) <
            (order[$1.provider] ?? 99, $1.label, WindowKind.sortRank($1.windowKind))
        }
    }
}
