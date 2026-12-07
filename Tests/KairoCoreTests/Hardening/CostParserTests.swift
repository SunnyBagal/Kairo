import Foundation
import Testing
@testable import KairoCore

@Suite struct Phase25CostParserTests {
    @Test func missingDailyListIsAnErrorRatherThanZeroUsage() throws {
        let data = try fixture("live-cost-codex.json")
        let entries = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        var entry = try #require(entries.first)
        #expect(entry.removeValue(forKey: "daily") != nil)
        let output = CostParser.parse(try JSONSerialization.data(withJSONObject: [entry]),
                                      provider: "codex", accountId: nil)
        #expect(output.days.isEmpty)
        #expect(output.error?.contains("daily") == true)
    }

    @Test func structuredCLIErrorDoesNotBecomeAValidSeries() throws {
        let grok = CostParser.parse(try fixture("live-cost-grok.json"), provider: "grok", accountId: nil)
        #expect(grok.days.isEmpty)
        #expect(grok.error?.contains("cost is only supported") == true)

        let output = parse(#"""
        [{"provider":"cli","error":{"kind":"provider","code":1,"message":"Cost history unavailable for work@example.com"},
          "daily":[{"date":"2026-12-07","totalTokens":10,"totalCost":0.1}]}]
        """#)
        #expect(output.days.isEmpty)
        #expect(output.error == "Cost history unavailable for <redacted>")
    }

    @Test func successfulEmptyHistoryCanBeZeroFilled() throws {
        let output = CostParser.parse(try fixture("live-cost-claude-.claude-pro-2.json"),
                                      provider: "claude", accountId: "work@example.com")
        #expect(output.days.isEmpty)
        #expect(output.error == nil)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let today = try #require(ISO8601.parse("2026-12-07T12:00:00Z"))
        let filled = CostParser.fill(output.days, provider: "claude", accountId: "work@example.com", count: 3,
                                     today: today, calendar: calendar)
        #expect(filled.map(\.date) == ["2026-12-05", "2026-12-06", "2026-12-07"])
        #expect(filled.map(\.totalTokens) == [0, 0, 0])
        #expect(filled.map(\.costUSD) == [0, 0, 0])
    }

    @Test func cursorMeteredTotalDoesNotReplaceOrDoubleCountDailyEstimates() throws {
        // The captured Cursor fixture is unauthenticated. Build a successful payload with the
        // documented period-wide metered field and a deliberately different daily API-rate estimate.
        let unavailable = CostParser.parse(try fixture("live-cost-cursor.json"), provider: "cursor", accountId: nil)
        #expect(unavailable.days.isEmpty)
        #expect(unavailable.error?.isEmpty == false)

        let output = parse(#"""
        [{"provider":"cursor","source":"web","meteredCostUSD":3.50,"totals":{"totalCost":9.25},"daily":[
          {"date":"2026-12-07","totalTokens":215,"totalCost":9.25}
        ]}]
        """#, provider: "cursor")
        #expect(output.error == nil)
        #expect(output.days.count == 1)
        let day = try #require(output.days.first)
        #expect(day.provider == "cursor")
        #expect(day.totalTokens == 215)
        #expect(day.costUSD == 9.25)
    }

    @Test func unknownFieldsCannotChangeKnownFieldsOrTurnUnpricedIntoZero() throws {
        let standard = parse(#"""
        [{"provider":"codex","daily":[
          {"date":"2026-12-07","totalTokens":45,"costUSD":0},
          {"date":"2026-12-06","inputTokens":12,"outputTokens":3,"cacheReadTokens":4,"cacheCreationTokens":1}
        ]}]
        """#)
        let extended = parse(#"""
        [{"provider":"codex","daily":[
          {"date":"2026-12-07","totalTokens":45,"costUSD":0,"extra":{"currency":"JPY"}},
          {"date":"2026-12-06","inputTokens":12,"outputTokens":3,"cacheReadTokens":4,"cacheCreationTokens":1,
           "modelsUsed":["synthetic"],"modelBreakdowns":[{"cost":5.25}],"futureCost":3}
        ],"projects":[{"daily":null}],"futureProviderOption":true}]
        """#)
        #expect(extended.error == nil)
        #expect(extended == standard)
        #expect(extended.days.map(\.date) == ["2026-12-06", "2026-12-07"])
        #expect(extended.days.map(\.totalTokens) == [20, 45])
        #expect(extended.days.map(\.costUSD) == [nil, 0])
    }

    private func parse(_ json: String, provider: String = "codex") -> CostParser.Parsed {
        CostParser.parse(Data(json.utf8), provider: provider, accountId: nil)
    }

    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/codexbar/\(name)", withExtension: nil))
        return try Data(contentsOf: url)
    }
}
