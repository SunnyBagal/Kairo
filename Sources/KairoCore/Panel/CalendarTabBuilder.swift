import Foundation

/// CONTRACTS v1.8 section 14.5: the Calendar tab. Pure; the events come from `NextEventMonitor` (EventKit, read-only).
public enum CalendarTabBuilder {
    public static func state(enabled: Bool, authorization: CalendarAuthorization) -> CalendarTab.State {
        guard enabled else { return .off }
        switch authorization {
        case .fullAccess: return .ok
        case .noUsageString: return .noUsageString
        default: return .noPermission
        }
    }

    public static func help(_ state: CalendarTab.State) -> String? {
        switch state {
        case .ok: nil
        case .off: "Calendar is off. Set \"calendar\": {\"enabled\": true} in config.json."
        case .noPermission: "No calendar access. Allow Kairo in System Settings > Privacy & Security > Calendars."
        case .noUsageString: "Run the installed Kairo.app (scripts/install-app) to use the calendar."
        }
    }

    /// The range the monitor reads: the whole current month and the next 7 days.
    public static func range(now: Date, cal: Calendar) -> (from: Date, to: Date) {
        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: now)) ?? cal.startOfDay(for: now)
        let monthEnd = cal.date(byAdding: .month, value: 1, to: monthStart) ?? now
        let weekEnd = cal.date(byAdding: .day, value: 8, to: cal.startOfDay(for: now)) ?? now
        return (monthStart, max(monthEnd, weekEnd))
    }

    public static func build(state: CalendarTab.State, events: [CalendarEvent], now: Date, cal: Calendar = .current,
                             locale: Locale = .current) -> CalendarTab {
        guard state == .ok else { return CalendarTab(state: state, help: help(state), month: nil, today: [], nextDays: []) }
        var c = cal
        c.locale = locale
        let timeFmt = DateFormatter(); timeFmt.calendar = c; timeFmt.locale = locale; timeFmt.timeZone = c.timeZone
        timeFmt.dateFormat = "HH:mm"
        func item(_ e: CalendarEvent) -> CalendarItem {
            CalendarItem(id: e.occurrenceKey, title: e.title, start: e.start, end: e.end, isAllDay: e.isAllDay,
                         timeText: e.isAllDay ? "All day" : timeFmt.string(from: e.start))
        }
        let sorted = events.sorted { ($0.isAllDay ? 0 : 1, $0.start, $0.id) < ($1.isAllDay ? 0 : 1, $1.start, $1.id) }
        /// Events touching the local day starting at `day`.
        func on(_ day: Date) -> [CalendarItem] {
            guard let next = c.date(byAdding: .day, value: 1, to: day) else { return [] }
            return sorted.filter { $0.start < next && $0.end > day || ($0.start >= day && $0.start < next) }.map(item)
        }
        let today = c.startOfDay(for: now)

        // Month grid, starting at the locale's first weekday.
        let monthStart = c.date(from: c.dateComponents([.year, .month], from: now)) ?? today
        let dayCount = c.range(of: .day, in: .month, for: monthStart)?.count ?? 30
        let lead = (c.component(.weekday, from: monthStart) - c.firstWeekday + 7) % 7
        var cells: [MonthDay?] = Array(repeating: nil, count: lead)
        for d in 0..<dayCount {
            guard let date = c.date(byAdding: .day, value: d, to: monthStart) else { continue }
            cells.append(MonthDay(date: PanelBuilder.dayKey(date, cal: c), day: d + 1,
                                  isToday: c.isDate(date, inSameDayAs: today), items: on(date)))
        }
        while cells.count % 7 != 0 { cells.append(nil) }
        let weeks = stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<$0 + 7]) }
        let symbols = c.veryShortStandaloneWeekdaySymbols
        let ordered = (0..<7).map { symbols[(c.firstWeekday - 1 + $0) % 7] }
        let titleFmt = DateFormatter(); titleFmt.calendar = c; titleFmt.locale = locale; titleFmt.timeZone = c.timeZone
        titleFmt.setLocalizedDateFormatFromTemplate("MMMM yyyy")
        let grid = MonthGrid(title: titleFmt.string(from: monthStart), weekdaySymbols: ordered, weeks: weeks)

        let dayFmt = DateFormatter(); dayFmt.calendar = c; dayFmt.locale = locale; dayFmt.timeZone = c.timeZone
        dayFmt.setLocalizedDateFormatFromTemplate("EEE d MMM")
        let nextDays: [CalendarDay] = (1...7).compactMap { i in
            guard let d = c.date(byAdding: .day, value: i, to: today) else { return nil }
            let items = on(d)
            return items.isEmpty ? nil : CalendarDay(date: PanelBuilder.dayKey(d, cal: c), label: dayFmt.string(from: d), items: items)
        }
        return CalendarTab(state: .ok, help: nil, month: grid, today: on(today), nextDays: nextDays)
    }
}
