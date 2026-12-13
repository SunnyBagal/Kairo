import Foundation

// CONTRACTS v1.8 section 14: the tabbed panel's data. Pure values built by `PanelBuilder` from readings, cost
// history, calendar events and the clock. The UI only renders this; `kairo panel --json` prints the same model.

public struct PanelModel: Codable, Sendable, Equatable {
    public var generatedAt: Date
    /// Overview, then one tab per enabled provider (config order), then Calendar.
    public var tabs: [PanelTab]
    public var overview: [OverviewRow]
    public var providers: [ProviderPage]
    public var calendar: CalendarTab?
    /// v0.2.3.
    public var pomodoro: PomodoroTab? = nil
}

public struct PanelTab: Codable, Sendable, Equatable, Identifiable {
    /// "overview", a provider id, or "calendar".
    public var id: String
    public var title: String
    /// One or two letters for a letter badge (never a company logo).
    public var badge: String
    /// SF Symbol for the tab. Providers: an original symbol (ProviderStyle.symbol), never a company logo; nil = letter badge.
    public var symbol: String?
    /// Accent colour, "#RRGGBB". Our own palette.
    public var accent: String

    public init(id: String, title: String, badge: String, symbol: String?, accent: String) {
        self.id = id
        self.title = title
        self.badge = badge
        self.symbol = symbol
        self.accent = accent
    }
}

public struct ProviderPage: Codable, Sendable, Equatable, Identifiable {
    public var id: String { provider }
    public var provider: String
    public var name: String
    public var accent: String
    /// Claude: Personal then Work (switch under the header), then any other account. Others: usually one.
    public var accounts: [AccountPage]
    /// History that belongs to no single account: a combined Claude series ("Claude (both accounts combined)"),
    /// unattributed logs, or a per-account series without a usage card. Never shown as if split.
    public var sharedHistory: [HistoryBlock]
    /// Provider-level failure with no account attached (e.g. the whole Claude fetch failed).
    public var errorMessage: String?
}

public struct AccountPage: Codable, Sendable, Equatable, Identifiable {
    /// "provider|accountId" (or "provider|slot:work" for an empty slot).
    public var id: String
    public var provider: String
    /// Short label for the switch and header: "Personal", "Work", or nil.
    public var label: String?
    /// "Claude Personal", "Codex".
    public var displayName: String
    public var accountId: String?
    public var plan: String?
    /// "Updated 3 min ago" from the oldest fetchedAt of the account's windows.
    public var updated: String?
    public var fetchedAt: Date?
    public var freshness: UsageReading.Freshness?
    /// The red stale/error line, if any.
    public var problem: String?
    /// Expected account CodexBar does not report yet (Claude Work before its token account).
    public var notSetUp: Bool
    /// Slot exists but nothing was read yet.
    public var noData: Bool
    /// The Personal slot was filled by an account without a config label.
    public var labelAssumed: Bool
    public var windows: [WindowLine]
    /// This account's own history; nil when none, or when it lives in `sharedHistory`.
    public var history: HistoryBlock?
    /// true when the provider's history is a shared (combined) block instead.
    public var historyIsShared: Bool
}

public struct WindowLine: Codable, Sendable, Equatable, Identifiable {
    public var id: String { kind }
    public var kind: String
    /// "5-hour", "Weekly", "Gemini 5-hour".
    public var title: String
    public var windowMinutes: Int?
    public var usedPercent: Double?
    /// 100 - used, floored at 0. nil without a value.
    public var leftPercent: Double?
    public var resetsAt: Date?
    /// "Resets in 4h 50m" / "Resets now".
    public var resetText: String?
    public var pace: Pace?
    public var freshness: UsageReading.Freshness
    public var errorMessage: String?
    /// Billing rows: "USD 42.50 of 50.00 used".
    public var detail: String?
    public var isBilling: Bool
}

public struct DayPoint: Codable, Sendable, Equatable, Identifiable {
    public var id: String { date }
    /// YYYY-MM-DD, local day.
    public var date: String
    public var tokens: Int
    /// nil when unpriced (show "tokens only", never $0).
    public var costUSD: Double?
    public var pricing: DailyUsage.Pricing
    /// Day before the history CodexBar returned (not zero usage, just unknown).
    public var missing: Bool
}

