import Foundation

/// Resolves a site, runs a command inside `SiteAccess`, and provides user-facing dialog
/// strings. The App Intent structs are thin adapters over this; this type is fully
/// unit-testable with a fake `CommandFactory`.
///
/// A missing security-scoped grant (MAS) or a not-found site is mapped onto each command's
/// own `.failed` case so callers handle exactly one Result type per operation.
public struct SiteOperations: Sendable {
    typealias SocialWorkerAccess = @Sendable (
        _ site: SiteStore.Site,
        _ store: SiteStore,
        _ body: @Sendable @escaping (URL) async -> SocialWorkerProvisionCommand.Result
    ) async throws -> SocialWorkerProvisionCommand.Result

    private let factory: CommandFactory
    private let store: SiteStore
    private let socialWorkerAccess: SocialWorkerAccess
    /// The on-disk cached `@dwk/workers` catalog, consulted by the headless deploy path for
    /// resource composition and route claims (#708/#746). Injectable so tests can supply fixture
    /// descriptors instead of touching the real `~/Library/Application Support/Anglesite/`
    /// cache file `WorkerCatalogFetcher.cachedCatalog` reads from.
    private let cachedWorkerCatalog: @Sendable () -> [WorkerDescriptor]
    /// The open windows that publish and check sites for this type (#2616). `nil` uses `factory`'s
    /// own commands instead, whose production defaults have no container and so always fail.
    private let openSites: OpenSitePublisherRegistry?

    /// Production entry point: live commands, the shared registry, and real security-scoped
    /// access. Tests use the internal initializer instead, which additionally injects the
    /// scoped-access hop and the cached worker catalog.
    ///
    /// - Parameters:
    ///   - factory: Makes the commands that the operations run.
    ///   - store: Where sites are looked up.
    ///   - openSites: Pass `.shared` in the app, so ``deploy(site:onProgress:)`` and
    ///     ``audit(site:onProgress:)`` run in the site's open window (#2616).
    public init(
        factory: CommandFactory = LiveCommandFactory(), store: SiteStore = .shared,
        openSites: OpenSitePublisherRegistry? = nil
    ) {
        self.init(
            factory: factory,
            store: store,
            socialWorkerAccess: { site, store, body in
                try await SiteAccess.withScopedAccess(to: site, in: store, body)
            },
            openSites: openSites
        )
    }

    init(
        factory: CommandFactory,
        store: SiteStore,
        socialWorkerAccess: @escaping SocialWorkerAccess,
        cachedWorkerCatalog: @escaping @Sendable () -> [WorkerDescriptor] = { WorkerCatalogFetcher.cachedCatalog() },
        openSites: OpenSitePublisherRegistry? = nil
    ) {
        self.factory = factory
        self.store = store
        self.socialWorkerAccess = socialWorkerAccess
        self.cachedWorkerCatalog = cachedWorkerCatalog
        self.openSites = openSites
    }

    /// Resolve a site id (as carried by `SiteEntity`) to the registry's `Site`.
    public func site(id: String) async -> SiteStore.Site? {
        await store.find(id: id)
    }

    /// Whether publishing `site` would replace an earlier version its owner went back to (#2604).
    /// `nil` too when the site's folder can't be opened: ``deploy(site:onProgress:)`` then fails
    /// for that same reason, and says so.
    public func earlierVersionOnShow(site: SiteStore.Site) async -> EarlierVersionOnShow? {
        try? await SiteAccess.withScopedAccess(to: site, in: store) { url in
            await EarlierVersionOnShow.read(sourceDirectory: url, configDirectory: site.configDirectory)
        }
    }

    /// What visitors would see differently after a publish of `site` (#2757). `nil` when that can't be
    /// worked out, and when the site's folder can't be opened.
    public func publishChanges(site: SiteStore.Site) async -> PublishChanges? {
        try? await SiteAccess.withScopedAccess(to: site, in: store) { url in
            await PublishChanges.read(sourceDirectory: url, configDirectory: site.configDirectory)
        }
    }

    // MARK: Operations

