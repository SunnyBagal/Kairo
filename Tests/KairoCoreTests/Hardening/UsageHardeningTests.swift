import Foundation
import Testing
@testable import KairoCore

@Suite struct UsageHardening {
    @Test func corruptStateIsQuarantinedAndNextWriteRestoresPersistence() throws {
        let workspace = try HardeningWorkspace()
        defer { workspace.remove() }
        let paths = PetPaths(root: workspace.url)
        let store = StateStore(url: paths.stateURL)
        let corrupt = Data(#"{"version":1,"firedAlerts":{"cut-off":"#.utf8)
        try corrupt.write(to: paths.stateURL)

        #expect(store.load() == PetState())
        #expect(!FileManager.default.fileExists(atPath: paths.stateURL.path))
        let backup = paths.stateURL.appendingPathExtension("corrupt")
        #expect(try Data(contentsOf: backup) == corrupt)

        let saved = PetState(firedAlerts: ["claude|work@example.com|5h|2026-12-07T10:00Z": Self.now],
                             lastRefresh: Self.now)
        try store.save(saved)
        #expect(StateStore(url: paths.stateURL).load() == saved)
        #expect(try Data(contentsOf: backup) == corrupt)
    }

    @Test func resetAtExactInstantIsExpiredButOneMillisecondAheadIsEligible() throws {
        let atBoundary = try Self.result(reset: "2026-12-07T09:00:00.000Z", fetchedAt: Self.now)
        let beforeBoundary = try Self.result(reset: "2026-12-07T09:00:00.001Z", fetchedAt: Self.now)
        #expect(Self.evaluate([atBoundary]).alertEvent == nil)
        let output = Self.evaluate([beforeBoundary])
        #expect(output.crossings.map(\.key) == ["claude|work@example.com|5h|2026-12-07T09:00Z"])
    }

    @Test func timezoneAndSecondsDoNotChangeTheResetMinute() throws {
        let first = try Self.result(reset: "2026-12-07T22:30:01+05:30", fetchedAt: Self.now)
        let second = try Self.result(reset: "2026-12-07T12:00:59-05:00", fetchedAt: Self.now)
        let nextMinute = try Self.result(reset: "2026-12-07T17:01:00+00:00", fetchedAt: Self.now)

        let output = Self.evaluate([first])
        #expect(output.crossings.map(\.key) == ["claude|work@example.com|5h|2026-12-07T17:00Z"])
        #expect(Self.evaluate([second], previous: output.state).alertEvent == nil)
        #expect(Self.evaluate([nextMinute], previous: output.state).crossings.map(\.key)
                == ["claude|work@example.com|5h|2026-12-07T17:01Z"])
    }

    @Test func recentCodexBarAppCacheDoesNotAlertOrBecomeLastGood() throws {
        let fresh = try Self.result(reset: Self.reset, fetchedAt: Self.now, percent: 42)
        let initial = Self.evaluate([fresh])
        let cached = try Self.result(reset: Self.reset, fetchedAt: Self.now, percent: 98,
                                     source: "codexbar-app", ageSeconds: 5)
        let output = Self.evaluate([cached], previous: initial.state)
        #expect(output.alertEvent == nil)
        let row = try #require(output.readings.first)
        #expect(row.usedPercent == 42)
        #expect(row.freshness == .stale)
        #expect(row.fetchedAt == Self.now)
        #expect(row.errorMessage != nil)
    }

