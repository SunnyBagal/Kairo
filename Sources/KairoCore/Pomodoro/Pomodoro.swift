import Foundation

/// CONTRACTS v1.6 section 10. Work/break timer, persisted in pomodoro.json so a restart resumes it.
public struct PomodoroState: Codable, Sendable, Equatable {
    public enum Phase: String, Codable, Sendable { case work, rest = "break" }

    /// Start time in epoch ms: names this session in dedupe keys.
    public var sessionId: String
    public var phase: Phase
    public var phaseEndsAt: Date
    public var workMinutes: Int
    public var breakMinutes: Int
    /// Work phases completed in this session.
    public var completedWork: Int

    public init(sessionId: String, phase: Phase, phaseEndsAt: Date, workMinutes: Int, breakMinutes: Int, completedWork: Int = 0) {
        self.sessionId = sessionId
        self.phase = phase
        self.phaseEndsAt = phaseEndsAt
        self.workMinutes = workMinutes
        self.breakMinutes = breakMinutes
        self.completedWork = completedWork
    }
}

/// What `pet pomodoro status` and the UI see.
public struct PomodoroStatus: Codable, Sendable, Equatable {
    public var running: Bool
    public var phase: String?
    public var endsAt: Date?
    public var remainingSeconds: Int?
    public var workMinutes: Int?
    public var breakMinutes: Int?
    public var completedWork: Int?

    public init(running: Bool, phase: String? = nil, endsAt: Date? = nil, remainingSeconds: Int? = nil,
                workMinutes: Int? = nil, breakMinutes: Int? = nil, completedWork: Int? = nil) {
        self.running = running
        self.phase = phase
        self.endsAt = endsAt
        self.remainingSeconds = remainingSeconds
        self.workMinutes = workMinutes
        self.breakMinutes = breakMinutes
        self.completedWork = completedWork
    }

    enum CodingKeys: String, CodingKey { case running, phase, endsAt, remainingSeconds, workMinutes, breakMinutes, completedWork }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(running, forKey: .running)
        try c.encode(phase, forKey: .phase)
        try c.encode(endsAt, forKey: .endsAt)
        try c.encode(remainingSeconds, forKey: .remainingSeconds)
        try c.encode(workMinutes, forKey: .workMinutes)
        try c.encode(breakMinutes, forKey: .breakMinutes)
        try c.encode(completedWork, forKey: .completedWork)
    }
}

/// Socket request body for op `pomodoro`.
public struct PomodoroCommand: Codable, Sendable, Equatable {
    public enum Action: String, Codable, Sendable { case start, stop, status }
    public var action: Action
    public var workMinutes: Int?
    public var breakMinutes: Int?

    public init(action: Action, workMinutes: Int? = nil, breakMinutes: Int? = nil) {
        self.action = action
        self.workMinutes = workMinutes
        self.breakMinutes = breakMinutes
    }
}

public enum Pomodoro {
    public static let workRange = 1...180
    public static let breakRange = 1...60
    /// A phase that ended while the app was down is announced only if it ended at most this long ago.
    public static let lateGraceSeconds: TimeInterval = 120

    public static func start(work: Int, rest: Int, now: Date) -> PomodoroState {
        let w = min(workRange.upperBound, max(workRange.lowerBound, work))
        let b = min(breakRange.upperBound, max(breakRange.lowerBound, rest))
        return PomodoroState(sessionId: String(Int64(now.timeIntervalSince1970 * 1000)), phase: .work,
                             phaseEndsAt: now.addingTimeInterval(TimeInterval(w * 60)), workMinutes: w, breakMinutes: b)
    }

    /// Rolls the timer forward to `now`. Each phase end inside the grace window gives one event; older ends (app was
    /// down) roll forward silently. Work and break alternate until stopped.
    public static func advance(_ state: PomodoroState?, now: Date) -> (PomodoroState?, [PetEvent]) {
        let (s, events, _) = advanceLogging(state, now: now)
        return (s, events)
    }

