import Foundation
import Synchronization

/// The steps of a publish, in order. This is the only publish sequence: Publish Site, background
/// publishing, Siri, Shortcuts, AppleScript and a paired iPhone all come here through
/// `DeployModel`, which adds what the owner sees and answers.
///
/// ``publish(_:to:with:observers:)`` goes from the site's settings to the uploaded site and what the
/// app saves about it. ``sendOut(_:deployedAt:onMilestone:)`` then sends out what a new version
/// means for others: webmentions, syndicated posts, feeds and the Fediverse outbox. The two are
/// apart because the owner can cancel in between, before anything goes out.
public struct PublishSequence: Sendable {
    /// One site, and what this publish of it may do.
    public struct Site: Sendable {
        public let id: String
        /// The display name, for the Worker of a site that was never published.
        public let name: String?
        /// The site's `Source/`.
        public let sourceDirectory: URL
        /// The site's `Config/`.
        public let configDirectory: URL
        /// The routes the site has now, for the redirects check.
        public let currentRoutes: [String]
        /// Whether the owner is there, so the keychain may ask them something.
        public let ownerIsPresent: Bool
        public let origin: PublishHistoryEntry.Origin

        public init(
            id: String, name: String?, sourceDirectory: URL, configDirectory: URL, currentRoutes: [String] = [],
            ownerIsPresent: Bool, origin: PublishHistoryEntry.Origin = .manual
        ) {
            self.id = id
            self.name = name
            self.sourceDirectory = sourceDirectory
            self.configDirectory = configDirectory
            self.currentRoutes = currentRoutes
            self.ownerIsPresent = ownerIsPresent
            self.origin = origin
        }
    }

    /// What a caller can follow while ``publish(_:to:with:observers:)`` runs. Each is called from
    /// an arbitrary context.
    public struct Observers: Sendable {
        public var onPreflight: DeployCommand.PreflightObserver?
        public var onMarkdownForAgents: DeployCommand.MarkdownForAgentsObserver?
        public var onProgress: ProgressHandler?

        public init(
            onPreflight: DeployCommand.PreflightObserver? = nil,
            onMarkdownForAgents: DeployCommand.MarkdownForAgentsObserver? = nil,
            onProgress: ProgressHandler? = nil
        ) {
            self.onPreflight = onPreflight
            self.onMarkdownForAgents = onMarkdownForAgents
            self.onProgress = onProgress
        }
    }

    /// How ``publish(_:to:with:observers:)`` ended.
    public enum Outcome: Sendable {
        /// The site's settings can't be published. Nothing was built or sent.
        case refused(reason: String)
        /// The site's Fediverse handle changed, which disconnects its followers, and the owner hasn't
        /// confirmed that (#1239). Nothing was built or sent.
        case handleChangeUnconfirmed(from: String, to: String)
        /// The publish ran. See ``Published/result`` for how it went.
        case finished(Published)
    }

    /// A publish that ran, with what ``sendOut(_:deployedAt:onMilestone:)`` and the caller need.
    public struct Published: Sendable {
        public let result: DeployCommand.Result
        /// How the custom domain came out, `nil` when the publish didn't get that far (#1077).
        public let domainAttach: CustomDomainAttachCommand.Result?
        /// Whether the site is online without Inbox Capture, because Cloudflare didn't make the storage
        /// for its messages. The next publish tries again.
        public let inboxStorageFailed: Bool
        /// The catalog and the Workers this publish used, for the offer to take over a Worker (#2685).
        public let catalog: [WorkerDescriptor]
        public let activeWorkerIDs: Set<String>
        /// The Cloudflare target this publish used, `nil` for a site that publishes elsewhere.
        public let cloudflareTarget: CloudflareDeployTarget?

        fileprivate let site: Site
        fileprivate let details: SitePublishDetails
        /// Whether the site's WebSub hub is live: its Worker is on, and its Queue exists.
        fileprivate let websubProvisioned: Bool
        fileprivate let activitypubProvisioned: Bool
    }

    /// The Fediverse handle and address that a publish serves.
    private struct ServedActor {
        /// The owner's own handle, or the one from the site's address.
        let username: String?
        let slug: String

