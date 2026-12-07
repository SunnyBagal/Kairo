import Foundation

/// One account as one CodexBar entry reports it, before merging and labeling.
public struct RawAccount: Sendable, Hashable {
    public struct Window: Sendable, Hashable {
        public var kind: String
        public var usedPercent: Double
        public var resetsAt: Date?
        /// CodexBar slot this came from: primary | secondary | tertiary (CONTRACTS v1.4).
        public var slot: String? = nil
        /// CodexBar's own name for the slot (`rateWindowLabels`), e.g. "Session", "Weekly". Validated, short.
        public var title: String? = nil
        /// v1.5: model group of an `extraRateWindows` entry ("Gemini", "Claude/GPT"): its title minus the duration words.
        public var group: String? = nil
    }

    public var provider: String
    public var accountId: String
    public var email: String?
    public var windows: [Window]
    public var billingDetail: String?
    public var updatedAt: Date?
    /// CodexBar marked this entry as cached/stale, or it came from the app cache.
    public var cached: Bool = false
    /// CodexBar's reported age of the data, if any.
    public var ageSeconds: Double? = nil
    /// Validated organization id, kept even when an email is the account id (used for aliasing).
    public var orgId: String? = nil
    /// v1.8: plan as CodexBar reports it (`loginMethod`, else `planObservation.rawPlan`), e.g. "Pro", "plus". Validated, short.
    public var plan: String? = nil

    /// Accounts without a validated email or organization id: shown, never alerted.
    public var isIdentified: Bool { accountId != Self.unidentified }
    public static let unidentified = "unidentified"
}

/// Result of one CodexBar invocation (one provider, with or without --all-accounts).
public struct FetchResult: Sendable {
    public var provider: String
    public var allAccounts: Bool
    public var accounts: [RawAccount]
    public var errors: [String]
    public var fetchedAt: Date
    public var durationMs: Int
    /// false when the invocation failed (nonzero exit, timeout, launch error). Rows from a failed
    /// invocation are shown but can never alert.
    public var succeeded: Bool

    public init(provider: String, allAccounts: Bool = false, accounts: [RawAccount], errors: [String], fetchedAt: Date,
                durationMs: Int = 0, succeeded: Bool = true) {
        self.provider = provider
        self.allAccounts = allAccounts
        self.accounts = accounts
        self.errors = errors
        self.fetchedAt = fetchedAt
        self.durationMs = durationMs
        self.succeeded = succeeded
    }
}

/// Parses `codexbar --format json` output. Loose: unknown fields are ignored and one bad entry never
/// drops the others.
public enum CodexBarParser {
    static let benignAllAccountsErrors = ["does not support token accounts", "no token accounts configured"]

    public static func parse(_ data: Data, provider: String, allAccountsRun: Bool) -> (accounts: [RawAccount], errors: [String]) {
        guard !data.isEmpty else { return ([], ["no output from codexbar"]) }
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            return ([], ["codexbar output is not JSON"])
        }
        let entries: [[String: Any]]
        if let arr = root as? [[String: Any]] { entries = arr }
        else if let obj = root as? [String: Any] { entries = [obj] }
        else { return ([], ["codexbar output has an unexpected shape"]) }

