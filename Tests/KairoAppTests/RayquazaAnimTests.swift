import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import KairoApp

@Suite @MainActor struct FlightAndOrbScriptTests {
    @Test func flightDirectionDurationAndReducedMotion() {
        let right = TravelPlan.make(from: CGPoint(x: 0, y: 10), to: CGPoint(x: 300, y: 10), reducedMotion: false)
        #expect(right.direction == .right)
        // Bunny: 0.45 s + distance / 1100, and an arc 40 + 0.3 x distance high at the middle.
        #expect(abs(right.duration - (0.45 + 300.0 / 1100)) < 1e-9)
        #expect(right.lift == 130)
        #expect(right.position(at: 0) == right.from)
        #expect(right.position(at: right.duration) == right.to)
        // Plus the snake weave across the line (here vertical): weaveCount waves, faded at both ends.
        let top = right.position(at: right.duration / 2)
        #expect(abs(top.x - 150) < 1e-6 && abs(top.y - (140 + right.weaveOffset(at: 0.5))) < 1e-6)

        let left = TravelPlan.make(from: CGPoint(x: 40, y: 0), to: CGPoint(x: 0, y: 80), reducedMotion: false)
        #expect(left.direction == .left)
        let vertical = TravelPlan.make(from: .zero, to: CGPoint(x: 0, y: 400), reducedMotion: false)
        #expect(vertical.direction == .none)

        let short = TravelPlan.make(from: .zero, to: CGPoint(x: 100, y: 0), reducedMotion: false)
        #expect(short.duration == TravelPlan.minDuration)
        let long = TravelPlan.make(from: .zero, to: CGPoint(x: 2_000, y: 0), reducedMotion: false)
        #expect(long.duration == TravelPlan.maxDuration)

        let reduced = TravelPlan.make(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 400, y: 5), reducedMotion: true)
        #expect(reduced.duration == 0)
        #expect(reduced.reducedMotion)
        #expect(reduced.position(at: 0) == reduced.to)
        #expect(reduced.direction == .right)
    }

    @Test func clampKeepsAPointThatAlreadySitsOnAScreen() {
        let screen = ScreenSpace(frame: CGRect(x: 0, y: 0, width: 1400, height: 900),
                                visibleFrame: CGRect(x: 0, y: 0, width: 1400, height: 870))
        let size = CGSize(width: 128, height: 128)
        let inside = ScreenClamp.origin(CGPoint(x: 200, y: 200), size: size, screens: [screen])
        #expect(inside == CGPoint(x: 200, y: 200))
        let outside = ScreenClamp.origin(CGPoint(x: 5_000, y: -400), size: size, screens: [screen])
        #expect(outside == CGPoint(x: 1400 - 128, y: 0))
    }

    @Test func clickScriptRoarsOnceAndSkipsAClose() {
        var guardState = ClickRoarGuard()
        let first = guardState.claim(panelOpen: false, reducedMotion: false)
        #expect(first.roars)
        #expect(first.revealAt == 0.22)
        #expect(first.revealAt < first.duration)
        #expect(guardState.claim(panelOpen: false, reducedMotion: false) == .none)
        guardState.finish()
        #expect(guardState.claim(panelOpen: true, reducedMotion: false) == .none)

        let reduced = OrbScript.click(panelOpen: false, reducedMotion: true)
        #expect(reduced.roars)
        #expect(reduced.duration == 0)
    }

    @Test func repeatDragRestartsFromTheCurrentPoint() {
        let clock = PetFlightClock()
        clock.drivesTimer = false
        var landed: CGPoint?
        clock.onSample = { point, done in if done { landed = point } }
        let first = TravelPlan.make(from: .zero, to: CGPoint(x: 300, y: 0), reducedMotion: false)
        clock.start(first)
        #expect(clock.isFlying)
        clock.advance(by: first.duration / 2)
        let mid = clock.current ?? .zero
        #expect(mid.x > 0 && mid.x < 300)
        clock.cancel()
        #expect(!clock.isFlying)
        #expect(landed == nil)
        let second = TravelPlan.make(from: mid, to: CGPoint(x: mid.x, y: mid.y + 240), reducedMotion: false)
        clock.start(second)
        var steps = 0
        while clock.isFlying && steps < 40 {
            clock.advance(by: 0.05)
            steps += 1
        }
        #expect(landed == second.to)
        #expect(steps < 40)
    }
}

