import Foundation

/// CONTRACTS.md section 3. One account x one rate window.
public struct UsageReading: Codable, Sendable, Hashable, Identifiable {
    public enum Freshness: String, Codable, Sendable { case fresh, stale, error }

    public var provider: String
    public var accountId: String
    public var label: String
    public var windowKind: String
    public var usedPercent: Double?
    public var resetsAt: Date?
    public var fetchedAt: Date
    public var freshness: Freshness
    public var detail: String?
    public var errorMessage: String?
    /// v1.4: CodexBar slot (primary | secondary | tertiary); nil for billing, error rows and pre-v1.4 state.
    public var slot: String?
    /// v1.4: CodexBar's own name for the slot (`rateWindowLabels`: "Session", "Weekly"), when it sends one.
    public var slotLabel: String?
    /// v1.5: model group of an `extraRateWindows` entry ("Gemini", "Claude/GPT"); slot is then "extra".
    public var windowGroup: String?
    /// v1.8: the account's plan as CodexBar reports it ("Pro", "plus", "SuperGrok"); nil when not reported.
    public var plan: String?

    /// v1.8: window length in minutes, from `windowKind` ("5h" 300, "weekly" 10080, "30d", "5h-gemini" 300).
    /// nil for billing, error rows and slot-only kinds. Always encoded; ignored on decode.
    public var windowMinutes: Int? { WindowKind.minutes(windowKind) }

    /// v1.5: row title. By duration first: 300 min -> "5-hour", 10080 min -> "Weekly" (CodexBar's "Session" becomes
    /// "5-hour"), with the model group in front when there is one ("Gemini 5-hour"). Any other duration: CodexBar's
    /// label, else derived ("2-day"). Always encoded; ignored on decode.
    public var windowLabel: String { WindowKind.label(windowKind, slot: slot, slotLabel: slotLabel, group: windowGroup) }

    public init(provider: String, accountId: String, label: String, windowKind: String, usedPercent: Double?,
                resetsAt: Date?, fetchedAt: Date, freshness: Freshness, detail: String? = nil, errorMessage: String? = nil,
                slot: String? = nil, slotLabel: String? = nil, windowGroup: String? = nil) {
        self.provider = provider
        self.accountId = accountId
        self.label = label
        self.windowKind = windowKind
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.fetchedAt = fetchedAt
        self.freshness = freshness
        self.detail = detail
        self.errorMessage = errorMessage
        self.slot = slot
        self.slotLabel = slotLabel
        self.windowGroup = windowGroup
    }

    public var id: String { "\(provider)|\(accountId)|\(windowKind)" }
    public var accountKey: String { "\(provider)|\(accountId)" }
    public var isBilling: Bool { windowKind == WindowKind.billing }

    // Explicit coding so nil optionals are written as null (stable shape for producers and the CLI).
    enum CodingKeys: String, CodingKey {
        case provider, accountId, label, windowKind, usedPercent, resetsAt, fetchedAt, freshness, detail, errorMessage
        case slot, slotLabel, windowGroup, windowLabel, plan, windowMinutes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decode(String.self, forKey: .provider)
        accountId = try c.decode(String.self, forKey: .accountId)
        label = try c.decode(String.self, forKey: .label)
        windowKind = try c.decode(String.self, forKey: .windowKind)
        usedPercent = try c.decodeIfPresent(Double.self, forKey: .usedPercent)
        resetsAt = try c.decodeIfPresent(Date.self, forKey: .resetsAt)
        fetchedAt = try c.decode(Date.self, forKey: .fetchedAt)
        freshness = try c.decode(Freshness.self, forKey: .freshness)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        slot = try c.decodeIfPresent(String.self, forKey: .slot)  // windowLabel is derived; ignored on decode
        slotLabel = try c.decodeIfPresent(String.self, forKey: .slotLabel)
        windowGroup = try c.decodeIfPresent(String.self, forKey: .windowGroup)
        plan = try c.decodeIfPresent(String.self, forKey: .plan)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(provider, forKey: .provider)
        try c.encode(accountId, forKey: .accountId)
        try c.encode(label, forKey: .label)
        try c.encode(windowKind, forKey: .windowKind)
        try c.encode(usedPercent, forKey: .usedPercent)
        try c.encode(resetsAt, forKey: .resetsAt)
        try c.encode(fetchedAt, forKey: .fetchedAt)
        try c.encode(freshness, forKey: .freshness)
        try c.encode(detail, forKey: .detail)
        try c.encode(errorMessage, forKey: .errorMessage)
        try c.encode(slot, forKey: .slot)
        try c.encode(slotLabel, forKey: .slotLabel)
        try c.encode(windowGroup, forKey: .windowGroup)
        try c.encode(windowLabel, forKey: .windowLabel)
        try c.encode(plan, forKey: .plan)
        try c.encode(windowMinutes, forKey: .windowMinutes)
    }
}

