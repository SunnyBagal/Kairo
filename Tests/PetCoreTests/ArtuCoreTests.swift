import Foundation
import Testing
@testable import PetCore

// Seeded by Artu 1 to verify PetCore against CONTRACTS.md v1. Codex (tests lane) owns this file from here.

enum TH {
    static let now = ISO8601.parse("2026-12-07T15:35:00Z")!
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let fake = repo.appendingPathComponent("scripts/fake-codexbar").path
    static let cfg = PetConfig(labels: ["work@example.com": "Work", "personal@example.com": "Personal"])

    static func fixture(_ name: String) -> Data {
        try! Data(contentsOf: Bundle.module.url(forResource: "Fixtures/codexbar/\(name)", withExtension: nil)!)
    }

    /// Short temp dir (socket paths are limited to 104 bytes).
    static func tempDir() -> URL {
        let dir = URL(fileURLWithPath: "/tmp").appendingPathComponent("apt-\(UUID().uuidString.prefix(8))")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func result(_ fixture: String, provider: String, all: Bool = false, at: Date = now) -> FetchResult {
        let (a, e) = CodexBarParser.parse(Self.fixture(fixture), provider: provider, allAccountsRun: all)
        return FetchResult(provider: provider, allAccounts: all, accounts: a, errors: e, fetchedAt: at)
    }

    static func account(_ provider: String = "claude", email: String = "work@example.com", pct: Double, kind: String = "5h",
                        resetsAt: String? = "2026-12-07T17:00:00Z", updatedAt: Date? = now) -> RawAccount {
        RawAccount(provider: provider, accountId: email.lowercased(), email: email.lowercased(),
                   windows: [.init(kind: kind, usedPercent: pct, resetsAt: resetsAt.flatMap(ISO8601.parse))],
                   billingDetail: nil, updatedAt: updatedAt)
    }

    static func fetch(_ accounts: [RawAccount], provider: String = "claude", errors: [String] = [], at: Date = now) -> FetchResult {
        FetchResult(provider: provider, accounts: accounts, errors: errors, fetchedAt: at)
    }

    static func run(_ prev: PetState, _ results: [FetchResult], cfg: PetConfig = cfg, at: Date = now) -> UsageEngine.Output {
        UsageEngine.run(previous: prev, results: results, config: cfg, now: at)
    }

    static func run(_ results: [FetchResult], cfg: PetConfig = cfg, at: Date = now) -> UsageEngine.Output {
        UsageEngine.run(previous: PetState(), results: results, config: cfg, now: at)
    }
}

// MARK: - Alert rules, one test per line of the spec

@Suite struct AlertRules {
    @Test func keyIsProviderAccountKindResetMinute() {
        #expect(UsageEngine.alertKey(provider: "claude", accountId: "work@example.com", windowKind: "5h",
                                     resetsAt: ISO8601.parse("2026-12-07T17:00:42Z")) == "claude|work@example.com|5h|2026-12-07T17:00Z")
        #expect(UsageEngine.alertKey(provider: "x", accountId: "a", windowKind: "weekly", resetsAt: nil) == "x|a|weekly|none")
    }

    @Test func accountIdIsEmailLowercasedElseOrgNeverToken() {
        let (claude, _) = CodexBarParser.parse(TH.fixture("claude-all.json"), provider: "claude", allAccountsRun: true)
        #expect(claude.map(\.accountId) == ["personal@example.com", "work@example.com"])
        let noEmail = #"[{"provider":"grok","usage":{"accountOrganization":"ORG-1","primary":{"usedPercent":5,"windowMinutes":10080}}}]"#
        #expect(CodexBarParser.parse(Data(noEmail.utf8), provider: "grok", allAccountsRun: false).accounts.first?.accountId == "org:org-1")
    }

    @Test func firesOnFirstFreshReadingAtThreshold() {
        let out = TH.run([TH.fetch([TH.account(pct: 90)])])
        #expect(out.crossings.map(\.message) == ["Claude Work has used 90% of its 5-hour limit"])
        #expect(out.alertEvent != nil)
    }

    @Test func belowThresholdIsSilent() {
        #expect(TH.run([TH.fetch([TH.account(pct: 89.99)])]).alertEvent == nil)
    }

    @Test func jump89To94Fires() {
        let a = TH.run([TH.fetch([TH.account(pct: 89)])])
        #expect(a.alertEvent == nil)
        let b = TH.run(a.state, [TH.fetch([TH.account(pct: 94)])])
        #expect(b.crossings.map(\.message) == ["Claude Work has used 94% of its 5-hour limit"])
    }

    @Test func sameKeyAgainIsSilent() {
        let a = TH.run([TH.fetch([TH.account(pct: 94)])])
        for pct in [94.0, 97, 100, 91] {
            #expect(TH.run(a.state, [TH.fetch([TH.account(pct: pct)])]).alertEvent == nil)
        }
    }

    @Test func resetSecondsJitterIsSameKey() {
        let a = TH.run([TH.fetch([TH.account(pct: 94, resetsAt: "2026-12-07T17:00:03Z")])])
        let b = TH.run(a.state, [TH.fetch([TH.account(pct: 95, resetsAt: "2026-12-07T17:00:58Z")])])
        #expect(a.alertEvent != nil && b.alertEvent == nil)
    }

    @Test func newResetsAtIsNewKeyEligibleAgain() {
        let a = TH.run([TH.fetch([TH.account(pct: 94)])])
        let later = ISO8601.parse("2026-12-07T18:00:00Z")!
        let b = TH.run(a.state, [TH.fetch([TH.account(pct: 92, resetsAt: "2026-12-07T22:00:00Z", updatedAt: later)], at: later)], at: later)
        #expect(b.crossings.map(\.key) == ["claude|work@example.com|5h|2026-12-07T22:00Z"])
    }

    @Test func severalCrossingsOneEventOneMessageEach() throws {
        var work = TH.account(pct: 94)
        work.windows.append(.init(kind: "weekly", usedPercent: 91.7, resetsAt: ISO8601.parse("2026-12-11T09:00:00Z")))
        let codex = TH.account("codex", email: "personal@example.com", pct: 99)
        let out = TH.run([TH.fetch([work]), TH.fetch([codex], provider: "codex")])
        let e = try #require(out.alertEvent)
        #expect(e.type == "usage.alert" && e.anim == .roar && e.priority == .high && e.source == "usage")
        #expect(e.body.split(separator: "\n").map(String.init) == [
            "Claude Work has used 94% of its 5-hour limit",
            "Claude Work has used 91% of its weekly limit",
            "Codex Personal has used 99% of its 5-hour limit",
        ])
        #expect(e.dedupeKey == out.crossings.map(\.key).sorted().joined(separator: ","))
    }

    @Test func staleReadingNeverAlertsButIsShown() throws {
        let out = TH.run([TH.fetch([TH.account(pct: 99, updatedAt: TH.now.addingTimeInterval(-3600))])])
        #expect(out.alertEvent == nil && out.state.firedAlerts.isEmpty)
        let r = try #require(out.readings.first)
        #expect(r.freshness == .stale && r.errorMessage != nil && r.usedPercent == 99)
    }

    @Test func erroredFetchShowsLastGoodAsOfWithErrorAndNeverAlerts() throws {
        let earlier = TH.now.addingTimeInterval(-600)
        var state = TH.run([TH.fetch([TH.account(pct: 85, updatedAt: earlier)], at: earlier)], at: earlier).state
        // Even a cached value >= threshold must not alert.
        state.lastGood[0].usedPercent = 99
        let out = TH.run(state, [TH.fetch([], errors: ["timed out after 20s"])])
        #expect(out.alertEvent == nil)
        let r = try #require(out.readings.first { $0.label == "Claude Work" })
        #expect(r.freshness == .stale && r.errorMessage == "timed out after 20s" && r.fetchedAt == earlier && r.usedPercent == 99)
    }

    @Test func providerErrorWithNoAccountIsAnErrorRow() throws {
        // Cursor is off by default since v1.5; this checks the generic error row with it re-enabled.
        var cfg = TH.cfg
        cfg.providers = cfg.providers.map { var p = $0; if p.id == "cursor" { p.enabled = true }; return p }
        let out = TH.run(PetState(), [TH.result("live-cursor.json", provider: "cursor")], cfg: cfg)
        let r = try #require(out.readings.first)
        #expect(r.provider == "cursor" && r.freshness == .error && r.usedPercent == nil && r.accountId == "unknown")
        #expect(r.errorMessage?.hasPrefix("No Cursor session found") == true)
    }

    @Test func restoredReadingsAreAlwaysStale() {
        let s = TH.run([TH.fetch([TH.account(pct: 99)])]).state
        #expect(UsageEngine.readingsFromState(s, config: TH.cfg).allSatisfy { $0.freshness == .stale })
    }

    @Test func windowAlreadyResetDoesNotAlert() {
        #expect(TH.run([TH.fetch([TH.account(pct: 99, resetsAt: "2026-12-07T15:00:00Z")])]).alertEvent == nil)
    }

    @Test func sameAccountTwoSourcesIsOneAccountOneAlert() {
        let a = TH.account(email: "Work@Example.com", pct: 93, updatedAt: TH.now.addingTimeInterval(-60))
        let b = TH.account(pct: 95, resetsAt: "2026-12-07T17:00:30Z")
        let out = TH.run([TH.fetch([a]), TH.fetch([b])])
        #expect(out.crossings.map(\.message) == ["Claude Work has used 95% of its 5-hour limit"])
        #expect(out.readings.filter { $0.accountId == "work@example.com" }.count == 1)
    }

    @Test func plainAndAllAccountsFixturesMerge() {
        let out = TH.run([TH.result("claude.json", provider: "claude"), TH.result("claude-all.json", provider: "claude", all: true)])
        #expect(Set(out.readings.map(\.label)) == ["Claude Personal", "Claude Work"])
        #expect(out.readings.count == 4)
        #expect(out.crossings.map(\.message) == ["Claude Work has used 94% of its 5-hour limit"])
    }

    @Test func thresholdIsConfigurable() {
        var c = TH.cfg
        c.threshold = 70
        let out = TH.run([TH.result("claude.json", provider: "claude")], cfg: c)
        #expect(out.crossings.map(\.message) == [
            "Claude Personal has used 73% of its 5-hour limit",
            "Claude Personal has used 75% of its weekly limit",
        ])
    }

    @Test func labelsByEmailCaseInsensitiveAndDisambiguated() {
        let c = PetConfig(labels: ["WORK@example.com": "Work"])
        let n = UsageEngine.labels(for: [("claude", "work@example.com", nil), ("codex", "a@x.com", nil), ("codex", "b@x.com", nil)], config: c)
        #expect(n["claude|work@example.com"] == "Claude Work")
        #expect(n["codex|a@x.com"] == "Codex (a)" && n["codex|b@x.com"] == "Codex (b)")
    }

    @Test func billingOnlyIsShownAndNeverAlerts() throws {
        var c = TH.cfg
        c.threshold = 1
        let r = TH.result("grok-billing-only.json", provider: "grok")
        let fresh = FetchResult(provider: "grok", accounts: r.accounts.map { var a = $0; a.updatedAt = TH.now; return a }, errors: [], fetchedAt: TH.now)
        let out = TH.run([fresh], cfg: c)
        let row = try #require(out.readings.first)
        #expect(row.windowKind == "billing" && row.usedPercent == nil && row.detail == "USD 42.50 of 50.00 used")
        #expect(out.alertEvent == nil)
    }

    @Test func firedKeysSurviveRestart() throws {
        let dir = TH.tempDir()
        let store = StateStore(url: dir.appendingPathComponent("state.json"))
        let a = TH.run(store.load(), [TH.fetch([TH.account(pct: 94)])])
        try store.save(a.state)
        let b = TH.run(StateStore(url: dir.appendingPathComponent("state.json")).load(), [TH.fetch([TH.account(pct: 96)])])
        #expect(a.alertEvent != nil && b.alertEvent == nil)
    }

    @Test func oldFiredKeysArePruned() {
        var s = PetState()
        s.firedAlerts["claude|w|5h|2026-11-20T10:00Z"] = ISO8601.parse("2026-11-20T08:00:00Z")
        s.firedAlerts["claude|w|5h|2026-12-07T17:00Z"] = TH.now
        #expect(Array(TH.run(s, []).state.firedAlerts.keys) == ["claude|w|5h|2026-12-07T17:00Z"])
    }

    @Test func windowKindsAndMessages() {
        #expect(WindowKind.from(minutes: 300, slot: "primary") == "5h")
        #expect(WindowKind.from(minutes: 10080, slot: "x") == "weekly")
        #expect(WindowKind.from(minutes: 43200, slot: "x") == "30d")
        #expect(WindowKind.from(minutes: 45, slot: "x") == "45m")
        #expect(WindowKind.from(minutes: nil, slot: "tertiary") == "tertiary")
        #expect(UsageEngine.message(label: "Claude Work", usedPercent: 94.9, windowKind: "5h") == "Claude Work has used 94% of its 5-hour limit")
        #expect(WindowKind.humanName("30d") == "30-day")
    }
}

