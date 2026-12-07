// Owner: Bunny / UI lane (t2w). UI-side models that mirror CONTRACTS.md v1 JSON shapes.
//
// The UI does not import PetCore type names. Anything that encodes to the contract JSON
// (PetCore's PetEvent / UsageReading) can be bridged with `PetUIBridge.convert(_:)`.
import Foundation

/// CONTRACTS section 7 / PetEvent.anim. Raw values are the sprite folder names.
enum PetAnimState: String, CaseIterable, Codable, Sendable {
    case idle, alert, roar, celebrate, sleep, wake

    /// idle and sleep loop; the rest play once, then return to idle.
    var loops: Bool { self == .idle || self == .sleep }

    /// Used when a one-shot arrives while another one-shot is playing: higher or equal wins.
    var rank: Int {
        switch self {
        case .idle, .sleep: 0
        case .wake: 1
        case .celebrate: 2
        case .alert: 3
        case .roar: 4
        }
    }
}

enum PetUIPriority: String, Codable, Sendable {
    case low, normal, high
}

/// CONTRACTS section 2, PetEvent. Lenient: unknown anim -> alert, unknown priority -> normal.
struct PetUIEvent: Decodable, Sendable, Equatable {
    var id: String
    var type: String
    var source: String
    var title: String
    var body: String
    var anim: PetAnimState
    var priority: PetUIPriority
    var dedupeKey: String?
    var ttlSeconds: Int?

    init(id: String = UUID().uuidString, type: String = "notify", source: String = "cli",
         title: String, body: String = "", anim: PetAnimState = .alert,
         priority: PetUIPriority = .normal, dedupeKey: String? = nil, ttlSeconds: Int? = nil) {
        self.id = id; self.type = type; self.source = source; self.title = title; self.body = body
        self.anim = anim; self.priority = priority; self.dedupeKey = dedupeKey; self.ttlSeconds = ttlSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case id, type, source, title, body, anim, priority, dedupeKey, ttlSeconds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "notify"
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "cli"
        title = try c.decode(String.self, forKey: .title)
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        anim = (try? c.decodeIfPresent(PetAnimState.self, forKey: .anim)) ?? .alert
        priority = (try? c.decodeIfPresent(PetUIPriority.self, forKey: .priority)) ?? .normal
        dedupeKey = try c.decodeIfPresent(String.self, forKey: .dedupeKey)
        ttlSeconds = try c.decodeIfPresent(Int.self, forKey: .ttlSeconds)
    }

    /// CONTRACTS: default 300, clamped to 1...86400.
    var ttl: TimeInterval { TimeInterval(min(max(ttlSeconds ?? 300, 1), 86_400)) }
}

enum PetUIFreshness: String, Codable, Sendable {
    case fresh, stale, error
}

/// CONTRACTS section 3, UsageReading (one account x one rate window).
struct PetUsageReading: Decodable, Sendable, Equatable {
    var provider: String
    var accountId: String
    var label: String
    var windowKind: String
    var usedPercent: Double?
    var resetsAt: Date?
    var fetchedAt: Date?
    var freshness: PetUIFreshness
    /// v1.1: optional panel text, e.g. billing "USD 42.50 of 50.00 used". v1.4: "notSetUp" marker.
    var detail: String?
    var errorMessage: String?
    /// v1.4: CodexBar slot (primary / secondary / tertiary), its own name for it, and the derived title.
    var slot: String?
    var slotLabel: String?
    var windowLabel: String?

    /// v1.4 not-set-up row (expected Claude account CodexBar does not report yet).
    var isNotSetUp: Bool { detail == "notSetUp" }

    /// v1.1 billing row: no percent, shown with its detail text, never alerts.
    var isBilling: Bool { windowKind == "billing" }

    init(provider: String, accountId: String, label: String, windowKind: String,
         usedPercent: Double?, resetsAt: Date?, fetchedAt: Date?,
         freshness: PetUIFreshness, detail: String? = nil, errorMessage: String? = nil) {
        self.provider = provider; self.accountId = accountId; self.label = label
        self.windowKind = windowKind; self.usedPercent = usedPercent; self.resetsAt = resetsAt
        self.fetchedAt = fetchedAt; self.freshness = freshness; self.detail = detail; self.errorMessage = errorMessage
    }

