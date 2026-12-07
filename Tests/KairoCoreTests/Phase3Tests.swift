import Foundation
import Testing
@testable import KairoCore

// Artu 1, Phase 3 (CONTRACTS v1.6): pomodoro, calendar reminders, config blocks. Codex may extend.

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: Date
    init(_ t: Date) { self.t = t }
    var now: Date { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ s: TimeInterval) { lock.lock(); t = t.addingTimeInterval(s); lock.unlock() }
    func set(_ d: Date) { lock.lock(); t = d; lock.unlock() }
}

final class FakeCalendar: CalendarSource, @unchecked Sendable {
    private let lock = NSLock()
    var auth: CalendarAuthorization
    var grantOnRequest: Bool
    var list: [CalendarEvent]
    private(set) var requests = 0
    init(auth: CalendarAuthorization = .fullAccess, grantOnRequest: Bool = true, events: [CalendarEvent] = []) {
        self.auth = auth
        self.grantOnRequest = grantOnRequest
        self.list = events
    }
    func authorization() -> CalendarAuthorization { lock.lock(); defer { lock.unlock() }; return auth }
    func requestAccess() async -> CalendarAuthorization { grant() }
    private func grant() -> CalendarAuthorization {
        lock.lock(); defer { lock.unlock() }
        requests += 1
        if auth == .notDetermined { auth = grantOnRequest ? .fullAccess : .denied }
        return auth
    }
    func events(from: Date, to: Date) -> [CalendarEvent] {
        lock.lock(); defer { lock.unlock() }
        return list.filter { $0.start < to && $0.end > from }
    }
}

enum P3 {
    static let t0 = ISO8601.parse("2026-12-08T09:00:00Z")!
    static func home(_ configJSON: String? = nil) -> PetPaths {
        let p = PetPaths(root: TH.tempDir())
        if let configJSON { try! Data(configJSON.utf8).write(to: p.configURL) }
        return p
    }
}

@Suite struct PomodoroTests {
    @Test func workThenBreakThenWorkEachEndOnce() {
        var s: PomodoroState? = Pomodoro.start(work: 25, rest: 5, now: P3.t0)
        var (next, ev) = Pomodoro.advance(s, now: P3.t0.addingTimeInterval(24 * 60))
        #expect(ev.isEmpty && next?.phase == .work)
        (next, ev) = Pomodoro.advance(next, now: P3.t0.addingTimeInterval(25 * 60 + 1))
        #expect(ev.map(\.title) == ["Pomodoro: break time"])
        #expect(next?.phase == .rest && next?.completedWork == 1)
        #expect(next?.phaseEndsAt == P3.t0.addingTimeInterval(30 * 60))
        s = next
        (next, ev) = Pomodoro.advance(s, now: P3.t0.addingTimeInterval(25 * 60 + 2))
        #expect(ev.isEmpty)
        (next, ev) = Pomodoro.advance(next, now: P3.t0.addingTimeInterval(30 * 60))
        #expect(ev.map(\.title) == ["Pomodoro: back to work"])
        #expect(next?.phase == .work && next?.phaseEndsAt == P3.t0.addingTimeInterval(55 * 60))
    }

    @Test func eventsAreCliGlassNotRoarAndDedupeByCycle() {
        let s = Pomodoro.start(work: 1, rest: 1, now: P3.t0)
        let (_, ev) = Pomodoro.advance(s, now: P3.t0.addingTimeInterval(60))
        let e = ev[0]
        #expect(e.source == "cli" && e.type == "pomodoro.tick" && e.priority == .high && e.anim == .alert)
        #expect(e.dedupeKey == "pomodoro:\(s.sessionId):1:work-end")
        let (_, ev2) = Pomodoro.advance(s, now: P3.t0.addingTimeInterval(180))  // work end, break end, next work end
        #expect(Set(ev2.compactMap(\.dedupeKey)).count == 3)
        #expect(ev2.allSatisfy { $0.normalized().map(\.source) == .success("cli") })
    }

