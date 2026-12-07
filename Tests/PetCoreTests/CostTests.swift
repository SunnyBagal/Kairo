import Foundation
import Testing
@testable import PetCore

// Artu 1, Phase 2.5 (CONTRACTS v1.4): cost history, Claude per-account attribution, "not set up" card,
// window slots and labels. Codex may extend.

enum CT {
    static let today = ISO8601.parse("2026-12-07T12:00:00Z")!
    static var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    static let cfg = PetConfig(labels: ["work@example.com": "Work", "personal@example.com": "Personal"])
    /// Pinned: other suites setenv FAKE_CODEXBAR_DIR for the whole process.
    static func env(claudeHome: String? = nil) -> [String: String] {
        var e = ProcessInfo.processInfo.environment
        e["FAKE_CODEXBAR_DIR"] = TH.repo.appendingPathComponent("Tests/PetCoreTests/Fixtures/codexbar/demo").path
        e["AGENTPET_HOME"] = "/nonexistent-agentpet-home"
        e["AGENTPET_CLAUDE_HOME"] = claudeHome
        return e
    }

    /// Fake home with Claude config dirs. `dirs`: name -> account email (nil: no .claude.json).
    static func home(_ dirs: [(String, String?)], withProjects: Bool = true) -> String {
        let h = TH.tempDir().path
        let fm = FileManager.default
        for (name, email) in dirs {
            let d = "\(h)/\(name)"
            try! fm.createDirectory(atPath: withProjects ? "\(d)/projects" : d, withIntermediateDirectories: true)
            guard let email else { continue }
            let file = name == ".claude" ? "\(h)/.claude.json" : "\(d)/.claude.json"
            let json = #"{"oauthAccount":{"emailAddress":"\#(email)","organizationType":"claude_pro"},"other":"x"}"#
            fm.createFile(atPath: file, contents: Data(json.utf8))
        }
        return h
    }
}

@Suite struct CostParserTests {
    @Test func parsesRealClaudeOutput() {
        let p = CostParser.parse(TH.fixture("live-cost-claude-.claude.json"), provider: "claude", accountId: "personal@example.com")
        #expect(p.error == nil)
        #expect(p.days.count == 7)
        #expect(p.days.first?.date == "2026-12-01")
        #expect(p.days.allSatisfy { $0.accountId == "personal@example.com" && $0.provider == "claude" })
        let total = p.days.compactMap(\.costUSD).reduce(0, +)
        #expect(abs(total - 248.18) < 0.01)
        let d = p.days[1]
        #expect(d.totalTokens == 347_041_103)
        #expect(d.cacheReadTokens > 0 && d.cacheCreationTokens > 0 && d.outputTokens > 0)
    }

    @Test func codexHasNoCacheCreationAndGapsAreZeroFilled() {
        let p = CostParser.parse(TH.fixture("live-cost-codex.json"), provider: "codex", accountId: nil)
        #expect(p.error == nil)
        #expect(p.days.count == 5)
        #expect(p.days.allSatisfy { $0.cacheCreationTokens == 0 })
        let filled = CostParser.fill(p.days, provider: "codex", accountId: nil, count: 7, today: CT.today, calendar: CT.utc)
        #expect(filled.map(\.date) == ["2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04", "2026-12-05", "2026-12-06", "2026-12-07"])
        let gap = filled.first { $0.date == "2026-12-06" }!
        #expect(gap.totalTokens == 0 && gap.costUSD == 0)
    }

    @Test func errorsAreReportedNotParsed() {
        let cursor = CostParser.parse(TH.fixture("live-cost-cursor.json"), provider: "cursor", accountId: nil)
        #expect(cursor.days.isEmpty)
        #expect(cursor.error?.hasPrefix("No Cursor session found") == true)
        #expect((cursor.error?.count ?? 999) <= 241)
        let grok = CostParser.parse(TH.fixture("live-cost-grok.json"), provider: "grok", accountId: nil)
        #expect(grok.error?.contains("only supported") == true)
        #expect(CostParser.parse(Data(), provider: "claude", accountId: nil).error != nil)
        #expect(CostParser.parse(Data("{}".utf8), provider: "claude", accountId: nil).error != nil)
    }

