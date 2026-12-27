#if canImport(Darwin)
import Darwin
import Foundation

extension E2EServer {
    /// A genuine failure while reserving a loopback port, as opposed to a missing prerequisite.
    /// Surfaced through the test's `throws` channel, so Swift Testing records it as an issue.
    public struct FreePortError: Error, CustomStringConvertible {
        /// The call that failed.
        public let description: String
    }

    /// A TCP port on 127.0.0.1 that nothing uses now, as the system picks it. Never pick a random
    /// one instead: an outgoing connection can hold it already.
    ///
    /// Something else can still take the port before the server does, so a test whose server exits
    /// at once should ask for another.
    public static func freePort() throws -> Int {
        // NB: do not interpolate `errno` into these messages. Reading `errno` links
        // `libswift_DarwinFoundation1.dylib` (the macOS-27 SDK vends it through that overlay), which
        // was absent on the macOS-15 CI runner — the whole test bundle then failed to `dlopen`. The bare
        // syscall name is enough; socket()/bind() failing here is vanishingly rare.
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw FreePortError(description: "socket() failed") }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindOK = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindOK == 0 else { throw FreePortError(description: "bind() failed") }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameOK = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        guard nameOK == 0 else { throw FreePortError(description: "getsockname() failed") }
        return Int(UInt16(bigEndian: addr.sin_port))
    }
}
#endif
