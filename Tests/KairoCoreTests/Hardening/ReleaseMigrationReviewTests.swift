import Foundation
import Testing
@testable import KairoCore

@Suite struct ReleaseMigrationReviewTests {
    @Test func destinationRootAliasLeavesLegacyFolderUntouched() throws {
        let workspace = try HardeningWorkspace()
        defer { workspace.remove() }
        let fm = FileManager.default
        let legacy = PetPaths(root: workspace.url.appendingPathComponent("AgentPet"))
        let target = PetPaths(root: workspace.url.appendingPathComponent("Kairo"))
        try fm.createDirectory(at: legacy.root, withIntermediateDirectories: false)
        let contents = Data("existing state".utf8)
        try contents.write(to: legacy.stateURL)
        try fm.createSymbolicLink(at: target.root, withDestinationURL: legacy.root)

        LegacyMigration.run(from: legacy, to: target)

        #expect(try fm.contentsOfDirectory(atPath: legacy.root.path) == ["state.json"])
        #expect(try Data(contentsOf: legacy.stateURL) == contents)
    }

    @Test func destinationSubdirectoryAliasLeavesLegacyFolderUntouched() throws {
        let workspace = try HardeningWorkspace()
        defer { workspace.remove() }
        let fm = FileManager.default
        let legacy = PetPaths(root: workspace.url.appendingPathComponent("AgentPet"))
        let target = PetPaths(root: workspace.url.appendingPathComponent("Kairo"))
        let sourceLogs = legacy.root.appendingPathComponent("logs")
        let sourceLog = sourceLogs.appendingPathComponent("example.log")
        try fm.createDirectory(at: sourceLogs, withIntermediateDirectories: true)
        try fm.createDirectory(at: target.root, withIntermediateDirectories: false)
        let contents = Data("existing log".utf8)
        try contents.write(to: sourceLog)
        try fm.createSymbolicLink(at: target.root.appendingPathComponent("logs"), withDestinationURL: legacy.root)

        LegacyMigration.run(from: legacy, to: target)

        #expect(try fm.contentsOfDirectory(atPath: legacy.root.path) == ["logs"])
        #expect(try Data(contentsOf: sourceLog) == contents)
    }

    @Test func anUncopiedSubtreeDoesNotSetTheCompletionMarker() throws {
        let workspace = try HardeningWorkspace()
        defer { workspace.remove() }
        let fm = FileManager.default
        let legacy = PetPaths(root: workspace.url.appendingPathComponent("AgentPet"))
        let target = PetPaths(root: workspace.url.appendingPathComponent("Kairo"))
        let external = workspace.url.appendingPathComponent("external")
        let sourceLogs = legacy.root.appendingPathComponent("logs")
        let targetLogs = target.root.appendingPathComponent("logs")
        try fm.createDirectory(at: sourceLogs, withIntermediateDirectories: true)
        try fm.createDirectory(at: target.root, withIntermediateDirectories: false)
        try fm.createDirectory(at: external, withIntermediateDirectories: false)
        let contents = Data("must migrate".utf8)
        try contents.write(to: sourceLogs.appendingPathComponent("example.log"))
        try fm.createSymbolicLink(at: targetLogs, withDestinationURL: external)

        LegacyMigration.run(from: legacy, to: target)

        let marker = target.root.appendingPathComponent(LegacyMigration.markerName)
        #expect(!fm.fileExists(atPath: marker.path))
        #expect(try fm.contentsOfDirectory(atPath: external.path).isEmpty)
        try fm.removeItem(at: targetLogs)
        LegacyMigration.run(from: legacy, to: target)
        #expect((try? Data(contentsOf: targetLogs.appendingPathComponent("example.log"))) == contents)
    }
}
