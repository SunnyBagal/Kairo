// Owner: Bunny / UI lane (t2w). Whole-body effects for the pet: the drag flight and the roar.
//
// The pet window is 128x128, so a sprite that swells, tilts or leaves a trail would be clipped there. While
// an effect runs, the real sprite is made transparent (its window, hit testing and bubbles stay as they are)
// and a click-through "stage" window around it draws the same frames with room to move:
//   flight: an arc (TravelPlan), banking with the climb, a swell mid-air, a glowing afterimage trail,
//           a burst at take-off and a squash + shockwave on landing.
//   roar:   crouch, rear up big and lean in, a body shake, and shockwave rings from the head.
// Cost: the stage exists only during an effect. Roar and landing are Core Animation (no app timer);
// flight samples come from PetFlightClock's timer, which already runs only while flying.
// Never shown while the pet is off screen (hidden or under a full-screen app); no .fullScreenAuxiliary.
import AppKit
import QuartzCore

/// One sample of the flying body: where it is and how it is posed.
struct FlightPose: Equatable, Sendable {
    var origin: CGPoint
    var rotation: CGFloat  // radians, counterclockwise
    var scaleX: CGFloat
    var scaleY: CGFloat
}

extension TravelPlan {
    /// Posed sample at `t`: nose follows the climb, a squash-and-stretch take-off, a swell mid-air.
    func pose(at t: TimeInterval) -> FlightPose {
        let origin = position(at: t)
        guard duration > 0 else { return FlightPose(origin: origin, rotation: 0, scaleX: 1, scaleY: 1) }
        let dt = duration / 240
        let a = position(at: max(t - dt, 0)), b = position(at: min(t + dt, duration))
        let vx = b.x - a.x, vy = b.y - a.y
        var rotation: CGFloat = 0
        if direction != .none, abs(vx) + abs(vy) > 0.0001 {
            let pitch = atan2(vy, abs(vx))  // + climbing, - diving
            let tilt = max(-Self.maxTilt, min(Self.maxTilt, pitch * 0.75))
            rotation = direction == .right ? tilt : -tilt  // nose up: left-facing turns clockwise
        }
        let u = CGFloat(min(max(t / duration, 0), 1))
        let swell = 1 + Self.swell * sin(.pi * progress(at: t))
        var sx = swell, sy = swell
        if u < Self.takeoffShare {
            let k = sin(.pi * u / Self.takeoffShare)
            sx *= 1 + 0.08 * k
            sy *= 1 - 0.12 * k
        }
        return FlightPose(origin: origin, rotation: rotation, scaleX: sx, scaleY: sy)
    }

    static let maxTilt: CGFloat = 0.5
    static let swell: CGFloat = 0.16
    static let takeoffShare: CGFloat = 0.14

    /// Every point the body can reach (window rects at start, end and the top of the arc).
    func reach(size: CGSize) -> CGRect {
        let apex = position(at: duration / 2)
        return [from, to, apex, CGPoint(x: (from.x + to.x) / 2, y: max(from.y, to.y) + lift)]
            .map { CGRect(origin: $0, size: size) }
            .reduce(CGRect.null) { $0.union($1) }
    }
}

/// The roar's body motion, as data (tests read it; the stage turns it into Core Animation).
enum RoarMotion {
    static let duration: CFTimeInterval = 1.0
    static let keyTimes: [Double] = [0, 0.12, 0.24, 0.34, 0.70, 0.85, 1.0]
    /// (scaleX, scaleY, lean): lean > 0 leans toward the way the pet faces.
    static let poses: [(CGFloat, CGFloat, CGFloat)] = [
        (1, 1, 0),
        (1.07, 0.88, -0.09),  // crouch, rock back
        (1.24, 1.24, 0.15),   // rear up and lunge
        (1.18, 1.18, 0.11),
        (1.15, 1.15, 0.09),
        (0.97, 1.03, -0.02),  // settle
        (1, 1, 0),
    ]
    static let shakeStart: CFTimeInterval = 0.24
    static let shakeDuration: CFTimeInterval = 0.48
    static let shakeX: [CGFloat] = [0, -6, 6, -5, 5, -4, 4, -3, 3, -2, 2, -1, 0]
    static let shakeY: [CGFloat] = [0, 2, -2, 2, -2, 1, -1, 1, -1, 0, 0, 0, 0]
    static let ringStarts: [CFTimeInterval] = [0.24, 0.36, 0.48]

