// Owner: Bunny / UI lane (t2w). Runtime sprite loading + frame playback (CONTRACTS section 7).
import AppKit
import PetCore
import QuartzCore

/// Where resources are looked up, in order:
/// 1. env `AGENTPET_RESOURCES_DIR` (a folder containing `sprites/` and `sounds/`), for art iteration without rebuilds
/// 2. the SwiftPM resource bundle `AgentPet_PetApp.bundle/Resources` next to the executable
/// 3. built-in placeholder frames (sprites) / silence (sound)
enum PetResources {
    static let bundleName = "AgentPet_PetApp.bundle"

    static var resourcesDir: URL? {
        let fm = FileManager.default
        if let env = ProcessInfo.processInfo.environment["AGENTPET_RESOURCES_DIR"], !env.isEmpty {
            let url = URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true)
            if fm.fileExists(atPath: url.path) { return url }
        }
        // Not Bundle.module: it traps when the bundle is missing. Look it up by hand instead.
        var candidates: [URL] = []
        if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() {
            candidates.append(exe.appendingPathComponent(bundleName))
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent(bundleName))
        if let res = Bundle.main.resourceURL { candidates.append(res.appendingPathComponent(bundleName)) }
        for bundle in candidates {
            // .copy("Resources") keeps the folder name; also accept a flattened layout.
            for dir in [bundle.appendingPathComponent("Resources"), bundle.appendingPathComponent("Contents/Resources/Resources"), bundle] {
                if fm.fileExists(atPath: dir.appendingPathComponent("sprites").path)
                    || fm.fileExists(atPath: dir.appendingPathComponent("sounds").path) { return dir }
            }
        }
        return nil
    }
}

/// A loaded animation frame plus a coarse alpha mask for click-through hit testing.
/// Immutable (CGImage + bytes), so it can move from the atlas loader's queue to the main actor.
struct SpriteFrame: @unchecked Sendable {
    static let maskSize = 64
    let image: CGImage
    let mask: [UInt8]  // maskSize x maskSize alpha, row 0 = top

    init(image: CGImage) {
        self.image = image
        let n = SpriteFrame.maskSize
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        bytes.withUnsafeMutableBytes { buf in
            if let ctx = CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8,
                                   bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.interpolationQuality = .low
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
            }
        }
        // CGContext memory is bottom-up for drawing but rows are stored top-first: row 0 = top of image.
        mask = stride(from: 3, to: bytes.count, by: 4).map { bytes[$0] }
    }

    /// Bounding box of the opaque pixels in unit coordinates (origin bottom-left), or nil if empty.
    var opaqueUnitBounds: CGRect? {
        let n = SpriteFrame.maskSize
        var minX = n, minY = n, maxX = -1, maxY = -1
        for y in 0..<n {
            for x in 0..<n where mask[y * n + x] > 40 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        let fn = CGFloat(n)
        // mask row 0 = top, so flip to bottom-left origin.
        return CGRect(x: CGFloat(minX) / fn, y: 1 - CGFloat(maxY + 1) / fn,
                      width: CGFloat(maxX - minX + 1) / fn, height: CGFloat(maxY - minY + 1) / fn)
    }

    /// `unit` is in 0...1, origin bottom-left (AppKit view coordinates). Checks a 3x3 neighbourhood
    /// so thin parts of the sprite are still easy to grab.
    func isOpaque(atUnit unit: CGPoint, threshold: UInt8 = 40) -> Bool {
        let n = SpriteFrame.maskSize
        let cx = Int(unit.x * CGFloat(n)), cy = Int((1 - unit.y) * CGFloat(n))
        for dy in -1...1 {
            for dx in -1...1 {
                let x = cx + dx, y = cy + dy
                guard x >= 0, y >= 0, x < n, y < n else { continue }
                if mask[y * n + x] > threshold { return true }
            }
        }
        return false
    }
}

/// All frames for all states. Missing or broken states fall back to placeholders, per state.
struct SpriteLibrary {
    private(set) var frames: [PetAnimState: [SpriteFrame]] = [:]
    private(set) var sources: [PetAnimState: String] = [:]  // Frame origins for diagnostics.
    private(set) var skinName: String?

