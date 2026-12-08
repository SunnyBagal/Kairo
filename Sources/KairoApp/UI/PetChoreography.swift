// Owner: Grok (t2y). Drag flight and the click orb. The resting pet stays out of full-screen Spaces;
// a full-screen cover still hides it (Bunny). This file does not put .fullScreenAuxiliary back.
import AppKit
import CoreGraphics

enum TravelDirection: String, Equatable, Sendable {
    case left, right, none

    static func between(from: CGPoint, to: CGPoint) -> TravelDirection {
        let dx = to.x - from.x
        if abs(dx) < 1 { return .none }
        return dx < 0 ? .left : .right
    }
}

struct TravelPlan: Equatable, Sendable {
    var from: CGPoint
    var to: CGPoint
    var direction: TravelDirection
    var reducedMotion: Bool
    /// 0 jumps to `to` (reduced motion, or no real distance). Otherwise 0.6...1.4 s, longer for longer trips.
    var duration: TimeInterval
    /// Height of the arc above the straight line, at its middle (Bunny: the flight climbs, then dives in).
    var lift: CGFloat = 0
    /// Sideways weave across the A-to-B line (Sunny: fly like a snake), in points at its widest.
    var weave: CGFloat = 0

    /// Full side-to-side waves over the trip.
    static let weaveCount: CGFloat = 1.5
    static let maxWeave: CGFloat = 16

    static let minDuration: TimeInterval = 0.6
    static let maxDuration: TimeInterval = 1.4
    static let maxLift: CGFloat = 180

    static func make(from: CGPoint, to: CGPoint, reducedMotion: Bool) -> TravelPlan {
        let distance = hypot(to.x - from.x, to.y - from.y)
        let direction = TravelDirection.between(from: from, to: to)
        if reducedMotion || distance < 0.5 {
            return TravelPlan(from: from, to: to, direction: direction, reducedMotion: true, duration: 0)
        }
        let duration = min(maxDuration, max(minDuration, 0.45 + Double(distance) / 1100))
        let lift = distance < 60 ? 0 : min(maxLift, 40 + distance * 0.3)
        let weave = distance < 60 ? 0 : min(maxWeave, 6 + distance * 0.012)
        return TravelPlan(from: from, to: to, direction: direction, reducedMotion: false, duration: duration,
                          lift: lift, weave: weave)
    }

    /// Eased share of the trip done at `t` (smootherstep: a slow lift-off, a fast middle, a soft landing).
    func progress(at t: TimeInterval) -> CGFloat {
        if duration <= 0 { return 1 }
        let u = CGFloat(min(max(t / duration, 0), 1))
        return u * u * u * (u * (u * 6 - 15) + 10)
    }

    func position(at t: TimeInterval) -> CGPoint {
        if duration <= 0 || t >= duration { return to }
        let e = progress(at: t)
        var p = CGPoint(x: from.x + (to.x - from.x) * e, y: from.y + (to.y - from.y) * e + lift * sin(.pi * e))
        let w = weaveOffset(at: e)
        if w != 0 {
            // Across the straight line from A to B (its left normal), so the body snakes either side of it.
            let dx = to.x - from.x, dy = to.y - from.y, len = max(hypot(dx, dy), 0.0001)
            p.x += -dy / len * w
            p.y += dx / len * w
        }
        return p
    }

    /// The weave at eased progress `e`: `weaveCount` waves, faded in and out so A and B stay exact.
    func weaveOffset(at e: CGFloat) -> CGFloat {
        guard weave > 0 else { return 0 }
        return weave * sin(2 * .pi * Self.weaveCount * e) * sin(.pi * e)
    }
}

struct ScreenSpace: Equatable, Sendable {
    var frame: CGRect
    var visibleFrame: CGRect
}

enum ScreenClamp {
    /// Same rule as PetWindow.clampToScreens: keep the point when 40 pt already sits on a visible frame.
    static func origin(_ proposed: CGPoint, size: CGSize, screens: [ScreenSpace], margin: CGFloat = 40) -> CGPoint {
        let rect = CGRect(origin: proposed, size: size)
        if screens.contains(where: { overlaps($0.visibleFrame, rect, margin: margin) }) { return proposed }
        let host = screens.first { $0.frame.intersects(rect) } ?? screens.first
        guard let host else { return proposed }
        let vf = host.visibleFrame
        return CGPoint(x: min(max(proposed.x, vf.minX), vf.maxX - size.width),
                       y: min(max(proposed.y, vf.minY), vf.maxY - size.height))
    }

