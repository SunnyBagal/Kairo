import Foundation

/// Builds `PanelModel` (CONTRACTS v1.8 section 14). Pure: same inputs, same model.
///
/// Grouping rules (ported from the v0.1 UI, unchanged):
/// - Provider pages come from the enabled providers list in config order (nil: providers present in the data,
///   Claude always, order Claude, Codex, Antigravity, Grok, then by name).
/// - Claude has a Personal slot and a Work slot, filled by the account whose label ends in "Personal" / "Work";
///   with no Personal label, the first unlabelled Claude account takes Personal (`labelAssumed`). An empty Work
///   slot, or a reading with `detail: "notSetUp"`, is "not set up". Other Claude accounts follow.
/// - An error row with accountId "unknown" and no values is a provider-level error, not an account.
/// - Windows: slot primary, secondary, tertiary first; then 5-hour kinds, weekly kinds, others, billing; data order
///   inside each group.
/// - History: a per-account series goes on its account. A combined Claude series is one shared block
///   "Claude (both accounts combined)" and no account shows history. Unattributed logs and per-account series
///   without a usage card get their own shared block. A combined series of a provider with one account is that
///   account's.
public enum PanelBuilder {
    public static let fallbackOrder = ["claude", "codex", "antigravity", "grok"]
    public static let historyDays = 30

    public static func build(readings: [UsageReading], history: [CostSeries], enabled: [String]?,
                             calendar: CalendarTab?, pomodoro: PomodoroTab? = nil, now: Date,
                             cal: Calendar = .current) -> PanelModel {
        let providerIds = order(readings: readings, history: history, enabled: enabled)
        let pages = providerIds.map { p in
            page(provider: p, readings: readings.filter { $0.provider == p }, history: history.filter { $0.provider == p },
                 now: now, cal: cal)
        }
        var tabs = [PanelTab(id: "overview", title: "Overview", badge: "O", symbol: "square.grid.2x2", accent: "#8E8E93")]
        tabs += pages.map { PanelTab(id: $0.provider, title: $0.name, badge: ProviderStyle.badge($0.provider),
                                     symbol: ProviderStyle.symbol($0.provider), accent: $0.accent) }
        tabs.append(PanelTab(id: "calendar", title: "Calendar", badge: "Ca", symbol: "calendar", accent: "#E8912D"))
        // v0.2.3: the Pomodoro tab, when the caller has the timer and its log (the app does; tests may not).
        if pomodoro != nil {
            tabs.append(PanelTab(id: "pomodoro", title: "Pomodoro", badge: "Po", symbol: "timer", accent: PomodoroTab.accent))
        }
        return PanelModel(generatedAt: now, tabs: tabs, overview: overview(pages), providers: pages, calendar: calendar,
                          pomodoro: pomodoro)
    }

    // MARK: Order

    static func order(readings: [UsageReading], history: [CostSeries], enabled: [String]?) -> [String] {
        if let enabled {
            var seen = Set<String>()
            return enabled.map { $0.lowercased() }.filter { seen.insert($0).inserted }
        }
        var set = Set(readings.map(\.provider)).union(history.map(\.provider))
        set.insert("claude")
        return set.sorted { a, b in
            let ia = fallbackOrder.firstIndex(of: a) ?? Int.max, ib = fallbackOrder.firstIndex(of: b) ?? Int.max
            return ia != ib ? ia < ib : a < b
        }
    }

    // MARK: Pages

    struct AccountGroup {
        var provider: String
        var accountId: String
        var label: String
        var readings: [UsageReading]
        var key: String { "\(provider)|\(accountId)" }
        var isProviderError: Bool {
            accountId == "unknown" && readings.allSatisfy { $0.usedPercent == nil && !$0.isBilling }
        }
        var isNotSetUp: Bool {
            !readings.contains { $0.usedPercent != nil }
                && (readings.contains { $0.detail == "notSetUp" }
                    || readings.contains { $0.freshness == .error && ($0.errorMessage?.lowercased().hasPrefix("not set up") ?? false) })
        }
    }

