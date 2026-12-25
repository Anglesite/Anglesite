import Foundation

/// Everything a site's own settings add to the Worker that a publish composes, read in one place
/// (#2606).
///
/// `Config/cloudflare.config.ts` is written again on every publish, so a setting that a publish path
/// forgets to pass is removed from the live site. The app's Publish Site (`DeployModel`) and the
/// Shortcuts, Siri and AppleScript publish (``SiteOperations``) both build this value and hand it
/// to the `provision(…details:…)` overload below, so neither can leave out a setting the other
/// sends. Add a new per-site setting here, not at the two call sites.
public struct SitePublishDetails: Sendable, Equatable {
    /// See ``DeployCoordinator/resolveSiteURL(siteDirectory:)``.
    public let siteURL: String?
    /// The site's https address on its own domain when this publish started, `nil` while it has
    /// only its workers.dev address. See ``socialAddress(deployedAt:)``.
    public let ownDomainURL: URL?
    /// `SiteSettings.displayName`, the name on the site's Fediverse profile.
    public let displayName: String?
    /// The owner's own handle, `nil` when they never set one. See
    /// ``DeployCoordinator/resolveActivityPubUsername(siteDirectory:)``.
    public let apUsername: String?
    /// See ``DeployCoordinator/resolveActivityPubIcon(siteDirectory:fileManager:)``.
    public let apIcon: String?
    /// The site's "Moved From" list. See ``MovedFromAccounts``.
    public let alsoKnownAs: [String]
    /// The bio, banner and links of the Fediverse profile. See ``FediverseProfile``.
    public let apProfile: String?
    /// The last part of the address of an actor that is older than the site's Anglesite Worker, as
    /// written. See ``ActivityPubActor/configuredSlug(siteDirectory:)``.
    public let apActorSlug: String?
    /// See ``ActivityPubActor/keepsSharedInbox(siteDirectory:)``.
    public let apSharedInbox: Bool
    /// See ``PostingAppAccess/bearerTokensSince(siteDirectory:)``.
    public let bearerTokensSince: String?
    /// See ``MastodonAppAccess/writesSince(siteDirectory:)``.
    public let mastodonWritesSince: String?
    /// See ``ActivityPubActor/published(siteDirectory:)``.
    public let apPublished: String?
    /// `SiteSettings.inboxCaptureEnabled`.
    public let inboxCaptureEnabled: Bool
    /// See ``DeployCoordinator/resolveInboxForwardEmail(sourceDirectory:)``.
    public let inboxForwardEmail: String?
    /// Whether the site is a hosted community, whose actor is a `Group` with moderators.
    public let isHostedCommunity: Bool
    /// `SiteSettings.moderators`; `nil` unless ``isHostedCommunity``.
    public let moderators: [String]?
    /// See ``DeployCoordinator/resolveRunningExperiments(sourceDirectory:)``.
    public let experiments: [DomainConfig.Experiments.Experiment]
    /// See ``DeployCoordinator/resolveMCPEnabled(sourceDirectory:)``.
    public let mcpEnabled: Bool

