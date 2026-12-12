import Foundation
@preconcurrency import EventKit

/// CONTRACTS v1.6 section 11. One occurrence of a calendar event (a recurring event has one per start time).
public struct CalendarEvent: Codable, Sendable, Hashable {
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool

    public init(id: String, title: String, start: Date, end: Date, isAllDay: Bool = false) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
    }

    /// Occurrence key: event id + start time (epoch seconds).
    public var occurrenceKey: String { "\(id)|\(Int64(start.timeIntervalSince1970))" }
}

public enum CalendarAuthorization: String, Codable, Sendable {
    case notDetermined, denied, restricted, writeOnly, fullAccess
    /// The running binary has no NSCalendarsFullAccessUsageDescription (not launched as Kairo.app): never asked.
    case noUsageString
}

public struct CalendarStatus: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var authorization: CalendarAuthorization
    public var reminderMinutes: [Int]
    /// Next non-all-day events in the window, soonest first (at most 5). Titles stay on this Mac (socket only).
    public var upcoming: [CalendarEvent]
    public var lastCheck: Date?
    /// Set only on socket replies: how many events `upcoming` held before they were removed.
    public var upcomingCount: Int? = nil

    /// v0.2.3: what the local socket may return. Any process running as the user can talk to the socket, and
    /// Kairo holds the Calendar permission, so event titles and times never leave the app this way. Otherwise
    /// an app the user never granted Calendar access could read the calendar through Kairo.
    public func redactedForSocket() -> CalendarStatus {
        var c = self
        c.upcomingCount = upcoming.count
        c.upcoming = []
        return c
    }
}

/// What the pet shows as "next event" (v1.6): the soonest upcoming non-all-day event.
public struct NextEventSummary: Codable, Sendable, Equatable {
    public var title: String
    public var startsAt: Date
    public var endsAt: Date?
    public init(title: String, startsAt: Date, endsAt: Date?) { self.title = title; self.startsAt = startsAt; self.endsAt = endsAt }
}

/// Read-only calendar access, injectable for tests.
public protocol CalendarSource: Sendable {
    func authorization() -> CalendarAuthorization
    func requestAccess() async -> CalendarAuthorization
    func events(from: Date, to: Date) -> [CalendarEvent]
}

/// Which reminders are due. Pure.
public enum CalendarReminders {
    public struct Due: Sendable, Equatable {
        public var event: CalendarEvent
        public var minutes: Int
    }

    /// For each future, non-all-day event: the reminders whose time has come (`now >= start - m`). Only the closest one
    /// (smallest m) fires; the others are marked fired too, so a late start never sends "15 min" and "5 min" together
    /// and a passed reminder is never sent late. Keys: `<occurrenceKey>|<m>`.
    public static func due(events: [CalendarEvent], minutes: [Int], fired: [String: Date], now: Date)
        -> (due: [Due], fired: [String: Date]) {
        var fired = fired
        var out: [Due] = []
        let mins = Array(Set(minutes)).sorted()
        for e in events where !e.isAllDay && e.start > now {
            let applicable = mins.filter { now >= e.start.addingTimeInterval(-TimeInterval($0 * 60)) }
            guard let closest = applicable.first else { continue }
            let key = "\(e.occurrenceKey)|\(closest)"
            if fired[key] == nil { out.append(Due(event: e, minutes: closest)) }
            for m in applicable { fired["\(e.occurrenceKey)|\(m)"] = fired["\(e.occurrenceKey)|\(m)"] ?? now }
        }
        // Forget occurrences that started more than 2 days ago.
        fired = fired.filter { key, _ in
            let parts = key.split(separator: "|")
            guard parts.count >= 3, let start = Double(parts[parts.count - 2]) else { return true }
            return now.timeIntervalSince1970 - start < 2 * 86400
        }
        return (out, fired)
    }

    public static func event(_ d: Due, now: Date, timeZone: TimeZone = .current) -> PetEvent {
        let f = DateFormatter()
        f.timeZone = timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        let name = d.event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let left = max(1, Int((d.event.start.timeIntervalSince(now) / 60).rounded()))
        return PetEvent(type: "calendar.next", source: "calendar",
                        title: "In \(left) min: \(name.isEmpty ? "(no title)" : name)",
                        body: "\(f.string(from: d.event.start)) to \(f.string(from: d.event.end))",
                        anim: .alert, priority: d.minutes <= 5 ? .high : .normal,
                        dedupeKey: "calendar:\(d.event.id):\(Int64(d.event.start.timeIntervalSince1970)):\(d.minutes)",
                        ttlSeconds: 3600)
    }
}

/// EventKit, read-only: only authorization, `predicateForEvents` and `events(matching:)`. Never saves or removes.
public final class EventKitSource: CalendarSource, @unchecked Sendable {
    private let store = EKEventStore()
    private let lock = NSLock()

    public init() {}

