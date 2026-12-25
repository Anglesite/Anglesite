import Foundation

/// One request from a paired iPhone or iPad to publish a site on this Mac (#1432).
///
/// The device only asks. The Mac publishes with its own checks and its own Cloudflare sign-in.
public struct RemotePublishRequest: Codable, Sendable, Equatable, Identifiable {
    /// Names the request's folder in the ``RemotePublishMailbox``, so the Mac makes it. It never
    /// comes from the device.
    public let id: String
    /// The site's stable package UUID.
    public let siteID: String
    /// The owner has already agreed, on the device, that this publish replaces the earlier version
    /// visitors see now (#2604).
    public let replacesEarlierVersion: Bool
    /// When the device asked. An old request is never carried out: see
    /// ``RemotePublishMailbox/answerDeadline``.
    public let requestedAt: Date

    /// Creates a request with an id of its own.
    ///
    /// - Parameters:
    ///   - id: The folder name. Leave it out except in tests.
    ///   - siteID: The site's stable package UUID.
    ///   - replacesEarlierVersion: Whether the owner agreed to replace the earlier version on show.
    ///   - requestedAt: When the device asked.
    public init(
        id: String = UUID().uuidString, siteID: String, replacesEarlierVersion: Bool, requestedAt: Date = .now
    ) {
        self.id = id
        self.siteID = siteID
        self.replacesEarlierVersion = replacesEarlierVersion
        self.requestedAt = requestedAt
    }
}

/// What the Mac tells the device while it publishes, in order. ``finished(_:)`` is always the last.
public enum RemotePublishUpdate: Codable, Sendable, Equatable {
    /// The publish reached a step: an ``OperationProgress`` phase, such as `"building"`.
    /// ``DeployPanelProgress/step(currentMilestonePhase:milestoneInProgress:)`` names it.
    case step(phase: String)
    /// One line of the publish's own output, exactly as it was written.
    case log(text: String, isError: Bool)
    /// The publish is over.
    case finished(RemotePublishOutcome)
}

/// How a publish that a device asked for ended.
public enum RemotePublishOutcome: Codable, Sendable, Equatable {
    /// The site is online at `address`.
    case published(address: URL)
    /// The owner stopped it before anything went online.
    case stopped
    /// Nothing was published yet. The owner must first agree to `question`, and the device then asks
    /// again with ``RemotePublishRequest/replacesEarlierVersion``.
    case needsAnswer(question: String)
    /// Nothing was published. `reason` is a sentence for the owner, and `findings` lists what the
    /// safety check stopped it for, if it did.
    /// Only the first ``RemotePublishRunner/findingLimit`` findings are sent; `reason` has their number.
    case notPublished(reason: String, findings: [RemotePublishFinding])
    /// The Mac can't tell whether the site changed: the publish broke off, or its end wasn't seen.
    /// `reason` is a sentence for the owner.
    case unconfirmed(reason: String)
}

/// One thing that the pre-publish safety check found, as a device shows it.
public struct RemotePublishFinding: Codable, Sendable, Equatable {
    /// What the check found.
    public let message: String
    /// The file that it is in, if the check named one.
    public let file: String?
    /// What to do about it.
    public let remediation: String?

    /// Creates a finding.
    ///
    /// - Parameters:
    ///   - message: What the check found.
    ///   - file: The file that it is in.
    ///   - remediation: What to do about it.
    public init(message: String, file: String? = nil, remediation: String? = nil) {
        self.message = message
        self.file = file
        self.remediation = remediation
    }
}

/// Asks the owner's Mac to publish the site of the current session (#1432): what the publish screen
/// on an iPhone or iPad runs on.
public protocol RemotePublishing: Sendable {
    /// Asks the Mac to publish, and returns what it says about it.
    ///
    /// - Parameter replacingEarlierVersion: Pass `true` only after the owner agreed to
    ///   ``RemotePublishOutcome/needsAnswer(question:)``.
    /// - Returns: The updates, in order. A stream that ends without
    ///   ``RemotePublishUpdate/finished(_:)`` means that the connection was lost. The Mac then goes on
    ///   with the publish.
    /// - Throws: An error if the request couldn't be sent, so nothing was started.
    func publish(replacingEarlierVersion: Bool) async throws -> AsyncStream<RemotePublishUpdate>
    /// Asks the Mac to stop the publish. It does so only while nothing has gone online; the outcome
    /// in the updates says whether it did.
    func stopPublishing() async
}

/// A ``SiteRuntime`` whose Mac can also publish the site.
public protocol RemotePublishingSiteRuntime: SiteRuntime {
    /// Publishes over the current connection, or `nil` when there is none.
    var remotePublisher: (any RemotePublishing)? { get async }
}