    @Test func hostileValuesAreDropped() {
        let json = #"[{"provider":"claude","daily":[{"date":"../etc","totalTokens":5},{"date":"2026-12-01","totalTokens":-4,"inputTokens":true,"totalCost":"9"},{"date":"2026-12-02","totalTokens":1e300,"totalCost":-1}]}]"#
        let p = CostParser.parse(Data(json.utf8), provider: "claude", accountId: nil)
        #expect(p.days.map(\.date) == ["2026-12-01", "2026-12-02"])
        #expect(p.days.allSatisfy { $0.totalTokens == 0 && $0.inputTokens == 0 && $0.costUSD == nil }, "\(p.days)")
    }

    @Test func nonUSDIsRejected() {
        let json = #"[{"provider":"claude","currencyCode":"EUR","daily":[{"date":"2026-12-01","totalTokens":5,"totalCost":1}]}]"#
        #expect(CostParser.parse(Data(json.utf8), provider: "claude", accountId: nil).error?.contains("currency") == true)
    }

    @Test func seriesEncodesStableShape() throws {
        let s = CostSeries(provider: "grok", accountId: nil, label: "Grok", state: .noHistory, attribution: .combined)
        let obj = try JSONSerialization.jsonObject(with: PetJSON.encoder().encode(s)) as! [String: Any]
        for k in ["provider", "accountId", "label", "state", "attribution", "days", "fetchedAt", "errorMessage", "sources", "totalCostUSD", "totalTokens"] {
            #expect(obj.keys.contains(k), "missing \(k)")
        }
        #expect(obj["state"] as? String == "noHistory")
        let back = try PetJSON.decoder().decode(CostSeries.self, from: PetJSON.encoder().encode(s))
        #expect(back == s)
    }
}

@Suite struct ClaudeAttributionTests {
    @Test func discoversDirsWithProjectsAndReadsOnlyTheEmail() {
        let h = CT.home([(".claude", "personal@example.com"), (".claude-b", "Work@Example.com"), (".claude-pro-2", "personal@example.com"), (".claude-x", nil)])
        try! FileManager.default.createDirectory(atPath: "\(h)/.claude-noprojects", withIntermediateDirectories: true)
        let dirs = ClaudeConfigDir.discover(home: h)
        #expect(dirs.map(\.name) == [".claude", ".claude-b", ".claude-pro-2", ".claude-x"])
        #expect(dirs.map(\.accountEmail) == ["personal@example.com", "work@example.com", "personal@example.com", nil])
    }

    @Test func devAndTestRunsNeverDiscoverTheRealLogins() {
        #expect(ClaudeConfigDir.discoveryHome(environment: ["AGENTPET_HOME": "/tmp/x"]) == nil)
        #expect(ClaudeConfigDir.discover(configured: nil, environment: ["AGENTPET_HOME": "/tmp/x"]).isEmpty)
        let h = CT.home([(".claude", "personal@example.com")])
        #expect(ClaudeConfigDir.discoveryHome(environment: ["AGENTPET_HOME": "/tmp/x", "AGENTPET_CLAUDE_HOME": h]) == h)
        #expect(ClaudeConfigDir.discover(configured: nil, environment: ["AGENTPET_CLAUDE_HOME": h]).map(\.accountEmail) == ["personal@example.com"])
        #expect(ClaudeConfigDir.discoveryHome(environment: [:]) == NSHomeDirectory())
    }

    @Test func configuredDirsWin() {
        let h = CT.home([(".claude", "personal@example.com"), (".claude-b", "work@example.com")])
        let dirs = ClaudeConfigDir.discover(home: h, configured: ["\(h)/.claude-b"])
        #expect(dirs.map(\.name) == [".claude-b"])
    }

    @Test func oneDirIsOneCombinedSeries() {
        let plan = ClaudeConfigDir.plan([ClaudeConfigDir(path: "/h/.claude", accountEmail: "personal@example.com")])
        #expect(plan.count == 1)
        #expect(plan[0].attribution == .combined && plan[0].accountId == nil)
    }

    @Test func separateDirsSplitByAccountAndUnknownStaysUnattributed() {
        let plan = ClaudeConfigDir.plan([
            ClaudeConfigDir(path: "/h/.claude", accountEmail: "personal@example.com"),
            ClaudeConfigDir(path: "/h/.claude-b", accountEmail: "work@example.com"),
            ClaudeConfigDir(path: "/h/.claude-pro-2", accountEmail: "personal@example.com"),
            ClaudeConfigDir(path: "/h/.claude-x", accountEmail: nil),
        ])
        #expect(plan.map(\.accountId) == ["personal@example.com", "work@example.com", nil])
        #expect(plan.map(\.attribution) == [.account, .account, .unattributed])
        #expect(plan[0].dirs.map(\.name) == [".claude", ".claude-pro-2"])
    }

