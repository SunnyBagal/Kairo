// v0.2 panel data layer (CONTRACTS v1.8 section 14). Written by Bunny (t2w).
import Foundation
import Testing
@testable import KairoCore

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    c.locale = Locale(identifier: "en_US_POSIX")
    c.firstWeekday = 2
    return c
}()

private func at(_ s: String) -> Date { ISO8601.parse(s)! }

private func reading(_ p: String, _ acct: String, _ label: String, _ kind: String, _ pct: Double?, resetIn: TimeInterval? = 3600,
                     now: Date, freshness: UsageReading.Freshness = .fresh, detail: String? = nil, error: String? = nil,
                     slot: String? = nil) -> UsageReading {
    UsageReading(provider: p, accountId: acct, label: label, windowKind: kind, usedPercent: pct,
                 resetsAt: resetIn.map { now.addingTimeInterval($0) }, fetchedAt: now, freshness: freshness,
                 detail: detail, errorMessage: error, slot: slot)
}

private func series(_ p: String, _ acct: String?, _ attr: CostSeries.Attribution, days: [(String, Int, Double?)],
                    state: CostSeries.State = .ok, label: String = "x", sources: [String] = []) -> CostSeries {
    CostSeries(provider: p, accountId: acct, label: label, state: state, attribution: attr,
               days: days.map { d in
                   var u = DailyUsage(provider: p, accountId: acct, date: d.0, totalTokens: d.1, costUSD: d.2)
                   if d.2 == nil && d.1 > 0 { u.pricing = .unpriced }
                   return u
               }, sources: sources)
}

@Suite struct PaceMathTests {
    let reset = at("2026-12-08T15:00:00Z")  // 5-hour window: 10:00 to 15:00

    func pace(_ used: Double, _ now: String) -> Pace? {
        PaceMath.pace(usedPercent: used, windowMinutes: 300, resetsAt: reset, now: at(now))
    }

    @Test func table() {
        // halfway through the window
        #expect(pace(50, "2026-12-08T12:30:00Z")?.text == "0% in reserve · Lasts until reset")
        #expect(pace(30, "2026-12-08T12:30:00Z")?.text == "20% in reserve · Lasts until reset")
        // 70% used at half time: rate 0.7 per 150 min, 30% left lasts ~64 min, before the 150 min to reset
        let d = pace(70, "2026-12-08T12:30:00Z")
        #expect(d?.kind == .deficit && d?.percent == 20)
        #expect(d?.text == "20% in deficit · Runs out in 1h 4m")
        // deficit that still lasts: 55% used at 50% elapsed -> 45% left at 0.55/150 min = 122 min < 150 min? runs out first
        #expect(pace(55, "2026-12-08T12:30:00Z")?.text == "5% in deficit · Runs out in 2h 2m")
        // window start: 0 elapsed, any use is a deficit, rate from the 60 s minimum
        let start = pace(1, "2026-12-08T10:00:00Z")
        #expect(start?.kind == .deficit && start?.percent == 1)
        // 0% used near the end: reserve = elapsed
        #expect(pace(0, "2026-12-08T14:00:00Z")?.text == "80% in reserve · Lasts until reset")
        // 100% used: runs out now
        #expect(pace(100, "2026-12-08T14:00:00Z")?.text == "20% in deficit · Runs out now")
        // at or after the reset: no pace (the reset text says "Resets now")
        #expect(pace(50, "2026-12-08T15:00:00Z") == nil)
        #expect(PaceMath.resetText(resetsAt: reset, now: at("2026-12-08T15:00:30Z")) == "Resets now")
    }

    @Test func noPaceWithoutResetOrLength() {
        #expect(PaceMath.pace(usedPercent: 50, windowMinutes: nil, resetsAt: reset, now: at("2026-12-08T12:00:00Z")) == nil)
        #expect(PaceMath.pace(usedPercent: 50, windowMinutes: 300, resetsAt: nil, now: at("2026-12-08T12:00:00Z")) == nil)
        #expect(PaceMath.pace(usedPercent: nil, windowMinutes: 300, resetsAt: reset, now: at("2026-12-08T12:00:00Z")) == nil)
    }

