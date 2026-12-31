import Foundation

/// The Cloudflare `cf deploy` conformer of `DeployTarget` (#1015 slice 1) — every piece of
/// `DeployCommand` that used to be Cloudflare-specific now lives here: credential resolution, the
/// worker-name-conflict and domain-config-drift pre-checks, the upload itself, and every
/// post-publish effect (custom-domain attach, Markdown for Agents, `.site-config` persistence, the
/// R2 source-bundle upload). `DeployCommand` calls `authorize(siteDirectory:configDirectory:)` before the shared
/// build/`PreDeployCheck` spine runs, then `publish(context:)` only after that spine has passed.
public struct CloudflareDeployTarget: DeployTarget {
    public static let id = "cloudflare"

    /// Returns the Cloudflare API token, or `nil` if none is configured. Production callers use
    /// `CloudflareDeployTarget.keychainTokenSource` (Keychain with an env-var fallback for
    /// development); tests typically inject a closure returning a literal.
    public typealias TokenSource = @Sendable () async throws -> String?
    /// Returns the account's existing Worker script names for the given token. Production
    /// callers use `CloudflareDeployTarget.defaultWorkerScriptNames` (`HTTPCloudflareClient`);
    /// tests inject a fake list or a throwing closure.
    public typealias WorkerScriptNamesSource = @Sendable (_ apiToken: String) async throws -> [String]
    /// Grades a declared `Source/anglesite.json` domain against live Cloudflare state and returns
    /// any drift (#1171's `DomainConfigAudit.evaluate`, given a fresh zone read). Production
    /// callers use `CloudflareDeployTarget.defaultDomainConfigDriftSource`; tests inject a canned
    /// findings list or a throwing closure — same rationale as `WorkerScriptNamesSource`.
    public typealias DomainConfigDriftSource = @Sendable (
        _ declared: DomainConfig, _ hostname: String, _ apiToken: String
    ) async throws -> [DomainConfigAudit.Finding]
    /// Resolves the token's Cloudflare account id, or `nil` when it can't be resolved (most
    /// commonly a token scoped only to Workers Scripts/Routes/Tail — exactly what a user
    /// following bare "give it Workers access" guidance would create — which authenticates fine
    /// but lacks the "Account Settings: Read" permission `GET /accounts` needs, #1853). Defaults
    /// to always returning `nil` — safe for every test that doesn't care about this seam, since a
    /// `nil` account id just means `publish(context:)` skips the `CLOUDFLARE_ACCOUNT_ID`
    /// convenience below and `cf` falls back to its own auto-discovery exactly as before
    /// this seam existed. Production wiring is `CloudflareDeployTarget.defaultAccountIDSource`
    /// (`HTTPCloudflareClient`), passed explicitly by the two call sites that construct a live
    /// deploy target (`DeployTargetSelection.fromSiteConfig`,
    /// `SocialWorkerProvisionCommand.defaultDeployer`) — unlike `tokenSource` this seam is a
    /// best-effort convenience, not a hard gate, so it doesn't need every test call site to inject
    /// a fake the way the always-consulted `tokenSource` does.
    public typealias AccountIDSource = @Sendable (_ apiToken: String) async -> String?
    /// Reads the Durable Object classes that Cloudflare holds a Worker's objects for (#2081).
    /// Defaults to none, like ``AccountIDSource``; live targets pass
    /// ``defaultDurableObjectClassesSource``.
    public typealias DurableObjectClassesSource = @Sendable (
        _ accountID: String, _ workerName: String, _ apiToken: String
    ) async throws -> [WorkerDurableObjectClass]

    /// Reads the Worker that already has the site's name (#2685), to ask the owner whether it is the
    /// site. Defaults to `nil`, like ``AccountIDSource``: then the site gets another name.
    public typealias ExistingWorkerSource = @Sendable (
        _ workerName: String, _ apiToken: String
    ) async throws -> ExistingWorker?