    /// End to end through the sandbox and the fake CLI: one codexbar run per dir, summed per account.
    @Test func fetcherRunsPerDirAndSumsPerAccount() async throws {
        let h = CT.home([(".claude", "personal@example.com"), (".claude-b", "work@example.com"), (".claude-pro-2", "personal@example.com")])
        var cfg = CT.cfg
        cfg.providers = ["claude", "codex", "cursor", "grok"].map { ProviderSpec(id: $0) }
        let fetcher = CostFetcher(codexbarPath: TH.fake, home: h, environment: CT.env(claudeHome: h))
        let series = await fetcher.fetchAll(cfg, now: CT.today)

        #expect(series.map(\.label) == ["Claude Personal", "Claude Work", "Codex", "Cursor", "Grok"])
        let personal = series[0], work = series[1]
        #expect(personal.state == .ok && personal.attribution == .account && personal.accountId == "personal@example.com", "\(personal.errorMessage ?? "")")
        #expect(personal.sources == [".claude", ".claude-pro-2"])
        #expect(abs((personal.totalCostUSD ?? 0) - 248.18) < 0.01)  // .claude-pro-2 has no days in 7
        #expect(work.sources == [".claude-b"])
        #expect(abs((work.totalCostUSD ?? 0) - 316.32) < 0.01)
        #expect(personal.days.count >= 7 && work.days.allSatisfy { $0.accountId == "work@example.com" })

        #expect(series[2].state == .ok && series[2].attribution == .combined && series[2].accountId == nil)
        #expect(series[3].state == .error && series[3].errorMessage?.contains("No Cursor session") == true)
        #expect(series[4].state == .noHistory && series[4].days.isEmpty && series[4].errorMessage == nil)
    }

    @Test func oneFailingDirFailsTheWholeAccountSeries() async {
        // .claude-zz has no fixture: the fake falls back to cost-claude.json, so instead force a failure with a bad binary.
        let h = CT.home([(".claude", "personal@example.com"), (".claude-b", "work@example.com")])
        var cfg = CT.cfg
        cfg.providers = [ProviderSpec(id: "claude")]
        let series = await CostFetcher(codexbarPath: "/nonexistent/codexbar", home: h).fetchAll(cfg, now: CT.today)
        #expect(series.count == 2)
        #expect(series.allSatisfy { $0.state == .error && $0.days.isEmpty })
    }
}

@Suite(.serialized) struct CostMonitorTests {
    @Test func failedRefreshKeepsLastGoodDaysAndPersists() async throws {
        let root = TH.tempDir()
        let paths = PetPaths(root: root)
        let cfgJSON = #"{"providers":[{"id":"codex"},{"id":"grok"}]}"#
        try Data(cfgJSON.utf8).write(to: paths.configURL)
        let good = CostMonitor(paths: paths, fetcher: CostFetcher(codexbarPath: TH.fake, home: TH.tempDir().path, environment: CT.env()), clock: { CT.today })
        let first = try #require(await good.refresh())
        #expect(first.map(\.state) == [.ok, .noHistory])
        let attrs = try FileManager.default.attributesOfItem(atPath: paths.costURL.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)

        let bad = CostMonitor(paths: paths, fetcher: CostFetcher(codexbarPath: "/nonexistent/codexbar", home: TH.tempDir().path),
                              clock: { CT.today.addingTimeInterval(900) })
        #expect(await bad.series.first?.state == .ok)  // loaded from cost.json
        let second = try #require(await bad.refresh())
        #expect(second[0].state == .error)
        #expect(second[0].days == first[0].days)
        #expect(second[0].fetchedAt == first[0].fetchedAt)
    }
}