    /// The built-in original dragon (bundled PNGs, else in-memory placeholders). Synchronous and local:
    /// this is what shows at launch. A configured atlas is loaded separately by `SpriteAtlasLoader`.
    static func load(from resources: URL? = PetResources.resourcesDir) -> SpriteLibrary {
        var lib = SpriteLibrary()
        for state in PetAnimState.allCases {
            let loaded = resources.map { loadFrames(dir: $0.appendingPathComponent("sprites/\(state.rawValue)")) } ?? []
            if loaded.isEmpty {
                lib.frames[state] = PlaceholderSprites.frames(for: state).map(SpriteFrame.init)
                lib.sources[state] = "placeholder"
            } else {
                lib.frames[state] = loaded
                lib.sources[state] = "files(\(loaded.count))"
            }
        }
        return lib
    }

    /// Reads 00.png, 01.png, ... and stops at the first gap (CONTRACTS: contiguous from 00).
    static func loadFrames(dir: URL) -> [SpriteFrame] {
        var out: [SpriteFrame] = []
        for i in 0..<100 {
            let url = dir.appendingPathComponent(String(format: "%02d.png", i))
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { break }
            out.append(SpriteFrame(image: img))
        }
        return out
    }

    /// A library made from a loaded atlas.
    static func atlas(name: String, frames: [PetAnimState: [SpriteFrame]]) -> SpriteLibrary {
        var lib = SpriteLibrary()
        lib.skinName = name
        lib.frames = frames
        lib.sources = frames.mapValues { "atlas(\($0.count))" }
        return lib
    }

    func frames(for state: PetAnimState) -> [SpriteFrame] {
        frames[state] ?? frames[.idle] ?? []
    }
}

/// Drives a CALayer through the frames of the current state at a fixed fps.
/// idle and sleep loop; one-shots play once and fall back to idle (or to sleep if we were asleep).
@MainActor
final class SpriteAnimator {
    let layer = CALayer()
    private(set) var state: PetAnimState = .idle
    private(set) var library: SpriteLibrary
    private var frameIndex = 0
    private var timer: Timer?
    private var restingState: PetAnimState = .idle
    let fps: Double
    /// Phase 3 idle sleep: the sleep animation plays once, then its last frame is held and the frame
    /// timer is stopped (no timer fires while the pet sleeps).
    private(set) var isSleeping = false
    /// true while a held frame is shown and the timer is off.
    private(set) var isHolding = false

    var currentFrame: SpriteFrame? {
        let f = library.frames(for: state)
        return f.isEmpty ? nil : f[min(frameIndex, f.count - 1)]
    }