@Suite(.serialized) @MainActor struct RayquazaAnimTests {
    private let desk = [ScreenSpace(frame: CGRect(x: -2000, y: -2000, width: 8000, height: 8000),
                                   visibleFrame: CGRect(x: -2000, y: -2000, width: 8000, height: 8000))]

    @Test func dragFliesThenSavesAndASecondDragReplacesIt() throws {
        let (pet, defaults) = try makePet("drag", moves: true)
        defer { stop(pet) }
        let view = pet.petWindow.spriteView
        pet.petWindow.setFrameOrigin(NSPoint(x: 100, y: 100))

        drag(view, by: NSPoint(x: 200, y: 0))
        #expect(pet.petWindow.frame.origin == NSPoint(x: 100, y: 100))
        #expect(pet.flight.isFlying)
        #expect(pet.animator.isTraveling)
        #expect(pet.animator.state == .idle)
        #expect(defaults.string(forKey: PetWindow.positionDefaultsKey) == nil)
        #expect(!view.destinationMarker.collectionBehavior.contains(.fullScreenAuxiliary))

        pet.flight.advance(by: 0.1)
        let mid = pet.petWindow.frame.origin
        #expect(mid.x > 100 && mid.x < 300)
        #expect(defaults.string(forKey: PetWindow.positionDefaultsKey) == nil)

        let window = pet.petWindow
        view.mouseDown(with: event(.leftMouseDown, NSPoint(x: 20, y: 20), window))
        let restarted = window.frame.origin
        #expect(!pet.flight.isFlying)
        #expect(!pet.animator.isTraveling)
        let end = NSPoint(x: 20, y: 170)
        view.mouseDragged(with: event(.leftMouseDragged, end, window))
        view.mouseUp(with: event(.leftMouseUp, end, window))
        let destination = NSPoint(x: restarted.x, y: restarted.y + 150)
        var steps = 0
        while pet.flight.isFlying && steps < 40 {
            pet.flight.advance(by: 0.05)
            steps += 1
        }
        #expect(pet.petWindow.frame.origin == destination)
        #expect(!pet.flight.isFlying)
        #expect(!pet.animator.isTraveling)
        #expect(defaults.string(forKey: PetWindow.positionDefaultsKey) == NSStringFromPoint(destination))
    }

    @Test func reducedMotionJumpsAndStillSaves() throws {
        let (pet, defaults) = try makePet("reduced", moves: true)
        defer { stop(pet) }
        pet.prefersReducedMotion = { true }
        pet.petWindow.setFrameOrigin(NSPoint(x: 80, y: 80))
        drag(pet.petWindow.spriteView, by: NSPoint(x: 220, y: 0))
        let destination = NSPoint(x: 300, y: 80)
        #expect(pet.petWindow.frame.origin == destination)
        #expect(!pet.flight.isFlying)
        #expect(!pet.animator.isTraveling)
        #expect(defaults.string(forKey: PetWindow.positionDefaultsKey) == NSStringFromPoint(destination))
    }

    @Test func clickRoarsOnceThenOpensOnTheFlareAndACloseDoesNotRoar() throws {
        let (pet, _) = try makePet("click")
        defer { stop(pet) }
        pet.sound.setAlertSound("none")
        pet.sound.isMuted = false

        click(pet.petWindow.spriteView)
        #expect(pet.animator.state == .roar)
        #expect(pet.sound.playCount == 1)
        #expect(pet.clickGuard.running)
        #expect(!pet.panelWindow.isVisible)
        #expect(pet.orb.isRunning)

        click(pet.petWindow.spriteView)
        #expect(pet.sound.playCount == 1)
        #expect(!pet.panelWindow.isVisible)

        pet.orb.advance(by: 0.22)
        #expect(pet.panelWindow.isVisible)
        pet.orb.advance(by: 0.40)
        #expect(!pet.clickGuard.running)
        #expect(!pet.orb.isRunning)

        click(pet.petWindow.spriteView)
        #expect(!pet.panelWindow.isVisible)
        #expect(pet.sound.playCount == 1)
        #expect(pet.animator.state == .roar)
    }

