// Keeps Kairo's windows on every desktop Space.
import AppKit
import QuartzCore

extension NSWindow {
    /// Asks the window server again to put this window on all Spaces.
    ///
    /// Seen on macOS 27.2: a `.canJoinAllSpaces` window that is ordered out for another app's full-screen Space
    /// and ordered back in afterwards can end up on one Space only, while `collectionBehavior` still says
    /// `.canJoinAllSpaces`. Ordering it in again or setting the same value does nothing, and AppKit merges a plain
    /// clear-and-set into no change. The flush sends the cleared value first, so the second one takes effect.
    /// Call it on a settled window: right after an order-out or order-in the window server can ignore it.
    func rejoinAllSpaces() {
        let behavior = collectionBehavior
        guard behavior.contains(.canJoinAllSpaces), windowNumber > 0 else { return }
        collectionBehavior = behavior.subtracting(.canJoinAllSpaces)
        CATransaction.flush()
        collectionBehavior = behavior
    }
}
