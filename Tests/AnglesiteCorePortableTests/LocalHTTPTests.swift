#if canImport(Glibc)
import Foundation
import FoundationNetworking
import Glibc
import Synchronization
import Testing
@testable import AnglesiteCore

/// The HTTP client for the site's container on Windows, which the Linux tests can use too (#569).
@Suite("HTTP requests within this computer")
struct LocalHTTPTests {
    /// A server that takes one request and sends its answer in parts. Without `closes`, the connection stays
    /// open until the test ends.
    private final class Server: Sendable {
        let url: URL
        let request = Mutex("")
        private let listener: CInt
        private let accepted = Mutex<CInt?>(nil)

        init(_ parts: [String], closes: Bool = true) throws {
            let listener = socket(AF_INET, CInt(SOCK_STREAM.rawValue), 0)
            self.listener = listener
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let isBound = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(listener, $0, size) == 0 && listen(listener, 1) == 0 && getsockname(listener, $0, &size) == 0
                }
            }
            try #require(isBound)
            url = URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/mcp?a=b%20c")!
            Thread.detachNewThread { [self] in
                let connection = accept(listener, nil, nil)
                accepted.withLock { $0 = connection }
                var buffer = [UInt8](repeating: 0, count: 4096)
                let count = max(0, recv(connection, &buffer, buffer.count, 0))
                request.withLock { $0 = String(decoding: buffer[..<count], as: UTF8.self) }
                for part in parts { _ = send(connection, part, part.utf8.count, CInt(MSG_NOSIGNAL)) }
                if closes { shutdown(connection, CInt(SHUT_RDWR)) }
            }
        }

        deinit {
            accepted.withLock { if let connection = $0 { _ = close(connection) } }
            close(listener)
        }
    }

    @Test("a request has its headers and body, and the answer comes in parts")
    func answer() async throws {
        let server = try Server(["HTTP/1.1 200 OK\r\nContent-Type: text/", "html\r\n\r\n<h1>", "Hello</h1>"])
        var request = URLRequest(url: server.url)
        request.httpMethod = "POST"
        request.setValue("one", forHTTPHeaderField: "X-Name")
        request.httpBody = Data("body".utf8)
        let answer = try await LocalHTTP.answer(to: request)
        #expect(answer.status == 200)
        #expect(answer.headers == ["content-type": "text/html"])
        #expect(String(decoding: answer.body, as: UTF8.self) == "<h1>Hello</h1>")
        let sent = server.request.withLock { $0 }
        #expect(sent.hasPrefix("POST /mcp?a=b%20c HTTP/1.0\r\nHost: 127.0.0.1:"))
        #expect(sent.contains("\r\nX-Name: one\r\n"))
        #expect(sent.hasSuffix("Content-Length: 4\r\n\r\nbody"))
    }

    @Test("a connection that stays open ends at the length, at a whole event, and at the time limit")
    func open() async throws {
        let known = try Server(["HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nab"], closes: false)
        #expect(try await LocalHTTP.answer(to: URLRequest(url: known.url)).body == Data("ab".utf8))

        let silent = try Server(["HTTP/1.1 200 OK\r\n\r\n"], closes: false)
        var request = URLRequest(url: silent.url)
        request.timeoutInterval = 0.3
        await #expect(throws: LocalHTTP.Failure.timedOut) { try await LocalHTTP.answer(to: request) }
    }

    @Test("a cancelled request ends, and nothing at the address is a failure", .timeLimit(.minutes(1)))
    func ends() async throws {
        let silent = try Server([], closes: false)
        let url = silent.url
        let task = Task { try await LocalHTTP.answer(to: URLRequest(url: url)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }

        let cut = try Server(["HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nab"])
        await #expect(throws: LocalHTTP.Failure.cutOff) { try await LocalHTTP.answer(to: URLRequest(url: cut.url)) }
        // Nobody can use port 1 without rights that tests don't have.
        await #expect(throws: LocalHTTP.Failure.notConnected) {
            try await LocalHTTP.answer(to: URLRequest(url: URL(string: "http://127.0.0.1:1/")!))
        }
        await #expect(throws: LocalHTTP.Failure.notLocal) {
            try await LocalHTTP.answer(to: URLRequest(url: URL(string: "http://example.com:80/")!))
        }
    }

    @Test("the client of the container gets its answer from an open stream of events, and from JSON")
    func messages() async throws {
        let json = #"{"jsonrpc":"2.0","id":1,"result":{"text":"a\#u{2028}b\#u{2029}c\#u{85}d"}}"#
        for server in [
            try Server(["HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n: hi\n\nevent: message\ndata: \(json)", "\n\n"], closes: false),
            try Server(["HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\nevent: message\r\ndata: \(json)\r\n\r\n"], closes: false),
            try Server(["HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n\(json)"]),
        ] {
            let transport = HTTPTransport(endpoint: server.url)
            try await transport.sendWithinThisPC(URLRequest(url: server.url))
            await transport.close()
            let answers = await transport.inbound().reduce(into: []) { $0.append($1) }
            #expect(answers == [JSONValue.from(try JSONSerialization.jsonObject(with: Data(json.utf8)))])
        }
        let old = try Server(["HTTP/1.1 400 Bad Request\r\n\r\n{\"error\":{\"message\":\"No session\"}}"])
        await #expect(throws: HTTPTransport.HTTPError.staleSidecarProtocol(detail: "No session")) {
            try await HTTPTransport(endpoint: old.url).sendWithinThisPC(URLRequest(url: old.url))
        }
    }
}
#endif