    @Test func reducedMotionOpensImmediatelyAndACoverSkipsTheReveal() throws {
        let (pet, _) = try makePet("reduced-click")
        defer { stop(pet) }
        pet.sound.isMuted = true
        pet.prefersReducedMotion = { true }
        click(pet.petWindow.spriteView)
        #expect(pet.sound.playCount == 0)
        #expect(pet.animator.state == .roar)
        #expect(pet.panelWindow.isVisible)
        #expect(!pet.clickGuard.running)

        let (covered, _) = try makePet("cover-reveal")
        defer { stop(covered) }
        click(covered.petWindow.spriteView)
        #expect(!covered.panelWindow.isVisible)
        covered.fullScreen.probe = { _ in true }
        covered.fullScreen.petDisplay = { 1 }
        covered.fullScreen.check()
        #expect(covered.isPetOffScreen)
        covered.orb.advance(by: 0.22)
        #expect(!covered.panelWindow.isVisible)
        #expect(!covered.petWindow.isVisible)
    }

    @Test func muteAndNoneSkipTheClickSound() throws {
        let defaults = UserDefaults(suiteName: "com.kairo.tests.anim.sound")!
        defaults.removePersistentDomain(forName: "com.kairo.tests.anim.sound")
        let sound = SoundPlayer(alertSound: "none", defaults: defaults)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(sound.playAlert(now: t0))
        #expect(!sound.playAlert(now: t0.addingTimeInterval(1)))
        #expect(sound.playClick())
        #expect(sound.playCount == 2)
        sound.isMuted = true
        #expect(!sound.playClick())
        #expect(sound.playCount == 2)
    }

    @Test func pausedAndCoveredAlertsDoNotFlyThePetIn() throws {
        let (pet, _) = try makePet("covered")
        defer { stop(pet) }
        pet.fullScreen.probe = { _ in true }
        pet.fullScreen.petDisplay = { 1 }
        pet.showPet()
        #expect(!pet.petWindow.isVisible)
        pet.show(event: PetUIEvent(type: "usage.alert", source: "usage", title: "Weekly", body: "",
                                   anim: .alert, priority: .high))
        #expect(!pet.petWindow.isVisible)
        #expect(pet.bubbles.items.isEmpty)
        #expect(!pet.petWindow.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(!pet.bubbleWindow.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(!pet.animator.isTraveling)

        let (paused, _) = try makePet("paused")
        defer { stop(paused) }
        paused.pauseAlerts(for: 60)
        paused.show(event: PetUIEvent(type: "agent.done", source: "claude", title: "Done", body: "",
                                      anim: .celebrate, priority: .high))
        #expect(paused.eventsDuringPause == 1)
        #expect(paused.bubbles.items.isEmpty)
        #expect(paused.sound.playCount == 0)
        #expect(!paused.petWindow.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    @Test func optionalMoveRowMirrorsTheMissingFacing() throws {
        let image = try asymmetricImage()
        let frame = SpriteFrame(image: image)
        var frames: [PetAnimState: [SpriteFrame]] = [:]
        for state in PetAnimState.allCases { frames[state] = [frame] }
        let oneSide = SpriteLibrary.atlas(name: "one", frames: frames, moves: ["left": [frame]])
        let leftBox = try #require(oneSide.travelFrames(for: .left).first?.opaqueUnitBounds)
        let rightBox = try #require(oneSide.travelFrames(for: .right).first?.opaqueUnitBounds)
        #expect(rightBox.minX > leftBox.minX + 0.3)
        #expect(oneSide.travelFrames(for: .none).isEmpty)

        let both = SpriteLibrary.atlas(name: "both", frames: frames, moves: ["left": [frame], "right": [frame]])
        #expect(both.travelFrames(for: .right).first?.opaqueUnitBounds?.minX == leftBox.minX)

        let animator = SpriteAnimator(library: oneSide)
        let idle = animator.currentFrame?.image
        animator.beginTravel(.right)
        #expect(animator.state == .idle)
        #expect(animator.isTraveling)
        #expect(animator.currentFrame?.image !== idle)
        animator.advanceFrame()
        #expect(animator.state == .idle)
        animator.play(.alert)
        #expect(!animator.isTraveling)
        #expect(animator.state == .alert)

        let builtin = SpriteAnimator(library: .load(from: nil))
        builtin.beginTravel(.left)
        #expect(!builtin.isTraveling)
        #expect(builtin.state == .idle)
    }