    /// Publishes the site. In the app that happens in the site's open window (#2616), which has
    /// the container a publish is built in; a site that isn't open is refused with what to do.
    /// Without `openSites`, a headless deploy with the same worker composition as the GUI Deploy
    /// button (see `deployWithWorkerComposition` below). Never throws: access and lookup failures
    /// are folded into `DeployCommand.Result.failed`, per the type's one-Result-per-operation
    /// contract.
    public func deploy(site: SiteStore.Site, onProgress: ProgressHandler? = nil) async -> DeployCommand.Result {
        if let openSites {
            return await openSites.publish(siteID: site.id, onProgress: onProgress)
                ?? .failed(reason: Self.siteNotOpenReason(siteName: site.name, next: "publish again"), exitCode: nil)
        }
        do {
            return try await SiteAccess.withScopedAccess(to: site, in: store) { url in
                // #745: this headless path (App Intents/Shortcuts/Siri) has no site open to
                // migrate the site. Runs ahead of the deploy build
                // through the same `ExistingSiteMigration.run` the windowed site open uses
                // (#1962): packages and app-owned files are updated identically; only the
                // one owner-facing question (`security.txt`) defaults, to Preserve. Resolves the
                // template the same way the windowed path does (`TemplateRuntime.resolve()`, so a
                // template author's Settings override is honored on both), and never blocks the
                // deploy itself.
                await ExistingSiteMigration.runNoninteractively(
                    sourceDirectory: url,
                    configDirectory: site.configDirectory,
                    templateDirectory: TemplateRuntime.resolve().url,
                    source: "deploy:\(site.id)"
                )
                return await self.deployWithWorkerComposition(site: site, siteDirectory: url, onProgress: onProgress)
            }
        } catch let SiteAccess.AccessError.noGrant(message) {
            return .failed(reason: message, exitCode: nil)
        } catch {
            return .failed(reason: error.localizedDescription, exitCode: nil)
        }
    }

