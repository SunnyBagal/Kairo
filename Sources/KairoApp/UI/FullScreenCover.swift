// Owner: Bunny / UI lane (t2w). v0.2.1: hide the pet while another app is full screen on its display.
//
// Two cases, both checked by `systemProbe`:
//   1. Native full screen (YouTube in Safari/Chrome/Brave, QuickTime's green button): the app gets its own
//      full-screen Space. Dropping .fullScreenAuxiliary is NOT enough: tested on macOS 27.2, a non-activating
//      panel from an accessory app with .canJoinAllSpaces still shows in another app's full-screen Space. So
//      we ask the window server for the type of the display's current Space (4 = full screen). That call is
//      SkyLight SPI, looked up at run time with dlsym (the same call yabai and AltTab use); if it is missing,
//      this case says "not covered" and the pet simply stays visible, as before.
//   2. Non-native full screen (IINA/VLC with native full screen off, games, kiosk windows): no Space, just a
//      borderless window. Covered when the frontmost app (not Kairo) has an on-screen layer-0 window whose
//      bounds equal the display's bounds. A zoomed window below the menu bar does not count.
//
// Cost: case 1 is two cheap window-server calls; case 2 is one CGWindowListCopyWindowInfo (on-screen only,
// ~0.7 ms measured). A check runs right away on app activation, Space change and screen change
// (notifications, no timer), and every 2 s while the pet is shown and awake. No timer while it sleeps.
// Reads only Space type, window layer, bounds and owner PID: no Screen Recording permission.
import AppKit
import CoreGraphics
import Darwin

@MainActor
final class FullScreenCoverWatcher {
    static let pollInterval: TimeInterval = 2

    /// The display the pet is on, or nil if unknown.
    var petDisplay: () -> CGDirectDisplayID? = { nil }
    /// True when another app is full screen on that display. Injectable for tests.
    var probe: @MainActor (CGDirectDisplayID) -> Bool = { FullScreenCoverWatcher.systemProbe($0) }
    /// Called on every change of `isCovered`.
    var onChange: ((Bool) -> Void)?
    /// Called after every Space change, once the cover state is up to date.
    var onSpaceChange: (() -> Void)?

    private(set) var isCovered = false
    private var timer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    /// The 2 s poll (only for non-native full screen, which changes no Space and may not change the app).
    var isRunning: Bool { timer != nil }
    /// The instant checks on app, Space and screen changes.
    var isObserving: Bool { !observers.isEmpty }

    /// `observe`: listen for app, Space and screen changes (free, kept while the pet sleeps).
    /// `poll`: the 2 s timer (only while awake). Turning either on checks at once.
    func configure(observe: Bool, poll: Bool) {
        var started = false
        if observe, observers.isEmpty { addObservers(); started = true }
        if !observe { removeObservers() }
        if poll, timer == nil {
            let t = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() }
            }
            t.tolerance = 0.5
            RunLoop.main.add(t, forMode: .common)
            timer = t
            started = true
        }
        if !poll { timer?.invalidate(); timer = nil }
        if started { check() }
    }

    /// Stops everything.
    func stop() { configure(observe: false, poll: false) }

    /// Forgets a cover without checking (the user hid the pet; the next start checks again).
    func reset() {
        guard isCovered else { return }
        isCovered = false
        onChange?(false)
    }

    /// One check. Public for tests.
    func check() {
        let covered = petDisplay().map(probe) ?? false
        guard covered != isCovered else { return }
        isCovered = covered
        onChange?(covered)
    }

    private func addObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        observers.append((ws, ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                                             queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }))
        observers.append((ws, ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil,
                                             queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.check()
                self?.onSpaceChange?()
            }
        }))
        let nc = NotificationCenter.default
        observers.append((nc, nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                             queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }))
    }

    private func removeObservers() {
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
    }

    // MARK: The live checks

    static func systemProbe(_ display: CGDirectDisplayID) -> Bool {
        if SpaceProbe.shared.isFullScreenSpace(on: display) { return true }
        guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return false }
        let own = ProcessInfo.processInfo.processIdentifier
        guard front != own else { return false }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return covers(windows: list, screen: CGDisplayBounds(display), frontPID: front, ownPID: own)
    }

    /// Non-native rule over CGWindowListCopyWindowInfo entries (tests feed it fixtures).
    nonisolated static func covers(windows: [[String: Any]], screen: CGRect, frontPID: pid_t, ownPID: pid_t) -> Bool {
        guard frontPID != ownPID, !screen.isEmpty else { return false }
        return windows.contains { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == frontPID,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary) else { return false }
            if let alpha = w[kCGWindowAlpha as String] as? Double, alpha <= 0 { return false }
            return abs(bounds.minX - screen.minX) <= 1 && abs(bounds.minY - screen.minY) <= 1
                && abs(bounds.width - screen.width) <= 1 && abs(bounds.height - screen.height) <= 1
        }
    }

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}

/// The current Space's type on a display, through SkyLight SPI resolved at run time (nil-safe).
/// Space types: 0 user desktop, 4 full screen.
final class SpaceProbe: @unchecked Sendable {
    static let shared = SpaceProbe()
    static let fullScreenType: Int32 = 4

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CurrentSpace = @convention(c) (Int32, CFString) -> UInt64
    private typealias SpaceType = @convention(c) (Int32, UInt64) -> Int32

    private let connection: Int32?
    private let currentSpace: CurrentSpace?
    private let spaceType: SpaceType?

    private init() {
        let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        func sym(_ a: String, _ b: String) -> UnsafeMutableRawPointer? { h.flatMap { dlsym($0, a) ?? dlsym($0, b) } }
        let conn = sym("SLSMainConnectionID", "CGSMainConnectionID").map { unsafeBitCast($0, to: MainConnection.self) }
        connection = conn?()
        currentSpace = sym("SLSManagedDisplayGetCurrentSpace", "CGSManagedDisplayGetCurrentSpace")
            .map { unsafeBitCast($0, to: CurrentSpace.self) }
        spaceType = sym("SLSSpaceGetType", "CGSSpaceGetType").map { unsafeBitCast($0, to: SpaceType.self) }
    }

    var isAvailable: Bool { connection != nil && currentSpace != nil && spaceType != nil }

    func isFullScreenSpace(on display: CGDirectDisplayID) -> Bool {
        guard let connection, let currentSpace, let spaceType,
              let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue(),
              let uuidString = CFUUIDCreateString(nil, uuid) else { return false }
        var space = currentSpace(connection, uuidString)
        // With "Displays have separate Spaces" off, every display shares the "Main" managed display.
        if space == 0 { space = currentSpace(connection, "Main" as CFString) }
        return space != 0 && spaceType(connection, space) == Self.fullScreenType
    }
}