    @Test func atlasWithoutMoveKeysStillLoadsAndABadMoveKeyFails() async throws {
        let dir = try TempDir()
        try writeSheet(dir.url.appendingPathComponent("sheet.png"), rows: 6, left: false)
        let plain = dir.url.appendingPathComponent("sprite-atlas.json")
        try json(image: "sheet.png", rows: 6, left: false).write(to: plain, atomically: true, encoding: .utf8)
        let (pet, _) = try makePet("plain-atlas", atlas: plain)
        defer { stop(pet) }
        pet.loadAtlas()
        await pet.atlasLoadFinished()
        #expect(pet.spriteStatus == .loaded("Test skin"))
        #expect(pet.animator.library.travelFrames(for: .left).isEmpty)
        #expect(pet.animator.library.travelFrames(for: .right).isEmpty)

        try writeSheet(dir.url.appendingPathComponent("bad.png"), rows: 6, left: false)
        let bad = dir.url.appendingPathComponent("bad.json")
        try json(image: "bad.png", rows: 6, left: true, leftRow: 40).write(to: bad, atomically: true, encoding: .utf8)
        let (broken, _) = try makePet("bad-atlas", atlas: bad)
        defer { stop(broken) }
        broken.loadAtlas()
        await broken.atlasLoadFinished()
        #expect(broken.spriteStatus.state == .failed)
        #expect(broken.spriteStatus.skin == "builtin")
        #expect(broken.animator.library.skinName == nil)
    }

    @Test func configuredLeftRowArrivesMirroredThroughTheLoader() async throws {
        let dir = try TempDir()
        try writeSheet(dir.url.appendingPathComponent("sheet.png"), rows: 7, left: true)
        let descriptor = dir.url.appendingPathComponent("sprite-atlas.json")
        try json(image: "sheet.png", rows: 7, left: true, leftRow: 6).write(to: descriptor, atomically: true, encoding: .utf8)
        let loaded = try SpriteAtlas.load(from: descriptor)
        let lib = SpriteLibrary.atlas(name: loaded.name, frames: loaded.frames, moves: loaded.moves)
        let leftBox = try #require(lib.travelFrames(for: .left).first?.opaqueUnitBounds)
        let rightBox = try #require(lib.travelFrames(for: .right).first?.opaqueUnitBounds)
        #expect(rightBox.minX > leftBox.minX + 0.3)

        let charge = try #require(EnergyOrb.image(for: .charge))
        let reveal = try #require(EnergyOrb.image(for: .reveal))
        let chargeBox = try #require(SpriteFrame(image: charge).opaqueUnitBounds)
        let revealBox = try #require(SpriteFrame(image: reveal).opaqueUnitBounds)
        #expect(revealBox.width > chargeBox.width)

        // The loader stashes move rows. PetController still calls atlas(name:frames:) and the mirror arrives.
        let (pet, _) = try makePet("left-atlas", atlas: descriptor)
        defer { stop(pet) }
        pet.loadAtlas()
        await pet.atlasLoadFinished()
        let petLeft = try #require(pet.animator.library.travelFrames(for: .left).first?.opaqueUnitBounds)
        let petRight = try #require(pet.animator.library.travelFrames(for: .right).first?.opaqueUnitBounds)
        #expect(petRight.minX > petLeft.minX + 0.3)
    }

