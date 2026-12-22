import Testing
import Foundation
@testable import AnglesiteCore

/// #2315: the owner's Cancel applies only between the build starting and the upload starting,
/// and never both stops the publish and lets the upload run.
@Suite(.serialized)
struct PublishCancellationTests {

    // MARK: Gate state machine

    @Test("Cancel is refused before the build opens the window")
    func refusedWhileWaiting() {
        let gate = PublishCancellation()
        #expect(gate.requestCancel() == false)
        #expect(gate.state == .waiting)
    }

    @Test("Cancel takes effect while cancellable, and then the upload is refused")
    func cancelWinsOverCommit() {
        let gate = PublishCancellation()
        gate.openForCancel()
        #expect(gate.requestCancel())
        #expect(gate.isCanceled)
        #expect(gate.commitToPublish() == false)
        #expect(gate.state == .canceled)
    }

    @Test("Once the upload has started, Cancel is refused")
    func commitWinsOverCancel() {
        let gate = PublishCancellation()
        gate.openForCancel()
        #expect(gate.commitToPublish())
        #expect(gate.requestCancel() == false)
        #expect(gate.state == .committed)
        #expect(!gate.isCanceled)
    }

    @Test("onCommit fires once when the upload window closes, and not when Cancel won")
    func onCommitFiresOnceOnCommit() {
        let counter = CommitCounter()
        let gate = PublishCancellation(onCommit: { counter.increment() })
        gate.openForCancel()
        #expect(counter.value == 0)
        #expect(gate.commitToPublish())
        #expect(gate.commitToPublish())
        #expect(counter.value == 1)

        let canceledCounter = CommitCounter()
        let canceled = PublishCancellation(onCommit: { canceledCounter.increment() })
        canceled.openForCancel()
        canceled.requestCancel()
        #expect(canceled.commitToPublish() == false)
        #expect(canceledCounter.value == 0)
    }

    @Test("openForCancel does not reopen a committed or canceled gate")
    func openIsOneWay() {
        let committed = PublishCancellation()
        _ = committed.commitToPublish()
        committed.openForCancel()
        #expect(committed.state == .committed)

        let canceled = PublishCancellation()
        canceled.openForCancel()
        canceled.requestCancel()
        canceled.openForCancel()
        #expect(canceled.state == .canceled)
    }

    @Test("A Cancel runs the stop once, and only when it takes effect")
    func cancelRunsStopOnce() {
        let stops = CommitCounter()
        let gate = PublishCancellation()
        gate.onCancel { stops.increment() }
        gate.requestCancel()
        #expect(stops.value == 0)
        gate.openForCancel()
        gate.requestCancel()
        gate.requestCancel()
        #expect(stops.value == 1)
    }

    @Test("A Cancel that can't be repeated waits for the build, and is refused once the upload has started (#2616)")
    func cancelOnceAllowed() {
        let stops = CommitCounter()
        let early = PublishCancellation()
        early.onCancel { stops.increment() }
        early.requestCancelOnceAllowed()
        #expect(early.state == .waiting)
        #expect(stops.value == 0)
        early.openForCancel()
        #expect(early.isCanceled)
        #expect(stops.value == 1)

        let building = PublishCancellation()
        building.openForCancel()
        building.requestCancelOnceAllowed()
        #expect(building.isCanceled)

        let late = PublishCancellation()
        late.openForCancel()
        #expect(late.commitToPublish())
        late.requestCancelOnceAllowed()
        #expect(late.state == .committed)
    }

    // MARK: DeployCommand

    @Test("A Cancel from before the build stops the publish before it builds anything (#2616)")
    func cancelBeforeBuild() async {
        let gate = PublishCancellation()
        gate.requestCancelOnceAllowed()
        let executor = CancellingExecutor(cancelDuring: nil)
        let target = RecordingTarget()
        let result = await PublishCancellation.$current.withValue(gate) {
            await deploy(executor: executor, target: target)
        }
        #expect(result == .failed(reason: PublishCancellation.canceledReason, exitCode: nil))
        #expect(executor.steps().isEmpty)
        #expect(target.publishCount() == 0)
    }

    @Test("Cancel during the build stops the publish: no safety check, no upload")
    func cancelDuringBuild() async {
        let gate = PublishCancellation()
        let executor = CancellingExecutor(cancelDuring: "build")
        let target = RecordingTarget()
        let result = await PublishCancellation.$current.withValue(gate) {
            await deploy(executor: executor, target: target)
        }
        #expect(result == .failed(reason: PublishCancellation.canceledReason, exitCode: nil))
        #expect(gate.isCanceled)
        #expect(executor.steps() == ["build"])
        #expect(target.publishCount() == 0)
    }

