// Lifecycle tests for `ShellModel` (#1968): open → start ordering, the
// stop-before-start gate on a site switch, and `stopCurrent`'s drain/idempotence contract —
// all against a recording fake `SiteRuntime`, so no podman, container image, or GTK is needed.
// Every wait is event-driven (a `for await` over the fake's event stream), never a timed sleep.
import Foundation
import Synchronization
import Testing
import AnglesiteCore
import AnglesiteSiteModel
@testable import AnglesiteShellCore

/// One lifecycle call the fake runtime received, tagged with the runtime it landed on so a
/// test can assert cross-runtime ordering (site A's stop before site B's start).
private enum RuntimeEvent: Equatable, Sendable {
    case start(runtime: Int, siteID: String, siteDirectory: URL)
    case stop(runtime: Int)
}

/// Serializes every fake runtime's events into one ordered stream. `@unchecked Sendable`
/// because the lock guards the only mutable state; the continuation itself is Sendable.
private final class RuntimeEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [RuntimeEvent] = []
    private var continuation: AsyncStream<RuntimeEvent>.Continuation?
    let stream: AsyncStream<RuntimeEvent>

    init() {
        var captured: AsyncStream<RuntimeEvent>.Continuation?
        stream = AsyncStream { captured = $0 }
        continuation = captured
    }

    func record(_ event: RuntimeEvent) {
        lock.withLock { recorded.append(event) }
        continuation?.yield(event)
    }

    var events: [RuntimeEvent] { lock.withLock { recorded } }
}

/// A `SiteRuntime` that only records what the shell asked of it. `stop()` can be held open
/// through `stopGate` so a test can observe what the shell does while a teardown is in flight.
private actor FakeSiteRuntime: SiteRuntime {
    let mcpClient = MCPClient(supervisor: ProcessSupervisor())
    private let id: Int
    private let log: RuntimeEventLog
    private let stateMachine = SiteRuntimeStateMachine()
    /// When set, `stop()` awaits this before recording — a controllable slow teardown.
    private let stopGate: Task<Void, Never>?

    init(id: Int, log: RuntimeEventLog, stopGate: Task<Void, Never>? = nil) {
        self.id = id
        self.log = log
        self.stopGate = stopGate
    }

    func start(siteID: String, siteDirectory: URL) async {
        log.record(.start(runtime: id, siteID: siteID, siteDirectory: siteDirectory))
        let gen = stateMachine.beginStarting(siteID: siteID)
        stateMachine.settle(gen: gen, to: .ready(siteID: siteID, url: URL(string: "http://127.0.0.1:4321")!))
    }

    func stop() async {
        await stopGate?.value
        log.record(.stop(runtime: id))
        stateMachine.settle(gen: stateMachine.beginAttempt(), to: .idle)
    }

    func observe() -> AsyncStream<SiteRuntimeState> {
        stateMachine.observe()
    }
}

/// A `SiteRuntime` whose `start` takes long unless it is cancelled, like a boot that is still
/// downloading its image. It records its start only when that ends, so the log's order shows
/// whether the shell waited for it.
private actor SlowStartRuntime: SiteRuntime {
    let mcpClient = MCPClient(supervisor: ProcessSupervisor())
    nonisolated let started: AsyncStream<Void>
    private let startedContinuation: AsyncStream<Void>.Continuation
    private let log: RuntimeEventLog
    private let stateMachine = SiteRuntimeStateMachine()
    private(set) var wasCancelled = false

    init(log: RuntimeEventLog) {
        self.log = log
        (started, startedContinuation) = AsyncStream<Void>.makeStream()
    }

    func start(siteID: String, siteDirectory: URL) async {
        startedContinuation.yield()
        // The bound only keeps a missing cancel from hanging the suite.
        try? await Task.sleep(for: .seconds(20)) // sleep-is-subject
        wasCancelled = Task.isCancelled
        log.record(.start(runtime: 0, siteID: siteID, siteDirectory: siteDirectory))
    }

    func stop() async { log.record(.stop(runtime: 0)) }

    func observe() -> AsyncStream<SiteRuntimeState> { stateMachine.observe() }
}

/// A `SiteRuntime` whose container doesn't start.
private actor FailingRuntime: SiteRuntime {
    let mcpClient = MCPClient(supervisor: ProcessSupervisor())
    private let stateMachine = SiteRuntimeStateMachine()

    func start(siteID: String, siteDirectory: URL) async {
        let gen = stateMachine.beginStarting(siteID: siteID)
        stateMachine.settle(gen: gen, to: .failed(siteID: siteID, message: "\(PreviewFailureText.localStartFailed): exit 125"))
    }

    func stop() async {}

    func observe() -> AsyncStream<SiteRuntimeState> { stateMachine.observe() }
}