// MARK: - CodexBar parsing (real redacted output)

@Suite struct Parsing {
    @Test func liveFixturesParse() {
        let claude = CodexBarParser.parse(TH.fixture("live-claude.json"), provider: "claude", allAccountsRun: false)
        #expect(claude.accounts.count == 1 && claude.accounts[0].windows.map(\.kind) == ["5h", "weekly"] && claude.errors.isEmpty)
        let codex = CodexBarParser.parse(TH.fixture("live-codex-all.json"), provider: "codex", allAccountsRun: true)
        #expect(codex.accounts.count == 1 && codex.errors.isEmpty)
        let grok = CodexBarParser.parse(TH.fixture("live-grok.json"), provider: "grok", allAccountsRun: false)
        #expect(grok.accounts.first?.windows.first?.kind == "weekly" && grok.accounts.first?.billingDetail == nil)
        let cursor = CodexBarParser.parse(TH.fixture("live-cursor.json"), provider: "cursor", allAccountsRun: false)
        #expect(cursor.accounts.isEmpty && cursor.errors.count == 1)
    }

    @Test func benignAllAccountsErrorsAreIgnored() {
        for f in ["live-claude-all.json", "live-cursor-all.json", "live-grok-all.json", "unsupported-all.json"] {
            let r = CodexBarParser.parse(TH.fixture(f), provider: "x", allAccountsRun: true)
            #expect(r.errors.isEmpty, "\(f)")
        }
        #expect(CodexBarParser.parse(TH.fixture("no-token-accounts.json"), provider: "grok", allAccountsRun: false).errors.count == 1)
    }