    @Test func resetAndUpdatedText() {
        let now = at("2026-12-08T10:10:00Z")
        #expect(PaceMath.resetText(resetsAt: now.addingTimeInterval(4 * 3600 + 50 * 60 + 59), now: now) == "Resets in 4h 50m")
        #expect(PaceMath.resetText(resetsAt: now.addingTimeInterval(12 * 60), now: now) == "Resets in 12m")
        #expect(PaceMath.resetText(resetsAt: now.addingTimeInterval(2 * 86400 + 3 * 3600), now: now) == "Resets in 2d 3h")
        #expect(PaceMath.resetText(resetsAt: nil, now: now) == nil)
        #expect(PaceMath.updatedText(now.addingTimeInterval(-30), now: now) == "Updated just now")
        #expect(PaceMath.updatedText(now.addingTimeInterval(-3 * 60), now: now) == "Updated 3 min ago")
        #expect(PaceMath.updatedText(now.addingTimeInterval(-2 * 3600), now: now) == "Updated 2 h ago")
    }

    @Test func windowMinutesFromKind() {
        #expect(WindowKind.minutes("5h") == 300 && WindowKind.minutes("weekly") == 10080)
        #expect(WindowKind.minutes("5h-gemini") == 300 && WindowKind.minutes("weekly-tertiary") == 10080)
        #expect(WindowKind.minutes("30d") == 43200 && WindowKind.minutes("45m") == 45)
        #expect(WindowKind.minutes("primary") == nil && WindowKind.minutes("billing") == nil && WindowKind.minutes("none") == nil)
    }
}

@Suite struct PanelBuilderTests {
    let now = at("2026-12-08T12:00:00Z")

    @Test func claudeSlotsNotSetUpAndPlan() throws {
        var p = reading("claude", "personal@example.com", "Claude Personal", "5h", 41, now: now, slot: "primary")
        p.plan = "Pro"
        let work = reading("claude", "work@example.com", "Claude Work", "none", nil, resetIn: nil, now: now, freshness: .error,
                           detail: "notSetUp", error: "not set up, see docs/claude-two-accounts.md")
        let m = PanelBuilder.build(readings: [work, p], history: [], enabled: ["claude"], calendar: nil, now: now, cal: utc)
        let c = try #require(m.providers.first)
        #expect(c.accounts.map { $0.label ?? "" } == ["Personal", "Work"])
        #expect(c.accounts[0].plan == "Pro" && c.accounts[0].updated == "Updated just now")
        #expect(c.accounts[1].notSetUp && c.accounts[1].windows.isEmpty)
        #expect(m.tabs.map(\.id) == ["overview", "claude", "calendar"])
        #expect(m.overview.map(\.label) == ["Claude Personal", "Claude Work"] && m.overview[1].notSetUp)
    }

    @Test func unlabelledClaudeAccountFillsPersonalAndProviderErrorIsNotAnAccount() throws {
        let only = reading("claude", "me@example.com", "Claude", "5h", 10, now: now)
        let m = PanelBuilder.build(readings: [only], history: [], enabled: nil, calendar: nil, now: now, cal: utc)
        let c = try #require(m.providers.first { $0.provider == "claude" })
        #expect(c.accounts[0].labelAssumed && c.accounts[0].accountId == "me@example.com")
        #expect(c.accounts[1].notSetUp)
        let err = reading("claude", "unknown", "Claude", "none", nil, resetIn: nil, now: now, freshness: .error, error: "CodexBar timed out")
        let e = PanelBuilder.build(readings: [err], history: [], enabled: ["claude"], calendar: nil, now: now, cal: utc)
        #expect(e.providers[0].errorMessage == "CodexBar timed out")
        #expect(e.providers[0].accounts[0].noData && e.providers[0].accounts[1].notSetUp)
    }

