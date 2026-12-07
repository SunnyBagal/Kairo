import Foundation

/// v0.1.2 rename (CONTRACTS section 13): one-time copy of AgentPet's data folder into Kairo's.
///
/// Runs at the very top of app launch, before anything reads the paths. Rules:
/// - Only when the Kairo folder has no `config.json` yet and the AgentPet folder exists.
/// - Copies every regular file and subfolder (config, state, cost, pomodoro, calendar, sprite-atlas.json,
///   logs/, producers/) except sockets; keeps the files' POSIX modes; folders are 0700.
/// - Verifies each copied file byte for byte. On any failure it removes only what it copied and returns
///   `.failed`, so the app starts on defaults.
/// - Never writes to, moves or deletes anything in the AgentPet folder.
/// - Writes `.migrated-from-agentpet` (a timestamp only) into the Kairo folder when done.
public enum LegacyMigration {
    public enum Outcome: Equatable, Sendable {
        case notNeeded(String)
        case migrated(files: Int)
        case failed(String)
    }

    public static let markerName = ".migrated-from-agentpet"

    /// App launch entry point. Skipped when `KAIRO_HOME` / `AGENTPET_HOME` points somewhere else (dev and
    /// test runs), so real AgentPet data is never copied into a scratch home.
    @discardableResult
    public static func runAtLaunch(environment: [String: String] = ProcessInfo.processInfo.environment) -> Outcome {
        if KairoEnv.value("HOME", in: environment) != nil { return .notNeeded("KAIRO_HOME override") }
        return run(from: .legacy, to: .default(environment: environment))
    }

    @discardableResult
    public static func run(from legacy: PetPaths = .legacy, to target: PetPaths = .default(),
                           now: Date = Date()) -> Outcome {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: legacy.root.path, isDirectory: &isDir), isDir.boolValue else {
            return .notNeeded("no AgentPet folder")
        }
        // Links: never let the copy write into the AgentPet folder through an alias. The Kairo folder must not be
        // a link, and neither folder may resolve inside the other.
        if (try? fm.destinationOfSymbolicLink(atPath: target.root.path)) != nil { return .notNeeded("Kairo folder is a link") }
        let realLegacy = legacy.root.resolvingSymlinksInPath().standardizedFileURL.path
        let realTarget = target.root.resolvingSymlinksInPath().standardizedFileURL.path
        func inside(_ a: String, _ b: String) -> Bool { a == b || a.hasPrefix(b + "/") }
        guard !inside(realTarget, realLegacy), !inside(realLegacy, realTarget) else {
            return .notNeeded("same folder")
        }
        if fm.fileExists(atPath: target.configURL.path) { return .notNeeded("Kairo config exists") }
        if fm.fileExists(atPath: target.root.appendingPathComponent(markerName).path) {
            return .notNeeded("already migrated")
        }

        var created: [URL] = []  // everything this run created, removed on failure (deepest first)
        func rollback(_ why: String) -> Outcome {
            for url in created.reversed() { try? fm.removeItem(at: url) }
            return .failed(why)
        }

        do {
            if !fm.fileExists(atPath: target.root.path) {
                try fm.createDirectory(at: target.root, withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
                created.append(target.root)
            }
            var count = 0
            var skipped = false
            let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
            guard let walker = fm.enumerator(at: legacy.root, includingPropertiesForKeys: keys,
                                             options: [], errorHandler: { _, _ in true }) else {
                return rollback("cannot list the AgentPet folder")
            }
            for case let src as URL in walker {
                let rel = String(src.standardizedFileURL.path.dropFirst(legacy.root.standardizedFileURL.path.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                guard !rel.isEmpty else { continue }
                let dst = target.root.appendingPathComponent(rel)
                // The destination's parent must really be inside the Kairo folder and outside the AgentPet folder
                // (a link planted in the Kairo folder must not redirect the copy).
                let parent = dst.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
                let root = target.root.resolvingSymlinksInPath().standardizedFileURL.path
                guard inside(parent, root), !inside(parent, realLegacy) else {
                    return rollback("unsafe link in the Kairo folder at \(rel)")
                }
                if (try? fm.destinationOfSymbolicLink(atPath: dst.path)) != nil {
                    // An existing link in the Kairo folder: never write through it. The migration is then not
                    // complete, so no marker: a later launch copies the subtree once the link is gone.
                    walker.skipDescendants()
                    skipped = true
                    continue
                }
                let v = try src.resourceValues(forKeys: Set(keys))
                if v.isSymbolicLink == true { continue }  // never follow links out of the folder
                if v.isDirectory == true {
                    if !fm.fileExists(atPath: dst.path) {
                        try fm.createDirectory(at: dst, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
                        created.append(dst)
                    }
                    continue
                }
                guard v.isRegularFile == true else { continue }  // pet.sock and other sockets/FIFOs
                if fm.fileExists(atPath: dst.path) { continue }  // never overwrite Kairo data
                let data = try Data(contentsOf: src)
                try data.write(to: dst, options: .atomic)
                created.append(dst)
                let mode = (try? fm.attributesOfItem(atPath: src.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0o600
                try fm.setAttributes([.posixPermissions: mode & 0o700], ofItemAtPath: dst.path)
                guard (try? Data(contentsOf: dst)) == data else { return rollback("verify failed for \(rel)") }
                count += 1
            }
            if skipped { return .migrated(files: count) }  // incomplete: no marker, retried next launch
            let marker = target.root.appendingPathComponent(markerName)
            try Data(ISO8601.string(now).utf8).write(to: marker, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marker.path)
            return .migrated(files: count)
        } catch {
            return rollback("copy failed: \(type(of: error))")
        }
    }
}