    @Test func endsWhileAppWasDownRollForwardSilently() {
        let s = Pomodoro.start(work: 25, rest: 5, now: P3.t0)
        // 3 h later: 6 full cycles passed; nothing is announced late, the timer is in step.
        let (next, ev) = Pomodoro.advance(s, now: P3.t0.addingTimeInterval(3 * 3600 + 5 * 60))  // last end 5 min ago
        #expect(ev.isEmpty)
        #expect(next?.completedWork == 6 && next?.phase == .work)
        #expect(next?.phaseEndsAt == P3.t0.addingTimeInterval(3 * 3600 + 25 * 60))
        // Within the grace window it is still announced.
        let (_, ev2) = Pomodoro.advance(s, now: P3.t0.addingTimeInterval(25 * 60 + 90))
        #expect(ev2.count == 1)
    }

    @Test func minutesAreClamped() {
        let s = Pomodoro.start(work: 0, rest: 999, now: P3.t0)
        #expect(s.workMinutes == 1 && s.breakMinutes == 60)
    }

    @Test func restartResumesTheSavedTimer() async throws {
        let paths = P3.home()
        let clock = Clock(P3.t0)
        let a = PomodoroMonitor(paths: paths, clock: { clock.now })
        let st = await a.start(work: 25, rest: 5)
        #expect(st.running && st.phase == "work" && st.remainingSeconds == 1500)
        let attrs = try FileManager.default.attributesOfItem(atPath: paths.pomodoroURL.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)

        clock.advance(10 * 60)
        let b = PomodoroMonitor(paths: paths, clock: { clock.now })  // "restart"
        #expect(await b.status().remainingSeconds == 900)
        clock.advance(15 * 60)
        let ev = await b.tick()
        #expect(ev.count == 1 && ev[0].title == "Pomodoro: break time")
        #expect(await b.tick().isEmpty)
        let c = PomodoroMonitor(paths: paths, clock: { clock.now })  // restart after the event: no repeat
        #expect(await c.tick().isEmpty)
        #expect(await c.status().phase == "break")

        #expect(await c.stop().running == false)
        #expect(!FileManager.default.fileExists(atPath: paths.pomodoroURL.path))
        #expect(await PomodoroMonitor(paths: paths, clock: { clock.now }).status().running == false)
    }

    @Test func statusEncodesStableShape() throws {
        let obj = try JSONSerialization.jsonObject(with: PetJSON.encoder().encode(PomodoroStatus(running: false))) as! [String: Any]
        #expect(Set(obj.keys) == ["running", "phase", "endsAt", "remainingSeconds", "workMinutes", "breakMinutes", "completedWork"])
    }
}

@Suite struct CalendarReminderTests {
    static func event(_ id: String = "E1", startIn minutes: Double, allDay: Bool = false) -> CalendarEvent {
        let start = P3.t0.addingTimeInterval(minutes * 60)
        return CalendarEvent(id: id, title: "Standup", start: start, end: start.addingTimeInterval(1800), isAllDay: allDay)
    }

    @Test func fifteenThenFiveEachOnce() {
        let e = Self.event(startIn: 30)
        var fired: [String: Date] = [:]
        func at(_ m: Double) -> [CalendarReminders.Due] {
            let r = CalendarReminders.due(events: [e], minutes: [15, 5], fired: fired, now: P3.t0.addingTimeInterval(m * 60))
            fired = r.fired
            return r.due
        }
        #expect(at(14).isEmpty)
        #expect(at(15).map(\.minutes) == [15])
        #expect(at(16).isEmpty)
        #expect(at(24.9).isEmpty)
        #expect(at(25).map(\.minutes) == [5])
        #expect(at(29).isEmpty)
        #expect(at(31).isEmpty)  // started
    }

    @Test func lateStartSendsOnlyTheClosestReminder() {
        let e = Self.event(startIn: 4)
        let r = CalendarReminders.due(events: [e], minutes: [15, 5], fired: [:], now: P3.t0)
        #expect(r.due.map(\.minutes) == [5])
        #expect(r.fired.count == 2)
        #expect(CalendarReminders.due(events: [e], minutes: [15, 5], fired: r.fired, now: P3.t0.addingTimeInterval(60)).due.isEmpty)
    }

    @Test func occurrencesOfARecurringEventAreSeparate() {
        let a = Self.event("R", startIn: 10)
        var b = a
        b.start = a.start.addingTimeInterval(86400)
        b.end = a.end.addingTimeInterval(86400)
        let r1 = CalendarReminders.due(events: [a, b], minutes: [15, 5], fired: [:], now: P3.t0)
        #expect(r1.due.count == 1)
        let r2 = CalendarReminders.due(events: [a, b], minutes: [15, 5], fired: r1.fired, now: P3.t0.addingTimeInterval(86400))
        #expect(r2.due.map(\.event.start) == [b.start])
    }