    static func groups(_ readings: [UsageReading]) -> [AccountGroup] {
        var order: [String] = []
        var by: [String: AccountGroup] = [:]
        for r in readings {
            if by[r.accountKey] == nil {
                order.append(r.accountKey)
                by[r.accountKey] = AccountGroup(provider: r.provider, accountId: r.accountId, label: r.label, readings: [])
            }
            by[r.accountKey]?.readings.append(r)
        }
        return order.compactMap { by[$0] }
    }

    /// "Claude Work" -> "Work", "Claude (work)" -> "work", "Claude" -> nil.
    static func localLabel(_ label: String, provider: String) -> String? {
        var rest = label
        let name = ProviderNames.display(provider)
        if rest.lowercased().hasPrefix(name.lowercased()) { rest = String(rest.dropFirst(name.count)) }
        rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: " ()"))
        return rest.isEmpty ? nil : rest
    }

    static func page(provider: String, readings: [UsageReading], history: [CostSeries], now: Date, cal: Calendar) -> ProviderPage {
        let all = groups(readings)
        let providerError = all.first(where: \.isProviderError)?.readings.compactMap(\.errorMessage).first
        var accountsLeft = all.filter { !$0.isProviderError }
        var pages: [AccountPage] = []

        if provider == "claude" {
            func take(_ match: (AccountGroup) -> Bool) -> AccountGroup? {
                guard let i = accountsLeft.firstIndex(where: match) else { return nil }
                return accountsLeft.remove(at: i)
            }
            let work = take { localLabel($0.label, provider: provider)?.lowercased() == "work" }
            var assumed = false
            var personal = take { localLabel($0.label, provider: provider)?.lowercased() == "personal" }
            if personal == nil, let first = take({ localLabel($0.label, provider: provider) == nil }) {
                personal = first
                assumed = true
            }
            pages.append(personal.map { account($0, label: "Personal", assumed: assumed, now: now) }
                         ?? empty(provider: provider, label: "Personal", notSetUp: false))
            pages.append(work.map { account($0, label: "Work", assumed: false, now: now) }
                         ?? empty(provider: provider, label: "Work", notSetUp: true))
        }
        pages += accountsLeft.map { account($0, label: localLabel($0.label, provider: provider), assumed: false, now: now) }
        if pages.isEmpty { pages = [empty(provider: provider, label: nil, notSetUp: false)] }

        // History placement.
        var shared: [HistoryBlock] = []
        var placed = Set<String>()
        let name = ProviderNames.display(provider)
        let combined = history.filter { $0.attribution == .combined || ($0.attribution == .account && $0.accountId == nil) }
        if provider == "claude", let c = combined.first {
            shared.append(block(c, title: "Claude (both accounts combined)", now: now, cal: cal))
            placed.insert(c.id)
            // Combined wins: per-account series cover the same logs, so they are not shown again.
            for s in history where s.attribution == .account { placed.insert(s.id) }
            for s in combined.dropFirst() { placed.insert(s.id) }
            for i in pages.indices { pages[i].historyIsShared = true }
        } else {
            for i in pages.indices {
                guard let acct = pages[i].accountId?.lowercased() else { continue }
                if let s = history.first(where: { $0.attribution == .account && $0.accountId?.lowercased() == acct }) {
                    pages[i].history = block(s, title: nil, now: now, cal: cal)
                    placed.insert(s.id)
                }
            }
        }
        for s in history where !placed.contains(s.id) {
            if s.attribution == .unattributed {
                let from = s.sources.isEmpty ? "" : ": " + s.sources.joined(separator: ", ")
                shared.append(block(s, title: "\(name) (logs not tied to an account\(from))", now: now, cal: cal))
            } else if s.attribution == .account && s.accountId != nil {
                shared.append(block(s, title: "\(s.label) (no usage reading)", now: now, cal: cal))
            } else if pages.count == 1, pages[0].history == nil {
                pages[0].history = block(s, title: nil, now: now, cal: cal)
            } else {
                shared.append(block(s, title: "\(name) (all accounts combined)", now: now, cal: cal))
                for i in pages.indices where pages[i].history == nil { pages[i].historyIsShared = true }
            }
        }
        return ProviderPage(provider: provider, name: name, accent: ProviderStyle.accent(provider), accounts: pages,
                            sharedHistory: shared, errorMessage: providerError)
    }

    static func empty(provider: String, label: String?, notSetUp: Bool) -> AccountPage {
        let name = ProviderNames.display(provider)
        return AccountPage(id: "\(provider)|slot:\((label ?? "none").lowercased())", provider: provider, label: label,
                           displayName: label.map { "\(name) \($0)" } ?? name, accountId: nil, plan: nil, updated: nil,
                           fetchedAt: nil, freshness: nil, problem: nil, notSetUp: notSetUp, noData: !notSetUp,
                           labelAssumed: false, windows: [], history: nil, historyIsShared: false)
    }

    static func account(_ g: AccountGroup, label: String?, assumed: Bool, now: Date) -> AccountPage {
        let name = ProviderNames.display(g.provider)
        let displayName = label.map { "\(name) \($0)" } ?? g.label
        if g.isNotSetUp {
            return AccountPage(id: g.key, provider: g.provider, label: label, displayName: displayName, accountId: g.accountId,
                               plan: nil, updated: nil, fetchedAt: nil, freshness: nil,
                               problem: nil, notSetUp: true, noData: false, labelAssumed: assumed,
                               windows: [], history: nil, historyIsShared: false)
        }
        let lines = g.readings.filter { $0.windowKind != WindowKind.none }.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map { window($0.element, now: now) }
        let fetched = g.readings.map(\.fetchedAt).min()
        let freshness: UsageReading.Freshness
        let hasValue = g.readings.contains { $0.usedPercent != nil || ($0.isBilling && $0.detail != nil) }
        if g.readings.contains(where: { $0.freshness == .error }) && !hasValue { freshness = .error }
        else if g.readings.contains(where: { $0.freshness != .fresh }) { freshness = .stale }
        else { freshness = .fresh }
        return AccountPage(id: g.key, provider: g.provider, label: label, displayName: displayName, accountId: g.accountId,
                           plan: g.readings.compactMap(\.plan).first, updated: PaceMath.updatedText(fetched, now: now),
                           fetchedAt: fetched, freshness: freshness,
                           problem: g.readings.compactMap(\.errorMessage).first,
                           notSetUp: false, noData: lines.isEmpty && freshness != .error, labelAssumed: assumed,
                           windows: lines, history: nil, historyIsShared: false)
    }

    /// Slot order first, then 5-hour kinds, weekly kinds, others, billing.
    static func rank(_ r: UsageReading) -> Int {
        switch r.slot {
        case "primary"?: return 0
        case "secondary"?: return 1
        case "tertiary"?: return 2
        default: break
        }
        let k = r.windowKind
        if k == WindowKind.billing { return 4 }
        if k.hasSuffix("tertiary") { return 2 }
        if k == "5h" || k.hasPrefix("5h-") { return 0 }
        if k == "weekly" || k.hasPrefix("weekly-") { return 1 }
        return 3
    }

    static func window(_ r: UsageReading, now: Date) -> WindowLine {
        WindowLine(kind: r.windowKind, title: r.windowLabel, windowMinutes: r.windowMinutes, usedPercent: r.usedPercent,
                   leftPercent: r.usedPercent.map { max(0, 100 - $0) }, resetsAt: r.resetsAt,
                   resetText: PaceMath.resetText(resetsAt: r.resetsAt, now: now),
                   pace: PaceMath.pace(usedPercent: r.usedPercent, windowMinutes: r.windowMinutes, resetsAt: r.resetsAt, now: now),
                   freshness: r.freshness, errorMessage: r.errorMessage, detail: r.detail, isBilling: r.isBilling)
    }

    // MARK: History

    public static func dayKey(_ d: Date, cal: Calendar) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The 30 local days ending today (oldest first). Days before the series' first day are `missing`.
    static func days(_ s: CostSeries, now: Date, cal: Calendar) -> [DayPoint] {
        let by = Dictionary(s.days.map { ($0.date, $0) }, uniquingKeysWith: { a, _ in a })
        let first = s.days.map(\.date).min()
        let today = cal.startOfDay(for: now)
        return (0..<historyDays).reversed().compactMap { back -> DayPoint? in
            guard let d = cal.date(byAdding: .day, value: -back, to: today) else { return nil }
            let key = dayKey(d, cal: cal)
            if let u = by[key] {
                return DayPoint(date: key, tokens: u.totalTokens, costUSD: u.costUSD, pricing: u.pricing, missing: false)
            }
            let missing = first.map { key < $0 } ?? true
            return DayPoint(date: key, tokens: 0, costUSD: missing ? nil : 0, pricing: .priced, missing: missing)
        }
    }

    static func block(_ s: CostSeries, title: String?, now: Date, cal: Calendar) -> HistoryBlock {
        let hasDays = !(s.state == .noHistory || (s.state == .error && s.days.isEmpty))
        let pts = hasDays ? days(s, now: now, cal: cal) : []
        return HistoryBlock(title: title, state: s.state, attribution: s.attribution, errorMessage: s.errorMessage,
                            fetchedAt: s.fetchedAt, days: pts, stats: hasDays ? stats(pts) : StatsGrid(cost30dPartial: false),
                            recentWindows: hasDays ? recentWindows(pts) : [], topModel: hasDays ? topModel(s, now: now, cal: cal) : nil)
    }

    static func stats(_ pts: [DayPoint]) -> StatsGrid {
        let known = pts.filter { !$0.missing }
        guard !known.isEmpty else { return StatsGrid(cost30dPartial: false) }
        let today = pts.last.flatMap { $0.missing ? nil : $0 }
        let partial = pts.contains { $0.missing || $0.pricing != .priced }
        return StatsGrid(todayCostUSD: today?.costUSD, todayTokens: today?.tokens,
                         cost30dUSD: cost(known),
                         cost30dPartial: partial,
                         tokens30d: known.reduce(0) { $0 + $1.tokens }, requests30d: nil)
    }

    /// Sum of the priced cost of days with usage. nil when usage exists but none of it is priced (tokens only, never
    /// $0 invented by zero-use days), or when no day is known. 0 only for known days without any usage.
    static func cost(_ days: [DayPoint]) -> Double? {
        guard !days.isEmpty else { return nil }
        let used = days.filter { $0.tokens > 0 }
        if used.isEmpty { return 0 }
        let priced = used.compactMap(\.costUSD)
        return priced.isEmpty ? nil : priced.reduce(0, +)
    }

    static let weekLabels = ["This week", "Last week", "2 weeks ago", "3 weeks ago"]

    /// Four 7-day windows ending today (newest first).
    static func recentWindows(_ pts: [DayPoint]) -> [RecentWindow] {
        weekLabels.enumerated().compactMap { i, label -> RecentWindow? in
            let end = pts.count - 7 * i
            let start = end - 7
            guard start >= 0 else { return nil }
            let slice = Array(pts[start..<end])
            let tokens = slice.reduce(0) { $0 + $1.tokens }
            return RecentWindow(label: label, startDate: slice.first!.date, endDate: slice.last!.date,
                                costUSD: cost(slice.filter { !$0.missing }), tokens: tokens,
                                partial: slice.contains { $0.missing || $0.pricing != .priced })
        }
    }

    /// The model with the most cost over the 30 days (by tokens when no model is priced). nil without breakdowns.
    static func topModel(_ s: CostSeries, now: Date, cal: Calendar) -> TopModel? {
        guard let from = cal.date(byAdding: .day, value: -(historyDays - 1), to: cal.startOfDay(for: now)) else { return nil }
        let fromKey = dayKey(from, cal: cal), todayKey = dayKey(now, cal: cal)
        // The same 30 local days as the chart and the stats: never days after today.
        let models = DailyUsage.mergeModels(s.days.filter { $0.date >= fromKey && $0.date <= todayKey }.flatMap(\.models))
        guard !models.isEmpty else { return nil }
        let pricedTotal = models.compactMap(\.costUSD).reduce(0, +)
        if pricedTotal > 0, let top = models.filter({ $0.costUSD != nil }).max(by: { $0.costUSD! < $1.costUSD! }) {
            return TopModel(name: top.name, costUSD: top.costUSD, tokens: top.totalTokens,
                            share: top.costUSD! / pricedTotal, footnote: "Top model by cost over 30 days")
        }
        let tokenTotal = models.reduce(0) { $0 + $1.totalTokens }
        guard let top = models.max(by: { $0.totalTokens < $1.totalTokens }), tokenTotal > 0 else { return nil }
        return TopModel(name: top.name, costUSD: nil, tokens: top.totalTokens,
                        share: Double(top.totalTokens) / Double(tokenTotal), footnote: "Top model by tokens over 30 days (no prices)")
    }

    // MARK: Overview

    static func overview(_ pages: [ProviderPage]) -> [OverviewRow] {
        pages.flatMap { p in
            p.accounts.filter { !$0.noData || $0.notSetUp }.map { a in
                let five = a.windows.filter { $0.windowMinutes == 300 }.compactMap(\.usedPercent).max()
                let week = a.windows.filter { $0.windowMinutes == 10080 }.compactMap(\.usedPercent).max()
                return OverviewRow(tab: p.provider, accountKey: a.id, label: a.displayName, fiveHourPercent: five,
                                   weeklyPercent: week, worstPace: worst(a.windows.compactMap(\.pace)),
                                   freshness: a.freshness, notSetUp: a.notSetUp)
            }
        }
    }

    /// Largest deficit; with no deficit, the smallest reserve.
    static func worst(_ paces: [Pace]) -> Pace? {
        if let d = paces.filter({ $0.kind == .deficit }).max(by: { $0.percent < $1.percent }) { return d }
        return paces.min(by: { $0.percent < $1.percent })
    }
}

/// Our own per-provider look: an accent colour and a letter badge. Not brand logos.
public enum ProviderStyle {
    public static func accent(_ provider: String) -> String {
        switch provider {
        case "claude": "#CC7C5E"
        case "codex": "#49A3B0"
        case "antigravity": "#6B73DB"
        case "grok": "#10A37F"
        case "cursor": "#F54E00"
        default: "#8E8E93"
        }
    }

    /// v0.2.3: an original SF Symbol per provider (never a company logo; the user can drop their own logo files in
    /// `<AppSupport>/logos/`, which the UI prefers). nil falls back to the letter badge.
    public static func symbol(_ provider: String) -> String? {
        switch provider {
        case "claude": "sparkle"
        case "codex": "chevron.left.forwardslash.chevron.right"
        case "grok": "bolt.fill"
        case "antigravity": "balloon.fill"
        case "cursor": "cursorarrow.rays"
        case "gemini": "diamond.fill"
        case "devin": "hammer.fill"
        default: nil
        }
    }

    public static func badge(_ provider: String) -> String {
        switch provider {
        case "claude": "Cl"
        case "codex": "Cx"
        case "antigravity": "Ag"
        case "grok": "Gk"
        default: String(provider.prefix(2)).capitalized
        }
    }
}
