import Testing
import Foundation
import Observation
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore

/// A runtime whose `start` holds until the test lets it finish, so a test controls exactly when
/// a dev-server command is "in flight". `start` emits nothing until released (keeping
/// `PreviewModel.devServerCommandInFlight` set), then emits `.ready`; `stop` emits `.idle`.
private actor GatedSiteRuntime: SiteRuntime {
    private(set) var startCalls = 0
    private(set) var startReturns = 0
    let mcpClient = MCPClient(supervisor: ProcessSupervisor(), logCenter: LogCenter())
    private let (stream, continuation) = AsyncStream<SiteRuntimeState>.makeStream()
    private var permits = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func start(siteID: String, siteDirectory: URL) async {
        startCalls += 1
        if permits > 0 {
            permits -= 1
        } else {
            await withCheckedContinuation { waiters.append($0) }
        }
        continuation.yield(.ready(siteID: siteID, url: URL(string: "http://127.0.0.1:1")!, workersDevURL: nil))
        startReturns += 1
    }

    func stop() async { continuation.yield(.idle) }
    func observe() -> AsyncStream<SiteRuntimeState> { stream }

    /// Lets the oldest waiting `start` finish, or the next one that arrives.
    func releaseStart() {
        if waiters.isEmpty {
            permits += 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Work that runs in the site's container, such as a publish.
@MainActor
@Observable
private final class ContainerWork {
    var isRunning = false
}

/// `PreviewModel.requestDevServerRestart()` (#2557): the restart the Typography settings ask for
/// after each saved change. Unlike Site ▸ Restart, a request during another command is kept, and
/// a burst of them costs at most one extra restart.
@Suite("PreviewModel restart requests")
@MainActor
struct PreviewModelRestartRequestTests {
    private func openReadyModel(_ runtime: GatedSiteRuntime) async throws -> PreviewModel {
        let model = PreviewModel(runtime: runtime)
        let root = URL(fileURLWithPath: "/tmp/preview-restart-request-\(UUID().uuidString)")
        model.open(site: CurrentSite(id: "restart-request-\(UUID().uuidString)", packageURL: root, sourceDirectory: root))
        await runtime.releaseStart()
        try await waitUntil("the opening boot to be ready") {
            model.readyURL != nil && !model.devServerCommandInFlight
        }
        return model
    }

    @Test("a burst of requests during a restart costs exactly one more restart")
    func burstCoalescesIntoOneRestart() async throws {
        let runtime = GatedSiteRuntime()
        let model = try await openReadyModel(runtime)

        model.requestDevServerRestart()
        try await waitUntil("the first restart to reach the runtime") { await runtime.startCalls == 2 }
        #expect(model.devServerCommandInFlight)

        for _ in 0..<4 { model.requestDevServerRestart() }
        #expect(model.devServerRestartPending)
        #expect(await runtime.startCalls == 2, "nothing starts while the first restart is in flight")

        await runtime.releaseStart()
        try await waitUntil("the owed restart to reach the runtime") { await runtime.startCalls == 3 }
        #expect(!model.devServerRestartPending)

        await runtime.releaseStart()
        try await waitUntil("every start to return and the model to settle") {
            await runtime.startReturns == 3 && !model.devServerCommandInFlight
        }
        #expect(await runtime.startCalls == 3)
        #expect(!model.devServerRestartPending)
        model.close()
    }

    @Test("a request with nothing in flight restarts right away")
    func requestWhileReadyRestartsNow() async throws {
        let runtime = GatedSiteRuntime()
        let model = try await openReadyModel(runtime)

        model.requestDevServerRestart()

        try await waitUntil("the restart to reach the runtime") { await runtime.startCalls == 2 }
        #expect(!model.devServerRestartPending)
        await runtime.releaseStart()
        try await waitUntil("the restart to settle") {
            await runtime.startReturns == 2 && !model.devServerCommandInFlight
        }
        model.close()
    }

    @Test("a request during a publish waits for its end, then restarts once")
    func requestWaitsForPublish() async throws {
        let runtime = GatedSiteRuntime()
        let model = try await openReadyModel(runtime)
        let work = ContainerWork()
        model.isContainerInUse = { work.isRunning }
        work.isRunning = true

        for _ in 0..<3 { model.requestDevServerRestart() }
        #expect(model.devServerRestartPending)
        #expect(!model.devServerCommandInFlight)
        #expect(await runtime.startCalls == 1, "only the opening boot ran")

        work.isRunning = false
        try await waitUntil("the owed restart to reach the runtime") { await runtime.startCalls == 2 }
        #expect(!model.devServerRestartPending)
        await runtime.releaseStart()
        try await waitUntil("the restart to settle") {
            await runtime.startReturns == 2 && !model.devServerCommandInFlight
        }
        #expect(await runtime.startCalls == 2)
        model.close()
    }

    @Test("Site ▸ Restart still ignores a press while a command is in flight")
    func menuRestartStillDropsWhileInFlight() async throws {
        let runtime = GatedSiteRuntime()
        let model = try await openReadyModel(runtime)

        model.restartDevServer()
        try await waitUntil("the restart to reach the runtime") { await runtime.startCalls == 2 }
        model.restartDevServer()
        #expect(!model.devServerRestartPending, "the menu command is not remembered")

        await runtime.releaseStart()
        try await waitUntil("the restart to settle") {
            await runtime.startReturns == 2 && !model.devServerCommandInFlight
        }
        #expect(await runtime.startCalls == 2)
        model.close()
    }

    @Test("no restart without a running preview: no site open, or stopped by the owner")
    func noRestartWhenNotRunning() async throws {
        let unopenedRuntime = GatedSiteRuntime()
        let unopened = PreviewModel(runtime: unopenedRuntime)
        unopened.requestDevServerRestart()
        #expect(!unopened.devServerRestartPending)
        #expect(await unopenedRuntime.startCalls == 0)

        let runtime = GatedSiteRuntime()
        let model = try await openReadyModel(runtime)
        model.stopDevServer()
        try await waitUntil("the stop to settle") {
            model.state == .idle && !model.devServerCommandInFlight
        }

        model.requestDevServerRestart()

        #expect(!model.devServerRestartPending)
        #expect(!model.devServerCommandInFlight)
        #expect(await runtime.startCalls == 1, "only the opening boot ran")
        model.close()
    }
}