@Suite struct NotSetUpCardTests {
    @Test func missingExpectedAccountGetsACardAndNeverAlerts() {
        let personal = TH.account(email: "personal@example.com", pct: 95)
        let out = UsageEngine.run(previous: PetState(), results: [TH.fetch([personal])], config: CT.cfg, now: TH.now,
                                  expectedAccounts: [.init(provider: "claude", accountId: "personal@example.com"),
                                                     .init(provider: "claude", accountId: "Work@Example.com")])
        let work = out.readings.filter { $0.accountId == "work@example.com" }
        #expect(work.count == 1)
        #expect(work[0].label == "Claude Work")
        #expect(work[0].errorMessage == UsageEngine.notSetUp)
        #expect(work[0].usedPercent == nil && work[0].freshness == .error)
        #expect(out.crossings.allSatisfy { $0.reading.accountId == "personal@example.com" })
        #expect(!out.state.lastGood.contains { $0.accountId == "work@example.com" })
        #expect(out.readings.filter { $0.errorMessage == UsageEngine.notSetUp }.count == 1)
    }

    @Test func reportedAccountGetsNoCard() {
        let out = UsageEngine.run(previous: PetState(), results: [TH.result("claude-all.json", provider: "claude", all: true)],
                                  config: CT.cfg, now: TH.now,
                                  expectedAccounts: [.init(provider: "claude", accountId: "work@example.com")])
        #expect(!out.readings.contains { $0.errorMessage == UsageEngine.notSetUp })
    }

    @Test func disabledProviderGetsNoCard() {
        var cfg = CT.cfg
        cfg.providers = [ProviderSpec(id: "codex")]
        let out = UsageEngine.run(previous: PetState(), results: [], config: cfg, now: TH.now,
                                  expectedAccounts: [.init(provider: "claude", accountId: "work@example.com")])
        #expect(out.readings.isEmpty)
    }
}

@Suite struct WindowSlotTests {
    @Test func everyWindowReachesTheReadingsWithSlotAndLabel() {
        let out = UsageEngine.run(previous: PetState(), results: [TH.result("claude-all.json", provider: "claude", all: true)],
                                  config: CT.cfg, now: TH.now)
        for account in ["personal@example.com", "work@example.com"] {
            let rs = out.readings.filter { $0.accountId == account }
            #expect(rs.map(\.windowKind).sorted() == ["5h", "weekly"])
            #expect(rs.first { $0.windowKind == "5h" }?.slot == "primary")
            #expect(rs.first { $0.windowKind == "weekly" }?.slot == "secondary")
            #expect(rs.first { $0.windowKind == "5h" }?.windowLabel == "5-hour")  // v1.5: by duration, not CodexBar's "Session"
            #expect(rs.first { $0.windowKind == "5h" }?.slotLabel == "Session")
            #expect(rs.first { $0.windowKind == "weekly" }?.windowLabel == "Weekly")
            #expect(rs.allSatisfy { $0.resetsAt != nil && $0.usedPercent != nil })
        }
    }

    @Test func tertiaryIsKept() {
        let json = #"[{"provider":"claude","rateWindowLabels":{"primary":"Session","secondary":"Weekly","tertiary":"Opus weekly"},"usage":{"accountEmail":"work@example.com","updatedAt":"2026-12-07T15:34:00Z","primary":{"usedPercent":10,"windowMinutes":300,"resetsAt":"2026-12-07T17:00:00Z"},"secondary":{"usedPercent":20,"windowMinutes":10080,"resetsAt":"2026-12-10T17:00:00Z"},"tertiary":{"usedPercent":30,"windowMinutes":10080,"resetsAt":"2026-12-10T17:00:00Z"}}}]"#
        let (a, _) = CodexBarParser.parse(Data(json.utf8), provider: "claude", allAccountsRun: false)
        let out = UsageEngine.run(previous: PetState(), results: [TH.fetch(a)], config: CT.cfg, now: TH.now)
        let t = out.readings.first { $0.slot == "tertiary" }
        #expect(t?.windowKind == "weekly-tertiary")
        #expect(t?.usedPercent == 30)
        #expect(t?.windowLabel == "Opus Weekly")
        #expect(out.readings.count == 3)
    }

    @Test func derivedLabelsWhenCodexBarSendsNone() {
        #expect(WindowKind.label("5h", slot: "primary") == "5-hour session")
        #expect(WindowKind.label("weekly", slot: "secondary") == "Weekly")
        #expect(WindowKind.label("weekly-tertiary", slot: "tertiary") == "Weekly (tertiary)")
        #expect(WindowKind.label("2d", slot: nil) == "2-day")
        #expect(WindowKind.label("primary", slot: "primary") == "Primary")
        #expect(WindowKind.label(WindowKind.billing, slot: nil) == "Billing")
    }

