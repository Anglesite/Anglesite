import Foundation

/// Provisions the per-site Cloudflare Worker resources used by the V-2 social layer, then
/// publishes through ``DeployCommand`` so build and pre-deploy security checks stay in path.
///
/// This is the app-side integration seam for `@dwk/workers`: it creates the backing Cloudflare
/// resources with `cf`, writes a concrete `cloudflare.config.ts`, then asks the existing deploy
/// pipeline to build, scan, and deploy the composed Worker.
/// The Worker source itself stays in the template's `worker/worker.ts`; when the upstream
/// `@dwk/*` packages are stable, that file is the only protocol-specific piece that needs to
/// grow imports and route handlers.
public actor SocialWorkerProvisionCommand {
    /// Outcome of one `provision()` run. Every case carries the `resources` provisioned so far
    /// because provisioning is incremental and resumable: a failure partway through must not lose
    /// the D1/KV/R2/Queue ids already created, or a retry would re-create them.
    public enum Result: Sendable, Equatable {
        /// Provisioning and the downstream deploy both completed; `url` is the live Worker URL.
        case succeeded(url: URL, resources: WorkerComposition.ProvisionedResources, duration: TimeInterval)
        /// The pre-deploy security gate (``PreDeployCheck``) refused the deploy. Resources were
        /// still provisioned — the shared deploy spine's build+`PreDeployCheck` scan now runs
        /// *before* `publish(context:)` (and thus before this command's own resource creation),
        /// so a fresh provisioning attempt that blocks here typically has no resources yet;
        /// `resources` still rides along for the (less common) case where a prior partial attempt
        /// already created some.
        case blocked(failures: [PreDeployCheck.ScanFailure], warnings: [PreDeployCheck.ScanWarning], resources: WorkerComposition.ProvisionedResources)
        /// The candidate Worker name is already in use on the connected Cloudflare account by a
        /// project this site's own local config doesn't already claim as its own
        /// (`SiteSettings.workerDeployed`/`.workerProvisioned` in `Config/settings.plist`, #1960) — mirrors
        /// `DeployCommand.Result.workerNameConflict` rather than collapsing it, so callers can
        /// drive the same rename-and-retry UX (#740). Checked at the very start of `provision()`,
        /// before any `cf` call runs against the name, so a genuine collision is caught before
        /// this site's own D1/KV/R2/secret provisioning could touch a foreign project (#1075).
        case workerNameConflict(name: String, resources: WorkerComposition.ProvisionedResources)
        /// Mirrors `DeployCommand.Result.domainConfigDrift` (#1173) — the downstream deploy's
        /// declared-vs-live check found drift. This check runs in `authorize(siteDirectory:configDirectory:)`,
        /// before any of this command's own resource creation (`publish(context:)` is only
        /// reached once `authorize` returns `.ready`), so a fresh provisioning attempt that hits
        /// drift here typically has no resources yet; `resources` still rides along, same as
        /// `.blocked`, for the case where a prior partial attempt already created some.
        case domainConfigDrift(findings: [DomainConfigAudit.Finding], resources: WorkerComposition.ProvisionedResources)
        /// A `cf` call, or the downstream deploy failed. `exitCode` is `nil` when
        /// the process couldn't run at all (as opposed to running and exiting non-zero).
        case failed(reason: String, exitCode: Int32?, resources: WorkerComposition.ProvisionedResources)
    }

    /// Re-exported from ``DeployCommand`` so both commands share one token-resolution seam
    /// (Keychain in production, injected values in tests).
    public typealias TokenSource = CloudflareDeployTarget.TokenSource
    /// Resolves the Cloudflare account id that owns a token — used only by inbox-capture
    /// provisioning (#764) to persist the id `InboxSubmissionSync` needs later. `nil` on any
    /// resolution failure (mirrors `MicropubContentSync`'s/`ReceivedInteractionSync`'s existing
    /// private `resolveAccountID` helpers, which return an optional rather than throwing — a
    /// missing account id here fails the *step* via a nil-check, not this closure itself). Reused
    /// from `CloudflareDeployTarget` (like `TokenSource` above) rather than a second, independent
    /// definition of the same shape.
    public typealias AccountIDSource = CloudflareDeployTarget.AccountIDSource
    /// Produces (generating and persisting on first call, per site) the ActivityPub actor's
    /// signing keypair and publish token. Defaults to the real Keychain via
    /// `ActivityPubKeyProvisioning`; tests inject a fake to avoid touching the real login
    /// keychain and to control the returned values deterministically.
    public typealias KeyPairSource = @Sendable (_ siteID: String) throws -> ActivityPubKeyProvisioning.Secrets
    /// Produces (generating and persisting on first call, per site) the Solid-OIDC OP's ES256
    /// signing key as a JSON private JWK. Defaults to the real Keychain via
    /// `SolidOidcKeyProvisioning`; tests inject a fake to avoid touching the real login keychain
    /// and to control the returned value deterministically — mirrors `KeyPairSource` exactly.
    public typealias SolidOidcSigningKeySource = @Sendable (_ siteID: String) throws -> String
    /// Produces (generating and persisting on first call, per site) `@dwk/webdav`'s app-password
    /// hashing pepper. Defaults to the real Keychain via `SolidOidcKeyProvisioning`; tests inject
    /// a fake, mirroring `KeyPairSource`/`SolidOidcSigningKeySource`.
    public typealias WebdavPepperSource = @Sendable (_ siteID: String) throws -> String

    /// The Cloudflare API token seam this command was constructed with. `nonisolated` (and
    /// public) so callers can reuse the exact same token source for related calls without
    /// hopping onto the actor.
    public nonisolated let tokenSource: TokenSource
    private let executor: any DeployExecutor
    private let keyPairSource: KeyPairSource
    private let solidOidcSigningKeySource: SolidOidcSigningKeySource
    private let webdavPepperSource: WebdavPepperSource
    private let signInSecretStore: any SecretStore
    private let workerScriptNamesSource: CloudflareDeployTarget.WorkerScriptNamesSource
    private let accountIDSource: AccountIDSource
    /// Forwarded into the internal `CloudflareDeployTarget` (#2081). Internal, like
    /// `publishHistoryRecorder`, so a test can check that ``LiveCommandFactory`` passes the live one.
    nonisolated let durableObjectClassesSource: CloudflareDeployTarget.DurableObjectClassesSource
    private let customDomainAttachCommand: CustomDomainAttachCommand
    private let markdownForAgentsCommand: MarkdownForAgentsCommand
    private let domainConfigDriftSource: CloudflareDeployTarget.DomainConfigDriftSource
    private let emdashEncryptionKeySource: EmDashDeployTarget.EncryptionKeySource
    /// Forwarded into the internal `CloudflareDeployTarget` (#2213). Internal so a test can check
    /// that ``LiveCommandFactory`` passes one (#2604).
    nonisolated let publishHistoryRecorder: PublishHistoryRecorder?
    /// Forwarded into the internal `CloudflareDeployTarget` (#2693). Internal like the recorder.
    nonisolated let oldAddressPublisher: OldAddressPublisher?

    /// Creates a provisioner. Every dependency defaults to its production conformer; tests (and
    /// `DeployModel`, which threads its own executor) override only the seams they need.
    public init(
        tokenSource: @escaping TokenSource = CloudflareDeployTarget.keychainTokenSource,
        executor: any DeployExecutor = HostDeployExecutor(),
        keyPairSource: @escaping KeyPairSource = SocialWorkerProvisionCommand.defaultKeyPairSource,
        solidOidcSigningKeySource: @escaping SolidOidcSigningKeySource = SocialWorkerProvisionCommand.defaultSolidOidcSigningKeySource,
        webdavPepperSource: @escaping WebdavPepperSource = SocialWorkerProvisionCommand.defaultWebdavPepperSource,
        /// Keeps the secrets for signing in to the site (#2707, `OwnerSignIn`).
        signInSecretStore: any SecretStore = PlatformSecretStore.make(),
        workerScriptNamesSource: @escaping CloudflareDeployTarget.WorkerScriptNamesSource = CloudflareDeployTarget.defaultWorkerScriptNames,
        /// Same seam shape as `workerScriptNamesSource`; only used by the inbox-capture block
        /// (#764) to persist the owning account id.
        accountIDSource: @escaping AccountIDSource = SocialWorkerProvisionCommand.defaultAccountIDSource,
        /// Mirrors `CloudflareDeployTarget.durableObjectClassesSource` (#2081): none unless a caller
        /// passes one, as `DeployModel` and `LiveCommandFactory` do.
        durableObjectClassesSource: @escaping CloudflareDeployTarget.DurableObjectClassesSource = { _, _, _ in [] },
        /// Exposed like `workerScriptNamesSource`/`accountIDSource` (#1821 final review finding 2)
        /// so a caller building a parallel `CloudflareDeployTarget` alongside a resolved one
        /// (`DeployModel.runDeploy`) forwards the exact same seam into `provision()`'s internal
        /// target instead of silently defaulting to production and diverging from a test's
        /// injected fake — see `CloudflareDeployTarget.customDomainAttachCommand`'s own doc.
        customDomainAttachCommand: CustomDomainAttachCommand = CustomDomainAttachCommand(),
        /// Same rationale as `customDomainAttachCommand` — mirrors
        /// `CloudflareDeployTarget.markdownForAgentsCommand`.
        markdownForAgentsCommand: MarkdownForAgentsCommand = MarkdownForAgentsCommand(),
        /// Same rationale as `customDomainAttachCommand` — mirrors
        /// `CloudflareDeployTarget.domainConfigDriftSource`. This is the seam the "authorize
        /// checks domain-drift before provisioning" behavior (#1173) depends on; forwarding it is
        /// what lets a test's injected fake actually govern `provision()`'s internal target.
        domainConfigDriftSource: @escaping CloudflareDeployTarget.DomainConfigDriftSource = CloudflareDeployTarget.defaultDomainConfigDriftSource,
        /// An EmDash site's `EMDASH_ENCRYPTION_KEY` (#2103), for `EmDashDeployTarget`.
        emdashEncryptionKeySource: @escaping EmDashDeployTarget.EncryptionKeySource = EmDashDeployTarget.defaultEncryptionKeySource,
        /// Mirrors `CloudflareDeployTarget.publishHistoryRecorder` (#2213): `nil` (no publish
        /// history, no network) unless a caller passes one, as `DeployModel` and
        /// `LiveCommandFactory` do.
        publishHistoryRecorder: PublishHistoryRecorder? = nil,
        /// Mirrors `CloudflareDeployTarget.oldAddressPublisher` (#2693), with the same callers.
        oldAddressPublisher: OldAddressPublisher? = nil
    ) {
        self.tokenSource = tokenSource
        self.executor = executor
        self.keyPairSource = keyPairSource
        self.solidOidcSigningKeySource = solidOidcSigningKeySource
        self.webdavPepperSource = webdavPepperSource
        self.signInSecretStore = signInSecretStore
        self.workerScriptNamesSource = workerScriptNamesSource
        self.accountIDSource = accountIDSource
        self.durableObjectClassesSource = durableObjectClassesSource
        self.customDomainAttachCommand = customDomainAttachCommand
        self.markdownForAgentsCommand = markdownForAgentsCommand
        self.domainConfigDriftSource = domainConfigDriftSource
        self.emdashEncryptionKeySource = emdashEncryptionKeySource
        self.publishHistoryRecorder = publishHistoryRecorder
        self.oldAddressPublisher = oldAddressPublisher
    }

    /// Provisions every Cloudflare resource the active workers need (D1, KV, R2, Queues,
    /// secrets), writes `cloudflare.config.ts`, then hands off to `DeployCommand` (via
    /// `SocialWorkerProvisionTarget`) to build, scan, and publish. Idempotent and resumable: each
    /// resource is created only if not already known (from `knownResources`), and config is
    /// persisted after every successful step so a failure partway through never loses ids already
    /// created.
    public func provision(
        siteID: String,
        siteDirectory: URL,
        /// The site's `Config/` directory — where `cloudflare.config.ts` and the deploy markers live
        /// (#1960) — forwarded to `DeployCommand.deploy`, which also uses it for route-coverage
        /// scanning and the deployed-routes snapshot write (#530).
        configDirectory: URL,
        siteName: String,
        workers: [WorkerDescriptor],
        /// Effective active dynamic-route claims (#746), pre-validated via
        /// `WorkerRouteClaims.activeClaims`. Written into `cloudflare.config.ts` as selective
        /// `[assets].run_worker_first` patterns; empty = no worker-first routes.
        routeClaims: [WorkerRouteClaim] = [],
        /// Resources already known from `SiteSettings.provisionedWorkerResources` (#709) — the
        /// sole source of truth for already-provisioned resource ids. Durable across a worker
        /// being deactivated (which drops its binding block from the generated `cloudflare.config.ts`)
        /// and later reactivated. The default (`.init()`, all-nil) means no resources are known
        /// yet, so every one needed by the active workers is (re-)created.
        knownResources: WorkerComposition.ProvisionedResources = .init(),
        /// The site's best-known public URL (`.site-config`'s `DOMAIN`/`SITE_DOMAIN`/`SITE_URL`,
        /// via `DeployCoordinator.resolveSiteURL`), threaded into `WorkerComposition`'s `SITE_URL`
        /// var. `nil` on a first-ever deploy before any host is known — the composed Worker
        /// degrades gracefully (worker.ts no-ops the queue consumer without it).
        siteURL: String? = nil,
        /// The site's display name (`SiteSettings.displayName`), threaded into the ActivityPub
        /// actor's `AP_DISPLAY_NAME` var via `WorkerComposition.compose`. `nil` when
        /// unknown — the composed Worker's actor document then falls back to a fixed generic
        /// name (`worker.ts`'s concern, not this function's).
        displayName: String? = nil,
        /// The site's ActivityPub handle override (`.site-config`'s `AP_USERNAME`, #1239 —
        /// `DeployCoordinator.resolveActivityPubUsername`), threaded into `AP_USERNAME` via
        /// `WorkerComposition.compose`. `nil` when unset — the composed Worker's
        /// `preferredUsername` then falls back to deriving one from the serving hostname
        /// (`worker.ts`'s concern, not this function's).
        apUsername: String? = nil,
        /// The site's ActivityPub avatar (`DeployCoordinator.resolveActivityPubIcon`, #1771 —
        /// `.site-config`'s `AP_ICON` override or the site's `apple-touch-icon.png`), threaded
        /// into `AP_ICON` via `WorkerComposition.compose`. `nil` when the site has
        /// no image — the composed Worker's actor document then carries no `icon` (`worker.ts`'s
        /// concern, not this function's).
        apIcon: String? = nil,
        /// Actor IRIs of the owner's old Fediverse accounts (``MovedFromAccounts``, #2568),
        /// threaded into `AP_ALSO_KNOWN_AS` via `WorkerComposition.compose`.
        alsoKnownAs: [String] = [],
        /// The bio, banner and links of the Fediverse profile (``FediverseProfile``, #2671),
        /// threaded into `AP_PROFILE` via `WorkerComposition.compose`.
        apProfile: String? = nil,
        /// The last part of an older actor's address and whether it keeps its shared inbox
        /// (``ActivityPubActor``, #2684), threaded into `AP_ACTOR_SLUG` and `AP_SHARED_INBOX` via
        /// `WorkerComposition.compose`.
        apActorSlug: String? = nil,
        apSharedInbox: Bool = false,
        /// Since when apps that can't make a DPoP-bound token may sign in (``PostingAppAccess``,
        /// #2686), threaded into `INDIEAUTH_BEARER_TOKENS_SINCE` via
        /// `WorkerComposition.compose`.
        bearerTokensSince: String? = nil,
        /// Since when Mastodon apps may also make changes (``MastodonAppAccess``), threaded into
        /// `MASTODON_API_WRITES_SINCE` via `WorkerComposition.compose`.
        mastodonWritesSince: String? = nil,
        /// The actor's join date (``ActivityPubActor/published(siteDirectory:)``), threaded into
        /// `AP_PUBLISHED` via `WorkerComposition.compose`. A publish that makes the actor sets it.
        apPublished: String? = nil,
        /// Effective active dynamic `/.well-known/` route claims (#746), with owner attribution —
        /// forwarded verbatim to `DeployCommand.deploy`'s pre-build #744 collision check, the same
        /// way `DeployModel.runDeploy` threads `WorkerRouteClaims.wellKnownClaims(routeClaims)`
        /// for the GUI path (#934). Distinct from `routeClaims` above (`[WorkerRouteClaim]`, used
        /// only to compose `cloudflare.config.ts`) because the collision check needs the `OwnedClaim`
        /// wrapper's owner attribution.
        wellKnownDynamicClaims: [WorkerRouteClaims.OwnedClaim] = [],
        /// Whether inbox capture's `/inbox` route should be provisioned this run
        /// (`SiteSettings.inboxCaptureEnabled`, #764). `false` (the default) matches every
        /// existing caller's behavior unchanged — the KV namespace is created (or, if
        /// `knownResources`/a prior `cloudflare.config.ts` already has one, reused) only when `true`.
        inboxCaptureEnabled: Bool = false,
        /// The owner's email address (`DeployCoordinator.resolveInboxForwardEmail`, #1570) that
        /// `/inbox` submissions additionally forward to, alongside the existing KV→git capture.
        /// Forwarded verbatim to `WorkerComposition.compose`, which already ignores
        /// it unless `inboxCaptureEnabled` is `true` and omits the `[[send_email]]` binding for
        /// an implausible value. `nil` (the default) matches every existing caller unchanged.
        inboxForwardEmail: String? = nil,
        /// This site's ActivityPub actor type (V-5.1b, #907; `SiteSettings`'s sibling concept
        /// to `communityActorURL`) — `"Group"` for a hosted community, `nil` for an ordinary
        /// Person actor. Forwarded verbatim to `WorkerComposition.compose`, which
        /// already only emits a var when this is exactly `"Group"`.
        activityPubActorType: String? = nil,
        /// Actor IRIs authorized to moderate this site's Group actor (`SiteSettings.moderators`).
        /// Ignored for a Person actor, same as `WorkerComposition.compose`'s own
        /// `moderators` parameter.
        moderators: [String]? = nil,
        /// The site's currently-declared experiments (`DomainConfig.Experiments.active`, #1270
        /// slice 3) — forwarded to `WorkerComposition.compose` unchanged. Only
        /// entries with `status == "running"` do anything: they extend the D1-provisioning gate
        /// below (so a static-only site's first running experiment still gets the shared
        /// `"\(siteName)-social"` database) and get their `EXPERIMENTS_DB` migration applied
        /// after `cloudflare.config.ts` carries a concrete database id, mirroring the IndieAuth
        /// `AUTH_DB` migration below.
        experiments: [DomainConfig.Experiments.Experiment] = [],
        /// Whether this site's `experimental.mcp` flag is on (#1576, `DeployCoordinator.resolveMCPEnabled`).
        /// Forwarded to `WorkerComposition.compose` unchanged, and — separately —
        /// extends the `SOCIAL_KV` provisioning gate below: a plain-blog site with no
        /// `needsKV`-flagged worker active still needs `SOCIAL_KV` when MCP is on, since
        /// `worker/mcp-server.ts`'s rate limiter binds to it.
        mcpEnabled: Bool = false,
        /// Whether the composed Worker opts into Cloudflare Workers Issues (#2095,
        /// `AppSettings.tracksWorkerIssues`). Forwarded to `WorkerComposition.compose`
        /// unchanged; provisions nothing of its own.
        issuesEnabled: Bool = false,
        /// The Workers Issues relay domain proof (#2095 slice 5, `WorkerIssuesProof.valueForPublish`),
        /// forwarded to `WorkerComposition.compose` unchanged.
        issuesProof: String? = nil,
        /// The site's currently published route set, forwarded verbatim to `DeployCommand.deploy`.
        currentRoutes: [String] = [],
        /// Forwarded verbatim to `DeployCommand.deploy` so a caller (`DeployModel`) can observe
        /// the pre-deploy security scan's outcome as it happens.
        onPreflight: DeployCommand.PreflightObserver? = nil,
        /// Forwarded verbatim to `DeployCommand.deploy` so a caller can observe the custom-domain
        /// attach step's outcome as it happens.
        onDomainAttach: DeployCommand.DomainAttachObserver? = nil,
        /// Forwarded verbatim to `DeployCommand.deploy` so a caller can observe the Markdown for
        /// Agents step's outcome as it happens.
        onMarkdownForAgents: DeployCommand.MarkdownForAgentsObserver? = nil,
        /// Forwarded verbatim to `DeployCommand.deploy` so a caller can surface deploy progress.
        onProgress: ProgressHandler? = nil,
        /// Forwarded verbatim to `DeployCommand.deploy`, for the site's publish history (#2213).
        publishOrigin: PublishHistoryEntry.Origin = .manual
    ) async -> Result {
        // #2103: an EmDash site publishes as its EmDash Worker instead.
        let publishesEmDash = SiteEditingSurfaces.forSourceDirectory(siteDirectory).serverRenderedDeploy
        let resources = knownResources

        let token: String?
        do {
            token = try await tokenSource()
        } catch {
            return .failed(reason: "couldn't read Cloudflare API token: \(error)", exitCode: nil, resources: resources)
        }
        guard let token, !token.isEmpty else {
            return .failed(
                reason: "no CLOUDFLARE_API_TOKEN — add it in Settings → Advanced → Credentials, or set the env var",
                exitCode: nil, resources: resources)
        }
        guard WorkerComposition.isValidSiteName(siteName) else {
            return .failed(reason: "invalid Worker name: \(siteName)", exitCode: nil, resources: resources)
        }

        let cloudflareTarget = CloudflareDeployTarget(
            tokenSource: { token }, workerScriptNamesSource: workerScriptNamesSource,
            customDomainAttachCommand: customDomainAttachCommand,
            markdownForAgentsCommand: markdownForAgentsCommand,
            domainConfigDriftSource: domainConfigDriftSource,
            accountIDSource: { apiToken in await self.accountIDSource(apiToken) },
            durableObjectClassesSource: durableObjectClassesSource,
            publishHistoryRecorder: publishHistoryRecorder, oldAddressPublisher: oldAddressPublisher,
            workerName: siteName)

        // #2103: an EmDash site is its EmDash Worker, provisioned and published by
        // `EmDashDeployTarget`. Routed here so the app's Publish Site and the headless App Intents
        // deploy (both reach `deploy` through this method) take the same path. Its social
        // endpoints run in that same Worker (#2162), less the features an EmDash site doesn't
        // offer; the log names those rather than dropping them silently.
        if publishesEmDash {
            let composable = EmDashSocialComposition.composableWorkers(workers)
            let leftOff = EmDashSocialComposition.leftOff(
                workers: workers, inboxCaptureEnabled: inboxCaptureEnabled,
                experiments: experiments, mcpEnabled: mcpEnabled)
            if !leftOff.isEmpty {
                await LogCenter.shared.append(
                    source: "emdash-provision:\(siteID)", stream: .stderr,
                    text: "Not published on an EmDash site: \(leftOff.joined(separator: ", ")).")
            }
            var social: EmDashDeployTarget.SocialProvisioner?
            if !composable.isEmpty {
                let keyPairSource = keyPairSource, solidOidcSigningKeySource = solidOidcSigningKeySource
                let webdavPepperSource = webdavPepperSource
                let signInSecretStore = signInSecretStore, accountIDSource = accountIDSource
                social = { (composeInto: @escaping SocialWorkerProvisionTarget.ComposeInto) -> SocialWorkerProvisionTarget in
                    SocialWorkerProvisionTarget(
                        cloudflareTarget: cloudflareTarget,
                        siteName: siteName, workers: composable, routeClaims: routeClaims, knownResources: resources,
                        siteURL: siteURL, displayName: displayName, apUsername: apUsername, apIcon: apIcon,
                        alsoKnownAs: alsoKnownAs, apProfile: apProfile,
                        apActorSlug: apActorSlug, apSharedInbox: apSharedInbox,
                        bearerTokensSince: bearerTokensSince,
                        mastodonWritesSince: mastodonWritesSince, apPublished: apPublished,
                        activityPubActorType: activityPubActorType, moderators: moderators,
                        keyPairSource: keyPairSource, solidOidcSigningKeySource: solidOidcSigningKeySource,
                        webdavPepperSource: webdavPepperSource, signInSecretStore: signInSecretStore,
                        accountIDSource: accountIDSource, composeInto: composeInto)
                }
            }
            let target = EmDashDeployTarget(
                cloudflareTarget: cloudflareTarget, siteName: siteName,
                encryptionKeySource: emdashEncryptionKeySource, social: social)
            let deployResult = await DeployCommand(target: target, executor: executor).deploy(
                siteID: siteID, siteDirectory: siteDirectory, configDirectory: configDirectory,
                currentRoutes: currentRoutes,
                wellKnownDynamicClaims: composable.isEmpty
                    ? [] : EmDashSocialComposition.composableClaims(wellKnownDynamicClaims, workers: workers),
                onPreflight: onPreflight, onDomainAttach: onDomainAttach,
                onMarkdownForAgents: onMarkdownForAgents, onProgress: onProgress,
                publishOrigin: publishOrigin)
            // EmDash's own resources are in `SiteSettings.emdashResources`, recorded by the
            // target; these are the social endpoints'.
            return Self.result(deployResult, resources: await target.socialResources ?? resources)
        }

        let target = SocialWorkerProvisionTarget(
            cloudflareTarget: cloudflareTarget,
            siteName: siteName, workers: workers, routeClaims: routeClaims, knownResources: resources,
            siteURL: siteURL, displayName: displayName, apUsername: apUsername, apIcon: apIcon,
            alsoKnownAs: alsoKnownAs, apProfile: apProfile,
            apActorSlug: apActorSlug, apSharedInbox: apSharedInbox, bearerTokensSince: bearerTokensSince,
            mastodonWritesSince: mastodonWritesSince, apPublished: apPublished,
            inboxCaptureEnabled: inboxCaptureEnabled,
            inboxForwardEmail: inboxForwardEmail, activityPubActorType: activityPubActorType,
            moderators: moderators, experiments: experiments, mcpEnabled: mcpEnabled,
            issuesEnabled: issuesEnabled, issuesProof: issuesProof,
            keyPairSource: keyPairSource, solidOidcSigningKeySource: solidOidcSigningKeySource,
            webdavPepperSource: webdavPepperSource, signInSecretStore: signInSecretStore,
            accountIDSource: self.accountIDSource)

        let deployResult = await DeployCommand(target: target, executor: executor).deploy(
            siteID: siteID, siteDirectory: siteDirectory, configDirectory: configDirectory,
            currentRoutes: currentRoutes, wellKnownDynamicClaims: wellKnownDynamicClaims,
            onPreflight: onPreflight, onDomainAttach: onDomainAttach,
            onMarkdownForAgents: onMarkdownForAgents, onProgress: onProgress,
            publishOrigin: publishOrigin)
        return Self.result(deployResult, resources: await target.resources)
    }

    /// `DeployCommand`'s result, carrying the social resources provisioned so far.
    private static func result(
        _ deployResult: DeployCommand.Result, resources finalResources: WorkerComposition.ProvisionedResources
    ) -> Result {
        switch deployResult {
        case .succeeded(let url, let duration):
            return .succeeded(url: url, resources: finalResources, duration: duration)
        case .blocked(let failures, let warnings):
            return .blocked(failures: failures, warnings: warnings, resources: finalResources)
        case .workerNameConflict(let name):
            return .workerNameConflict(name: name, resources: finalResources)
        case .domainConfigDrift(let findings):
            return .domainConfigDrift(findings: findings, resources: finalResources)
        case .failed(let reason, let exitCode):
            return .failed(reason: reason, exitCode: exitCode, resources: finalResources)
        }
    }

    static func extractResourceID(from output: String) -> String? {
        if let data = output.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data),
           let id = findID(in: json) {
            return id
        }
        let pattern = #""?(?:id|uuid|database_id|namespace_id)"?\s*[:=]\s*"([^"]+)""#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)),
           match.numberOfRanges > 1,
           let range = Range(match.range(at: 1), in: output) {
            return String(output[range])
        }
        return nil
    }

    private static func findID(in value: Any) -> String? {
        if let dict = value as? [String: Any] {
            for key in ["id", "uuid", "database_id", "namespace_id"] {
                if let id = dict[key] as? String, !id.isEmpty {
                    return id
                }
            }
            for child in dict.values {
                if let id = findID(in: child) {
                    return id
                }
            }
        }
        if let array = value as? [Any] {
            for child in array {
                if let id = findID(in: child) {
                    return id
                }
            }
        }
        return nil
    }

    /// Production ``KeyPairSource``: the real per-site ActivityPub secrets, generated once and
    /// persisted in the platform secret store (Keychain on macOS).
    public static let defaultKeyPairSource: KeyPairSource = { siteID in
        try ActivityPubKeyProvisioning.secrets(siteID: siteID, secretStore: PlatformSecretStore.make())
    }

    /// Production ``SolidOidcSigningKeySource``: the real per-site ES256 signing key from the
    /// platform secret store, generated on first use.
    public static let defaultSolidOidcSigningKeySource: SolidOidcSigningKeySource = { siteID in
        try SolidOidcKeyProvisioning.signingKeyJWK(siteID: siteID, secretStore: PlatformSecretStore.make())
    }

    /// Production ``WebdavPepperSource``: the real per-site WebDAV hashing pepper from the
    /// platform secret store, generated on first use.
    public static let defaultWebdavPepperSource: WebdavPepperSource = { siteID in
        try SolidOidcKeyProvisioning.webdavPepper(siteID: siteID, secretStore: PlatformSecretStore.make())
    }

    /// Default ``AccountIDSource`` for production — forwards to `CloudflareDeployTarget`'s
    /// implementation (like `TokenSource`'s `keychainTokenSource`, this is the same account
    /// resolution every account-scoped seam in this codebase shares) rather than keeping an
    /// independent copy of `try? await HTTPCloudflareClient().accountID(apiToken:)`.
    public static let defaultAccountIDSource: AccountIDSource = CloudflareDeployTarget.defaultAccountIDSource
}