    /// `advance`, plus the work phases that ended inside the grace window (the ones the user was there for),
    /// as completed sessions for the log (v0.2.3). Phases that rolled forward while the app was down are not logged.
    public static func advanceLogging(_ state: PomodoroState?, now: Date) -> (PomodoroState?, [PetEvent], [PomodoroSession]) {
        guard var s = state else { return (nil, [], []) }
        var events: [PetEvent] = []
        var done: [PomodoroSession] = []
        var guardCount = 0
        while now >= s.phaseEndsAt, guardCount < 100_000 {
            guardCount += 1
            let endedAt = s.phaseEndsAt
            let ended = s.phase
            if ended == .work { s.completedWork += 1 }
            let late = now.timeIntervalSince(endedAt) > lateGraceSeconds
            if !late { events.append(event(ended: ended, state: s)) }
            if !late, ended == .work {
                done.append(PomodoroSession(id: "\(s.sessionId)-\(s.completedWork)", start: endedAt.addingTimeInterval(-TimeInterval(s.workMinutes * 60)),
                                            end: endedAt, plannedMinutes: s.workMinutes, completed: true))
            }
            s.phase = ended == .work ? .rest : .work
            s.phaseEndsAt = endedAt.addingTimeInterval(TimeInterval((s.phase == .work ? s.workMinutes : s.breakMinutes) * 60))
        }
        return (s, events, done)
    }

    /// The focus block a stop cuts short: a running work phase, from its start to `now`. nil during a break.
    public static func stoppedWork(_ state: PomodoroState?, now: Date) -> PomodoroSession? {
        guard let s = state, s.phase == .work else { return nil }
        let start = s.phaseEndsAt.addingTimeInterval(-TimeInterval(s.workMinutes * 60))
        let end = min(now, s.phaseEndsAt)
        guard end.timeIntervalSince(start) >= PomodoroLogStore.minimumStoppedSeconds else { return nil }
        return PomodoroSession(id: "\(s.sessionId)-\(s.completedWork)-stopped", start: start, end: end,
                               plannedMinutes: s.workMinutes, completed: false)
    }

    /// source cli, priority high (the UI plays the alert sound, Glass), anim alert (never roar).
    public static func event(ended: PomodoroState.Phase, state s: PomodoroState) -> PetEvent {
        let title: String, body: String, key: String
        switch ended {
        case .work:
            title = "Pomodoro: break time"
            body = "\(s.workMinutes) min of work done. Take \(s.breakMinutes) min."
            key = "pomodoro:\(s.sessionId):\(s.completedWork):work-end"
        case .rest:
            title = "Pomodoro: back to work"
            body = "Break over. Next: \(s.workMinutes) min of work."
            key = "pomodoro:\(s.sessionId):\(s.completedWork):break-end"
        }
        return PetEvent(type: "pomodoro.tick", source: "cli", title: title, body: body, anim: .alert, priority: .high,
                        dedupeKey: key, ttlSeconds: 3600)
    }

    public static func status(_ s: PomodoroState?, now: Date) -> PomodoroStatus {
        guard let s else { return PomodoroStatus(running: false) }
        return PomodoroStatus(running: true, phase: s.phase.rawValue, endsAt: s.phaseEndsAt,
                              remainingSeconds: max(0, Int(s.phaseEndsAt.timeIntervalSince(now).rounded(.up))),
                              workMinutes: s.workMinutes, breakMinutes: s.breakMinutes, completedWork: s.completedWork)
    }
}