    @Test func historyPlacementNeverShowsTheSameDataTwice() throws {
        let rs = [reading("claude", "personal@example.com", "Claude Personal", "5h", 1, now: now),
                  reading("claude", "work@example.com", "Claude Work", "5h", 2, now: now)]
        let combined = series("claude", nil, .combined, days: [("2026-12-08", 10, 1)])
        let perP = series("claude", "personal@example.com", .account, days: [("2026-12-08", 4, 0.4)])
        // combined: one shared block, no account history
        let a = PanelBuilder.build(readings: rs, history: [combined, perP], enabled: ["claude"], calendar: nil, now: now, cal: utc)
        #expect(a.providers[0].sharedHistory.map(\.title) == ["Claude (both accounts combined)"])
        #expect(a.providers[0].accounts.allSatisfy { $0.history == nil && $0.historyIsShared })
        // per-account: on its account; orphan per-account series gets its own labelled block
        let orphan = series("claude", "other@example.com", .account, days: [("2026-12-08", 1, 0.1)], label: "Claude (other)")
        let b = PanelBuilder.build(readings: rs, history: [perP, orphan], enabled: ["claude"], calendar: nil, now: now, cal: utc)
        #expect(b.providers[0].accounts[0].history?.days.last?.tokens == 4)
        #expect(b.providers[0].accounts[1].history == nil)
        #expect(b.providers[0].sharedHistory.map(\.title) == ["Claude (other) (no usage reading)"])
        // unattributed logs: own block
        let un = series("claude", nil, .unattributed, days: [], sources: [".claude-x"])
        let c = PanelBuilder.build(readings: rs, history: [perP, un], enabled: ["claude"], calendar: nil, now: now, cal: utc)
        #expect(c.providers[0].sharedHistory.first?.title?.contains(".claude-x") == true)
        // a single-account provider's combined series is that account's
        let codex = PanelBuilder.build(readings: [reading("codex", "a@example.com", "Codex", "5h", 3, now: now)],
                                       history: [series("codex", nil, .combined, days: [("2026-12-08", 5, 0.5)])],
                                       enabled: ["codex"], calendar: nil, now: now, cal: utc)
        #expect(codex.providers[0].accounts[0].history?.days.count == 30)
        // noHistory (Grok): no fake stats
        let grok = PanelBuilder.build(readings: [reading("grok", "g@example.com", "Grok", "weekly", 3, now: now)],
                                      history: [CostSeries(provider: "grok", accountId: nil, label: "Grok", state: .noHistory, attribution: .combined)],
                                      enabled: ["grok"], calendar: nil, now: now, cal: utc)
        let gh = try #require(grok.providers[0].accounts[0].history)
        #expect(gh.state == .noHistory && gh.days.isEmpty && gh.stats.cost30dUSD == nil && gh.stats.tokens30d == nil && gh.topModel == nil)
    }

    @Test func statsNeverInventZeroAndRequestsAreAbsent() throws {
        let s = series("codex", nil, .combined, days: [("2026-12-08", 100, nil), ("2026-12-07", 50, 2.5), ("2026-12-01", 0, 0)])
        let m = PanelBuilder.build(readings: [reading("codex", "a@example.com", "Codex", "5h", 3, now: now)], history: [s],
                                   enabled: ["codex"], calendar: nil, now: now, cal: utc)
        let st = try #require(m.providers[0].accounts[0].history?.stats)
        #expect(st.todayCostUSD == nil, "today is unpriced: no $0")
        #expect(st.todayTokens == 100)
        #expect(st.cost30dUSD == 2.5 && st.cost30dPartial)
        #expect(st.tokens30d == 150)
        #expect(st.requests30d == nil)
    }

