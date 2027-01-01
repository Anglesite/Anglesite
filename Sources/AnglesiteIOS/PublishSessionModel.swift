import AnglesiteCore
import Foundation
import Observation

/// Drives the publish screen of an "Edit Site" session (#1432, iOS v2.0 design §2): asks the Mac to
/// publish, and shows what it answers. The Mac runs every check; nothing here can skip one.
@MainActor
@Observable
public final class PublishSessionModel {
    /// Where the publish stands.
    public enum Phase: Equatable {
        /// Nothing was asked for yet.
        case idle
        /// The Mac is at work. `step` is `nil` until it names the first one.
        case running(step: DeployPanelProgress.Step?)
        /// The owner pressed Stop, and the Mac hasn't said yet whether that was in time.
        case stopping
        /// The owner must answer `question` before the Mac publishes.
        case needsAnswer(question: String)
        /// The site is online.
        case published(address: URL)
        /// The owner stopped the publish before anything went online.
        case stopped
        /// Nothing was published, for `reason`.
        case notPublished(reason: String, findings: [RemotePublishFinding])
        /// The Mac can't tell whether the site changed, for `reason`.
        case unconfirmed(reason: String)
        /// The connection ended first, so this device can't tell how the publish ended.
        case connectionLost
    }

    /// One line of the publish's own output.
    public struct LogLine: Identifiable, Equatable, Sendable {
        public let id: Int
        public let text: String
        public let level: ConsoleLevel
    }

    /// How many lines are kept, as the Mac's own log does.
    static let logCapacity = 5000

    public private(set) var phase: Phase = .idle
    /// The publish's output, oldest line first, exactly as the Mac sent it.
    public private(set) var log: [LogLine] = []

    /// Whether a publish is under way, so another can't start.
    public var isBusy: Bool {
        switch phase {
        case .running, .stopping: true
        default: false
        }
    }

    /// Whether Stop can still keep the site from changing: not once the upload has started.
    public var canStop: Bool {
        guard case .running(let step) = phase else { return false }
        switch step?.kind {
        case nil, .preparingPages, .checkingSite: return true
        case .puttingOnline, .finishingUp, .notifyingOtherSites: return false
        }
    }

    private let publisher: () async -> (any RemotePublishing)?
    private var nextLineID = 0

    /// Creates the model for one session.
    ///
    /// - Parameter publisher: Gives the publisher of the session's current connection, or `nil` when
    ///   there is none. Asked at each publish, because a session can connect again.
    public init(publisher: @escaping () async -> (any RemotePublishing)?) {
        self.publisher = publisher
    }

    /// Asks the Mac to publish, and returns when the publish has ended.
    public func publish() async {
        await run(replacingEarlierVersion: false)
    }

    /// The owner agreed to the question: publishes, and replaces the earlier version on show.
    public func confirm() async {
        guard case .needsAnswer = phase else { return }
        await run(replacingEarlierVersion: true)
    }

    /// The owner's Stop. The Mac answers with the outcome.
    public func stop() async {
        guard canStop else { return }
        phase = .stopping
        await publisher()?.stopPublishing()
    }

    private func run(replacingEarlierVersion: Bool) async {
        guard !isBusy else { return }
        phase = .running(step: nil)
        log = []
        guard let publisher = await publisher(),
              let updates = try? await publisher.publish(replacingEarlierVersion: replacingEarlierVersion)
        else {
            phase = .notPublished(
                reason: String(localized: "Your Mac couldn't be reached, so nothing was published. Try again."),
                findings: [])
            return
        }
        // A Stop that came before the request went out found nothing to stop.
        if case .stopping = phase { await publisher.stopPublishing() }
        for await update in updates {
            switch update {
            case .step(let name):
                // A Stop that came too late: the Mac goes on, and the outcome says so.
                if case .stopping = phase, !Self.isPastStopping(name) { continue }
                phase = .running(step: DeployPanelProgress.step(currentMilestonePhase: name))
            case .log(let text, let level):
                append(text, level: level)
            case .finished(let outcome):
                phase = Self.phase(for: outcome)
                return
            }
        }
        phase = .connectionLost
    }

    private static func isPastStopping(_ name: String) -> Bool {
        switch DeployPanelProgress.step(currentMilestonePhase: name)?.kind {
        case nil, .preparingPages, .checkingSite: false
        case .puttingOnline, .finishingUp, .notifyingOtherSites: true
        }
    }

    private static func phase(for outcome: RemotePublishOutcome) -> Phase {
        switch outcome {
        case .published(let address): .published(address: address)
        case .stopped: .stopped
        case .needsAnswer(let question): .needsAnswer(question: question)
        case .notPublished(let reason, let findings): .notPublished(reason: reason, findings: findings)
        case .unconfirmed(let reason): .unconfirmed(reason: reason)
        }
    }

    private func append(_ text: String, level: ConsoleLevel) {
        log.append(LogLine(id: nextLineID, text: text, level: level))
        nextLineID += 1
        if log.count > Self.logCapacity { log.removeFirst(log.count - Self.logCapacity) }
    }
}