/// Owns the running timer. Saves pomodoro.json (0600, atomic) on every change; a missing file means stopped.
public actor PomodoroMonitor {
    public private(set) var state: PomodoroState?
    private let url: URL
    private let clock: @Sendable () -> Date
    private var loop: Task<Void, Never>?
    private var loopEnabled = false
    private var onEvent: (@Sendable (PetEvent) async -> Void)?
    private var onChange: (@Sendable (PomodoroStatus) async -> Void)?
    private var onLog: (@Sendable ([PomodoroSession]) async -> Void)?
    private let logURL: URL
    /// v0.2.3: finished and stopped focus blocks, oldest first (last `PomodoroLogStore.keepDays` days).
    public private(set) var sessions: [PomodoroSession]

    public init(paths: PetPaths, clock: @escaping @Sendable () -> Date = Date.init) {
        url = paths.pomodoroURL
        logURL = paths.pomodoroLogURL
        self.clock = clock
        state = (try? Data(contentsOf: url)).flatMap { try? PetJSON.decoder().decode(PomodoroState.self, from: $0) }
        sessions = PomodoroLogStore.pruned(PomodoroLogStore.load(paths.pomodoroLogURL), now: clock())
    }

    /// Fires whenever a session is added to the log.
    public func setOnLog(_ f: @escaping @Sendable ([PomodoroSession]) async -> Void) { onLog = f }

    private func log(_ new: [PomodoroSession]) async {
        guard !new.isEmpty else { return }
        let known = Set(sessions.map(\.id))
        let added = new.filter { !known.contains($0.id) }
        guard !added.isEmpty else { return }
        sessions = PomodoroLogStore.pruned(sessions + added, now: clock())
        PomodoroLogStore.save(sessions, to: logURL)
        await onLog?(sessions)
    }

    public func setOnEvent(_ f: @escaping @Sendable (PetEvent) async -> Void) { onEvent = f }
    /// Fires on start, stop and every phase change (the UI badge). Status `running: false` means stopped.
    public func setOnChange(_ f: @escaping @Sendable (PomodoroStatus) async -> Void) { onChange = f }

    public func start(work: Int, rest: Int) async -> PomodoroStatus {
        state = Pomodoro.start(work: work, rest: rest, now: clock())
        save()
        if loopEnabled { ensureLoopRunning() }
        let st = Pomodoro.status(state, now: clock())
        await onChange?(st)
        return st
    }

    public func stop() async -> PomodoroStatus {
        let cut = Pomodoro.stoppedWork(state, now: clock())
        state = nil
        loop?.cancel()
        loop = nil
        try? FileManager.default.removeItem(at: url)
        let st = PomodoroStatus(running: false)
        await onChange?(st)
        if let cut { await log([cut]) }
        return st
    }

    public func status() -> PomodoroStatus { Pomodoro.status(state, now: clock()) }

    /// Rolls forward and delivers due events. Returns them (tests).
    @discardableResult
    public func tick() async -> [PetEvent] {
        guard state != nil else { return [] }
        let before = state
        let (next, events, done) = Pomodoro.advanceLogging(state, now: clock())
        state = next
        if state != before {
            save()
            await onChange?(Pomodoro.status(state, now: clock()))
        }
        await log(done)
        for e in events { await onEvent?(e) }
        return events
    }

    /// Checks at most every 5 s and right at each phase end, only while a timer is actually running.
    public func startLoop() {
        loopEnabled = true
        if state != nil { ensureLoopRunning() }
    }

    private func ensureLoopRunning() {
        guard loop == nil, state != nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.tick()
                guard let wait = await self.secondsToNextCheckIfRunning() else { break }
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
            await self?.clearLoopIfFinished()
        }
    }

    private func clearLoopIfFinished() {
        if state == nil { loop = nil }
    }

    public func stopLoop() {
        loopEnabled = false
        loop?.cancel()
        loop = nil
    }

    private func secondsToNextCheckIfRunning() -> Double? {
        guard let s = state else { return nil }
        return min(5, max(0.2, s.phaseEndsAt.timeIntervalSince(clock()) + 0.05))
    }

    func secondsToNextCheck() -> Double {
        secondsToNextCheckIfRunning() ?? 5
    }

    private func save() {
        guard let s = state, let data = try? PetJSON.encoder(pretty: true).encode(s) else { return }
        try? AtomicFile.write(data, to: url)
    }
}
