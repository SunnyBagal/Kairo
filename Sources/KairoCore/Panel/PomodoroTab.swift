import Foundation

// v0.2.3: the panel's Pomodoro tab. Pure: built from the timer status and the session log at `now`.

public struct PomodoroTab: Codable, Sendable, Equatable {
    /// The timer, or nil when it is stopped.
    public var running: PomodoroStatus?
    /// Completed focus blocks today.
    public var todayCount: Int
    /// Focused minutes today, including stopped blocks and the work phase running now.
    public var todayFocusedMinutes: Int
    /// 24 points, midnight to midnight local time: focused minutes in each hour of today.
    public var hourly: [PomodoroHour]
    /// The hour `now` falls in (the chart's "now" tick).
    public var currentHour: Int
    /// Today's log, newest first.
    public var today: [PomodoroLogRow]
    /// The 6 days before today that had any focus, newest first.
    public var earlier: [PomodoroDay]

    /// Tomato. Checked against the light and dark panel surfaces (WCAG >= 3:1 for the chart bars).
    public static let accent = "#D9534F"
}

public struct PomodoroHour: Codable, Sendable, Equatable, Identifiable {
    public var id: Int { hour }
    public var hour: Int
    public var minutes: Double
    /// "09:00–10:00".
    public var label: String
}

public struct PomodoroLogRow: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    /// "09:30–09:55".
    public var timeText: String
    public var minutes: Int
    public var plannedMinutes: Int
    public var completed: Bool
}

public struct PomodoroDay: Codable, Sendable, Equatable, Identifiable {
    public var id: String { date }
    public var date: String
    /// "Mon 8 Dec".
    public var label: String
    public var count: Int
    public var minutes: Int
}

public enum PomodoroTabBuilder {
    public static func build(status: PomodoroStatus?, sessions: [PomodoroSession], now: Date,
                             cal: Calendar = .current, locale: Locale = .current) -> PomodoroTab {
        let running = (status?.running == true) ? status : nil
        let dayStart = cal.startOfDay(for: now)
        let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)

        // The work phase running now counts toward today's chart and total (not the log: it is not finished).
        var blocks = sessions.map { DateInterval(start: $0.start, end: max($0.start, $0.end)) }
        if let r = running, r.phase == PomodoroState.Phase.work.rawValue, let ends = r.endsAt, let work = r.workMinutes {
            let start = ends.addingTimeInterval(-TimeInterval(work * 60))
            if now > start { blocks.append(DateInterval(start: start, end: min(now, ends))) }
        }

        var hourly: [PomodoroHour] = []
        for h in 0..<24 {
            let hs = cal.date(byAdding: .hour, value: h, to: dayStart) ?? dayStart
            let he = cal.date(byAdding: .hour, value: h + 1, to: dayStart) ?? hs.addingTimeInterval(3_600)
            let seconds = blocks.reduce(0.0) { $0 + overlap($1, hs, he) }
            hourly.append(PomodoroHour(hour: h, minutes: seconds / 60,
                                       label: String(format: "%02d:00–%02d:00", h, (h + 1) % 24)))
        }
        let todaySeconds = blocks.reduce(0.0) { $0 + overlap($1, dayStart, dayEnd) }

        let time = DateFormatter()
        time.calendar = cal
        time.locale = locale
        time.timeZone = cal.timeZone
        time.dateFormat = "HH:mm"
        let todaySessions = sessions.filter { $0.end > dayStart && $0.start < dayEnd }
        let rows = todaySessions.sorted { $0.start > $1.start }.map { s in
            PomodoroLogRow(id: s.id, timeText: "\(time.string(from: s.start))–\(time.string(from: s.end))",
                           minutes: Int((s.focusedSeconds / 60).rounded()), plannedMinutes: s.plannedMinutes,
                           completed: s.completed)
        }

        let dayLabel = DateFormatter()
        dayLabel.calendar = cal
        dayLabel.locale = locale
        dayLabel.timeZone = cal.timeZone
        dayLabel.setLocalizedDateFormatFromTemplate("EEE d MMM")
        var earlier: [PomodoroDay] = []
        for back in 1...6 {
            guard let ds = cal.date(byAdding: .day, value: -back, to: dayStart),
                  let de = cal.date(byAdding: .day, value: 1, to: ds) else { continue }
            let these = sessions.filter { $0.end > ds && $0.start < de }
            guard !these.isEmpty else { continue }
            let seconds = these.reduce(0.0) { $0 + overlap(DateInterval(start: $1.start, end: max($1.start, $1.end)), ds, de) }
            earlier.append(PomodoroDay(date: PanelBuilder.dayKey(ds, cal: cal), label: dayLabel.string(from: ds),
                                       count: these.filter(\.completed).count, minutes: Int((seconds / 60).rounded())))
        }

        return PomodoroTab(running: running, todayCount: todaySessions.filter(\.completed).count,
                           todayFocusedMinutes: Int((todaySeconds / 60).rounded()), hourly: hourly,
                           currentHour: cal.component(.hour, from: now), today: rows, earlier: earlier)
    }

    static func overlap(_ i: DateInterval, _ a: Date, _ b: Date) -> TimeInterval {
        max(0, min(i.end, b).timeIntervalSince(max(i.start, a)))
    }
}