    // MARK: Helpers

    private func makePet(_ suite: String, moves: Bool = false, atlas: URL? = nil) throws -> (PetController, UserDefaults) {
        _ = NSApplication.shared
        let name = "com.kairo.tests.anim.\(suite)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let base = SpriteLibrary.load(from: nil)
        let library = moves
            ? SpriteLibrary.atlas(name: "mover", frames: base.frames, moves: ["left": [try SpriteFrame(image: asymmetricImage())]])
            : base
        let pet = PetController(library: library, sound: SoundPlayer(defaults: defaults), defaults: defaults, atlasDescriptor: atlas)
        pet.sound.isMuted = true
        pet.flight.drivesTimer = false
        pet.orb.drivesTimer = false
        pet.screenSpaces = { self.desk }
        pet.petWindow.spriteView.screenSpaces = { self.desk }
        return (pet, defaults)
    }

    private func stop(_ pet: PetController) {
        pet.flight.cancel()
        pet.orb.cancel()
        pet.fullScreen.stop()
        pet.idle.stop()
        pet.animator.stop()
        pet.petWindow.spriteView.destinationMarker.hideMarker()
        pet.panelWindow.hide()
        pet.petWindow.setHoverTracking(false)
        pet.petWindow.orderOut(nil)
    }

    private func drag(_ view: PetSpriteView, by delta: NSPoint) {
        guard let window = view.window else { return }
        view.mouseDown(with: event(.leftMouseDown, NSPoint(x: 16, y: 16), window))
        let end = NSPoint(x: 16 + delta.x, y: 16 + delta.y)
        view.mouseDragged(with: event(.leftMouseDragged, end, window))
        view.mouseUp(with: event(.leftMouseUp, end, window))
    }

    private func click(_ view: PetSpriteView) {
        guard let window = view.window else { return }
        let point = NSPoint(x: 16, y: 16)
        view.mouseDown(with: event(.leftMouseDown, point, window))
        view.mouseUp(with: event(.leftMouseUp, point, window))
    }

    private func event(_ type: NSEvent.EventType, _ local: NSPoint, _ window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: local, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }

    private func asymmetricImage() throws -> CGImage {
        let ctx = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(red: 0.1, green: 0.6, blue: 0.5, alpha: 1))
        ctx.fill(CGRect(x: 1, y: 8, width: 6, height: 16))
        return try #require(ctx.makeImage())
    }

    private func json(image: String, rows: Int, left: Bool, leftRow: Int = 6) -> String {
        let anims = ["idle", "alert", "roar", "celebrate", "sleep", "wake"].enumerated()
            .map { #""\#($0.element)":{"row":\#($0.offset),"frames":[0]}"# }
        var parts = anims
        if left { parts.append(#""left":{"row":\#(leftRow),"frames":[0]}"#) }
        return #"{"name":"Test skin","image":"\#(image)","columns":2,"rows":\#(rows),"animations":{\#(parts.joined(separator: ","))}}"#
    }

    private func writeSheet(_ url: URL, rows: Int, left: Bool) throws {
        let cell = 32
        let ctx = try #require(CGContext(data: nil, width: 2 * cell, height: rows * cell, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.4, alpha: 1))
        for row in 0..<rows {
            let cgY = (rows - 1 - row) * cell
            ctx.fill(CGRect(x: 8, y: cgY + 8, width: 16, height: 16))
            if left && row == rows - 1 {
                ctx.clear(CGRect(x: 0, y: cgY, width: cell, height: cell))
                ctx.setFillColor(CGColor(red: 0.1, green: 0.6, blue: 0.5, alpha: 1))
                ctx.fill(CGRect(x: 1, y: cgY + 8, width: 6, height: 16))
            }
        }
        let image = try #require(ctx.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
    }
}

private struct TempDir {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("kairo-anim-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}