        init(siteDirectory: URL) {
            username = DeployCoordinator.resolveEffectiveActivityPubUsername(siteDirectory: siteDirectory)
            slug = ActivityPubActor.slug(siteDirectory: siteDirectory)
        }
    }

    /// Makes the site's Fediverse keys. A test on Linux replaces it, since only a Mac can make them.
    var activityPubKeys: SocialWorkerProvisionCommand.KeyPairSource = SocialWorkerProvisionCommand.defaultKeyPairSource
    private let webmentions: WebmentionSendCommand
    private let standardSite: StandardSitePublishCommand
    private let standardSiteGraph: StandardSiteGraphPublishCommand
    private let posse: POSSESyndicationCommand
    private let websubPing: WebSubPublishPing
    private let outboxBackfill: ActivityPubOutboxBackfill
    private let secrets: any SecretStore
    private let contentGraph: SiteContentGraph
    private let workerCatalog: @Sendable () async -> [WorkerDescriptor]
    private let conformance: @Sendable () async -> WorkersConformanceStatus
    private let logCenter: LogCenter

    /// - Parameters:
    ///   - webmentions: Tells the sites that a new version links to.
    ///   - standardSite: Writes the Standard.site records of the site and its posts.
    ///   - standardSiteGraph: Writes a Standard.site subscription record for each blog in the site's blogroll.
    ///   - posse: Copies new posts to the owner's other accounts.
    ///   - websubPing: Tells the hub of the site's feeds that they changed.
    ///   - outboxBackfill: Fills the site's Fediverse outbox from its posts.
    ///   - secrets: The owner's keychain. A publish without the owner reads it without asking.
    ///   - contentGraph: The site's pages, which turn on the Workers that their components need.
    ///   - workerCatalog: The current `@dwk/workers` catalog.
    ///   - conformance: The conformance status that the log mentions. Never stops a publish.
    ///   - logCenter: Where the steps log what they do.
    public init(
        webmentions: WebmentionSendCommand, standardSite: StandardSitePublishCommand,
        standardSiteGraph: StandardSiteGraphPublishCommand, posse: POSSESyndicationCommand,
        websubPing: WebSubPublishPing, outboxBackfill: ActivityPubOutboxBackfill,
        secrets: any SecretStore, contentGraph: SiteContentGraph,
        workerCatalog: @escaping @Sendable () async -> [WorkerDescriptor],
        conformance: @escaping @Sendable () async -> WorkersConformanceStatus = {
            await WorkersConformanceFetcher.productionBounded().status()
        },
        logCenter: LogCenter = .shared
    ) {
        self.webmentions = webmentions
        self.standardSite = standardSite
        self.standardSiteGraph = standardSiteGraph
        self.posse = posse
        self.websubPing = websubPing
        self.outboxBackfill = outboxBackfill
        self.secrets = secrets
        self.contentGraph = contentGraph
        self.workerCatalog = workerCatalog
        self.conformance = conformance
        self.logCenter = logCenter
    }

    // MARK: To the uploaded site

    /// Publishes `site` to `target`, and saves what the publish made and served.
    ///
    /// - Parameters:
    ///   - site: The site to publish, and what this publish of it may do.
    ///   - target: Where the site publishes. The caller resolves it once for each publish, because the
    ///     owner can change it in Website Settings while this runs (#1682).
    ///   - executor: Runs the build, the safety check and the upload. Making the Worker's storage uses
    ///     the same one, so all of a publish happens in the same container.
    ///   - observers: What the caller follows while this runs.
    public func publish(
        _ site: Site, to target: any DeployTarget, with executor: any DeployExecutor, observers: Observers = Observers()
    ) async -> Outcome {
        await logCenter.step(
            "publish", source: "deploy:\(site.id)", including: DeployCoordinator.setupLogSources(siteID: site.id)
        ) {
            await publishSteps(site, to: target, with: executor, observers: observers)
        }
    }

