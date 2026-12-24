import Foundation

/// `DeployTarget` conformer for Cloudflare Worker provisioning (#1821): resource creation
/// (D1/KV/R2/Queues), secret pushes, and D1 migrations all run inside `publish(context:)`,
/// reached only after `authorize` (the full `CloudflareDeployTarget` gate — worker-name-conflict
/// AND domain-config-drift, not just the former) and the shared build+`PreDeployCheck` spine have
/// passed. `publish` finishes by delegating to `cloudflareTarget.publish(context:)` for the
/// actual `wrangler deploy`, so the final step reuses `CloudflareDeployTarget`'s URL extraction,
/// custom-domain attach, Markdown for Agents, and `.site-config` persistence rather than
/// duplicating any of it.
///
/// An `actor`, not a `struct`: `resources` accumulates incrementally across `publish`'s many
/// resource-creation steps, and `SocialWorkerProvisionCommand.provision` needs to read the final
/// value back after `DeployCommand.deploy` returns — on every outcome, not just success, since a
/// partial failure must not lose ids already created (this target's `resources` is the same
/// resumability state `SocialWorkerProvisionCommand.Result` has always carried).
public actor SocialWorkerProvisionTarget: DeployTarget {
    public static let id = "cloudflare-worker-provisioning"

    private let cloudflareTarget: CloudflareDeployTarget
    private let siteName: String
    private let workers: [WorkerDescriptor]
    private let routeClaims: [WorkerRouteClaim]
    private let siteURL: String?
    private let displayName: String?
    private let apUsername: String?
    private let apIcon: String?
    private let alsoKnownAs: [String]
    private let apProfile: String?
    private let apActorSlug: String?
    private let apSharedInbox: Bool
    private let bearerTokensSince: String?
    private let inboxCaptureEnabled: Bool
    private let inboxForwardEmail: String?
    private let activityPubActorType: String?
    private let moderators: [String]?
    private let experiments: [DomainConfig.Experiments.Experiment]
    private let mcpEnabled: Bool
    private let issuesEnabled: Bool
    private let issuesProof: String?
    private let keyPairSource: SocialWorkerProvisionCommand.KeyPairSource
    private let solidOidcSigningKeySource: SocialWorkerProvisionCommand.SolidOidcSigningKeySource
    private let webdavPepperSource: SocialWorkerProvisionCommand.WebdavPepperSource
    private let signInSecretStore: any SecretStore
    private let secretRunner: SocialWorkerProvisionCommand.SecretRunner
    private let accountIDSource: SocialWorkerProvisionCommand.AccountIDSource
    private let composeInto: ComposeInto?
    public private(set) var resources: WorkerComposition.ProvisionedResources

    /// The secrets a `cf` run of ``provision(context:tool:)`` kept for the deploy to send, by name
    /// (#2081). Empty after a `wrangler` run, which pushes each secret itself. Internal, so the
    /// plaintext keys stay off the module's public interface; `EmDashDeployTarget` reads them.
    private(set) var deploySecrets: [String: String] = [:]

    /// The Durable Object classes Cloudflare holds this Worker's objects for, read when provisioning
    /// starts: the configuration keeps declaring each one (#2081).
    private var heldDurableObjectClasses: [String] = []

    /// Which tool ``provision(context:tool:)`` runs (#2081).
    public enum Tool: Sendable, Equatable {
        /// `wrangler`, as every site did before `cf`.
        case wrangler
        /// The site's own `cf`, in the account found for the token, or with no account named, for
        /// `cf` to pick the token's only one. Secrets go with the deploy rather than being pushed
        /// before it.
        case cf(accountID: String?)
    }

    public init(
        cloudflareTarget: CloudflareDeployTarget,
        siteName: String,
        workers: [WorkerDescriptor],
        routeClaims: [WorkerRouteClaim] = [],
        knownResources: WorkerComposition.ProvisionedResources = .init(),
        siteURL: String? = nil,
        displayName: String? = nil,
        apUsername: String? = nil,
        apIcon: String? = nil,
        alsoKnownAs: [String] = [],
        apProfile: String? = nil,
        apActorSlug: String? = nil,
        apSharedInbox: Bool = false,
        bearerTokensSince: String? = nil,
        inboxCaptureEnabled: Bool = false,
        inboxForwardEmail: String? = nil,
        activityPubActorType: String? = nil,
        moderators: [String]? = nil,
        experiments: [DomainConfig.Experiments.Experiment] = [],
        mcpEnabled: Bool = false,
        issuesEnabled: Bool = false,
        issuesProof: String? = nil,
        keyPairSource: @escaping SocialWorkerProvisionCommand.KeyPairSource,
        solidOidcSigningKeySource: @escaping SocialWorkerProvisionCommand.SolidOidcSigningKeySource,
        webdavPepperSource: @escaping SocialWorkerProvisionCommand.WebdavPepperSource,
        signInSecretStore: any SecretStore,
        secretRunner: @escaping SocialWorkerProvisionCommand.SecretRunner,
        accountIDSource: @escaping SocialWorkerProvisionCommand.AccountIDSource,
        composeInto: ComposeInto? = nil
    ) {
        self.cloudflareTarget = cloudflareTarget
        self.siteName = siteName
        self.workers = workers
        self.routeClaims = routeClaims
        self.resources = knownResources
        self.siteURL = siteURL
        self.displayName = displayName
        self.apUsername = apUsername
        self.apIcon = apIcon
        self.alsoKnownAs = alsoKnownAs
        self.apProfile = apProfile
        self.apActorSlug = apActorSlug
        self.apSharedInbox = apSharedInbox
        self.bearerTokensSince = bearerTokensSince
        self.inboxCaptureEnabled = inboxCaptureEnabled
        self.inboxForwardEmail = inboxForwardEmail
        self.activityPubActorType = activityPubActorType
        self.moderators = moderators
        self.experiments = experiments
        self.mcpEnabled = mcpEnabled
        self.issuesEnabled = issuesEnabled
        self.issuesProof = issuesProof
        self.keyPairSource = keyPairSource
        self.solidOidcSigningKeySource = solidOidcSigningKeySource
        self.webdavPepperSource = webdavPepperSource
        self.signInSecretStore = signInSecretStore
        self.secretRunner = secretRunner
        self.accountIDSource = accountIDSource
        self.composeInto = composeInto
    }

    /// Writes the Worker config an EmDash site's social endpoints are composed into (#2162):
    /// given the social bindings (`WorkerComposition.generateWranglerToml(host: .emdash)`),
    /// returns the whole `wrangler.toml`. `nil`, the default, writes the social Worker's own file.
    public typealias ComposeInto = @Sendable (WorkerComposition.WranglerConfiguration) throws -> String

    /// Delegates to `CloudflareDeployTarget.authorize(siteDirectory:configDirectory:)` for the full pre-build gate
    /// (token resolution, worker-name-conflict, domain-config-drift), then — only once that gate
    /// returns `.ready` — persists the `SiteSettings.workerProvisioned` marker (#1075, in `Config/`
    /// since #1960) so a later `checkWorkerNameConflict` on a retried/resumed provisioning attempt
    /// recognizes this site's own candidate name rather than misreporting it as a foreign collision.
    public func authorize(siteDirectory: URL, configDirectory: URL) async -> DeployTargetAuthorization {
        let authorization = await cloudflareTarget.authorize(siteDirectory: siteDirectory, configDirectory: configDirectory)
        if case .ready = authorization {
            await CloudflareDeployTarget.persistWorkerProvisioned(configDirectory: configDirectory)
        }
        return authorization
    }

    /// Writes the endpoint flags for the version about to be built, so that its pages and feeds
    /// advertise exactly the endpoints the Worker published with them serves (#2630). Provisioning
    /// itself waits for `publish`, after the pre-deploy check has passed.
    public func prepare(context: DeployTargetContext) async -> DeployCommand.Result? {
        do {
            try writeEndpointFlags(siteDirectory: context.siteDirectory, afterProvisioning: true)
            return nil
        } catch {
            return .failed(reason: "couldn't save which endpoints this site has: \(error)", exitCode: nil)
        }
    }

    /// Provisions every Cloudflare resource the active workers need (D1, KV, R2, Queues) with the
    /// site's own `cf` (#2081), regenerates the Worker's configuration, then delegates to
    /// `cloudflareTarget.publish(context:)` for the actual deploy, which also carries the secrets. Idempotent and resumable: each resource is created only
    /// if not already known (from `resources`, seeded by `knownResources` at `init`), and config
    /// is persisted after every successful step so a failure partway through never loses ids
    /// already created.
    ///
    /// Only reached after `authorize(siteDirectory:configDirectory:)` returned `.ready` and the shared
    /// build+`PreDeployCheck` spine passed — the worker-name-conflict check that used to run at
    /// the top of `SocialWorkerProvisionCommand.provision` is superseded by `authorize` above, so
    /// it isn't repeated here.
    public func publish(context: DeployTargetContext) async -> DeployCommand.Result {
        // A lookup that fails doesn't stop the publish: a token that reaches one account is the
        // common case, and `cf` picks that account by itself.
        let accountID = await cloudflareTarget.accountIDSource(context.credential)
        if let failure = await provision(context: context, tool: .cf(accountID: accountID)) {
            // `prepare` counted on resources that may not exist now.
            try? writeEndpointFlags(siteDirectory: context.siteDirectory, afterProvisioning: false)
            return accountID == nil ? EmDashDeployTarget.addingAccountHint(to: failure) : failure
        }
        // Every resource/secret/migration step is done — hand off to the inner Cloudflare
        // target for the actual deploy and its post-publish effects (URL extraction,
        // custom-domain attach, Markdown for Agents, `.site-config` persistence). `context` here
        // already reflects the one shared build+`PreDeployCheck` spine run this `publish` call is
        // itself part of, so this must NOT go through `DeployCommand.deploy` again — that would
        // re-run `authorize`/build/`PreDeployCheck` a second time.
        var context = context
        if let secrets = EmDashDeployTarget.deploySecretsJSON(deploySecrets) {
            context = context.adding(environment: [WranglerInvocation.deploySecretsEnvironmentKey: secrets])
        }
        let result = await cloudflareTarget.publish(context: context)
        if case .succeeded = result { await didDeploySecrets(siteID: context.siteID) }
        return result
    }

    /// Every provisioning step of ``publish(context:)`` short of the deploy: resources, secrets,
    /// the Worker's configuration and D1 migrations. `nil` once they're all done, otherwise the
    /// result that stopped them. `EmDashDeployTarget` runs it from its `prepare`, before the build,
    /// because an EmDash site's build copies these bindings into its server bundle (#2162).
    ///
    /// - Parameters:
    ///   - context: The site, with its environment and the executor of this publish.
    ///   - tool: `cf` keeps the secrets for the deploy to send, and applies the D1
    ///     migrations by the database's id. `wrangler` is for an EmDash site still on adapter 14.
    public func provision(context: DeployTargetContext, tool: Tool) async -> DeployCommand.Result? {
        deploySecrets = [:]
        var environment = context.baseEnvironment
        environment["CLOUDFLARE_API_TOKEN"] = context.credential
        if case .cf(let accountID?) = tool {
            environment["CLOUDFLARE_ACCOUNT_ID"] = accountID
        }
        let source = "worker-provision:\(context.siteID)"
        if case .cf(let accountID) = tool {
            heldDurableObjectClasses = await cloudflareTarget.heldDurableObjectClasses(
                workerName: siteName, accountID: accountID, apiToken: context.credential, source: source)
        }
        let hasRunningExperiment = experiments.contains(where: { $0.status == "running" })

        if workers.contains(where: { $0.resources.needsD1 }) || hasRunningExperiment {
            if resources.d1DatabaseID == nil {
                let name = "\(siteName)-social"
                let result = await run(tool.createDatabase(named: name), context: context, environment: environment, source: source)
                let output: String
                switch result {
                case .success(let value):
                    output = value
                case .failure(let failure):
                    return failure
                }
                guard let id = SocialWorkerProvisionCommand.extractResourceID(from: output) else {
                    return .failed(reason: "\(tool.name) created D1 database \(name) but no database id was found", exitCode: 0)
                }
                resources.d1DatabaseID = id
                if let failure = persistConfig(context: context) {
                    return failure
                }
            }
        }

        if WorkerComposition.needsSocialKV(workers: workers, mcpEnabled: mcpEnabled) {
            if resources.kvNamespaceID == nil {
                let name = "\(siteName)-social"
                let result = await run(tool.createNamespace(titled: name), context: context, environment: environment, source: source)
                let output: String
                switch result {
                case .success(let value):
                    output = value
                case .failure(let failure):
                    return failure
                }
                guard let id = SocialWorkerProvisionCommand.extractResourceID(from: output) else {
                    return .failed(reason: "\(tool.name) created KV namespace \(name) but no namespace id was found", exitCode: 0)
                }
                resources.kvNamespaceID = id
                if let failure = persistConfig(context: context) {
                    return failure
                }
            }
        }

        if workers.contains(where: { $0.id == WorkerComposition.micropubWorkerID }) {
            if resources.r2BucketName == nil {
                let name = "\(siteName)-media"
                let result = await run(tool.createBucket(named: name), context: context, environment: environment, source: source)
                if case .failure(let failure) = result {
                    return failure
                }
                resources.r2BucketName = name
                if let failure = persistConfig(context: context) {
                    return failure
                }
            }
        }

        let hasSolidPodOrWebdav = workers.contains(where: {
            $0.id == WorkerComposition.solidPodWorkerID || $0.id == WorkerComposition.webdavWorkerID
        })
        if hasSolidPodOrWebdav {
            if resources.podBlobsR2BucketName == nil {
                let name = "\(siteName)-pod-blobs"
                let result = await run(tool.createBucket(named: name), context: context, environment: environment, source: source)
                if case .failure(let failure) = result {
                    return failure
                }
                resources.podBlobsR2BucketName = name
                if let failure = persistConfig(context: context) {
                    return failure
                }
            }
        }

        if inboxCaptureEnabled {
            // Namespace creation and account-id resolution are independent, separately-retriable
            // steps (final-review finding, #1173): `accountIDSource` can return nil on a
            // transient failure (its production default swallows any transport/API error), and
            // if the only re-entry guard were "namespace already exists" that nil would be
            // permanently stranded — `InboxSubmissionSync` requires both ids, so the feature would
            // silently never activate. Gating each step on its own nil-check means a future
            // provisioning run retries account resolution without ever re-creating a namespace
            // that already exists.
            if resources.inboxKVNamespaceID == nil {
                let name = "\(siteName)-inbox"
                let result = await run(tool.createNamespace(titled: name), context: context, environment: environment, source: source)
                let output: String
                switch result {
                case .success(let value):
                    output = value
                case .failure(let failure):
                    return failure
                }
                guard let id = SocialWorkerProvisionCommand.extractResourceID(from: output) else {
                    return .failed(reason: "\(tool.name) created KV namespace \(name) but no namespace id was found", exitCode: 0)
                }
                resources.inboxKVNamespaceID = id
            }
            if resources.inboxAccountID == nil {
                resources.inboxAccountID = await accountIDSource(context.credential)
            }
            if let failure = persistConfig(context: context) {
                return failure
            }
        }

        let hasActivityPub = workers.contains(where: { $0.id == WorkerComposition.activitypubWorkerID })
        if hasActivityPub {
            // ActivityPub's catalog resources are all needsD1/needsKV/needsR2 == false (it only
            // needs a Durable Object, which those flags don't track), so if it's the only active
            // worker none of the D1/KV/R2 blocks above ran and wrangler.toml may not exist yet.
            // `wrangler secret put` (below) resolves the Worker's project name from
            // wrangler.toml in the working directory — persist it here first so that lookup
            // succeeds even on an ActivityPub-only first deploy.
            if let failure = persistConfig(context: context) {
                return failure
            }
            let keys: ActivityPubKeyProvisioning.Secrets
            do {
                keys = try keyPairSource(context.siteID)
            } catch {
                return .failed(reason: "couldn't prepare ActivityPub signing key: \(error)", exitCode: nil)
            }
            for (name, value) in [
                ("AP_PRIVATE_KEY", keys.privateKeyPem),
                ("AP_PUBLIC_KEY", keys.publicKeyPem),
                ("AP_PUBLISH_TOKEN", keys.publishToken),
            ] {
                if let failure = await sendSecret(name, value, tool: tool, context: context, environment: environment, source: source) {
                    return failure
                }
            }
        }

        let hasSolidOidc = workers.contains(where: { $0.id == WorkerComposition.solidOidcWorkerID })
        if hasSolidOidc {
            let signingKeyJWK: String
            do {
                signingKeyJWK = try solidOidcSigningKeySource(context.siteID)
            } catch {
                return .failed(reason: "couldn't prepare Solid-OIDC signing key: \(error)", exitCode: nil)
            }
            if let failure = await sendSecret(
                "OIDC_SIGNING_KEY", signingKeyJWK, tool: tool, context: context, environment: environment, source: source) {
                return failure
            }
        }

        let hasWebdav = workers.contains(where: { $0.id == WorkerComposition.webdavWorkerID })
        if hasWebdav {
            let pepper: String
            do {
                pepper = try webdavPepperSource(context.siteID)
            } catch {
                return .failed(reason: "couldn't prepare WebDAV pepper: \(error)", exitCode: nil)
            }
            if let failure = await sendSecret(
                "WEBDAV_PEPPER", pepper, tool: tool, context: context, environment: environment, source: source) {
                return failure
            }
        }

        let hasWebmentionReceive = workers.contains(where: { $0.id == WorkerComposition.webmentionWorkerID })
        let hasWebSub = workers.contains(where: { $0.id == WorkerComposition.websubWorkerID })
        let hasMicrosub = workers.contains(where: { $0.id == WorkerComposition.microsubWorkerID })
        let needsWebmentionQueue = hasWebmentionReceive && resources.queueName == nil
        let needsWebSubQueue = hasWebSub && resources.websubQueueName == nil
        let needsMicrosubQueue = hasMicrosub && resources.microsubQueueName == nil
        // Cloudflare Queues are on the Workers Free plan since February 2026, so nothing here asks
        // about a paid plan: https://developers.cloudflare.com/queues/platform/pricing/
        if needsWebmentionQueue {
            let name = "\(siteName)-webmention"
            let result = await run(tool.createQueue(named: name), context: context, environment: environment, source: source)
            switch result {
            case .success:
                resources.queueName = name
            case .failure(let failure):
                return failure
            }
            if let failure = persistConfig(context: context) {
                return failure
            }
        }

        if needsWebSubQueue {
            let name = "\(siteName)-websub"
            let result = await run(tool.createQueue(named: name), context: context, environment: environment, source: source)
            switch result {
            case .success:
                resources.websubQueueName = name
            case .failure(let failure):
                return failure
            }
            if let failure = persistConfig(context: context) {
                return failure
            }
        }

        if needsMicrosubQueue {
            let name = "\(siteName)-microsub"
            let result = await run(tool.createQueue(named: name), context: context, environment: environment, source: source)
            switch result {
            case .success:
                resources.microsubQueueName = name
            case .failure(let failure):
                return failure
            }
            if let failure = persistConfig(context: context) {
                return failure
            }
        }

        if let failure = persistConfig(context: context) {
            return failure
        }

        let hasIndieAuth = workers.contains(where: { $0.id == WorkerComposition.indieauthWorkerID })
        // After the config is written: `wrangler` reads the Worker's name from it.
        if hasIndieAuth, let failure = await sendSignInSecrets(
            tool: tool, context: context, environment: environment, source: source) {
            return failure
        }
        if case .cf = tool {
            // `cf` applies migrations to a database by its id, from the directory it's given
            // (#2081), and keeps the same `d1_migrations` record wrangler does. Unlike
            // `wrangler d1 migrations apply`, it works on the remote database by default: only the
            // global `--local` flag (default false) turns to local state, so no `--remote` is
            // needed. Its "continue?" prompt answers yes when there's no terminal. AUTH_DB and
            // EXPERIMENTS_DB are one database with one migrations directory, so one run covers both.
            if hasIndieAuth || hasRunningExperiment {
                guard let databaseID = resources.d1DatabaseID else {
                    return .failed(reason: "cf has no D1 database to apply the social endpoints' migrations to", exitCode: nil)
                }
                let step = DeployStep.cfSubcommand(args: [
                    "d1", "migrations", "apply", databaseID, "--dir", WorkerComposition.socialMigrationsDirectory,
                ])
                if case .failure(let failure) = await run(step, context: context, environment: environment, source: source) {
                    return failure
                }
            }
            return nil
        }

        // Composed into an EmDash Worker (#2162), a previous build's `.wrangler/deploy/config.json`
        // would redirect wrangler to that build's server config, which may not have these bindings
        // yet: name the config this run just wrote instead.
        let configArguments = composeInto == nil ? [] : ["--config", "wrangler.toml"]

        // @dwk/indieauth deliberately keeps schema deployment outside its request handler. Apply
        // the committed D1 migrations after wrangler.toml contains the concrete database id and
        // before publishing code that can receive authorization requests.
        if hasIndieAuth {
            let step = DeployStep.wranglerSubcommand(args: ["d1", "migrations", "apply", "AUTH_DB", "--remote"] + configArguments)
            if case .failure(let failure) = await run(step, context: context, environment: environment, source: source) {
                return failure
            }
        }

        // #1270 slice 3: mirrors the IndieAuth AUTH_DB migration above — applies once
        // wrangler.toml has a concrete database id (either from the D1 gate above, in this same
        // run, or already known from a prior run) and before publishing code that can record
        // experiment events.
        if hasRunningExperiment {
            let step = DeployStep.wranglerSubcommand(args: ["d1", "migrations", "apply", "EXPERIMENTS_DB", "--remote"] + configArguments)
            if case .failure(let failure) = await run(step, context: context, environment: environment, source: source) {
                return failure
            }
        }

        return nil
    }

    // MARK: - Subcommand seam

    private enum StepResult {
        case success(String)
        case failure(DeployCommand.Result)
    }

    /// Runs one `wrangler` or `cf` subcommand (`d1 create`, `queues create`, `d1 migrations apply`,
    /// etc.) through `context.executor`, translating a non-zero (or missing) exit code into a
    /// `DeployCommand.Result.failed`. `result.output` already carries the stdout-or-stderr
    /// fallback for this step (`ContainerDeployExecutor.run`), so no fallback is needed here.
    private func run(
        _ step: DeployStep, context: DeployTargetContext, environment: [String: String], source: String
    ) async -> StepResult {
        let result = await context.executor.run(
            step: step, siteDirectory: context.siteDirectory, environment: environment, source: source)
        guard let exitCode = result.exitCode, exitCode == 0 else {
            var tool = "wrangler"
            if case .cfSubcommand = step { tool = "cf" }
            return .failure(.failed(
                reason: result.output.isEmpty ? "\(tool) exited with code \(String(describing: result.exitCode))" : result.output,
                exitCode: result.exitCode))
        }
        return .success(result.output)
    }

    /// Pushes one secret with `wrangler secret put`, or, with `cf`, keeps it in `deploySecrets`
    /// for the deploy to send on stdin, never on a command line (#2081).
    private func sendSecret(
        _ name: String, _ value: String, tool: Tool, context: DeployTargetContext,
        environment: [String: String], source: String
    ) async -> DeployCommand.Result? {
        if case .cf = tool {
            deploySecrets[name] = value
            return nil
        }
        do {
            let secretResult = try await secretRunner(context.siteDirectory, name, value, environment, source)
            guard secretResult.exitCode == 0 else {
                let output = secretResult.stdout.isEmpty ? secretResult.stderr : secretResult.stdout
                return .failed(reason: "couldn't push \(name): \(output)", exitCode: secretResult.exitCode)
            }
        } catch {
            return .failed(reason: "couldn't push \(name): \(error)", exitCode: nil)
        }
        return nil
    }

    /// Sends the secrets that signing in to the site needs (#2707), each one only when the Worker
    /// has none, or when the owner made a new password. If the Worker's list can't be read, the
    /// publish stops rather than risk replacing one.
    private func sendSignInSecrets(
        tool: Tool, context: DeployTargetContext, environment: [String: String], source: String
    ) async -> DeployCommand.Result? {
        let listed = await context.executor.run(
            step: tool.listSecrets(worker: siteName),
            siteDirectory: context.siteDirectory, environment: environment, source: source)
        let (names, failure) = EmDashDeployTarget.secretNames(in: listed)
        if let failure { return failure }
        let secrets: [(name: String, value: String)]
        do {
            secrets = try await OwnerSignIn.secretsToSend(
                siteID: context.siteID, workerHas: names, secretStore: signInSecretStore, source: source)
        } catch {
            return .failed(reason: "couldn't prepare the secrets for signing in to the site: \(error)", exitCode: nil)
        }
        for (name, value) in secrets {
            if let failure = await sendSecret(
                name, value, tool: tool, context: context, environment: environment, source: source) {
                return failure
            }
            if name == OwnerSignIn.passwordName, tool == .wrangler {
                await recordPassword(value, siteID: context.siteID)
            }
        }
        return nil
    }

    /// Records that the secrets in ``deploySecrets`` reached the Worker, after the deploy that
    /// carried them.
    func didDeploySecrets(siteID: String) async {
        if let password = deploySecrets[OwnerSignIn.passwordName] { await recordPassword(password, siteID: siteID) }
    }

    /// A failure here isn't worth stopping for: the next publish sends the same password again.
    private func recordPassword(_ password: String, siteID: String) async {
        do {
            try OwnerSignIn.didSend(password: password, siteID: siteID, secretStore: signInSecretStore)
        } catch {
            await LogCenter.shared.append(
                source: "worker-provision:\(siteID)", stream: .stderr,
                text: "the site has its owner password, but this Mac couldn't record that: \(error)")
        }
    }

    // MARK: - Config persistence

    /// The `.site-config` flags of ``endpointFlags(afterProvisioning:)``, for the publish
    /// executor to copy into its checkout.
    static let liveEndpointFlags = ["WEBMENTION_RECEIVE_ENABLED", "MICROPUB_ENABLED", "WEBSUB_ENABLED"]

    /// Regenerates `Config/wrangler.toml` (#1960), and for a static site `Config/cloudflare.config.ts`
    /// (#2081), from `resources`/`workers`/`routeClaims`/etc.
    /// and reconciles `.site-config`'s derived `*_ENABLED` flags to the current true state. Copied
    /// from `SocialWorkerProvisionCommand.persistConfig` (#1821 Task 13) — moved rather than
    /// shared because it's provisioning-specific logic and reads `resources` (this actor's own
    /// current truth) directly instead of taking it as a parameter.
    private func persistConfig(context: DeployTargetContext) -> DeployCommand.Result? {
        let siteDirectory = context.siteDirectory
        let configDirectory = context.configDirectory
        do {
            let configuration = try WorkerComposition.generateWranglerToml(
                siteName: siteName,
                workers: workers,
                routeClaims: routeClaims,
                resources: resources,
                inboxCaptureEnabled: inboxCaptureEnabled,
                inboxKVNamespaceID: resources.inboxKVNamespaceID,
                inboxForwardEmail: inboxForwardEmail,
                siteURL: siteURL,
                displayName: displayName,
                activityPubActorType: activityPubActorType,
                moderators: moderators,
                apUsername: apUsername, apIcon: apIcon, alsoKnownAs: alsoKnownAs, apProfile: apProfile,
                apActorSlug: apActorSlug, apSharedInbox: apSharedInbox,
                bearerTokensSince: bearerTokensSince,
                experiments: experiments, mcpEnabled: mcpEnabled,
                issuesEnabled: issuesEnabled, issuesProof: issuesProof,
                host: composeInto == nil ? .staticAssets : .emdash,
                heldDurableObjectClasses: heldDurableObjectClasses
            )
            try WranglerConfigFile.write(composeInto?(configuration) ?? configuration.toml, configDirectory: configDirectory)
            if let worker = configuration.staticSiteWorker {
                try CloudflareConfigFile.writeStaticSite(worker, configDirectory: configDirectory)
            }
            try writeEndpointFlags(siteDirectory: siteDirectory, afterProvisioning: false)
            return nil
        } catch {
            return .failed(reason: "couldn't write the Worker's configuration: \(error)", exitCode: nil)
        }
    }

    /// Whether each endpoint the template's pages and feeds advertise is live, by its
    /// `.site-config` flag: the endpoint's worker is active, and so are the resources it needs.
    /// Not just "the worker is in the active set", or a page would link to an endpoint that can't
    /// answer.
    ///
    /// - `WEBMENTION_RECEIVE_ENABLED` gates `<link rel="webmention">`; the receiver needs its Queue.
    /// - `MICROPUB_ENABLED` gates `<link rel="micropub">`, from which Micropub clients (including
    ///   the Micro.blog apps, https://book.micro.blog/micropub/) resolve the posting endpoint. It
    ///   has no resource of its own: it rides the shared D1 database (bound as MICROPUB_DB) and R2
    ///   bucket (bound as MEDIA).
    /// - `WEBSUB_ENABLED` gates the feeds' rel="hub" (src/lib/feeds.ts); the hub needs its Queue.
    ///
    /// - Parameter afterProvisioning: Also counts a resource that ``provision(context:tool:)`` is
    ///   about to create, for the build of the version that will use it.
    private func endpointFlags(afterProvisioning: Bool) -> [(key: String, live: Bool)] {
        func active(_ id: String) -> Bool { workers.contains { $0.id == id } }
        func queue(_ name: String?) -> Bool { name != nil || afterProvisioning }
        let hasMicropubStorage = resources.d1DatabaseID != nil && resources.r2BucketName != nil
        return [
            ("WEBMENTION_RECEIVE_ENABLED", active(WorkerComposition.webmentionWorkerID) && queue(resources.queueName)),
            ("MICROPUB_ENABLED", active(WorkerComposition.micropubWorkerID) && (hasMicropubStorage || afterProvisioning)),
            ("WEBSUB_ENABLED", active(WorkerComposition.websubWorkerID) && queue(resources.websubQueueName)),
        ]
    }

    /// Turns every flag off, for a site whose Worker has no social endpoints at all. Changes only
    /// flags that are on, so a site that never had an endpoint isn't touched.
    static func clearEndpointFlags(siteDirectory: URL) throws {
        let configURL = siteDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath)
        guard let existing = try? String(contentsOf: configURL, encoding: .utf8) else { return }
        let on = liveEndpointFlags.filter { SiteConfigFile.value(forKey: $0, in: existing) == "true" }
        guard !on.isEmpty else { return }
        try SiteConfigFile.upsert(on.map { ($0, "false") }, into: existing)
            .write(to: configURL, atomically: true, encoding: .utf8)
    }

    /// Writes every flag, also the ones that are off, so a publish always reconciles them: a site
    /// that turns webmention off must stop advertising an endpoint its Worker no longer serves.
    private func writeEndpointFlags(siteDirectory: URL, afterProvisioning: Bool) throws {
        let configURL = siteDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath)
        let existing = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        let updated = SiteConfigFile.upsert(
            endpointFlags(afterProvisioning: afterProvisioning).map { ($0.key, $0.live ? "true" : "false") },
            into: existing)
        if updated != existing {
            try updated.write(to: configURL, atomically: true, encoding: .utf8)
        }
    }
}

extension SocialWorkerProvisionTarget.Tool {
    var name: String { self == .wrangler ? "wrangler" : "cf" }

    func createDatabase(named name: String) -> DeployStep {
        self == .wrangler
            ? .wranglerSubcommand(args: ["d1", "create", name])
            : .cfSubcommand(args: ["d1", "create", "--name", name])
    }

    func createNamespace(titled title: String) -> DeployStep {
        self == .wrangler
            ? .wranglerSubcommand(args: ["kv", "namespace", "create", title])
            : .cfSubcommand(args: ["kv", "namespaces", "create", "--title", title])
    }

    func createBucket(named name: String) -> DeployStep {
        self == .wrangler
            ? .wranglerSubcommand(args: ["r2", "bucket", "create", name])
            : .cfSubcommand(args: ["r2", "buckets", "create", "--name", name])
    }

    func createQueue(named name: String) -> DeployStep {
        self == .wrangler
            ? .wranglerSubcommand(args: ["queues", "create", name])
            : .cfSubcommand(args: ["queues", "create", "--queue-name", name])
    }

    func listSecrets(worker: String) -> DeployStep {
        (self == .wrangler ? EmDashDeployTarget.Tool.wrangler : .cf).listSecrets(worker: worker)
    }
}
