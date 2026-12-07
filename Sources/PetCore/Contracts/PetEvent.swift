import Foundation

/// CONTRACTS.md section 2. Everything the pet reacts to.
public struct PetEvent: Codable, Sendable, Hashable, Identifiable {
    public enum Anim: String, Codable, Sendable, CaseIterable { case idle, alert, roar, celebrate, sleep, wake }
    public enum Priority: String, Codable, Sendable, CaseIterable { case low, normal, high }

    public var id: String
    public var type: String
    public var source: String
    public var title: String
    public var body: String
    public var anim: Anim
    public var priority: Priority
    public var dedupeKey: String?
    public var ttlSeconds: Int?

    public static let defaultTTL = 300
    /// CONTRACTS v1.3 source list. Unknown (but well-formed) sources are accepted and shown as `cli`.
    /// v1.6 adds `calendar` (NextEventMonitor reminders).
    public static let knownSources: Set<String> = ["claude", "codex", "github", "railway", "usage", "cli", "calendar"]
    public static let knownTypes: Set<String> = [
        "usage.alert", "agent.done", "agent.waiting", "ci.result", "review.requested",
        "deploy.result", "calendar.next", "pomodoro.tick", "notify",
    ]

    public init(id: String = UUID().uuidString, type: String = "notify", source: String = "cli", title: String,
                body: String = "", anim: Anim = .alert, priority: Priority = .normal,
                dedupeKey: String? = nil, ttlSeconds: Int? = nil) {
        self.id = id
        self.type = type
        self.source = source
        self.title = title
        self.body = body
        self.anim = anim
        self.priority = priority
        self.dedupeKey = dedupeKey
        self.ttlSeconds = ttlSeconds
    }

    public var effectiveTTL: Int { ttlSeconds ?? Self.defaultTTL }

    /// Unknown types are shown as `notify`.
    public var displayType: String { Self.knownTypes.contains(type) ? type : "notify" }

    /// Validates and normalizes an incoming event: truncates title/body, clamps TTL.
    /// Returns an error string for events that must be rejected.
    public func normalized() -> Result<PetEvent, EventError> {
        var e = self
        e.title = e.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !e.title.isEmpty else { return .failure(.init("missing title")) }
        guard !e.id.isEmpty else { return .failure(.init("missing id")) }
        let src = e.source.lowercased()
        guard src.range(of: "^[a-z0-9-]{1,32}$", options: .regularExpression) != nil else {
            return .failure(.init("bad source: use [a-z0-9-]{1,32}"))
        }
        e.source = Self.knownSources.contains(src) ? src : "cli"
        if e.title.count > 120 { e.title = String(e.title.prefix(119)) + "…" }
        if e.body.count > 1000 { e.body = String(e.body.prefix(999)) + "…" }
        if let t = e.ttlSeconds { e.ttlSeconds = min(86400, max(1, t)) }
        return .success(e)
    }
}

public struct EventError: Error, Sendable, Equatable, CustomStringConvertible {
    public var description: String
    public init(_ d: String) { description = d }
}
