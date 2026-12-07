import Foundation

public enum AtomicFile {
    /// Writes a temp file in the same directory, then rename(2)s it over the target.
    public static func write(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        // Owner-only (0600): state holds account emails.
        guard FileManager.default.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw POSIXError(.EIO)
        }
        if rename(tmp.path, url.path) != 0 {
            let code = errno
            try? FileManager.default.removeItem(at: tmp)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}

/// state.json (CONTRACTS.md section 6). Survives restart.
public struct PetState: Codable, Sendable, Equatable {
    public var version: Int
    /// alert key -> when it fired
    public var firedAlerts: [String: Date]
    /// last good reading per account x window (saved as fresh; always shown as stale once restored)
    public var lastGood: [UsageReading]
    public var lastRefresh: Date?
    /// "provider|org:<id>" -> email, learned from entries that carry both. Lets an org-only source merge with
    /// the same account seen by email. Optional so older state files still decode.
    public var aliases: [String: String]?

    public init(firedAlerts: [String: Date] = [:], lastGood: [UsageReading] = [], lastRefresh: Date? = nil,
                aliases: [String: String]? = nil) {
        self.version = 1
        self.firedAlerts = firedAlerts
        self.lastGood = lastGood
        self.lastRefresh = lastRefresh
        self.aliases = aliases
    }
}

public final class StateStore: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()

    public init(url: URL) { self.url = url }

    /// Missing file: empty state. Corrupt file: moved to state.json.corrupt, empty state.
    public func load() -> PetState {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url) else { return PetState() }
        if let s = try? PetJSON.decoder().decode(PetState.self, from: data) { return s }
        let aside = url.appendingPathExtension("corrupt")
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.moveItem(at: url, to: aside)
        return PetState()
    }

    public func save(_ state: PetState) throws {
        lock.lock(); defer { lock.unlock() }
        try AtomicFile.write(PetJSON.encoder(pretty: true).encode(state), to: url)
    }
}
