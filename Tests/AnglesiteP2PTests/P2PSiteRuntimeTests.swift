import AnglesiteCore
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteP2P

/// The session of an iPhone or iPad through the Mac (#1208 P4, #1432).
@Suite("P2PSiteRuntime", .timeLimit(.minutes(1)))
struct P2PSiteRuntimeTests {
    /// Hands out one result for each attempt.
    private actor FakeConnector: MacConnecting {
        private var results: [Result<any P2PConnection, any Error>]
        init(_ results: [Result<any P2PConnection, any Error>]) { self.results = results }
        func connect(siteID: String, onAnswer: @escaping @Sendable () async -> Void) async throws -> any P2PConnection {
            await onAnswer()
            return try results.removeFirst().get()
        }
    }

    /// Collects states until one matches.
    private func states(
        _ stream: AsyncStream<SiteRuntimeState>, until isLast: (SiteRuntimeState) -> Bool
    ) async -> [SiteRuntimeState] {
        var states: [SiteRuntimeState] = []
        for await state in stream {
            states.append(state)
            if isLast(state) { break }
        }
        return states
    }

    private func isFailed(_ state: SiteRuntimeState) -> Bool {
        if case .failed = state { true } else { false }
    }

    private static let ready = SiteRuntimeState.ready(
        siteID: "SITE-1", url: URL(string: "anglesite-p2p://site-1/")!)

    @Test("connects, shows the preview over the connection, and can publish")
    func session() async throws {
        let pair = InProcessP2PPair.make()
        let runtime = P2PSiteRuntime(connector: FakeConnector([.success(pair.a)]))
        let seen = runtime.observe()
        await runtime.start(siteID: "SITE-1", siteDirectory: URL(fileURLWithPath: "/"))
        #expect(await states(seen) { $0 == Self.ready } == [.idle, .starting(siteID: "SITE-1"), Self.ready])

        let server = FetchBridgeServer(connection: pair.b, executor: EchoExecutor())
        let serving = Task { await server.run() }
        defer { serving.cancel() }
        let answer = try await #require(await runtime.remotePreview).load(
            method: "GET", path: "/blog/?draft=1", headers: [:], body: nil)
        var body = Data()
        for try await data in answer.body { body += data }
        #expect(answer.status == 200)
        #expect(String(decoding: body, as: UTF8.self) == "GET /blog/?draft=1")
        #expect(await runtime.remotePublisher != nil)
    }

    private struct EchoExecutor: HTTPExecutor {
        func execute(_ request: BridgeRequestHead, body: Data?) async throws
            -> (head: BridgeResponseHead, body: AsyncThrowingStream<Data, Error>) {
            let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
            continuation.yield(Data("\(request.method) \(request.path)".utf8))
            continuation.finish()
            return (BridgeResponseHead(status: 200, headers: [:]), stream)
        }
    }

    @Test("a lost connection ends the session, and a new start connects again")
    func reconnects() async throws {
        let (first, second) = (InProcessP2PPair.make(), InProcessP2PPair.make())
        let runtime = P2PSiteRuntime(connector: FakeConnector([.success(first.a), .success(second.a)]))
        await runtime.start(siteID: "SITE-1", siteDirectory: URL(fileURLWithPath: "/"))
        await first.b.close()
        await first.a.close()
        _ = await states(runtime.observe(), until: isFailed)
        #expect(await runtime.remotePublisher == nil)
        #expect(await runtime.remotePreview == nil)

        await runtime.start(siteID: "SITE-1", siteDirectory: URL(fileURLWithPath: "/"))
        #expect(await states(runtime.observe()) { $0 == Self.ready }.last == Self.ready)
    }

    @Test("the same failure twice is still a change that the screen sees")
    func failsTwice() async {
        let runtime = P2PSiteRuntime(connector: FakeConnector([
            .failure(MacConnectionError.noAnswer), .failure(MacConnectionError.noAnswer),
        ]))
        await runtime.start(siteID: "SITE-1", siteDirectory: URL(fileURLWithPath: "/"))
        let seen = runtime.observe()
        await runtime.start(siteID: "SITE-1", siteDirectory: URL(fileURLWithPath: "/"))
        var failures = 0
        _ = await states(seen) {
            if isFailed($0) { failures += 1 }
            return failures == 2
        }
    }

    @Test("Stop closes the connection")
    func stops() async {
        let pair = InProcessP2PPair.make()
        let runtime = P2PSiteRuntime(connector: FakeConnector([.success(pair.a)]))
        await runtime.start(siteID: "SITE-1", siteDirectory: URL(fileURLWithPath: "/"))
        await runtime.stop()
        #expect(await states(runtime.observe()) { _ in true } == [.idle])
        await #expect(throws: P2PConnectionError.closed) { try await pair.a.send(Data(), on: .control) }
    }
}