    /// The token seam this target was constructed with. Exposed so ``PublishSequence`` can
    /// forward the exact same seam into companion commands (e.g. `SocialWorkerProvisionCommand`)
    /// instead of letting them silently default to the production implementation and diverge
    /// from a test's injected fake — see `workerScriptNamesSource` below for the full rationale.
    public let tokenSource: TokenSource
    /// Exposed (like `tokenSource`) so callers that build a parallel `SocialWorkerProvisionCommand`
    /// alongside this target — ``PublishSequence`` — can forward the exact same seam into its
    /// own pre-provisioning conflict check (#1075) instead of silently defaulting to the real
    /// network implementation and diverging from whatever this target was built with (production
    /// default or a test's injected fake).
    public let workerScriptNamesSource: WorkerScriptNamesSource
    /// Exposed like `tokenSource`/`workerScriptNamesSource` so ``PublishSequence`` can forward
    /// the exact same seam into a container-path target it constructs on the fly (#1077).
    public let customDomainAttachCommand: CustomDomainAttachCommand
    /// Exposed like `customDomainAttachCommand` so ``PublishSequence`` can forward the exact
    /// same seam into a container-path target it constructs on the fly (#1247).
    public let markdownForAgentsCommand: MarkdownForAgentsCommand
    /// Exposed like the other seams above so callers building a parallel target (e.g.
    /// `SocialWorkerProvisionCommand`'s `defaultDeployer`) forward the same one rather than
    /// silently defaulting to production and diverging from a test's injected fake.
    public let domainConfigDriftSource: DomainConfigDriftSource
    /// The account-id seam this target was constructed with — see ``AccountIDSource``'s doc for
    /// why its default is inert `nil` rather than a production closure.
    public let accountIDSource: AccountIDSource
    /// See ``DurableObjectClassesSource``. Exposed like the other seams, for `PublishSequence` to forward.
    public let durableObjectClassesSource: DurableObjectClassesSource
    /// See ``ExistingWorkerSource``.
    public let existingWorkerSource: ExistingWorkerSource
    /// Records each successful publish in the site's publish history (#2213), or `nil` to record
    /// nothing. Like `accountIDSource` it defaults to inert, so a test never reaches Cloudflare
    /// through it; the production call sites (`DeployTargetSelection.target(forID:)`, and
    /// `PublishSequence` forwarding it into `SocialWorkerProvisionCommand`) pass `.live`.
    public let publishHistoryRecorder: PublishHistoryRecorder?
    /// Publishes the owner's old posts at the host of their old server (#2693), or `nil` to leave
    /// them out. It defaults to inert like ``publishHistoryRecorder``, and the same call sites pass
    /// `.live`.
    public let oldAddressPublisher: OldAddressPublisher?
    /// The Worker that this publish goes to (`DeployCoordinator.resolveWorkerSiteName`), which
    /// `authorize` records as the site's own when it's free. `nil` checks the one in `.site-config`
    /// and records nothing. A site that the app didn't make can have none there (#2771).
    let workerName: String?

    /// All dependencies are injectable seams, so tests can drive a full deploy — credential
    /// gate, name-conflict check, domain-config-drift check, publish — with a literal token, a
    /// canned script-name list, and a scripted executor, never touching the network or spawning a
    /// process. `accountIDSource`, `durableObjectClassesSource` and `existingWorkerSource` deliberately
    /// have no production default (see their docs): production callers pass
    /// `CloudflareDeployTarget.defaultAccountIDSource` and its counterparts explicitly.
    public init(
        tokenSource: @escaping TokenSource = CloudflareDeployTarget.keychainTokenSource,
        workerScriptNamesSource: @escaping WorkerScriptNamesSource = CloudflareDeployTarget.defaultWorkerScriptNames,
        customDomainAttachCommand: CustomDomainAttachCommand = CustomDomainAttachCommand(),
        markdownForAgentsCommand: MarkdownForAgentsCommand = MarkdownForAgentsCommand(),
        domainConfigDriftSource: @escaping DomainConfigDriftSource = CloudflareDeployTarget.defaultDomainConfigDriftSource,
        accountIDSource: @escaping AccountIDSource = { _ in nil },
        durableObjectClassesSource: @escaping DurableObjectClassesSource = { _, _, _ in [] },
        existingWorkerSource: @escaping ExistingWorkerSource = { _, _ in nil },
        publishHistoryRecorder: PublishHistoryRecorder? = nil,
        oldAddressPublisher: OldAddressPublisher? = nil,
        workerName: String? = nil
    ) {
        self.tokenSource = tokenSource
        self.workerScriptNamesSource = workerScriptNamesSource
        self.customDomainAttachCommand = customDomainAttachCommand
        self.markdownForAgentsCommand = markdownForAgentsCommand
        self.domainConfigDriftSource = domainConfigDriftSource
        self.accountIDSource = accountIDSource
        self.durableObjectClassesSource = durableObjectClassesSource
        self.existingWorkerSource = existingWorkerSource
        self.publishHistoryRecorder = publishHistoryRecorder
        self.oldAddressPublisher = oldAddressPublisher
        self.workerName = workerName
    }

    /// Why a publish has no token, from what the token source threw. `OwnerPhrasing.operationKind(for:)`
    /// knows both reasons by their words.
    static func tokenFailureReason(_ error: any Error) -> String {
        if case CloudflareOAuthError.refreshUnavailable(let why) = error {
            return "couldn't renew the Cloudflare sign-in: \(why)"
        }
        return "couldn't read Cloudflare API token: \(error)"
    }

    // MARK: DeployTarget