    @Test func hostileCodexBarLabelIsIgnored() {
        #expect(CodexBarParser.validTitle("Session") == "Session")
        #expect(CodexBarParser.validTitle("me@example.com") == nil)
        #expect(CodexBarParser.validTitle("/Users/x") == nil)
        #expect(CodexBarParser.validTitle(String(repeating: "a", count: 41)) == nil)
        #expect(CodexBarParser.validTitle(5) == nil)
    }

    @Test func oldStateWithoutSlotStillDecodesAndEncodesWindowLabel() throws {
        let old = #"{"provider":"claude","accountId":"a@example.com","label":"Claude","windowKind":"5h","usedPercent":5,"resetsAt":null,"fetchedAt":"2026-12-07T15:00:00Z","freshness":"fresh","detail":null,"errorMessage":null}"#
        let r = try PetJSON.decoder().decode(UsageReading.self, from: Data(old.utf8))
        #expect(r.slot == nil && r.windowLabel == "5-hour")
        let obj = try JSONSerialization.jsonObject(with: PetJSON.encoder().encode(r)) as! [String: Any]
        #expect(obj["windowLabel"] as? String == "5-hour")
        #expect(obj.keys.contains("slot") && obj.keys.contains("slotLabel"))
    }
}

@Suite struct CostSandboxTests {
    @Test func onlyCostRunsMayWriteTheCostCaches() {
        let home = NSHomeDirectory()
        let usage = ReadOnlyLaunch.profile(home: home)
        let cost = ReadOnlyLaunch.profile(home: home, extraWritable: ReadOnlyLaunch.costCachePaths(home: home))
        #expect(!usage.contains("Caches/CodexBar"))
        #expect(cost.contains("Caches/CodexBar/cost-usage") && cost.contains("Caches/CodexBar/model-pricing"))
        // Denies come last and still cover the agent dirs and CodexBar's own state.
        let denyPart = String(cost[cost.range(of: "(deny file-write* (subpath")!.lowerBound...])
        #expect(denyPart.contains("/.claude\"") && denyPart.contains("Application Support/CodexBar"))
    }

    @Test func everyClaudeConfigDirIsWriteDenied() {
        let h = CT.home([(".claude", nil), (".claude-b", nil), (".claude-work", nil)])
        let denied = ReadOnlyLaunch.deniedPaths(home: h, environment: [:])
        for n in [".claude", ".claude-b", ".claude-work"] {
            #expect(denied.contains { $0.hasSuffix("/\(n)") }, "\(n) not denied")
        }
    }

    /// Real sandbox-exec with the cost profile: Claude dirs stay read-only, only the cost caches are writable.
    @Test func costProfileReallyDeniesClaudeDirsAndAllowsOnlyTheCaches() async throws {
        let h = CT.home([(".claude", nil), (".claude-b", nil)])
        try FileManager.default.createDirectory(atPath: "\(h)/Library/Caches/CodexBar/cost-usage", withIntermediateDirectories: true)
        func touch(_ path: String) async -> Int32 {
            let (exe, args) = ReadOnlyLaunch.wrap(bin: "/usr/bin/touch", arguments: [path], home: h, environment: [:],
                                                  extraWritable: ReadOnlyLaunch.costCachePaths(home: h))!
            return await ProcessRunner().run(executable: exe, arguments: args, timeout: 10).exitCode
        }
        #expect(await touch("\(h)/.claude-b/projects/x") != 0)
        #expect(await touch("\(h)/.claude/projects/x") != 0)
        // (The fake home is under /tmp, which is writable scratch, so default-deny is checked in the real home.)
        let probe = NSHomeDirectory() + "/Library/Caches/agentpet-sandbox-probe-\(UUID().uuidString.prefix(8))"
        let (exe, args) = ReadOnlyLaunch.wrap(bin: "/usr/bin/touch", arguments: [probe], environment: [:],
                                              extraWritable: ReadOnlyLaunch.costCachePaths(home: NSHomeDirectory()))!
        #expect(await ProcessRunner().run(executable: exe, arguments: args, timeout: 10).exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: probe))
        try? FileManager.default.removeItem(atPath: probe)
        #expect(await touch("\(h)/Library/Caches/CodexBar/cost-usage/x") == 0)
        #expect(!FileManager.default.fileExists(atPath: "\(h)/.claude-b/projects/x"))
    }