    @Test("Cancel during the safety check stops the publish before the upload")
    func cancelDuringPreflight() async {
        let gate = PublishCancellation()
        let executor = CancellingExecutor(cancelDuring: "preflight")
        let target = RecordingTarget()
        let preflight = PreflightRecorder()
        let result = await PublishCancellation.$current.withValue(gate) {
            await deploy(executor: executor, target: target, onPreflight: { preflight.record($0) })
        }
        #expect(result == .failed(reason: PublishCancellation.canceledReason, exitCode: nil))
        #expect(executor.steps() == ["build", "preflight"])
        #expect(target.publishCount() == 0)
        // A stopped scan is not a verdict: nothing reaches the preflight observer.
        #expect(preflight.count() == 0)
    }

    @Test("Cancel requested during the upload is refused, and the publish completes")
    func cancelDuringUploadIsRefused() async {
        let gate = PublishCancellation()
        let executor = CancellingExecutor(cancelDuring: nil)
        let target = RecordingTarget(onPublish: { executor.recordCancelAttempt(gate.requestCancel()) })
        let result = await PublishCancellation.$current.withValue(gate) {
            await deploy(executor: executor, target: target)
        }
        #expect(result == RecordingTarget.success)
        #expect(target.publishCount() == 1)
        #expect(executor.cancelAttempts() == [false])
        #expect(gate.state == .committed)
    }

    @Test("With no gate bound, DeployCommand publishes as before")
    func noGateBound() async {
        let target = RecordingTarget()
        let result = await deploy(executor: CancellingExecutor(cancelDuring: nil), target: target)
        #expect(result == RecordingTarget.success)
        #expect(target.publishCount() == 1)
    }

    private func deploy(
        executor: CancellingExecutor, target: RecordingTarget,
        onPreflight: DeployCommand.PreflightObserver? = nil
    ) async -> DeployCommand.Result {
        let configDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PublishCancellationTests-\(UUID().uuidString)", isDirectory: true)
        return await DeployCommand(target: target, executor: executor).deploy(
            siteID: "s", siteDirectory: URL(fileURLWithPath: NSTemporaryDirectory()),
            configDirectory: configDirectory, onPreflight: onPreflight)
    }
}

/// Build and safety check pass; at `cancelDuring`, it presses Cancel through the task-local gate,
/// as the owner would while that step runs.
private final class CancellingExecutor: DeployExecutor, @unchecked Sendable {
    /// The step (by its case name) during which to press Cancel.
    private let cancelDuring: String?
    private let lock = NSLock()
    private var ran: [String] = []
    private var attempts: [Bool] = []

    init(cancelDuring: String?) { self.cancelDuring = cancelDuring }

    func run(step: DeployStep, siteDirectory: URL, environment: [String: String], source: String) async -> DeployStepResult {
        lock.lock(); ran.append("\(step)"); lock.unlock()
        if "\(step)" == cancelDuring {
            recordCancelAttempt(PublishCancellation.current?.requestCancel() ?? false)
        }
        switch step {
        case .preflight:
            return DeployStepResult(exitCode: 0, output: #"{"version":1,"ok":true,"failures":[],"warnings":[]}"#)
        default:
            return DeployStepResult(exitCode: 0, output: "")
        }
    }

    func recordCancelAttempt(_ accepted: Bool) { lock.lock(); attempts.append(accepted); lock.unlock() }
    func steps() -> [String] { lock.lock(); defer { lock.unlock() }; return ran }
    func cancelAttempts() -> [Bool] { lock.lock(); defer { lock.unlock() }; return attempts }
}

private final class RecordingTarget: DeployTarget, @unchecked Sendable {
    static let id = "test-recording"
    static let success = DeployCommand.Result.succeeded(url: URL(string: "https://example.com")!, duration: 1)

    private let onPublish: @Sendable () -> Void
    private let lock = NSLock()
    private var publishes = 0

    init(onPublish: @escaping @Sendable () -> Void = {}) { self.onPublish = onPublish }

    func authorize(siteDirectory: URL, configDirectory: URL) async -> DeployTargetAuthorization {
        .ready(credential: "token")
    }

    func publish(context: DeployTargetContext) async -> DeployCommand.Result {
        lock.lock(); publishes += 1; lock.unlock()
        onPublish()
        return Self.success
    }

    func publishCount() -> Int { lock.lock(); defer { lock.unlock() }; return publishes }
}

private final class PreflightRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var outcomes = 0
    func record(_: PreDeployCheck.Outcome) { lock.lock(); outcomes += 1; lock.unlock() }
    func count() -> Int { lock.lock(); defer { lock.unlock() }; return outcomes }
}

private final class CommitCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