    /// Pre-build gate: token resolution plus the worker-name-conflict (#740) and
    /// domain-config-drift (#1173) checks, in that order — matches `DeployCommand.deploy`'s
    /// original pre-spawn sequence exactly, so a deploy that can't succeed still fails before any
    /// build time is spent.
    public func authorize(siteDirectory: URL, configDirectory: URL) async -> DeployTargetAuthorization {
        let token: String?
        do {
            token = try await tokenSource()
        } catch {
            return .blocked(.failed(reason: Self.tokenFailureReason(error), exitCode: nil))
        }
        guard let token, !token.isEmpty else {
            return .blocked(.failed(
                reason: "no CLOUDFLARE_API_TOKEN — add it in Settings ▸ Hosting, or set the env var",
                exitCode: nil))
        }
        switch await Self.checkWorkerNameConflict(
            workerName: workerName, siteDirectory: siteDirectory, configDirectory: configDirectory,
            apiToken: token, workerScriptNamesSource: workerScriptNamesSource
        ) {
        case .available:
            break
        case .taken(let name):
            return .blocked(.workerNameConflict(name: name))
        case .unanswered(let name, let why):
            // `OwnerPhrasing.operationKind(for:)` knows this reason by its start.
            return .blocked(.failed(reason: "couldn't check the Worker name \(name): \(why)", exitCode: nil))
        case .signInRefused(let why):
            // `OwnerPhrasing.operationKind(for:)` knows this one by its start too.
            return .blocked(.failed(reason: "Cloudflare refused the saved sign-in: \(why)", exitCode: nil))
        }
        if let drift = await Self.checkDomainConfigDrift(
            siteDirectory: siteDirectory, apiToken: token, domainConfigDriftSource: domainConfigDriftSource
        ) {
            return .blocked(drift)
        }
        // Only now, so that a stopped publish claims nothing, and before any `cf` call that could make
        // the Worker, so that a retry knows its own (#1075).
        if let workerName {
            // Without the name in `.site-config`, a new display name would give a published site
            // another Worker name, and nothing would check that one (#2771).
            try? WorkerNameRename.recordIfMissing(workerName, siteDirectory: siteDirectory)
            await Self.persistWorkerProvisioned(configDirectory: configDirectory)
        }
        return .ready(credential: token)
    }

    /// Runs `cf deploy` and every post-publish effect: URL extraction, custom-domain
    /// attach, Markdown for Agents, `.site-config` persistence, and the optional R2 source-bundle
    /// upload — matches `DeployCommand.deploy`'s original upload-and-after sequence exactly.
    public func publish(context: DeployTargetContext) async -> DeployCommand.Result {
        await publish(context: context, serverRendered: false)
    }