    private func publishSteps(
        _ site: Site, to target: any DeployTarget, with executor: any DeployExecutor, observers: Observers
    ) async -> Outcome {
        // The steps below make and publish a Cloudflare Worker. Without this, a site on another host stops
        // later for want of a Cloudflare token, which a sign-in can't put right.
        guard target is CloudflareDeployTarget else {
            return await refuse(Self.otherHostReason, siteID: site.id)
        }
        // Before the steps below make anything in the owner's Cloudflare account.
        if let reason = SharedSiteUpdater.refusalOfOwnPublish(configDirectory: site.configDirectory)
            ?? WebsiteProof.refusalOfPublish(configDirectory: site.configDirectory) {
            return await refuse(reason, siteID: site.id)
        }
        let configStore = SiteConfigStore(configDirectory: site.configDirectory)
        let settings = (try? await configStore.load()) ?? SiteSettings()
        let catalog = await workerCatalog()
        let plan = await DeployCoordinator.planWorkerActivation(
            siteID: site.id, siteDirectory: site.sourceDirectory, settings: settings, catalog: catalog,
            contentGraph: contentGraph)
        await logPlan(plan, siteID: site.id)

        // The active Workers' dynamic routes (#746). A malformed path, or two Workers that claim the
        // same one, stops the publish: a Worker must not go live with other routes than its catalog
        // entry says.
        let tracksWorkerIssues = AppSettings.shared.tracksWorkerIssues
        let routeClaims: [WorkerRouteClaims.OwnedClaim]
        do {
            // The app's own routes (#1659, #1661) and the Workers Issues proof (#2095) are in the same
            // list, so the `.well-known` collision check sees them.
            routeClaims = WorkerComposition.withIssuesProofClaim(
                WorkerComposition.withCatalogClaims(
                    try WorkerRouteClaims.activeClaims(catalog: catalog, activeIDs: plan.effectiveActiveIDs),
                    workers: plan.workers),
                workers: plan.workers, enabled: tracksWorkerIssues)
        } catch {
            return await refuse("worker route claims are invalid: \(error)", siteID: site.id)
        }

        let hasActivityPub = plan.workers.contains { $0.id == WorkerComposition.activitypubWorkerID }
        if hasActivityPub {
            // A changed actor address loses every follower (#2684), so there is nothing to confirm.
            if let reason = await DeployCoordinator.activityPubActorAddressProblem(
                settings: settings, siteDirectory: site.sourceDirectory) {
                return await refuse(reason, siteID: site.id)
            }
            // Before any Cloudflare call, so nothing is made or published under a handle that the
            // owner hasn't confirmed (#1239).
            if let change = await DeployCoordinator.unconfirmedActivityPubHandleRename(
                settings: settings, siteDirectory: site.sourceDirectory, configDirectory: site.configDirectory) {
                return .handleChangeUnconfirmed(from: change.from, to: change.to)
            }
        }

        // Every per-site setting the Worker is composed with (#2606).
        let details = SitePublishDetails(settings: settings, siteDirectory: site.sourceDirectory)
        // Read with them, before the upload: the owner can change either while this publish runs, and
        // the next publish must compare with what this one serves (#1239, #2684).
        let actor = hasActivityPub ? ServedActor(siteDirectory: site.sourceDirectory) : nil
        // Before the build, so a first publish already carries the Standard.site verification
        // links. The records themselves are written in `sendOut`.
        await standardSite.prepareIdentity(
            siteID: site.id, siteDirectory: site.sourceDirectory, configDirectory: site.configDirectory)

        let siteSecrets: any SecretStore = site.ownerIsPresent ? secrets : secrets.withoutUserInteraction
        let cloudflareTarget = target as? CloudflareDeployTarget
        let domainAttach = Kept<CustomDomainAttachCommand.Result?>(nil)
        let inboxStorageFailed = Kept(false)
        let provisioned = await provisionCommand(for: cloudflareTarget, executor: executor, secrets: siteSecrets)
            .provision(
                siteID: site.id,
                siteDirectory: site.sourceDirectory,
                configDirectory: site.configDirectory,
                // The site's own Worker name before one made from its display name, so a rename holds
                // (#740).
                siteName: DeployCoordinator.resolveWorkerSiteName(
                    siteDirectory: site.sourceDirectory, siteID: site.id, siteName: site.name),
                workers: plan.workers,
                routeClaims: routeClaims.map(\.claim),
                knownResources: settings.provisionedWorkerResources ?? .init(),
                details: details,
                wellKnownDynamicClaims: WorkerRouteClaims.wellKnownClaims(routeClaims),
                // On every publish (#2095): `cf` turns Issues off whenever the config omits the key.
                issuesEnabled: tracksWorkerIssues,
                issuesProof: WorkerIssuesProof.valueForPublish(
                    siteID: site.id, enabled: tracksWorkerIssues && !plan.workers.isEmpty, secrets: siteSecrets),
                currentRoutes: site.currentRoutes,
                onPreflight: observers.onPreflight,
                onDomainAttach: { domainAttach.set($0) },
                onMarkdownForAgents: observers.onMarkdownForAgents,
                onInboxStorageFailed: { inboxStorageFailed.set(true) },
                onProgress: observers.onProgress,
                publishOrigin: site.origin)

        var websubProvisioned = false
        if case .succeeded(let deployedURL, let resources, _) = provisioned {
            await save(
                resources: resources, deployedURL: deployedURL, site: site, details: details, plan: plan,
                actor: actor, configStore: configStore, secrets: siteSecrets)
            websubProvisioned = plan.workers.contains { $0.id == WorkerComposition.websubWorkerID }
                && resources.websubQueueName != nil
        } else {
            // Also after a publish that stopped halfway (#1821): the settings are the only record of
            // what is already made on the account, and without it the next publish makes it again.
            // Best-effort: the next publish also finds the resources by name.
            let resources = provisioned.resources
            _ = try? await configStore.update { @Sendable in $0.provisionedWorkerResources = resources }
        }

        let result = provisioned.asDeployCommandResult
        await logFailure(of: result, siteID: site.id)
        return .finished(Published(
            result: result, domainAttach: domainAttach.value,
            inboxStorageFailed: inboxStorageFailed.value,
            catalog: catalog, activeWorkerIDs: plan.effectiveActiveIDs, cloudflareTarget: cloudflareTarget,
            site: site, details: details, websubProvisioned: websubProvisioned, activitypubProvisioned: hasActivityPub))
    }