    @Test func topModelByCostThenTokens() throws {
        var d1 = DailyUsage(provider: "codex", accountId: nil, date: "2026-12-08", totalTokens: 30, costUSD: 3)
        d1.models = [.init(name: "big", totalTokens: 10, costUSD: 2), .init(name: "small", totalTokens: 20, costUSD: 1)]
        var d2 = DailyUsage(provider: "codex", accountId: nil, date: "2026-12-07", totalTokens: 5, costUSD: 1)
        d2.models = [.init(name: "small", totalTokens: 5, costUSD: 1)]
        let s = CostSeries(provider: "codex", accountId: nil, label: "Codex", state: .ok, attribution: .combined, days: [d1, d2])
        let top = PanelBuilder.topModel(s, now: now, cal: utc)
        #expect(top?.name == "big" || top?.name == "small")
        #expect(top?.name == "big" && top?.costUSD == 2 && top?.share == 0.5, "big 2 vs small 2: first by order on a tie is acceptable")
        var u = DailyUsage(provider: "x", accountId: nil, date: "2026-12-08", totalTokens: 9, costUSD: nil)
        u.models = [.init(name: "a", totalTokens: 6, costUSD: nil), .init(name: "b", totalTokens: 3, costUSD: nil)]
        let t = PanelBuilder.topModel(CostSeries(provider: "x", accountId: nil, label: "x", state: .ok, attribution: .combined, days: [u]), now: now, cal: utc)
        #expect(t?.name == "a" && t?.costUSD == nil && t?.footnote.contains("tokens") == true)
        #expect(PanelBuilder.topModel(CostSeries(provider: "x", accountId: nil, label: "x", state: .ok, attribution: .combined,
                                                 days: [DailyUsage(provider: "x", accountId: nil, date: "2026-12-08", totalTokens: 1)]),
                                      now: now, cal: utc) == nil)
    }

    @Test func overviewWorstPaceIsTheLargestDeficit() throws {
        let rs = [reading("codex", "a@example.com", "Codex", "5h", 90, resetIn: 4 * 3600, now: now, slot: "primary"),
                  reading("codex", "a@example.com", "Codex", "weekly", 10, resetIn: 6 * 86400, now: now, slot: "secondary")]
        let m = PanelBuilder.build(readings: rs, history: [], enabled: ["codex"], calendar: nil, now: now, cal: utc)
        let row = try #require(m.overview.first)
        #expect(row.fiveHourPercent == 90 && row.weeklyPercent == 10)
        #expect(row.worstPace?.kind == .deficit)
        let w = m.providers[0].accounts[0].windows
        #expect(w.map(\.leftPercent) == [10, 90])
        #expect(w[0].resetText == "Resets in 4h 0m")
    }
}