/// Hands out `FakeSiteRuntime`s numbered in creation order, so event assertions can name
/// "the first runtime" and "the second runtime" without capturing the instances.
private final class RuntimeFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var created = 0
    let log = RuntimeEventLog()
    /// The gate applied to the *next* runtime's `stop()`; consumed on creation.
    private var pendingStopGate: Task<Void, Never>?

    func holdNextStop(until gate: Task<Void, Never>) {
        lock.withLock { pendingStopGate = gate }
    }

    /// How many runtimes the model asked for.
    var count: Int { lock.withLock { created } }

    func make() -> any SiteRuntime {
        lock.withLock {
            created += 1
            let gate = pendingStopGate
            pendingStopGate = nil
            return FakeSiteRuntime(id: created, log: log, stopGate: gate)
        }
    }
}

@Suite("ShellModel lifecycle", .serialized)
struct ShellModelLifecycleTests {
    private static func makeTempDir() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shell-model-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func makePackage(in root: URL, named name: String, displayName: String) throws -> (AnglesitePackage, AnglesitePackage.Marker) {
        try AnglesitePackage.createSkeleton(
            at: root.appendingPathComponent("\(name).anglesite", isDirectory: true),
            displayName: displayName)
    }

    /// Awaits the next event from `log`, failing loudly if the stream ends first.
    private static func next(from iterator: inout AsyncStream<RuntimeEvent>.AsyncIterator) async throws -> RuntimeEvent {
        try #require(await iterator.next())
    }

    @Test("open reads the marker's identity and starts the runtime on the package's Source/")
    func openStartsRuntimeWithMarkerIdentity() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (package, marker) = try Self.makePackage(in: root, named: "Alpha", displayName: "Alpha Site")
        let factory = RuntimeFactory()
        let model = ShellModel(makeRuntime: { _ in factory.make() })
        var events = factory.log.stream.makeAsyncIterator()

        let site = try await model.open(packageURL: package.url)