public enum WindowKind {
    public static let billing = "billing"
    public static let none = "none"

    /// 300 -> 5h, 10080 -> weekly, n*1440 -> nd, n*60 -> nh, else nm. No minutes: the CodexBar slot.
    public static func from(minutes: Int?, slot: String) -> String {
        guard let m = minutes, m > 0 else { return slot }
        if m == 10080 { return "weekly" }
        if m % 1440 == 0 { return "\(m / 1440)d" }
        if m % 60 == 0 { return "\(m / 60)h" }
        return "\(m)m"
    }

    /// For alert messages: 5h -> "5-hour", weekly -> "weekly", 2d -> "2-day", 45m -> "45-minute".
    /// v1.8: inverse of `from(minutes:)` for the duration part (before any "-group" suffix).
    /// "5h" 300, "weekly" 10080, "<n>d" n*1440, "<n>h" n*60, "<n>m" n. nil for slots, billing, none.
    public static func minutes(_ kind: String) -> Int? {
        let base = String(kind.split(separator: "-").first ?? Substring(kind))
        if base == "weekly" { return 10080 }
        guard let unit = base.last, let n = Int(base.dropLast()), n > 0 else { return nil }
        switch unit {
        case "d": return n * 1440
        case "h": return n * 60
        case "m": return n
        default: return nil
        }
    }

    public static func humanName(_ kind: String) -> String {
        if kind == "weekly" { return "weekly" }
        if let n = Int(kind.dropLast()) {
            switch kind.last {
            case "d": return "\(n)-day"
            case "h": return "\(n)-hour"
            case "m": return "\(n)-minute"
            default: break
            }
        }
        return kind
    }

    /// Panel name for a window: "5-hour session", "Weekly", "2-day", "Billing", "No data"; the CodexBar slot
    /// ("Primary") when there is no duration; " (tertiary)" etc. when two quotas share a duration.
    /// v1.5 row title (CONTRACTS section 3): duration first, then group, then CodexBar's label.
    public static func label(_ kind: String, slot: String?, slotLabel: String?, group: String?) -> String {
        if kind == billing { return "Billing" }
        if kind == none { return "No data" }
        let base = kind.split(separator: "-", maxSplits: 1).first.map(String.init) ?? kind
        let duration: String? = base == "5h" ? "5-hour" : base == "weekly" ? "Weekly" : nil
        if let d = duration {
            if let g = group { return "\(g) \(d)" }
            if base == kind { return d }
            // Two quotas of one duration without a group: tell them apart by CodexBar's label, else the slot.
            if let l = slotLabel { return "\(CodexBarParser.groupName(l) ?? l) \(d)" }
            return label(kind, slot: slot)
        }
        if let l = slotLabel { return l }
        if let g = group { return "\(g) \(label(base, slot: slot))" }
        return label(kind, slot: slot)
    }

    public static func label(_ kind: String, slot: String?) -> String {
        if kind == billing { return "Billing" }
        if kind == none { return "No data" }
        var base = kind
        var suffix = ""
        if let dash = kind.firstIndex(of: "-") {
            base = String(kind[..<dash])
            suffix = " (\(kind[kind.index(after: dash)...]))"
        }
        let name: String
        switch base {
        case "primary", "secondary", "tertiary": name = base.prefix(1).uppercased() + base.dropFirst()
        case "weekly": name = "Weekly"
        case "5h" where (slot ?? "primary") == "primary": name = "5-hour session"
        default:
            let h = humanName(base)
            name = h.prefix(1).uppercased() + h.dropFirst()
        }
        return name + suffix
    }

    /// Sort order for the panel: shortest window first, billing last.
    public static func sortRank(_ kind: String) -> Int {
        if let dash = kind.firstIndex(of: "-"), kind != billing {
            return sortRank(String(kind[..<dash]))
        }
        if kind == "weekly" { return 10080 }
        if kind == billing { return Int.max - 1 }
        if let n = Int(kind.dropLast()) {
            switch kind.last {
            case "d": return n * 1440
            case "h": return n * 60
            case "m": return n
            default: break
            }
        }
        return Int.max - 2
    }
}

public enum ProviderNames {
    public static func display(_ id: String) -> String {
        switch id {
        case "claude": return "Claude"
        case "codex": return "Codex"
        case "cursor": return "Cursor"
        case "gemini": return "Gemini"
        case "grok": return "Grok"
        case "devin": return "Devin"
        case "antigravity": return "Antigravity"
        default: return id.prefix(1).uppercased() + id.dropFirst()
        }
    }
}
