import AppKit
import CoreGraphics
import Foundation
import KairoCore
import QuartzCore
import Testing
@testable import KairoApp

/// v0.2.2 (Sunny): drag-and-drop flies A to B with a real flight, and the pet roars with its whole body on a
/// click and on every notification.
@Suite(.serialized) @MainActor struct PetStageTests {
    // MARK: Flight path and pose

    @Test func flightArcsUpBanksWithTheClimbAndSwellsMidAir() {
        let right = TravelPlan.make(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 600, y: 0), reducedMotion: false)
        #expect(right.lift > 100)
        #expect(right.position(at: right.duration / 2).y > 100)
        #expect(right.position(at: right.duration) == right.to)

        // Climbing in the first half: a right-facing nose turns up (counterclockwise), a left-facing one clockwise.
        let climbRight = right.pose(at: right.duration * 0.3)
        #expect(climbRight.rotation > 0.1)
        let left = TravelPlan.make(from: CGPoint(x: 600, y: 0), to: .zero, reducedMotion: false)
        #expect(left.pose(at: left.duration * 0.3).rotation < -0.1)
        // Diving into the landing: the other way.
        #expect(right.pose(at: right.duration * 0.8).rotation < 0)
        // Never tilts past the cap.
        for i in 0...20 {
            #expect(abs(right.pose(at: right.duration * Double(i) / 20).rotation) <= TravelPlan.maxTilt + 1e-9)
        }

        // Take-off squash, mid-air swell, normal size on touch-down.
        let takeoff = right.pose(at: right.duration * 0.07)
        #expect(takeoff.scaleY < 1 && takeoff.scaleX > 1)
        let mid = right.pose(at: right.duration / 2)
        #expect(mid.scaleX > 1.12 && mid.scaleY > 1.12)
        let end = right.pose(at: right.duration)
        #expect(abs(end.scaleX - 1) < 1e-6 && abs(end.scaleY - 1) < 1e-6)

