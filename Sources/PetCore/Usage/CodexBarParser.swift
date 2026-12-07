import Foundation

/// One account as one CodexBar entry reports it, before merging and labeling.
public struct RawAccount: Sendable, Hashable {
    public struct Window: Sendable, Hashable {
        public var kind: String
        public var usedPercent: Double
        public var resetsAt: Date?
    }

    public var provider: String
    public var accountId: String
    public var email: String?
    public var windows: [Window]
    public var billingDetail: String?
    public var updatedAt: Date?
}

/// Result of one CodexBar invocation (one provider, with or without --all-accounts).
public struct FetchResult: Sendable {
    public var provider: String
    public var allAccounts: Bool
    public var accounts: [RawAccount]
    public var errors: [String]
    public var fetchedAt: Date
    public var durationMs: Int

    public init(provider: String, allAccounts: Bool = false, accounts: [RawAccount], errors: [String], fetchedAt: Date, durationMs: Int = 0) {
        self.provider = provider
        self.allAccounts = allAccounts
        self.accounts = accounts
        self.errors = errors
        self.fetchedAt = fetchedAt
        self.durationMs = durationMs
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
            if let err = entry["error"] as? [String: Any] {
                let msg = (err["message"] as? String) ?? "unknown error"
                if allAccountsRun, benignAllAccountsErrors.contains(where: { msg.lowercased().contains($0) }) { continue }
                errors.append(Redact.message(msg))
                continue
            }
            guard let usage = entry["usage"] as? [String: Any] else { continue }
            // Args errors report provider "cli"; otherwise trust the entry, falling back to the request.
            let p = (entry["provider"] as? String).flatMap { $0 == "cli" ? nil : $0 } ?? provider
            if let a = account(from: usage, provider: p) { accounts.append(a) }
        }
        return (accounts, errors)
    }

    static func account(from usage: [String: Any], provider: String) -> RawAccount? {
        let identity = usage["identity"] as? [String: Any]
        let email = ((usage["accountEmail"] as? String) ?? (identity?["accountEmail"] as? String))?.lowercased()
        let org = (usage["accountOrganization"] as? String) ?? (identity?["accountOrganization"] as? String)
        let accountId: String
        if let email, email.contains("@") { accountId = email }
        else if let org, !org.isEmpty { accountId = "org:\(org.lowercased())" }
        else { accountId = "default" }

        var windows: [RawAccount.Window] = []
        for slot in ["primary", "secondary", "tertiary"] {
            guard let w = usage[slot] as? [String: Any], let pct = number(w["usedPercent"]) else { continue }
            let minutes = number(w["windowMinutes"]).map { Int($0) }
            windows.append(.init(kind: WindowKind.from(minutes: minutes, slot: slot), usedPercent: pct,
                                 resetsAt: (w["resetsAt"] as? String).flatMap(ISO8601.parse)))
        }
        let billing = windows.isEmpty ? billingDetail(usage["providerCost"] as? [String: Any]) : nil
        guard !windows.isEmpty || billing != nil else { return nil }
        return RawAccount(provider: provider, accountId: accountId, email: email, windows: windows,
                          billingDetail: billing, updatedAt: (usage["updatedAt"] as? String).flatMap(ISO8601.parse))
    }

    /// "USD 42.50 of 50.00 used", or "USD 3.20 used" when there is no limit.
    static func billingDetail(_ cost: [String: Any]?) -> String? {
        guard let cost, let used = number(cost["used"]) else { return nil }
        let cur = (cost["currencyCode"] as? String) ?? ""
        let limit = number(cost["limit"]) ?? 0
        let u = String(format: "%.2f", used)
        let prefix = cur.isEmpty ? "" : "\(cur) "
        return limit > 0 ? "\(prefix)\(u) of \(String(format: "%.2f", limit)) used" : "\(prefix)\(u) used"
    }

    static func number(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s) }
        return nil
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