    private func logPlan(_ plan: DeployCoordinator.WorkerActivationPlan, siteID: String) async {
        let source = "deploy:\(siteID)"
        if !plan.removedIDs.isEmpty {
            await logCenter.append(
                source: source, level: .info,
                text: "Deactivating workers: \(plan.removedIDs.sorted().joined(separator: ", "))")
        }
        if let notice = DeployCoordinator.activeWorkerIDsFallbackNotice(source: plan.activeWorkerIDsSource) {
            await logCenter.append(source: source, level: .info, text: notice)
        }
        if let warning = WorkerActivation.missingDescriptorWarning(unresolvedIDs: plan.unresolvedIDs) {
            await logCenter.append(source: source, level: .warn, text: warning)
        }
        // Advice only (#359). A status that can't be fetched is an empty one.
        if let advisory = WorkerActivation.conformanceAdvisory(
            activeIDs: plan.effectiveActiveIDs, conformance: await conformance()) {
            await logCenter.append(source: source, level: .info, text: advisory)
        }
    }

    /// Owner text already, so it is shown as it stands.
    static let otherHostReason = "Anglesite can't publish to GitHub Pages yet. Nothing was published, and your edits are saved. To publish this site, choose Cloudflare in its Settings, under Website ▸ Other Hosts."

    /// Says in the log why the site isn't online, so that this doesn't depend on how a tool words it.
    private func logFailure(of result: DeployCommand.Result, siteID: String) async {
        let (level, text): (ConsoleLevel, String)
        switch result {
        case .failed(PublishCancellation.canceledReason, _): (level, text) = (.info, PublishCancellation.canceledReason)
        case .failed(let reason, _): (level, text) = (.error, reason)
        case .blocked(let failures, _):
            // Only the kind of each problem: a message can name what must not leave the Mac.
            let kinds = Set(failures.map(\.category.rawValue)).sorted().joined(separator: ", ")
            (level, text) = (.error, "the safety check stopped the publish: \(kinds)")
        case .workerNameConflict(let name):
            (level, text) = (.error, "the Cloudflare account already has a Worker named \(name)")
        case .domainConfigDrift(let findings):
            (level, text) = (.error, "the domain's settings on Cloudflare don't match the site's: \(findings.count) difference(s)")
        case .succeeded: return
        }
        await logCenter.append(source: "deploy:\(siteID)", level: level, text: text)
    }