        var accounts: [RawAccount] = []
        var errors: [String] = []
        for entry in entries {
            if entry["error"] != nil, !(entry["error"] is NSNull) {
                let err = entry["error"] as? [String: Any]
                let msg = (err?["message"] as? String) ?? (entry["error"] as? String) ?? "unknown error"
                if allAccountsRun, benignAllAccountsErrors.contains(where: { msg.lowercased().contains($0) }) { continue }
                errors.append(Redact.message(msg))
                continue
            }
            guard let usage = entry["usage"] as? [String: Any] else { continue }
            // Args errors report provider "cli"; otherwise trust the entry, falling back to the request.
            let p = (entry["provider"] as? String).flatMap { $0 == "cli" ? nil : $0 } ?? provider
            if var a = account(from: usage, provider: p) {
                if let titles = entry["rateWindowLabels"] as? [String: Any] {
                    for i in a.windows.indices {
                        a.windows[i].title = a.windows[i].slot.flatMap { validTitle(titles[$0]) }
                    }
                }
                a.cached = isCached(entry) || isCached(usage)
                a.ageSeconds = number(entry["ageSeconds"]) ?? number(usage["ageSeconds"])
                accounts.append(a)
            }
        }
        return (accounts, errors)
    }

    static func account(from usage: [String: Any], provider: String) -> RawAccount? {
        let identity = usage["identity"] as? [String: Any]
        let email = validEmail((usage["accountEmail"] as? String) ?? (identity?["accountEmail"] as? String))
        let org = validOrg((usage["accountOrganization"] as? String) ?? (identity?["accountOrganization"] as? String))
        let accountId = email ?? org.map { "org:\($0)" } ?? RawAccount.unidentified

        var windows: [RawAccount.Window] = []
        var slotMinutes: [Int?] = []
        for slot in ["primary", "secondary", "tertiary"] {
            guard let w = usage[slot] as? [String: Any], let pct = percent(w["usedPercent"]) else { continue }
            let minutes = windowMinutes(w)
            var kind = WindowKind.from(minutes: minutes, slot: slot)
            // Two distinct quotas with the same duration must not overwrite each other.
            if windows.contains(where: { $0.kind == kind }) { kind = "\(kind)-\(slot)" }
            windows.append(.init(kind: kind, usedPercent: pct, resetsAt: resetDate(w["resetsAt"]), slot: slot))
            slotMinutes.append(minutes)
        }
        // v1.5: `extraRateWindows` (Antigravity: one entry per model group and duration). Each becomes its own
        // window, kind "<duration>-<group slug>". A slot window with the same duration, reset and percent is the
        // same quota seen twice, so the titled extra entry replaces it.
        for (i, item) in ((usage["extraRateWindows"] as? [[String: Any]]) ?? []).enumerated() {
            guard let w = item["window"] as? [String: Any], let pct = percent(w["usedPercent"]) else { continue }
            let minutes = windowMinutes(w)
            let reset = resetDate(w["resetsAt"])
            let title = validTitle(item["title"])
            let group = title.flatMap(groupName)
            let base = WindowKind.from(minutes: minutes, slot: "extra")
            var kind = "\(base)-\(group.map(slug) ?? "x\(i)")"
            if windows.contains(where: { $0.kind == kind }) { kind += "-\(i)" }
            if let dup = windows.indices.first(where: { j in
                windows[j].slot != "extra" && j < slotMinutes.count && slotMinutes[j] == minutes
                    && windows[j].resetsAt == reset && windows[j].usedPercent == pct
            }) {
                windows.remove(at: dup)
                slotMinutes.remove(at: dup)
            }
            windows.append(.init(kind: kind, usedPercent: pct, resetsAt: reset, slot: "extra", title: title, group: group))
        }
        let billing = windows.isEmpty ? billingDetail(usage["providerCost"] as? [String: Any]) : nil
        guard !windows.isEmpty || billing != nil else { return nil }
        var account = RawAccount(provider: provider, accountId: accountId, email: email, windows: windows,
                                 billingDetail: billing, updatedAt: (usage["updatedAt"] as? String).flatMap(ISO8601.parse))
        account.orgId = org
        account.plan = validTitle(usage["loginMethod"]) ?? validTitle(identity?["loginMethod"])
            ?? validTitle((usage["planObservation"] as? [String: Any])?["rawPlan"])
        return account
    }

    static func windowMinutes(_ w: [String: Any]) -> Int? {
        number(w["windowMinutes"]).flatMap { $0 >= 1 && $0 <= 10_000_000 ? Int($0) : nil }
    }

    /// A reset before 2001 (CodexBar sends 1970-01-01 for a window that has not started) means "no reset yet".
    static func resetDate(_ any: Any?) -> Date? {
        guard let d = (any as? String).flatMap(ISO8601.parse), d.timeIntervalSince1970 > 978_307_200 else { return nil }
        return d
    }

    /// "Gemini 5-hour" -> "Gemini", "Claude/GPT weekly" -> "Claude/GPT". nil if nothing is left.
    static func groupName(_ title: String) -> String? {
        let drop: Set<String> = ["5-hour", "5h", "hour", "hours", "weekly", "week", "daily", "day", "session", "window", "limit"]
        let words = title.split(separator: " ").filter { !drop.contains($0.lowercased()) }
        let g = words.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return g.isEmpty ? nil : g
    }

    /// "Claude/GPT" -> "claude-gpt". Stable: it is part of the alert key.
    static func slug(_ s: String) -> String {
        let parts = s.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) })
        return String(parts.joined(separator: "-").prefix(32))
    }

    /// 1...40 chars, letters/digits/space and a little punctuation, no emails or paths.
    static func validTitle(_ any: Any?) -> String? {
        guard let s = (any as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty, s.count <= 40,
              !s.hasPrefix("/"), !s.hasPrefix("~"), !s.contains("//"),
              s.range(of: "^[\\p{L}\\p{N} ()+.,:&'/-]+$", options: .regularExpression) != nil else { return nil }
        return s
    }

    /// "USD 42.50 of 50.00 used", or "USD 3.20 used" when there is no limit.
    static func billingDetail(_ cost: [String: Any]?) -> String? {
        guard let cost, let used = number(cost["used"]), used >= 0, used < 1e12 else { return nil }
        let cur = (cost["currencyCode"] as? String) ?? ""
        let limit = number(cost["limit"]).flatMap { $0 >= 0 && $0 < 1e12 ? $0 : nil } ?? 0
        let u = String(format: "%.2f", used)
        let prefix = cur.isEmpty ? "" : "\(cur) "
        return limit > 0 ? "\(prefix)\(u) of \(String(format: "%.2f", limit)) used" : "\(prefix)\(u) used"
    }

    /// Finite numbers only; JSON booleans are not numbers.
    static func number(_ any: Any?) -> Double? {
        let v: Double?
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            v = n.doubleValue
        } else if let s = any as? String {
            v = Double(s)
        } else {
            v = nil
        }
        guard let v, v.isFinite else { return nil }
        return v
    }

    /// A usage percentage: finite, 0...1000.
    static func percent(_ any: Any?) -> Double? {
        guard let v = number(any), v >= 0, v <= 1000 else { return nil }
        return v
    }

    static let emailRegex = try! NSRegularExpression(pattern: "^[a-z0-9._%+-]+@[a-z0-9.-]+\\.[a-z]{2,}$")

    static func validEmail(_ s: String?) -> String? {
        guard let e = s?.trimmingCharacters(in: .whitespaces).lowercased(), e.count <= 254,
              emailRegex.firstMatch(in: e, range: NSRange(e.startIndex..., in: e)) != nil else { return nil }
        return e
    }

    /// Organization ids: [A-Za-z0-9_-]{1,64}, lowercased. Anything else is not an identity.
    static func validOrg(_ s: String?) -> String? {
        guard let o = s?.lowercased(), o.range(of: "^[a-z0-9_-]{1,64}$", options: .regularExpression) != nil else { return nil }
        return o
    }

    static func isCached(_ d: [String: Any]) -> Bool {
        if (d["stale"] as? Bool) == true || (d["cached"] as? Bool) == true || (d["isStale"] as? Bool) == true { return true }
        if let src = (d["source"] as? String)?.lowercased(), src.contains("cache") || src == "codexbar-app" { return true }
        return false
    }
}

public enum Redact {
    static let emailPattern = try! NSRegularExpression(pattern: "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}")
    static let tokenPattern = try! NSRegularExpression(pattern: "(sk-[A-Za-z0-9_-]{8,}|eyJ[A-Za-z0-9_-]{10,}|[A-Za-z0-9_-]{40,})")

    /// Strips emails and token-looking strings, flattens newlines, caps at 240 chars.
    public static func message(_ s: String) -> String {
        var out = s
        for re in [emailPattern, tokenPattern] {
            out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "<redacted>")
        }
        out = out.replacingOccurrences(of: "\n", with: " ")
        return out.count > 240 ? String(out.prefix(239)) + "…" : out
    }
}
