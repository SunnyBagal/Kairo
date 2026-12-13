import Foundation
import Testing
@testable import KairoCore

/// v0.2.3: the local socket never returns calendar event titles or times. Any process running as the user
/// can talk to it, and Kairo holds the Calendar permission, so otherwise an app without Calendar access
/// could read the calendar through Kairo.
@Suite struct SocketCalendarRedactionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private var events: [CalendarEvent] {
        [CalendarEvent(id: "a", title: "Secret meeting", start: now.addingTimeInterval(3_600), end: now.addingTimeInterval(7_200)),
         CalendarEvent(id: "b", title: "Doctor", start: now.addingTimeInterval(90_000), end: now.addingTimeInterval(93_600)),
         CalendarEvent(id: "c", title: "Holiday", start: now, end: now.addingTimeInterval(86_400), isAllDay: true)]
    }

    @Test func calendarStatusKeepsTheStateAndACountButNoEvents() throws {
        let status = CalendarStatus(enabled: true, authorization: .fullAccess, reminderMinutes: [10, 1],
                                    upcoming: Array(events.prefix(2)), lastCheck: now)
        let safe = status.redactedForSocket()
        #expect(safe.upcoming.isEmpty)
        #expect(safe.upcomingCount == 2)
        #expect(safe.enabled && safe.authorization == .fullAccess && safe.reminderMinutes == [10, 1])
        let json = String(decoding: try JSONEncoder().encode(safe), as: UTF8.self)
        #expect(!json.contains("Secret meeting") && !json.contains("Doctor"))
    }

    @Test func calendarTabLosesEveryEventButKeepsTheMonth() throws {
        let tab = CalendarTabBuilder.build(state: .ok, events: events, now: now,
                                           cal: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US"))
        // The fixture really has events in every place the redaction must clear.
        #expect(!tab.today.isEmpty || !tab.nextDays.isEmpty)
        #expect(tab.month?.weeks.flatMap { $0 }.contains { !($0?.items.isEmpty ?? true) } == true)

        let safe = tab.redactedForSocket()
        #expect(safe.today.isEmpty && safe.nextDays.isEmpty)
        #expect(safe.month?.weeks.flatMap { $0 }.allSatisfy { $0?.items.isEmpty ?? true } == true)
        #expect(safe.month?.title == tab.month?.title)
        #expect(safe.month?.weeks.map { $0.map { $0?.date } } == tab.month?.weeks.map { $0.map { $0?.date } })
        #expect(safe.state == tab.state && safe.eventsRedacted == true)

        let json = String(decoding: try JSONEncoder().encode(safe), as: UTF8.self)
        for title in ["Secret meeting", "Doctor", "Holiday"] { #expect(!json.contains(title)) }
    }

    @Test func aTabWithoutPermissionStaysAsItWas() {
        let tab = CalendarTabBuilder.build(state: .noPermission, events: [], now: now)
        let safe = tab.redactedForSocket()
        #expect(safe.state == .noPermission && safe.help == tab.help && safe.month == nil)
    }
}