    static func transform(scaleX: CGFloat, scaleY: CGFloat, lean: CGFloat, facesLeft: Bool) -> CATransform3D {
        // Leaning toward a left-facing head is a counterclockwise turn.
        let angle = facesLeft ? lean : -lean
        return CATransform3DRotate(CATransform3DMakeScale(scaleX, scaleY, 1), angle, 0, 0, 1)
    }
}

/// Click-through window that hosts the effect layers.
@MainActor
final class StagePanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        // No .fullScreenAuxiliary (v0.2.1): effects stay out of other apps' full-screen Spaces too.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        let view = NSView()
        view.wantsLayer = true
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PetStage {
    enum Mode: Equatable { case idle, flight, landing, roar }

    static let trailCount = 6
    /// Flight samples between two afterimages (60 Hz samples: 50 ms apart).
    static let trailSpacing = 3
    static let landingDuration: CFTimeInterval = 0.45
    static let teal = CGColor(red: 152.0 / 255, green: 187.0 / 255, blue: 168.0 / 255, alpha: 1)
    static let deepTeal = CGColor(red: 57.0 / 255, green: 104.0 / 255, blue: 105.0 / 255, alpha: 1)
    static let copper = CGColor(red: 177.0 / 255, green: 94.0 / 255, blue: 75.0 / 255, alpha: 1)

    let panel = StagePanel()
    private(set) var mode: Mode = .idle
    private let sprite = PetStage.spriteLayer()  // no implicit animations: each flight sample shows at once
    private var ghosts: [CALayer] = []
    private var history: [FlightPose] = []
    private var effects: [CALayer] = []
    private var size = CGSize(width: 128, height: 128)
    private var facesLeft = true
    private var generation = 0
    /// Called when an effect ends or is cancelled: show the real sprite again.
    var onFinish: (() -> Void)?
    /// Tests: false skips the delayed teardown (call `finishNow()`).
    var schedulesTeardown = true

    var isActive: Bool { mode != .idle }
    var trailOpacities: [Float] { ghosts.map(\.opacity) }
    var spriteTransform: CATransform3D { sprite.transform }
    /// Animations running on the body (tests: none in flight, each sample must show at once).
    var spriteAnimationKeys: [String] { sprite.animationKeys() ?? [] }
    /// Where the body is drawn right now, in screen coordinates (its centre while flying).
    var drawnSpriteCenter: CGPoint {
        let p = (sprite.presentation() ?? sprite).position
        return CGPoint(x: p.x + panel.frame.minX, y: p.y + panel.frame.minY)
    }

    init() {
        for i in 0..<Self.trailCount {
            let g = Self.spriteLayer()
            g.opacity = 0
            g.zPosition = -CGFloat(i + 1)
            ghosts.append(g)
        }
    }

    private static func spriteLayer() -> CALayer {
        let l = CALayer()
        l.contentsGravity = .resizeAspect
        l.magnificationFilter = .nearest
        l.minificationFilter = .nearest
        l.actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "transform": NSNull(),
                     "opacity": NSNull(), "hidden": NSNull(), "anchorPoint": NSNull(), "shadowOpacity": NSNull(),
                     "shadowColor": NSNull(), "shadowRadius": NSNull(), "shadowOffset": NSNull()]
        return l
    }

    private var root: CALayer? { panel.contentView?.layer }

    /// The current sprite frame (the animator renders at 8 fps).
    func updateContents(_ image: CGImage?) {
        guard isActive else { return }
        sprite.contents = image
        for g in ghosts { g.contents = image }
    }

    // MARK: Flight

    func beginFlight(_ plan: TravelPlan, size: CGSize, image: CGImage?, scale: CGFloat, below window: NSWindow) {
        reset()
        self.size = size
        let reach = plan.reach(size: size).insetBy(dx: -size.width * 0.5 - 30, dy: -size.height * 0.5 - 30)
        show(frame: reach, below: window)
        guard let root else { return }
        for g in ghosts.reversed() { prepare(g, image: image, scale: scale); root.addSublayer(g) }
        prepare(sprite, image: image, scale: scale)
        sprite.shadowColor = Self.teal
        sprite.shadowRadius = 9
        sprite.shadowOffset = .zero
        sprite.shadowOpacity = 0.9
        root.addSublayer(sprite)
        mode = .flight
        burst(at: center(of: plan.from), color: Self.teal, rings: 2, maxScale: 1.8)
    }

    func updateFlight(_ pose: FlightPose) {
        guard mode == .flight else { return }
        apply(pose, to: sprite)
        history.append(pose)
        let keep = Self.trailCount * Self.trailSpacing + 1
        if history.count > keep { history.removeFirst(history.count - keep) }
        for (i, g) in ghosts.enumerated() {
            let back = (i + 1) * Self.trailSpacing
            guard history.count > back else { g.opacity = 0; continue }
            apply(history[history.count - 1 - back], to: g)
            g.opacity = Float(0.42 * (1 - Double(i) / Double(Self.trailCount)))
        }
    }

    /// Touch-down at `origin`: the trail collapses, the body squashes, a shockwave spreads.
    func land(at origin: CGPoint) {
        guard mode == .flight else { return }
        mode = .landing
        for g in ghosts { g.opacity = 0 }
        apply(FlightPose(origin: origin, rotation: 0, scaleX: 1, scaleY: 1), to: sprite)
        sprite.shadowOpacity = 0
        let squash = CAKeyframeAnimation(keyPath: "transform")
        squash.values = [CATransform3DMakeScale(1.14, 0.84, 1), CATransform3DMakeScale(0.95, 1.07, 1),
                         CATransform3DMakeScale(1.02, 0.98, 1), CATransform3DIdentity].map(NSValue.init(caTransform3D:))
        squash.keyTimes = [0, 0.35, 0.7, 1]
        squash.duration = Self.landingDuration
        sprite.anchorPoint = CGPoint(x: 0.5, y: 0.1)
        sprite.position = CGPoint(x: local(origin).x + size.width / 2, y: local(origin).y + size.height * 0.1)
        sprite.add(squash, forKey: "land")
        let feet = CGPoint(x: local(origin).x + size.width / 2, y: local(origin).y + size.height * 0.18)
        ring(at: feet, color: Self.copper, start: 0, duration: 0.5, maxScale: 2.6, squashY: 0.35)
        ring(at: feet, color: Self.teal, start: 0.08, duration: 0.5, maxScale: 2.0, squashY: 0.35)
        finish(after: Self.landingDuration + 0.1)
    }

    // MARK: Roar

    /// `frame`: the pet window's frame. `head`: unit point of the head in the sprite (rings start there).
    func roar(frame: CGRect, image: CGImage?, scale: CGFloat, head: CGPoint, facesLeft: Bool, below window: NSWindow) {
        reset()
        size = frame.size
        self.facesLeft = facesLeft
        show(frame: frame.insetBy(dx: -frame.width * 0.75, dy: -frame.height * 0.75), below: window)
        guard let root else { return }
        prepare(sprite, image: image, scale: scale)
        // Grow from the feet so it rears up instead of swelling in place.
        sprite.anchorPoint = CGPoint(x: 0.5, y: 0.12)
        let o = local(frame.origin)
        sprite.position = CGPoint(x: o.x + size.width / 2, y: o.y + size.height * 0.12)
        sprite.shadowColor = Self.copper
        sprite.shadowRadius = 7
        sprite.shadowOffset = .zero
        sprite.shadowOpacity = 0
        root.addSublayer(sprite)
        mode = .roar

        let body = CAKeyframeAnimation(keyPath: "transform")
        body.values = RoarMotion.poses.map {
            NSValue(caTransform3D: RoarMotion.transform(scaleX: $0.0, scaleY: $0.1, lean: $0.2, facesLeft: facesLeft))
        }
        body.keyTimes = RoarMotion.keyTimes.map { NSNumber(value: $0) }
        body.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: RoarMotion.poses.count - 1)
        body.duration = RoarMotion.duration
        sprite.add(body, forKey: "roar")

        let shake = CAKeyframeAnimation(keyPath: "position")
        shake.values = zip(RoarMotion.shakeX, RoarMotion.shakeY).map { NSValue(point: NSPoint(x: $0, y: $1)) }
        shake.isAdditive = true
        shake.beginTime = CACurrentMediaTime() + RoarMotion.shakeStart
        shake.duration = RoarMotion.shakeDuration
        shake.fillMode = .both
        sprite.add(shake, forKey: "shake")

        let glow = CAKeyframeAnimation(keyPath: "shadowOpacity")
        glow.values = [0, 0, 0.95, 0.8, 0]
        glow.keyTimes = [0, 0.2, 0.3, 0.7, 1]
        glow.duration = RoarMotion.duration
        sprite.add(glow, forKey: "glow")

        // Rings start at the peak of the rear-up, so start them where the head is then (scaled and turned
        // about the feet), not where it rests.
        let rest = CGPoint(x: o.x + head.x * size.width, y: o.y + head.y * size.height)
        let peak = RoarMotion.poses[2]
        let angle = facesLeft ? peak.2 : -peak.2
        let v = CGPoint(x: (rest.x - sprite.position.x) * peak.0, y: (rest.y - sprite.position.y) * peak.1)
        let mouth = CGPoint(x: sprite.position.x + v.x * cos(angle) - v.y * sin(angle),
                            y: sprite.position.y + v.x * sin(angle) + v.y * cos(angle))
        for (i, start) in RoarMotion.ringStarts.enumerated() {
            ring(at: mouth, color: i.isMultiple(of: 2) ? Self.teal : Self.copper, start: start, duration: 0.55,
                 maxScale: 2.4 + CGFloat(i) * 0.5, squashY: 1)
        }
        finish(after: RoarMotion.duration + 0.05)
    }

    // MARK: Teardown

    func cancel() { finishNow() }

    func finishNow() {
        generation += 1
        let wasActive = isActive
        reset()
        panel.orderOut(nil)
        if wasActive { onFinish?() }
    }

    private func finish(after delay: CFTimeInterval) {
        guard schedulesTeardown else { return }
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == gen else { return }
                self.finishNow()
            }
        }
    }

    private func reset() {
        generation += 1
        mode = .idle
        history.removeAll()
        sprite.removeAllAnimations()
        sprite.removeFromSuperlayer()
        sprite.transform = CATransform3DIdentity
        sprite.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        sprite.shadowOpacity = 0
        for g in ghosts { g.removeFromSuperlayer(); g.opacity = 0 }
        for e in effects { e.removeFromSuperlayer() }
        effects.removeAll()
    }

    // MARK: Helpers

    private func show(frame: CGRect, below window: NSWindow) {
        panel.setFrame(frame.integral, display: false)
        if let root { root.frame = CGRect(origin: .zero, size: panel.frame.size) }
        // Below the pet window: its bubbles and the orb stay on top.
        panel.order(.below, relativeTo: window.windowNumber)
        if !panel.isVisible { panel.orderFrontRegardless(); panel.order(.below, relativeTo: window.windowNumber) }
    }

    private func prepare(_ layer: CALayer, image: CGImage?, scale: CGFloat) {
        layer.contents = image
        layer.contentsScale = scale
        layer.bounds = CGRect(origin: .zero, size: size)
        layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer.transform = CATransform3DIdentity
    }

    private func local(_ screenPoint: CGPoint) -> CGPoint {
        CGPoint(x: screenPoint.x - panel.frame.minX, y: screenPoint.y - panel.frame.minY)
    }

    private func center(of origin: CGPoint) -> CGPoint {
        let o = local(origin)
        return CGPoint(x: o.x + size.width / 2, y: o.y + size.height / 2)
    }

    private func apply(_ pose: FlightPose, to layer: CALayer) {
        layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer.position = center(of: pose.origin)
        layer.transform = CATransform3DRotate(CATransform3DMakeScale(pose.scaleX, pose.scaleY, 1), pose.rotation, 0, 0, 1)
    }

    private func burst(at point: CGPoint, color: CGColor, rings: Int, maxScale: CGFloat) {
        for i in 0..<rings {
            ring(at: point, color: i.isMultiple(of: 2) ? color : Self.copper, start: Double(i) * 0.07, duration: 0.45,
                 maxScale: maxScale, squashY: 1)
        }
    }

    private func ring(at point: CGPoint, color: CGColor, start: CFTimeInterval, duration: CFTimeInterval,
                      maxScale: CGFloat, squashY: CGFloat) {
        guard let root else { return }
        let r = size.width * 0.32
        let shape = CAShapeLayer()
        shape.path = CGPath(ellipseIn: CGRect(x: -r, y: -r * squashY, width: 2 * r, height: 2 * r * squashY), transform: nil)
        shape.fillColor = nil
        shape.strokeColor = color
        shape.lineWidth = 3
        shape.position = point
        shape.opacity = 0
        shape.zPosition = 10
        shape.actions = ["opacity": NSNull(), "transform": NSNull(), "position": NSNull()]
        root.addSublayer(shape)
        effects.append(shape)

        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.25
        grow.toValue = maxScale
        grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0.95, 0.7, 0]
        fade.keyTimes = [0, 0.5, 1]
        let width = CABasicAnimation(keyPath: "lineWidth")
        width.fromValue = 5
        width.toValue = 0.5
        let group = CAAnimationGroup()
        group.animations = [grow, fade, width]
        group.duration = duration
        group.beginTime = CACurrentMediaTime() + start
        group.fillMode = .backwards
        group.isRemovedOnCompletion = true
        shape.add(group, forKey: "ring")
    }
}