    public static var hasUsageString: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSCalendarsFullAccessUsageDescription") != nil
    }

    public func authorization() -> CalendarAuthorization {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .fullAccess
        case .writeOnly: return .writeOnly
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return Self.hasUsageString ? .notDetermined : .noUsageString
        @unknown default: return .denied
        }
    }

    /// Asks once (macOS shows the prompt). Without the usage string asking would crash the app, so it never asks.
    public func requestAccess() async -> CalendarAuthorization {
        guard Self.hasUsageString else { return .noUsageString }
        guard authorization() == .notDetermined else { return authorization() }
        _ = try? await store.requestFullAccessToEvents()
        return authorization()
    }

    public func events(from: Date, to: Date) -> [CalendarEvent] {
        guard authorization() == .fullAccess else { return [] }
        lock.lock(); defer { lock.unlock() }
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        return store.events(matching: predicate).compactMap { e in
            guard !e.isAllDay, let start = e.startDate, let end = e.endDate else { return nil }
            let id = e.eventIdentifier ?? e.calendarItemIdentifier
            return CalendarEvent(id: id, title: e.title ?? "", start: start, end: end, isAllDay: false)
        }
    }
}

/// Persisted reminder ledger (calendar.json, 0600): which occurrence x minutes already fired. Holds ids and times, no titles.
public struct CalendarState: Codable, Sendable, Equatable {
    public var version = 1
    public var fired: [String: Date] = [:]
    public init(fired: [String: Date] = [:]) { self.fired = fired }
}

/// Checks the next 12 h every 30 s and posts reminders at `calendar.reminderMinutes` (default 15 and 5) before start.
public actor NextEventMonitor {
    public static let lookahead: TimeInterval = 12 * 3600
    private let source: CalendarSource
    private let paths: PetPaths
    private let clock: @Sendable () -> Date
    private var ledger: CalendarState
    private var upcoming: [CalendarEvent] = []
    private var lastCheck: Date?
    private var asked = false
    private var loop: Task<Void, Never>?
    private var onEvent: (@Sendable (PetEvent) async -> Void)?
    private var onNext: (@Sendable (NextEventSummary?) async -> Void)?
    private var lastNext: NextEventSummary??
    /// v1.8: the Calendar tab (month grid, today, next 7 days). Titles stay in memory and on the local socket.
    private var tab: CalendarTab?
    private var onTab: (@Sendable (CalendarTab) async -> Void)?

    public init(paths: PetPaths, source: CalendarSource = EventKitSource(), clock: @escaping @Sendable () -> Date = Date.init) {
        self.paths = paths
        self.source = source
        self.clock = clock
        ledger = (try? Data(contentsOf: paths.calendarURL)).flatMap { try? PetJSON.decoder().decode(CalendarState.self, from: $0) }
            ?? CalendarState()
    }

    public func setOnEvent(_ f: @escaping @Sendable (PetEvent) async -> Void) { onEvent = f }
    /// Fires when the next event changes; nil when calendar is off, access is missing or nothing is in 12 h.
    public func setOnNext(_ f: @escaping @Sendable (NextEventSummary?) async -> Void) { onNext = f }
    /// v1.8: fires after each check with the Calendar tab model.
    public func setOnTab(_ f: @escaping @Sendable (CalendarTab) async -> Void) { onTab = f }
    public func calendarTab() -> CalendarTab? { tab }

    private func publishTab(_ t: CalendarTab) async {
        tab = t
        await onTab?(t)
    }

    private func publishNext() async {
        let next = upcoming.first.map { NextEventSummary(title: $0.title, startsAt: $0.start, endsAt: $0.end) }
        if let last = lastNext, last == next { return }
        lastNext = .some(next)
        await onNext?(next)
    }

    /// One check. Asks for access once if enabled and not determined. Returns the reminders sent (tests).
    @discardableResult
    public func check() async -> [PetEvent] {
        let cfg = PetConfig.load(paths: paths, createIfMissing: false).0.calendar
        guard cfg.enabled else {
            upcoming = []
            await publishNext()
            await publishTab(CalendarTabBuilder.build(state: .off, events: [], now: clock()))
            return []
        }
        if source.authorization() == .notDetermined, !asked {
            asked = true
            _ = await source.requestAccess()
        }
        guard source.authorization() == .fullAccess else {
            upcoming = []
            await publishNext()
            await publishTab(CalendarTabBuilder.build(state: CalendarTabBuilder.state(enabled: true, authorization: source.authorization()),
                                                      events: [], now: clock()))
            return []
        }
        let now = clock()
        let events = source.events(from: now, to: now.addingTimeInterval(Self.lookahead))
            .filter { !$0.isAllDay && $0.start > now }
            .sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        upcoming = Array(events.prefix(5))
        lastCheck = now
        let (due, fired) = CalendarReminders.due(events: events, minutes: cfg.reminderMinutes, fired: ledger.fired, now: now)
        if fired != ledger.fired {
            ledger.fired = fired
            if let data = try? PetJSON.encoder(pretty: true).encode(ledger) { try? AtomicFile.write(data, to: paths.calendarURL) }
        }
        let out = due.map { CalendarReminders.event($0, now: now) }
        // Reminders first: they must never wait on the (possibly slow) panel update.
        for e in out { await onEvent?(e) }
        await publishNext()
        let r = CalendarTabBuilder.range(now: now, cal: .current)
        await publishTab(CalendarTabBuilder.build(state: .ok, events: source.events(from: r.from, to: r.to), now: now))
        return out
    }

    public func status() -> CalendarStatus {
        let cfg = PetConfig.load(paths: paths, createIfMissing: false).0.calendar
        return CalendarStatus(enabled: cfg.enabled, authorization: source.authorization(), reminderMinutes: cfg.reminderMinutes,
                              upcoming: upcoming, lastCheck: lastCheck)
    }

    public func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.check()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }
}