    @Test func garbageIsAnErrorNotACrash() {
        #expect(CodexBarParser.parse(Data("nope".utf8), provider: "x", allAccountsRun: false).errors == ["codexbar output is not JSON"])
        #expect(CodexBarParser.parse(Data(), provider: "x", allAccountsRun: false).errors == ["no output from codexbar"])
    }

    @Test func redactsEmailsAndTokens() {
        let s = Redact.message("user a.b@corp.io failed with token sk-abcdefghijklmnop and eyJhbGciOiJIUzI1NiJ9xx")
        #expect(!s.contains("@corp.io") && !s.contains("sk-abc") && !s.contains("eyJhbG"))
    }

    @Test func fixturesContainNoRealIdentifiers() throws {
        let dir = TH.repo.appendingPathComponent("Tests/PetCoreTests/Fixtures/codexbar")
        let files = try FileManager.default.subpathsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }
        let re = try NSRegularExpression(pattern: "[A-Za-z0-9._%+-]+@([A-Za-z0-9.-]+\\.[A-Za-z]{2,})")
        for f in files {
            let s = try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8)
            for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                #expect(String(s[Range(m.range(at: 1), in: s)!]).lowercased() == "example.com", "\(f)")
            }
        }
    }
}

// MARK: - Fetcher with the fake binary: per-source timeouts