    /// ``publish(context:)`` for a target that wraps this one. `serverRendered` is whether the
    /// site's pages render on request (`EmDashDeployTarget`), which changes how the publish is
    /// summarized in Cloudflare's version list (#2484).
    func publish(context: DeployTargetContext, serverRendered: Bool) async -> DeployCommand.Result {
        var deployEnvironment = context.baseEnvironment
        deployEnvironment["CLOUDFLARE_API_TOKEN"] = context.credential
        // #1853: resolve the account ourselves and hand it to `cf` explicitly, rather than
        // relying entirely on its own `GET /accounts` auto-discovery inside the guest — a
        // token scoped only to Workers Scripts/Routes/Tail authenticates fine but can't enumerate
        // accounts, so auto-discovery dies with a cryptic "Failed to automatically retrieve
        // account IDs" error at the very last step, after the build and pre-deploy scan already
        // ran. `accountIDSource` fails open (`nil`) on any resolution error — same posture as
        // `checkDomainConfigDrift` above: a token that genuinely can't resolve an account is no
        // worse off than before this fix, since `cf` still gets its own shot at auto-discovery.
        let accountID = await accountIDSource(context.credential)
        if let accountID {
            deployEnvironment["CLOUDFLARE_ACCOUNT_ID"] = accountID
        }

        // #2213: the files this publish uploads, recorded so the version can be gone back to,
        // and a summary of what changed for Cloudflare's own version list.
        var assetManifest: AssetManifest?
        if publishHistoryRecorder != nil {
            assetManifest = await context.executor.assetManifest(
                siteDirectory: context.siteDirectory, source: "deploy:\(context.siteID)")
            let summary = await PublishHistoryRecorder.message(
                for: assetManifest, configDirectory: context.configDirectory, serverRendered: serverRendered)
            if let message = context.earlierVersion?.message ?? summary {
                deployEnvironment[DeployVersionMessage.environmentKey] = message
            }
        }

        let started = Date()
        context.onProgress?(.deployDeploying)
        let deployResult = await context.executor.run(
            step: .deploy,
            siteDirectory: context.siteDirectory,
            environment: deployEnvironment,
            source: "deploy:\(context.siteID)"
        )
        let duration = Date().timeIntervalSince(started)

        if !Task.isCancelled { context.onProgress?(.deployFinalizing) }

        guard let code = deployResult.exitCode else {
            // nil exit code → unavailable resolver, spawn failure, or termination (e.g. cancellation).
            // The cancellation path must say "terminated" (the cancellation test asserts on it);
            // for the unavailable/spawn-failure cases the executor surfaces the reason in `output`.
            if Task.isCancelled {
                return .failed(reason: "cf deploy was terminated", exitCode: nil)
            }
            // Lost contact with a running `cf deploy`: nobody knows whether the new version is live.
            if deployResult.output.isEmpty { return .failed(reason: "cf deploy was terminated", exitCode: nil) }
            if deployResult.output.hasPrefix(DeployStepResult.lostContactReason) {
                return .failed(reason: "cf deploy was terminated: \(deployResult.output)", exitCode: nil)
            }
            return .failed(reason: deployResult.output, exitCode: nil)
        }
        if let reason = CloudflareInvocation.stopReason(exitCode: code, output: deployResult.output) {
            return .failed(reason: reason, exitCode: code)
        }
        guard code == 0 else {
            return .failed(reason: "cf deploy exited with code \(code)", exitCode: code)
        }
        // The new version is live from here on, also when its URL can't be read below.
        await Self.persistWorkerDeployed(configDirectory: context.configDirectory)
        if !serverRendered { await Self.recordPublishedHeaders(context: context) }
        let configDirectory = context.configDirectory
        func recordInHistory() async {
            guard let publishHistoryRecorder else { return }
            await publishHistoryRecorder.record(.init(
                configDirectory: configDirectory, accountID: accountID, apiToken: context.credential,
                manifest: assetManifest, sourceCommit: await context.executor.publishedCommit(),
                versionID: PublishHistoryRecorder.versionID(fromDeployOutput: deployResult.output),
                origin: context.publishOrigin, restoredFrom: context.earlierVersion?.versionID,
                startedAt: started, logSource: "deploy:\(context.siteID)"))
        }
        guard let url = Self.extractDeployedURL(from: deployResult.output) else {
            // The app must know that the live version isn't the current work (#2483).
            if context.earlierVersion != nil { await recordInHistory() }
            return .failed(
                reason: "cf deploy exited successfully (code 0), but no deployed URL could be found in its output — the deploy likely succeeded; check the deploy log for the URL",
                exitCode: 0
            )
        }

        // An earlier version (#2483) isn't the site's current work, which these three record or publish:
        // its routes, its source bundle, and its old posts at their old address.
        let isCurrentWork = context.earlierVersion == nil
        if isCurrentWork { try? DeployedRoutesSnapshot.save(context.currentRoutes, to: configDirectory) }
        // Runs before `persistSiteURL` (#1077/#1124): a fresh confirmation from *this* deploy
        // persists `CF_DOMAIN_ATTACHED` as a side effect, which `persistSiteURL` checks to decide
        // which address to record.
        let domainAttachOutcome = await customDomainAttachCommand.attach(
            siteDirectory: context.siteDirectory, apiToken: context.credential, source: "deploy:\(context.siteID)")
        context.onDomainAttach?(domainAttachOutcome)
        // Only a confirmed-attached custom domain has a zone to configure — a workers.dev-only
        // site (or one not yet delegated) has nothing for Markdown for Agents to apply to (#1247).
        if case .confirmed(let hostname) = domainAttachOutcome {
            let markdownOutcome = await markdownForAgentsCommand.apply(
                hostname: hostname, siteDirectory: context.siteDirectory, configDirectory: context.configDirectory,
                apiToken: context.credential, source: "deploy:\(context.siteID)")
            context.onMarkdownForAgents?(markdownOutcome)
        }
        Self.persistSiteURL(url, siteDirectory: context.siteDirectory)
        if isCurrentWork {
            await Self.uploadSourceBundleIfConfigured(
                siteDirectory: context.siteDirectory, configDirectory: configDirectory,
                environment: deployEnvironment, executor: context.executor, siteID: context.siteID
            )
        }
        // Inline rather than detached: the next publish's message reads this history, so it must
        // be written first. The owner already sees "Finishing up…" (`.deployFinalizing`), and the
        // usual cost is one deployments read and one upload-session check, with no back-off.
        await recordInHistory()
        if isCurrentWork {
            await oldAddressPublisher?.publish(
                context: context, environment: deployEnvironment, workerNames: workerScriptNamesSource)
        }
        return .succeeded(url: url, duration: duration)
    }

    // MARK: URL extraction