    @Test func costArgumentsMatchTheContract() {
        #expect(CostFetcher.arguments(provider: "claude", days: 7) == ["cost", "--provider", "claude", "--format", "json", "--days", "7"])
    }
}

@Suite struct LargeAckTests {
    @Test func ackOver64KiBDecodes() throws {
        let day = DailyUsage(provider: "claude", accountId: "work@example.com", date: "2026-12-01", totalTokens: 1, costUSD: 1)
        let s = CostSeries(provider: "claude", accountId: "work@example.com", label: "Claude Work", state: .ok,
                           attribution: .account, days: Array(repeating: day, count: 400))
        let ack = WireAck(ok: true, op: .cost, cost: [s])
        let line = try PetJSON.line(ack)
        #expect(line.count > maxLineBytes && line.count < maxAckBytes)
        let back = try PetJSON.decoder().decode(WireAck.self, from: line.dropLast())
        #expect(back.cost?.first?.days.count == 400)
    }
}


// MARK: - v1.5: Antigravity, duration-first titles, unpriced days

@Suite struct AntigravityTests {
    static func run(_ fixture: String, cfg: PetConfig = PetConfig()) -> UsageEngine.Output {
        var r = TH.result(fixture, provider: "antigravity")
        r.accounts = r.accounts.map { var a = $0; a.updatedAt = TH.now; return a }
        return UsageEngine.run(previous: PetState(), results: [r], config: cfg, now: TH.now)
    }

    @Test func everyModelGroupWindowWithDurationTitles() {
        let rs = Self.run("live-antigravity.json").readings.filter { $0.provider == "antigravity" }
        #expect(Set(rs.map(\.windowKind)) == ["5h-gemini", "weekly-gemini", "5h-claude-gpt", "weekly-claude-gpt"])
        #expect(Set(rs.map(\.windowLabel)) == ["Gemini 5-hour", "Gemini Weekly", "Claude/GPT 5-hour", "Claude/GPT Weekly"])
        #expect(rs.allSatisfy { $0.slot == "extra" && $0.freshness == .fresh })
        // 1970-01-01 = not started: no reset time.
        #expect(rs.filter { $0.windowGroup == "Claude/GPT" }.allSatisfy { $0.resetsAt == nil })
        #expect(rs.filter { $0.windowGroup == "Gemini" }.allSatisfy { $0.resetsAt != nil })
    }

