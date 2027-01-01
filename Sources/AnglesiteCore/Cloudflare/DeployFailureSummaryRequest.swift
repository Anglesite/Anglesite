import Foundation

/// What the on-device model gets to explain a failed publish: the step that failed, why Anglesite
/// says it failed, and that step's own part of the log.
///
/// There is a request only for a failure whose cause is in the log of a tool: the site's build,
/// Cloudflare's setup, and the upload. Anglesite itself stopped every other failed publish and says why
/// (``OwnerPhrasing/operationKind(for:)``). A summary of those could only guess, and one did: it blamed
/// the site's UTM codes for a name check that Cloudflare hadn't answered.
public struct DeployFailureSummaryRequest: Equatable, Sendable {
    /// A step of a publish that runs a tool, and so leaves the cause of its failure in the log.
    public enum Step: Equatable, Sendable, CaseIterable {
        /// The site's own build.
        case buildingPages
        /// The build of the site's Worker, just before the upload.
        case buildingServerCode
        /// Making the database, storage and queues that the site needs.
        case settingUpCloudflare
        /// The upload of the finished site.
        case uploading

        /// The step in the words of the model's prompt.
        public var name: String {
            switch self {
            case .buildingPages: "building the site's pages on this Mac"
            case .buildingServerCode: "building the site's server code on this Mac"
            case .settingUpCloudflare: "setting up what the site needs on Cloudflare, such as its database"
            case .uploading: "uploading the finished site to Cloudflare"
            }
        }

        /// Where the step writes its log.
        func logSources(siteID: String) -> Set<String> {
            switch self {
            case .buildingPages: ["deploy:\(siteID):build"]
            case .buildingServerCode, .uploading: ["deploy:\(siteID)"]
            case .settingUpCloudflare: ["worker-provision:\(siteID)", "emdash-provision:\(siteID)"]
            }
        }
    }

    /// The step that failed.
    public let step: Step
    /// Why the step failed, in Anglesite's own technical words.
    public let reason: String
    /// The step's part of the log, as ``DeployLogDigest`` leaves it.
    public let log: String

    /// The most of `reason` that goes to the model. It can hold all that a tool printed.
    static let maxReasonCharacters = 1_000

    /// The request for a failed publish, or `nil` when a summary could only guess: Anglesite knows the
    /// cause itself, or the step that failed left nothing in the log.
    ///
    /// - Parameters:
    ///   - reason: The failure reason of the publish.
    ///   - exitCode: The exit code of the tool that failed, if one ran.
    ///   - log: The log of the whole publish.
    ///   - siteID: The published site.
    public init?(reason: String, exitCode: Int32?, log: [LogCenter.LogLine], siteID: String) {
        guard let step = Self.step(for: reason) else { return nil }
        let sources = step.logSources(siteID: siteID)
        let digest = DeployLogDigest.extract(
            from: log.filter { sources.contains($0.source) && !$0.isStepMark }.map(\.text).joined(separator: "\n"))
        guard !digest.isEmpty else { return nil }
        self.step = step
        self.reason = String(OwnerPhrasing.detail(reason: reason, exitCode: exitCode).prefix(Self.maxReasonCharacters))
        self.log = digest
    }

    private static func step(for reason: String) -> Step? {
        if reason == CloudflareInvocation.staticSiteWorkerBuildFailedReason { return .buildingServerCode }
        switch OwnerPhrasing.operationKind(for: reason) {
        case .buildFailed: return .buildingPages
        case .cloudflareSetupFailed: return .settingUpCloudflare
        case .publishRejected: return .uploading
        case .buildInterrupted, .publishUnconfirmed, .publishInterrupted, .nameCheckUnavailable,
             .safetyCheckUnavailable, .siteCopyUnavailable, .keysUnavailable, .settingsUnavailable,
             .siteNameUnusable, .featuresConflict, .cloudflareSignInUnreadable, .cloudflareSignInNeeded,
             .cloudflareUnreachable, .canceled, .unknown:
            return nil
        }
    }
}