    private enum CodingKeys: String, CodingKey {
        case provider, accountId, label, windowKind, usedPercent, resetsAt, fetchedAt, freshness, detail, errorMessage
        case slot, slotLabel, windowLabel
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decode(String.self, forKey: .provider)
        accountId = try c.decodeIfPresent(String.self, forKey: .accountId) ?? "unknown"
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? provider.capitalized
        windowKind = try c.decodeIfPresent(String.self, forKey: .windowKind) ?? "none"
        usedPercent = try c.decodeIfPresent(Double.self, forKey: .usedPercent)
        resetsAt = try c.decodeIfPresent(Date.self, forKey: .resetsAt)
        fetchedAt = try c.decodeIfPresent(Date.self, forKey: .fetchedAt)
        freshness = (try? c.decodeIfPresent(PetUIFreshness.self, forKey: .freshness)) ?? .error
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        slot = try? c.decodeIfPresent(String.self, forKey: .slot)
        slotLabel = try? c.decodeIfPresent(String.self, forKey: .slotLabel)
        windowLabel = try? c.decodeIfPresent(String.self, forKey: .windowLabel)
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
    }
}

/// One panel row = one account (provider + accountId), built from that account's readings.
struct UsageAccountRow: Identifiable, Equatable {
    var id: String
    var provider: String
    var label: String
    /// The window with the highest usedPercent (else the billing row). Drives the %, bar and countdown.
    var primary: PetUsageReading
    var windows: [PetUsageReading]
    /// Oldest fetchedAt of the account's readings, for "as of HH:mm".
    var asOf: Date?
    /// Worst freshness across the account's windows.
    var freshness: PetUIFreshness
    var errorMessage: String?

    /// Groups readings per account, Claude accounts first, then the others by label.
    static func rows(from readings: [PetUsageReading]) -> [UsageAccountRow] {
        var order: [String] = []
        var groups: [String: [PetUsageReading]] = [:]
        for r in readings {
            let key = "\(r.provider)|\(r.accountId)"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(r)
        }
        let rows = order.compactMap { key -> UsageAccountRow? in
            guard let rs = groups[key], let first = rs.first else { return nil }
            let primary = rs.filter { $0.usedPercent != nil }.max { $0.usedPercent! < $1.usedPercent! }
                ?? rs.first { $0.isBilling && $0.freshness != .error } ?? first
            let hasValue = rs.contains { $0.usedPercent != nil || ($0.isBilling && $0.detail != nil) }
            let freshness: PetUIFreshness =
                rs.contains { $0.freshness == .error } && !hasValue ? .error
                : rs.contains { $0.freshness != .fresh } ? .stale : .fresh
            return UsageAccountRow(
                id: key, provider: first.provider, label: first.label, primary: primary,
                // Arrival order (the data layer's order). The panel orders windows itself (UsageLayout);
                // a sort by percent here scrambled same-duration windows such as Antigravity's groups.
                windows: rs,
                asOf: rs.compactMap(\.fetchedAt).min(), freshness: freshness,
                errorMessage: rs.compactMap(\.errorMessage).first)
        }
        return rows.sorted { a, b in
            let ac = a.provider == "claude", bc = b.provider == "claude"
            if ac != bc { return ac }
            return a.label.localizedStandardCompare(b.label) == .orderedAscending
        }
    }
}

/// Converts PetCore values to UI models through the contract JSON, so the UI never depends
/// on PetCore's Swift type names. Works for any Encodable that follows CONTRACTS.md.
enum PetUIBridge {
    static func convert<In: Encodable, Out: Decodable>(_ value: In, to: Out.Type = Out.self) throws -> Out {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        return try decoder.decode(Out.self, from: enc.encode(value))
    }

