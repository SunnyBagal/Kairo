import Darwin
import Foundation
import Testing
@testable import PetCore

@Suite struct TransportHardening {
    @Test func malformedJSONGetsANegativeAck() throws {
        let workspace = try HardeningWorkspace()
        defer { workspace.remove() }
        let (socket, server) = try startServer(in: workspace)
        defer { server.stop() }

        let response = try socket.exchange(Data("{\"v\":1,\"op\":\n".utf8))
        #expect(response["ok"] as? Bool == false)
        #expect(response["error"] as? String != nil)
        #expect(try PetClient.send(.init(op: .ping), socketPath: socket.path).ok)
    }

    @Test(arguments: [65_537, 1_048_576])
    func overlongLineGetsANegativeAck(byteCount: Int) throws {
        let workspace = try HardeningWorkspace()
        defer { workspace.remove() }
        let (socket, server) = try startServer(in: workspace)
        defer { server.stop() }

        // Legal JSON whitespace leaves the frame valid except for its byte count.
        var frame = Data(#"{"v":1,"op":"ping"}"#.utf8)
        frame.append(Data(repeating: 0x20, count: byteCount - frame.count))
        frame.append(10)
        let response = try socket.exchange(frame)
        #expect(response["ok"] as? Bool == false)
        #expect(response["error"] as? String != nil)
        #expect(try PetClient.send(.init(op: .ping), socketPath: socket.path).ok)
    }

    @Test func twentyConcurrentClientsReceiveAcks() async throws {
        let workspace = try HardeningWorkspace()
        defer { workspace.remove() }
        let (socket, server) = try startServer(in: workspace, ackDelay: .milliseconds(75))
        defer { server.stop() }

        let failures = await withTaskGroup(of: String?.self, returning: [String].self) { group in
            for _ in 0..<20 {
                group.addTask {
                    await withCheckedContinuation { continuation in
                        DispatchQueue.global(qos: .userInitiated).async {
                            do {
                                let ack = try PetClient.send(.init(op: .ping), socketPath: socket.path)
                                continuation.resume(returning: ack.ok && ack.op == .ping ? nil : "unexpected ACK")
                            } catch {
                                continuation.resume(returning: String(describing: error))
                            }
                        }
                    }
                }
            }
            var results: [String] = []
            for await error in group {
                if let error { results.append(error) }
            }
            return results
        }
        #expect(failures.isEmpty, "Client errors: \(failures.sorted().joined(separator: ", "))")
    }

    @Test func notifyAgainstDeadSocketExitsZeroBeforeOneSecond() throws {
        let workspace = try HardeningWorkspace()
        defer { workspace.remove() }
        let paths = PetPaths(root: workspace.url)
        let socket = RawPetSocket(path: paths.socketURL.path)
        try socket.leaveDeadListener()

        let fallback = workspace.url.appendingPathComponent("fallback.log")
        let timing = workspace.url.appendingPathComponent("timing.txt")
        let process = Process()
        process.executableURL = try HardeningWorkspace.cli()
        process.arguments = ["notify", "--title", "Build finished", "--body", "Hardening test"]
        process.environment = ProcessInfo.processInfo.environment.merging([
            "AGENTPET_HOME": workspace.url.path,
            "AGENTPET_FALLBACK_LOG": fallback.path,
            "AGENTPET_TIMING_FILE": timing.path,
        ]) { _, fixture in fixture }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        // Wall clock is only a watchdog: spawn right after a build can be slow. The budget is the CLI's own runtime.
        guard exited.wait(timeout: .now() + 5) == .success else {
            kill(process.processIdentifier, SIGKILL)
            Issue.record("pet did not exit within the test watchdog")
            return
        }

        let ownMs = try #require(Double((try? String(contentsOf: timing, encoding: .utf8)) ?? ""))
        #expect(ownMs < 1000, "pet ran for \(ownMs) ms")
        if let log = ProcessInfo.processInfo.environment["AGENTPET_TIMING_LOG"],
           let h = FileHandle(forWritingAtPath: log) {  // optional: collect runtimes across repeated runs
            h.seekToEndOfFile(); h.write(Data("\(ownMs)\n".utf8)); try? h.close()
        }
        #expect(process.terminationReason == .exit)
        #expect(process.terminationStatus == 0)
        let script = try String(contentsOf: fallback, encoding: .utf8)
        #expect(script.contains("display notification \"Hardening test\" with title \"AgentPet: Build finished\""))
    }

    private func startServer(in workspace: HardeningWorkspace, ackDelay: Duration = .zero) throws -> (RawPetSocket, PetServer) {
        let socket = RawPetSocket(path: PetPaths(root: workspace.url).socketURL.path)
        let server = PetServer(path: socket.path) { request in
            if ackDelay > .zero { try? await Task.sleep(for: ackDelay) }
            return WireAck(ok: true, op: request.op)
        }
        try server.start()
        return (socket, server)
    }
}
