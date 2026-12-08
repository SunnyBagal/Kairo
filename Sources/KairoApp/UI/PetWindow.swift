// Owner: Bunny / UI lane (t2w). The floating pet: borderless, transparent, always on top, all Spaces,
// draggable, remembers its position, click-through everywhere except on the sprite's opaque pixels.
import AppKit
import QuartzCore

@MainActor
final class PetWindow: NSPanel {
    static let positionDefaultsKey = "Kairo.petWindowOrigin"
    static let spriteSize = NSSize(width: 128, height: 128)  // 256 px art at 2x

    let spriteView: PetSpriteView
    private let defaults: UserDefaults
    private var hoverMonitors: [Any] = []
    /// Runs at 20 Hz only while the cursor is inside `frame`, so animated sprite edges stay clickable with
    /// zero timer wakeups whenever the cursor is anywhere else on screen.
    private var insideHoverTimer: Timer?
    /// Injectable cursor reader for unit tests; defaults to `NSEvent.mouseLocation`.
    var cursorLocation: () -> NSPoint = { NSEvent.mouseLocation }

    init(animator: SpriteAnimator, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        spriteView = PetSpriteView(animator: animator)
        super.init(contentRect: NSRect(origin: .zero, size: Self.spriteSize),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        // No .fullScreenAuxiliary: the pet stays out of other apps' full-screen Spaces (e.g. a full-screen video).
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        isMovable = false  // we move it ourselves so a drag never starts on transparent pixels
        contentView = spriteView
        setFrameOrigin(restoredOrigin())
        ignoresMouseEvents = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show() {
        orderFrontRegardless()
        startHoverTracking()
    }

    // MARK: Click-through

    /// Event-driven hover tracking: global + local mouse monitors (no Accessibility needed) check a cheap
    /// rect test on pointer motion. A 20 Hz timer runs only while the cursor is actually over the pet so
    /// animated sprite pixels stay hit-tested; when the cursor is elsewhere or still, zero timers fire.
    private func startHoverTracking() {
        guard hoverMonitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.updateClickThrough() }
        }) { hoverMonitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.updateClickThrough() }
            return e
        }) { hoverMonitors.append(l) }
        updateClickThrough()
    }

    private func startInsideHoverTimer() {
        guard insideHoverTimer == nil else { return }
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateClickThrough() }
        }
        t.tolerance = 0.02
        RunLoop.main.add(t, forMode: .common)
        insideHoverTimer = t
    }

    private func stopInsideHoverTimer() {
        insideHoverTimer?.invalidate()
        insideHoverTimer = nil
    }

    /// Phase 3: paused while the pet sleeps (any mouse movement wakes it and resumes tracking), so no
    /// monitors or timers run while asleep except the 15 s idle poll.
    func setHoverTracking(_ on: Bool) {
        if on {
            startHoverTracking()
        } else {
            for m in hoverMonitors { NSEvent.removeMonitor(m) }
            hoverMonitors.removeAll()
            stopInsideHoverTimer()
            ignoresMouseEvents = true
        }
    }

    var isHoverTracking: Bool { !hoverMonitors.isEmpty }
    var isInsideHoverTimerRunning: Bool { insideHoverTimer != nil }

    func updateClickThrough() {
        if spriteView.isDragging {
            ignoresMouseEvents = false
            stopInsideHoverTimer()
            return
        }
        let p = cursorLocation()
        guard frame.contains(p) else {
            if !ignoresMouseEvents { ignoresMouseEvents = true }
            stopInsideHoverTimer()
            return
        }
        let hit = spriteView.isOpaque(atScreenPoint: p)
        if ignoresMouseEvents == hit { ignoresMouseEvents = !hit }
        if isHoverTracking { startInsideHoverTimer() }
    }

    override func setFrameOrigin(_ point: NSPoint) {
        super.setFrameOrigin(point)
        if isHoverTracking { updateClickThrough() }
    }

    // MARK: Position

    func savePosition() {
        defaults.set(NSStringFromPoint(frame.origin), forKey: Self.positionDefaultsKey)
    }

    /// Saved origin if it is still on some screen, else bottom-right of the main screen.
    private func restoredOrigin() -> NSPoint {
        if let s = defaults.string(forKey: Self.positionDefaultsKey) {
            let p = NSPointFromString(s)
            let r = NSRect(origin: p, size: Self.spriteSize)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersection(r).width >= 40 && $0.visibleFrame.intersection(r).height >= 40 }) {
                return p
            }
        }
        let vf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: vf.maxX - Self.spriteSize.width - 40, y: vf.minY + 40)
    }

    /// Keeps at least 40 pt of the pet on a screen after a drag.
    func clampToScreens() {
        let f = frame
        guard !NSScreen.screens.contains(where: { $0.visibleFrame.intersection(f).width >= 40 && $0.visibleFrame.intersection(f).height >= 40 }) else { return }
        let vf = (NSScreen.screens.first { $0.frame.intersects(f) } ?? NSScreen.main)?.visibleFrame ?? f
        var o = f.origin
        o.x = min(max(o.x, vf.minX), vf.maxX - f.width)
        o.y = min(max(o.y, vf.minY), vf.maxY - f.height)
        setFrameOrigin(o)
    }
}

