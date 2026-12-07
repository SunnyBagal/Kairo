// v0.1.2 Kairo rename (CONTRACTS section 13). Written by Bunny (t2w).
import Darwin
import Foundation
import Testing
@testable import KairoCore

@Suite struct RenameMigrationTests {
    private func tempDir(_ tag: String) throws -> URL {
        // Short /tmp path: a Unix socket path must fit in 104 bytes, or bind() silently truncates it.
        let u = URL(fileURLWithPath: "/tmp/kmig-\(tag)-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// An AgentPet folder like a real install: config, state, logs/, producers/, a socket.
    private func makeLegacy(in base: URL) throws -> PetPaths {
        let root = base.appendingPathComponent("AgentPet")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("logs"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("producers/gh-watch"), withIntermediateDirectories: true)
        try Data(#"{"threshold":85,"labels":{"work@example.com":"Work"}}"#.utf8).write(to: root.appendingPathComponent("config.json"))
        try Data(#"{"version":1,"firedAlerts":{}}"#.utf8).write(to: root.appendingPathComponent("state.json"))
        try Data("2026-12-08 line\n".utf8).write(to: root.appendingPathComponent("logs/agentpet.log"))
        try Data(#"{"seeded":true}"#.utf8).write(to: root.appendingPathComponent("producers/gh-watch/state.json"))
        for f in ["config.json", "state.json"] {
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: root.appendingPathComponent(f).path)
        }
        // A real Unix socket file (bound, then the descriptor closed): must not be copied.
        let sockPath = root.appendingPathComponent("pet.sock").path
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in sockPath.utf8.prefix(buf.count - 1).enumerated() { buf[i] = b }
        }
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        close(fd)
        #expect(bound == 0)
        var st = stat()
        #expect(lstat(sockPath, &st) == 0 && (st.st_mode & S_IFMT) == S_IFSOCK, "a real socket file exists")
        return PetPaths(root: root)
    }

    private func snapshot(_ root: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])!
        for case let u as URL in e where (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            out[u.path] = try Data(contentsOf: u)
        }
        return out
    }

    @Test func copiesVerifiesKeepsModesAndNeverTouchesTheSource() throws {
        let base = try tempDir("copy")
        let legacy = try makeLegacy(in: base)
        let before = try snapshot(legacy.root)
        let beforeNames = try FileManager.default.subpathsOfDirectory(atPath: legacy.root.path).sorted()
        let target = PetPaths(root: base.appendingPathComponent("Kairo"))

        let outcome = LegacyMigration.run(from: legacy, to: target)
        #expect(outcome == .migrated(files: 4))
        for rel in ["config.json", "state.json", "logs/agentpet.log", "producers/gh-watch/state.json"] {
            let a = try Data(contentsOf: legacy.root.appendingPathComponent(rel))
            let b = try Data(contentsOf: target.root.appendingPathComponent(rel))
            #expect(a == b, "\(rel) copied byte for byte")
        }
        let mode = try FileManager.default.attributesOfItem(atPath: target.configURL.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        let dirMode = try FileManager.default.attributesOfItem(atPath: target.root.path)[.posixPermissions] as? NSNumber
        #expect(dirMode?.intValue == 0o700)
        #expect(!FileManager.default.fileExists(atPath: target.root.appendingPathComponent("pet.sock").path), "socket not copied")
        #expect(FileManager.default.fileExists(atPath: target.root.appendingPathComponent(LegacyMigration.markerName).path))

        // The AgentPet folder is exactly as before: same names, same bytes, socket still there.
        #expect(try snapshot(legacy.root) == before)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: legacy.root.path).sorted() == beforeNames)
        #expect(FileManager.default.fileExists(atPath: legacy.root.appendingPathComponent("pet.sock").path))
    }

    @Test func skipsWhenKairoAlreadyHasAConfigOrWasMigrated() throws {
        let base = try tempDir("skip")
        let legacy = try makeLegacy(in: base)
        let target = PetPaths(root: base.appendingPathComponent("Kairo"))
        try FileManager.default.createDirectory(at: target.root, withIntermediateDirectories: true)
        try Data(#"{"threshold":70}"#.utf8).write(to: target.configURL)
        #expect(LegacyMigration.run(from: legacy, to: target) == .notNeeded("Kairo config exists"))
        #expect(try Data(contentsOf: target.configURL) == Data(#"{"threshold":70}"#.utf8), "Kairo config untouched")
        #expect(!FileManager.default.fileExists(atPath: target.stateURL.path))

        let target2 = PetPaths(root: base.appendingPathComponent("Kairo2"))
        #expect(LegacyMigration.run(from: legacy, to: target2) == .migrated(files: 4))
        try FileManager.default.removeItem(at: target2.configURL)
        #expect(LegacyMigration.run(from: legacy, to: target2) == .notNeeded("already migrated"))
    }

    @Test func noLegacyFolderIsNotAnError() throws {
        let base = try tempDir("none")
        let out = LegacyMigration.run(from: PetPaths(root: base.appendingPathComponent("AgentPet")),
                                      to: PetPaths(root: base.appendingPathComponent("Kairo")))
        #expect(out == .notNeeded("no AgentPet folder"))
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("Kairo").path))
    }

    @Test func neverOverwritesExistingKairoFiles() throws {
        let base = try tempDir("keep")
        let legacy = try makeLegacy(in: base)
        let target = PetPaths(root: base.appendingPathComponent("Kairo"))
        try FileManager.default.createDirectory(at: target.root, withIntermediateDirectories: true)
        try Data("kairo state".utf8).write(to: target.stateURL)
        #expect(LegacyMigration.run(from: legacy, to: target) == .migrated(files: 3))
        #expect(try Data(contentsOf: target.stateURL) == Data("kairo state".utf8))
    }

    @Test func launchEntryPointSkipsWithAHomeOverride() {
        #expect(LegacyMigration.runAtLaunch(environment: ["KAIRO_HOME": "/tmp/x"]) == .notNeeded("KAIRO_HOME override"))
        #expect(LegacyMigration.runAtLaunch(environment: ["AGENTPET_HOME": "/tmp/x"]) == .notNeeded("KAIRO_HOME override"))
    }

    @Test func kairoEnvPrefersNewNamesAndKeepsOldOnesForOneRelease() {
        #expect(KairoEnv.value("HOME", in: ["KAIRO_HOME": "/k", "AGENTPET_HOME": "/a"]) == "/k")
        #expect(KairoEnv.value("HOME", in: ["AGENTPET_HOME": "/a"]) == "/a")
        #expect(KairoEnv.value("HOME", in: ["KAIRO_HOME": "", "AGENTPET_HOME": "/a"]) == "/a")
        #expect(KairoEnv.value("HOME", in: [:]) == nil)
        #expect(PetPaths.default(environment: ["AGENTPET_HOME": "/tmp/old"]).root.path == "/tmp/old")
        #expect(ClaudeConfigDir.discoveryHome(environment: ["AGENTPET_HOME": "/tmp/x"]) == nil)
    }

    @Test func pathsUseKairoNames() {
        let p = PetPaths.default(environment: [:])
        #expect(p.root.lastPathComponent == "Kairo")
        #expect(p.socketURL.lastPathComponent == "kairo.sock")
        #expect(PetPaths.legacy.root.lastPathComponent == "AgentPet")
        #expect(PetPaths.legacy.legacySocketURL.lastPathComponent == "pet.sock")
        #expect(kairoVersion == "0.2.0" || Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") != nil)
    }
}

@Suite struct InstanceLockTests {
    @Test func secondAcquireFailsUntilTheFirstIsReleased() throws {
        let dir = URL(fileURLWithPath: "/tmp/klock-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = PetPaths(root: dir)
        let first = try #require(InstanceLock.acquire(paths: paths))
        #expect(InstanceLock.acquire(paths: paths) == nil, "a second launch must not get the lock")
        first.release()
        let again = InstanceLock.acquire(paths: paths)
        #expect(again != nil, "free again after release")
        again?.release()
    }
}