        #expect(site.displayName == "Alpha Site")
        #expect(site.siteID == marker.siteID.uuidString)
        let started = try await Self.next(from: &events)
        #expect(started == .start(runtime: 1, siteID: marker.siteID.uuidString, siteDirectory: package.sourceURL))
        await model.stopCurrent()
    }

    @Test("open throws for a directory with no marker and leaves nothing running")
    func openRejectsNonPackage() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let notAPackage = root.appendingPathComponent("Nope.anglesite", isDirectory: true)
        try FileManager.default.createDirectory(at: notAPackage, withIntermediateDirectories: true)
        let factory = RuntimeFactory()
        let model = ShellModel(makeRuntime: { _ in factory.make() })

        await #expect(throws: AnglesitePackage.PackageError.self) {
            _ = try await model.open(packageURL: notAPackage)
        }
        await model.stopCurrent()
        #expect(factory.log.events.isEmpty)
    }

    @Test("opening a second site stops the first before the second starts")
    func siteSwitchStopsPreviousBeforeStartingNext() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (alpha, _) = try Self.makePackage(in: root, named: "Alpha", displayName: "Alpha")
        let (beta, betaMarker) = try Self.makePackage(in: root, named: "Beta", displayName: "Beta")
        let factory = RuntimeFactory()
        let model = ShellModel(makeRuntime: { _ in factory.make() })
        var events = factory.log.stream.makeAsyncIterator()

        _ = try await model.open(packageURL: alpha.url)
        _ = try await Self.next(from: &events) // start(1)

        let second = try await model.open(packageURL: beta.url)
        #expect(second.displayName == "Beta")

        let stopped = try await Self.next(from: &events)
        #expect(stopped == .stop(runtime: 1))
        let started = try await Self.next(from: &events)
        #expect(started == .start(runtime: 2, siteID: betaMarker.siteID.uuidString, siteDirectory: beta.sourceURL))
        await model.stopCurrent()
    }

    @Test("re-opening the same package tears down its predecessor before starting again")
    func reopeningSamePackageSerializesStopThenStart() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (alpha, _) = try Self.makePackage(in: root, named: "Alpha", displayName: "Alpha")
        let factory = RuntimeFactory()
        let model = ShellModel(makeRuntime: { _ in factory.make() })
        var events = factory.log.stream.makeAsyncIterator()

        _ = try await model.open(packageURL: alpha.url)
        _ = try await Self.next(from: &events) // start(1)
        _ = try await model.open(packageURL: alpha.url)

        #expect(try await Self.next(from: &events) == .stop(runtime: 1))
        if case .start(let runtime, _, _) = try await Self.next(from: &events) {
            #expect(runtime == 2)
        } else {
            Issue.record("expected the second runtime to start after the first stopped")
        }
        await model.stopCurrent()
    }

    @Test("stopCurrent stops the open site once; a second call is a no-op")
    func stopCurrentIsIdempotent() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (alpha, _) = try Self.makePackage(in: root, named: "Alpha", displayName: "Alpha")
        let factory = RuntimeFactory()
        let model = ShellModel(makeRuntime: { _ in factory.make() })
        var events = factory.log.stream.makeAsyncIterator()

        _ = try await model.open(packageURL: alpha.url)
        _ = try await Self.next(from: &events) // start(1)

        await model.stopCurrent()
        #expect(try await Self.next(from: &events) == .stop(runtime: 1))
        await model.stopCurrent()
        // Nothing else may have happened: the very next event must be the *next* open's start,
        // not a second stop.
        _ = try await model.open(packageURL: alpha.url)
        if case .start(let runtime, _, _) = try await Self.next(from: &events) {
            #expect(runtime == 2)
        } else {
            Issue.record("expected a start, got a stray event after the idempotent stop")
        }
        #expect(factory.log.events.filter { $0 == .stop(runtime: 1) }.count == 1)
        await model.stopCurrent()
    }

    @Test("stopCurrent during a site switch drains the in-flight teardown, then stops the new site")
    func stopCurrentDrainsInFlightSwitch() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (alpha, _) = try Self.makePackage(in: root, named: "Alpha", displayName: "Alpha")
        let (beta, _) = try Self.makePackage(in: root, named: "Beta", displayName: "Beta")
        let factory = RuntimeFactory()
        // Hold runtime 1's stop open until the test releases it, so the switch is mid-teardown
        // when stopCurrent is called. An AsyncStream latch (both halves Sendable) rather than a
        // captured `var` continuation, which the Linux compiler flags as a sending hazard.
        let (released, releaseLatch) = AsyncStream<Void>.makeStream()
        let gate = Task<Void, Never> {
            for await _ in released { return }
        }
        factory.holdNextStop(until: gate)
        let model = ShellModel(makeRuntime: { _ in factory.make() })
        var events = factory.log.stream.makeAsyncIterator()

        _ = try await model.open(packageURL: alpha.url)
        _ = try await Self.next(from: &events) // start(1)
        _ = try await model.open(packageURL: beta.url) // runtime 2, gated on runtime 1's stop

        let shutdown = Task.detached { await model.stopCurrent() }
        // Nothing can have been recorded yet: runtime 1's stop is parked on the gate, runtime
        // 2's start waits on that stop, and stopCurrent waits on the same chain.
        #expect(factory.log.events.count == 1)

        releaseLatch.yield()
        releaseLatch.finish()
        await shutdown.value

        #expect(try await Self.next(from: &events) == .stop(runtime: 1))
        // Runtime 2's deferred start and stopCurrent both wake on runtime 1's stop, so whether
        // runtime 2 ever starts is unspecified — but if it does, its stop must come *after* its
        // start (a stop-then-start would boot a container nobody tears down), and either way
        // the shutdown's stop is the final event.
        let remaining = Array(factory.log.events.dropFirst(2))
        #expect(remaining.last == .stop(runtime: 2))
        #expect(remaining.count == 1 || remaining.first == .start(runtime: 2, siteID: (try Self.markerID(of: beta)), siteDirectory: beta.sourceURL))
    }

    @Test("the runtime's image-download signal reaches the open that asked for it")
    func imageDownloadReachesTheOpen() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (package, _) = try Self.makePackage(in: root, named: "Alpha", displayName: "Alpha")
        let factory = RuntimeFactory()
        let model = ShellModel(makeRuntime: { onImageDownload in
            onImageDownload(true)
            onImageDownload(false)
            return factory.make()
        })
        let (signals, continuation) = AsyncStream<Bool>.makeStream()

        _ = try await model.open(packageURL: package.url) { continuation.yield($0) }
        continuation.finish()

        var received: [Bool] = []
        for await signal in signals { received.append(signal) }
        #expect(received == [true, false])
        await model.stopCurrent()
    }

    @Test("closing or switching a site cancels its unfinished start and waits for it before the stop",
          arguments: [true, false])
    func unfinishedStartIsCancelledAndAwaited(bySwitching: Bool) async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (alpha, alphaMarker) = try Self.makePackage(in: root, named: "Alpha", displayName: "Alpha")
        let (beta, betaMarker) = try Self.makePackage(in: root, named: "Beta", displayName: "Beta")
        let factory = RuntimeFactory()
        let slow = SlowStartRuntime(log: factory.log)
        let handedOut = Mutex(false)
        let model = ShellModel(makeRuntime: { _ in
            let first = handedOut.withLock { taken in defer { taken = true }; return !taken }
            return first ? slow : factory.make()
        })
        var events = factory.log.stream.makeAsyncIterator()

        _ = try await model.open(packageURL: alpha.url)
        _ = await slow.started.first { _ in true }
        if bySwitching {
            _ = try await model.open(packageURL: beta.url)
        } else {
            await model.stopCurrent()
        }

        #expect(try await Self.next(from: &events)
            == .start(runtime: 0, siteID: alphaMarker.siteID.uuidString, siteDirectory: alpha.sourceURL))
        #expect(try await Self.next(from: &events) == .stop(runtime: 0))
        if bySwitching {
            #expect(try await Self.next(from: &events)
                == .start(runtime: 1, siteID: betaMarker.siteID.uuidString, siteDirectory: beta.sourceURL))
        }
        #expect(await slow.wasCancelled)
        await model.stopCurrent()
    }

    @Test("the window shows the start, the download, and then the preview")
    func previewStatuses() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (package, _) = try Self.makePackage(in: root, named: "Alpha", displayName: "Alpha Site")
        let factory = RuntimeFactory()
        let model = ShellModel(makeRuntime: { onImageDownload in
            onImageDownload(true)
            onImageDownload(false)
            return factory.make()
        })
        var statuses = model.preview(of: package.url).makeAsyncIterator()

        #expect(await statuses.next() == .starting(name: "Alpha", step: .boot))
        #expect(await statuses.next() == .starting(name: "Alpha", step: .download(percent: nil)))
        #expect(await statuses.next() == .starting(name: "Alpha", step: .boot))
        #expect(await statuses.next() == .starting(name: "Alpha Site", step: .boot))
        var last = await statuses.next()
        // The stream of the runtime can begin before or after its start.
        while case .starting(name: "Alpha Site", step: .boot) = last { last = await statuses.next() }
        #expect(last == .ready(name: "Alpha Site", url: URL(string: "http://127.0.0.1:4321")!))
        await model.stopCurrent()
    }

    @Test("the percentages of a download come from the log of the site's container")
    func downloadPercentages() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (package, marker) = try Self.makePackage(in: root, named: "Alpha", displayName: "Alpha")
        let logCenter = LogCenter()
        let slow = SlowStartRuntime(log: RuntimeEventLog())
        let model = ShellModel(logCenter: logCenter) { _ in slow }
        let statuses = model.preview(of: package.url)
        _ = await slow.started.first { _ in true }
        let source = "container:\(marker.siteID.uuidString)"
        await logCenter.append(source: "container:another", stream: .stdout, text: ImagePreparationLog.progress(9))
        for line in [ImagePreparationLog.started, ImagePreparationLog.progress(40), ImagePreparationLog.finished] {
            await logCenter.append(source: source, stream: .stdout, text: line)
        }
        var steps: [PreviewStatus.StartStep] = []
        for await status in statuses {
            guard case .starting(_, let step) = status else { continue }
            if steps.last != step { steps.append(step) }
            if steps.count == 4 { break }
        }
        #expect(steps == [.boot, .download(percent: nil), .download(percent: 40), .boot])
        await model.stopCurrent()
    }

    @Test("a folder that is no site, and a preview that fails, give the owner's words only")
    func previewFailures() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ShellModel(makeRuntime: { _ in FailingRuntime() })

        let nope = root.appendingPathComponent("Nope.anglesite", isDirectory: true)
        try FileManager.default.createDirectory(at: nope, withIntermediateDirectories: true)
        var statuses: [PreviewStatus] = []
        for await status in model.preview(of: nope) { statuses.append(status) }
        guard case .failed("Nope", let message) = try #require(statuses.last) else {
            Issue.record("expected a failure, got \(statuses)")
            return
        }
        #expect(message.hasPrefix("Anglesite couldn't open this site."))

        let (package, _) = try Self.makePackage(in: root, named: "Alpha", displayName: "Alpha Site")
        let failed = await model.preview(of: package.url).first { if case .failed = $0 { true } else { false } }
        #expect(failed == .failed(
            name: "Alpha Site",
            message: "Anglesite couldn't start the preview. Your site is unchanged. Open the site again."))
        await model.stopCurrent()
    }

    // A shell that ends the iteration and then calls `stopCurrent()` must leave nothing that runs.
    @Test("an open in a cancelled task starts nothing, and leaves the open site")
    func cancelledOpen() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (package, _) = try Self.makePackage(in: root, named: "Alpha", displayName: "Alpha Site")
        let factory = RuntimeFactory()
        let model = ShellModel(makeRuntime: { _ in factory.make() })
        _ = try await model.open(packageURL: package.url)

        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await model.open(packageURL: package.url)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(factory.count == 1)
        await model.stopCurrent()
    }

    private static func markerID(of package: AnglesitePackage) throws -> String {
        try package.readMarker().siteID.uuidString
    }
}