    init(library: SpriteLibrary, fps: Double = 8) {
        self.library = library
        self.fps = min(max(fps, 1), 30)
        layer.contentsGravity = .resizeAspect
        layer.minificationFilter = .nearest
        layer.magnificationFilter = .nearest
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        render()
    }

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1 / fps, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advanceFrame() }
        }
        t.tolerance = 0.2 / fps
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() { timer?.invalidate(); timer = nil }

    var isTimerRunning: Bool { timer != nil }

    /// Fall asleep: play `sleep` once and hold its last frame. A one-shot in progress (wake, alert, roar)
    /// is not cut: it finishes, then the pet goes to sleep.
    func sleepAndHold() {
        isSleeping = true
        restingState = .sleep
        if state.loops { switchTo(.sleep) }
        resume()
    }
    /// Input woke the pet: play `wake` once, then idle.
    func wakeUp() {
        guard isSleeping else { return }
        isSleeping = false
        restingState = .idle
        switchTo(.wake)
        resume()
    }

    /// An alert or agent event woke the pet: no wake animation, the caller plays the event's anim now.
    func wakeInstantly() {
        guard isSleeping else { return }
        isSleeping = false
        restingState = .idle
        if state == .sleep { switchTo(.idle) }
        resume()
    }

    private func resume() {
        isHolding = false
        start()
    }

    func reload(_ library: SpriteLibrary) {
        self.library = library
        // A held sleep frame stays the (new) last sleep frame; otherwise restart the current state.
        frameIndex = isHolding ? max(library.frames(for: state).count - 1, 0) : 0
        render()
    }

    /// Looping states replace the resting state. A one-shot interrupts a looping state or a one-shot of
    /// lower-or-equal rank; a lower-rank one-shot never cuts a roar short.
    func play(_ next: PetAnimState) {
        if isHolding { resume() }
        if next.loops {
            restingState = next
            if state.loops || state == next { switchTo(next) }
            return
        }
        if !state.loops && next.rank < state.rank { return }
        switchTo(next)
    }

    private func switchTo(_ s: PetAnimState) {
        state = s
        frameIndex = 0
        render()
    }

    /// One frame step; the frame timer calls this. Internal so tests can step frames deterministically.
    func advanceFrame() {
        let count = library.frames(for: state).count
        if frameIndex + 1 < count {
            frameIndex += 1
        } else if state == .sleep && isSleeping {
            // Last sleep frame reached: hold it and stop the frame timer.
            isHolding = true
            stop()
            return
        } else if state.loops {
            frameIndex = 0
        } else {
            // One-shot finished. Waking up lands in idle; anything else returns to the resting state.
            // (unless sleep was requested meanwhile: then the pet goes back to sleep).
            if state == .wake && !isSleeping { restingState = .idle }
            state = restingState
            frameIndex = 0
        }
        render()
    }

    private func render() {
        layer.contents = currentFrame?.image
    }
}

/// In-memory placeholder frames until the real dragon art lands: a coloured blob per state with a
/// small bob, 256x256 RGBA, feet on y = 232 (CONTRACTS section 7). Never written to disk.
enum PlaceholderSprites {
    static func color(for state: PetAnimState) -> NSColor {
        switch state {
        case .idle: NSColor.systemGreen
        case .alert: NSColor.systemYellow
        case .roar: NSColor.systemRed
        case .celebrate: NSColor.systemPurple
        case .sleep: NSColor.systemBlue
        case .wake: NSColor.systemTeal
        }
    }

    static func frames(for state: PetAnimState) -> [CGImage] {
        let count = state == .idle ? 4 : (state.loops ? 4 : 6)
        return (0..<count).compactMap { draw(state: state, frame: $0, of: count) }
    }

    private static func draw(state: PetAnimState, frame: Int, of count: Int) -> CGImage? {
        let size = 256
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let phase = Double(frame) / Double(count) * 2 * .pi
        let bob = CGFloat(sin(phase)) * (state == .roar ? 10 : 5)
        let squash = state == .roar ? CGFloat(1 + 0.08 * sin(phase)) : 1
        // CG origin is bottom-left: feet at image y = 232 from the top = 24 from the bottom.
        let feetY: CGFloat = 24
        let bodyW: CGFloat = 150 * squash, bodyH: CGFloat = 130
        let body = CGRect(x: 128 - bodyW / 2, y: feetY + max(bob, 0), width: bodyW, height: bodyH)
        let c = color(for: state)
        ctx.setFillColor(c.withAlphaComponent(0.92).cgColor)
        ctx.fillEllipse(in: body)
        // Head
        let head = CGRect(x: body.midX - 45, y: body.maxY - 35, width: 90, height: 80)
        ctx.fillEllipse(in: head)
        // Eyes (closed for sleep)
        ctx.setFillColor(NSColor.black.cgColor)
        for dx: CGFloat in [-18, 18] {
            let eye = CGRect(x: head.midX + dx - 6, y: head.midY + 4, width: 12, height: state == .sleep ? 3 : 12)
            ctx.fillEllipse(in: eye)
        }
        // Placeholder marker so nobody mistakes it for final art
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.8).cgColor)
        ctx.setLineWidth(4)
        ctx.setLineDash(phase: 0, lengths: [10, 8])
        ctx.strokeEllipse(in: body.insetBy(dx: 10, dy: 10))
        return ctx.makeImage()
    }
}