    /// Headless-deploy counterpart to `DeployModel.runDeploy`'s worker-composition wiring
    /// (#709 design §5/§8): computes the effective active worker set — settings-activated only,
    /// since this path (App Intents/Shortcuts) has no populated `SiteContentGraph` to derive
    /// component-tied activation from — and routes through `SocialWorkerProvisionCommand.provision`
    /// the same way the main Deploy button does, persisting the result on success.
    ///
    /// `onProgress` fidelity note: `SocialWorkerProvisionCommand.provision` has no milestone hook
    /// of its own (unlike `DeployCommand.deploy`, it's never been wired for one — it had no live
    /// caller before #709), so this emits the same coarse `OperationProgress.deployBuilding` /
    /// `.deployDeploying` milestones `DeployCommand.deploy` would have emitted around the
    /// build/deploy boundary, rather than `DeployCommand`'s finer per-step ones (preflight,
    /// finalizing). `SiteIntents.swift:59` is this path's one real consumer (Siri/Shortcuts
    /// progress) — dropping progress reporting to nothing would regress it; this keeps it coarser
    /// but non-silent without adding an `onProgress` parameter to `SocialWorkerProvisionCommand`
    /// itself, which would ripple into Tasks 3/4's signature and every other call site.
    private func deployWithWorkerComposition(
        site: SiteStore.Site, siteDirectory: URL, onProgress: ProgressHandler?
    ) async -> DeployCommand.Result {
        let configStore = SiteConfigStore(configDirectory: site.configDirectory)
        let settings = (try? await configStore.load()) ?? SiteSettings()
        // Resolves through the same `Source/anglesite.json` declaration (falling back to `Config/`)
        // as `DeployModel.runDeploy`'s `DeployCoordinator.planWorkerActivation` (#1172) — mirrors
        // its call, since this path doesn't otherwise go through `planWorkerActivation` (it has no
        // populated `SiteContentGraph` to build a snapshot from, see the comment above).
        let (resolvedActiveWorkerIDs, activeWorkerIDsSource) = DeployCoordinator.resolveActiveWorkerIDs(
            settings: settings, sourceDirectory: siteDirectory
        )
        var effectiveSettings = settings
        effectiveSettings.activeWorkerIDs = resolvedActiveWorkerIDs
        if let notice = DeployCoordinator.activeWorkerIDsFallbackNotice(source: activeWorkerIDsSource) {
            // Mirrors DeployModel.runDeploy's identical notice — shared text via DeployCoordinator
            // so the two paths can't drift (#708 review feedback's idiom).
            await LogCenter.shared.append(source: "deploy:\(site.id)", stream: .stdout, text: notice)
        }
        let effectiveActiveIDs = WorkerActivation.effectiveActiveIDs(settings: effectiveSettings, catalog: [], graph: nil)

        // Dynamic-route claims (#746) and resource composition (#708) both need real descriptor
        // data, which the `catalog: []` activation call above deliberately doesn't have (matching
        // the effectiveActiveIDs "settings-activated only" comment above). The on-disk cache from
        // a previous GUI fetch is the only source of that data on this headless path.
        let cachedCatalog = cachedWorkerCatalog()
        let workers = WorkerActivation.activeDescriptors(catalog: cachedCatalog, activeIDs: effectiveActiveIDs)
        let unresolvedIDs = WorkerActivation.unresolvedActiveIDs(activeIDs: effectiveActiveIDs, resolved: workers)
        if let warning = WorkerActivation.missingDescriptorWarning(unresolvedIDs: unresolvedIDs) {
            // Mirrors DeployModel.runDeploy's identical warning — shared text via
            // WorkerActivation so the two paths can't drift (#708 review feedback).
            await LogCenter.shared.append(source: "deploy:\(site.id)", stream: .stderr, text: warning)
        }
        let routeClaims: [WorkerRouteClaims.OwnedClaim]
        do {
            routeClaims = try WorkerRouteClaims.activeClaims(
                catalog: cachedCatalog, activeIDs: effectiveActiveIDs)
        } catch {
            return .failed(reason: "worker route claims are invalid: \(error)", exitCode: nil)
        }
        // #1659, #1661: adds the app-owned catalog claims whenever the social layer is
        // composed at all, before either downstream use below — see `withCatalogClaims`.
        // #2095 slice 5: the Workers Issues domain-proof route rides the same owner-attributed
        // claim list, so the `.well-known` collision check sees it.
        let tracksWorkerIssues = AppSettings.shared.tracksWorkerIssues
        let effectiveRouteClaims = WorkerComposition.withIssuesProofClaim(
            WorkerComposition.withCatalogClaims(routeClaims, workers: workers),
            workers: workers, enabled: tracksWorkerIssues)

        // Prefer the site's already-established Worker name (`.site-config`'s `CF_PROJECT_NAME`,
        // set at the first successful deploy or by a worker-name-conflict rename, #740) over
        // re-deriving one from the site's display name — mirrors `DeployModel.runDeploy`'s
        // resolution so the headless path can't silently revert a rename on every deploy.
        let existingConfig = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory)) ?? ""
        let workerSiteName = SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: existingConfig)
            ?? WorkerSiteName.derive(from: site.name)

        // #2606: `persistConfig` writes `cloudflare.config.ts` from scratch on every publish, so a setting
        // this path doesn't pass is removed from the live site. Read as one value, which
        // `DeployModel.runDeploy` builds too, so the two paths can't drift.
        let details = SitePublishDetails(settings: settings, siteDirectory: siteDirectory)
        let activitypubProvisioned = workers.contains(where: { $0.id == WorkerComposition.activitypubWorkerID })
        if activitypubProvisioned, let problem = await DeployCoordinator.activityPubActorAddressProblem(
            settings: settings, siteDirectory: siteDirectory
        ) {
            return .failed(reason: problem, exitCode: nil)
        }
        // The app asks before it publishes a handle change that would disconnect followers (#1239).
        // This path has no one to ask, so it stops instead.
        if activitypubProvisioned, let change = await DeployCoordinator.unconfirmedActivityPubHandleRename(
            settings: settings, siteDirectory: siteDirectory, configDirectory: site.configDirectory
        ) {
            return .failed(
                reason: "Your Fediverse handle would change from @\(change.from) to @\(change.to), and the people who follow you would be disconnected. Publish from Anglesite to confirm the change.",
                exitCode: nil)
        }
        let publishedHandle = DeployCoordinator.resolveEffectiveActivityPubUsername(siteDirectory: siteDirectory)
        let publishedActorSlug = ActivityPubActor.slug(siteDirectory: siteDirectory)

        onProgress?(.deployBuilding)
        onProgress?(.deployDeploying)
        let provisionResult = await factory.socialWorkerProvision().provision(
            siteID: site.id,
            siteDirectory: siteDirectory,
            configDirectory: site.configDirectory,
            siteName: workerSiteName,
            workers: workers,
            routeClaims: effectiveRouteClaims.map(\.claim),
            knownResources: settings.provisionedWorkerResources ?? .init(),
            details: details,
            // #934: this headless path (App Intents/Shortcuts/Siri) now sees the same active
            // dynamic /.well-known/ claims the GUI Deploy button already threads via
            // `DeployModel.runDeploy`'s custom deployer closure, so #744's collision check blocks
            // identically regardless of trigger.
            wellKnownDynamicClaims: WorkerRouteClaims.wellKnownClaims(effectiveRouteClaims),
            // #2095: an app-wide Developer Tools opt-in, not a site setting — mirrors
            // DeployModel.runDeploy so a headless redeploy doesn't switch Issues back off.
            issuesEnabled: tracksWorkerIssues,
            issuesProof: WorkerIssuesProof.valueForPublish(
                siteID: site.id, enabled: tracksWorkerIssues && !workers.isEmpty,
                secrets: PlatformSecretStore.make().withoutUserInteraction)
        )
        onProgress?(.deployFinalizing)

        // #1821 final review finding 1: persist the resources provisioned so far on EVERY outcome,
        // not just `.succeeded` — every `SocialWorkerProvisionCommand.Result` case carries them
        // (see that type's own doc comment), and
        // `provisionedWorkerResources` is the ONLY source of truth for "what's already been
        // created". Leaving this gated on `.succeeded` meant a failure partway through (e.g. a KV
        // create failing after D1 succeeded) lost the D1 id entirely, and the next attempt would
        // re-issue `d1 create` against a name that already exists on the account. The
        // `.succeeded`-only side effects (`lastDeployedWorkerIDs`, `communityActorURL`) stay gated
        // exactly as before — only the resources persistence itself is unconditional.
        // Read-modify-write against the store's current contents (#1960): the deploy target
        // wrote `workerProvisioned`/`workerDeployed` into the same plist during this deploy, and
        // saving the deploy-start `settings` snapshot would silently drop them.
        do {
            try await configStore.update { updated in
                updated.provisionedWorkerResources = provisionResult.resources
                if case .succeeded(let deployedURL, _, _) = provisionResult {
                    updated.lastDeployedWorkerIDs = Array(effectiveActiveIDs).sorted()
                    if activitypubProvisioned, let publishedHandle {
                        updated.lastDeployedAPUsername = publishedHandle
                    }
                    if activitypubProvisioned {
                        updated.lastDeployedAPActorSlug = publishedActorSlug
                    }
                    if details.isHostedCommunity && activitypubProvisioned {
                        // Same derivation `DeployModel.runDeploy` and `ModerationModel.ownActorURL` use —
                        // prefer the confirmed site URL (which may already carry a custom domain) over the
                        // workers.dev URL this particular deploy printed, falling back to it only before
                        // any URL has ever been recorded.
                        let communityActorSiteURL =
                            DeployCoordinator.resolveSiteURL(siteDirectory: siteDirectory).flatMap { URL(string: $0) } ?? deployedURL
                        updated.communityActorURL = ActivityPubActor.actorURL(
                            siteURL: communityActorSiteURL, siteDirectory: siteDirectory)
                    }
                }
            }
        } catch {
            // Best-effort persistence; the provisioning result is still returned below.
        }

        // #2095 slice 3: mirrors DeployModel.runDeploy. This headless path never prompts, so the
        // keychain is read without user interaction.
        if case .succeeded(let deployedURL, _, _) = provisionResult {
            let issuesSecrets = PlatformSecretStore.make().withoutUserInteraction
            await WorkerIssuesReconciler.reconcileAfterPublish(
                siteID: site.id, configDirectory: site.configDirectory,
                siteURL: DeployCoordinator.resolveSiteURL(siteDirectory: siteDirectory).flatMap { URL(string: $0) } ?? deployedURL,
                configStore: configStore,
                secrets: issuesSecrets,
                automation: .live(secrets: issuesSecrets))
        }

        return provisionResult.asDeployCommandResult
    }

    /// Runs the site's backup inside scoped access; access and lookup failures fold into
    /// `BackupCommand.Result.failed` rather than throwing.
    public func backup(site: SiteStore.Site, onProgress: ProgressHandler? = nil) async -> BackupCommand.Result {
        do {
            return try await SiteAccess.withScopedAccess(to: site, in: store) { url in
                await factory.backup().backup(siteID: site.id, siteDirectory: url, onProgress: onProgress)
            }
        } catch let SiteAccess.AccessError.noGrant(message) {
            return .failed(reason: message, exitCode: nil)
        } catch {
            return .failed(reason: error.localizedDescription, exitCode: nil)
        }
    }

    /// Checks the site. In the app that happens in the site's open window (#2616), as for
    /// ``deploy(site:onProgress:)``. Without `openSites`, runs the audit inside scoped access;
    /// access and lookup failures fold into `AuditCommand.Result.failed` (with an empty log tail,
    /// since no subprocess ever ran).
    public func audit(site: SiteStore.Site, onProgress: ProgressHandler? = nil) async -> AuditCommand.Result {
        if let openSites {
            return await openSites.check(siteID: site.id, onProgress: onProgress)
                ?? .failed(
                    reason: Self.siteNotOpenReason(siteName: site.name, next: "check it again"),
                    exitCode: nil, logTail: [])
        }
        do {
            return try await SiteAccess.withScopedAccess(to: site, in: store) { url in
                await factory.audit().audit(siteID: site.id, siteDirectory: url, onProgress: onProgress)
            }
        } catch let SiteAccess.AccessError.noGrant(message) {
            return .failed(reason: message, exitCode: nil, logTail: [])
        } catch {
            return .failed(reason: error.localizedDescription, exitCode: nil, logTail: [])
        }
    }

    /// The fixed V-2 starter pack (webmention + indieauth) this one-button "turn on social
    /// basics" operation provisions. Unlike `deployWithWorkerComposition`, this isn't driven by
    /// a site's catalog/effective-active-worker set — it's always the same two workers, matching
    /// `WorkerComposition.Feature.v2`'s pre-migration default. Fixed literals, not fetched from
    /// the `@dwk/workers` catalog, since this operation predates catalog-driven composition and
    /// has no site-settings or catalog input to derive from.
    private static let v2StarterWorkers: [WorkerDescriptor] = [
        WorkerDescriptor(
            id: "webmention", displayName: "Webmentions", description: "Outbound webmention sending",
            group: "social", binding: .settingsActivated, resources: .init(needsD1: true, needsKV: true, needsR2: false)
        ),
        WorkerDescriptor(
            id: WorkerComposition.indieauthWorkerID, displayName: "IndieAuth", description: "IndieAuth sign-in",
            group: "social", binding: .settingsActivated, resources: .init(needsD1: true, needsKV: true, needsR2: false)
        ),
    ]

    /// Provisions the fixed V-2 starter pack (`v2StarterWorkers` above) for a site — the
    /// one-button "turn on social basics" operation, deliberately independent of the site's
    /// catalog-driven active-worker set.
    public func provisionSocialWorker(site: SiteStore.Site) async -> SocialWorkerProvisionCommand.Result {
        do {
            return try await socialWorkerAccess(site, store) { url in
                // #745/#1960: mirrors `deploy(site:)` above -- this headless path (the "turn on
                // social basics" App Intent/Shortcut) is the other caller that can reach a site
                // no window has ever opened, so its deploy markers can still be in `Source/`.
                // Runs ahead of provisioning with every decision defaulted to Preserve; never
                // blocks provisioning itself.
                await ExistingSiteMigration.runNoninteractively(
                    sourceDirectory: url,
                    configDirectory: site.configDirectory,
                    templateDirectory: TemplateRuntime.bundledURL(),
                    source: "provision:\(site.id)"
                )
                return await factory.socialWorkerProvision().provision(
                    siteID: site.id,
                    siteDirectory: url,
                    configDirectory: site.configDirectory,
                    siteName: DeployCoordinator.resolveWorkerSiteName(
                        siteDirectory: url, siteID: site.id, siteName: site.name),
                    workers: Self.v2StarterWorkers
                )
            }
        } catch let SiteAccess.AccessError.noGrant(message) {
            return .failed(reason: message, exitCode: nil, resources: .init())
        } catch {
            return .failed(reason: error.localizedDescription, exitCode: nil, resources: .init())
        }
    }

    // MARK: Dialog mapping (pure)

    /// Why a site that isn't open can't be published or checked from outside its window (#2616).
    /// `next` is the last step: what to ask for again.
    static func siteNotOpenReason(siteName: String, next: String) -> String {
        "\(siteName) isn't open. Open it in Anglesite, wait for its preview to appear, then \(next)."
    }

    /// Maps a deploy result onto the sentence Siri/Shortcuts speaks or shows. Pure and static so
    /// intent tests can assert exact strings without running any operation. Worded for the owner
    /// (#2291): publishing, the safety check and the site's address — never Workers, deploys or
    /// zones. Shortcuts has no Details disclosure, so a technical reason isn't added here.
    public static func dialog(forDeploy result: DeployCommand.Result) -> String {
        switch result {
        case .succeeded(let url, _):
            return "Published to \(url.absoluteString)."
        case .blocked(let failures, _):
            return "Publishing stopped: Anglesite's safety check found \(issueCount(failures.count)) to fix first. Open the site in Anglesite to see them."
        case .workerNameConflict(let name):
            return "Publishing stopped: \(nameTakenSentence(name))"
        case .domainConfigDrift(let findings):
            return "Publishing stopped: \(driftSentence(findings.count))"
        case .failed(PublishCancellation.canceledReason, _):
            return "Publishing was canceled. Your live site didn't change."
        case .failed(let reason, _):
            return publishFailedSentence(reason)
        }
    }

    /// Why a publish failed, without the build tools' own words. These are the drawer's sentences
    /// (`OwnerFacingCopy.operation`), so keep the two in step; that copy is localized and lives in
    /// the app. Shortcuts has no Show Details, so a next step is added where the log would help.
    private static func publishFailedSentence(_ reason: String) -> String {
        switch OwnerPhrasing.operationKind(for: reason) {
        case .buildFailed:
            return "Anglesite couldn't build this site. Nothing was published, and your edits are saved. Open the site in Anglesite and choose Publish Site to see why."
        case .buildInterrupted:
            return "Building this site was interrupted. Nothing was published, and your edits are saved."
        case .publishRejected:
            return "Cloudflare didn't accept this publish. Your site online is unchanged, and your edits are saved. Open the site in Anglesite and choose Publish Site to see why."
        case .publishUnconfirmed:
            return "Anglesite couldn't confirm this publish went through — it may have already succeeded. Check again in a few minutes before trying once more."
        case .publishInterrupted:
            return "Publishing was interrupted. Your edits are saved. Try again in a few minutes."
        case .nameCheckUnavailable:
            return "Anglesite couldn't check if another site on your Cloudflare account has this site's name. Nothing was published, and your edits are saved. Check your internet connection and your Cloudflare sign-in, then publish again."
        case .safetyCheckUnavailable:
            return "Anglesite's safety check couldn't run, so nothing was published. Your edits are saved."
        case .cloudflareSignInUnreadable:
            return "Anglesite couldn't read your Cloudflare sign-in. Your edits are saved. Sign out of Cloudflare in Settings, then choose Publish Site to sign in again."
        case .canceled:
            return "Publishing was canceled."
        case .unknown:
            return "Publishing failed: \(reason)"
        }
    }

    /// Backup counterpart to `dialog(forDeploy:)` — pure result-to-sentence mapping. Names the
    /// destination as the owner knows it ("GitHub"), never the commit or the remote URL.
    public static func dialog(forBackup result: BackupCommand.Result) -> String {
        switch result {
        case .succeeded(_, _, let remote):
            return "Backed up to \(OwnerPhrasing.backupDestinationLabel(remote: remote))."
        case .noChanges:
            return "No changes to back up."
        case .blocked(let failures, _):
            let count = failures.count
            let noun = count == 1 ? "issue" : "issues"
            return "Backup stopped by Anglesite's safety check (\(count) \(noun) to fix before this site can leave your Mac). Open the site in Anglesite to see them."
        case .failed(let reason, _):
            return "Backup failed: \(reason)"
        }
    }

    /// Audit counterpart to `dialog(forDeploy:)` — says how many problems there are and how many
    /// are important, and names the checks that couldn't run, so a check that didn't happen never
    /// sounds clean.
    public static func dialog(forAudit result: AuditCommand.Result) -> String {
        switch result {
        case .succeeded(let report, _) where report.runnersExecuted.isEmpty && !report.runnersSkipped.isEmpty:
            return "Anglesite couldn't check this site: none of the checks could run. Open the site in Anglesite and choose Audit to see why."
        case .succeeded(let report, _):
            return [checkSummary(report), report.skippedSummary].compactMap { $0 }.joined(separator: " ")
        case .failed(AuditCommand.buildFailedReason, _, _):
            return "Anglesite couldn't check this site, because it didn't build. Open it in Anglesite and choose Audit to see why."
        case .failed(let reason, _, _):
            return "Anglesite couldn't check this site: \(reason)"
        }
    }

    /// "Anglesite found 3 problems. 1 is important." An `.info` finding is a suggestion, so it
    /// doesn't count as a problem.
    private static func checkSummary(_ report: AuditReport) -> String {
        func count(_ severity: AuditReport.Finding.Severity) -> Int {
            report.findings.filter { $0.severity == severity }.count
        }
        let important = count(.critical)
        let problems = important + count(.warning)
        let suggestions = count(.info)
        var sentences: [String] = []
        switch (problems, important) {
        case (0, _):
            sentences.append(report.runnersSkipped.isEmpty
                ? "Anglesite found no problems." : "Anglesite found no problems in the checks that ran.")
        case (1, 1):
            sentences.append("Anglesite found 1 important problem.")
        default:
            sentences.append("Anglesite found \(problems) problem\(problems == 1 ? "" : "s").")
            if important > 0 { sentences.append("\(important) \(important == 1 ? "is" : "are") important.") }
        }
        if suggestions > 0 {
            sentences.append("It also has \(suggestions) suggestion\(suggestions == 1 ? "" : "s").")
        }
        return sentences.joined(separator: " ")
    }

    /// Social-worker-provision counterpart to `dialog(forDeploy:)`. Always appends what was
    /// already created on the owner's Cloudflare account, including on failure — storage created
    /// before the failure survives it, and the owner should know it exists.
    public static func dialog(forSocialWorkerProvision result: SocialWorkerProvisionCommand.Result) -> String {
        switch result {
        case .succeeded(let url, let resources, _):
            return "Social features are set up. Your site is at \(url.absoluteString).\(resourceSuffix(resources))"
        case .blocked(let failures, _, let resources):
            return "Setting up social features stopped: Anglesite's safety check found \(issueCount(failures.count)) to fix first.\(resourceSuffix(resources))"
        case .workerNameConflict(let name, let resources):
            return "Setting up social features stopped: \(nameTakenSentence(name))\(resourceSuffix(resources))"
        case .domainConfigDrift(let findings, let resources):
            return "Setting up social features stopped: \(driftSentence(findings.count))\(resourceSuffix(resources))"
        case .failed(let reason, _, let resources):
            return "Setting up social features failed: \(reason).\(resourceSuffix(resources))"
        }
    }

    /// "1 issue" / "3 issues".
    private static func issueCount(_ count: Int) -> String {
        "\(count) \(count == 1 ? "issue" : "issues")"
    }

    /// A first-publish name clash, as Shortcuts says it (#2291). On the next publish started in the
    /// app, it asks when the other site can be this one (#2685), and otherwise picks a free name.
    private static func nameTakenSentence(_ name: String) -> String {
        "a site on your Cloudflare account already uses the name “\(name)”. Publish the site once from Anglesite: it asks you when that can be this same site, and otherwise Anglesite will choose a free name."
    }

    /// Declared-vs-live address settings drift (#1173), in the owner's terms.
    private static func driftSentence(_ count: Int) -> String {
        let agreement = count == 1 ? "setting on Cloudflare doesn't" : "settings on Cloudflare don't"
        return "\(count) of your address's \(agreement) match what this site expects. Open the site in Anglesite to review them."
    }

    public static func canceledDialog(operation: String, siteName: String) -> String {
        "Canceled the \(operation) of \(siteName)."
    }

    private static func resourceSuffix(_ resources: WorkerComposition.ProvisionedResources) -> String {
        var labels: [String] = []
        if resources.d1DatabaseID != nil { labels.append("a database") }
        if resources.kvNamespaceID != nil { labels.append("a data store") }
        if resources.r2BucketName != nil { labels.append("file storage") }
        guard !labels.isEmpty else { return "" }
        let list: String
        switch labels.count {
        case 1: list = labels[0]
        case 2: list = "\(labels[0]) and \(labels[1])"
        default: list = labels.dropLast().joined(separator: ", ") + ", and " + labels[labels.count - 1]
        }
        return " Already created on your Cloudflare account: \(list)."
    }
}
