import Foundation

/// Outcome of a `DeployTarget`'s pre-build gate (`authorize(siteDirectory:configDirectory:)`). `DeployCommand`
/// calls this before spending any time on the well-known scan or the build, so a deploy that
/// can't succeed fails fast — matches `DeployCommand.deploy`'s original pre-spawn-refusal
/// behavior exactly.
public enum DeployTargetAuthorization: Sendable {
    /// The target is ready to publish. `credential` is opaque to `DeployCommand` — only the
    /// target that produced it (via `publish(context:)`'s `DeployTargetContext.credential`) knows
    /// what to do with it (e.g. `CloudflareDeployTarget` treats it as a Cloudflare API token).
    case ready(credential: String)
    /// The deploy is refused before any build work happens — a missing/invalid credential, or a
    /// target-specific fail-fast check (e.g. Cloudflare's worker-name-conflict or
    /// domain-config-drift checks). `DeployCommand.deploy` returns this `Result` immediately.
    case blocked(DeployCommand.Result)
}

/// What a publish that builds an earlier version again needs to know about it (#2483).
public struct EarlierVersionPublish: Sendable, Equatable {
    /// The `versionID` of the history entry gone back to.
    public var versionID: String
    /// The new version's `workers/message`, in place of the summary of what changed.
    public var message: String

    public init(versionID: String, message: String) {
        self.versionID = versionID
        self.message = message
    }
}

/// Everything a `DeployTarget` needs to publish one deploy, assembled by `DeployCommand.deploy`
/// after the shared build + `PreDeployCheck` spine has passed.
public struct DeployTargetContext: Sendable {
    public let siteID: String
    public let siteDirectory: URL
    /// The site's `Config/` directory — where the generated `cloudflare.config.ts`, the deploy markers
    /// (`SiteSettings.workerDeployed`/`.workerProvisioned`/`.sourceBundleBucket`) and the
    /// deployed-routes snapshot live (#1960, #530). Always supplied: app-owned deploy state has
    /// no other home.
    public let configDirectory: URL
    /// The site's currently published route set, forwarded from `DeployCommand.deploy`'s
    /// `currentRoutes` parameter.
    public let currentRoutes: [String]
    /// The credential `authorize(siteDirectory:configDirectory:)` resolved, forwarded verbatim
    /// from its `.ready(credential:)` case.
    public let credential: String
    /// The curated, secret-stripped environment `DeployCommand.hostDeployEnvironment()` produced
    /// for the build/preflight steps — the target adds its own credential to this (rather than
    /// receiving a pre-mixed environment) so the base environment's secret-stripping guarantee is
    /// visible at the target's own call site, not just asserted by the caller.
    public let baseEnvironment: [String: String]
    /// The same `DeployExecutor` `DeployCommand` used for the build/preflight steps — the target
    /// uses it to run its own steps (e.g. `CloudflareDeployTarget` runs `.deploy` and
    /// `.bundleUpload` through it).
    public let executor: any DeployExecutor
    /// Forwarded verbatim from `DeployCommand.deploy`'s `onDomainAttach` parameter. Only
    /// `CloudflareDeployTarget` fires it today; a target with no equivalent concept simply never
    /// calls it.
    public let onDomainAttach: DeployCommand.DomainAttachObserver?
    /// Forwarded verbatim from `DeployCommand.deploy`'s `onMarkdownForAgents` parameter. Only
    /// `CloudflareDeployTarget` fires it today; a target with no equivalent concept simply never
    /// calls it.
    public let onMarkdownForAgents: DeployCommand.MarkdownForAgentsObserver?
    /// Forwarded verbatim from `DeployCommand.deploy`'s `onProgress` parameter, so the target can
    /// report its own publish-phase milestones (e.g. `.deployDeploying`/`.deployFinalizing`).
    public let onProgress: ProgressHandler?
    /// How this publish started (#2213): `.edit` for background publishing, `.manual` for Publish
    /// Now. Recorded in the site's publish history.
    public let publishOrigin: PublishHistoryEntry.Origin
    /// The earlier version this publish puts back, or `nil` for the site's current work (#2483).
    public let earlierVersion: EarlierVersionPublish?