/// Shows the animator's layer and turns mouse input into click / drag / context menu.
@MainActor
final class PetSpriteView: NSView {
    let animator: SpriteAnimator
    var onClick: (() -> Void)?
    var onPointerDown: (() -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragEnded: (() -> Void)?
    /// Drop point in screen coordinates. The pet stays put until this returns; flight saves on landing.
    var onDrop: ((NSPoint) -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var screenSpaces: () -> [ScreenSpace] = ScreenClamp.liveScreens

    private(set) var isDragging = false
    private var mouseDownScreen: NSPoint?
    private var windowOriginAtDown: NSPoint = .zero
    let destinationMarker = DestinationMarker()

    init(animator: SpriteAnimator) {
        self.animator = animator
        super.init(frame: NSRect(origin: .zero, size: PetWindow.spriteSize))
        wantsLayer = true
        layer?.backgroundColor = .clear
        animator.layer.frame = bounds
        animator.layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer?.addSublayer(animator.layer)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        updateSkinLabels()
    }

    /// Called again when a configured atlas replaces the built-in dragon.
    func updateSkinLabels() {
        let name = animator.library.skinName ?? "Kairo dragon"
        setAccessibilityLabel("\(name). Click for usage, drag to move.")
        toolTip = "\(name) · Click for usage"
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        animator.layer.contentsScale = window?.backingScaleFactor ?? 2
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func isOpaque(atScreenPoint p: NSPoint) -> Bool {
        guard let window else { return false }
        return isOpaque(atLocal: convert(window.convertPoint(fromScreen: p), from: nil))
    }

    func isOpaque(atLocal local: NSPoint) -> Bool {
        guard let frame = animator.currentFrame else { return false }
        let rect = imageRect(for: frame.image)
        guard rect.contains(local) else { return false }
        let unit = CGPoint(x: (local.x - rect.minX) / rect.width, y: (local.y - rect.minY) / rect.height)
        return frame.isOpaque(atUnit: unit)
    }

    /// Where `.resizeAspect` draws the image inside the view.
    func imageRect(for image: CGImage) -> NSRect {
        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        guard iw > 0, ih > 0 else { return bounds }
        let s = min(bounds.width / iw, bounds.height / ih)
        let w = iw * s, h = ih * s
        return NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }

    // A click whose target is a transparent pixel must not start anything, even if the window
    // was still accepting events when the cursor arrived.
    override func hitTest(_ point: NSPoint) -> NSView? {
        isOpaque(atLocal: convert(point, from: superview)) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        onPointerDown?()
        mouseDownScreen = screenLocation(of: event)
        windowOriginAtDown = window?.frame.origin ?? .zero
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownScreen, let window else { return }
        let now = screenLocation(of: event)
        let dx = now.x - start.x, dy = now.y - start.y
        if !isDragging {
            guard hypot(dx, dy) >= 3 else { return }
            isDragging = true
            onDragBegan?()
        }
        // The pet stays at the drag's start. The ring shows where it will land.
        let proposed = NSPoint(x: windowOriginAtDown.x + dx, y: windowOriginAtDown.y + dy)
        let clamped = ScreenClamp.origin(proposed, size: window.frame.size, screens: screenSpaces())
        destinationMarker.place(at: clamped, size: window.frame.size)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            mouseDownScreen = nil
            isDragging = false
            destinationMarker.hideMarker()
        }
        if isDragging {
            let now = screenLocation(of: event)
            let dx = now.x - (mouseDownScreen?.x ?? now.x)
            let dy = now.y - (mouseDownScreen?.y ?? now.y)
            let proposed = NSPoint(x: windowOriginAtDown.x + dx, y: windowOriginAtDown.y + dy)
            let clamped = ScreenClamp.origin(proposed, size: window?.frame.size ?? PetWindow.spriteSize, screens: screenSpaces())
            if let onDrop {
                onDrop(clamped)
            } else {
                window?.setFrameOrigin(clamped)
                (window as? PetWindow)?.savePosition()
            }
            onDragEnded?()
        } else if mouseDownScreen != nil {
            onClick?()
        }
    }

    /// Event location in screen space, so a test can drag without moving the cursor.
    private func screenLocation(of event: NSEvent) -> NSPoint {
        guard let window = event.window ?? self.window else { return NSEvent.mouseLocation }
        return window.convertPoint(toScreen: event.locationInWindow)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menuProvider?() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}
