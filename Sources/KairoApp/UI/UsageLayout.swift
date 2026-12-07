// Owner: Bunny / UI lane (t2w). Presenter for the usage panel: readings + history -> sections and cards.
// Pure value code (no views), so the rules below are testable without a window.
//
// Rules (Sunny, Phase 2.5):
// - Sections come from the enabled providers list, in config order (Sunny: Claude, Codex, Antigravity,
//   Grok). Before that list is known: providers present in the data, Claude group always.
// - Claude is a group with two sub-cards, Personal then Work, plus any other Claude account after them.
//   A slot is filled by the account whose label ends in "Personal" / "Work". v1.4 `detail: "notSetUp"`
//   rows (expected account CodexBar does not report yet) draw as "Not set up", not as an error. If no account is labelled
//   Personal, the first Claude account not labelled Work fills the Personal slot.
//   An empty Work slot is "not set up"; an empty Personal slot is "no data yet".
// - One row per quota window, titled by the reading's windowLabel (5-hour, Weekly, ...). Billing rows
//   show their detail.
// - History: a per-account series goes on its account's card. A combined series is never drawn on an
//   account card: for Claude it becomes one group chart "Claude (both accounts combined)"; for a
//   provider with exactly one card it goes on that card. Unattributed series get their own labelled
//   group chart. A per-account series with no matching card gets its own chart under its own label.
//   So the same data is never shown twice, and never on the wrong account.
import Foundation

struct UsageWindowRow: Identifiable, Equatable {
    var id: String { reading.windowKind }
    let reading: PetUsageReading
    /// v1.4: the reading's `windowLabel` (CodexBar's own name, e.g. "Session"), else derived from the kind.
    var title: String {
        if let l = reading.windowLabel?.trimmingCharacters(in: .whitespaces), !l.isEmpty { return l }
        return UsageLayout.windowTitle(reading.windowKind)
    }
}

enum CardPlaceholder: Equatable {
    /// Claude Work before the second account exists in CodexBar.
    case notSetUp
    /// Slot exists but nothing was read yet (or the provider fetch failed with no account seen).
    case noData
}

enum ChartSlot: Equatable {
    case series(PetCostSeries)
    /// No series for this card (history not loaded, or not provided).
    case none
    /// The section shows a combined chart instead; the card draws nothing.
    case inGroupChart
}

struct AccountCardModel: Identifiable, Equatable {
    let id: String
    let provider: String
    /// Provider display name, e.g. "Claude".
    let name: String
    /// Local label, e.g. "Personal", "Work"; nil when the account has none.
    let label: String?
    let windows: [UsageWindowRow]
    let asOf: Date?
    let freshness: PetUIFreshness?
    let errorMessage: String?
    let placeholder: CardPlaceholder?
    var chart: ChartSlot
    /// true when the Personal slot was filled by an unlabelled account (no config label).
    var labelAssumed = false
}

struct SectionChart: Identifiable, Equatable {
    var id: String { series.id }
    let title: String
    let series: PetCostSeries
}

struct ProviderSection: Identifiable, Equatable {
    var id: String { provider }
    let provider: String
    let name: String
    /// Claude: header + sub-cards. Others: the card stands alone.
    let isGroup: Bool
    var cards: [AccountCardModel]
    var charts: [SectionChart]
    /// Provider-level error with no account attached (e.g. the whole Claude fetch failed).
    var errorMessage: String?
}

enum UsageLayout {
    /// Fallback order when the enabled providers list is not known yet.
    static let providerOrder = ["claude", "codex", "antigravity", "grok"]

    static func providerName(_ id: String) -> String {
        switch id {
        case "claude": "Claude"
        case "codex": "Codex"
        case "cursor": "Cursor"
        case "grok": "Grok"
        case "antigravity": "Antigravity"
        case "gemini": "Gemini"
        default: id.prefix(1).uppercased() + id.dropFirst()
        }
    }

    /// "5h" -> "5-hour", "weekly" -> "Weekly", "30d" -> "30-day", "primary" -> "Primary".
    static func windowTitle(_ kind: String) -> String {
        switch kind {
        case "5h": return "5-hour"
        case "weekly": return "Weekly"
        case "billing": return "Billing"
        case "none": return "Usage"
        default: break
        }
        if let unit = kind.last, let n = Int(kind.dropLast()) {
            switch unit {
            case "d": return "\(n)-day"
            case "h": return "\(n)-hour"
            case "m": return "\(n)-minute"
            default: break
            }
        }
        return kind.prefix(1).uppercased() + kind.dropFirst()
    }

