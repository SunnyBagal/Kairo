import Foundation
import Testing
@testable import KairoCore

/// Phase 3 review (since the Phase 2 gate). Locks the persistence and alert-timing holes
/// the earlier suites do not: a save that does not land, the 120 s pomodoro grace, and a
/// slow usage sibling holding the alert while the panel still updates.
@Suite struct FinalReviewPersistenceTests {
    @Test func corruptPomodoroFileIsStopped() async {
        let paths = P3.home()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        try! "not json".write(to: paths.pomodoroURL, atomically: true, encoding: .utf8)
        let monitor = PomodoroMonitor(paths: paths, clock: { P3.t0 })
        #expect(await monitor.status().running == false)
    }

    /// Contract: a phase that ended more than 120 s ago rolls forward with no event.
    /// Exactly 120 s is still announced. One long break so only that phase is due.
    @Test func graceAnnouncesAtOneHundredTwentySecondsAndIsSilentAfter() {
        let saved = Pomodoro.start(work: 25, rest: 60, now: P3.t0)
        let ended = saved.phaseEndsAt
        let (_, atGrace) = Pomodoro.advance(saved, now: ended.addingTimeInterval(Pomodoro.lateGraceSeconds))
        #expect(atGrace.count == 1)
        #expect(atGrace.first?.dedupeKey?.hasSuffix(":work-end") == true)

        let (rolled, past) = Pomodoro.advance(saved, now: ended.addingTimeInterval(Pomodoro.lateGraceSeconds + 1))
        #expect(past.isEmpty)
        #expect(rolled?.phase == .rest)
    }

    /// `save()` discards a write error. The in-memory timer is running, but a restart sees no file
    /// it can read, so the timer is gone.
    @Test func aTimerThatCannotBeSavedDoesNotResume() async throws {
        let paths = P3.home()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        try FileManager.default.createDirectory(at: paths.pomodoroURL, withIntermediateDirectories: true)
        let clock = Clock(P3.t0)
        let monitor = PomodoroMonitor(paths: paths, clock: { clock.now })
        let started = await monitor.start(work: 25, rest: 5)
        #expect(started.running)
        #expect(await monitor.status().phase == "work")

        let restarted = PomodoroMonitor(paths: paths, clock: { clock.now })
        #expect(await restarted.status().running == false)
    }

    /// The ledger is updated in memory before the write. The running monitor does not remind twice.
    /// A new monitor, which has to read `calendar.json`, does.
    @Test func aReminderLedgerThatCannotBeWrittenFiresAgainAfterRestart() async throws {
        let paths = P3.home()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        try FileManager.default.createDirectory(at: paths.calendarURL, withIntermediateDirectories: true)
        let cal = FakeCalendar(events: [CalendarReminderTests.event(startIn: 10)])
        let monitor = NextEventMonitor(paths: paths, source: cal, clock: { P3.t0 })
        #expect(await monitor.check().count == 1)
        #expect(await monitor.check().isEmpty)

        let restarted = NextEventMonitor(paths: paths, source: cal, clock: { P3.t0 })
        let again = await restarted.check()
        #expect(again.count == 1)
        #expect(again.first?.dedupeKey == "calendar:E1:\(Int64(CalendarReminderTests.event(startIn: 10).start.timeIntervalSince1970)):15")
    }
}

@Suite struct FinalReviewAlertTimingTests {
    @Test func aSlowProviderDoesNotHoldThePanelButHoldsTheUsageAlert() async throws {
        let now = Date()
        let resets = now.addingTimeInterval(3600)
        let payload = Data("""
        [{"provider":"codex","usage":{"accountEmail":"work@example.com","updatedAt":"\(ISO8601.string(now))","primary":{"usedPercent":94,"windowMinutes":300,"resetsAt":"\(ISO8601.string(resets))"}}}]
        """.utf8)
        let marks = AlertMarks()
        let runner = PacedRunner(slowProvider: "claude", payload: payload, pause: .milliseconds(400), marks: marks)
        let home = TH.tempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        try #"{"threshold":90,"fetchTimeoutSeconds":5,"providers":[{"id":"codex"},{"id":"claude"}]}"#
            .write(to: home.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        let monitor = UsageMonitor(paths: PetPaths(root: home),
                                    fetcher: UsageFetcher(runner: runner, codexbarPath: "/bin/echo"),
                                    clock: { now })
        await monitor.setOnUpdate { update in
            let codex = update.readings.contains { $0.provider == "codex" && $0.usedPercent == 94 }
            if codex, update.alertEvent == nil { marks.notePanel() }
            if update.alertEvent != nil { marks.noteAlert() }
        }

        let output = try #require(await monitor.refresh())
        #expect(output.alertEvent != nil)
        let snap = marks.snapshot
        let panel = try #require(snap.panel)
        let slow = try #require(snap.slowDone)
        let alert = try #require(snap.alert)
        #expect(panel < slow)
        #expect(slow <= alert)
    }
}

/// Codex answers at once. Claude sleeps, then returns an empty list. Records when the slow run ends.
private final class PacedRunner: CommandRunner, @unchecked Sendable {
    let slowProvider: String
    let payload: Data
    let pause: Duration
    let marks: AlertMarks

    init(slowProvider: String, payload: Data, pause: Duration, marks: AlertMarks) {
        self.slowProvider = slowProvider
        self.payload = payload
        self.pause = pause
        self.marks = marks
    }

    func run(executable: String, arguments: [String], environment: [String: String]?,
             timeout: TimeInterval) async -> RunResult {
        let provider = Self.provider(in: arguments)
        if provider == slowProvider {
            try? await Task.sleep(for: pause)
            marks.noteSlowDone()
            return RunResult(exitCode: 0, stdout: Data("[]".utf8), stderr: Data(), timedOut: false)
        }
        return RunResult(exitCode: 0, stdout: payload, stderr: Data(), timedOut: false)
    }

    private static func provider(in arguments: [String]) -> String? {
        guard let i = arguments.firstIndex(of: "--provider"), arguments.indices.contains(i + 1) else { return nil }
        return arguments[i + 1]
    }
}

private final class AlertMarks: @unchecked Sendable {
    struct Snap { var panel: ContinuousClock.Instant?; var slowDone: ContinuousClock.Instant?; var alert: ContinuousClock.Instant? }
    private let lock = NSLock()
    private let clock = ContinuousClock()
    private var panel: ContinuousClock.Instant?
    private var slowDone: ContinuousClock.Instant?
    private var alert: ContinuousClock.Instant?

    func notePanel() { lock.lock(); if panel == nil { panel = clock.now }; lock.unlock() }
    func noteSlowDone() { lock.lock(); slowDone = clock.now; lock.unlock() }
    func noteAlert() { lock.lock(); alert = clock.now; lock.unlock() }
    var snapshot: Snap { lock.lock(); defer { lock.unlock() }; return Snap(panel: panel, slowDone: slowDone, alert: alert) }
}
