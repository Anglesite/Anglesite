import Foundation

/// `DeployTarget` conformer for Cloudflare Worker provisioning (#1821): resource creation
/// (D1/KV/R2/Queues), secret pushes, and D1 migrations all run inside `publish(context:)`,
/// reached only after `authorize` (the full `CloudflareDeployTarget` gate — worker-name-conflict
/// AND domain-config-drift, not just the former) and the shared build+`PreDeployCheck` spine have
/// passed. `publish` finishes by delegating to `cloudflareTarget.publish(context:)` for the
/// actual deploy, so the final step reuses `CloudflareDeployTarget`'s URL extraction,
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
    private let mastodonWritesSince: String?
    /// The actor's join date. ``recordJoinDate(siteDirectory:)`` sets it for a new actor.
    private var apPublished: String?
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
    private let accountIDSource: SocialWorkerProvisionCommand.AccountIDSource
    private let turnstile: TurnstileWidgets
    /// The secret of the site's Turnstile widget, from ``prepare(context:)`` until the deploy.
    private var turnstileSecret: String?
    private let composeInto: ComposeInto?
    public private(set) var resources: WorkerComposition.ProvisionedResources
    /// Whether the site was provisioned without Inbox Capture, because its storage couldn't be made.
    public private(set) var inboxStorageFailed = false

    /// The secrets that ``provision(context:accountID:)`` kept for the deploy to send, by name
    /// (#2081). Internal, so the
    /// plaintext keys stay off the module's public interface; `EmDashDeployTarget` reads them.
    private(set) var deploySecrets: [String: String] = [:]

    /// The Durable Object classes Cloudflare holds this Worker's objects for, read when provisioning
    /// starts: the configuration keeps declaring each one (#2081). `nil` when they can't be read.
    private var heldDurableObjectClasses: [String]?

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
        mastodonWritesSince: String? = nil,
        apPublished: String? = nil,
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
        accountIDSource: @escaping SocialWorkerProvisionCommand.AccountIDSource,
        turnstile: TurnstileWidgets = TurnstileWidgets(),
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
        self.mastodonWritesSince = mastodonWritesSince
        self.apPublished = apPublished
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
        self.accountIDSource = accountIDSource
        self.turnstile = turnstile
        self.composeInto = composeInto
    }

    /// Writes the configuration of the EmDash Worker that a site's social endpoints are composed
    /// into (#2162), given the social bindings (`WorkerComposition.compose(host: .emdash)`). `nil`,
    /// the default, writes the social Worker's own.
    public typealias ComposeInto = @Sendable (WorkerComposition.Composition) throws -> Void

    /// Delegates to `CloudflareDeployTarget.authorize(siteDirectory:configDirectory:)` for the full pre-build gate
    /// (token resolution, worker-name-conflict, domain-config-drift). It also records the name as the
    /// site's own (#1075), so that a retried provisioning attempt isn't stopped by this site's Worker.
    public func authorize(siteDirectory: URL, configDirectory: URL) async -> DeployTargetAuthorization {
        await cloudflareTarget.authorize(siteDirectory: siteDirectory, configDirectory: configDirectory)
    }

    /// Writes the endpoint flags for the version about to be built, so that its pages and feeds
    /// advertise exactly the endpoints the Worker published with them serves (#2630). Provisioning
    /// itself waits for `publish`, after the pre-deploy check has passed.
    public func prepare(context: DeployTargetContext) async -> DeployCommand.Result? {
        do {
            try writeEndpointFlags(siteDirectory: context.siteDirectory, afterProvisioning: true)
        } catch {
            return .failed(reason: "couldn't save which endpoints this site has: \(error)", exitCode: nil)
        }
        await prepareTurnstile(context: context)
        return nil
    }

    /// Makes the Turnstile widget for forms that ask for one (#2946), before the build, because the page
    /// needs its public key. A failure goes to the log and doesn't stop the publish: the forms then work
    /// as they did before, with the last key and secret or with none.
    private func prepareTurnstile(context: DeployTargetContext) async {
        turnstileSecret = nil
        let site = context.siteDirectory
        guard composeInto == nil else { return }
        let isWanted = inboxCaptureEnabled
            && ((try? SiteFormsStore(sourceDirectory: site).load()) ?? []).contains(where: \.turnstile)
        do {
            var siteKey: String?
            try SiteConfigFile.update(in: site) { config in
                siteKey = SiteConfigFile.value(forKey: TurnstileWidgets.siteKeyName, in: config).flatMap { $0.isEmpty ? nil : $0 }
                guard !isWanted, siteKey != nil else { return }
                config = SiteConfigFile.removeCSPDomains([TurnstileWidgets.domain], from: config)
                config = SiteConfigFile.upsert([(TurnstileWidgets.siteKeyName, "")], into: config)
            }
            guard isWanted else { return }
            guard let accountID = await accountIDSource(context.credential) else {
                throw TurnstileWidgets.Failure.refused(status: 0, message: "Cloudflare didn't say which account has this site")
            }
            let widget = try await turnstile.widget(
                siteName: siteName, siteKey: siteKey, siteURL: siteURL, accountID: accountID, token: context.credential)
            try SiteConfigFile.update(in: site) { config in
                config = SiteConfigFile.upsert([(TurnstileWidgets.siteKeyName, widget.siteKey)], into: config)
                config = SiteConfigFile.addCSPDomains([TurnstileWidgets.domain], into: config)
            }
            turnstileSecret = widget.secret
        } catch {
            await LogCenter.shared.append(
                source: "worker-provision:\(context.siteID)", level: .warn,
                text: "couldn't prepare Turnstile for the forms, so this publish doesn't change it: \(error)")
        }
    }

    /// Provisions every Cloudflare resource the active workers need (D1, KV, R2, Queues) with the
    /// site's own `cf` (#2081), regenerates the Worker's configuration, then delegates to
    /// `cloudflareTarget.publish(context:)` for the actual deploy, which also carries the secrets.
    /// Idempotent and resumable: each resource is created only if not already known (from
    /// `resources`, seeded by `knownResources` at `init`), the caller records `resources` whatever
    /// the outcome, and a resource that a stopped publish made is found again by its name.
    ///
    /// Only reached after `authorize(siteDirectory:configDirectory:)` returned `.ready` and the shared
    /// build+`PreDeployCheck` spine passed — the worker-name-conflict check that used to run at
    /// the top of `SocialWorkerProvisionCommand.provision` is superseded by `authorize` above, so
    /// it isn't repeated here.
    public func publish(context: DeployTargetContext) async -> DeployCommand.Result {
        // A lookup that fails doesn't stop the publish: a token that reaches one account is the
        // common case, and `cf` picks that account by itself.
        let accountID = await cloudflareTarget.accountIDSource(context.credential)
        let failure = await LogCenter.shared.step("set up Cloudflare", source: "worker-provision:\(context.siteID)") {
            await provision(context: context, accountID: accountID)
        }
        if let failure {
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
            context = context.adding(environment: [CloudflareInvocation.deploySecretsEnvironmentKey: secrets])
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
    ///   - accountID: The account found for the token, or `nil` for `cf` to pick the
    ///     token's only one.
    public func provision(context: DeployTargetContext, accountID: String?) async -> DeployCommand.Result? {
        deploySecrets = [:]
        deploySecrets[TurnstileWidgets.secretName] = turnstileSecret
        inboxStorageFailed = false
        var environment = context.baseEnvironment
        environment["CLOUDFLARE_API_TOKEN"] = context.credential
        environment["CLOUDFLARE_ACCOUNT_ID"] = accountID
        let source = "worker-provision:\(context.siteID)"
        heldDurableObjectClasses = await cloudflareTarget.heldDurableObjectClasses(
            workerName: siteName, accountID: accountID, apiToken: context.credential, source: source)
        let hasRunningExperiment = experiments.contains(where: { $0.status == "running" })

        if workers.contains(where: { $0.resources.needsD1 }) || hasRunningExperiment {
            if resources.d1DatabaseID == nil {
                switch await create(.database, named: "\(siteName)-social", context: context, environment: environment, source: source) {
                case .success(let id): resources.d1DatabaseID = id
                case .failure(let failure): return failure
                }
            }
        }

        if WorkerComposition.needsSocialKV(workers: workers, mcpEnabled: mcpEnabled) {
            if resources.kvNamespaceID == nil {
                switch await create(.namespace, named: "\(siteName)-social", context: context, environment: environment, source: source) {
                case .success(let id): resources.kvNamespaceID = id
                case .failure(let failure): return failure
                }
            }
        }

        // An EmDash site's Worker has a `MEDIA` bucket of its own, which the pictures share.
        if composeInto == nil, WorkerComposition.needsMediaBucket(
            workers: workers, mastodonWritesSince: mastodonWritesSince) {
            if resources.r2BucketName == nil {
                switch await create(.bucket, named: "\(siteName)-media", context: context, environment: environment, source: source) {
                case .success(let name): resources.r2BucketName = name
                case .failure(let failure): return failure
                }
            }
        }

        let hasSolidPodOrWebdav = workers.contains(where: {
            $0.id == WorkerComposition.solidPodWorkerID || $0.id == WorkerComposition.webdavWorkerID
        })
        if hasSolidPodOrWebdav {
            if resources.podBlobsR2BucketName == nil {
                switch await create(.bucket, named: "\(siteName)-pod-blobs", context: context, environment: environment, source: source) {
                case .success(let name): resources.podBlobsR2BucketName = name
                case .failure(let failure): return failure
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
                switch await create(.namespace, named: "\(siteName)-inbox", context: context, environment: environment, source: source) {
                case .success(let id): resources.inboxKVNamespaceID = id
                case .failure:
                    // A site from a starter with a form has Inbox Capture from its first day, before
                    // anybody could check the owner's sign-in. The rest of the site is worth a publish
                    // without it. The caller tells the owner, and the next publish tries again.
                    inboxStorageFailed = true
                    await LogCenter.shared.append(
                        source: source, level: .warn,
                        text: "couldn't make the storage for messages, so this publish goes on without Inbox Capture")
                }
            }
            if !inboxStorageFailed, resources.inboxAccountID == nil {
                resources.inboxAccountID = await accountIDSource(context.credential)
            }
        }

        let hasActivityPub = workers.contains(where: { $0.id == WorkerComposition.activitypubWorkerID })
        if hasActivityPub {
            let keys: ActivityPubKeyProvisioning.Secrets
            do {
                keys = try keyPairSource(context.siteID)
            } catch {
                return .failed(reason: "couldn't prepare ActivityPub signing key: \(error)", exitCode: nil)
            }
            deploySecrets["AP_PRIVATE_KEY"] = keys.privateKeyPem
            deploySecrets["AP_PUBLIC_KEY"] = keys.publicKeyPem
            deploySecrets["AP_PUBLISH_TOKEN"] = keys.publishToken
        }

        let hasSolidOidc = workers.contains(where: { $0.id == WorkerComposition.solidOidcWorkerID })
        if hasSolidOidc {
            do {
                deploySecrets["OIDC_SIGNING_KEY"] = try solidOidcSigningKeySource(context.siteID)
            } catch {
                return .failed(reason: "couldn't prepare Solid-OIDC signing key: \(error)", exitCode: nil)
            }
        }

        let hasWebdav = workers.contains(where: { $0.id == WorkerComposition.webdavWorkerID })
        if hasWebdav {
            do {
                deploySecrets["WEBDAV_PEPPER"] = try webdavPepperSource(context.siteID)
            } catch {
                return .failed(reason: "couldn't prepare WebDAV pepper: \(error)", exitCode: nil)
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
            switch await create(.queue, named: "\(siteName)-webmention", context: context, environment: environment, source: source) {
            case .success(let name): resources.queueName = name
            case .failure(let failure): return failure
            }
        }

        if needsWebSubQueue {
            switch await create(.queue, named: "\(siteName)-websub", context: context, environment: environment, source: source) {
            case .success(let name): resources.websubQueueName = name
            case .failure(let failure): return failure
            }
        }

        if needsMicrosubQueue {
            switch await create(.queue, named: "\(siteName)-microsub", context: context, environment: environment, source: source) {
            case .success(let name): resources.microsubQueueName = name
            case .failure(let failure): return failure
            }
        }

        if let failure = persistConfig(context: context) {
            return failure
        }

        let hasIndieAuth = workers.contains(where: { $0.id == WorkerComposition.indieauthWorkerID })
        if hasIndieAuth, let failure = await sendSignInSecrets(
            context: context, environment: environment, source: source) {
            return failure
        }
        // `cf` applies migrations to a database by its id, from the directory it's given (#2081).
        // It works on the remote database by default: only the global `--local` flag (default false)
        // turns to local state, so no `--remote` is needed. Its "continue?" prompt answers yes when
        // there's no terminal. AUTH_DB and EXPERIMENTS_DB are one database with one migrations
        // directory, so one run covers both.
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

    // MARK: - Subcommand seam

    private enum ResourceKind { case database, namespace, bucket, queue }

    /// Creates a resource, and returns its ID, or its name for a bucket or a queue, which are bound by
    /// name. When it can't be created because it is there already, made by a publish that stopped
    /// before its ID was recorded, that one is used: the names are this Worker's own.
    private func create(
        _ kind: ResourceKind, named name: String, context: DeployTargetContext, environment: [String: String], source: String
    ) async -> StepResult {
        let step: DeployStep = switch kind {
        case .database: .createDatabase(named: name)
        case .namespace: .createNamespace(titled: name)
        case .bucket: .createBucket(named: name)
        case .queue: .createQueue(named: name)
        }
        switch await run(step, context: context, environment: environment, source: source) {
        case .success(let output):
            if kind == .bucket || kind == .queue { return .success(name) }
            guard let id = SocialWorkerProvisionCommand.extractResourceID(from: output) else {
                return .failure(.failed(reason: "cf created \(name) but its id wasn't found in the answer", exitCode: 0))
            }
            return .success(id)
        case .failure(let failure):
            let existing = await find(kind, named: name, context: context, environment: environment, source: source)
            return existing.map(StepResult.success) ?? .failure(failure)
        }
    }

    /// The ID, or the name for a bucket or a queue, of the account's resource with this name, or
    /// `nil` when there is none or it can't be looked up.
    private func find(
        _ kind: ResourceKind, named name: String, context: DeployTargetContext, environment: [String: String], source: String
    ) async -> String? {
        func output(_ step: DeployStep) async -> String? {
            guard case .success(let output) = await run(step, context: context, environment: environment, source: source)
            else { return nil }
            return output
        }
        switch kind {
        case .database:
            return await output(.listDatabases(named: name)).flatMap {
                EmDashDeployTarget.existingID(named: name, nameKey: "name", idKey: "uuid", in: $0)
            }
        case .bucket:
            return await output(.getBucket(named: name)) == nil ? nil : name
        case .queue:
            return await output(.listQueues(named: name)).flatMap {
                EmDashDeployTarget.existingID(named: name, nameKey: "queue_name", idKey: "queue_name", in: $0)
            }
        case .namespace:
            for page in 1...EmDashDeployTarget.maxNamespacePages {
                guard let list = await output(.listNamespaces(page: page)),
                      let entries = EmDashDeployTarget.jsonArray(in: list) else { return nil }
                if let id = EmDashDeployTarget.existingID(named: name, nameKey: "title", idKey: "id", in: list) { return id }
                if entries.count < DeployStep.namespacesPerPage { return nil }
            }
            return nil
        }
    }

    private enum StepResult {
        case success(String)
        case failure(DeployCommand.Result)
    }

    /// Runs one `cf` subcommand (`d1 create`, `queues create`, `d1 migrations apply`,
    /// etc.) through `context.executor`, translating a non-zero (or missing) exit code into a
    /// `DeployCommand.Result.failed`. `result.output` already carries the stdout-or-stderr
    /// fallback for this step (`ContainerDeployExecutor.run`), so no fallback is needed here.
    private func run(
        _ step: DeployStep, context: DeployTargetContext, environment: [String: String], source: String
    ) async -> StepResult {
        let result = await context.executor.run(
            step: step, siteDirectory: context.siteDirectory, environment: environment, source: source)
        guard let exitCode = result.exitCode, exitCode == 0 else {
            return .failure(.failed(reason: result.cloudflareSetupFailureReason, exitCode: result.exitCode))
        }
        return .success(result.output)
    }

    /// Sends the secrets that signing in to the site needs (#2707), and the key for notifications to
    /// Mastodon apps: each one only when the Worker has none, or when the owner made a new password.
    /// If the Worker's list can't be read, the publish stops rather than risk replacing one.
    private func sendSignInSecrets(
        context: DeployTargetContext, environment: [String: String], source: String
    ) async -> DeployCommand.Result? {
        let listed = await context.executor.run(
            step: .listSecrets(worker: siteName),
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
        for (name, value) in secrets { deploySecrets[name] = value }
        if !names.contains(MastodonAppAccess.pushKeyName),
           workers.contains(where: { $0.id == WorkerComposition.mastodonApiWorkerID }) {
            // Apps work without notifications, so a key that can't be made doesn't stop the publish.
            do {
                deploySecrets[MastodonAppAccess.pushKeyName] = try MastodonAppAccess.pushKey(
                    siteID: context.siteID, secretStore: signInSecretStore)
            } catch {
                await LogCenter.shared.append(
                    source: source, level: .warn,
                    text: "couldn't prepare the key for notifications to Mastodon apps, so they get none yet: \(error)")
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
                source: "worker-provision:\(siteID)", level: .warn,
                text: "the site has its owner password, but this Mac couldn't record that: \(error)")
        }
    }

    // MARK: - Config persistence

    /// The `.site-config` flags of ``endpointFlags(afterProvisioning:)``, for the publish
    /// executor to copy into its checkout.
    static let liveEndpointFlags = ["WEBMENTION_RECEIVE_ENABLED", "MICROPUB_ENABLED", "WEBSUB_ENABLED"]

    /// Regenerates `Config/cloudflare.config.ts` from `resources`/`workers`/`routeClaims`/etc.
    /// and reconciles `.site-config`'s derived `*_ENABLED` flags to the current true state. Copied
    /// from `SocialWorkerProvisionCommand.persistConfig` (#1821 Task 13) — moved rather than
    /// shared because it's provisioning-specific logic and reads `resources` (this actor's own
    /// current truth) directly instead of taking it as a parameter.
    private func persistConfig(context: DeployTargetContext) -> DeployCommand.Result? {
        let siteDirectory = context.siteDirectory
        let configDirectory = context.configDirectory
        do {
            try recordJoinDate(siteDirectory: siteDirectory)
            let composition = try WorkerComposition.compose(
                siteName: siteName,
                workers: workers,
                routeClaims: routeClaims,
                resources: resources,
                inboxCaptureEnabled: inboxCaptureEnabled && !inboxStorageFailed,
                inboxKVNamespaceID: resources.inboxKVNamespaceID,
                inboxForwardEmail: inboxForwardEmail,
                siteURL: siteURL,
                displayName: displayName,
                activityPubActorType: activityPubActorType,
                moderators: moderators,
                apUsername: apUsername, apIcon: apIcon, alsoKnownAs: alsoKnownAs, apProfile: apProfile,
                apActorSlug: apActorSlug, apSharedInbox: apSharedInbox,
                bearerTokensSince: bearerTokensSince,
                mastodonWritesSince: mastodonWritesSince, apPublished: apPublished,
                experiments: experiments, mcpEnabled: mcpEnabled,
                issuesEnabled: issuesEnabled, issuesProof: issuesProof,
                host: composeInto == nil ? .staticAssets : .emdash,
                heldDurableObjectClasses: heldDurableObjectClasses ?? []
            )
            if let worker = composition.staticSiteWorker {
                try CloudflareConfigFile.writeStaticSite(worker, configDirectory: configDirectory)
            }
            try composeInto?(composition)
            try writeEndpointFlags(siteDirectory: siteDirectory, afterProvisioning: false)
            return nil
        } catch {
            return .failed(reason: "couldn't write the Worker's configuration: \(error)", exitCode: nil)
        }
    }

    /// Writes the join date of an actor that this publish makes, so that every later publish sends
    /// the same one. An actor that Cloudflare already holds or may hold, or that is older than the
    /// site's Worker, gets no date: today's would be wrong, and other servers would show it.
    private func recordJoinDate(siteDirectory: URL) throws {
        guard apPublished == nil, apActorSlug == nil,
              workers.contains(where: { $0.id == WorkerComposition.activitypubWorkerID }),
              let heldDurableObjectClasses, !heldDurableObjectClasses.contains("ActivityPubObject")
        else { return }
        let now = ISO8601Timestamp.string(from: Date())
        try SiteConfigFile.update(in: siteDirectory) {
            $0 = SiteConfigFile.upsert([(ActivityPubActor.publishedKey, now)], into: $0)
        }
        apPublished = now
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
    /// - Parameter afterProvisioning: Also counts a resource that ``provision(context:accountID:)`` is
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
        try SiteConfigFile.update(in: siteDirectory) { config in
            let on = liveEndpointFlags.filter { SiteConfigFile.value(forKey: $0, in: config) == "true" }
            guard !on.isEmpty else { return }
            config = SiteConfigFile.upsert(on.map { ($0, "false") }, into: config)
        }
    }

    /// Writes every flag, also the ones that are off, so a publish always reconciles them: a site
    /// that turns webmention off must stop advertising an endpoint its Worker no longer serves.
    private func writeEndpointFlags(siteDirectory: URL, afterProvisioning: Bool) throws {
        let flags = endpointFlags(afterProvisioning: afterProvisioning).map { ($0.key, $0.live ? "true" : "false") }
        try SiteConfigFile.update(in: siteDirectory) { $0 = SiteConfigFile.upsert(flags, into: $0) }
    }
}