    /// Extracts the deployed URL from `cf deploy`'s captured output. The tool has no output format
    /// made for this, and its wording has changed across versions, so multiple status-line prefixes
    /// (`Uploaded <name> (…)`, `Deployed <name> triggers (…)`) are recognized as the anchor:
    ///
    /// 1. Anchor on a recognized start-of-line status prefix (`Published`/`Deployed`/`Uploaded`)
    ///    and search only the anchor line and lines after it — never anything before it — for a
    ///    URL. A `*.workers.dev` URL there is preferred (the common case); any URL is accepted as a
    ///    fallback for custom-domain deploys, which have no workers.dev host in their output.
    ///    Scoping to at/after the anchor (rather than the whole output) matters because this
    ///    result gets persisted as the site's live URL: an incidental workers.dev mention earlier
    ///    in the log (e.g. a subdomain-already-exists notice) must not outrank the real result.
    /// 2. If no anchor line is recognized at all (a future `cf` layout this doesn't know
    ///    about), fall back to a whole-output scan for a `*.workers.dev` URL — still a
    ///    distinctive, version-independent signature of a genuine deploy result, just without
    ///    anchor confirmation.
    ///
    /// `cf deploy` (#2081) prints its status lines inside its log gutter (`|  Deployed …`),
    /// so a line's leading gutter is set aside (``withoutLogGutter(_:)``) before the prefix check.
    public static func extractDeployedURL(from output: String) -> URL? {
        let anchors = ["Published", "Deployed", "Uploaded"]
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
        if let anchorIdx = lines.firstIndex(where: { line in
            let text = withoutLogGutter(line)
            return anchors.contains(where: text.hasPrefix)
        }) {
            let tail = lines[anchorIdx...].joined(separator: "\n")
            return firstURL(in: tail, requiringHostSuffix: ".workers.dev") ?? firstURL(in: tail)
        }
        return firstURL(in: output, requiringHostSuffix: ".workers.dev")
    }

    /// `line` without the log gutter `cf` draws down the left of its output: a `|` or `│` rule in
    /// the first column and the spaces after it. Any other line comes
    /// back unchanged.
    public static func withoutLogGutter(_ line: Substring) -> Substring {
        guard let first = line.first, first == "|" || first == "\u{2502}" else { return line }
        return line.dropFirst().drop(while: { $0 == " " || $0 == "\t" })
    }

    /// The first `http(s)` URL in `text` — optionally required to have a host ending in
    /// `hostSuffix` — with trailing punctuation a terminal might tack on (commas, periods, closing
    /// parens) stripped. Scans the whole string (not line-by-line), so callers doing a
    /// version-independent signature scan can pass multi-line output directly.
    private static func firstURL(in text: String, requiringHostSuffix hostSuffix: String? = nil) -> URL? {
        guard let regex = try? NSRegularExpression(pattern: #"https?://\S+"#) else { return nil }
        let fullRange = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: fullRange) {
            guard let range = Range(match.range, in: text) else { continue }
            var raw = String(text[range])
            while let last = raw.last, ",.)]}>".contains(last) {
                raw.removeLast()
            }
            guard let url = URL(string: raw) else { continue }
            if let hostSuffix {
                guard let host = url.host, host.hasSuffix(hostSuffix) else { continue }
            }
            return url
        }
        return nil
    }

    // MARK: `.site-config` persistence

    /// Persists the site's address into `.site-config`'s `SITE_URL` (#702) so the *next* build's
    /// `astro.config.ts` picks up the real host for canonical URLs, feed self-links, and JSON-LD
    /// instead of the `https://example.com` placeholder. This deploy's own `dist/` was already
    /// built before the URL was known, so the placeholder still ships on a site's first deploy —
    /// every deploy after that carries the real host (`ContainerDeployExecutor` stages it into
    /// the committed checkout it builds, #2630).
    ///
    /// The address is the deployed URL until a custom domain is confirmed live: before #1077,
    /// nothing in the deploy pipeline attached a custom domain, so an unverified `DOMAIN` was
    /// never trustworthy (#1085). Once it's confirmed, the address is the domain, also when an
    /// earlier publish recorded the workers.dev host (#2602) and when no publish recorded any.
    /// While the owner changes from one custom domain to another, it stays on the old one, which
    /// is still attached.
    /// Callers must call `customDomainAttachCommand.attach` (and let it persist
    /// `CF_DOMAIN_ATTACHED`) before this, so a domain confirmed *in this same deploy* is already
    /// visible to the check. Best-effort — a write failure must never turn a successful deploy
    /// into a failed one.
    static func persistSiteURL(_ url: URL, siteDirectory: URL) {
        _ = try? SiteConfigFile.update(in: siteDirectory) { config in
            let address = SiteAddress.onOwnDomain(in: config) ?? url.absoluteString
            config = SiteConfigFile.upsert([("SITE_URL", address)], into: config)
        }
    }