        // Short hops do not arc; the stage reaches cover the whole path.
        #expect(TravelPlan.make(from: .zero, to: CGPoint(x: 40, y: 0), reducedMotion: false).lift == 0)
        let reach = right.reach(size: CGSize(width: 128, height: 128))
        #expect(reach.contains(CGRect(x: 0, y: 0, width: 128, height: 128)))
        #expect(reach.maxY >= right.position(at: right.duration / 2).y + 128)
    }

    @Test func roarMotionCrouchesRearsUpAndSettles() {
        #expect(RoarMotion.keyTimes.count == RoarMotion.poses.count)
        #expect(RoarMotion.keyTimes.first == 0 && RoarMotion.keyTimes.last == 1)
        let crouch = RoarMotion.poses[1], peak = RoarMotion.poses[2]
        #expect(crouch.1 < 1 && crouch.2 < 0)  // squashed, rocked back
        #expect(peak.0 >= 1.2 && peak.1 >= 1.2 && peak.2 > 0)  // big, leaning in
        #expect(RoarMotion.poses.last! == (1, 1, 0))
        #expect(RoarMotion.shakeX.first == 0 && RoarMotion.shakeX.last == 0)
        #expect(RoarMotion.shakeX.map(abs).max()! >= 5)
        #expect(RoarMotion.shakeStart + RoarMotion.shakeDuration <= RoarMotion.duration)
    }

    @Test func headIsFoundInTheTopOfTheSprite() throws {
        let leftHead = try SpriteFrame(image: dragon(headOnLeft: true))
        #expect(leftHead.head.facesLeft)
        #expect(leftHead.head.point.y > 0.6)
        let rightHead = try SpriteFrame(image: dragon(headOnLeft: false))
        #expect(!rightHead.head.facesLeft)
    }

    // MARK: The controller

    @Test func dragFlightPlaysOnTheStageAndHandsBackToTheRealSprite() throws {
        let pet = makePet("flight")
        defer { stop(pet) }
        pet.petWindow.setFrameOrigin(NSPoint(x: 200, y: 200))
        pet.fly(to: NSPoint(x: 700, y: 260))
        #expect(pet.stage.mode == .flight)
        #expect(pet.stage.panel.isVisible)
        #expect(pet.animator.layer.opacity == 0)
        #expect(!pet.stage.panel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(pet.stage.panel.ignoresMouseEvents)

        for _ in 0..<20 { pet.flight.advance(by: 1.0 / 60.0) }
        // The trail: afterimages fade with distance.
        let trail = pet.stage.trailOpacities
        #expect(trail[0] > 0.3)
        #expect(zip(trail, trail.dropFirst()).allSatisfy { $0 >= $1 })
        // Mid-flight the window rides the arc above the straight line.
        #expect(pet.petWindow.frame.origin.y > 260)

        var steps = 0
        while pet.flight.isFlying && steps < 200 { pet.flight.advance(by: 1.0 / 60.0); steps += 1 }
        #expect(pet.petWindow.frame.origin == NSPoint(x: 700, y: 260))
        #expect(pet.stage.mode == .landing)
        #expect(pet.stage.trailOpacities.allSatisfy { $0 == 0 })

        pet.stage.finishNow()
        #expect(pet.stage.mode == .idle)
        #expect(!pet.stage.panel.isVisible)
        #expect(pet.animator.layer.opacity == 1)
    }

    /// Seen in a recording: after a roar or a landing, the body jumped away at take-off and glided behind its trail,
    /// because Core Animation animated it from its place in the previous effect.
    @Test func theBodyFollowsTheFlightPathExactlyAfterAnotherEffect() async throws {
        let pet = makePet("no-glide")
        defer { stop(pet) }
        let settle = { try await Task.sleep(for: .milliseconds(50)) }  // lets Core Animation commit
        pet.petWindow.setFrameOrigin(NSPoint(x: 600, y: 200))
        pet.bodyRoar()
        try await settle()
        pet.stage.finishNow()

        for target in [NSPoint(x: 200, y: 200), NSPoint(x: 600, y: 420)] {  // after a roar, then after a landing
            pet.fly(to: target)
            for _ in 0..<12 {
                try await settle()
                #expect(pet.stage.spriteAnimationKeys == [])
                let body = pet.stage.drawnSpriteCenter, window = pet.petWindow.frame
                #expect(hypot(body.x - window.midX, body.y - window.midY) < 2)
                pet.flight.advance(by: 1.0 / 60.0)
            }
            while pet.flight.isFlying { pet.flight.advance(by: 1.0 / 60.0) }
            try await settle()
            pet.stage.finishNow()
        }
    }

    @Test func grabbingThePetMidFlightCancelsTheStage() {
        let pet = makePet("grab")
        defer { stop(pet) }
        pet.petWindow.setFrameOrigin(NSPoint(x: 100, y: 100))
        pet.fly(to: NSPoint(x: 600, y: 100))
        pet.flight.advance(by: 0.2)
        pet.freezeFlight()
        #expect(pet.stage.mode == .idle)
        #expect(pet.animator.layer.opacity == 1)
    }

    @Test func everyNotificationRoarsWithTheWholeBody() {
        let pet = makePet("notify")
        defer { stop(pet) }
        for (anim, priority) in [(PetAnimState.alert, PetUIPriority.high), (.celebrate, .normal), (.idle, .low)] {
            pet.stage.finishNow()
            pet.show(event: PetUIEvent(type: "notify", source: "claude", title: "Done", body: "",
                                       anim: anim, priority: priority, ttlSeconds: 30))
            #expect(pet.animator.state == .roar, "\(anim)")
            #expect(pet.stage.mode == .roar, "\(anim)")
            #expect(pet.animator.layer.opacity == 0)
        }
        pet.stage.finishNow()
        #expect(pet.animator.layer.opacity == 1)
        #expect(!pet.stage.panel.isVisible)
    }

    @Test func clickRoarsWithTheWholeBody() {
        let pet = makePet("click")
        defer { stop(pet) }
        pet.handleClick()
        #expect(pet.animator.state == .roar)
        #expect(pet.stage.mode == .roar)
        pet.orb.cancel()
    }

    @Test func noBodyEffectsOverAFullScreenAppWithReduceMotionOrWhileFlying() {
        let covered = makePet("covered")
        defer { stop(covered) }
        covered.fullScreen.probe = { _ in true }
        covered.fullScreen.petDisplay = { 1 }
        covered.fullScreen.check()
        covered.show(event: PetUIEvent(type: "notify", source: "claude", title: "Done", body: "", anim: .alert,
                                       priority: .high, ttlSeconds: 30))
        #expect(covered.stage.mode == .idle)
        covered.petWindow.setFrameOrigin(NSPoint(x: 100, y: 100))
        covered.fly(to: NSPoint(x: 500, y: 100))
        #expect(covered.stage.mode == .idle)

        let reduced = makePet("reduced")
        defer { stop(reduced) }
        reduced.prefersReducedMotion = { true }
        reduced.show(event: PetUIEvent(type: "notify", source: "claude", title: "Done", body: "", anim: .alert,
                                       priority: .high, ttlSeconds: 30))
        #expect(reduced.stage.mode == .idle)
        #expect(reduced.animator.state == .roar)  // the roar frames still play

        let flying = makePet("flying")
        defer { stop(flying) }
        flying.petWindow.setFrameOrigin(NSPoint(x: 100, y: 100))
        flying.fly(to: NSPoint(x: 600, y: 100))
        flying.show(event: PetUIEvent(type: "notify", source: "claude", title: "Done", body: "", anim: .alert,
                                      priority: .high, ttlSeconds: 30))
        #expect(flying.stage.mode == .flight)  // keeps flying, the bubble still arrives
        #expect(flying.bubbles.items.count == 1)
    }

    // MARK: Helpers

    private func makePet(_ suite: String) -> PetController {
        _ = NSApplication.shared
        let name = "com.kairo.tests.stage.\(suite)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let pet = PetController(library: .load(from: nil), defaults: defaults, atlasDescriptor: nil)
        pet.sound.isMuted = true
        pet.flight.drivesTimer = false
        pet.orb.drivesTimer = false
        pet.stage.schedulesTeardown = false
        pet.prefersReducedMotion = { false }
        pet.fullScreen.probe = { _ in false }
        pet.fullScreen.petDisplay = { 1 }
        pet.screenSpaces = { [ScreenSpace(frame: CGRect(x: -4000, y: -4000, width: 9000, height: 9000),
                                          visibleFrame: CGRect(x: -4000, y: -4000, width: 9000, height: 9000))] }
        pet.showPet()
        pet.animator.stop()
        return pet
    }

    private func stop(_ pet: PetController) {
        pet.stage.finishNow()
        pet.flight.cancel()
        pet.orb.cancel()
        pet.fullScreen.stop()
        pet.idle.stop()
        pet.animator.stop()
        pet.petWindow.setHoverTracking(false)
        pet.panelWindow.hide()
        pet.bubbleWindow.orderOut(nil)
        pet.petWindow.orderOut(nil)
    }

    /// A 64x64 "dragon": a body blob at the bottom and a head blob in one top corner.
    private func dragon(headOnLeft: Bool) throws -> CGImage {
        let ctx = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(red: 0, green: 0.6, blue: 0.4, alpha: 1))
        ctx.fill(CGRect(x: 8, y: 4, width: 48, height: 30))
        ctx.fill(CGRect(x: headOnLeft ? 6 : 44, y: 34, width: 14, height: 24))
        return try #require(ctx.makeImage())
    }
}
