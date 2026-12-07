import Darwin
import Foundation
import Testing

struct HardeningWorkspace {
    let url: URL

    init() throws {
        var template = Array("/tmp/agentpet-test.XXXXXX".utf8CString)
        let path = template.withUnsafeMutableBufferPointer { buffer in
            mkdtemp(buffer.baseAddress!).map { String(cString: $0) }
        }
        url = URL(fileURLWithPath: try #require(path), isDirectory: true)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }

    static var project: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url
    }

    static func cli() throws -> URL {
        let paths: [String?] = [
            ProcessInfo.processInfo.environment["AGENTPET_TEST_PET"],
            project.appendingPathComponent(".build/debug/pet").path,
            project.appendingPathComponent(".build/out/Products/Debug/pet").path,
        ]
        let path = try #require(paths.compactMap { $0 }.first {
            FileManager.default.isExecutableFile(atPath: $0)
        }, "Build the pet product for CLI testing, or set AGENTPET_TEST_PET to its absolute path.")
        return URL(fileURLWithPath: path)
    }
}

struct RawPetSocket {
    let path: String

    func exchange(_ bytes: Data) throws -> [String: Any] {
        let fd = try openAddress(bindOnly: false)
        defer { close(fd) }
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = send(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset, 0)
                if count < 0 && errno == EINTR { continue }
                // The server can reject an oversized request before all its bytes are sent.
                if count < 0 && [EPIPE, ECONNRESET, ENOTCONN].contains(errno) { break }
                guard count > 0 else { throw failure() }
                offset += count
            }
        }
        var reply = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while reply.count <= 65_536 {
            let length = recv(fd, &buffer, buffer.count, 0)
            if length < 0 && errno == EINTR { continue }
            guard length > 0 else { throw failure() }
            reply.append(contentsOf: buffer.prefix(length))
            if let end = reply.firstIndex(of: 10) {
                return try #require(JSONSerialization.jsonObject(with: reply[..<end]) as? [String: Any])
            }
        }
        throw POSIXError(.EMSGSIZE)
    }

    func leaveDeadListener() throws {
        let fd = try openAddress(bindOnly: true)
        defer { close(fd) }
        guard listen(fd, 8) == 0 else { throw failure() }
    }

    private func openAddress(bindOnly: Bool) throws -> Int32 {
        var address = sockaddr_un()
        let bytes = path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path),
              let offset = MemoryLayout<sockaddr_un>.offset(of: \.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        address.sun_family = sa_family_t(AF_UNIX)
        let size = socklen_t(offset + bytes.count)
        address.sun_len = UInt8(size)
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            bytes.withUnsafeBytes { destination.copyBytes(from: $0) }
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw failure() }
        do {
            var enabled: Int32 = 1
            var timeout = timeval(tv_sec: 2, tv_usec: 0)
            guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0,
                  setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
                  setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
                throw failure()
            }
            let result = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bindOnly ? bind(fd, $0, size) : connect(fd, $0, size)
                }
            }
            guard result == 0 else { throw failure() }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    private func failure() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
