// Owner: Bunny / UI lane (t2w). Phase 3: the pet sleeps after `idle.minutes` without keyboard or mouse
// input and wakes on input. Polls the system idle time every 15 s (no per-frame timer). While asleep,
// a mouse monitor wakes it at once; keyboard input is seen at the next poll (a global key monitor would
// need Accessibility permission, which the app does not ask for).
import AppKit
import CoreGraphics

@MainActor
final class IdleWatcher {
    static let pollInterval: TimeInterval = 15
    /// After an alert or agent event wakes the pet, it stays awake at least this long even if the user
    /// is still away, so the event is not slept through.
    static let eventGrace: TimeInterval = 120

    /// config.json `idle.minutes` (default 10). 0 or less disables sleeping.
    var idleMinutes: Double = 10
    /// Seconds since the last keyboard or mouse event in this login session.
    var secondsSinceInput: () -> TimeInterval = IdleWatcher.systemIdleSeconds
    var now: () -> Date = Date.init
    var onSleep: (() -> Void)?
    var onWake: (() -> Void)?

    private(set) var isAsleep = false
    private var graceUntil: Date = .distantPast
    private var timer: Timer?
    private var mouseMonitors: [Any] = []

    nonisolated static func systemIdleSeconds() -> TimeInterval {
        // kCGAnyInputEventType (~0): any keyboard or mouse event.
        let any = CGEventType(rawValue: ~0) ?? .mouseMoved
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        removeMouseMonitors()
    }

    /// One poll. Public for tests.
    func check() {
        let idle = secondsSinceInput()
        if isAsleep {
            // Input since the last poll: the idle time restarted below the poll interval.
            if idle < Self.pollInterval { wake(byEvent: false) }
        } else if idleMinutes > 0, idle >= idleMinutes * 60, now() >= graceUntil {
            isAsleep = true
            installMouseMonitors()
            onSleep?()
        }
    }

    /// An alert or agent event arrived: wake without the wake animation (the caller plays the event's
    /// anim) and stay awake for `eventGrace`. Returns true if the pet was asleep.
    @discardableResult
    func wakeForEvent() -> Bool {
        graceUntil = now().addingTimeInterval(Self.eventGrace)
        guard isAsleep else { return false }
        isAsleep = false
        removeMouseMonitors()
        return true
    }

    /// User input woke the pet (mouse monitor, a poll, or a click on the pet).
    func wake(byEvent: Bool) {
        guard isAsleep else { return }
        isAsleep = false
        removeMouseMonitors()
        onWake?()
    }

    private func installMouseMonitors() {
        guard mouseMonitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel, .leftMouseDragged]
        // Global: events going to other apps (no Accessibility permission needed for mouse events).
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.wake(byEvent: false) }
        }) { mouseMonitors.append(g) }
        // Local: events going to our own windows (a click on the sleeping pet).
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.wake(byEvent: false) }
            return e
        }) { mouseMonitors.append(l) }
    }

    private func removeMouseMonitors() {
        for m in mouseMonitors { NSEvent.removeMonitor(m) }
        mouseMonitors.removeAll()
    }
}
