import Darwin
import Foundation
import Testing
@testable import KairoCore

@Suite struct Phase25CostMonitorIsolationTests {
    @Test(.timeLimit(.minutes(1)))
    func usageAlertPublishesWhileTheThirtySecondCostScanIsStillSleeping() async throws {
        let workspace = try HardeningWorkspace()
        defer { workspace.remove() }
        let paths = PetPaths(root: workspace.url)
        let now = try #require(ISO8601.parse("2026-12-07T15:35:00Z"))
        let fake = try makeFake(in: workspace, config: paths.configURL, at: now)
        let started = workspace.url.appendingPathComponent("cost-started")
        let finished = workspace.url.appendingPathComponent("cost-finished")
        let release = workspace.url.appendingPathComponent("release-cost")

        let cost = CostMonitor(paths: paths,
                               fetcher: CostFetcher(codexbarPath: fake.path, home: workspace.url.path),
                               clock: { now })
        let usage = UsageMonitor(paths: paths, fetcher: UsageFetcher(codexbarPath: fake.path), clock: { now })
        let alerts = UsageAlertProbe()
        await usage.setOnUpdate { update in
            guard update.isFinal, let alert = update.alertEvent else { return }
            await alerts.record(alert)
        }

        await withTaskGroup(of: Void.self) { group in
            group.addTask { _ = await cost.refresh() }
            // Release the fake on every test exit, including a failed assertion. The fake
            // otherwise keeps a real 30-second sleep active before emitting its cost result.
            defer { try? Data().write(to: release, options: .atomic) }
            guard await eventually({ self.sleeperPID(from: started) != nil }),
                  let sleeper = sleeperPID(from: started) else {
                Issue.record("fake CodexBar did not begin the cost sleep")
                return
            }
            #expect(kill(sleeper, 0) == 0)
            let clock = ContinuousClock()
            let began = clock.now
            group.addTask { _ = await usage.refresh() }

            guard await eventually({ await alerts.first != nil }), let alert = await alerts.first else {
                Issue.record("No usage alert arrived within five seconds while the cost scan was pending")
                return
            }
            let elapsed = began.duration(to: clock.now)
            #expect(elapsed < .seconds(5))
            #expect(alert.type == "usage.alert")
            #expect(alert.anim == .roar)
            #expect(alert.body == "Codex has used 94% of its 5-hour limit")
            #expect(await cost.isRefreshing)
            #expect(kill(sleeper, 0) == 0)
            #expect(!FileManager.default.fileExists(atPath: finished.path))
            #expect(StateStore(url: paths.stateURL).load().firedAlerts.count == 1)
            print("Phase 2.5 cost isolation: usage alert after \(elapsed), with the 30-second cost sleep still active")
        }

        let result = await cost.series
        #expect(result.first?.state == .ok)
        #expect(FileManager.default.fileExists(atPath: finished.path))
        #expect(await alerts.count == 1)
    }

    private func makeFake(in workspace: HardeningWorkspace, config: URL, at now: Date) throws -> URL {
        let fake = workspace.url.appendingPathComponent("fake-codexbar")
        let script = #"""
        #!/bin/sh
        root=${0%/*}
        if [ "${1:-}" = cost ]; then
          /bin/sleep 30 &
          sleeper=$!
          trap 'kill "$sleeper" 2>/dev/null; wait "$sleeper" 2>/dev/null; exit 1' HUP INT TERM
          printf '%s\n' "$sleeper" > "$root/cost-started"
          while kill -0 "$sleeper" 2>/dev/null; do
            if [ -f "$root/release-cost" ]; then
              kill "$sleeper" 2>/dev/null || :
              break
            fi
            /bin/sleep 0.05
          done
          wait "$sleeper" 2>/dev/null || :
          : > "$root/cost-finished"
          exec /bin/cat "$root/cost-codex.json"
        fi
        exec /bin/cat "$root/codex.json"
        """#
        try script.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let costFixture = try #require(Bundle.module.url(forResource: "Fixtures/codexbar/demo/cost-codex.json",
                                                          withExtension: nil))
        try FileManager.default.copyItem(at: costFixture, to: workspace.url.appendingPathComponent("cost-codex.json"))
        let usageFixture: [[String: Any]] = [[
            "provider": "codex", "source": "local",
            "usage": [
                "accountEmail": "work@example.com", "updatedAt": ISO8601.string(now),
                "primary": ["usedPercent": 94, "windowMinutes": 300,
                            "resetsAt": ISO8601.string(now.addingTimeInterval(3600))],
            ],
        ]]
        try JSONSerialization.data(withJSONObject: usageFixture).write(to: workspace.url.appendingPathComponent("codex.json"))
        try #"{"threshold":90,"providers":[{"id":"codex"}],"costTimeoutSeconds":45,"fetchTimeoutSeconds":4}"#
            .write(to: config, atomically: true, encoding: .utf8)
        return fake
    }

    private func sleeperPID(from url: URL) -> pid_t? {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 else { return nil }
        return pid
    }

    private func eventually(_ condition: () async -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while clock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return false
    }
}

private actor UsageAlertProbe {
    private var events: [PetEvent] = []
    var first: PetEvent? { events.first }
    var count: Int { events.count }
    func record(_ alert: PetEvent) { events.append(alert) }
}