    public init(
        siteID: String,
        siteDirectory: URL,
        configDirectory: URL,
        currentRoutes: [String],
        credential: String,
        baseEnvironment: [String: String],
        executor: any DeployExecutor,
        onDomainAttach: DeployCommand.DomainAttachObserver?,
        onMarkdownForAgents: DeployCommand.MarkdownForAgentsObserver?,
        onProgress: ProgressHandler?,
        publishOrigin: PublishHistoryEntry.Origin = .manual,
        earlierVersion: EarlierVersionPublish? = nil
    ) {
        self.siteID = siteID
        self.siteDirectory = siteDirectory
        self.configDirectory = configDirectory
        self.currentRoutes = currentRoutes
        self.credential = credential
        self.baseEnvironment = baseEnvironment
        self.executor = executor
        self.onDomainAttach = onDomainAttach
        self.onMarkdownForAgents = onMarkdownForAgents
        self.onProgress = onProgress
        self.publishOrigin = publishOrigin
        self.earlierVersion = earlierVersion
    }
}

extension DeployTargetContext {
    /// This context with `environment` added to ``baseEnvironment``, for a target that hands the
    /// shared publish more than its credential (`EmDashDeployTarget`'s deploy secrets, #2081).
    func adding(environment: [String: String]) -> DeployTargetContext {
        DeployTargetContext(
            siteID: siteID, siteDirectory: siteDirectory, configDirectory: configDirectory,
            currentRoutes: currentRoutes, credential: credential,
            baseEnvironment: baseEnvironment.merging(environment) { $1 }, executor: executor,
            onDomainAttach: onDomainAttach, onMarkdownForAgents: onMarkdownForAgents,
            onProgress: onProgress, publishOrigin: publishOrigin, earlierVersion: earlierVersion)
    }
}

/// A publishable destination for a site's built static output — the seam that lets
/// `DeployCommand` support hosts beyond Cloudflare (#1015). Each conformer owns everything
/// specific to its provider: credential resolution, any target-specific pre-checks, the actual
/// upload, and post-publish effects. `DeployTargetSelection` picks ``CloudflareDeployTarget`` or
/// ``GitHubPagesDeployTarget`` for a site; `EmDashDeployTarget` and `SocialWorkerProvisionTarget` wrap
/// the Cloudflare one.
///
/// `DeployCommand.deploy` calls `authorize(siteDirectory:configDirectory:)` before the shared well-known-scan and
/// build steps run, then `publish(context:)` only after those and the non-bypassable
/// `PreDeployCheck` preflight have all passed — no conformer gets a hook into the preflight gate
/// itself.
public protocol DeployTarget: Sendable {
    /// Stable identifier persisted in `Source/anglesite.json`'s `deployTarget` field (e.g.
    /// `"cloudflare"`). Read by `DeployTargetSelection` to pick the conformer a site publishes
    /// through (#1682), so it's part of the on-disk contract: renaming one re-points every site
    /// that declared it back to the Cloudflare default.
    static var id: String { get }

    /// Pre-build gate: resolves this target's credential and runs any fail-fast checks against
    /// current deployed state. Called before the well-known scan and the build, so a deploy that
    /// can't succeed never pays for either. `configDirectory` is the site's `Config/`, where
    /// the deploy markers a pre-check may consult live (#1960).
    func authorize(siteDirectory: URL, configDirectory: URL) async -> DeployTargetAuthorization

    /// Publishes the build produced by the shared spine and performs any post-publish effects.
    /// Only called after `authorize` returned `.ready`, the well-known scan passed, the build
    /// succeeded, and `PreDeployCheck` passed.
    func publish(context: DeployTargetContext) async -> DeployCommand.Result

    /// Whether this target publishes a server-rendered EmDash site (#2103) rather than a static
    /// build. `DeployCommand` refuses a site whose kind doesn't match
    /// (`SiteEditingSurfaces.deployRefusal(sourceDirectory:serverRendered:fileManager:)`).
    /// Defaults to `false`.
    var rendersOnServer: Bool { get }

    /// Pre-build step with the deploy's executor: whatever must exist before the build runs.
    /// `EmDashDeployTarget` provisions its Worker's D1, R2 and KV and writes `Config/cloudflare.config.ts`
    /// here, because the Cloudflare adapter reads that config at build time. Called after
    /// `authorize` and the well-known scan, before the build; a non-`nil` result ends the deploy
    /// with it. Defaults to doing nothing.
    func prepare(context: DeployTargetContext) async -> DeployCommand.Result?
}

extension DeployTarget {
    public var rendersOnServer: Bool { false }

    public func prepare(context: DeployTargetContext) async -> DeployCommand.Result? { nil }
}