    @Test func duplicateSourcesBatchCrossingsAndRestartDoesNotReplay() async throws {
        let workspace = try HardeningWorkspace()
        defer { workspace.remove() }
        let paths = PetPaths(root: workspace.url)
        let config = PetConfig(labels: ["PERSONAL@example.com": "Personal", "WORK@example.com": "Work"], providers: [
            ProviderSpec(id: "claude", allAccounts: true),
            ProviderSpec(id: "codex"),
        ])
        try PetJSON.encoder().encode(config).write(to: paths.configURL)
        let fake = HardeningWorkspace.project.appendingPathComponent("scripts/fake-codexbar")
        try #require(FileManager.default.isExecutableFile(atPath: fake.path))
        let runner = FixtureRunner(directory: workspace.url.path)
        let bin = CodexBarLocator.path(environment: ["CODEXBAR_PATH": fake.path])
        let fetcher = UsageFetcher(runner: runner, codexbarPath: bin)
        let monitor = UsageMonitor(paths: paths, fetcher: fetcher, clock: { Self.now })
        let events = RecordedBatches()
        await monitor.setOnUpdate { await events.record($0) }

        try writeFixtures(in: workspace, work: 89, codex: 88, workReset: Self.reset)
        let firstRefresh = await monitor.refresh()
        let initial = try #require(firstRefresh)
        let firstCalls = await runner.calls
        #expect(firstCalls.sorted() == ["claude", "claude-all", "codex"])
        #expect(initial.crossings.isEmpty)
        #expect(initial.alertEvent == nil)

        try writeFixtures(in: workspace, work: 94, codex: 91, workReset: Self.reset)
        let secondRefresh = await monitor.refresh()
        let crossing = try #require(secondRefresh)
        #expect(crossing.readings.count == 3)
        #expect(crossing.readings.filter { $0.label == "Claude Personal" }.map(\.usedPercent) == [42])
        #expect(crossing.readings.filter { $0.label == "Claude Work" }.map(\.usedPercent) == [94])
        #expect(crossing.crossings.count == 2)
        let delivered = await events.values
        let batch = try #require(delivered.first)
        #expect(delivered.count == 1)
        #expect(batch.type == "usage.alert" && batch.anim == .roar && batch.priority == .high)
        #expect(batch.body.components(separatedBy: "\n") == [
            "Claude Work has used 94% of its 5-hour limit",
            "Codex has used 91% of its 5-hour limit",
        ])

        let restarted = UsageMonitor(paths: paths, fetcher: fetcher, clock: { Self.now })
        let restartEvents = RecordedBatches()
        await restarted.setOnUpdate { await restartEvents.record($0) }
        let restored = await restarted.snapshot()
        #expect(restored.readings.count == 3)
        #expect(restored.readings.allSatisfy { $0.freshness == .stale })
        let thirdRefresh = await restarted.refresh()
        let afterRestart = try #require(thirdRefresh)
        #expect(afterRestart.alertEvent == nil)
        let replayed = await restartEvents.values
        #expect(replayed.isEmpty)

        try writeFixtures(in: workspace, work: 96, codex: 91, workReset: "2026-12-07T17:01:00Z")
        let fourthRefresh = await restarted.refresh()
        let next = try #require(fourthRefresh)
        #expect(next.crossings.map(\.key) == ["claude|work@example.com|5h|2026-12-07T17:01Z"])
        let afterNewWindow = await restartEvents.values
        #expect(afterNewWindow.map(\.body) == ["Claude Work has used 96% of its 5-hour limit"])
        #expect(afterNewWindow.map(\.anim) == [.roar])
    }

    private static let now = Date(timeIntervalSince1970: 1_796_634_000) // 2026-12-07 09:00 UTC
    private static let reset = "2026-12-07T17:00:00Z"

    private static func evaluate(_ results: [FetchResult], previous: PetState = PetState()) -> UsageEngine.Output {
        let config = PetConfig(labels: ["work@example.com": "Work"], providers: [ProviderSpec(id: "claude")])
        return UsageEngine.run(previous: previous, results: results, config: config, now: now)
    }

    private static func result(reset: String, fetchedAt: Date, percent: Int = 94, source: String = "web",
                               ageSeconds: Int? = nil) throws -> FetchResult {
        var entry = fixture(provider: "claude", email: "work@example.com", percent: percent, reset: reset)
        entry["source"] = source
        if let ageSeconds { entry["ageSeconds"] = ageSeconds }
        let bytes = try JSONSerialization.data(withJSONObject: [entry])
        let (accounts, errors) = CodexBarParser.parse(bytes, provider: "claude", allAccountsRun: false)
        return FetchResult(provider: "claude", accounts: accounts, errors: errors, fetchedAt: fetchedAt)
    }

    private static func fixture(provider: String, email: String, percent: Int, reset: String) -> [String: Any] {
        [
            "provider": provider,
            "source": "web",
            "usage": [
                "identity": ["accountEmail": email],
                "updatedAt": ISO8601.string(now),
                "primary": ["usedPercent": percent, "windowMinutes": 300, "resetsAt": reset],
            ],
        ]
    }

    private func writeFixtures(in workspace: HardeningWorkspace, work: Int, codex: Int, workReset: String) throws {
        let personal = Self.fixture(provider: "claude", email: "personal@example.com", percent: 42, reset: Self.reset)
        let workPlain = Self.fixture(provider: "claude", email: "WORK@EXAMPLE.COM", percent: work, reset: workReset)
        let workEnumerated = Self.fixture(provider: "claude", email: "work@example.com", percent: work, reset: workReset)
        let codexEntry = Self.fixture(provider: "codex", email: "codex@example.com", percent: codex, reset: Self.reset)
        for (file, entries) in [("claude.json", [workPlain]), ("claude-all.json", [personal, workEnumerated]),
                                ("codex.json", [codexEntry])] {
            let bytes = try JSONSerialization.data(withJSONObject: entries)
            try bytes.write(to: workspace.url.appendingPathComponent(file), options: .atomic)
        }
    }
}

private actor RecordedBatches {
    private(set) var values: [PetEvent] = []

    func record(_ update: UsageMonitor.Update) {
        if let alert = update.alertEvent { values.append(alert) }
    }
}

private actor FixtureRunner: CommandRunner {
    let directory: String
    private(set) var calls: [String] = []

    init(directory: String) { self.directory = directory }

    func run(executable: String, arguments: [String], environment: [String: String]?,
             timeout: TimeInterval) async -> RunResult {
        if let flag = arguments.firstIndex(of: "--provider"), arguments.indices.contains(flag + 1) {
            calls.append(arguments[flag + 1] + (arguments.contains("--all-accounts") ? "-all" : ""))
        }
        var fixtureEnvironment = environment ?? ProcessInfo.processInfo.environment
        fixtureEnvironment["FAKE_CODEXBAR_DIR"] = directory
        fixtureEnvironment["FAKE_CODEXBAR_FRESH"] = "0"
        return await ProcessRunner().run(executable: executable, arguments: arguments,
                                         environment: fixtureEnvironment, timeout: timeout)
    }
}
