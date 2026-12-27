import AnglesiteCore
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteP2P

/// The device's end of a publish over the `control` channel (#1432).
@Suite("RemotePublishClient", .timeLimit(.minutes(1)))
struct RemotePublishClientTests {
    /// A client on `pair.a` whose heartbeat passes the Mac's messages on, as a session's does.
    private func makeClient(_ pair: InProcessP2PPair) -> RemotePublishClient {
        let client = RemotePublishClient(connection: pair.a)
        let heartbeat = ControlHeartbeat(
            connection: pair.a, interval: .seconds(60), missLimit: 100, onMiss: { _ in },
            onMessage: { await client.handle($0) })
        Task {
            await heartbeat.run()
            await client.connectionClosed()
        }
        return client
    }

    /// The next message that the Mac's end gets and that isn't part of the heartbeat.
    private func next(_ messages: inout AsyncStream<Data>.Iterator) async throws -> ControlMessage? {
        while let data = await messages.next() {
            let message = try JSONDecoder().decode(ControlMessage.self, from: data)
            if case .ping = message { continue }
            return message
        }
        return nil
    }

    private func send(_ message: ControlMessage, from end: InProcessP2PPair.End) async throws {
        try await end.send(try JSONEncoder().encode(message), on: .control)
    }

    @Test("asks, reports in order, and ends with the outcome")
    func publishes() async throws {
        let pair = InProcessP2PPair.make()
        let client = makeClient(pair)
        var received = pair.b.inbound(.control).makeAsyncIterator()

        let updates = try await client.publish(replacingEarlierVersion: true)
        guard case .deployRequest(let id, replacesEarlierVersion: true)? = try await next(&received) else {
            Issue.record("expected a publish request")
            return
        }
        await client.stopPublishing()
        #expect(try await next(&received) == .deployStop(id: id))

        let finished = RemotePublishUpdate.finished(.published(address: URL(string: "https://example.com")!))
        try await send(.deployEvent(id: "another publish", update: .step(phase: "building")), from: pair.b)
        try await send(.deployEvent(id: id, update: .log(text: "line", isError: false)), from: pair.b)
        try await send(.deployEvent(id: id, update: finished), from: pair.b)

        var all: [RemotePublishUpdate] = []
        for await update in updates { all.append(update) }
        #expect(all == [.log(text: "line", isError: false), finished])
    }

    @Test("a lost connection ends the updates without an outcome")
    func connectionLost() async throws {
        let pair = InProcessP2PPair.make()
        let client = makeClient(pair)
        let updates = try await client.publish(replacingEarlierVersion: false)
        await pair.b.close()
        var count = 0
        for await _ in updates { count += 1 }
        #expect(count == 0)
        await #expect(throws: P2PConnectionError.closed) {
            _ = try await client.publish(replacingEarlierVersion: false)
        }
    }
}