extension SpriteFrame {
    /// The head, for the roar's rings: the facing side is where the upper body leans (its centre of mass vs.
    /// the whole sprite's), and the snout is the opaque pixel furthest that way in the upper 60%. Unit
    /// coordinates, origin bottom-left.
    var head: (point: CGPoint, facesLeft: Bool) {
        let n = SpriteFrame.maskSize
        guard let box = opaqueUnitBounds else { return (CGPoint(x: 0.5, y: 0.7), true) }
        let top = Int(((1 - box.maxY) * CGFloat(n)).rounded(.down))
        let bottom = min(Int(((1 - box.minY) * CGFloat(n)).rounded(.up)), n)
        let upperEnd = top + max(Int(CGFloat(bottom - top) * 0.6), 1)
        let halfEnd = top + max((bottom - top) / 2, 1)
        var all = (sum: 0, count: 0), upper = (sum: 0, count: 0)
        for y in top..<bottom {
            for x in 0..<n where mask[y * n + x] > 40 {
                all.sum += x; all.count += 1
                if y < halfEnd { upper.sum += x; upper.count += 1 }
            }
        }
        guard all.count > 0, upper.count > 0 else { return (CGPoint(x: box.midX, y: box.maxY - 0.1), true) }
        let facesLeft = Double(upper.sum) / Double(upper.count) <= Double(all.sum) / Double(all.count)
        var tip: (x: Int, ys: [Int])?
        for y in top..<min(upperEnd, n) {
            for x in 0..<n where mask[y * n + x] > 40 {
                if let t = tip, facesLeft ? x > t.x : x < t.x { continue }
                if let t = tip, t.x == x { tip?.ys.append(y) } else { tip = (x, [y]) }
            }
        }
        guard let tip else { return (CGPoint(x: box.midX, y: box.maxY - 0.1), facesLeft) }
        let row = Double(tip.ys.reduce(0, +)) / Double(tip.ys.count)
        let inset: CGFloat = facesLeft ? 0.06 : -0.06  // a little inside the snout tip
        let point = CGPoint(x: (CGFloat(tip.x) + 0.5) / CGFloat(n) + inset, y: 1 - (CGFloat(row) + 0.5) / CGFloat(n))
        return (point, facesLeft)
    }
}
