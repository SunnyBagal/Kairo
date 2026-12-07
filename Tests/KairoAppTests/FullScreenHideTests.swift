import AppKit
import CoreGraphics
import Foundation
import KairoCore
import Testing
@testable import KairoApp

/// v0.2.1: the pet disappears while another app is full screen (Sunny: "disappear when I go full screen
/// while watching a video").
@Suite @MainActor struct FullScreenHideTests {
    // MARK: Native full screen: stay out of other apps' full-screen Spaces

    @Test func petBubbleAndBadgeWindowsStayOutOfFullScreenSpaces() {
        _ = NSApplication.shared
        let pet = makePet("collection")
        defer { stop(pet) }
        let windows: [(String, NSWindow)] = [("pet", pet.petWindow), ("bubble", pet.bubbleWindow),
                                             ("pomodoro badge", pet.pomodoroWindow)]
        for (name, window) in windows {
            #expect(!window.collectionBehavior.contains(.fullScreenAuxiliary), "\(name) window must not join full-screen Spaces")
            #expect(window.collectionBehavior.contains(.canJoinAllSpaces), "\(name) window must stay on every desktop Space")
        }
    }

    // MARK: Non-native full screen: the window-list rule

    private let screen = CGRect(x: 0, y: 0, width: 1800, height: 1169)
    private let front: pid_t = 4242
    private let own: pid_t = 777

    private func window(pid: pid_t, layer: Int = 0, _ r: CGRect, alpha: Double = 1) -> [String: Any] {
        [kCGWindowOwnerPID as String: Int(pid), kCGWindowLayer as String: layer,
         kCGWindowBounds as String: r.dictionaryRepresentation as NSDictionary, kCGWindowAlpha as String: alpha]
    }

    @Test func frontAppWindowTheSizeOfTheScreenCoversIt() {
        let list = [window(pid: own, layer: 3, CGRect(x: 0, y: 996, width: 128, height: 128)),
                    window(pid: front, screen)]
        #expect(FullScreenCoverWatcher.covers(windows: list, screen: screen, frontPID: front, ownPID: own))
    }

    @Test func ordinaryWindowsDoNotCoverTheScreen() {
        let below = CGRect(x: 0, y: 39, width: 1800, height: 1130)  // a zoomed window under the menu bar
        let cases: [(String, [[String: Any]], pid_t)] = [
            ("maximized under the menu bar", [window(pid: front, below)], front),
            ("full-size window of a background app", [window(pid: 9, screen)], front),
            ("full-size window above layer 0 (e.g. a shield)", [window(pid: front, layer: 25, screen)], front),
            ("full-size but transparent", [window(pid: front, screen, alpha: 0)], front),
            ("full-size on the other screen", [window(pid: front, CGRect(x: 1800, y: 0, width: 1920, height: 1080))], front),
            ("Kairo itself frontmost", [window(pid: own, screen)], own),
        ]
        for (name, list, frontPID) in cases {
            #expect(!FullScreenCoverWatcher.covers(windows: list, screen: screen, frontPID: frontPID, ownPID: own), "\(name)")
        }
    }

    @Test func liveProbeRunsWithoutScreenRecording() {
        // Smoke test against the real window server: resolves the Space SPI and does not crash.
        #expect(SpaceProbe.shared.isAvailable)
        _ = FullScreenCoverWatcher.systemProbe(CGMainDisplayID())
    }

    // MARK: The controller: hide and show through the Hide Pet path, without touching the preference

    @Test func coverHidesThePetAndUncoverBringsItBackWithoutChangingTheHiddenPreference() {
        _ = NSApplication.shared
        let (pet, defaults) = makePetWithDefaults("cover")
        defer { stop(pet) }
        let covered = Flag(false)
        pet.fullScreen.probe = { _ in covered.value }
        pet.fullScreen.petDisplay = { 1 }
        pet.showPet()
        let origin = pet.petWindow.frame.origin
        #expect(pet.petWindow.isVisible)
        #expect(pet.fullScreen.isRunning)

        covered.value = true
        pet.fullScreen.check()
        #expect(!pet.petWindow.isVisible)
        #expect(!pet.bubbleWindow.isVisible && !pet.pomodoroWindow.isVisible)
        #expect(!pet.isPetHidden)
        #expect(pet.isPetOffScreen)
        #expect(defaults.bool(forKey: PetController.hiddenDefaultsKey) == false)

        // Alerts while covered: no bubble, badge or pet over the video; they wait for full screen to end.
        pet.show(event: PetUIEvent(type: "usage.alert", source: "usage", title: "Codex is at 94%", body: "",
                                   anim: .alert, priority: .high, ttlSeconds: 60))
        pet.show(event: PetUIEvent(type: "notify", source: "claude", title: "Done", body: "",
                                   anim: .celebrate, priority: .low, ttlSeconds: 5))
        pet.updatePomodoro(PetPomodoroUIState(phase: .work, endsAt: Date().addingTimeInterval(600)))
        #expect(!pet.petWindow.isVisible && !pet.bubbleWindow.isVisible && !pet.pomodoroWindow.isVisible)
        #expect(pet.bubbles.items.isEmpty)
        #expect(pet.heldWhileCovered.map(\.title) == ["Codex is at 94%", "Done"])
        #expect(defaults.bool(forKey: PetController.hiddenDefaultsKey) == false)

        covered.value = false
        pet.fullScreen.check()
        #expect(pet.petWindow.isVisible)
        #expect(pet.petWindow.isHoverTracking)  // still clickable and draggable
        #expect(pet.petWindow.frame.origin == origin)
        #expect(!pet.isPetOffScreen)
        #expect(pet.heldWhileCovered.isEmpty)
        #expect(pet.bubbles.items.map(\.title).sorted() == ["Codex is at 94%", "Done"])
        #expect(pet.pomodoroWindow.isVisible)
        pet.updatePomodoro(nil)
    }

