import Foundation
import KairoCore
import Testing
@testable import KairoApp

@Suite @MainActor struct Phase25UsagePanelWindowTests {
    @Test func allQuotaWindowsReachTheCardsThePanelRenders() throws {
        let now = try #require(ISO8601.parse("2026-12-07T12:00:00Z"))
        let readings = [
            reading("weekly", slot: "secondary", title: "Weekly", percent: 96, resetsIn: 37_000, now: now),
            reading("5h", slot: "primary", title: "Session", percent: 17, resetsIn: 1_800, now: now),
            reading("weekly-tertiary", slot: "tertiary", title: "Opus weekly", percent: 54, resetsIn: 48_000, now: now),
            reading("5h", slot: "primary", title: "Session", percent: 31, resetsIn: 3_600, now: now,
                    account: "personal@example.com", label: "Claude Personal"),
        ]
        // v0.2: the panel renders KairoCore's PanelModel (account.windows).
        let model = PanelBuilder.build(readings: readings, history: [], enabled: nil, calendar: nil, now: now)

        let claude = try #require(model.providers.first { $0.provider == "claude" })
        let work = try #require(claude.accounts.first { $0.label == "Work" })
        let personal = try #require(claude.accounts.first { $0.label == "Personal" })
        #expect(!work.notSetUp && !work.noData && !personal.notSetUp && !personal.noData)
        // The view renders account.windows. The weekly reading is deliberately highest so
        // a presenter that only forwards the former "primary" row cannot satisfy this regression.
        #expect(work.windows.map(\.id) == ["5h", "weekly", "weekly-tertiary"])
        #expect(work.windows.map(\.usedPercent) == [17, 96, 54])
        #expect(work.windows.map(\.resetsAt) == [readings[1].resetsAt, readings[0].resetsAt, readings[2].resetsAt])
        #expect(personal.windows.map(\.id) == ["5h"])
        #expect(personal.windows.first?.usedPercent == 31)
        #expect(personal.accountId == "personal@example.com")

        let history = CostSeries(provider: "claude", accountId: "work@example.com", label: "Claude Work",
                                 state: .ok, attribution: .account, fetchedAt: now)
        let withHistory = PanelBuilder.build(readings: readings, history: [history], enabled: nil, calendar: nil, now: now)
        let rebuilt = try #require(withHistory.providers.first { $0.provider == "claude" }?.accounts.first { $0.label == "Work" })
        #expect(rebuilt.windows == work.windows)
    }

    @Test func codexBarWindowLabelsReachTheLabelsOnTheCard() throws {
        let now = try #require(ISO8601.parse("2026-12-07T12:00:00Z"))
        let readings = [
            reading("5h", slot: "primary", title: "Session", percent: 17, resetsIn: 1_800, now: now),
            reading("weekly", slot: "secondary", title: "Weekly", percent: 96, resetsIn: 37_000, now: now),
            reading("weekly-tertiary", slot: "tertiary", title: "Opus weekly", percent: 54, resetsIn: 48_000, now: now),
        ]
        let model = PanelBuilder.build(readings: readings, history: [], enabled: nil, calendar: nil, now: now)

        let claude = try #require(model.providers.first { $0.provider == "claude" })
        let work = try #require(claude.accounts.first { $0.label == "Work" })
        #expect(work.windows.map(\.title) == readings.map(\.windowLabel))
    }

    private func reading(_ kind: String, slot: String, title: String, percent: Double,
                         resetsIn: TimeInterval, now: Date, account: String = "work@example.com",
                         label: String = "Claude Work") -> UsageReading {
        UsageReading(provider: "claude", accountId: account, label: label, windowKind: kind,
                     usedPercent: percent, resetsAt: now.addingTimeInterval(resetsIn), fetchedAt: now,
                     freshness: .fresh, slot: slot, slotLabel: title)
    }
}