extension SocialWorkerProvisionCommand.Result {
    /// The resources provisioned so far, regardless of outcome — every case carries this payload
    /// (see the type's own doc comment on why: provisioning is incremental and resumable, so a
    /// failure partway through must not lose ids already created). Callers persist this
    /// unconditionally into `SiteSettings.provisionedWorkerResources` (#1821 final review finding
    /// 1) rather than gating that persistence on `.succeeded`, since it's the sole source of truth
    /// for "what's already been created" now that the TOML-rescrape fallback is gone.
    public var resources: WorkerComposition.ProvisionedResources {
        switch self {
        case .succeeded(_, let resources, _): return resources
        case .blocked(_, _, let resources): return resources
        case .workerNameConflict(_, let resources): return resources
        case .domainConfigDrift(_, let resources): return resources
        case .failed(_, _, let resources): return resources
        }
    }

    /// Maps this result onto `DeployCommand.Result`'s shape, dropping the `resources` payload
    /// (no caller surfaces it through this seam) — the shared mapping both `DeployModel.runDeploy`
    /// and `SiteOperations.deployWithWorkerComposition` need after routing every deploy through
    /// `SocialWorkerProvisionCommand.provision`.
    public var asDeployCommandResult: DeployCommand.Result {
        switch self {
        case .succeeded(let url, _, let duration):
            return .succeeded(url: url, duration: duration)
        case .blocked(let failures, let warnings, _):
            return .blocked(failures: failures, warnings: warnings)
        case .workerNameConflict(let name, _):
            return .workerNameConflict(name: name)
        case .domainConfigDrift(let findings, _):
            return .domainConfigDrift(findings: findings)
        case .failed(let reason, let exitCode, _):
            return .failed(reason: reason, exitCode: exitCode)
        }
    }
}
