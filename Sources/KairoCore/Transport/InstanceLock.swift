import Darwin
import Foundation

/// v1.8: one Kairo per data folder. An exclusive `flock` on `<data>/kairo.lock`, held for the app's lifetime,
/// decides which launch owns the socket; probing the socket alone left a race where two launches both stayed up.
/// The kernel releases the lock when the process exits, so a crash never leaves a stale lock.
public final class InstanceLock: @unchecked Sendable {
    public let fd: Int32

    private init(fd: Int32) { self.fd = fd }

    /// nil if another process (or another open of the same file) holds the lock.
    public static func acquire(paths: PetPaths) -> InstanceLock? {
        let url = paths.root.appendingPathComponent("kairo.lock")
        let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
        return InstanceLock(fd: fd)
    }

    public func release() { flock(fd, LOCK_UN); close(fd) }

    deinit { close(fd) }
}