    /// Reads the details for the site at `siteDirectory` (its `Source/`), whose `Config/` settings
    /// the caller has already loaded.
    public init(settings: SiteSettings, siteDirectory: URL) {
        siteURL = DeployCoordinator.resolveSiteURL(siteDirectory: siteDirectory)
        let config = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory)) ?? ""
        ownDomainURL = SiteAddress.onOwnDomain(in: config).flatMap(URL.init(string:))
            .flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }
        displayName = settings.displayName
        apUsername = DeployCoordinator.resolveActivityPubUsername(siteDirectory: siteDirectory)
        apIcon = DeployCoordinator.resolveActivityPubIcon(siteDirectory: siteDirectory)
        alsoKnownAs = MovedFromAccounts.load(siteDirectory: siteDirectory)
        apProfile = FediverseProfile.variable(siteDirectory: siteDirectory)
        apActorSlug = ActivityPubActor.configuredSlug(siteDirectory: siteDirectory)
        apSharedInbox = ActivityPubActor.keepsSharedInbox(siteDirectory: siteDirectory)
        bearerTokensSince = PostingAppAccess.bearerTokensSince(siteDirectory: siteDirectory)
        mastodonWritesSince = MastodonAppAccess.writesSince(siteDirectory: siteDirectory)
        apPublished = ActivityPubActor.published(siteDirectory: siteDirectory)
        inboxCaptureEnabled = settings.inboxCaptureEnabled ?? false
        inboxForwardEmail = DeployCoordinator.resolveInboxForwardEmail(sourceDirectory: siteDirectory)
        isHostedCommunity = DeployCoordinator.resolveIsHostedCommunity(siteDirectory: siteDirectory)
        moderators = isHostedCommunity ? settings.moderators : nil
        experiments = DeployCoordinator.resolveRunningExperiments(sourceDirectory: siteDirectory)
        mcpEnabled = DeployCoordinator.resolveMCPEnabled(sourceDirectory: siteDirectory)
    }

    /// The address for what this publish sends about the site's posts: webmentions, syndicated
    /// posts and the Fediverse outbox (#2680).
    ///
    /// It is the site's own domain, not `deployedURL`: the app attaches a domain through
    /// Cloudflare's API, so `cf` always prints the workers.dev address. A domain that this same
    /// publish attached is used from the next one. The pages just published still name the old
    /// address, and the new one can lack its certificate for some minutes, in which a site that
    /// gets a webmention can't check it.
    ///
    /// - Parameter deployedURL: The address that the upload printed.
    /// - Returns: The address on the site's own domain, else `deployedURL`.
    public func socialAddress(deployedAt deployedURL: URL) -> URL {
        ownDomainURL ?? deployedURL
    }
}

extension SocialWorkerProvisionCommand {
    /// The publish entry point for a whole site: the full `provision` with every per-site setting
    /// taken from `details`. The other parameters are the ones that depend on this publish rather
    /// than on the site's settings; see the full method for each.
    public func provision(
        siteID: String,
        siteDirectory: URL,
        configDirectory: URL,
        siteName: String,
        workers: [WorkerDescriptor],
        routeClaims: [WorkerRouteClaim],
        knownResources: WorkerComposition.ProvisionedResources,
        details: SitePublishDetails,
        wellKnownDynamicClaims: [WorkerRouteClaims.OwnedClaim],
        issuesEnabled: Bool,
        issuesProof: String?,
        currentRoutes: [String] = [],
        onPreflight: DeployCommand.PreflightObserver? = nil,
        onDomainAttach: DeployCommand.DomainAttachObserver? = nil,
        onMarkdownForAgents: DeployCommand.MarkdownForAgentsObserver? = nil,
        onProgress: ProgressHandler? = nil,
        publishOrigin: PublishHistoryEntry.Origin = .manual
    ) async -> Result {
        await provision(
            siteID: siteID,
            siteDirectory: siteDirectory,
            configDirectory: configDirectory,
            siteName: siteName,
            workers: workers,
            routeClaims: routeClaims,
            knownResources: knownResources,
            siteURL: details.siteURL,
            displayName: details.displayName,
            apUsername: details.apUsername,
            apIcon: details.apIcon,
            alsoKnownAs: details.alsoKnownAs,
            apProfile: details.apProfile,
            apActorSlug: details.apActorSlug,
            apSharedInbox: details.apSharedInbox,
            bearerTokensSince: details.bearerTokensSince,
            mastodonWritesSince: details.mastodonWritesSince,
            apPublished: details.apPublished,
            wellKnownDynamicClaims: wellKnownDynamicClaims,
            inboxCaptureEnabled: details.inboxCaptureEnabled,
            inboxForwardEmail: details.inboxForwardEmail,
            activityPubActorType: details.isHostedCommunity ? "Group" : nil,
            moderators: details.moderators,
            experiments: details.experiments,
            mcpEnabled: details.mcpEnabled,
            issuesEnabled: issuesEnabled,
            issuesProof: issuesProof,
            currentRoutes: currentRoutes,
            onPreflight: onPreflight,
            onDomainAttach: onDomainAttach,
            onMarkdownForAgents: onMarkdownForAgents,
            onProgress: onProgress,
            publishOrigin: publishOrigin
        )
    }
}
