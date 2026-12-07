import Foundation
import Testing
@testable import KairoCore

@Suite struct ReleaseCalendarReviewTests {
    @Test func reminderCrossesMonthBoundaryWithoutSelectingTheAllDayEvent() async throws {
        let workspace = try HardeningWorkspace()
        defer { workspace.remove() }
        let now = try date("2026-01-31T23:50:00-08:00")
        let allDayStart = try date("2026-02-01T00:00:00-08:00")
        let timedStart = try date("2026-02-01T00:02:00-08:00")
        let holiday = CalendarEvent(id: "day", title: "Holiday", start: allDayStart,
                                    end: try date("2026-02-02T00:00:00-08:00"), isAllDay: true)
        let timed = CalendarEvent(id: "timed", title: "Maintenance", start: timedStart,
                                  end: timedStart.addingTimeInterval(1_800))
        let monitor = NextEventMonitor(paths: PetPaths(root: workspace.url),
                                       source: FakeCalendar(events: [holiday, timed]), clock: { now })

        #expect(await monitor.check().map(\.title) == ["In 12 min: Maintenance"])
        #expect(await monitor.status().upcoming == [timed])
    }

    @Test func springForwardUsesElapsedTimeAndFormatsTheEventInLocalTime() throws {
        let now = try date("2026-03-08T01:55:00-08:00")
        let start = try date("2026-03-08T03:05:00-07:00")
        let event = CalendarEvent(id: "dst", title: "Changeover", start: start, end: start.addingTimeInterval(1_800))
        let reminders = CalendarReminders.due(events: [event], minutes: [15, 5], fired: [:], now: now)
        let due = try #require(reminders.due.first)
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let notification = CalendarReminders.event(due, now: now, timeZone: zone)

        #expect(reminders.due.count == 1)
        #expect(due.minutes == 15)
        #expect(notification.title == "In 10 min: Changeover")
        #expect(notification.body == "03:05 to 03:35")
    }

    @Test func repeatedFallBackHourKeepsBothOccurrencesEligible() async throws {
        let workspace = try HardeningWorkspace()
        defer { workspace.remove() }
        let paths = PetPaths(root: workspace.url)
        let first = try date("2026-11-01T01:30:00-07:00")
        let second = try date("2026-11-01T01:30:00-08:00")
        let occurrences = [first, second].map {
            CalendarEvent(id: "recurring", title: "Shift check", start: $0, end: $0.addingTimeInterval(1_200))
        }
        let source = FakeCalendar(events: occurrences)
        let initial = NextEventMonitor(paths: paths, source: source, clock: { first.addingTimeInterval(-900) })
        let firstReminders = await initial.check()
        let restarted = NextEventMonitor(paths: paths, source: source, clock: { second.addingTimeInterval(-900) })
        let secondReminders = await restarted.check()

        #expect(firstReminders.count == 1)
        #expect(secondReminders.count == 1)
        #expect(firstReminders.first?.dedupeKey != secondReminders.first?.dedupeKey)
        #expect(await restarted.check().isEmpty)
    }

    @Test func dueReminderDoesNotWaitForSlowPanelPublication() async throws {
        let workspace = try HardeningWorkspace()
        defer { workspace.remove() }
        let now = try date("2026-02-01T12:00:00Z")
        let event = CalendarEvent(id: "due", title: "Due", start: now.addingTimeInterval(300),
                                  end: now.addingTimeInterval(900))
        let monitor = NextEventMonitor(paths: PetPaths(root: workspace.url), source: FakeCalendar(events: [event]),
                                       clock: { now })
        let callbacks = CalendarCallbackOrder()
        await monitor.setOnNext { _ in
            try? await Task.sleep(for: .milliseconds(200))
            await callbacks.record("panel finished")
        }
        await monitor.setOnEvent { _ in await callbacks.record("reminder") }

        #expect(await monitor.check().count == 1)
        let recorded = await callbacks.values
        let reminder = try #require(recorded.firstIndex(of: "reminder"))
        if let panel = recorded.firstIndex(of: "panel finished") {
            #expect(reminder < panel, "The reminder cannot wait on the asynchronous panel callback.")
        }
    }

    private func date(_ value: String) throws -> Date {
        try #require(ISO8601.parse(value))
    }
}

private actor CalendarCallbackOrder {
    private(set) var values: [String] = []

    func record(_ value: String) { values.append(value) }
}