    static func liveScreens() -> [ScreenSpace] {
        NSScreen.screens.map { ScreenSpace(frame: $0.frame, visibleFrame: $0.visibleFrame) }
    }

    private static func overlaps(_ visible: CGRect, _ rect: CGRect, margin: CGFloat) -> Bool {
        let hit = visible.intersection(rect)
        return !hit.isNull && hit.width >= margin && hit.height >= margin
    }
}

enum OrbBeat: Equatable, Sendable {
    case charge, reveal, dissolve
}

struct OrbScript: Equatable, Sendable {
    var beats: [OrbBeat]
    var revealAt: TimeInterval
    var dissolveAt: TimeInterval
    var duration: TimeInterval

    static let none = OrbScript(beats: [], revealAt: 0, dissolveAt: 0, duration: 0)

    var roars: Bool { !beats.isEmpty }

    /// Opening the panel roars once. Closing it does not. Reduced motion opens at once.
    static func click(panelOpen: Bool, reducedMotion: Bool) -> OrbScript {
        if panelOpen { return .none }
        if reducedMotion { return OrbScript(beats: [.reveal], revealAt: 0, dissolveAt: 0, duration: 0) }
        return OrbScript(beats: [.charge, .reveal, .dissolve], revealAt: 0.22, dissolveAt: 0.40, duration: 0.60)
    }
}

/// One click claims the roar. A second claim while it is running is empty, so one mouseUp cannot roar twice.
struct ClickRoarGuard: Equatable, Sendable {
    private(set) var running = false

    mutating func claim(panelOpen: Bool, reducedMotion: Bool) -> OrbScript {
        let script = OrbScript.click(panelOpen: panelOpen, reducedMotion: reducedMotion)
        guard script.roars, !running else { return .none }
        running = true
        return script
    }

    mutating func finish() { running = false }
}

/// Moves the pet from the drag's start to the drop. The timer exists only while a flight is in progress.
@MainActor
final class PetFlightClock {
    private(set) var plan: TravelPlan?
    private var elapsed: TimeInterval = 0
    private var timer: Timer?
    /// Tests step with `advance(by:)` and leave this false.
    var drivesTimer = true
    var onSample: ((CGPoint, Bool) -> Void)?

    var isFlying: Bool { plan != nil }
    var current: CGPoint? { plan?.position(at: elapsed) }
    /// The posed body at the current time (PetStage draws it).
    var currentPose: FlightPose? { plan?.pose(at: elapsed) }

    func start(_ plan: TravelPlan) {
        cancel()
        if plan.duration <= 0 {
            onSample?(plan.to, true)
            return
        }
        self.plan = plan
        elapsed = 0
        onSample?(plan.from, false)
        guard drivesTimer else { return }
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance(by: 1.0 / 60.0) }
        }
        t.tolerance = 0.004
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        plan = nil
        elapsed = 0
    }

    func advance(by dt: TimeInterval) {
        guard let plan else { return }
        elapsed += dt
        let done = elapsed >= plan.duration - 0.000_001
        let point = done ? plan.to : plan.position(at: elapsed)
        if done {
            self.plan = nil
            timer?.invalidate()
            timer = nil
            elapsed = 0
        }
        onSample?(point, done)
    }
}

/// Charge, then flare as the panel opens, then dissolve. The timer exists only during the effect.
@MainActor
final class OrbPlayback {
    private var script = OrbScript.none
    private var elapsed: TimeInterval = 0
    private var revealed = false
    private var dissolved = false
    private var timer: Timer?
    var drivesTimer = true
    var onBeat: ((OrbBeat) -> Void)?
    var onReveal: (() -> Void)?
    var onFinish: (() -> Void)?

    var isRunning: Bool { script.roars }

    func start(_ script: OrbScript) {
        cancel()
        guard script.roars else { onFinish?(); return }
        if script.duration <= 0 {
            onBeat?(.reveal)
            onReveal?()
            onFinish?()
            return
        }
        self.script = script
        onBeat?(.charge)
        guard drivesTimer else { return }
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance(by: 1.0 / 30.0) }
        }
        t.tolerance = 0.01
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        script = .none
        elapsed = 0
        revealed = false
        dissolved = false
    }

    func advance(by dt: TimeInterval) {
        guard script.roars else { return }
        elapsed += dt
        if !revealed && elapsed >= script.revealAt {
            revealed = true
            onBeat?(.reveal)
            onReveal?()
        }
        if !dissolved && elapsed >= script.dissolveAt {
            dissolved = true
            onBeat?(.dissolve)
        }
        if elapsed >= script.duration - 0.000_001 {
            cancel()
            onFinish?()
        }
    }
}
