import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum SocketError: Error, CustomStringConvertible {
    case pathTooLong, system(String, Int32), timeout, alreadyRunning, closed, tooLong, notOurSocket

    public var description: String {
        switch self {
        case .pathTooLong: return "socket path too long"
        case .system(let call, let code): return "\(call): \(String(cString: strerror(code)))"
        case .timeout: return "timeout"
        case .alreadyRunning: return "another AgentPet is already listening"
        case .closed: return "connection closed"
        case .tooLong: return "line too long"
        case .notOurSocket: return "socket path exists and is not our socket"
        }
    }
}

enum SockAddr {
    static func make(_ path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let cap = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < cap else { throw SocketError.pathTooLong }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return addr
    }

    static func connect(_ fd: Int32, _ addr: inout sockaddr_un) -> Int32 {
        withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }
}

private func noSigPipe(_ fd: Int32) {
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
}

private func ms(until deadline: Date) -> Int32 {
    Int32(max(0, min(Double(Int32.max), deadline.timeIntervalSinceNow * 1000)))
}

/// Writes all bytes, waiting with poll() until the deadline.
func writeAll(_ fd: Int32, _ data: Data, deadline: Date) throws {
    var offset = 0
    while offset < data.count {
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let r = poll(&pfd, 1, ms(until: deadline))
        if r == 0 { throw SocketError.timeout }
        if r < 0 { if errno == EINTR { continue }; throw SocketError.system("poll", errno) }
        let n = data.withUnsafeBytes { raw in
            Darwin.write(fd, raw.baseAddress!.advanced(by: offset), data.count - offset)
        }
        if n < 0 {
            if errno == EAGAIN || errno == EINTR { continue }
            throw SocketError.system("write", errno)
        }
        offset += n
    }
}

/// Reads one "\n"-terminated line (without the newline), waiting with poll() until the deadline.
func readLine(_ fd: Int32, deadline: Date, maxBytes: Int = maxLineBytes) throws -> Data {
    var buf = Data()
    var chunk = [UInt8](repeating: 0, count: 4096)
    while true {
        if let nl = buf.firstIndex(of: 0x0A) {
            guard nl - buf.startIndex <= maxBytes else { throw SocketError.tooLong }
            return buf[buf.startIndex..<nl]
        }
        if buf.count > maxBytes { throw SocketError.tooLong }
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let r = poll(&pfd, 1, ms(until: deadline))
        if r == 0 { throw SocketError.timeout }
        if r < 0 { if errno == EINTR { continue }; throw SocketError.system("poll", errno) }
        let n = Darwin.read(fd, &chunk, chunk.count)
        if n < 0 {
            if errno == EAGAIN || errno == EINTR { continue }
            throw SocketError.system("read", errno)
        }
        if n == 0 { throw SocketError.closed }  // unterminated frames are rejected
        buf.append(contentsOf: chunk[0..<n])
    }
}

public enum PetClient {
    /// One request, one response. Connect timeout 500 ms, whole exchange bounded by `total`.
    public static func send(_ request: WireRequest, socketPath: String,
                            connectTimeout: TimeInterval = 0.5, total: TimeInterval = 1.0) throws -> WireAck {
        let deadline = Date().addingTimeInterval(total)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.system("socket", errno) }
        defer { close(fd) }
        noSigPipe(fd)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        var addr = try SockAddr.make(socketPath)
        if SockAddr.connect(fd, &addr) != 0 {
            guard errno == EINPROGRESS || errno == EAGAIN else { throw SocketError.system("connect", errno) }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let r = poll(&pfd, 1, Int32(connectTimeout * 1000))
            if r == 0 { throw SocketError.timeout }
            var err: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
            if r < 0 || err != 0 { throw SocketError.system("connect", err != 0 ? err : errno) }
        }
        try writeAll(fd, try PetJSON.line(request), deadline: deadline)
        let line = try readLine(fd, deadline: deadline, maxBytes: maxAckBytes)
        return try PetJSON.decoder().decode(WireAck.self, from: line)
    }
}

/// Unix domain socket server. One request line per connection, one response line, then close.
public final class PetServer: @unchecked Sendable {
    public typealias Handler = @Sendable (WireRequest) async -> WireAck

    public let path: String
    private let handler: Handler
    private var fd: Int32 = -1
    private let lock = NSLock()
    private var stopped = false

    public init(path: String, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    public func start() throws {
        // A live server already owns the path: do not steal it.
        var st = stat()
        if lstat(path, &st) == 0 {
            // Only ever remove a stale socket we own. Never a regular file, link, or someone else's socket.
            guard (st.st_mode & S_IFMT) == S_IFSOCK, st.st_uid == getuid() else { throw SocketError.notOurSocket }
            if (try? PetClient.send(WireRequest(op: .ping), socketPath: path, connectTimeout: 0.3, total: 0.6)) != nil {
                throw SocketError.alreadyRunning
            }
            unlink(path)
        }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { throw SocketError.system("socket", errno) }
        noSigPipe(s)
        var addr = try SockAddr.make(path)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else { let e = errno; close(s); throw SocketError.system("bind", e) }
        chmod(path, 0o600)
        guard listen(s, SOMAXCONN) == 0 else { let e = errno; close(s); throw SocketError.system("listen", e) }
        lock.lock(); fd = s; lock.unlock()

        let t = Thread { [weak self] in self?.acceptLoop(s) }
        t.name = "AgentPet.socket"
        t.start()
    }

    public func stop() {
        lock.lock()
        stopped = true
        let s = fd
        fd = -1
        lock.unlock()
        if s >= 0 {
            shutdown(s, SHUT_RDWR)
            close(s)
            unlink(path)
        }
    }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    private func acceptLoop(_ s: Int32) {
        while !isStopped {
            let c = accept(s, nil, nil)
            if c < 0 {
                if errno == EINTR { continue }
                return
            }
            noSigPipe(c)
            _ = fcntl(c, F_SETFL, fcntl(c, F_GETFL) | O_NONBLOCK)
            let handler = self.handler
            Task.detached {
                defer { close(c) }
                let response: WireAck
                do {
                    let line = try readLine(c, deadline: Date().addingTimeInterval(2))
                    if let req = try? PetJSON.decoder().decode(WireRequest.self, from: line) {
                        response = req.v == petProtocolVersion ? await handler(req) : .failure("unsupported version \(req.v)")
                    } else {
                        response = .failure("bad request")
                    }
                } catch SocketError.tooLong {
                    response = .failure("too long")
                } catch {
                    return
                }
                if let out = try? PetJSON.line(response) {
                    try? writeAll(c, out, deadline: Date().addingTimeInterval(2))
                }
            }
        }
    }
}
