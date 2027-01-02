#if !canImport(Darwin)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(Windows)
import WinSDK
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// One HTTP request to a server on this computer, for the site's container on Windows (#569).
///
/// `URLSession` does not do there. In a test that opened a site again and again, a request to the
/// container had no end, not even at its time limit, and no thread was waiting for it. So a site did not
/// open, or its window did not close. Here one thread has the connection, and it looks at the clock.
package enum LocalHTTP {
    package struct Response: Sendable {
        package let status: Int
        /// The names are in lower case.
        package let headers: [String: String]
        package let body: Data
    }

    package enum Failure: Error, Equatable {
        /// The address isn't one of this computer.
        case notLocal
        case notConnected
        /// The server closed the connection before the end of its answer.
        case cutOff
        case timedOut
    }

    /// Whether `url` is an address of this computer that this client can use.
    package static func canReach(_ url: URL?) -> Bool {
        url?.scheme == "http" && url?.host() == "127.0.0.1" && url?.port != nil
    }

    /// Sends a request, and gives its answer.
    ///
    /// - Parameters:
    ///   - request: The request. Its `timeoutInterval` is for all of it.
    ///   - isComplete: Whether what came of the body is enough. A stream of events has no end of its own.
    package static func answer(
        to request: URLRequest, until isComplete: @escaping @Sendable (Response) -> Bool = { _ in false }
    ) async throws -> Response {
        guard let url = request.url, canReach(url), let port = url.port else { throw Failure.notLocal }
        let message = text(of: request, to: url)
        let limit = ContinuousClock.now + .seconds(request.timeoutInterval)
        let cancelled = Flag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Thread.detachNewThread {
                    continuation.resume(with: Result {
                        let connection = try Connection(port: UInt16(port), until: limit, cancelled)
                        try connection.write(message)
                        return try readAnswer(from: connection, until: isComplete)
                    })
                }
            }
        } onCancel: {
            cancelled.set()
        }
    }

    // MARK: The messages

    /// HTTP/1.0, so that the answer comes in one piece and ends with the connection.
    static func text(of request: URLRequest, to url: URL) -> Data {
        let path = url.path(percentEncoded: true)
        let target = (path.isEmpty ? "/" : path) + (url.query(percentEncoded: true).map { "?\($0)" } ?? "")
        let body = request.httpBody
        var lines = ["\(request.httpMethod ?? "GET") \(target) HTTP/1.0", "Host: 127.0.0.1:\(url.port ?? 80)", "Connection: close"]
        if request.value(forHTTPHeaderField: "Accept") == nil { lines.append("Accept: */*") }
        for (name, value) in (request.allHTTPHeaderFields ?? [:]).sorted(by: { $0.key < $1.key }) {
            lines.append("\(name): \(value)")
        }
        if let body { lines.append("Content-Length: \(body.count)") }
        return Data((lines + ["", ""]).joined(separator: "\r\n").utf8) + (body ?? Data())
    }

    private static func readAnswer(from connection: Connection, until isComplete: (Response) -> Bool) throws -> Response {
        var bytes = Data()
        var head: (status: Int, headers: [String: String], end: Int)?
        while true {
            let part = try connection.read()
            if let part { bytes.append(part) }
            if head == nil { head = Self.head(of: bytes) }
            guard let head else {
                guard part != nil else { throw Failure.cutOff }
                continue
            }
            let answer = Response(status: head.status, headers: head.headers, body: Data(bytes.dropFirst(head.end)))
            let length = head.headers["content-length"].flatMap(Int.init)
            if let length, answer.body.count >= length || head.status == 204 { return answer }
            guard part != nil else {
                if let length, answer.body.count < length { throw Failure.cutOff }
                return answer
            }
            if isComplete(answer) { return answer }
        }
    }

    static func head(of bytes: Data) -> (status: Int, headers: [String: String], end: Int)? {
        guard let end = bytes.firstRange(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: bytes[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let status = lines[0].split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            headers[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        return (status, headers, end.upperBound - bytes.startIndex)
    }

    // MARK: The connection

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }

    /// A connection that waits at most 100 ms at a time, and then looks at the clock and at the task.
    private final class Connection {
        #if os(Windows)
        private let handle: SOCKET
        #else
        private let handle: CInt
        #endif
        private let limit: ContinuousClock.Instant
        private let cancelled: Flag

        init(port: UInt16, until limit: ContinuousClock.Instant, _ cancelled: Flag) throws {
            (self.limit, self.cancelled) = (limit, cancelled)
            #if os(Windows)
            _ = Self.startsSockets
            handle = socket(AF_INET, SOCK_STREAM, 0)
            guard handle != INVALID_SOCKET else { throw Failure.notConnected }
            var on: u_long = 1
            ioctlsocket(handle, FIONBIO, &on)
            #else
            handle = socket(AF_INET, CInt(SOCK_STREAM.rawValue), 0)
            guard handle >= 0 else { throw Failure.notConnected }
            _ = fcntl(handle, F_SETFL, fcntl(handle, F_GETFL) | O_NONBLOCK)
            #endif
            var address = sockaddr_in()
            address.sin_family = .init(AF_INET)
            address.sin_port = port.bigEndian
            guard inet_pton(AF_INET, "127.0.0.1", &address.sin_addr) == 1 else { throw Failure.notConnected }
            let began = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(handle, $0, .init(MemoryLayout<sockaddr_in>.size)) }
            }
            guard began != 0 else { return }
            guard Self.mustWait else { throw Failure.notConnected }
            // Windows tries a port with no server three times, for two seconds.
            try wait(for: Self.canWrite, until: min(limit, .now + .milliseconds(500)))
            var problem: CInt = 0
            var size = Self.Length(MemoryLayout<CInt>.size)
            let isRead = withUnsafeMutableBytes(of: &problem) { bytes in
                #if os(Windows)
                getsockopt(handle, SOL_SOCKET, SO_ERROR, bytes.bindMemory(to: CChar.self).baseAddress, &size)
                #else
                getsockopt(handle, SOL_SOCKET, SO_ERROR, bytes.baseAddress, &size)
                #endif
            }
            guard isRead == 0, problem == 0 else { throw Failure.notConnected }
        }

        deinit {
            #if os(Windows)
            closesocket(handle)
            #else
            close(handle)
            #endif
        }

        func write(_ data: Data) throws {
            var rest = data[...]
            while !rest.isEmpty {
                let sent = rest.withUnsafeBytes { bytes in
                    #if os(Windows)
                    Int(send(handle, bytes.bindMemory(to: CChar.self).baseAddress, CInt(min(bytes.count, 1 << 20)), 0))
                    #else
                    send(handle, bytes.baseAddress, bytes.count, CInt(MSG_NOSIGNAL))
                    #endif
                }
                if sent > 0 {
                    rest = rest.dropFirst(sent)
                } else {
                    guard Self.mustWait else { throw Failure.cutOff }
                    try wait(for: Self.canWrite, until: limit)
                }
            }
        }

        /// The next bytes, or `nil` at the end of the connection.
        func read() throws -> Data? {
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while true {
                let count = buffer.withUnsafeMutableBytes { bytes in
                    #if os(Windows)
                    Int(recv(handle, bytes.bindMemory(to: CChar.self).baseAddress, CInt(bytes.count), 0))
                    #else
                    recv(handle, bytes.baseAddress, bytes.count, 0)
                    #endif
                }
                if count > 0 { return Data(buffer[..<count]) }
                if count == 0 { return nil }
                guard Self.mustWait else { throw Failure.cutOff }
                try wait(for: Self.canRead, until: limit)
            }
        }

        private func wait(for events: CShort, until limit: ContinuousClock.Instant) throws {
            while true {
                if cancelled.isSet { throw CancellationError() }
                guard ContinuousClock.now < limit else { throw Failure.timedOut }
                #if os(Windows)
                var state = WSAPOLLFD(fd: handle, events: events, revents: 0)
                let count = WSAPoll(&state, 1, 100)
                #else
                var state = pollfd(fd: handle, events: events, revents: 0)
                let count = poll(&state, 1, 100)
                #endif
                // Also for a connection that failed: the next call says so.
                if count > 0 { return }
            }
        }

        #if os(Windows)
        private typealias Length = CInt
        private static let (canRead, canWrite) = (CShort(POLLRDNORM), CShort(POLLWRNORM))
        private static var mustWait: Bool { WSAGetLastError() == WSAEWOULDBLOCK }
        private static let startsSockets: Bool = {
            var data = WSADATA()
            return WSAStartup(0x0202, &data) == 0
        }()
        #else
        private typealias Length = socklen_t
        private static let (canRead, canWrite) = (CShort(POLLIN), CShort(POLLOUT))
        private static var mustWait: Bool { [EAGAIN, EINPROGRESS, EINTR].contains(errno) }
        #endif
    }
}
#endif
