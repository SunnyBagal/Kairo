import Foundation
import Testing
@testable import PetCore

// Artu 1, v0.1.1 (CONTRACTS v1.7): codexbar lookup without the repo, the `show` op.

@Suite struct CodexBarLookupTests {
    static func exe(_ dir: URL) -> String {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let p = dir.appendingPathComponent("codexbar")
        FileManager.default.createFile(atPath: p.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        return p.path
    }

    @Test func configPathWinsThenPathThenHomebrew() throws {
        let root = TH.tempDir()
        let fromConfig = Self.exe(root.appendingPathComponent("cfg"))
        let fromPath = Self.exe(root.appendingPathComponent("bin"))
        var cfg = PetConfig()
        cfg.codexbarPath = fromConfig
        let env = ["PATH": root.appendingPathComponent("bin").path]
        #expect(CodexBarLocator.path(config: cfg, environment: env) == fromConfig)
        #expect(CodexBarLocator.path(config: PetConfig(), environment: env) == fromPath)
        cfg.codexbarPath = "/nonexistent/codexbar"  // a bad config path falls through
        #expect(CodexBarLocator.path(config: cfg, environment: env) == fromPath)
        // Minimal Finder/Spotlight PATH: only the Homebrew locations remain.
        let gui = CodexBarLocator.path(config: nil, environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"])
        #expect(gui == CodexBarLocator.homebrewPaths.first { FileManager.default.isExecutableFile(atPath: $0) })
        // CODEXBAR_PATH (dev and tests) still overrides everything.
        #expect(CodexBarLocator.path(config: cfg, environment: ["CODEXBAR_PATH": "/x/fake"]) == "/x/fake")
        // Relative PATH entries are ignored.
        #expect(CodexBarLocator.path(config: nil, environment: ["PATH": "bin"]) != "bin/codexbar")
    }

    @Test func configKeyRoundTrips() throws {
        let c = try JSONDecoder().decode(PetConfig.self, from: Data(#"{"codexbarPath":"~/bin/codexbar"}"#.utf8))
        #expect(c.codexbarPath == "~/bin/codexbar")
        #expect(try JSONDecoder().decode(PetConfig.self, from: Data("{}".utf8)).codexbarPath == nil)
    }

    @Test func fetcherWithoutExplicitPathUsesConfig() async throws {
        let root = TH.tempDir()
        let fake = root.appendingPathComponent("cb")
        try FileManager.default.createDirectory(at: fake, withIntermediateDirectories: true)
        let script = fake.appendingPathComponent("codexbar")
        try Data("#!/bin/sh\necho '[]'\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        var cfg = PetConfig(providers: [.init(id: "codex", enabled: true)])
        cfg.codexbarPath = script.path
        let results = await UsageFetcher(environment: ["PATH": "/usr/bin:/bin"]).fetchAll(cfg)
        #expect(!results.isEmpty)
        #expect(results.allSatisfy { r in !String(describing: r).contains("codexbar not found") })
    }
}

@Suite struct ShowOpTests {
    @Test func showOpRoundTrips() throws {
        let data = try PetJSON.encoder().encode(WireRequest(op: .show))
        #expect(String(decoding: data, as: UTF8.self).contains(#""op":"show""#))
        #expect(try PetJSON.decoder().decode(WireRequest.self, from: data).op == .show)
    }

    @Test func versionIsSet() {
        #expect(agentPetVersion.split(separator: ".").count >= 3)
    }
}
