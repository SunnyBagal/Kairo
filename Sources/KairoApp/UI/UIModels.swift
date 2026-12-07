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