    /// v1.4 slot order first (primary, secondary, tertiary), then by kind.
    static func windowOrder(_ r: PetUsageReading) -> Int {
        switch r.slot {
        case "primary"?: return 0
        case "secondary"?: return 1
        case "tertiary"?: return 2
        default: return windowOrder(r.windowKind)  // "extra" and nil slots
        }
    }

    static func windowOrder(_ kind: String) -> Int {
        if kind == "billing" { return 4 }
        if kind.hasSuffix("tertiary") { return 2 }
        // Prefix so model-specific extras ("5h-gemini", "weekly-claude-gpt") sort with their length.
        if kind == "5h" || kind.hasPrefix("5h-") { return 0 }
        if kind == "weekly" || kind.hasPrefix("weekly-") { return 1 }
        return 3
    }

    /// "Claude Work" -> "Work", "Claude (work)" -> "work", "Claude" -> nil.
    static func localLabel(_ label: String, provider: String) -> String? {
        var rest = label
        let name = providerName(provider)
        if rest.lowercased().hasPrefix(name.lowercased()) { rest = String(rest.dropFirst(name.count)) }
        rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: " ()"))
        return rest.isEmpty ? nil : rest
    }

    /// `enabled`: the config's enabled providers, in config order. Exactly those get a section (an
    /// enabled provider with no data yet shows "No data yet"); data from any other provider is ignored.
    /// nil = not known yet: every provider present in the data, Claude group always, fallback order.
    static func build(readings: [PetUsageReading], history: [PetCostSeries], enabled: [String]? = nil) -> [ProviderSection] {
        let rows = UsageAccountRow.rows(from: readings)
        let ordered: [String]
        if let enabled {
            var seen = Set<String>()
            ordered = enabled.map { $0.lowercased() }.filter { seen.insert($0).inserted }
        } else {
            var providers = Set(rows.map(\.provider)).union(history.map(\.provider))
            providers.insert("claude")  // the Claude group always shows (Personal / Work slots)
            ordered = providers.sorted { a, b in
                let ia = providerOrder.firstIndex(of: a) ?? Int.max, ib = providerOrder.firstIndex(of: b) ?? Int.max
                return ia != ib ? ia < ib : a < b
            }
        }
        return ordered.map { p in
            let pRows = rows.filter { $0.provider == p }
            let pHistory = history.filter { $0.provider == p }
            return p == "claude" ? claudeSection(rows: pRows, history: pHistory)
                                 : plainSection(provider: p, rows: pRows, history: pHistory)
        }
    }

    // MARK: Cards

    /// The data layer reports an expected account that CodexBar does not have yet as an error reading
    /// "not set up, see docs/claude-two-accounts.md". The panel shows that as "Not set up", not as an error.
    static func isNotSetUp(_ row: UsageAccountRow) -> Bool {
        let usable = row.windows.contains { $0.usedPercent != nil }
        return !usable && (row.windows.contains(where: \.isNotSetUp)
            || (row.freshness == .error && (row.errorMessage?.lowercased().hasPrefix("not set up") ?? false)))
    }

    private static func card(from row: UsageAccountRow, label: String?, assumed: Bool = false) -> AccountCardModel {
        if isNotSetUp(row) {
            return AccountCardModel(id: row.id, provider: row.provider, name: providerName(row.provider), label: label,
                                    windows: [], asOf: nil, freshness: nil, errorMessage: nil, placeholder: .notSetUp,
                                    chart: .none, labelAssumed: assumed)
        }
        // Explicit tiebreak on arrival order: Swift's sort is not documented as stable.
        let windows = row.windows.filter { $0.windowKind != "none" }.enumerated()
            .sorted { (windowOrder($0.element), $0.offset) < (windowOrder($1.element), $1.offset) }
            .map { UsageWindowRow(reading: $0.element) }
        return AccountCardModel(
            id: row.id, provider: row.provider, name: providerName(row.provider), label: label,
            windows: windows, asOf: row.asOf, freshness: row.freshness, errorMessage: row.errorMessage,
            placeholder: windows.isEmpty && row.freshness != .error ? .noData : nil,
            chart: .none, labelAssumed: assumed)
    }

    private static func emptyCard(provider: String, label: String, placeholder: CardPlaceholder) -> AccountCardModel {
        AccountCardModel(id: "\(provider)|slot:\(label.lowercased())", provider: provider, name: providerName(provider),
                         label: label, windows: [], asOf: nil, freshness: nil, errorMessage: nil,
                         placeholder: placeholder, chart: .none)
    }

    /// An error row with no account ("unknown") is a provider-level failure, not an account.
    private static func isProviderError(_ row: UsageAccountRow) -> Bool {
        row.primary.accountId == "unknown" && row.windows.allSatisfy { $0.usedPercent == nil && !$0.isBilling }
    }

    private static func claudeSection(rows: [UsageAccountRow], history: [PetCostSeries]) -> ProviderSection {
        let providerError = rows.first(where: isProviderError)?.errorMessage
        var accounts = rows.filter { !isProviderError($0) }
        func take(_ match: (UsageAccountRow) -> Bool) -> UsageAccountRow? {
            guard let i = accounts.firstIndex(where: match) else { return nil }
            return accounts.remove(at: i)
        }
        func labelIs(_ r: UsageAccountRow, _ want: String) -> Bool {
            localLabel(r.label, provider: "claude")?.lowercased() == want
        }
        let work = take { labelIs($0, "work") }
        var assumed = false
        var personal = take { labelIs($0, "personal") }
        if personal == nil, let first = take({ localLabel($0.label, provider: "claude") == nil }) {
            personal = first
            assumed = true
        }
        var cards: [AccountCardModel] = [
            personal.map { card(from: $0, label: "Personal", assumed: assumed) }
                ?? emptyCard(provider: "claude", label: "Personal", placeholder: .noData),
            work.map { card(from: $0, label: "Work") }
                ?? emptyCard(provider: "claude", label: "Work", placeholder: .notSetUp),
        ]
        cards += accounts.map { card(from: $0, label: localLabel($0.label, provider: "claude")) }

        var charts: [SectionChart] = []
        let combined = history.filter { $0.attribution == .combined || ($0.attribution == .account && $0.accountId == nil) }
        if let c = combined.first {
            // One chart for the group; no account card draws history.
            charts.append(SectionChart(title: "Claude (both accounts combined)", series: c))
            for i in cards.indices { cards[i].chart = .inGroupChart }
        } else {
            var placed = Set<String>()
            for i in cards.indices {
                let acct = cards[i].id.split(separator: "|", maxSplits: 1).last.map(String.init)
                if let s = history.first(where: { $0.isPerAccount && $0.accountId?.lowercased() == acct?.lowercased() }) {
                    cards[i].chart = .series(s)
                    placed.insert(s.id)
                }
            }
            // A per-account series whose account has no card (no usage reading yet) is still shown,
            // under its own account label, never on another account's card.
            for s in history where s.isPerAccount && !placed.contains(s.id) {
                charts.append(SectionChart(title: "\(s.label) (no usage reading)", series: s))
            }
        }
        for u in history where u.attribution == .unattributed {
            let from = u.sources.isEmpty ? "" : ": " + u.sources.joined(separator: ", ")
            charts.append(SectionChart(title: "Claude (logs not tied to an account\(from))", series: u))
        }
        return ProviderSection(provider: "claude", name: "Claude", isGroup: true, cards: cards, charts: charts,
                               errorMessage: providerError)
    }

    private static func plainSection(provider: String, rows: [UsageAccountRow], history: [PetCostSeries]) -> ProviderSection {
        var cards = rows.map { r in card(from: r, label: localLabel(r.label, provider: provider)) }
        if cards.isEmpty {
            cards = [AccountCardModel(id: "\(provider)|none", provider: provider, name: providerName(provider), label: nil,
                                      windows: [], asOf: nil, freshness: nil, errorMessage: nil, placeholder: .noData, chart: .none)]
        }
        var charts: [SectionChart] = []
        var used = Set<String>()
        for i in cards.indices {
            let acct = rows.indices.contains(i) ? rows[i].primary.accountId.lowercased() : nil
            if let s = history.first(where: { $0.isPerAccount && $0.accountId?.lowercased() == acct }) {
                cards[i].chart = .series(s); used.insert(s.id)
            }
        }
        for s in history where !used.contains(s.id) {
            if s.isPerAccount {
                // Account without a usage card: own chart, never on another account's card.
                charts.append(SectionChart(title: "\(s.label) (no usage reading)", series: s))
            } else if cards.count == 1 && cards[0].chart == .none && s.attribution != .unattributed {
                cards[0].chart = .series(s)  // one account: its provider series is unambiguous
            } else {
                charts.append(SectionChart(title: "\(providerName(provider)) (all accounts combined)", series: s))
            }
        }
        return ProviderSection(provider: provider, name: providerName(provider), isGroup: false, cards: cards, charts: charts)
    }
}
