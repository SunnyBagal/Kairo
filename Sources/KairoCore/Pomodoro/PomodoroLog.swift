import Foundation

/// v0.2.3: one focus block from the Pomodoro timer. A work phase that ran to its end is `completed`; a work phase
/// stopped early is kept too (with the time actually focused) when it lasted at least a minute.
public struct PomodoroSession: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var start: Date
    public var end: Date
    /// The work length that was set when it started.
    public var plannedMinutes: Int
    public var completed: Bool

    public init(id: String, start: Date, end: Date, plannedMinutes: Int, completed: Bool) {
        self.id = id
        self.start = start
        self.end = end
        self.plannedMinutes = plannedMinutes
        self.completed = completed
    }

    public var focusedSeconds: TimeInterval { max(0, end.timeIntervalSince(start)) }
}

/// pomodoro-log.json (0600, atomic). Kept for `keepDays`; older sessions are dropped on save.
public enum PomodoroLogStore {
    public static let keepDays = 90
    /// Stopped work shorter than this is not logged.
    public static let minimumStoppedSeconds: TimeInterval = 60

    public static func load(_ url: URL) -> [PomodoroSession] {
        guard let data = try? Data(contentsOf: url),
              let sessions = try? PetJSON.decoder().decode([PomodoroSession].self, from: data) else { return [] }
        return sessions.sorted { $0.start < $1.start }
    }

    public static func pruned(_ sessions: [PomodoroSession], now: Date) -> [PomodoroSession] {
        let cutoff = now.addingTimeInterval(-Double(keepDays) * 86_400)
        return sessions.filter { $0.end >= cutoff }.sorted { $0.start < $1.start }
    }

    public static func save(_ sessions: [PomodoroSession], to url: URL) {
        guard let data = try? PetJSON.encoder(pretty: true).encode(sessions) else { return }
        try? AtomicFile.write(data, to: url)
    }
}
