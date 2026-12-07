import Foundation
import Testing
@testable import KairoCore

/// The same occurrence is already covered by `NextEventMonitorTests.remindersFireOnceAcrossRestart`.
/// This locks the other half: a new start time is a new occurrence and reminds again.
@Suite struct CalendarRescheduleTests {
    @Test func sameEventNeverRemindsTwiceAndARescheduleDoes() async throws {
        let paths = P3.home()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let clock = Clock(P3.t0)
        let start = P3.t0.addingTimeInterval(10 * 60)
        let cal = FakeCalendar(events: [
            CalendarEvent(id: "E1", title: "Standup", start: start, end: start.addingTimeInterval(1800)),
        ])
        let monitor = NextEventMonitor(paths: paths, source: cal, clock: { clock.now })

        let first = await monitor.check()
        #expect(first.count == 1)
        let key = try #require(first.first?.dedupeKey)
        #expect(key == "calendar:E1:\(Int64(start.timeIntervalSince1970)):15")
        #expect(await monitor.check().isEmpty)

        let restarted = NextEventMonitor(paths: paths, source: cal, clock: { clock.now })
        #expect(await restarted.check().isEmpty)

        let moved = P3.t0.addingTimeInterval(12 * 60)
        cal.list = [CalendarEvent(id: "E1", title: "Standup", start: moved, end: moved.addingTimeInterval(1800))]
        let again = await restarted.check()
        #expect(again.count == 1)
        #expect(again.first?.dedupeKey == "calendar:E1:\(Int64(moved.timeIntervalSince1970)):15")
        #expect(again.first?.dedupeKey != key)
        #expect(await restarted.check().isEmpty)
    }
}