    private func refuse(_ reason: String, siteID: String) async -> Outcome {
        await logCenter.append(source: "deploy:\(siteID)", level: .error, text: reason)
        return .refused(reason: reason)
    }

    /// The command that makes the Worker's storage and publishes. It builds a target of its own from
    /// the seams here, so every one comes from `target`: the storage and the upload then use the same
    /// account, and a test's fake target stands in for both (#1821).
    ///
    /// Without a Cloudflare target (a GitHub Pages site, #1682) there is no token, and the publish
    /// says so.
    private func provisionCommand(
        for target: CloudflareDeployTarget?, executor: any DeployExecutor, secrets: any SecretStore
    ) -> SocialWorkerProvisionCommand {
        SocialWorkerProvisionCommand(
            tokenSource: {
                guard let target else { return nil }
                return try await target.tokenSource()
            },
            executor: executor,
            keyPairSource: activityPubKeys,
            signInSecretStore: secrets,
            workerScriptNamesSource: { token in
                guard let target else { return [] }
                return try await target.workerScriptNamesSource(token)
            },
            accountIDSource: { token in
                guard let target else { return nil }
                return await target.accountIDSource(token)
            },
            durableObjectClassesSource: { accountID, workerName, apiToken in
                guard let target else { return [] }
                return try await target.durableObjectClassesSource(accountID, workerName, apiToken)
            },
            customDomainAttachCommand: target?.customDomainAttachCommand ?? CustomDomainAttachCommand(),
            markdownForAgentsCommand: target?.markdownForAgentsCommand ?? MarkdownForAgentsCommand(),
            domainConfigDriftSource: { declared, hostname, apiToken in
                guard let target else { return [] }
                return try await target.domainConfigDriftSource(declared, hostname, apiToken)
            },
            publishHistoryRecorder: target?.publishHistoryRecorder,
            oldAddressPublisher: target?.oldAddressPublisher)
    }

    /// Saves what a finished publish made and served, and tells the Workers Issues relay.
    private func save(
        resources: WorkerComposition.ProvisionedResources, deployedURL: URL, site: Site, details: SitePublishDetails,
        plan: DeployCoordinator.WorkerActivationPlan, actor: ServedActor?, configStore: SiteConfigStore,
        secrets: any SecretStore
    ) async {
        // The address on the site's own domain, as `ModerationModel.ownActorURL` has it, and not the
        // workers.dev address that this upload printed (#1263). The printed one serves only until
        // an address is saved.
        let siteURL = DeployCoordinator.resolveSiteURL(siteDirectory: site.sourceDirectory)
            .flatMap(URL.init(string:)) ?? deployedURL
        await DeployCoordinator.persistProvisionedResources(
            configStore: configStore,
            // An EmDash site's Worker doesn't serve Micropub, so it isn't saved as deployed (#2165).
            effectiveActiveIDs: EmDashSocialComposition.deployedIDs(
                effectiveActiveIDs: plan.effectiveActiveIDs,
                serverRenderedDeploy: SiteEditingSurfaces.forSourceDirectory(site.sourceDirectory).serverRenderedDeploy),
            resources: resources,
            // The handle and address this publish serves, which the next one is compared with.
            apUsername: actor?.username,
            apActorSlug: actor?.slug,
            communityActorURL: details.isHostedCommunity && actor != nil
                ? ActivityPubActor.actorURL(siteURL: siteURL, siteDirectory: site.sourceDirectory) : nil)
        // Best-effort (#2095): the outcome goes to the Debug pane and the settings.
        await WorkerIssuesReconciler.reconcileAfterPublish(
            siteID: site.id, configDirectory: site.configDirectory, siteURL: siteURL, configStore: configStore,
            secrets: secrets, logCenter: logCenter, automation: .live(secrets: secrets))
    }

    // MARK: After the upload

