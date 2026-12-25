import AnglesiteCore
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteIOS

/// The publish screen's state on an iPhone or iPad (#1432).
@MainActor
@Suite("PublishSessionModel", .timeLimit(.minutes(1)))
struct PublishSessionModelTests {
    /// A Mac whose updates the test sends.
    private actor FakeMac: RemotePublishing {
        private(set) var requests: [Bool] = []
        private(set) var stops = 0
        private var updates: AsyncStream<RemotePublishUpdate>.Continuation?
        private let isReachable: Bool

        init(isReachable: Bool = true) { self.isReachable = isReachable }

        func publish(replacingEarlierVersion: Bool) async throws -> AsyncStream<RemotePublishUpdate> {
            guard isReachable else { throw CancellationError() }
            requests.append(replacingEarlierVersion)
            let (stream, continuation) = AsyncStream<RemotePublishUpdate>.makeStream()
            updates = continuation
            return stream
        }
        func stopPublishing() async { stops += 1 }
        func send(_ update: RemotePublishUpdate) { updates?.yield(update) }
        func disconnect() { updates?.finish() }
    }

    private static let address = URL(string: "https://example.com")!

    /// Starts a publish, and returns once the Mac has it.
    private func start(_ model: PublishSessionModel, on mac: FakeMac) async throws -> Task<Void, Never> {
        let before = await mac.requests.count
        let publish = Task { await model.publish() }
        try await waitUntil("the Mac got the request") { await mac.requests.count == before + 1 }
        return publish
    }

    @Test("shows the steps and the output, then the address")
    func publishes() async throws {
        let mac = FakeMac()
        let model = PublishSessionModel { mac }
        let publish = try await start(model, on: mac)
        #expect(model.phase == .running(step: nil))
        #expect(model.canStop)

        await mac.send(.step(phase: OperationProgress.deployBuilding.phase))
        await mac.send(.log(text: "built", isError: false))
        try await waitUntil("the line arrived") { model.log.map(\.text) == ["built"] }
        #expect(model.phase == .running(step: DeployPanelProgress.step(
            currentMilestonePhase: OperationProgress.deployBuilding.phase)))
        #expect(model.canStop)

        await mac.send(.step(phase: OperationProgress.deployDeploying.phase))
        try await waitUntil("the upload started") { !model.canStop }
        await mac.send(.finished(.published(address: Self.address)))
        await publish.value
        #expect(model.phase == .published(address: Self.address))
        #expect(!model.isBusy)
    }

    @Test("Stop waits for the Mac's answer, also when it came too late")
    func stops() async throws {
        let mac = FakeMac()
        let model = PublishSessionModel { mac }
        let publish = try await start(model, on: mac)
        await model.stop()
        #expect(model.phase == .stopping)
        #expect(await mac.stops == 1)

        // Still on its way to the check: the screen keeps saying that it stops.
        await mac.send(.step(phase: OperationProgress.deployPreflight.phase))
        await mac.send(.log(text: "checked", isError: false))
        try await waitUntil("the line arrived") { !model.log.isEmpty }
        #expect(model.phase == .stopping)

        await mac.send(.step(phase: OperationProgress.deployDeploying.phase))
        try await waitUntil("the upload started") { model.phase != .stopping }
        await mac.send(.finished(.published(address: Self.address)))
        await publish.value
        #expect(model.phase == .published(address: Self.address))
    }

    @Test("a Stop before the request went out still reaches the Mac")
    func stopsEarly() async throws {
        let mac = FakeMac()
        let (gate, open) = AsyncStream<Void>.makeStream()
        var asked = 0
        let model = PublishSessionModel {
            asked += 1
            // The publish waits for its publisher; the Stop finds a session without one.
            guard asked == 1 else { return nil }
            for await _ in gate { break }
            return mac
        }
        let publish = Task { await model.publish() }
        try await waitUntil("the publish has begun") { asked == 1 }
        await model.stop()
        #expect(await mac.stops == 0)
        open.yield()
        try await waitUntil("the Mac was told") { await mac.stops == 1 }
        await mac.send(.finished(.stopped))
        await publish.value
        #expect(model.phase == .stopped)
    }

    @Test("publishes over an earlier version only after the owner agreed")
    func needsAnswer() async throws {
        let mac = FakeMac()
        let model = PublishSessionModel { mac }
        await model.confirm()   // nothing was asked yet
        #expect(await mac.requests.isEmpty)

        let publish = try await start(model, on: mac)
        await mac.send(.finished(.needsAnswer(question: "Replace it?")))
        await publish.value
        #expect(model.phase == .needsAnswer(question: "Replace it?"))

        let agreed = Task { await model.confirm() }
        try await waitUntil("the Mac got the answer") { await mac.requests == [false, true] }
        await mac.send(.finished(.stopped))
        await agreed.value
        #expect(model.phase == .stopped)
    }

    @Test("a lost connection isn't shown as a failed publish")
    func connectionLost() async throws {
        let mac = FakeMac()
        let model = PublishSessionModel { mac }
        let publish = try await start(model, on: mac)
        await mac.disconnect()
        await publish.value
        #expect(model.phase == .connectionLost)
    }

    @Test("says that nothing was published when the Mac can't be reached")
    func unreachable() async {
        for model in [PublishSessionModel { nil }, PublishSessionModel { FakeMac(isReachable: false) }] {
            await model.publish()
            guard case .notPublished(_, let findings) = model.phase else {
                Issue.record("got \(model.phase)")
                continue
            }
            #expect(findings.isEmpty)
        }
    }
}
