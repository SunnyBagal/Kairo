import Darwin
import Foundation
import KairoCore
import Testing

/// AppDelegate starts usage and cost on two tasks. A 30 s cost scan must not hold the usage alert.
@Suite(.serialized) struct AppCostIsolationTests {
    @Test(.timeLimit(.minutes(1)))
    func thirtySecondCostScanDoesNotDelayTheUsageAlert() throws {
        let workspace = try AppTestHome()
        defer { workspace.remove() }
        let fake = try makeFake(in: workspace)
        let started = workspace.url.appendingPathComponent("cost-started")
        let finished = workspace.url.appendingPathComponent("cost-finished")
        let app = try appBinary()

        let process = Process()
        process.executableURL = app
        var env = ProcessInfo.processInfo.environment
        env["KAIRO_HOME"] = workspace.url.path
        env["CODEXBAR_PATH"] = fake.path
        env["KAIRO_CLAUDE_HOME"] = nil
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        let logs = try FileHandle(forWritingTo: workspace.touch("petapp.log"))
        process.standardOutput = logs
        process.standardError = logs

        let clock = ContinuousClock()
        let began = clock.now
        try process.run()
        defer {
            if let pid = sleeperPID(from: started) { kill(pid, SIGKILL) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            try? logs.close()
        }

        let stateURL = workspace.url.appendingPathComponent("state.json")
        let alert = waitUntil(deadline: began.advanced(by: .seconds(8))) {
            firedAlertCount(at: stateURL) > 0
        }
        let elapsed = began.duration(to: clock.now)
        guard alert else {
            Issue.record("No usage alert in state.json within 8 s of launch. Log: \(workspace.logTail())")
            return
        }
        #expect(elapsed < .seconds(8))
        let sleeper = sleeperPID(from: started)
        #expect(sleeper != nil)
        if let sleeper { #expect(kill(sleeper, 0) == 0) }
        #expect(!FileManager.default.fileExists(atPath: finished.path))
        #expect(firedAlertCount(at: stateURL) == 1)

        // The status handler gets the sprite status from MainActor. A ledger write alone only proves
        // the background monitor ran while cost was scanning.
        let socketPath = workspace.url.appendingPathComponent("kairo.sock").path
        let status = try PetClient.send(WireRequest(op: .status), socketPath: socketPath, connectTimeout: 0.3, total: 1)
        #expect(status.ok)
        #expect(status.status?.sprites != nil)
        let panel = try PetClient.send(WireRequest(op: .panel), socketPath: socketPath, connectTimeout: 0.3, total: 1)
        #expect(panel.ok)
        #expect(panel.panel?.overview.first(where: { $0.tab == "codex" })?.fiveHourPercent == 94)
        #expect(!FileManager.default.fileExists(atPath: finished.path))
    }

    private func makeFake(in workspace: AppTestHome) throws -> URL {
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
            /bin/sleep 0.05
          done
          wait "$sleeper" 2>/dev/null || :
          : > "$root/cost-finished"
          exec /bin/cat "$root/cost-codex.json"
        fi
        exec /bin/cat "$root/codex.json"
        """#
        try script.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        try #"{"daily":[]}"#.write(to: workspace.url.appendingPathComponent("cost-codex.json"), atomically: true, encoding: .utf8)
        let now = Date()
        let usage: [[String: Any]] = [[
            "provider": "codex",
            "source": "local",
            "usage": [
                "accountEmail": "work@example.com",
                "updatedAt": ISO8601.string(now),
                "primary": [
                    "usedPercent": 94,
                    "windowMinutes": 300,
                    "resetsAt": ISO8601.string(now.addingTimeInterval(3600)),
                ],
            ],
        ]]
        try JSONSerialization.data(withJSONObject: usage).write(to: workspace.url.appendingPathComponent("codex.json"))
        let config = #"{"threshold":90,"providers":[{"id":"codex","allAccounts":false}],"costTimeoutSeconds":45,"fetchTimeoutSeconds":8,"refreshSeconds":300,"calendar":{"enabled":false}}"#
        try config.write(to: workspace.url.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        return fake
    }

    private func appBinary() throws -> URL {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { root.deleteLastPathComponent() }
        let paths = [
            root.appendingPathComponent(".build/debug/KairoApp").path,
            root.appendingPathComponent(".build/out/Products/Debug/KairoApp").path,
        ]
        let path = try #require(paths.first { FileManager.default.isExecutableFile(atPath: $0) },
                                "Build KairoApp before this test (swift build --product KairoApp).")
        return URL(fileURLWithPath: path)
    }

    private func sleeperPID(from url: URL) -> pid_t? {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 else { return nil }
        return pid
    }

    private func firedAlertCount(at url: URL) -> Int {
        guard let data = try? Data(contentsOf: url),
              let state = try? PetJSON.decoder().decode(PetState.self, from: data) else { return 0 }
        return state.firedAlerts.count
    }

    private func waitUntil(deadline: ContinuousClock.Instant, _ condition: () -> Bool) -> Bool {
        let clock = ContinuousClock()
        while clock.now < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return condition()
    }
}

private struct AppTestHome {
    let url: URL

    init() throws {
        var template = Array("/tmp/kairo-app.XXXXXX".utf8CString)
        let path = template.withUnsafeMutableBufferPointer { buffer in
            mkdtemp(buffer.baseAddress!).map { String(cString: $0) }
        }
        url = URL(fileURLWithPath: try #require(path), isDirectory: true)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }

    func touch(_ name: String) throws -> URL {
        let file = url.appendingPathComponent(name)
        FileManager.default.createFile(atPath: file.path, contents: nil)
        return file
    }

    func logTail() -> String {
        let text = (try? String(contentsOf: url.appendingPathComponent("petapp.log"), encoding: .utf8)) ?? ""
        return String(text.suffix(800))
    }
}