    /// Accepts ISO8601 with or without fractional seconds, or a number (seconds since 1970).
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            if let n = try? c.decode(Double.self) { return Date(timeIntervalSince1970: n) }
            let s = try c.decode(String.self)
            if let date = parseISO(s) { return date }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "bad date \(s)")
        }
        return d
    }()

    static func parseISO(_ s: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let d = plain.date(from: s) { return d }
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return frac.date(from: s)
    }

    /// `pet usage --json` output or a bare array of readings.
    static func readings(fromJSON data: Data) throws -> [PetUsageReading] {
        struct Wrapped: Decodable { var readings: [PetUsageReading] }
        if let w = try? decoder.decode(Wrapped.self, from: data) { return w.readings }
        return try decoder.decode([PetUsageReading].self, from: data)
    }
}

/// Phase 2: short display label for a PetEvent's `source` (and `type`), shown on bubbles and in Recent.
/// Tolerant on purpose until CONTRACTS v1.3 fixes the source vocabulary: prefixes are matched, and an
/// unknown source is shown as itself.
enum PetSourceLabel {
    static func label(source: String, type: String = "") -> String {
        let s = source.lowercased()
        if type == "usage.alert" || s == "agentpet" || s.hasPrefix("usage") { return "Usage" }
        if s.hasPrefix("claude") { return "Claude" }
        if s.hasPrefix("codex") { return "Codex" }
        if s.hasPrefix("github") || s == "gh" { return "GitHub" }
        if s.hasPrefix("railway") { return "Railway" }
        if s.hasPrefix("cursor") { return "Cursor" }
        if s.hasPrefix("grok") { return "Grok" }
        if s.hasPrefix("calendar") { return "Calendar" }
        if s == "kairo" { return "Kairo" }
        if s == "cli" { return "CLI" }
        return source
    }
}

/// Phase 2: one line of the panel's "Recent" list.
struct RecentEvent: Identifiable, Equatable {
    let id: String
    let at: Date
    let sourceLabel: String
    let title: String
    let priority: PetUIPriority
}

// MARK: - Daily history (CONTRACTS v1.4 section 3b, from `codexbar cost`)

enum PetCostState: String, Sendable {
    case ok, noHistory, error
}

/// How a history series maps to accounts. Unknown values decode as `combined`, the safe reading:
/// a combined series is never drawn as if it belonged to one account.
enum PetCostAttribution: String, Sendable {
    case account, combined, unattributed
}

struct PetDailyUsage: Decodable, Sendable, Equatable {
    /// YYYY-MM-DD, local day as CodexBar reports it.
    var date: String
    var totalTokens: Int
    var costUSD: Double?

    init(date: String, totalTokens: Int, costUSD: Double?) {
        self.date = date; self.totalTokens = totalTokens; self.costUSD = costUSD
    }

    private enum CodingKeys: String, CodingKey { case date, totalTokens, costUSD }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(String.self, forKey: .date)
        totalTokens = (try? c.decodeIfPresent(Int.self, forKey: .totalTokens)) ?? 0
        costUSD = try? c.decodeIfPresent(Double.self, forKey: .costUSD)
    }
}

struct PetCostSeries: Decodable, Sendable, Equatable, Identifiable {
    var provider: String
    var accountId: String?
    var label: String
    var state: PetCostState
    var attribution: PetCostAttribution
    var days: [PetDailyUsage]
    var fetchedAt: Date?
    var errorMessage: String?
    var sources: [String]

    var id: String { "\(provider)|\(accountId ?? attribution.rawValue)|\(sources.joined(separator: ","))" }

    /// Combined and unattributed series never belong to one account card.
    var isPerAccount: Bool { attribution == .account && accountId != nil }

    init(provider: String, accountId: String? = nil, label: String, state: PetCostState = .ok,
         attribution: PetCostAttribution = .combined, days: [PetDailyUsage] = [], fetchedAt: Date? = nil,
         errorMessage: String? = nil, sources: [String] = []) {
        self.provider = provider; self.accountId = accountId; self.label = label; self.state = state
        self.attribution = attribution; self.days = days; self.fetchedAt = fetchedAt
        self.errorMessage = errorMessage; self.sources = sources
    }