    @Test func allDayEventsNeverRemind() {
        #expect(CalendarReminders.due(events: [Self.event(startIn: 3, allDay: true)], minutes: [15, 5], fired: [:], now: P3.t0).due.isEmpty)
    }

    @Test func ledgerForgetsOldOccurrences() {
        let old = ["E|\(Int64(P3.t0.timeIntervalSince1970) - 3 * 86400)|5": P3.t0]
        #expect(CalendarReminders.due(events: [], minutes: [5], fired: old, now: P3.t0).fired.isEmpty)
    }

    @Test func eventShapeAndDedupeKey() {
        let e = Self.event(startIn: 5)
        let ev = CalendarReminders.event(.init(event: e, minutes: 5), now: P3.t0, timeZone: TimeZone(identifier: "UTC")!)
        #expect(ev.title == "In 5 min: Standup" && ev.body == "09:05 to 09:35")
        #expect(ev.source == "calendar" && ev.type == "calendar.next" && ev.priority == .high && ev.anim == .alert)
        #expect(ev.dedupeKey == "calendar:E1:\(Int64(e.start.timeIntervalSince1970)):5")
        let fifteen = CalendarReminders.event(.init(event: Self.event(startIn: 15), minutes: 15), now: P3.t0)
        #expect(fifteen.priority == .normal)
        #expect(ev.normalized().map(\.source) == .success("calendar"))
    }
}

@Suite(.serialized) struct NextEventMonitorTests {
    @Test func remindersFireOnceAcrossRestart() async throws {
        let paths = P3.home()
        let clock = Clock(P3.t0)
        let cal = FakeCalendar(events: [CalendarReminderTests.event(startIn: 15), CalendarReminderTests.event("all", startIn: 15, allDay: true)])
        let m = NextEventMonitor(paths: paths, source: cal, clock: { clock.now })
        let first = await m.check()
        #expect(first.count == 1 && first[0].title == "In 15 min: Standup")
        #expect(await m.check().isEmpty)
        let restarted = NextEventMonitor(paths: paths, source: cal, clock: { clock.now })
        #expect(await restarted.check().isEmpty)
        clock.advance(10 * 60)
        #expect(await restarted.check().map(\.priority) == [.high])
        let status = await restarted.status()
        #expect(status.authorization == .fullAccess && status.upcoming.map(\.id) == ["E1"])
        let attrs = try FileManager.default.attributesOfItem(atPath: paths.calendarURL.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)
        let ledger = try String(contentsOf: paths.calendarURL, encoding: .utf8)
        #expect(!ledger.contains("Standup"))  // ids and times only
    }

    @Test func asksOnceAndDoesNothingWithoutAccess() async {
        let cal = FakeCalendar(auth: .notDetermined, grantOnRequest: false, events: [CalendarReminderTests.event(startIn: 5)])
        let m = NextEventMonitor(paths: P3.home(), source: cal, clock: { P3.t0 })
        #expect(await m.check().isEmpty)
        #expect(await m.check().isEmpty)
        #expect(cal.requests == 1)
        let st = await m.status()
        #expect(st.authorization == .denied && st.upcoming.isEmpty)
    }

