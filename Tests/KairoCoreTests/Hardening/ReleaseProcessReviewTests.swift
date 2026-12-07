import Darwin
import Foundation
import Testing
@testable import KairoCore

@Suite struct ReleaseProcessReviewTests {
    @Test func successfulParentExitClosesPipesAndPreservesOutput() async throws {
        let workspace = try HardeningWorkspace()
        defer { workspace.remove() }
        let pidFile = workspace.url.appendingPathComponent("child.pid")
        let command = #"""
            /bin/sleep 20 &
            printf '%s\n' "$!" > "$1"
            printf 'usage result\n'
            printf 'diagnostic\n' >&2
            """#
        let result = await ProcessRunner().run(
            executable: "/bin/sh", arguments: ["-c", command, "kairo-process-test", pidFile.path], timeout: 1
        )
        let child = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        try #require(child > 1)
        defer { if kill(child, 0) == 0 { _ = kill(child, SIGKILL) } }

        #expect(!result.timedOut)
        #expect(result.exitCode == 0)
        #expect(String(decoding: result.stdout, as: UTF8.self) == "usage result\n")
        #expect(String(decoding: result.stderr, as: UTF8.self) == "diagnostic\n")
    }

    @Test(arguments: [false, true])
    func deadlineKillsDescendantEvenIfParentAlreadyExited(parentExitsBeforeDeadline: Bool) async throws {
        let workspace = try HardeningWorkspace()
        defer { workspace.remove() }
        let pidFile = workspace.url.appendingPathComponent("child.pid")
        let readyFile = workspace.url.appendingPathComponent("ready")
        let command = #"""
            (trap '' TERM; : > "$3"; exec /bin/sleep 20) &
            child=$!
            printf '%s\n' "$child" > "$1"
            while [ ! -f "$3" ]; do /bin/sleep 0.01; done
            if [ "$2" = wait ]; then
                wait "$child"
            fi
            """#
        let clock = ContinuousClock()
        let started = clock.now
        let result = await ProcessRunner().run(
            executable: "/bin/sh",
            arguments: ["-c", command, "kairo-process-test", pidFile.path,
                        parentExitsBeforeDeadline ? "exit" : "wait", readyFile.path],
            timeout: 0.5
        )
        let elapsed = started.duration(to: clock.now)
        let child = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        try #require(child > 1)
        var gone = false
        defer { if !gone { _ = kill(child, SIGKILL) } }

        #expect(FileManager.default.fileExists(atPath: readyFile.path))
        #expect(result.timedOut)
        #expect(elapsed < .seconds(2))
        let cleanupDeadline = clock.now.advanced(by: .seconds(2))
        while kill(child, 0) == 0 && clock.now < cleanupDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        gone = kill(child, 0) == -1 && errno == ESRCH
        #expect(gone, "The runner returned but left the child holding its pipes.")
    }
}
