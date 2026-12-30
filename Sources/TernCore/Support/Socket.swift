import Foundation

/// Connections between programs on this Mac.
package enum Socket {
    package struct Failure: LocalizedError {
        package let errorDescription: String?
        init(_ what: String) { errorDescription = "\(what): \(String(cString: strerror(errno)))" }
    }

    /// Where to listen: a file that only this user can open, or a port that only this Mac can reach.
    package enum Place: Sendable {
        case file(String)
        case port(UInt16)
    }

    package static func connect(to path: String) throws -> Channel {
        let file = try make(AF_UNIX)
        guard withAddress(of: path, { Darwin.connect(file, $0, $1) }) == 0 else {
            defer { Darwin.close(file) }
            throw Failure("connect")
        }
        return Channel(file: file)
    }

    package struct Listener: Sendable {
        /// Everyone who connects, until nobody goes through them any more. Waiting costs nothing.
        package let visitors: AsyncStream<Channel>
        /// The port, which macOS picks if it was given as 0.
        package let port: UInt16
    }

    package static func listen(at place: Place) throws -> Listener {
        let door: Int32, bound: Int32
        switch place {
        case .file(let path):
            door = try make(AF_UNIX)
            unlink(path)
            // Nobody can connect before `listen`, so there is no moment in which others could.
            bound = withAddress(of: path) { bind(door, $0, $1) } == 0 ? chmod(path, 0o600) : -1
        case .port(let port):
            door = try make(AF_INET)
            var yes: Int32 = 1
            setsockopt(door, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
            bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(door, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
        guard bound == 0, Darwin.listen(door, 64) == 0 else {
            defer { Darwin.close(door) }
            throw Failure("listen")
        }
        _ = fcntl(door, F_SETFL, O_NONBLOCK)
        let visitors = AsyncStream { stream in
            let source = DispatchSource.makeReadSource(fileDescriptor: door, queue: .global())
            source.setEventHandler {
                while case let file = accept(door, nil, nil), file >= 0 {
                    _ = fcntl(file, F_SETFD, FD_CLOEXEC)
                    stream.yield(Channel(file: file))
                }
            }
            source.setCancelHandler {
                Darwin.close(door)
                if case .file(let path) = place { unlink(path) }
            }
            stream.onTermination = { _ in source.cancel() }
            source.activate()
        }
        return Listener(visitors: visitors, port: port(of: door))
    }

    private static func port(of door: Int32) -> UInt16 {
        var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(door, $0, &size) } }
        return UInt16(bigEndian: address.sin_port)
    }

    private static func make(_ family: Int32) throws -> Int32 {
        let file = socket(family, SOCK_STREAM, 0)
        guard file >= 0 else { throw Failure("socket") }
        _ = fcntl(file, F_SETFD, FD_CLOEXEC)
        return file
    }

    private static func withAddress(of path: String, _ use: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            errno = ENAMETOOLONG
            return -1
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { use($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
}
