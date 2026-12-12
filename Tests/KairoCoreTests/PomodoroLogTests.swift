import Foundation
import Testing
@testable import KairoCore

/// v0.2.3: the Pomodoro tab's log and focus-by-hour chart.
@Suite struct PomodoroLogTests {
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    // MARK: Logging

    @Test func aWorkPhaseThatEndsIsLoggedAndSurvivesARestart() async throws {
        let paths = P3.home()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let clock = Clock(P3.t0)  // 09:00Z
        let monitor = PomodoroMonitor(paths: paths, clock: { clock.now })
        _ = await monitor.start(work: 25, rest: 5)
        clock.advance(25 * 60 + 1)
        await monitor.tick()
        let log = await monitor.sessions
        #expect(log.count == 1)
        #expect(log.first?.completed == true && log.first?.plannedMinutes == 25)
        #expect(log.first?.start == P3.t0 && log.first?.end == P3.t0.addingTimeInterval(25 * 60))

        // The break ending is not a focus block.
        clock.advance(5 * 60)
        await monitor.tick()
        #expect(await monitor.sessions.count == 1)

        let restarted = PomodoroMonitor(paths: paths, clock: { clock.now })
        #expect(await restarted.sessions == log)
    }

    @Test func stoppingDuringWorkLogsTheTimeFocusedButNotABreakOrAFewSeconds() async throws {
        let paths = P3.home()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let clock = Clock(P3.t0)
        let monitor = PomodoroMonitor(paths: paths, clock: { clock.now })

        _ = await monitor.start(work: 25, rest: 5)
        clock.advance(30)
        _ = await monitor.stop()
        #expect(await monitor.sessions.isEmpty)  // under a minute

        _ = await monitor.start(work: 25, rest: 5)
        clock.advance(12 * 60)
        _ = await monitor.stop()
        let log = await monitor.sessions
        #expect(log.count == 1)
        #expect(log.first?.completed == false)
        #expect(abs((log.first?.focusedSeconds ?? 0) - 12 * 60) < 1)

        // Stopped during the break: the finished work is already logged, nothing more.
        _ = await monitor.start(work: 1, rest: 5)
        clock.advance(61)
        await monitor.tick()
        clock.advance(60)
        _ = await monitor.stop()
        #expect(await monitor.sessions.count == 2)
    }

    @Test func phasesThatRolledOverWhileTheAppWasDownAreNotLogged() {
        let s = Pomodoro.start(work: 25, rest: 5, now: P3.t0)
        let (_, events, done) = Pomodoro.advanceLogging(s, now: P3.t0.addingTimeInterval(8 * 3_600 + 7 * 60))  // no phase ends within the grace window
        #expect(events.isEmpty && done.isEmpty)
    }

    @Test func oldSessionsArePruned() {
        let now = P3.t0
        let old = PomodoroSession(id: "old", start: now.addingTimeInterval(-100 * 86_400), end: now.addingTimeInterval(-100 * 86_400 + 1_500),
                                  plannedMinutes: 25, completed: true)
        let recent = PomodoroSession(id: "new", start: now.addingTimeInterval(-3_600), end: now.addingTimeInterval(-2_100),
                                     plannedMinutes: 25, completed: true)
        #expect(PomodoroLogStore.pruned([recent, old], now: now).map(\.id) == ["new"])
    }

    // MARK: The tab

    @Test func focusIsSplitAcrossHoursAndTheRunningPhaseCounts() {
        let day = P3.t0  // 2026-12-08 09:00 UTC
        func at(_ h: Int, _ m: Int) -> Date { utc.date(bySettingHour: h, minute: m, second: 0, of: day)! }
        let sessions = [
            PomodoroSession(id: "a", start: at(9, 50), end: at(10, 15), plannedMinutes: 25, completed: true),
            PomodoroSession(id: "b", start: at(11, 0), end: at(11, 12), plannedMinutes: 25, completed: false),
            // Yesterday, for "earlier".
            PomodoroSession(id: "y", start: at(9, 0).addingTimeInterval(-86_400), end: at(9, 25).addingTimeInterval(-86_400),
                            plannedMinutes: 25, completed: true),
        ]
        let running = PomodoroStatus(running: true, phase: "work", endsAt: at(14, 25), remainingSeconds: nil,
                                     workMinutes: 25, breakMinutes: 5, completedWork: 1)
        let tab = PomodoroTabBuilder.build(status: running, sessions: sessions, now: at(14, 10), cal: utc,
                                           locale: Locale(identifier: "en_GB"))
        #expect(tab.hourly.count == 24)
        #expect(abs(tab.hourly[9].minutes - 10) < 0.01)
        #expect(abs(tab.hourly[10].minutes - 15) < 0.01)
        #expect(abs(tab.hourly[11].minutes - 12) < 0.01)
        #expect(abs(tab.hourly[14].minutes - 10) < 0.01)  // 14:00 to now, the phase still running
        #expect(tab.todayFocusedMinutes == 47)
        #expect(tab.todayCount == 1)  // completed only
        #expect(tab.today.map(\.id) == ["b", "a"])  // newest first, the running phase is not in the log
        #expect(tab.today.first?.timeText == "11:00–11:12" && tab.today.first?.completed == false)
        #expect(tab.earlier.count == 1 && tab.earlier.first?.minutes == 25 && tab.earlier.first?.count == 1)
        #expect(tab.running?.phase == "work")
    }

    @Test func stoppedTimerAndEmptyLogStillGiveAFullDay() {
        let tab = PomodoroTabBuilder.build(status: PomodoroStatus(running: false), sessions: [], now: P3.t0, cal: utc)
        #expect(tab.running == nil)
        #expect(tab.hourly.count == 24 && tab.hourly.allSatisfy { $0.minutes == 0 })
        #expect(tab.today.isEmpty && tab.earlier.isEmpty && tab.todayFocusedMinutes == 0)
    }

    @Test func thePanelGetsAPomodoroTabOnlyWhenItHasOne() {
        let tab = PomodoroTabBuilder.build(status: nil, sessions: [], now: P3.t0, cal: utc)
        let with = PanelBuilder.build(readings: [], history: [], enabled: [], calendar: nil, pomodoro: tab, now: P3.t0)
        #expect(with.tabs.last?.id == "pomodoro")
        #expect(with.pomodoro == tab)
        let without = PanelBuilder.build(readings: [], history: [], enabled: [], calendar: nil, now: P3.t0)
        #expect(!without.tabs.contains { $0.id == "pomodoro" })
    }
}
