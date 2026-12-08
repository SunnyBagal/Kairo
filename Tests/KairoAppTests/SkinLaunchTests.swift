import AppKit
import Foundation
import KairoCore
import Testing
@testable import KairoApp

/// Sunny: the configured skin (Rayquaza) is the pet; the built-in dragon must not show up instead.
@Suite(.serialized) @MainActor struct SkinLaunchTests {
    @Test func withASkinConfiguredThePetWaitsForItInsteadOfFlashingTheDragon() async throws {
        let (pet, descriptor) = try makePet("wait")
        defer { cleanup(pet, descriptor) }
        let gate = DispatchSemaphore(value: 0)
        pet.atlasReader = { _ in gate.wait(); return .loaded(name: "Skin", frames: [:]) }

        pet.showPetAtLaunch()
        pet.loadAtlas()
        #expect(pet.waitingForSkin)
        #expect(!pet.petWindow.isVisible)
        #expect(pet.isPetOffScreen)
        pet.showPet()  // e.g. from the menu while loading: still no dragon
        #expect(!pet.petWindow.isVisible)

        gate.signal()
        await pet.atlasLoadFinished()
        #expect(pet.spriteStatus.state == .loaded)
        #expect(!pet.waitingForSkin)
        #expect(pet.petWindow.isVisible)
    }

    @Test func aSkinThatArrivesAfterTheTimeoutStillReplacesTheDragon() async throws {
        let (pet, descriptor) = try makePet("late")
        defer { cleanup(pet, descriptor) }
        pet.atlasTimeout = 0.1
        let gate = DispatchSemaphore(value: 0)
        pet.atlasReader = { _ in gate.wait(); return .loaded(name: "Late skin", frames: [:]) }

        pet.showPetAtLaunch()
        pet.loadAtlas()
        await pet.atlasLoadFinished()
        #expect(pet.spriteStatus.state == .timedOut)
        #expect(pet.petWindow.isVisible)  // times out: something must show meanwhile

        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            pet.onLateAtlas = { done.resume() }
            gate.signal()
        }
        #expect(pet.spriteStatus.state == .loaded)
        #expect(pet.animator.library.skinName == "Late skin")
    }

    @Test func withoutASkinTheBuiltInPetShowsAtOnce() throws {
        let (pet, descriptor) = try makePet("none", writeDescriptor: false)
        defer { cleanup(pet, descriptor) }
        pet.showPetAtLaunch()
        #expect(!pet.waitingForSkin)
        #expect(pet.petWindow.isVisible)
    }

    private func makePet(_ suite: String, writeDescriptor: Bool = true) throws -> (PetController, URL) {
        _ = NSApplication.shared
        let name = "com.kairo.tests.skin.\(suite)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kairo-skin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let descriptor = dir.appendingPathComponent("sprite-atlas.json")
        if writeDescriptor { try Data("{}".utf8).write(to: descriptor) }
        let pet = PetController(library: .load(from: nil), defaults: defaults, atlasDescriptor: descriptor)
        pet.sound.isMuted = true
        pet.fullScreen.probe = { _ in false }
        pet.fullScreen.petDisplay = { 1 }
        return (pet, descriptor)
    }

    private func cleanup(_ pet: PetController, _ descriptor: URL) {
        pet.fullScreen.stop()
        pet.idle.stop()
        pet.animator.stop()
        pet.petWindow.setHoverTracking(false)
        pet.petWindow.orderOut(nil)
        try? FileManager.default.removeItem(at: descriptor.deletingLastPathComponent())
    }
}
