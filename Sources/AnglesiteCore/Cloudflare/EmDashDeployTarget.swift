import Foundation
import Synchronization

/// Publishes a provisioned EmDash site (#2103, decision 7 in
/// `docs/specs/2026-09-28-external-cms-content-source-decision.md`): one Worker in the owner's
/// Cloudflare account that server-renders the site against EmDash, with EmDash's content in D1
/// and its media in R2. The owner never configures any of it (decision D1).
///
/// Wraps ``CloudflareDeployTarget`` like ``SocialWorkerProvisionTarget`` does, but provisions in
/// ``prepare(context:)``, before the build, because the site's Cloudflare adapter reads the
/// Worker config at build time:
///
/// 1. Creates the site's D1 database, R2 media bucket and session KV namespace, each only if
///    `SiteSettings.emdashResources` doesn't already record it, saving after each one so a failed
///    publish resumes where it stopped.
/// 2. Writes the Worker config (``EmDashWorkerConfig``) to `Config/wrangler.toml`, with Workers
///    Caching on only when the owner said the account is on the Workers Paid plan
///    (`SiteSettings.emdashWorkersPaidPlan`, #2116), and the same Worker for `cf` and adapter 15
///    to `Config/cloudflare.config.ts` (#2081). The build reads whichever its adapter takes.
/// 3. Pushes `EMDASH_ENCRYPTION_KEY`, generated once and kept in the platform secret store.
///
/// A site that publishes with `cf` (its installed packages are `@astrojs/cloudflare` 15 and `cf`,
/// #2081 slice 4) does steps 1 and 3 with `cf`: resources by name and id, and the key sent with the
/// deploy itself (`cf deploy --secrets-file`), since `cf` has no command that sets one secret
/// without putting its value on the command line. A site still on adapter 14 keeps `wrangler`.
///
/// The shared spine then builds and runs the pre-deploy gate (in its server-rendered mode, #2055)
/// before ``publish(context:)`` runs `wrangler deploy` through `CloudflareDeployTarget` and records
/// where Open EmDash goes. EmDash applies its own database migrations on first request, and the
/// owner creates the first EmDash account on its setup page.
///
/// The site's social endpoints (Webmention, ActivityPub, IndieAuth…) run in the same Worker
/// (#2162): `prepare` provisions them through a ``SocialWorkerProvisionTarget`` whose config is
/// composed into the EmDash Worker's, and the overlay's `src/worker.ts` routes to them.
public actor EmDashDeployTarget: DeployTarget {
    public static let id = "cloudflare-emdash"

    /// Reads the site's EmDash encryption key, creating it the first time.
    public typealias EncryptionKeySource = @Sendable (_ siteID: String) throws -> String

    private let cloudflareTarget: CloudflareDeployTarget
    private let siteName: String
    private let encryptionKeySource: EncryptionKeySource
    private let secretRunner: SocialWorkerProvisionCommand.SecretRunner
    private let makeSocial: SocialProvisioner?

    /// The secrets `prepare` found missing on a `cf` site's Worker, which `publish` sends with the
    /// new version (#2081 slice 4). Empty for a site on wrangler, which pushes them in `prepare`.
    private var deploySecrets: [String: String] = [:]
    /// True for this publish when the Cloudflare account couldn't be looked up, so `cf` runs without
    /// `CLOUDFLARE_ACCOUNT_ID` (PR #2522 review). A failed `cf` step that names an account then
    /// gets `accountHint` added to its reason.
    private var accountUnresolved = false

    /// What provisioned the social endpoints for this publish, to tell when their secrets arrived.
    private var social: SocialWorkerProvisionTarget?

    /// The social endpoints' resources once `prepare` has provisioned them (#2162), recorded by
    /// the caller as `SiteSettings.provisionedWorkerResources`. `nil` for a site with none.
    public private(set) var socialResources: WorkerComposition.ProvisionedResources?

    /// Builds the provisioner for the site's social endpoints, given the function that composes
    /// their bindings into this Worker's config. `nil` when the site has no social endpoints.
    public typealias SocialProvisioner = @Sendable (
        _ composeInto: @escaping SocialWorkerProvisionTarget.ComposeInto
    ) -> SocialWorkerProvisionTarget

    public init(
        cloudflareTarget: CloudflareDeployTarget,
        siteName: String,
        encryptionKeySource: @escaping EncryptionKeySource = EmDashDeployTarget.defaultEncryptionKeySource,
        secretRunner: @escaping SocialWorkerProvisionCommand.SecretRunner,
        social: SocialProvisioner? = nil
    ) {
        self.cloudflareTarget = cloudflareTarget
        self.siteName = siteName
        self.encryptionKeySource = encryptionKeySource
        self.secretRunner = secretRunner
        self.makeSocial = social
    }

    /// The production key source: the platform secret store (Keychain on macOS).
    public static let defaultEncryptionKeySource: EncryptionKeySource = { siteID in
        try EmDashWorkerConfig.encryptionKey(siteID: siteID, secretStore: PlatformSecretStore.make())
    }

    public nonisolated var rendersOnServer: Bool { true }

    /// The full `CloudflareDeployTarget` gate, then the `workerProvisioned` marker, as
    /// `SocialWorkerProvisionTarget` does, so a retried first publish doesn't read this site's own
    /// Worker name as someone else's.
    public func authorize(siteDirectory: URL, configDirectory: URL) async -> DeployTargetAuthorization {
        let authorization = await cloudflareTarget.authorize(siteDirectory: siteDirectory, configDirectory: configDirectory)
        if case .ready = authorization {
            await CloudflareDeployTarget.persistWorkerProvisioned(configDirectory: configDirectory)
        }
        return authorization
    }

    /// Provisions before the build, because the build copies the resources' ids into the server
    /// bundle's config. That also means a first publish the pre-deploy gate then refuses has
    /// already created the site's (empty) database, bucket and session store and pushed its key:
    /// deliberate. Nothing is published, and the next publish reuses them rather than creating
    /// more. Each resource is looked up by its name before it's created, so a publish interrupted
    /// between creating one and recording it, or a lost settings file, adopts what's already there
    /// instead of failing on "already exists".
    public func prepare(context: DeployTargetContext) async -> DeployCommand.Result? {
        guard WorkerComposition.isValidSiteName(siteName) else {
            return .failed(reason: "invalid Worker name: \(siteName)", exitCode: nil)
        }
        var environment = context.baseEnvironment
        environment["CLOUDFLARE_API_TOKEN"] = context.credential
        let source = "emdash-provision:\(context.siteID)"
        let store = SiteConfigStore(configDirectory: context.configDirectory)
        var resources: EmDashWorkerConfig.Resources
        let workersPaidPlan: Bool
        do {
            let settings = try await store.load()
            resources = settings.emdashResources ?? .init()
            workersPaidPlan = settings.emdashWorkersPaidPlan == true
        } catch {
            // Without the record, every resource would have to be looked up again; a settings file
            // that can't be read is worth stopping for rather than guessing past.
            return .failed(reason: "couldn't read this site's settings: \(error)", exitCode: nil)
        }

        // #2081 slice 4: the site's own `cf` when it publishes with `cf`, else wrangler, as before.
        deploySecrets = [:]
        social = nil
        accountUnresolved = false
        let tool: Tool
        let probe = await context.executor.run(
            step: .cfSubcommand(args: ["--version"]),
            siteDirectory: context.siteDirectory, environment: environment, source: source)
        switch probe.exitCode {
        case 0:
            tool = .cf
            // `cf` stops when the token reaches more than one account and none is named.
            // A lookup that fails doesn't stop the publish: a token that reaches one account is the
            // common case, and cf picks that account by itself. If cf then stops on the account,
            // its reason gets `accountHint`.
            if let accountID = await cloudflareTarget.accountIDSource(context.credential) {
                environment["CLOUDFLARE_ACCOUNT_ID"] = accountID
            } else {
                accountUnresolved = true
            }
        case WranglerInvocation.notCloudflareToolchainExitCode:
            tool = .wrangler
        default:
            return .failed(
                reason: probe.output.isEmpty ? "couldn't run this site's cf tool" : probe.output,
                exitCode: probe.exitCode)
        }

        if resources.d1DatabaseID == nil {
            let name = EmDashWorkerConfig.databaseName(siteName: siteName)
            let found: String?
            switch await run(tool.listDatabases(named: name), context: context, environment: environment, source: source) {
            case .failure(let failure): return failure
            case .success(let output):
                if tool == .cf, Self.jsonArray(in: output) == nil {
                    return Self.unreadableList("D1 databases", output)
                }
                found = Self.existingID(named: name, nameKey: "name", idKey: "uuid", in: output)
            }
            let id: String
            if let found {
                id = found
            } else {
                switch await run(tool.createDatabase(named: name), context: context, environment: environment, source: source) {
                case .failure(let failure):
                    return failure
                case .success(let output):
                    guard let created = SocialWorkerProvisionCommand.extractResourceID(from: output) else {
                        return .failed(reason: "\(tool.name) created D1 database \(name) but no database id was found", exitCode: 0)
                    }
                    id = created
                }
            }
            guard EmDashWorkerConfig.isPlainIdentifier(id) else {
                return .failed(reason: "\(tool.name) created D1 database \(name) but no database id was found", exitCode: 0)
            }
            resources.d1DatabaseName = name
            resources.d1DatabaseID = id
            await save(resources, to: store)
        }

        if resources.mediaBucketName == nil {
            let name = EmDashWorkerConfig.mediaBucketName(siteName: siteName)
            guard WorkerSiteName.isValidR2BucketName(name) else {
                return .failed(reason: "invalid R2 bucket name: \(name)", exitCode: nil)
            }
            // Bucket names are per account, so a bucket the lookup finds is this site's own.
            let exists = await context.executor.run(
                step: tool.getBucket(named: name),
                siteDirectory: context.siteDirectory, environment: environment, source: source).exitCode == 0
            if !exists {
                switch await run(tool.createBucket(named: name), context: context, environment: environment, source: source) {
                case .failure(let failure): return failure
                case .success: break
                }
            }
            resources.mediaBucketName = name
            await save(resources, to: store)
        }

        if resources.sessionKVNamespaceID == nil {
            let title = EmDashWorkerConfig.sessionNamespaceTitle(siteName: siteName)
            let found: String?
            switch await findNamespace(titled: title, tool: tool, context: context, environment: environment, source: source) {
            case .failure(let failure): return failure.result
            case .success(let id): found = id
            }
            let id: String
            if let found {
                id = found
            } else {
                switch await run(tool.createNamespace(titled: title), context: context, environment: environment, source: source) {
                case .failure(let failure):
                    return failure
                case .success(let output):
                    guard let created = SocialWorkerProvisionCommand.extractResourceID(from: output) else {
                        return .failed(reason: "\(tool.name) created KV namespace \(title) but no namespace id was found", exitCode: 0)
                    }
                    id = created
                }
            }
            guard EmDashWorkerConfig.isPlainIdentifier(id) else {
                return .failed(reason: "\(tool.name) created KV namespace \(title) but no namespace id was found", exitCode: 0)
            }
            resources.sessionKVNamespaceID = id
            await save(resources, to: store)
        }

        do {
            let toml = try EmDashWorkerConfig.toml(workerName: siteName, resources: resources, cache: workersPaidPlan)
            try WranglerConfigFile.write(toml, configDirectory: context.configDirectory)
        } catch {
            return .failed(reason: "couldn't write the EmDash Worker's configuration: \(error)", exitCode: nil)
        }
        let workerName = siteName, provisioned = resources
        // With social endpoints, `provisionSocial` reads these and writes the file again.
        var heldClasses: [String] = []
        if makeSocial == nil, tool == .cf {
            heldClasses = await cloudflareTarget.heldDurableObjectClasses(
                workerName: siteName, accountID: environment["CLOUDFLARE_ACCOUNT_ID"], apiToken: context.credential,
                source: source)
        }
        let kept = heldClasses
        if let reason = Self.writeCloudflareConfig(configDirectory: context.configDirectory, render: {
            try EmDashWorkerConfig.cloudflareConfig(
                workerName: workerName, resources: provisioned, cache: workersPaidPlan, heldDurableObjectClasses: kept)
        }) {
            await LogCenter.shared.append(source: source, stream: .stderr, text: reason)
        }

        if let failure = await pushEncryptionKeyIfMissing(tool: tool, context: context, environment: environment, source: source) {
            return failure
        }
        let socialTool: SocialWorkerProvisionTarget.Tool =
            tool == .cf ? .cf(accountID: environment["CLOUDFLARE_ACCOUNT_ID"]) : .wrangler
        return await provisionSocial(context: context, resources: resources, cache: workersPaidPlan, tool: socialTool)
    }

    /// Provisions the site's social endpoints into this Worker (#2162), after EmDash's own
    /// resources, so every write of the config carries both. Their resources, secrets and D1
    /// migrations are the social Worker's, and are created the same way; only the config differs.
    /// With `cf` (#2081) they're created with the same tool as EmDash's own, and their secrets go
    /// with the deploy beside EmDash's key.
    private func provisionSocial(
        context: DeployTargetContext, resources: EmDashWorkerConfig.Resources, cache: Bool,
        tool: SocialWorkerProvisionTarget.Tool
    ) async -> DeployCommand.Result? {
        guard let makeSocial else {
            // The site has no social endpoints now, but it may have had some at its last publish.
            do {
                try SocialWorkerProvisionTarget.clearEndpointFlags(siteDirectory: context.siteDirectory)
                return nil
            } catch {
                return .failed(reason: "couldn't save which endpoints this site has: \(error)", exitCode: nil)
            }
        }
        let siteName = siteName
        let configDirectory = context.configDirectory
        let source = "emdash-provision:\(context.siteID)"
        // The compose closure is synchronous, so a write failure is kept here and logged after
        // provisioning returns, in order with the rest of the publish's log.
        let writeFailure = CloudflareConfigWriteFailure()
        let social = makeSocial { configuration in
            let toml = try EmDashWorkerConfig.toml(workerName: siteName, resources: resources, cache: cache, social: configuration)
            // The same Worker for `cf` (#2081), written beside the TOML the caller saves.
            if let reason = Self.writeCloudflareConfig(configDirectory: configDirectory, render: {
                try EmDashWorkerConfig.cloudflareConfig(
                    workerName: siteName, resources: resources, cache: cache, social: configuration)
            }) {
                writeFailure.record(reason)
            }
            return toml
        }
        var failure = await social.provision(context: context, tool: tool)
        if let reason = writeFailure.latest {
            await LogCenter.shared.append(source: source, stream: .stderr, text: reason)
        }
        self.social = social
        socialResources = await social.resources
        let socialSecrets = await social.deploySecrets
        deploySecrets.merge(socialSecrets) { own, _ in own }
        if case .cf = tool, accountUnresolved { failure = failure.map(Self.addingAccountHint) }
        return failure
    }

    /// Writes `Config/cloudflare.config.ts` (#2081), the same Worker as `Config/wrangler.toml` for
    /// `@astrojs/cloudflare` 15 and `cf`, and returns why it couldn't, or `nil`. A failure doesn't
    /// stop the publish, because a site still on adapter 14 never reads the file; the caller logs
    /// the reason, and any old copy is removed, so an adapter 15 build stops at staging with that
    /// reason rather than building against an old configuration.
    static func writeCloudflareConfig(configDirectory: URL, render: () throws -> String) -> String? {
        do {
            try CloudflareConfigFile.write(try render(), configDirectory: configDirectory)
            return nil
        } catch {
            CloudflareConfigFile.remove(configDirectory: configDirectory)
            return "couldn't write \(CloudflareConfigFile.filename) for Cloudflare's adapter 15: \(error)"
        }
    }

    /// Pushes `EMDASH_ENCRYPTION_KEY` only when the Worker doesn't already hold it. The key lives
    /// in this Mac's secret store, so another Mac (or a reset Keychain) has none and would make a
    /// new one; pushing that would make every plugin secret EmDash encrypted with the old key
    /// unreadable. So the Worker's own secret list decides: already there, nothing is pushed and
    /// no key is made here. A Worker that doesn't exist yet (the first publish) gets the key;
    /// `wrangler secret put` creates it as a draft, non-interactively, for the deploy to replace.
    /// On a `cf` site the key instead goes with the deploy (#2081 slice 4): `publish` sends it as
    /// `cf deploy --secrets-file`, which keeps every secret the file doesn't name.
    /// If the list can't be read, the publish stops rather than risk replacing the key.
    private func pushEncryptionKeyIfMissing(
        tool: Tool, context: DeployTargetContext, environment: [String: String], source: String
    ) async -> DeployCommand.Result? {
        let name = EmDashWorkerConfig.encryptionKeySecretName
        let listed = await context.executor.run(
            step: tool.listSecrets(worker: siteName),
            siteDirectory: context.siteDirectory, environment: environment, source: source)
        let (names, failure) = Self.secretNames(in: listed)
        if let failure { return failure }
        if names.contains(name) { return nil }

        let key: String
        do {
            key = try encryptionKeySource(context.siteID)
        } catch {
            return .failed(reason: "couldn't prepare EmDash's encryption key: \(error)", exitCode: nil)
        }
        if tool == .cf {
            deploySecrets[name] = key
            return nil
        }
        do {
            let result = try await secretRunner(context.siteDirectory, name, key, environment, source)
            guard result.exitCode == 0 else {
                let output = result.stdout.isEmpty ? result.stderr : result.stdout
                return .failed(reason: "couldn't push \(name): \(output)", exitCode: result.exitCode)
            }
        } catch {
            return .failed(reason: "couldn't push \(name): \(error)", exitCode: nil)
        }
        return nil
    }

    /// The names of the secrets that a Worker holds, from what `Tool.listSecrets(worker:)` answered:
    /// none for a Worker that doesn't exist yet. With the names comes the failure to stop on, when
    /// the list can't be read.
    static func secretNames(in listed: DeployStepResult) -> (names: Set<String>, failure: DeployCommand.Result?) {
        guard listed.exitCode == 0 else {
            if isWorkerNotFound(listed.output) { return ([], nil) }
            return ([], .failed(
                reason: listed.output.isEmpty ? "couldn't read the names of the Worker's secrets" : listed.output,
                exitCode: listed.exitCode))
        }
        guard let secrets = jsonArray(in: listed.output) else {
            return ([], .failed(reason: "couldn't read the names of the Worker's secrets: \(listed.output)", exitCode: 0))
        }
        return (Set(secrets.compactMap { $0["name"] as? String }), nil)
    }

    /// A Worker that hasn't been deployed yet, as `wrangler secret list` says it, or as `cf`
    /// prints the API's error code for it (`[10007]`, "This Worker does not exist on your
    /// account").
    static func isWorkerNotFound(_ output: String) -> Bool {
        output.range(of: #"Worker "[^"]*"( \(env: [^)]*\))? not found"#, options: .regularExpression) != nil
            || output.contains("[10007]")
    }

    /// The JSON object `publish` hands the deploy step as ``WranglerInvocation/deploySecretsEnvironmentKey``,
    /// or `nil` when there's nothing to send.
    static func deploySecretsJSON(_ secrets: [String: String]) -> String? {
        guard !secrets.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: secrets, options: [.sortedKeys])
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// The JSON array in a wrangler command's output, which may carry warnings (`▲ [WARNING] …`)
    /// around it: the first `[` from which the rest, up to the last `]`, parses as an array.
    static func jsonArray(in output: String) -> [[String: Any]]? {
        guard let end = output.lastIndex(of: "]") else { return nil }
        var index = output.startIndex
        while let start = output[index..<end].firstIndex(of: "[") {
            if let data = String(output[start...end]).data(using: .utf8),
               let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                return array
            }
            index = output.index(after: start)
        }
        return nil
    }

    /// The id of the resource called `name` in a wrangler list's JSON output, if one exists.
    static func existingID(named name: String, nameKey: String, idKey: String, in output: String) -> String? {
        jsonArray(in: output)?.first { ($0[nameKey] as? String) == name }?[idKey] as? String
    }

    /// `wrangler deploy` and its post-publish effects through `CloudflareDeployTarget`, then, on
    /// success, where Open EmDash goes: EmDash's admin on the URL the site was published at.
    public func publish(context: DeployTargetContext) async -> DeployCommand.Result {
        var context = context
        if let secrets = Self.deploySecretsJSON(deploySecrets) {
            context = context.adding(environment: [WranglerInvocation.deploySecretsEnvironmentKey: secrets])
        }
        let result = await cloudflareTarget.publish(context: context, serverRendered: rendersOnServer)
        if case .succeeded = result { await social?.didDeploySecrets(siteID: context.siteID) }
        if case .succeeded(let url, _) = result, let adminURL = Self.adminURL(siteURL: url) {
            let store = SiteConfigStore(configDirectory: context.configDirectory)
            do {
                _ = try await store.update { $0.emdashAdminURL = adminURL }
            } catch {
                // The site is published either way; Open EmDash picks the URL up on the next
                // publish. Logged, because the owner would otherwise see Open EmDash stay off.
                await LogCenter.shared.append(
                    source: "emdash-provision:\(context.siteID)", stream: .stderr,
                    text: "couldn't record the EmDash admin address: \(error)")
            }
        }
        return result
    }

    /// EmDash's admin for a site published at `siteURL`, when that URL is `https`.
    static func adminURL(siteURL: URL) -> URL? {
        guard siteURL.scheme == "https", let host = siteURL.host, !host.isEmpty,
              var components = URLComponents(url: siteURL, resolvingAgainstBaseURL: false)
        else { return nil }
        components.path = "/_emdash/admin"
        components.query = nil
        components.fragment = nil
        return components.url
    }

    // MARK: - Helpers

    /// Which tool provisions the site's resources (#2081 slice 4), and its arguments for each step.
    enum Tool: Equatable {
        /// The site's own `cf`: it publishes with `@astrojs/cloudflare` 15 and `cf`.
        case cf
        /// `wrangler`, for a site still on adapter 14.
        case wrangler

        var name: String { self == .cf ? "cf" : "wrangler" }

        /// Namespaces `cf` asks for at a time; Cloudflare's own default is 20.
        static let namespacesPerPage = 100

        func listDatabases(named name: String) -> DeployStep {
            self == .cf
                ? .cfSubcommand(args: ["d1", "list", "--name", name])
                : .wranglerSubcommand(args: ["d1", "list", "--json"])
        }

        func createDatabase(named name: String) -> DeployStep {
            self == .cf
                ? .cfSubcommand(args: ["d1", "create", "--name", name])
                : .wranglerSubcommand(args: ["d1", "create", name])
        }

        func getBucket(named name: String) -> DeployStep {
            self == .cf
                ? .cfSubcommand(args: ["r2", "buckets", "get", name])
                : .wranglerSubcommand(args: ["r2", "bucket", "info", name, "--json"])
        }

        func createBucket(named name: String) -> DeployStep {
            self == .cf
                ? .cfSubcommand(args: ["r2", "buckets", "create", "--name", name])
                : .wranglerSubcommand(args: ["r2", "bucket", "create", name])
        }

        /// One page of namespaces for `cf`, which lists a page at a time; wrangler lists them all.
        func listNamespaces(page: Int) -> DeployStep {
            self == .cf
                ? .cfSubcommand(args: ["kv", "namespaces", "list", "--per-page", "\(Self.namespacesPerPage)", "--page", "\(page)"])
                : .wranglerSubcommand(args: ["kv", "namespace", "list"])
        }

        func createNamespace(titled title: String) -> DeployStep {
            self == .cf
                ? .cfSubcommand(args: ["kv", "namespaces", "create", "--title", title])
                : .wranglerSubcommand(args: ["kv", "namespace", "create", title])
        }

        func listSecrets(worker: String) -> DeployStep {
            self == .cf
                ? .cfSubcommand(args: ["workers", "secrets", "list", "--worker", worker])
                : .wranglerSubcommand(args: ["secret", "list", "--format", "json"])
        }
    }

    /// The most pages of namespaces `findNamespace` reads before it stops looking.
    static let maxNamespacePages = 100

    /// The id of the namespace titled `title`, or `nil` when none is. `cf` lists a page at a time,
    /// so it reads pages until one is short.
    private func findNamespace(
        titled title: String, tool: Tool, context: DeployTargetContext, environment: [String: String], source: String
    ) async -> Result<String?, NamespaceLookupFailure> {
        for page in 1...Self.maxNamespacePages {
            switch await run(tool.listNamespaces(page: page), context: context, environment: environment, source: source) {
            case .failure(let failure):
                return .failure(NamespaceLookupFailure(result: failure))
            case .success(let output):
                if let id = Self.existingID(named: title, nameKey: "title", idKey: "id", in: output) { return .success(id) }
                // cf always prints JSON; a list it can't read is a change in cf, not an empty
                // account, and creating on it would end in a bare "already exists" later.
                guard let entries = Self.jsonArray(in: output) else {
                    if tool == .wrangler { return .success(nil) }
                    return .failure(NamespaceLookupFailure(result: Self.unreadableList("KV namespaces", output)))
                }
                if tool == .wrangler || entries.count < Tool.namespacesPerPage { return .success(nil) }
            }
        }
        return .failure(NamespaceLookupFailure(result: .failed(
            reason: "couldn't look through every KV namespace on this account for \(title)", exitCode: nil)))
    }

    /// cf prints every command's result as JSON (`JSON.stringify` of the API's `result`, with
    /// `result_info` on stderr; cf 1.1.0 has no table output to fall back to), so output that
    /// isn't a JSON array stops the publish rather than reading as "none found".
    static func unreadableList(_ what: String, _ output: String) -> DeployCommand.Result {
        .failed(reason: "couldn't read cf's list of \(what): \(output.isEmpty ? "no output" : output)", exitCode: 0)
    }

    /// Added to a failed `cf` step's reason when Anglesite couldn't look up the Cloudflare account
    /// and cf's own message is about the account (PR #2522 review), so the owner knows what to do.
    static let accountHint = "Anglesite couldn't find which Cloudflare account to use. If your Cloudflare API token can reach more than one account, make a token for this site's account only, then publish again."

    /// `failure` with ``accountHint`` added when its reason is about the account.
    static func addingAccountHint(to failure: DeployCommand.Result) -> DeployCommand.Result {
        guard case .failed(let reason, let exitCode) = failure, mentionsAccount(reason) else { return failure }
        return .failed(reason: reason + "\n\n" + accountHint, exitCode: exitCode)
    }

    /// Whether `output` talks about a Cloudflare account, the way cf does when it can't pick one.
    static func mentionsAccount(_ output: String) -> Bool {
        output.range(of: "account", options: .caseInsensitive) != nil
    }

    private struct NamespaceLookupFailure: Error {
        let result: DeployCommand.Result
    }

    private enum StepResult {
        case success(String)
        case failure(DeployCommand.Result)
    }

    private func run(
        _ step: DeployStep, context: DeployTargetContext, environment: [String: String], source: String
    ) async -> StepResult {
        let result = await context.executor.run(
            step: step, siteDirectory: context.siteDirectory, environment: environment, source: source)
        guard let exitCode = result.exitCode, exitCode == 0 else {
            var tool = "wrangler"
            var isCf = false
            if case .cfSubcommand = step { tool = "cf"; isCf = true }
            var reason = result.output.isEmpty ? "\(tool) exited with code \(String(describing: result.exitCode))" : result.output
            if isCf, accountUnresolved, Self.mentionsAccount(result.output) {
                reason += "\n\n" + Self.accountHint
            }
            return .failure(.failed(reason: reason, exitCode: result.exitCode))
        }
        return .success(result.output)
    }

    /// Records `resources`, and the database id the withheld-pages notice reads (#2097).
    private func save(_ resources: EmDashWorkerConfig.Resources, to store: SiteConfigStore) async {
        do {
            _ = try await store.update {
                $0.emdashResources = resources
                $0.emdashD1DatabaseID = resources.d1DatabaseID
            }
        } catch {
            // Not fatal: the Worker config written below still carries every id, and a lost record
            // only means a later publish can't resume. Logged, never swallowed silently.
            await LogCenter.shared.append(
                source: "emdash-provision", stream: .stderr,
                text: "couldn't record the EmDash site's Cloudflare resources: \(error)")
        }
    }
}

