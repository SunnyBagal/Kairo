import AppKit
import Darwin
import Foundation
import Testing
@testable import KairoApp

/// The pet must follow the user to every desktop Space, also after another app was full screen.
/// The tests ask the window server which Spaces a window is really on, because `collectionBehavior` keeps saying
/// `.canJoinAllSpaces` when the window is stuck. They need two or more desktops; no Space is switched.
@Suite(.serialized, .enabled(if: WindowSpaces.desktopCount >= 2, "needs two or more desktop Spaces"))
@MainActor struct AllSpacesTests {
    @Test func petIsOnEverySpaceAgainAfterFullScreenEnds() async throws {
        let pet = makePet("cover")
        defer { stop(pet) }
        var covered = false
        pet.fullScreen.probe = { _ in covered }
        pet.fullScreen.petDisplay = { 1 }
        pet.showPet()
        try await settle()
        let all = WindowSpaces.of(pet.petWindow)
        #expect(all.count >= 2)

        covered = true
        pet.fullScreen.check()
        let here = try #require(WindowSpaces.current(of: pet.petWindow))
        try await WindowSpaces.pin(pet.petWindow, to: here)  // what macOS does around a full-screen Space
        #expect(WindowSpaces.of(pet.petWindow).count == 1)

        covered = false
        pet.fullScreen.check()
        // Other suites share the main thread, so wait for the result instead of a fixed time.
        let start = Date()
        while WindowSpaces.of(pet.petWindow) != all, Date().timeIntervalSince(start) < 8 {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(pet.petWindow.isVisible)
        #expect(WindowSpaces.of(pet.petWindow) == all)
    }

    @Test func aPetLeftBehindOnAnotherSpaceComesBackOnTheNextSpaceChange() async throws {
        let pet = makePet("stranded")
        defer { stop(pet) }
        pet.fullScreen.probe = { _ in false }
        pet.fullScreen.petDisplay = { 1 }
        pet.showPet()
        try await settle()
        let all = WindowSpaces.of(pet.petWindow)
        let behavior = pet.petWindow.collectionBehavior
        // Leave it on a Space that is not the current one.
        let other = try #require(all.first { $0 != WindowSpaces.current(of: pet.petWindow) })
        try await WindowSpaces.pin(pet.petWindow, to: other)
        #expect(!pet.petWindow.isOnActiveSpace)

        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        try await settle()
        #expect(WindowSpaces.of(pet.petWindow) == all)
        #expect(pet.petWindow.isOnActiveSpace)
        #expect(pet.petWindow.collectionBehavior == behavior)
    }

    // MARK: Helpers

    /// Longer than the 0.5 s after which a shown pet rejoins all Spaces, so that cannot undo a `pin`.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(900)) }

    private func makePet(_ suite: String) -> PetController {
        _ = NSApplication.shared
        let name = "com.kairo.tests.allspaces.\(suite)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let pet = PetController(library: .load(from: nil), defaults: defaults, atlasDescriptor: nil)
        pet.sound.isMuted = true
        // Each display has its own Spaces: use the one with the most desktops.
        if let frame = WindowSpaces.busiestScreen?.visibleFrame {
            pet.petWindow.setFrameOrigin(NSPoint(x: frame.maxX - 168, y: frame.minY + 40))
        }
        return pet
    }

    private func stop(_ pet: PetController) {
        pet.fullScreen.stop()
        pet.idle.stop()
        pet.animator.stop()
        pet.petWindow.setHoverTracking(false)
        for window in pet.allSpacesWindows { window.orderOut(nil) }
    }
}

/// Real Space membership, from the window server (SkyLight SPI, tests only).
private enum WindowSpaces {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias CopyDisplays = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias RemoveWindows = @convention(c) (Int32, CFArray, CFArray) -> Void

    private static func sym<T>(_ name: String, as type: T.Type) -> T? {
        dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
            .flatMap { dlsym($0, name) }.map { unsafeBitCast($0, to: type) }
    }

    private static var connection: Int32 { sym("SLSMainConnectionID", as: MainConnection.self)?() ?? 0 }

    private static var displays: [[String: Any]] {
        sym("SLSCopyManagedDisplaySpaces", as: CopyDisplays.self)?(connection)?.takeRetainedValue() as? [[String: Any]] ?? []
    }

    private static func desktops(_ display: [String: Any]) -> Int {
        (display["Spaces"] as? [[String: Any]] ?? []).filter { $0["type"] as? Int == 0 }.count
    }

    /// Desktops on the display that has the most of them.
    static var desktopCount: Int { displays.map(desktops).max() ?? 0 }

    /// nil when all displays share their Spaces (then any screen will do).
    @MainActor static var busiestScreen: NSScreen? {
        let id = displays.max { desktops($0) < desktops($1) }?["Display Identifier"] as? String
        return NSScreen.screens.first { screen in
            FullScreenCoverWatcher.displayID(of: screen)
                .flatMap { CGDisplayCreateUUIDFromDisplayID($0)?.takeRetainedValue() }
                .flatMap { CFUUIDCreateString(nil, $0) as String? } == id
        }
    }

    @MainActor static func of(_ window: NSWindow) -> [Int] {
        let spaces = sym("SLSCopySpacesForWindows", as: CopySpaces.self)?(connection, 7, [window.windowNumber] as CFArray)
        return (spaces?.takeRetainedValue() as? [Int] ?? []).sorted()
    }

    @MainActor static func current(of window: NSWindow) -> Int? {
        let mine = of(window)
        return displays.compactMap { ($0["Current Space"] as? [String: Any])?["id64"] as? Int }.first { mine.contains($0) }
    }

    @MainActor static func pin(_ window: NSWindow, to space: Int) async throws {
        sym("SLSRemoveWindowsFromSpaces", as: RemoveWindows.self)?(
            connection, [window.windowNumber] as CFArray, of(window).filter { $0 != space } as CFArray)
        try await Task.sleep(for: .milliseconds(200))
    }
}