    /// Sends out what a new version of the site means for others, in the order that
    /// ``DeployCoordinator/runPostDeploySequencing(onMilestone:sendWebmentions:publishStandardSite:publishStandardSiteGraph:syndicate:notifySubscribers:backfillActivityPubOutbox:pushContactsAllowlist:pushVouchTrustList:)``
    /// has. Each step is best-effort. Call it only for a publish that succeeded.
    ///
    /// Runs on the caller's actor, so `onMilestone` can change what the owner sees.
    ///
    /// - Parameters:
    ///   - published: What ``publish(_:to:with:observers:)`` finished.
    ///   - deployedURL: The address that the upload printed.
    ///   - onMilestone: Called as each step starts.
    public nonisolated(nonsending) func sendOut(
        _ published: Published, deployedAt deployedURL: URL, onMilestone: (OperationProgress) -> Void
    ) async {
        let site = published.site
        // What goes out about the site's posts names its own domain (#2680).
        let address = published.details.socialAddress(deployedAt: deployedURL)
        let otherAddresses = [deployedURL] + [DeployCoordinator.resolveSiteURL(siteDirectory: site.sourceDirectory)]
            .compactMap { $0.flatMap(URL.init(string:)) }
        await DeployCoordinator.runPostDeploySequencing(
            onMilestone: onMilestone,
            sendWebmentions: {
                await webmentions.send(
                    siteID: site.id, siteDirectory: site.sourceDirectory, configDirectory: site.configDirectory,
                    siteBase: address, otherAddresses: otherAddresses)
            },
            publishStandardSite: {
                await standardSite.publish(
                    siteID: site.id, siteDirectory: site.sourceDirectory, configDirectory: site.configDirectory)
            },
            publishStandardSiteGraph: {
                await standardSiteGraph.publish(
                    siteID: site.id, siteDirectory: site.sourceDirectory, configDirectory: site.configDirectory)
            },
            syndicate: {
                await posse.syndicate(
                    siteID: site.id, siteDirectory: site.sourceDirectory, configDirectory: site.configDirectory,
                    siteBase: address, keyBase: deployedURL)
            },
            notifySubscribers: {
                // Only when the site's hub is live (#361). The hub allows topics at the Worker's
                // SITE_URL, or at the printed address while it has none.
                guard published.websubProvisioned else { return }
                _ = await websubPing.notify(
                    siteURL: published.details.siteURL ?? deployedURL.absoluteString, source: "websub:\(site.id)")
            },
            backfillActivityPubOutbox: {
                await backfillOutbox(published, address: address, deployedURL: deployedURL)
            },
            pushContactsAllowlist: {
                await ContactsAllowlistSync.pushIfConfigured(configDirectory: site.configDirectory, secretStore: secrets)
            },
            pushVouchTrustList: {
                await BlogrollTrustSync.pushIfConfigured(
                    siteDirectory: site.sourceDirectory, configDirectory: site.configDirectory, secretStore: secrets)
            })
    }

    private func backfillOutbox(_ published: Published, address: URL, deployedURL: URL) async {
        let site = published.site
        guard published.activitypubProvisioned else {
            ActivityPubOutboxLedger.recordPublishWithoutOutbox(in: site.configDirectory)
            return
        }
        _ = await outboxBackfill.backfill(
            siteID: site.id, siteDirectory: site.sourceDirectory, configDirectory: site.configDirectory,
            siteBase: address, secretStore: secrets,
            confirmAddress: {
                // `cf` has just printed the other address. The domain comes from a file, and the
                // owner may have lost it since.
                guard address != deployedURL else { return true }
                guard let target = published.cloudflareTarget, let token = try? await target.tokenSource()
                else { return false }
                return await target.customDomainAttachCommand.leadsToSite(
                    address, siteDirectory: site.sourceDirectory, apiToken: token,
                    source: "activitypub-backfill:\(site.id)")
            })
    }
}

/// Keeps what the publish reported, until the publish returns.
private final class Kept<Value: Sendable>: Sendable {
    private let kept: Mutex<Value>
    init(_ value: Value) { kept = Mutex(value) }
    var value: Value { kept.withLock { $0 } }
    func set(_ value: Value) { kept.withLock { $0 = value } }
}