    /// Keeps the published `_headers` file for the domain check (``PublishedHeaders``, #2601).
    /// Best-effort, like `persistSiteURL`: without it the check says it couldn't run.
    static func recordPublishedHeaders(context: DeployTargetContext) async {
        let source = "deploy:\(context.siteID)"
        let contents = await context.executor.builtHeaders(source: source)
        do {
            try PublishedHeaders.record(contents, in: context.configDirectory)
        } catch {
            await LogCenter.shared.append(
                source: source, stream: .stderr,
                text: "couldn't keep this publish's security headers for the domain check: \(error)")
        }
    }

    /// Marks this site as having successfully deployed at least once, via
    /// `SiteSettings.workerDeployed` (`Config/settings.plist`, #1960 — formerly `.site-config`'s
    /// `CF_WORKER_DEPLOYED`) — the signal `checkWorkerNameConflict` uses to skip the collision
    /// check on every deploy after the first (#740). Written unconditionally. Best-effort,
    /// matching `persistSiteURL`; a read-modify-write through `SiteConfigStore.update` so it never
    /// clobbers a field another writer set during this same deploy.
    static func persistWorkerDeployed(configDirectory: URL) async {
        let store = SiteConfigStore(configDirectory: configDirectory)
        do {
            try await store.update { $0.workerDeployed = true }
        } catch {
            // Best-effort: a marker write must never fail an already-successful deploy.
        }
    }

    /// Whether this site has already completed at least one successful deploy — the same
    /// `SiteSettings.workerDeployed` signal `persistWorkerDeployed` writes and
    /// `checkWorkerNameConflict` reads. A read-only counterpart for callers (`DeployModel`) that
    /// need to know, *before* a deploy runs, whether this one would be the site's first. Public
    /// (unlike its siblings) because `DeployModel` lives in a different module.
    public static func hasDeployedBefore(configDirectory: URL) async -> Bool {
        let store = SiteConfigStore(configDirectory: configDirectory)
        let settings: SiteSettings
        do {
            settings = try await store.load()
        } catch {
            return false
        }
        return settings.workerDeployed == true
    }

    /// Marks this site's candidate Worker name as confirmed-ours, via
    /// `SiteSettings.workerProvisioned` (#1960 — formerly `.site-config`'s `CF_WORKER_PROVISIONED`)
    /// — a second, earlier-firing signal `checkWorkerNameConflict` treats the same as
    /// `workerDeployed` (#1075). `workerDeployed` alone only covers a *fully
    /// succeeded* deploy, but `SocialWorkerProvisionCommand.provision()` can already have pushed
    /// live Cloudflare state under this candidate name in an attempt that then failed for an unrelated reason before
    /// `persistWorkerDeployed` ever ran. Without this second signal, a retry of that same site
    /// would see its own script on the account and misreport it as a foreign
    /// conflict. Called once, immediately after a fresh `checkWorkerNameConflict` that found the name
    /// ``WorkerNameCheck/available``, at the very start of provisioning — before any `cf` call that
    /// could touch the name — so a *genuine* foreign collision is still caught before this site's own
    /// provisioning ever runs. Written unconditionally like `persistWorkerDeployed`; best-effort, matching `persistSiteURL`.
    static func persistWorkerProvisioned(configDirectory: URL) async {
        let store = SiteConfigStore(configDirectory: configDirectory)
        do {
            try await store.update { $0.workerProvisioned = true }
        } catch {
            // Best-effort, matching `persistWorkerDeployed`.
        }
    }

    /// Uploads `Source/`'s snapshot to R2 (`DeployStep.bundleUpload`) when
    /// `SiteSettings.sourceBundleBucket` is set (#1960 — formerly `.site-config`'s
    /// `CF_SOURCE_BUCKET`), then persists the uploaded commit SHA into `Config/settings.plist`
    /// (#799, spec §C.4 — the code side of a future Worker-triggered bake). A no-op today for every
    /// real site — no provisioning flow writes the bucket yet — and the executor call is
    /// skipped entirely rather than run-and-ignore-the-result, so a redeploy on an unprovisioned
    /// site pays no extra subprocess cost. Best-effort like `persistSiteURL`/`persistWorkerDeployed`:
    /// a failure here must never turn a successful deploy into a failed one.
    static func uploadSourceBundleIfConfigured(
        siteDirectory: URL,
        configDirectory: URL,
        environment: [String: String],
        executor: any DeployExecutor,
        siteID: String
    ) async {
        let store = SiteConfigStore(configDirectory: configDirectory)
        let settings: SiteSettings
        do {
            settings = try await store.load()
        } catch {
            return
        }
        guard let bucket = settings.sourceBundleBucket?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bucket.isEmpty
        else { return }

        let uploadResult = await executor.run(
            step: .bundleUpload,
            siteDirectory: siteDirectory,
            environment: environment,
            source: "deploy:\(siteID):bundle"
        )
        guard uploadResult.exitCode == 0 else { return }

        guard let headResult = try? await BackupCommand.defaultRunner(siteDirectory, ["rev-parse", "HEAD"]) else { return }
        guard headResult.exitCode == 0 else { return }
        let commitSHA = headResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !commitSHA.isEmpty else { return }

        do {
            try await store.update { $0.deployedSourceBundleCommit = commitSHA }
        } catch {
            // Best-effort: the bundle is uploaded; a lost commit marker only means a stale-bundle nudge.
        }
    }