    @Test func oneUnidentifiedLoginIsDefaultAndCanAlert() {
        let out = Self.run("live-antigravity.json")
        #expect(out.readings.filter { $0.provider == "antigravity" }.allSatisfy { $0.accountId == "default" })
        var cfg = PetConfig()
        cfg.providers = cfg.providers.map { var p = $0; if p.id == "antigravity" { p.singleAccount = false }; return p }
        #expect(Self.run("live-antigravity.json", cfg: cfg).readings.filter { $0.provider == "antigravity" }
            .allSatisfy { $0.accountId == RawAccount.unidentified })
    }

    @Test func groupedWindowAlertsOnceWithItsGroupInTheMessage() {
        let json = #"[{"provider":"antigravity","usage":{"updatedAt":"2026-12-07T15:34:00Z","extraRateWindows":[{"id":"a","title":"Gemini 5-hour","window":{"windowMinutes":300,"resetsAt":"2026-12-07T17:00:00Z","usedPercent":93}}]}}]"#
        let (a, _) = CodexBarParser.parse(Data(json.utf8), provider: "antigravity", allAccountsRun: false)
        let out = UsageEngine.run(previous: PetState(), results: [TH.fetch(a, provider: "antigravity")], config: PetConfig(), now: TH.now)
        #expect(out.alertEvent?.body == "Antigravity has used 93% of its Gemini 5-hour limit")
        #expect(out.state.firedAlerts.keys.first == "antigravity|default|5h-gemini|2026-12-07T17:00Z")
        let again = UsageEngine.run(previous: out.state, results: [TH.fetch(a, provider: "antigravity")], config: PetConfig(), now: TH.now)
        #expect(again.alertEvent == nil)
    }

    @Test func allAccountsErrorIsBenign() {
        let (a, e) = CodexBarParser.parse(TH.fixture("live-antigravity-all.json"), provider: "antigravity", allAccountsRun: true)
        #expect(a.isEmpty && e.isEmpty)
    }

    @Test func titlesByDurationThenCodexBarLabel() {
        #expect(WindowKind.label("5h", slot: "primary", slotLabel: "Session", group: nil) == "5-hour")
        #expect(WindowKind.label("weekly", slot: "secondary", slotLabel: "Weekly", group: nil) == "Weekly")
        #expect(WindowKind.label("2d", slot: "tertiary", slotLabel: "Burst", group: nil) == "Burst")
        #expect(WindowKind.label("2d", slot: "tertiary", slotLabel: nil, group: nil) == "2-day")
        #expect(WindowKind.label("5h-secondary", slot: "secondary", slotLabel: "Claude and GPT", group: nil) == "Claude and GPT 5-hour")
        #expect(WindowKind.label("5h-secondary", slot: "secondary", slotLabel: nil, group: nil) == "5-hour (secondary)")
    }

    @Test func realCostIsPricedAndEmptyHomeIsNoHistory() {
        let p = CostParser.parse(TH.fixture("live-cost-antigravity.json"), provider: "antigravity", accountId: nil)
        #expect(p.error == nil && p.days.count == 4 && p.days.allSatisfy { $0.pricing == .priced && $0.costUSD != nil })
        let none = CostParser.parse(TH.fixture("live-cost-antigravity-nohistory.json"), provider: "antigravity", accountId: nil)
        #expect(none.noHistory && none.days.isEmpty && none.error == nil)
    }

    @Test func unpricedDaysAreTokensOnlyNeverZeroDollars() {
        let json = #"[{"provider":"antigravity","daily":[{"date":"2026-12-01","totalTokens":500,"totalCost":null,"modelBreakdowns":[{"modelName":"x","cost":null,"totalTokens":500}]},{"date":"2026-12-02","totalTokens":700,"totalCost":0,"modelBreakdowns":[{"modelName":"x","cost":null,"totalTokens":700}]},{"date":"2026-12-03","totalTokens":900,"totalCost":2.5,"modelBreakdowns":[{"modelName":"known","cost":2.5,"totalTokens":600},{"modelName":"new","cost":null,"totalTokens":300}]},{"date":"2026-12-04","totalTokens":100,"totalCost":1,"modelBreakdowns":[{"modelName":"known","cost":1,"totalTokens":100}]}]}]"#
        let d = CostParser.parse(Data(json.utf8), provider: "antigravity", accountId: nil).days
        #expect(d.map(\.pricing) == [.unpriced, .unpriced, .partial, .priced])
        #expect(d[0].costUSD == nil && d[1].costUSD == nil)
        #expect(d[2].costUSD == 2.5 && d[3].costUSD == 1)
        let s = CostSeries(provider: "antigravity", accountId: nil, label: "Antigravity", state: .ok, attribution: .combined, days: d)
        #expect(s.costIsPartial && s.totalCostUSD == 3.5)
        // Zero-filled days without usage are a real $0.
        let filled = CostParser.fill(d, provider: "antigravity", accountId: nil, count: 7, today: CT.today, calendar: CT.utc)
        #expect(filled.first { $0.date == "2026-12-06" }.map { $0.costUSD == 0 && $0.pricing == .priced } == true)
    }

    @Test func fetcherServesAntigravityCostThroughTheFake() async {
        var cfg = PetConfig()
        cfg.providers = [ProviderSpec(id: "antigravity", singleAccount: true), ProviderSpec(id: "cursor", enabled: false)]
        let s = await CostFetcher(codexbarPath: TH.fake, home: TH.tempDir().path, environment: CT.env()).fetchAll(cfg, now: CT.today)
        #expect(s.count == 1)
        #expect(s[0].provider == "antigravity" && s[0].state == .ok && s[0].label == "Antigravity")
        #expect(abs((s[0].totalCostUSD ?? 0) - 53.90) < 0.01)
    }

    @Test func fakeServesAntigravityUsage() async {
        let r = await UsageFetcher(codexbarPath: TH.fake, environment: CT.env())
            .fetchAll(PetConfig(providers: [ProviderSpec(id: "antigravity", allAccounts: true, singleAccount: true)]))
        #expect(r.count == 2)
        #expect(r[0].accounts.count == 1 && r[0].accounts[0].windows.count == 4)
        #expect(r[1].accounts.isEmpty && r[1].errors.isEmpty)  // --all-accounts: benign "No token accounts"
    }
}