    @Test func showPetOverACoveredScreenKeepsThePetAwayButRemembersTheChoice() {
        _ = NSApplication.shared
        let (pet, defaults) = makePetWithDefaults("show-over")
        defer { stop(pet) }
        pet.fullScreen.probe = { _ in true }
        pet.fullScreen.petDisplay = { 1 }
        pet.hidePet()
        pet.showPet()
        #expect(!pet.isPetHidden)
        #expect(defaults.bool(forKey: PetController.hiddenDefaultsKey) == false)
        #expect(!pet.petWindow.isVisible)
    }

    @Test func userHiddenPetStaysHiddenWhenTheCoverEnds() {
        _ = NSApplication.shared
        let pet = makePet("user-hidden")
        defer { stop(pet) }
        let covered = Flag(true)
        pet.fullScreen.probe = { _ in covered.value }
        pet.fullScreen.petDisplay = { 1 }
        pet.showPet()
        pet.hidePet()
        #expect(!pet.fullScreen.isRunning)
        covered.value = false
        pet.fullScreen.check()
        #expect(!pet.petWindow.isVisible)
        #expect(pet.isPetHidden)
    }

    @Test func noCoverTimerWhileThePetSleeps() {
        _ = NSApplication.shared
        let pet = makePet("sleep")
        defer { stop(pet) }
        pet.fullScreen.probe = { _ in false }
        pet.fullScreen.petDisplay = { 1 }
        let idleSeconds = Flag<TimeInterval>(0)
        pet.setIdleMinutes(1)
        pet.idle.secondsSinceInput = { idleSeconds.value }
        pet.showPet()
        #expect(pet.fullScreen.isRunning)

        idleSeconds.value = 60
        pet.idle.check()
        #expect(pet.idle.isAsleep)
        #expect(!pet.fullScreen.isRunning)
        #expect(pet.fullScreen.isObserving)  // Space changes are still seen while asleep (no timer)

        idleSeconds.value = 0
        pet.idle.check()
        #expect(!pet.idle.isAsleep)
        #expect(pet.fullScreen.isRunning)
    }

    @Test func wakingChecksAtOnceSoAPetThatSleptThroughAVideoComesBack() {
        _ = NSApplication.shared
        let pet = makePet("wake-check")
        defer { stop(pet) }
        let covered = Flag(true)
        pet.fullScreen.probe = { _ in covered.value }
        pet.fullScreen.petDisplay = { 1 }
        let idleSeconds = Flag<TimeInterval>(0)
        pet.setIdleMinutes(1)
        pet.idle.secondsSinceInput = { idleSeconds.value }
        pet.showPet()
        #expect(!pet.petWindow.isVisible)

        idleSeconds.value = 60
        pet.idle.check()  // asleep over the video: watcher stops, pet stays away
        #expect(!pet.fullScreen.isRunning && !pet.petWindow.isVisible)

        covered.value = false   // the user left full screen (keyboard: seen at the next idle poll)
        idleSeconds.value = 0
        pet.idle.check()
        #expect(pet.petWindow.isVisible)
    }

    // MARK: Helpers

    private func makePet(_ suite: String) -> PetController { makePetWithDefaults(suite).0 }

    private func makePetWithDefaults(_ suite: String) -> (PetController, UserDefaults) {
        let name = "com.kairo.tests.fullscreen.\(suite)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let pet = PetController(library: .load(from: nil), defaults: defaults, atlasDescriptor: nil)
        pet.sound.isMuted = true
        return (pet, defaults)
    }

    private func stop(_ pet: PetController) {
        pet.fullScreen.stop()
        pet.idle.stop()
        pet.animator.stop()
        pet.petWindow.setHoverTracking(false)
        pet.bubbleWindow.orderOut(nil)
        pet.pomodoroWindow.orderOut(nil)
        pet.petWindow.orderOut(nil)
    }
}

@MainActor private final class Flag<T> {
    var value: T
    init(_ value: T) { self.value = value }
}