    // MARK: Pre-build checks

    /// What `checkWorkerNameConflict` found about the Worker name of a publish.
    enum WorkerNameCheck: Equatable {
        /// The name is free, or already the site's own.
        case available
        /// Another Worker has it.
        case taken(name: String)
        /// Cloudflare didn't answer, so another Worker can have it.
        case unanswered(name: String, why: String)
        /// Cloudflare doesn't accept the token, so only a new sign-in helps.
        case signInRefused(why: String)
    }

    /// Checks whether the Worker name that this publish goes to collides with an existing Worker on the
    /// connected Cloudflare account. That is `workerName`, or `.site-config`'s `CF_PROJECT_NAME` when
    /// the caller doesn't say. It checks only when neither `SiteSettings.workerDeployed` (a full
    /// deploy has already succeeded under this name) nor `.workerProvisioned` (this site's own
    /// earlier provisioning already confirmed the name as ours, #1075) is set yet in
    /// `Config/settings.plist` (#1960). When the check doesn't apply (redeploy,
    /// already-provisioned, no candidate name), the name is `.available`.
    ///
    /// A Cloudflare API failure is `.unanswered`, and stops the publish (#2771): to go on could replace
    /// another site for good, and to stop costs the owner a retry. A later publish doesn't get here,
    /// so an outage doesn't stop a site that is already published, unless its settings can't be read.
    static func checkWorkerNameConflict(
        workerName: String?,
        siteDirectory: URL,
        configDirectory: URL,
        apiToken: String,
        workerScriptNamesSource: WorkerScriptNamesSource
    ) async -> WorkerNameCheck {
        let configURL = siteDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath)
        let config = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        let store = SiteConfigStore(configDirectory: configDirectory)
        var settings = SiteSettings()
        do {
            settings = try await store.load()
        } catch {
            // Unreadable settings: treat as never deployed, exactly as a missing file is.
        }
        guard settings.workerDeployed != true,
              settings.workerProvisioned != true,
              let candidateName = workerName ?? SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: config)
        else { return .available }
        do {
            let names = try await workerScriptNamesSource(apiToken)
            return names.contains(candidateName) ? .taken(name: candidateName) : .available
        } catch {
            return CloudflareError.isRefusedSignIn(error)
                ? .signInRefused(why: "\(error)") : .unanswered(name: candidateName, why: "\(error)")
        }
    }

    /// Grades the site's declared `anglesite.json` domain against live Cloudflare state (#1173).
    /// Returns `.domainConfigDrift` when the audit finds any drift, or `nil` when the check
    /// doesn't apply (no `anglesite.json`, or no declared `domain.hostname` — nothing to compare
    /// against live state) or can't be confirmed. A read/decode error and a thrown/failed
    /// `domainConfigDriftSource` both fail open, since a transient Cloudflare API hiccup here must
    /// never block an otherwise-good deploy. For the same reason, a finding that only says a check
    /// couldn't be made (`isDrift == false`) doesn't count.
    static func checkDomainConfigDrift(
        siteDirectory: URL,
        apiToken: String,
        domainConfigDriftSource: DomainConfigDriftSource
    ) async -> DeployCommand.Result? {
        guard let declared = try? DomainConfigStore(sourceDirectory: siteDirectory).load(),
              let hostname = declared.domain?.hostname, !hostname.isEmpty
        else { return nil }
        guard let findings = try? await domainConfigDriftSource(declared, hostname, apiToken) else { return nil }
        let drift = findings.filter(\.isDrift)
        return drift.isEmpty ? nil : .domainConfigDrift(findings: drift)
    }

    // MARK: Default seams

    /// Reads `CLOUDFLARE_API_TOKEN` from the process environment. Useful in development (the env
    /// var dominates the Keychain entry when both are set, so a shell with `CLOUDFLARE_API_TOKEN`
    /// exported behaves the way a command-line user expects).
    public static let envTokenSource: TokenSource = {
        ProcessInfo.processInfo.environment["CLOUDFLARE_API_TOKEN"]
    }

    /// Default `TokenSource` for production: thin forwarding wrapper around
    /// ``CloudflareAPICredentials/resolve(secretStore:diagnosticSource:surfaceOAuthReadErrors:)``
    /// (#1211) — env var first (so a developer's shell still wins), then a stored OAuth credential
    /// (refreshing it first if expired), then the legacy pasted token, kept so a token a user
    /// already pasted keeps working. Passes `surfaceOAuthReadErrors: true`, preserving this call
    /// site's original (pre-#1211) behavior: a genuine Keychain error reading the OAuth slot
    /// surfaces as an actionable "couldn't read token" deploy failure rather than silently reading
    /// as "no token configured" and nudging the user toward an unnecessary re-sign-in — deploy is
    /// the highest-stakes call site this resolver serves, so it alone keeps that stricter
    /// diagnosis. The resolver's other callers (background sync jobs, Harden, Domain Config Audit,
    /// …) default to swallowing that error and falling through to the legacy token instead, which
    /// isn't a behavior change for them — none of them surfaced this class of error before #1211
    /// either.
    public static let keychainTokenSource: TokenSource = {
        try await CloudflareAPICredentials.resolve(surfaceOAuthReadErrors: true)
    }

    /// Default `WorkerScriptNamesSource` for production: the account's Worker script names via
    /// `HTTPCloudflareClient`.
    public static let defaultWorkerScriptNames: WorkerScriptNamesSource = { apiToken in
        try await HTTPCloudflareClient().workerScriptNames(apiToken: apiToken)
    }

    /// Default `DomainConfigDriftSource` for production: resolves the declared hostname's zone,
    /// reads its live edge state and DNS records via `HTTPCloudflareClient`, then grades them with
    /// `DomainConfigAudit.evaluate` — the same three calls `DomainConfigAuditModel.performAudit`
    /// makes App-side, just without the SwiftUI-facing `Phase` machinery. A zone that can't be
    /// resolved (not yet attached, or a Cloudflare read failure) returns no findings rather than
    /// throwing — nothing to compare declared state against yet, not drift.
    public static let defaultDomainConfigDriftSource: DomainConfigDriftSource = { declared, hostname, apiToken in
        let reader: any CloudflareReading = HTTPCloudflareClient()
        guard let zoneID = try await reader.resolveZoneID(domain: hostname, apiToken: apiToken) else { return [] }
        let state = try await reader.zoneState(zoneID: zoneID, domain: hostname, apiToken: apiToken)
        let records = try await reader.listDNSRecords(zoneID: zoneID, apiToken: apiToken)
        return DomainConfigAudit.evaluate(declared: declared, live: state, liveDNSRecords: records, domain: hostname)
    }

    /// Default `AccountIDSource` for production: the token's first visible Cloudflare account id
    /// via `HTTPCloudflareClient`, or `nil` on any resolution failure (including a token that
    /// can't list accounts at all — see ``AccountIDSource``). Not this type's own `init` default
    /// (see there for why); passed explicitly by every call site that builds a live deploy target.
    public static let defaultAccountIDSource: AccountIDSource = { apiToken in
        try? await HTTPCloudflareClient().accountID(apiToken: apiToken)
    }

    /// The classes Cloudflare holds the Worker's objects for, by name, so that a publish keeps
    /// declaring them after their feature is turned off (#2081). A list that can't be read doesn't
    /// stop the publish: Cloudflare refuses a version that leaves out a class it holds, and erases
    /// nothing. The log then says why the list was missing.
    ///
    /// - Returns: The classes, or `nil` when the list can't be read.
    func heldDurableObjectClasses(
        workerName: String, accountID: String?, apiToken: String, source: String
    ) async -> [String]? {
        guard let accountID else { return nil }
        do {
            return try await durableObjectClassesSource(accountID, workerName, apiToken).map(\.name)
        } catch {
            await LogCenter.shared.append(
                source: source, stream: .stderr,
                text: "Couldn't read which data Cloudflare keeps for this site's features, so a feature that was turned off may stop this publish: \(error)")
            return nil
        }
    }

    /// Production ``DurableObjectClassesSource``, via `HTTPCloudflareClient`. Passed explicitly, like
    /// ``defaultAccountIDSource``.
    public static let defaultDurableObjectClassesSource: DurableObjectClassesSource = { accountID, workerName, apiToken in
        try await HTTPCloudflareClient().durableObjectClasses(
            accountID: accountID, scriptName: workerName, apiToken: apiToken)
    }

    /// Production ``ExistingWorkerSource``, via `HTTPCloudflareClient`. Passed explicitly, like
    /// ``defaultAccountIDSource``.
    public static let defaultExistingWorkerSource: ExistingWorkerSource = { workerName, apiToken in
        try await HTTPCloudflareClient().existingWorker(name: workerName, apiToken: apiToken)
    }
}