    private enum CodingKeys: String, CodingKey {
        case provider, accountId, label, state, attribution, days, fetchedAt, errorMessage, sources
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decode(String.self, forKey: .provider)
        accountId = try c.decodeIfPresent(String.self, forKey: .accountId)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? provider.capitalized
        let rawState = (try? c.decodeIfPresent(String.self, forKey: .state)) ?? nil
        state = rawState.flatMap(PetCostState.init(rawValue:)) ?? .error
        let rawAttr = (try? c.decodeIfPresent(String.self, forKey: .attribution)) ?? nil
        attribution = rawAttr.flatMap(PetCostAttribution.init(rawValue:)) ?? .combined
        days = (try? c.decodeIfPresent([PetDailyUsage].self, forKey: .days)) ?? []
        fetchedAt = try? c.decodeIfPresent(Date.self, forKey: .fetchedAt)
        errorMessage = try? c.decodeIfPresent(String.self, forKey: .errorMessage)
        sources = (try? c.decodeIfPresent([String].self, forKey: .sources)) ?? []
    }
}

// MARK: - Phase 3: pomodoro and next calendar event (shapes proposed in HANDOFF, decoded leniently)

/// A running pomodoro. nil = stopped.
struct PetPomodoroUIState: Decodable, Sendable, Equatable {
    enum Phase: String, Sendable { case work, rest }
    var phase: Phase
    var endsAt: Date

    init(phase: Phase, endsAt: Date) { self.phase = phase; self.endsAt = endsAt }

    private enum CodingKeys: String, CodingKey { case phase, endsAt, endAt, ends }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = ((try? c.decodeIfPresent(String.self, forKey: .phase)) ?? nil)?.lowercased() ?? "work"
        phase = (raw == "break" || raw == "rest" || raw == "shortbreak" || raw == "longbreak") ? .rest : .work
        if let d = try? c.decodeIfPresent(Date.self, forKey: .endsAt) { endsAt = d }
        else if let d = try? c.decodeIfPresent(Date.self, forKey: .endAt) { endsAt = d }
        else { endsAt = try c.decode(Date.self, forKey: .ends) }
    }

    func remaining(at now: Date) -> TimeInterval { max(0, endsAt.timeIntervalSince(now)) }

    /// "24:59"; minutes keep counting past 59 ("75:00") for long sessions.
    static func mmss(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.up))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

/// The next calendar event within 12 h. nil = calendar off, no permission, or nothing coming.
struct PetCalendarUIEvent: Decodable, Sendable, Equatable {
    var title: String
    var startsAt: Date
    var endsAt: Date?

    init(title: String, startsAt: Date, endsAt: Date? = nil) {
        self.title = title; self.startsAt = startsAt; self.endsAt = endsAt
    }

    private enum CodingKeys: String, CodingKey { case title, startsAt, start, startDate, endsAt, end, endDate }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? nil ?? "Event"
        if let d = try? c.decodeIfPresent(Date.self, forKey: .startsAt) { startsAt = d }
        else if let d = try? c.decodeIfPresent(Date.self, forKey: .startDate) { startsAt = d }
        else { startsAt = try c.decode(Date.self, forKey: .start) }
        endsAt = ((try? c.decodeIfPresent(Date.self, forKey: .endsAt)) ?? nil)
            ?? ((try? c.decodeIfPresent(Date.self, forKey: .endDate)) ?? nil)
            ?? ((try? c.decodeIfPresent(Date.self, forKey: .end)) ?? nil)
    }

    static let horizon: TimeInterval = 12 * 3600
    /// Without an end time, an event counts as "now" for 5 minutes after it starts.
    static let noEndGrace: TimeInterval = 5 * 60

    /// The panel line, or nil when it must be hidden (more than 12 h away, or already over).
    func line(at now: Date) -> (title: String, when: String)? {
        let until = startsAt.timeIntervalSince(now)
        if until > Self.horizon { return nil }
        if until <= 0 {
            let end = endsAt ?? startsAt.addingTimeInterval(Self.noEndGrace)
            return end > now ? (title, "now") : nil
        }
        let m = Int((until / 60).rounded(.up))
        if m < 60 { return (title, "in \(m) min") }
        let h = m / 60, r = m % 60
        return (title, r == 0 ? "in \(h) h" : "in \(h) h \(r) min")
    }
}