public struct StatsGrid: Codable, Sendable, Equatable {
    /// Each field is nil when the data does not have it. Never a fake 0.
    public var todayCostUSD: Double?
    public var todayTokens: Int?
    public var cost30dUSD: Double?
    /// The 30-day cost is a lower bound (some days or models unpriced or missing).
    public var cost30dPartial: Bool
    public var tokens30d: Int?
    /// CodexBar's cost JSON has no request count today, so this is always nil (the UI hides it).
    public var requests30d: Int?
}

public struct RecentWindow: Codable, Sendable, Equatable, Identifiable {
    public var id: String { label }
    /// "This week", "Last week", "2 weeks ago", "3 weeks ago" (7-day windows ending today).
    public var label: String
    public var startDate: String
    public var endDate: String
    public var costUSD: Double?
    public var tokens: Int
    /// "partial estimate": a day missing, unpriced or partly priced in this window.
    public var partial: Bool
}

public struct TopModel: Codable, Sendable, Equatable {
    public var name: String
    public var costUSD: Double?
    public var tokens: Int
    /// Share of the period's priced cost (by cost) or tokens (when no model is priced). 0...1.
    public var share: Double?
    /// One footnote line for the page, e.g. "Top model by cost over 30 days".
    public var footnote: String
}

public struct HistoryBlock: Codable, Sendable, Equatable {
    /// Shown for shared blocks: "Claude (both accounts combined)".
    public var title: String?
    public var state: CostSeries.State
    public var attribution: CostSeries.Attribution
    public var errorMessage: String?
    public var fetchedAt: Date?
    /// 30 local days ending today, oldest first.
    public var days: [DayPoint]
    public var stats: StatsGrid
    public var recentWindows: [RecentWindow]
    public var topModel: TopModel?
}

public struct OverviewRow: Codable, Sendable, Equatable, Identifiable {
    public var id: String { accountKey }
    /// Tab to jump to (provider id).
    public var tab: String
    public var accountKey: String
    /// "Claude Personal".
    public var label: String
    /// Highest used % among 300-minute windows, and among 10080-minute windows (by length, not by name).
    public var fiveHourPercent: Double?
    public var weeklyPercent: Double?
    /// The window furthest behind (largest deficit; else smallest reserve).
    public var worstPace: Pace?
    public var freshness: UsageReading.Freshness?
    public var notSetUp: Bool
}

// MARK: Calendar tab

public struct CalendarTab: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case ok, off, noPermission, noUsageString }
    public var state: State
    /// One line of help for off / noPermission / noUsageString; nil when ok.
    public var help: String?
    public var month: MonthGrid?
    public var today: [CalendarItem]
    /// Next 7 days after today, grouped by day (days without events are left out).
    public var nextDays: [CalendarDay]
    /// true on socket replies, where the events were removed (see `redactedForSocket`).
    public var eventsRedacted: Bool? = nil

    /// v0.2.3: the tab without any event (no titles, times or per-day items), for the local socket. The month
    /// grid keeps its dates. Same reason as `CalendarStatus.redactedForSocket`.
    public func redactedForSocket() -> CalendarTab {
        var t = self
        t.today = []
        t.nextDays = []
        if var grid = t.month {
            grid.weeks = grid.weeks.map { week in
                week.map { day in
                    guard var d = day else { return nil }
                    d.items = []
                    return d
                }
            }
            t.month = grid
        }
        t.eventsRedacted = true
        return t
    }
}

public struct MonthGrid: Codable, Sendable, Equatable {
    /// "December 2026".
    public var title: String
    /// Weekday initials in display order ("M", "T", ...), starting at the locale's first weekday.
    public var weekdaySymbols: [String]
    /// Rows of 7; nil cells pad the first and last week.
    public var weeks: [[MonthDay?]]
}

public struct MonthDay: Codable, Sendable, Equatable, Identifiable {
    public var id: String { date }
    public var date: String
    public var day: Int
    public var isToday: Bool
    /// That day's events (timed and all-day), for "click a day to list its events".
    public var items: [CalendarItem]
}

public struct CalendarItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    /// "09:30" or "All day".
    public var timeText: String
}

public struct CalendarDay: Codable, Sendable, Equatable, Identifiable {
    public var id: String { date }
    public var date: String
    /// "Tue 9 Dec".
    public var label: String
    public var items: [CalendarItem]
}
