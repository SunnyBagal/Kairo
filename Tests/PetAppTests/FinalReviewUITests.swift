import AppKit
import Foundation
import PetCore
import Testing
@testable import PetApp

/// Review locks the sprite work does not already cover: the blocking read runs off the main thread,
/// a swap during sleep does not restart the held frame timer, and idle.minutes 0 does not sleep.
@Suite @MainActor struct FinalReviewUITests {
    @Test func atlasReaderRunsOffTheMainThread() async {
        let pet = makePet(atlas: URL(fileURLWithPath: "/tmp/agentpet-final-review-no-atlas.json"))
        defer { pet.idle.stop(); pet.animator.stop() }
        let flag = MainThreadFlag()
        pet.atlasTimeout = 2
        pet.atlasReader = { _ in
            flag.record(Thread.isMainThread)
            return .notConfigured
        }
        pet.loadAtlas()
        await pet.atlasLoadFinished()
        #expect(flag.sawBackground)
        #expect(pet.spriteStatus == .builtin)
    }

    @Test func spriteStatusConvertsOntoTheStatusWire() throws {
        let skin = SpriteSkinStatus.failed("sprite-atlas.json: image not readable")
        let wire = try PetUIBridge.convert(skin, to: SpriteStatus.self)
        #expect(wire.skin == .builtin)
        #expect(wire.state == .failed)
        #expect(wire.reason == "sprite-atlas.json: image not readable")
        #expect(wire.line == "sprites: built-in dragon (atlas failed: sprite-atlas.json: image not readable)")
        let timed = try PetUIBridge.convert(SpriteSkinStatus.timedOut(3), to: SpriteStatus.self)
        #expect(timed.state == .timedOut)
        #expect(timed.line.contains("timed out"))
    }

    @Test func swappingTheAtlasWhileAsleepKeepsTheHeldSleepFrame() {
        let pet = makePet(atlas: nil)
        defer { pet.idle.stop(); pet.animator.stop() }
        pet.setIdleMinutes(1)
        pet.idle.secondsSinceInput = { 60 }
        pet.idle.now = { Date(timeIntervalSince1970: 1_800_000_000) }
        pet.idle.check()
        pet.animator.stop()
        for _ in 0..<8 where !pet.animator.isHolding { pet.animator.advanceFrame() }
        #expect(pet.animator.isHolding)
        #expect(!pet.animator.isTimerRunning)

        var frames: [PetAnimState: [SpriteFrame]] = [:]
        for state in PetAnimState.allCases {
            frames[state] = pet.animator.library.frames(for: state)
        }
        pet.animator.reload(.atlas(name: "Swap", frames: frames))
        #expect(pet.animator.library.skinName == "Swap")
        #expect(pet.animator.state == .sleep)
        #expect(pet.animator.isHolding)
        #expect(!pet.animator.isTimerRunning)
        #expect(pet.idle.isAsleep)
    }

    @Test func zeroIdleMinutesDoesNotSleepAndDoesNotWakeAnAsleepPet() {
        let pet = makePet(atlas: nil)
        defer { pet.idle.stop(); pet.animator.stop() }
        var idle: TimeInterval = 10_000
        pet.idle.secondsSinceInput = { idle }
        pet.idle.now = { Date(timeIntervalSince1970: 1_800_000_000) }
        pet.setIdleMinutes(0)
        pet.idle.check()
        #expect(!pet.idle.isAsleep)
        #expect(pet.animator.state == .idle)

        pet.setIdleMinutes(1)
        idle = 60
        pet.idle.check()
        pet.animator.stop()
        #expect(pet.idle.isAsleep)

        pet.setIdleMinutes(0)
        pet.idle.check()
        #expect(pet.idle.isAsleep)
        #expect(pet.animator.state == .sleep)
    }

    private func makePet(atlas: URL?) -> PetController {
        _ = NSApplication.shared
        let suite = "com.agentpet.tests.final-review"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let pet = PetController(library: .load(from: nil), defaults: defaults, atlasDescriptor: atlas)
        pet.sound.isMuted = true
        return pet
    }
}

private final class MainThreadFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var background = false
    func record(_ isMain: Bool) {
        lock.lock()
        if !isMain { background = true }
        lock.unlock()
    }
    var sawBackground: Bool { lock.lock(); defer { lock.unlock() }; return background }
}
