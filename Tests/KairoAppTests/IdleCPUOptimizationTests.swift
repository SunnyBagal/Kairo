import AppKit
import CoreGraphics
import Foundation
import KairoCore
import QuartzCore
import Testing
@testable import KairoApp

@Suite @MainActor struct IdleCPUOptimizationTests {
    @Test func idleLoopOffloadsToCoreAnimationWithoutAppTimer() {
        _ = NSApplication.shared
        let animator = SpriteAnimator(library: .load(from: nil), fps: 8)
        let window = PetWindow(animator: animator)
        defer {
            window.setHoverTracking(false)
            window.orderOut(nil)
            animator.stop()
        }
        window.orderFrontRegardless()
        animator.start()

        #expect(animator.state == .idle)
        #expect(animator.isIdleOffloaded)
        #expect(!animator.isTimerRunning)

        let anim = animator.layer.animation(forKey: SpriteAnimator.idleAnimationKey) as? CAKeyframeAnimation
        #expect(anim != nil)
        #expect(anim?.keyPath == "contents")
        #expect(anim?.calculationMode == .discrete)
        #expect(anim?.repeatCount == .infinity)
        let idleFrames = animator.library.frames(for: .idle)
        #expect(anim?.values?.count == idleFrames.count)
        #expect(anim?.duration == Double(idleFrames.count) / 8)

        // Verify Core Animation actually cycles presentation frames with the app timer off.
        CATransaction.flush()
        var seen = Set<Int>()
        for _ in 0..<12 where seen.count < 2 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            if let contents = animator.layer.presentation()?.contents {
                let obj = contents as AnyObject
                if let idx = idleFrames.firstIndex(where: { ($0.image as AnyObject) === obj }) {
                    seen.insert(idx)
                }
            }
        }
        #expect(seen.count >= 2, "Core Animation presentation layer should advance idle frames without an app timer")
    }

    @Test func oneShotSwitchesToTimerAndReturnsToIdleOffload() {
        let animator = SpriteAnimator(library: .load(from: nil), fps: 8)
        defer { animator.stop() }
        animator.start()
        #expect(animator.isIdleOffloaded)

        animator.play(.roar)
        #expect(animator.state == .roar)
        #expect(!animator.isIdleOffloaded)
        #expect(animator.isTimerRunning)
        #expect(animator.layer.animation(forKey: SpriteAnimator.idleAnimationKey) == nil)

        for _ in 0..<20 where animator.state != .idle {
            animator.advanceFrame()
        }
        #expect(animator.state == .idle)
        #expect(animator.isIdleOffloaded)
        #expect(!animator.isTimerRunning)
    }

    @Test func offloadPauseAndTravelAndReloadKeepDriverConsistent() {
        let base = SpriteLibrary.load(from: nil)
        let customFrames = Dictionary(uniqueKeysWithValues: PetAnimState.allCases.map { ($0, base.frames(for: $0)) })
        let libWithMoves = SpriteLibrary.atlas(name: "Mover", frames: customFrames, moves: ["left": base.frames(for: .alert)])

        let animator = SpriteAnimator(library: libWithMoves, fps: 8)
        defer { animator.stop() }
        animator.start()
        #expect(animator.isIdleOffloaded && !animator.isTimerRunning)

        // PetStage mirroring pauses offload so onRender fires every frame.
        animator.setOffloadPaused(true)
        #expect(!animator.isIdleOffloaded && animator.isTimerRunning)
        animator.setOffloadPaused(false)
        #expect(animator.isIdleOffloaded && !animator.isTimerRunning)

        // Drag flight travel frames run on the timer, then hand back to CA offload.
        animator.beginTravel(.left)
        #expect(!animator.isIdleOffloaded && animator.isTimerRunning)
        animator.endTravel()
        #expect(animator.isIdleOffloaded && !animator.isTimerRunning)

        // Reloading a skin replaces the CA animation values and stays offloaded.
        let newIdle = Array(base.frames(for: .idle).prefix(2))
        var smaller = customFrames
        smaller[.idle] = newIdle
        animator.reload(.atlas(name: "Small", frames: smaller, moves: [:]))
        #expect(animator.isIdleOffloaded && !animator.isTimerRunning)
        let anim = animator.layer.animation(forKey: SpriteAnimator.idleAnimationKey) as? CAKeyframeAnimation
        #expect(anim?.values?.count == 2)
    }

    @Test func sleepHoldAndStopClearBothTimerAndCoreAnimation() {
        let animator = SpriteAnimator(library: .load(from: nil), fps: 8)
        defer { animator.stop() }
        animator.start()
        #expect(animator.isIdleOffloaded)

        animator.sleepAndHold()
        #expect(!animator.isIdleOffloaded && animator.isTimerRunning)
        for _ in 0..<20 where !animator.isHolding {
            animator.advanceFrame()
        }
        #expect(animator.isHolding)
        #expect(!animator.isTimerRunning)
        #expect(!animator.isIdleOffloaded)
        #expect(animator.layer.animation(forKey: SpriteAnimator.idleAnimationKey) == nil)

        animator.wakeUp()
        #expect(!animator.isIdleOffloaded && animator.isTimerRunning)
        for _ in 0..<20 where animator.state != .idle {
            animator.advanceFrame()
        }
        #expect(animator.isIdleOffloaded && !animator.isTimerRunning)

        animator.stop()
        #expect(!animator.isIdleOffloaded && !animator.isTimerRunning)
        #expect(animator.layer.animation(forKey: SpriteAnimator.idleAnimationKey) == nil)
    }

    @Test func hoverTrackingRunsZeroTimersOutsidePetAndEngagesInside() {
        _ = NSApplication.shared
        let name = "com.kairo.tests.hover.eventdriven"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let animator = SpriteAnimator(library: .load(from: nil), fps: 8)
        let window = PetWindow(animator: animator, defaults: defaults)
        defer {
            window.setHoverTracking(false)
            window.orderOut(nil)
            animator.stop()
        }

        window.setFrameOrigin(NSPoint(x: 200, y: 200))
        var cursor = NSPoint(x: 900, y: 900)
        window.cursorLocation = { cursor }

        window.setHoverTracking(true)
        #expect(window.isHoverTracking)
        #expect(!window.isInsideHoverTimerRunning)
        #expect(window.ignoresMouseEvents)

        // Move over opaque center of placeholder sprite -> clickable + inside timer active.
        cursor = NSPoint(x: window.frame.midX, y: window.frame.midY)
        window.updateClickThrough()
        #expect(!window.ignoresMouseEvents)
        #expect(window.isInsideHoverTimerRunning)

        // Move to transparent top-left corner inside frame -> click-through, inside timer stays on for motion.
        cursor = NSPoint(x: window.frame.minX + 2, y: window.frame.maxY - 2)
        window.updateClickThrough()
        #expect(window.ignoresMouseEvents)
        #expect(window.isInsideHoverTimerRunning)

        // Move back outside the pet -> click-through and inside timer stopped.
        cursor = NSPoint(x: 900, y: 900)
        window.updateClickThrough()
        #expect(window.ignoresMouseEvents)
        #expect(!window.isInsideHoverTimerRunning)

        // Turning hover tracking off removes monitors and timer.
        cursor = NSPoint(x: window.frame.midX, y: window.frame.midY)
        window.updateClickThrough()
        #expect(window.isInsideHoverTimerRunning)
        window.setHoverTracking(false)
        #expect(!window.isHoverTracking)
        #expect(!window.isInsideHoverTimerRunning)
        #expect(window.ignoresMouseEvents)
    }

    @Test func pomodoroMonitorLoopStartsOnDemandAndStopsCleanly() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kairo-pomo-idle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = PetPaths(root: dir)
        try paths.ensureDirectory()

        let monitor = PomodoroMonitor(paths: paths)
        await monitor.startLoop()
        #expect(await monitor.status().running == false)

        let started = await monitor.start(work: 25, rest: 5)
        #expect(started.running)
        #expect(started.phase == "work")

        let stopped = await monitor.stop()
        #expect(!stopped.running)
        await monitor.stopLoop()
    }
}
