import Foundation
import Testing
@testable import KairoCore

@Suite struct ReleasePanelReviewTests {
    @Test func overviewUsesDurationsAndKeepsEveryProviderWindow() throws {
        let now = try date("2026-03-09T00:15:00-07:00")
        let kinds = ["weekly", "5h-gemini", "5h", "24h"]
        let readings = zip(kinds, [18.0, 64.0, 41.0, 92.0]).map { kind, used in
            UsageReading(provider: "codex", accountId: "personal@example.com", label: "Codex", windowKind: kind,
                         usedPercent: used, resetsAt: now.addingTimeInterval(3600), fetchedAt: now, freshness: .fresh)
        }
        let panel = PanelBuilder.build(readings: readings, history: [], enabled: ["codex"], calendar: nil, now: now)
        let row = try #require(panel.overview.first)
        let readingsOnPage = try #require(panel.providers.first?.accounts.first?.windows)

        #expect(row.fiveHourPercent == 64)
        #expect(row.weeklyPercent == 18)
        #expect(Set(readingsOnPage.map(\.kind)) == Set(kinds))
    }

    @Test func recentWindowsUseNonoverlappingLocalWeeksAndPreservePartialPricing() throws {
        let now = try date("2026-03-09T00:15:00-07:00")
        let history = try sharedHistory([
            day("2026-03-10", 110, 110), day("2026-03-09", 39, 8), day("2026-03-03", 33, nil, .unpriced),
            day("2026-03-02", 32, 6, .partial), day("2026-02-24", 24, 5),
            day("2026-02-23", 23, 4), day("2026-02-17", 17, 3),
            day("2026-02-16", 16, 2), day("2026-02-12", 12, 1),
        ], now: now)

        #expect(history.recentWindows.map(\.label) == ["This week", "Last week", "2 weeks ago", "3 weeks ago"])
        #expect(history.recentWindows.map(\.startDate) == ["2026-03-03", "2026-02-24", "2026-02-17", "2026-02-10"])
        #expect(history.recentWindows.map(\.endDate) == ["2026-03-09", "2026-03-02", "2026-02-23", "2026-02-16"])
        #expect(history.recentWindows.map(\.tokens) == [72, 56, 40, 28])
        #expect(history.recentWindows.map(\.costUSD) == [8, 11, 7, 3])
        #expect(history.recentWindows.map(\.partial) == [true, true, false, true])
    }

    @Test func unpricedActivityDoesNotBecomeZeroCostWhenGroupedWithUnusedDays() throws {
        let now = try date("2026-03-09T00:15:00-07:00")
        let history = try sharedHistory([
            day("2026-03-03", 33, nil, .unpriced), day("2026-03-09", 0, 0),
        ], now: now)
        let week = try #require(history.recentWindows.first)

        #expect(week.tokens == 33)
        #expect(week.partial)
        #expect(week.costUSD == nil, "Zero-use days must not invent a price for the usage.")
    }

    @Test func topModelUsesTheSameThirtyLocalDaysAsTheRestOfTheHistory() throws {
        let now = try date("2026-03-09T00:15:00-07:00")
        var current = day("2026-03-09", 39, 8)
        current.models = [.init(name: "Today model", totalTokens: 39, costUSD: 8)]
        var next = day("2026-03-10", 110, 110)
        next.models = [.init(name: "Future model", totalTokens: 110, costUSD: 110)]
        let history = try sharedHistory([current, next], now: now)

        #expect(history.stats.tokens30d == 39)
        #expect(history.topModel?.name == "Today model")
        #expect(history.topModel?.share == 1)
    }

    @Test func calendarGridAndUpcomingDaysRespectMonthEndAndAllDayExclusiveEnd() throws {
        let cal = try calendar()
        let now = try date("2026-01-31T23:50:00-08:00")
        let allDay = CalendarEvent(id: "trip", title: "Trip", start: try date("2026-01-31T00:00:00-08:00"),
                                   end: try date("2026-02-02T00:00:00-08:00"), isAllDay: true)
        let timed = CalendarEvent(id: "appointment", title: "Appointment",
                                  start: try date("2026-02-02T09:30:00-08:00"),
                                  end: try date("2026-02-02T10:00:00-08:00"))
        let tab = CalendarTabBuilder.build(state: .ok, events: [timed, allDay], now: now, cal: cal,
                                           locale: Locale(identifier: "en_GB"))
        let month = try #require(tab.month)
        let days = month.weeks.flatMap { $0 }.compactMap { $0 }
        let range = CalendarTabBuilder.range(now: now, cal: cal)

        #expect(days.count == 31)
        #expect(days.filter(\.isToday).map(\.date) == ["2026-01-31"])
        #expect(tab.today.map(\.timeText) == ["All day"])
        #expect(tab.nextDays.map(\.date) == ["2026-02-01", "2026-02-02"])
        #expect(tab.nextDays.map { $0.items.map(\.timeText) } == [["All day"], ["09:30"]])
        #expect(range.from == (try date("2026-01-01T00:00:00-08:00")))
        #expect(range.to == (try date("2026-02-08T00:00:00-08:00")))
    }

    @Test func springForwardGroupsTimedEventsUnderTheirLocalDayAndTime() throws {
        let cal = try calendar()
        let now = try date("2026-03-07T23:45:00-08:00")
        let event = CalendarEvent(id: "late", title: "After the clock change",
                                  start: try date("2026-03-08T23:45:00-07:00"),
                                  end: try date("2026-03-09T00:00:00-07:00"))
        let tab = CalendarTabBuilder.build(state: .ok, events: [event], now: now, cal: cal,
                                           locale: Locale(identifier: "en_GB"))

        #expect(tab.today.isEmpty)
        #expect(tab.nextDays.map(\.date) == ["2026-03-08"])
        #expect(tab.nextDays.first?.items.map(\.timeText) == ["23:45"])
    }

    private func date(_ value: String) throws -> Date { try #require(ISO8601.parse(value)) }

    private func calendar() throws -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        return cal
    }

    private func day(_ key: String, _ tokens: Int, _ cost: Double?, _ pricing: DailyUsage.Pricing = .priced) -> DailyUsage {
        var row = DailyUsage(provider: "claude", accountId: nil, date: key, totalTokens: tokens, costUSD: cost)
        row.pricing = pricing
        return row
    }

    private func sharedHistory(_ days: [DailyUsage], now: Date) throws -> HistoryBlock {
        let series = CostSeries(provider: "claude", accountId: nil, label: "Claude", state: .ok,
                                attribution: .combined, days: days, fetchedAt: now)
        let model = PanelBuilder.build(readings: [], history: [series], enabled: ["claude"], calendar: nil,
                                       now: now, cal: try calendar())
        let claude = try #require(model.providers.first)
        #expect(claude.sharedHistory.count == 1)
        #expect(claude.accounts.allSatisfy { $0.history == nil })
        return try #require(claude.sharedHistory.first)
    }
}