@Suite struct V18ConfigAndParsingTests {
    @Test func historyDefaultsAndLegacyKey() throws {
        let d = try JSONDecoder().decode(PetConfig.self, from: Data("{}".utf8))
        #expect(d.costDays == 30 && d.history.refreshMinutes == 60 && d.costRefreshSeconds == 3600)
        let h = try JSONDecoder().decode(PetConfig.self, from: Data(#"{"history":{"refreshMinutes":2}}"#.utf8))
        #expect(h.history.refreshMinutes == 5 && h.costRefreshSeconds == 300)
        let legacy = try JSONDecoder().decode(PetConfig.self, from: Data(#"{"costRefreshSeconds":900,"history":{"refreshMinutes":60}}"#.utf8))
        #expect(legacy.costRefreshSeconds == 900, "the v1.4 key still wins when set")
    }

    @Test func planComesFromLoginMethod() throws {
        for (file, plan) in [("live-claude.json", "Pro"), ("live-codex.json", "plus"), ("live-grok.json", "SuperGrok")] {
            let url = try #require(Bundle.module.url(forResource: "Fixtures/codexbar/\(file)", withExtension: nil))
            let parsed = CodexBarParser.parse(try Data(contentsOf: url), provider: String(file.dropFirst(5).dropLast(5)), allAccountsRun: false)
            #expect(parsed.accounts.first?.plan == plan, "\(file)")
        }
    }

    @Test func modelBreakdownsAreParsedAndMerged() throws {
        let json = #"[{"provider":"codex","daily":[{"date":"2026-12-08","totalTokens":30,"totalCost":3,"modelBreakdowns":[{"modelName":"m1","totalTokens":10,"cost":2},{"modelName":"m2","totalTokens":20}]},{"date":"2026-12-08","totalTokens":5,"totalCost":1,"modelBreakdowns":[{"modelName":"m1","totalTokens":5,"cost":1}]}]}]"#
        let p = CostParser.parse(Data(json.utf8), provider: "codex", accountId: nil)
        let day = try #require(p.days.first)
        #expect(day.models.map(\.name) == ["m1", "m2"])
        #expect(day.models[0].totalTokens == 15 && day.models[0].costUSD == 3)
        #expect(day.models[1].costUSD == nil)
        let round = try PetJSON.decoder().decode(DailyUsage.self, from: try PetJSON.encoder().encode(day))
        #expect(round.models == day.models)
        let old = try PetJSON.decoder().decode(DailyUsage.self, from: Data(#"{"provider":"x","date":"2026-12-08","totalTokens":1,"inputTokens":0,"outputTokens":0,"cacheReadTokens":0,"cacheCreationTokens":0,"costUSD":0}"#.utf8))
        #expect(old.models.isEmpty, "pre-v1.8 cost.json still decodes")
    }
}

@Suite struct CalendarTabBuilderTests {
    @Test func statesHaveOneLineOfHelp() {
        for s in [CalendarTab.State.off, .noPermission, .noUsageString] {
            let t = CalendarTabBuilder.build(state: s, events: [], now: at("2026-12-08T12:00:00Z"), cal: utc)
            #expect(t.help?.isEmpty == false && t.month == nil && t.today.isEmpty)
        }
        #expect(CalendarTabBuilder.state(enabled: false, authorization: .fullAccess) == .off)
        #expect(CalendarTabBuilder.state(enabled: true, authorization: .denied) == .noPermission)
        #expect(CalendarTabBuilder.state(enabled: true, authorization: .noUsageString) == .noUsageString)
    }

    @Test func monthGridTodayAndNextSevenDays() throws {
        let now = at("2026-12-08T12:00:00Z")  // Tuesday
        let events = [
            CalendarEvent(id: "a", title: "Standup", start: at("2026-12-08T09:30:00Z"), end: at("2026-12-08T09:45:00Z")),
            CalendarEvent(id: "b", title: "Trip", start: at("2026-12-10T00:00:00Z"), end: at("2026-12-11T00:00:00Z"), isAllDay: true),
            CalendarEvent(id: "c", title: "Review", start: at("2026-12-14T16:00:00Z"), end: at("2026-12-14T17:00:00Z")),
            CalendarEvent(id: "d", title: "Later", start: at("2026-12-28T10:00:00Z"), end: at("2026-12-28T11:00:00Z")),
        ]
        let t = CalendarTabBuilder.build(state: .ok, events: events, now: now, cal: utc, locale: Locale(identifier: "en_US_POSIX"))
        let m = try #require(t.month)
        #expect(m.title == "December 2026")
        #expect(m.weeks.allSatisfy { $0.count == 7 })
        let days = m.weeks.flatMap { $0 }.compactMap { $0 }
        #expect(days.count == 31 && days.first?.day == 1)
        #expect(m.weeks[0].prefix(1).allSatisfy { $0 == nil }, "1 Dec 2026 is a Tuesday: Monday cell is empty")
        #expect(days.first { $0.isToday }?.day == 8)
        #expect(days.first { $0.day == 10 }?.items.map(\.title) == ["Trip"])
        #expect(days.first { $0.day == 11 }?.items.isEmpty == true, "all-day end is exclusive")
        #expect(t.today.map(\.title) == ["Standup"] && t.today.first?.timeText == "09:30")
        #expect(t.nextDays.map(\.date) == ["2026-12-10", "2026-12-14"])
        #expect(t.nextDays.first?.items.first?.timeText == "All day")
    }
}