    @Test func disabledInConfigNeverAsksOrReads() async {
        let cal = FakeCalendar(auth: .notDetermined, events: [CalendarReminderTests.event(startIn: 5)])
        let m = NextEventMonitor(paths: P3.home(#"{"calendar":{"enabled":false}}"#), source: cal, clock: { P3.t0 })
        #expect(await m.check().isEmpty)
        #expect(cal.requests == 0)
        #expect(await m.status().enabled == false)
    }

    @Test func noUsageStringIsReportedNotAsked() async {
        let cal = FakeCalendar(auth: .noUsageString)
        let m = NextEventMonitor(paths: P3.home(), source: cal, clock: { P3.t0 })
        #expect(await m.check().isEmpty)
        #expect(cal.requests == 0)
        #expect(await m.status().authorization == .noUsageString)
    }

    @Test func customReminderMinutes() async {
        let cal = FakeCalendar(events: [CalendarReminderTests.event(startIn: 30)])
        let m = NextEventMonitor(paths: P3.home(#"{"calendar":{"reminderMinutes":[30, 30, 0, 999]}}"#), source: cal, clock: { P3.t0 })
        #expect(await m.check().count == 1)
        #expect(await m.status().reminderMinutes == [30])
    }
}

@Suite struct Phase3ConfigTests {
    @Test func defaults() throws {
        let c = try JSONDecoder().decode(PetConfig.self, from: Data("{}".utf8))
        #expect(c.pomodoro == PomodoroConfig(work: 25, rest: 5))
        #expect(c.calendar == CalendarConfig(enabled: true, reminderMinutes: [15, 5]))
        #expect(c.idle.minutes == 10)
    }

    @Test func valuesAndClamps() throws {
        let json = #"{"pomodoro":{"work":50,"break":0},"calendar":{"enabled":false,"reminderMinutes":[5,15,10]},"idle":{"minutes":0}}"#
        let c = try JSONDecoder().decode(PetConfig.self, from: Data(json.utf8))
        #expect(c.pomodoro.work == 50 && c.pomodoro.rest == 1)
        #expect(!c.calendar.enabled && c.calendar.reminderMinutes == [15, 10, 5])
        #expect(c.idle.minutes == 1)
        let back = try JSONSerialization.jsonObject(with: JSONEncoder().encode(c)) as! [String: Any]
        #expect((back["pomodoro"] as? [String: Any])?["break"] as? Int == 1)
    }
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func add(_ t: T) { lock.lock(); items.append(t); lock.unlock() }
    var all: [T] { lock.lock(); defer { lock.unlock() }; return items }
}

@Suite(.serialized) struct Phase3CallbackTests {
    @Test func pomodoroReportsStartPhaseChangeAndStop() async {
        let clock = Clock(P3.t0)
        let m = PomodoroMonitor(paths: P3.home(), clock: { clock.now })
        let seen = Box<PomodoroStatus>()
        await m.setOnChange { seen.add($0) }
        _ = await m.start(work: 1, rest: 1)
        clock.advance(61)
        await m.tick()
        await m.tick()  // no change: no callback
        _ = await m.stop()
        #expect(seen.all.map { $0.phase ?? "stopped" } == ["work", "break", "stopped"])
        #expect(seen.all[1].endsAt == P3.t0.addingTimeInterval(120))
    }

    @Test func nextEventPublishedOnlyWhenItChanges() async throws {
        let clock = Clock(P3.t0)
        let cal = FakeCalendar(events: [CalendarReminderTests.event(startIn: 60)])
        let m = NextEventMonitor(paths: P3.home(), source: cal, clock: { clock.now })
        let seen = Box<NextEventSummary?>()
        await m.setOnNext { seen.add($0) }
        await m.check()
        await m.check()
        #expect(seen.all.count == 1 && seen.all[0]?.title == "Standup")
        let obj = try JSONSerialization.jsonObject(with: PetJSON.encoder().encode(seen.all[0]!)) as! [String: Any]
        #expect(Set(obj.keys) == ["title", "startsAt", "endsAt"])
        clock.advance(61 * 60)  // started: nothing left
        await m.check()
        #expect(seen.all.count == 2 && seen.all[1] == nil)
    }
}

@Suite struct SpriteStatusTests {
    @Test func decodesBunnysShapeAndOldStatus() throws {
        let json = #"{"version":"0.1.0","pid":1,"uptimeSeconds":2,"lastRefresh":null,"accounts":5,"threshold":90,"sprites":{"skin":"builtin","state":"failed","name":null,"reason":"image not readable"}}"#
        let s = try PetJSON.decoder().decode(PetStatus.self, from: Data(json.utf8))
        #expect(s.sprites?.line == "sprites: built-in dragon (atlas failed: image not readable)")
        let old = try PetJSON.decoder().decode(PetStatus.self, from: Data(#"{"version":"0.1.0","pid":1,"uptimeSeconds":2,"accounts":5,"threshold":90}"#.utf8))
        #expect(old.sprites == nil)
        #expect(SpriteStatus(skin: .atlas, state: .loaded, name: "Ember").line == "sprites: atlas Ember")
        #expect(SpriteStatus(skin: .atlas, state: .timedOut).line == "sprites: built-in dragon (atlas timed out: over 3 s)")
    }
}