@Suite(.serialized) struct Fetching {
    func fakeDir(_ files: [String: String]) -> URL {
        let d = TH.tempDir()
        for (name, body) in files { try! body.write(to: d.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        return d
    }

    @Test func slowSourceTimesOutAloneAndDoesNotDelayOthers() async throws {
        let ok = String(decoding: TH.fixture("live-codex.json"), as: UTF8.self)
        let d = fakeDir(["codex.json": ok, "claude.json": ok, "claude.sleep": "5"])
        // Scoped per test (no process-wide setenv): suites run in parallel.
        var env = ProcessInfo.processInfo.environment
        env["FAKE_CODEXBAR_DIR"] = d.path
        var cfg = PetConfig(fetchTimeoutSeconds: 1, providers: [.init(id: "claude"), .init(id: "codex")])
        cfg.fetchTimeoutSeconds = 1
        let start = Date()
        let results = await UsageFetcher(codexbarPath: TH.fake, environment: env).fetchAll(cfg)
        let elapsed = Date().timeIntervalSince(start)
        #expect(elapsed < 3, "took \(elapsed)s")
        let claude = try #require(results.first { $0.provider == "claude" })
        let codex = try #require(results.first { $0.provider == "codex" })
        #expect(claude.errors == ["timed out after 1s"])
        #expect(codex.errors.isEmpty && codex.accounts.count == 1)
        #expect(codex.durationMs < 900)
    }

    @Test func allAccountsRunsAsSeparateInvocation() async {
        let d = fakeDir(["claude.json": String(decoding: TH.fixture("claude.json"), as: UTF8.self),
                         "claude-all.json": String(decoding: TH.fixture("claude-all.json"), as: UTF8.self)])
        // Scoped per test (no process-wide setenv): suites run in parallel.
        var env = ProcessInfo.processInfo.environment
        env["FAKE_CODEXBAR_DIR"] = d.path
        let results = await UsageFetcher(codexbarPath: TH.fake, environment: env).fetchAll(PetConfig(providers: [.init(id: "claude", allAccounts: true)]))
        #expect(results.map(\.allAccounts) == [false, true])
        #expect(results[1].accounts.count == 2)
    }

    @Test func disabledProvidersAreNotFetched() async {
        let results = await UsageFetcher(codexbarPath: TH.fake).fetchAll(PetConfig(providers: [.init(id: "gemini", enabled: false), .init(id: "devin", enabled: false)]))
        #expect(results.isEmpty)
        #expect(PetConfig().enabledProviders.map(\.id) == ["claude", "codex", "grok", "antigravity"])
    }

    @Test func missingBinaryIsAnErrorPerProvider() async {
        let results = await UsageFetcher(codexbarPath: "/nonexistent/codexbar").fetchAll(PetConfig(providers: [.init(id: "claude")]))
        #expect(results.count == 1 && results[0].errors.first?.hasPrefix("codexbar not found at") == true && !results[0].succeeded)
    }

    @Test func monitorEndToEndWithDemoFixtures() async throws {
        let home = TH.tempDir()
        try #"{"labels":{"work@example.com":"Work","personal@example.com":"Personal"}}"#
            .write(to: home.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        // Scoped per test (no process-wide setenv): suites run in parallel.
        var env = ProcessInfo.processInfo.environment
        env["FAKE_CODEXBAR_FRESH"] = "1"
        env["FAKE_CODEXBAR_DIR"] = TH.repo.appendingPathComponent("Tests/PetCoreTests/Fixtures/codexbar/demo").path
        let m = UsageMonitor(paths: PetPaths(root: home), fetcher: UsageFetcher(codexbarPath: TH.fake, environment: env))
        let first = try #require(await m.refresh())
        #expect(first.alertEvent?.body == "Claude Work has used 94% of its 5-hour limit")
        // v1.5 defaults: Antigravity on (one unidentified login -> "default"), Cursor off.
        #expect(first.readings.contains { $0.provider == "antigravity" && $0.accountId == "default" && $0.freshness == .fresh })
        #expect(!first.readings.contains { $0.provider == "cursor" })
        let second = try #require(await m.refresh())
        #expect(second.alertEvent == nil)
        // State on disk survives a new monitor (restart) and restored readings are stale.
        let restarted = UsageMonitor(paths: PetPaths(root: home), fetcher: UsageFetcher(codexbarPath: TH.fake, environment: env))
        #expect(await restarted.readings.allSatisfy { $0.freshness == .stale })
        #expect(await restarted.state.firedAlerts.count == 1)
    }
}

// MARK: - Config, state, dedupe

@Suite struct ConfigAndState {
    @Test func configDefaultsAndPartialFile() throws {
        let c = try JSONDecoder().decode(PetConfig.self, from: Data(#"{"threshold":80,"labels":{"w@example.com":"Work"}}"#.utf8))
        #expect(c.threshold == 80 && c.refreshSeconds == 300 && c.fetchTimeoutSeconds == 20)
        #expect(c.label(forEmail: "W@Example.com") == "Work")
        #expect(c.providers.filter { !$0.enabled }.map(\.id) == ["cursor", "gemini", "devin"])
        #expect(c.enabledProviders.map(\.id) == ["claude", "codex", "grok", "antigravity"])
    }

    @Test func invalidConfigFallsBackAndIsNotOverwritten() throws {
        let home = TH.tempDir()
        let url = home.appendingPathComponent("config.json")
        try "{ broken".write(to: url, atomically: true, encoding: .utf8)
        let (c, err) = PetConfig.load(paths: PetPaths(root: home))
        #expect(c == PetConfig() && err != nil)
        #expect(try String(contentsOf: url, encoding: .utf8) == "{ broken")
    }

    @Test func atomicWriteLeavesNoTempFiles() throws {
        let dir = TH.tempDir()
        let store = StateStore(url: dir.appendingPathComponent("state.json"))
        for i in 0..<20 { try store.save(PetState(firedAlerts: ["k\(i)": TH.now])) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["state.json"])
        #expect(store.load().firedAlerts.count == 1)
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("state.json").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func corruptStateIsSetAside() throws {
        let dir = TH.tempDir()
        try "garbage".write(to: dir.appendingPathComponent("state.json"), atomically: true, encoding: .utf8)
        #expect(StateStore(url: dir.appendingPathComponent("state.json")).load() == PetState())
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("state.json.corrupt").path))
    }

    @Test func dedupeWithinTTLOnly() {
        var f = DedupeFilter()
        let e = PetEvent(title: "t", dedupeKey: "k", ttlSeconds: 60)
        let first = f.accept(e, now: TH.now)
        let dup = f.accept(e, now: TH.now.addingTimeInterval(30))
        let afterTTL = f.accept(e, now: TH.now.addingTimeInterval(61))
        let noKey1 = f.accept(PetEvent(title: "no key"), now: TH.now)
        let noKey2 = f.accept(PetEvent(title: "no key"), now: TH.now)
        #expect(first && !dup && afterTTL && noKey1 && noKey2)
    }

    @Test func eventValidation() {
        #expect((try? PetEvent(title: "  ").normalized().get()) == nil)
        #expect((try? PetEvent(source: "Bad Source!", title: "x").normalized().get()) == nil)
        let long = try! PetEvent(title: String(repeating: "a", count: 300), body: String(repeating: "b", count: 5000), ttlSeconds: 999_999).normalized().get()
        #expect(long.title.count == 120 && long.body.count == 1000 && long.ttlSeconds == 86400)
    }
}

// MARK: - Socket + CLI

@Suite(.serialized) struct Transport {
    @Test func roundTripEventStatusUsageAndBadRequest() async throws {
        let dir = TH.tempDir()
        let path = dir.appendingPathComponent("pet.sock").path
        let server = PetServer(path: path) { req in
            switch req.op {
            case .event: return WireAck(ok: true, op: .event, id: req.event?.id, duplicate: false)
            case .usage: return WireAck(ok: true, op: .usage, readings: [])
            default: return WireAck(ok: true, op: req.op)
            }
        }
        try server.start()
        defer { server.stop() }
        let ack = try PetClient.send(WireRequest(op: .event, event: PetEvent(id: "abc", title: "hi")), socketPath: path)
        #expect(ack.ok && ack.id == "abc" && ack.duplicate == false && ack.v == 1)
        #expect(try PetClient.send(WireRequest(op: .usage), socketPath: path).readings == [])

        // Raw bad line gets a single error ack line.
        let reply = try rawExchange(path, "{not json}\n")
        #expect(reply.contains(#""ok":false"#) && reply.hasSuffix("\n"))

        // A second server must not steal a live socket.
        #expect(throws: SocketError.self) { try PetServer(path: path) { _ in .failure("x") }.start() }
    }

    @Test func clientFailsFastWithNoServer() {
        let start = Date()
        #expect(throws: (any Error).self) { try PetClient.send(WireRequest(op: .ping), socketPath: "/tmp/apt-none-\(UUID().uuidString.prefix(6)).sock") }
        #expect(Date().timeIntervalSince(start) < 0.6)
    }

    @Test func clientGivesUpOnSilentServerWithinOneSecond() throws {
        let path = TH.tempDir().appendingPathComponent("s.sock").path
        // Listener that accepts and never answers.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = try SockAddr.make(path)
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        listen(fd, 4)
        defer { close(fd); unlink(path) }
        let start = Date()
        #expect(throws: (any Error).self) { try PetClient.send(WireRequest(op: .ping), socketPath: path) }
        #expect(Date().timeIntervalSince(start) < 1.3)
    }

    @Test func cliAlwaysExitsZeroAndFallsBackFast() throws {
        let bin = TH.repo.appendingPathComponent(".build/debug/pet").path
        try #require(FileManager.default.isExecutableFile(atPath: bin), "build the pet CLI first")
        let home = TH.tempDir()
        let log = home.appendingPathComponent("fallback.log").path
        func run(_ args: [String]) throws -> (Int32, String, TimeInterval) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = args
            p.environment = ["AGENTPET_HOME": home.path, "AGENTPET_FALLBACK_LOG": log]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            let t = Date()
            try p.run()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), Date().timeIntervalSince(t))
        }
        let (code, _, secs) = try run(["notify", "--title", #"He said "hi" \o/"#, "--body", "line1\nline2"])
        #expect(code == 0 && secs < 1.0)
        let script = try String(contentsOfFile: log, encoding: .utf8)
        #expect(script == #"display notification "line1 line2" with title "AgentPet: He said \"hi\" \\o/""# + "\n")
        #expect(try run(["status"]).1 == "AgentPet: not running\n")
        #expect(try run(["usage", "--json"]).1.contains(#""running" : false"#))
        #expect(try run(["bogus", "--nope"]).0 == 0)
        #expect(try run(["notify"]).0 == 0)
    }

    func rawExchange(_ path: String, _ line: String) throws -> String {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = try SockAddr.make(path)
        guard SockAddr.connect(fd, &addr) == 0 else { throw SocketError.closed }
        _ = line.withCString { write(fd, $0, strlen($0)) }
        let data = try readLine(fd, deadline: Date().addingTimeInterval(1))
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}

// MARK: - Codex review fixes (HANDOFF "Codex review", commit 6c7f390)

@Suite struct ReviewFixes {
    @Test func unidentifiedAccountIsShownButNeverAlerts() {
        let raw = #"[{"provider":"claude","usage":{"accountEmail":"not-an-email","updatedAt":"2026-12-07T15:34:00Z","primary":{"usedPercent":99,"windowMinutes":300,"resetsAt":"2026-12-07T17:00:00Z"}}}]"#
        let (a, _) = CodexBarParser.parse(Data(raw.utf8), provider: "claude", allAccountsRun: false)
        #expect(a.first?.accountId == "unidentified")
        let out = TH.run([FetchResult(provider: "claude", accounts: a, errors: [], fetchedAt: TH.now)])
        #expect(out.alertEvent == nil && out.readings.first?.usedPercent == 99)
    }

    @Test func missingOrFutureUpdatedAtNeverAlerts() {
        #expect(TH.run([TH.fetch([TH.account(pct: 99, updatedAt: nil)])]).alertEvent == nil)
        #expect(TH.run([TH.fetch([TH.account(pct: 99, updatedAt: TH.now.addingTimeInterval(3600))])]).alertEvent == nil)
    }

    @Test func failedInvocationRowsNeverAlert() {
        var r = TH.fetch([TH.account(pct: 99)], errors: ["codexbar exited 1"])
        r.succeeded = false
        let out = TH.run([r])
        #expect(out.alertEvent == nil && out.readings.first?.freshness == .stale)
    }

    @Test func cachedEntriesNeverAlert() {
        let raw = #"[{"provider":"claude","source":"codexbar-app","usage":{"accountEmail":"work@example.com","updatedAt":"2026-12-07T15:34:00Z","primary":{"usedPercent":99,"windowMinutes":300,"resetsAt":"2026-12-07T17:00:00Z"}}}]"#
        let (a, _) = CodexBarParser.parse(Data(raw.utf8), provider: "claude", allAccountsRun: false)
        #expect(a.first?.cached == true)
        #expect(TH.run([FetchResult(provider: "claude", accounts: a, errors: [], fetchedAt: TH.now)]).alertEvent == nil)
    }

    @Test func badNumbersAreDropped() {
        let raw = #"[{"provider":"x","usage":{"accountEmail":"a@example.com","primary":{"usedPercent":true},"secondary":{"usedPercent":"NaN"},"tertiary":{"usedPercent":-5}}}]"#
        #expect(CodexBarParser.parse(Data(raw.utf8), provider: "x", allAccountsRun: false).accounts.isEmpty)
    }

    @Test func sameDurationWindowsDoNotCollide() {
        let raw = #"[{"provider":"x","usage":{"accountEmail":"a@example.com","primary":{"usedPercent":10,"windowMinutes":300},"secondary":{"usedPercent":20,"windowMinutes":300}}}]"#
        #expect(CodexBarParser.parse(Data(raw.utf8), provider: "x", allAccountsRun: false).accounts.first?.windows.map(\.kind) == ["5h", "5h-secondary"])
    }

    @Test func staleWindowShowsLastGoodWithOriginalTime() throws {
        let earlier = TH.now.addingTimeInterval(-600)
        let first = TH.run([TH.fetch([TH.account(pct: 50, updatedAt: earlier)], at: earlier)], at: earlier)
        // Now the same account comes back with an hour-old reading (stale): keep showing the last good one.
        let out = TH.run(first.state, [TH.fetch([TH.account(pct: 70, updatedAt: TH.now.addingTimeInterval(-3600))])])
        let r = try #require(out.readings.first)
        #expect(r.usedPercent == 50 && r.fetchedAt == earlier && r.freshness == .stale && r.errorMessage != nil)
        #expect(out.state.lastGood.first?.usedPercent == 50)
    }

    @Test func lastGoodHasNoAgeLimit() {
        var s = PetState()
        var r = UsageReading(provider: "claude", accountId: "work@example.com", label: "x", windowKind: "5h", usedPercent: 10,
                             resetsAt: nil, fetchedAt: TH.now.addingTimeInterval(-30 * 86400), freshness: .fresh)
        s.lastGood = [r]
        let out = TH.run(s, [TH.fetch([], errors: ["timed out after 20s"])])
        r.freshness = .stale
        #expect(out.readings.first?.usedPercent == 10 && out.state.lastGood.count == 1)
    }

    @Test func noResetKeyRemainsDisarmedWithoutAFreshLowReading() {
        let a = TH.run([TH.fetch([TH.account(pct: 95, resetsAt: nil)])])
        #expect(a.alertEvent != nil)
        let muchLater = TH.now.addingTimeInterval(30 * 86400)
        let b = TH.run(a.state, [TH.fetch([TH.account(pct: 96, resetsAt: nil, updatedAt: muchLater)], at: muchLater)], at: muchLater)
        #expect(b.alertEvent == nil && b.state.firedAlerts.count == 1)
    }

    @Test func duplicateProviderIdsAndTimeoutCap() throws {
        let c = try JSONDecoder().decode(PetConfig.self, from: Data(#"{"fetchTimeoutSeconds":90,"providers":[{"id":"claude"},{"id":"claude","enabled":false}]}"#.utf8))
        #expect(c.providers.count == 1 && c.providers[0].enabled && c.fetchTimeoutSeconds == 20)
        _ = TH.run([TH.fetch([TH.account(pct: 1)])], cfg: c)  // must not trap
    }

    @Test func sandboxBlocksWritesToAgentDirs() async throws {
        let home = TH.tempDir()
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        let script = home.appendingPathComponent("probe.sh")
        try "#!/bin/sh\ntouch \"$1/.codex/probe\" 2>/dev/null && echo wrote || echo blocked\n".write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
        let (exe, args) = try #require(ReadOnlyLaunch.wrap(bin: script.path, arguments: [home.path], home: home.path))
        let r = await ProcessRunner().run(executable: exe, arguments: args, environment: ReadOnlyLaunch.environment(), timeout: 5)
        #expect(String(decoding: r.stdout, as: UTF8.self) == "blocked\n")
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex/probe").path))
        #expect(ReadOnlyLaunch.environment(base: [:])["CODEXBAR_DISABLE_KEYCHAIN_ACCESS"] == "1")
    }
}

@Suite(.serialized) struct SocketFixes {
    func server() throws -> (PetServer, String) {
        let path = TH.tempDir().appendingPathComponent("p.sock").path
        let s = PetServer(path: path) { _ in WireAck(ok: true, op: .ping) }
        try s.start()
        return (s, path)
    }

    func exchange(_ path: String, _ bytes: String, closeWrite: Bool = true) throws -> String? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = try SockAddr.make(path)
        guard SockAddr.connect(fd, &addr) == 0 else { return nil }
        _ = bytes.withCString { write(fd, $0, strlen($0)) }
        if closeWrite { shutdown(fd, SHUT_WR) }
        return (try? readLine(fd, deadline: Date().addingTimeInterval(2))).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test func unterminatedFrameIsRejected() throws {
        let (s, path) = try server()
        defer { s.stop() }
        #expect(try exchange(path, #"{"v":1,"op":"ping"}"#) == nil)
        #expect(try exchange(path, #"{"v":1,"op":"ping"}"# + "\n")?.contains(#""ok":true"#) == true)
    }

    @Test func wrongVersionIsRejected() throws {
        let (s, path) = try server()
        defer { s.stop() }
        #expect(try exchange(path, #"{"v":2,"op":"ping"}"# + "\n")?.contains("unsupported version") == true)
    }

    @Test func lineJustOverLimitIsRejected() throws {
        let (s, path) = try server()
        defer { s.stop() }
        let body = String(repeating: "a", count: maxLineBytes + 10)
        #expect(try exchange(path, #"{"v":1,"op":"ping","x":""# + body + "\"}\n")?.contains("too long") == true)
    }

    @Test func regularFileAtSocketPathIsNeverDeleted() throws {
        let path = TH.tempDir().appendingPathComponent("p.sock").path
        try "precious".write(toFile: path, atomically: true, encoding: .utf8)
        #expect(throws: SocketError.self) { try PetServer(path: path) { _ in .failure("x") }.start() }
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "precious")
    }
}