// MARK: - The Workers plan question (#2116)

public extension EmDashDeployTarget {
    /// Whether Publish Site should ask the owner, before publishing, whether their Cloudflare
    /// account is on the Workers Paid plan: an EmDash site whose owner hasn't answered yet. The
    /// answer decides whether the site's Worker caches its pages
    /// (`SiteSettings.emdashWorkersPaidPlan`). A settings file that can't be read is asked about
    /// too: the answer is saved through the same store, and asking again costs one click.
    ///
    /// Reads two small files synchronously (the package marker and `settings.plist`), like the
    /// license gate's `LicensingStore` read that runs just before it in `DeployModel.deploy`.
    static func needsWorkersPlanAnswer(sourceDirectory: URL, configDirectory: URL) -> Bool {
        guard SiteEditingSurfaces.forSourceDirectory(sourceDirectory).serverRenderedDeploy else { return false }
        return (try? SiteConfigStore.read(from: configDirectory))?.emdashWorkersPaidPlan == nil
    }

    /// The Website inspector's Workers Paid setting, which changes the answer later: `nil` for a
    /// site that isn't EmDash, which has no such setting, and otherwise whether the Worker caches its
    /// pages from the next publish on. An unanswered question reads as `false`, since Publish Site
    /// leaves the cache off until the owner says otherwise.
    static func workersPaidPlanSetting(sourceDirectory: URL, configDirectory: URL) -> Bool? {
        guard SiteEditingSurfaces.forSourceDirectory(sourceDirectory).serverRenderedDeploy else { return nil }
        return (try? SiteConfigStore.read(from: configDirectory))?.emdashWorkersPaidPlan == true
    }

    /// Records the owner's answer for the site whose `Config/` is `configDirectory`.
    static func recordWorkersPlan(paid: Bool, configDirectory: URL) async throws {
        _ = try await SiteConfigStore(configDirectory: configDirectory).update { $0.emdashWorkersPaidPlan = paid }
    }
}

/// The last reason `EmDashDeployTarget` couldn't write `Config/cloudflare.config.ts` from inside a
/// synchronous compose closure, read once provisioning has returned.
private final class CloudflareConfigWriteFailure: Sendable {
    private let reason = Mutex<String?>(nil)

    func record(_ reason: String) { self.reason.withLock { $0 = reason } }

    var latest: String? { reason.withLock { $0 } }
}
