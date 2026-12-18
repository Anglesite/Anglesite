import Testing
import Foundation
@testable import AnglesiteCore

/// A dedicated `URLProtocol` stub for these tests — same rationale as
/// `SafariMCPBridgeClientStubURLProtocol` (Task 2): a separate type/instance so this suite can
/// never race with `SafariMCPBridgeClientTests` (or any other suite's stub) when Swift Testing
/// runs suites concurrently. See `Tests/AnglesiteCoreTests/ACPHTTPTransportTests.swift:5-8`.
/// Request handling is shared with the other bridge suites in `MCPBridgeStub`.
final class SafariMCPBridgeDetectorStubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var queue: [MCPBridgeStub.Response] = []

    static func reset() { queue = [] }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let message = MCPBridgeStub.message(of: request)
        MCPBridgeStub.send(MCPBridgeStub.reply(to: request, message: message, queue: &Self.queue), for: request, on: self)
    }
    override func stopLoading() {}
}

@Suite(.serialized)
struct SafariMCPBridgeDetectorTests {
    /// Generous for the same reason as `SafariMCPBridgeClientTests.ciTimeout` (#2466): the stub
    /// answers at once, so the limit only has to outlast scheduler delay on a busy CI runner. The
    /// unreachable case still ends at once, because an empty queue answers HTTP 500 immediately.
    private let ciTimeout: TimeInterval = 30

    private func makeDetector() -> (SafariMCPBridgeDetector, URLSession) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SafariMCPBridgeDetectorStubURLProtocol.self]
        let session = URLSession(configuration: config)
        return (SafariMCPBridgeDetector(urlSession: session, logCenter: LogCenter()), session)
    }

    @Test("a reachable bridge reports .reachable with the server name") func reachable() async throws {
        SafariMCPBridgeDetectorStubURLProtocol.reset()
        SafariMCPBridgeDetectorStubURLProtocol.queue.append(MCPBridgeStub.initialize())
        let (detector, _) = makeDetector()
        let status = await detector.checkReachability(port: 8931, timeout: ciTimeout)
        #expect(status == SafariMCPBridgeStatus(state: .reachable(serverName: "Safari"), port: 8931))
    }

    @Test("an unreachable port reports .unreachable") func unreachable() async throws {
        SafariMCPBridgeDetectorStubURLProtocol.reset()  // empty queue -> 500 from every request
        let (detector, _) = makeDetector()
        let status = await detector.checkReachability(port: 8931, timeout: ciTimeout)
        #expect(status == SafariMCPBridgeStatus(state: .unreachable, port: 8931))
    }
}
