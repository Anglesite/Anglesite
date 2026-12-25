import Foundation
import Testing
import AnglesiteTestSupport
@testable import AnglesiteCore

private func worker(_ id: String, d1: Bool, kv: Bool, r2: Bool) -> WorkerDescriptor {
    WorkerDescriptor(
        id: id, displayName: id, description: "test fixture", group: "test",
        binding: .settingsActivated, resources: .init(needsD1: d1, needsKV: kv, needsR2: r2)
    )
}

private let webmentionWorker = worker("webmention", d1: true, kv: true, r2: false)
private let indieauthWorker = worker("indieauth", d1: true, kv: true, r2: false)
private let micropubWorker = worker("micropub", d1: true, kv: true, r2: true)
private let websubWorker = worker("websub", d1: true, kv: true, r2: false)
private let v2Workers = [webmentionWorker, indieauthWorker]
private let v3Workers = [webmentionWorker, indieauthWorker, micropubWorker, websubWorker]
private let solidOidcWorker = worker(WorkerComposition.solidOidcWorkerID, d1: true, kv: false, r2: false)
private let solidPodWorker = worker(WorkerComposition.solidPodWorkerID, d1: false, kv: false, r2: true)
private let webdavWorker = worker(WorkerComposition.webdavWorkerID, d1: false, kv: false, r2: true)

@Suite("SocialWorkerProvisionCommand")
struct SocialWorkerProvisionCommandTests {
    // MARK: Fake executor

    /// A `DeployExecutor` that returns canned `DeployStepResult`s per step, records the
    /// environment/arguments it was handed per step, and counts how many times each step ran.
    /// Mirrors `DeployCommandTests.swift`'s `FakeExecutor` (kept as this file's own copy, per
    /// Task 13's precedent in `SocialWorkerProvisionTargetTests.swift` — each test file that
    /// drives a full `DeployCommand` spine keeps a local copy rather than sharing one across
    /// files), plus two conveniences (`cfSubcommandArguments`/`cfSubcommandCalls`)
    /// this file's tests lean on heavily since most of them care only about the `d1`/`kv`/`r2`/
    /// `queues`/migrations argv `SocialWorkerProvisionTarget` issues via `.cfSubcommand`.
    private final class FakeExecutor: DeployExecutor, @unchecked Sendable {
        struct Call: Sendable { let step: DeployStep; let environment: [String: String]; let source: String }

        private let lock = NSLock()
        /// The Worker already has the secrets for signing in (#2707), so no test here sends them.
        private var byStep: [String: DeployStepResult] = [
            "cfSubcommand:workers secrets list --worker my-site": .init(
                exitCode: 0, output: #"[{"name":"TOKEN_SIGNING_KEY"},{"name":"INDIEAUTH_OWNER_PASSWORD"}]"#),
        ]
        private(set) var calls: [Call] = []
        private var runtimeClaims: [RuntimeOwnedPathClaim] = []

        init() {}

        @discardableResult
        func withRuntimeClaims(_ claims: [RuntimeOwnedPathClaim]) -> FakeExecutor {
            lock.lock(); runtimeClaims = claims; lock.unlock()
            return self
        }

        func reportOwnedPathClaims() async -> [RuntimeOwnedPathClaim] {
            lock.lock(); defer { lock.unlock() }
            return runtimeClaims
        }

        private func key(_ step: DeployStep) -> String {
            switch step {
            case .build: return "build"
            case .preflight: return "preflight"
            case .deploy: return "deploy"
            case .bundleUpload: return "bundleUpload"
            case .githubPagesPublish: return "githubPagesPublish"
            case .cfSubcommand(let args): return "cfSubcommand:\(args.joined(separator: " "))"
            }
        }

        @discardableResult
        func set(_ step: DeployStep, exitCode: Int32?, output: String) -> FakeExecutor {
            lock.lock(); byStep[key(step)] = DeployStepResult(exitCode: exitCode, output: output); lock.unlock()
            return self
        }

        func ran(_ step: DeployStep) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return calls.contains { key($0.step) == key(step) }
        }

        func environment(for step: DeployStep) -> [String: String]? {
            lock.lock(); defer { lock.unlock() }
            return calls.first { key($0.step) == key(step) }?.environment
        }

        /// Every `.cfSubcommand` call's argv, in call order — the direct equivalent of the
        /// argument lists most of this file's tests asserted against.
        var cfSubcommandArguments: [[String]] {
            calls.compactMap {
                if case .cfSubcommand(let args) = $0.step { return args }
                return nil
            }
        }

        /// Every `.cfSubcommand` call, in order — used where a test needs more than just
        /// the argv (e.g. the environment each call ran with).
        var cfSubcommandCalls: [Call] {
            calls.filter {
                if case .cfSubcommand = $0.step { return true }
                return false
            }
        }

        func run(step: DeployStep, siteDirectory: URL, environment: [String: String], source: String) async -> DeployStepResult {
            lock.lock()
            calls.append(Call(step: step, environment: environment, source: source))
            let result = byStep[key(step)] ?? DeployStepResult(exitCode: 0, output: "")
            lock.unlock()
            return result
        }
    }

    /// Build the JSON payload the plugin's `pre-deploy-check.ts --json` emits.
    private func scanJSON(ok: Bool) -> String {
        ok ? #"{"version":1,"ok":true,"failures":[],"warnings":[]}"#
           : #"{"version":1,"ok":false,"failures":[{"category":"pii-email","message":"email","file":"dist/index.html","remediation":"wrap it"}],"warnings":[]}"#
    }

    /// A `FakeExecutor` pre-scripted with a successful `.build`/`.preflight`/`.deploy` trio —
    /// the baseline every provisioning test needs now that `provision()` always drives a full
    /// `DeployCommand` spine (mirrors the old `deployer` closure's canned `.succeeded(...)`
    /// return). Each test layers its own `.cfSubcommand` scripts on top via the returned
    /// instance's chainable `set(_:exitCode:output:)`.
    private func successExecutor(url: String = "https://my-site.example.workers.dev") -> FakeExecutor {
        FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published site (0.1 sec)\n  \(url)")
    }

    @Test("a feature that was turned off keeps its Durable Object declared, so Cloudflare accepts the publish (#2081)")
    func keepsHeldDurableObjects() async throws {
        let site = try temporaryDirectory()
        let config = TestSiteLayout.configDirectory(for: site)
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" }, executor: successExecutor(), signInSecretStore: InMemorySecretStore(),
            workerScriptNamesSource: { _ in [] }, accountIDSource: { _ in "acct" },
            durableObjectClassesSource: { account, worker, token in
                #expect([account, worker, token] == ["acct", "my-site", "token"])
                return [.init(name: "ActivityPubObject")]
            })
        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: config, siteName: "my-site", workers: [])
        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        let script = try #require(CloudflareConfigFile.read(configDirectory: config))
        #expect(CloudflareConfigFile.runsWorker(script))
        #expect(CloudflareConfigFile.declaresDurableObjects(script))
        #expect(!script.contains("ACTOR"))
    }

    @Test("first-ever deploy (no Worker config or CF_PROJECT_NAME) sends a non-empty database name to d1 create")
    func firstDeployD1CreateArgumentsAreWellFormed() async throws {
        // Regression coverage for a suspected first-deploy D1-provisioning bug: a brand-new site
        // (empty `siteDirectory`, `knownResources` defaults to `.init()`) with a D1-needing
        // worker active must never create a database with an empty or missing name.
        let site = try temporaryDirectory()
        let executor = successExecutor(url: "https://example.com")
            .set(.cfSubcommand(args: ["kv", "namespaces", "create", "--title", "my-site-social"]), exitCode: 0, output: #"{"result":{"id":"kv-id"}}"#)
            .set(.cfSubcommand(args: ["d1", "create", "--name", "my-site-social"]), exitCode: 0, output: #"{"result":{"uuid":"d1-id"}}"#)
            .set(.cfSubcommand(args: ["d1", "migrations", "apply", "d1-id", "--dir", "worker/migrations"]), exitCode: 0, output: "Migrations applied")
        let command = SocialWorkerProvisionCommand(tokenSource: { "token" }, executor: executor, signInSecretStore: InMemorySecretStore(), workerScriptNamesSource: { _ in [] })
        let indieauth = worker(WorkerComposition.indieauthWorkerID, d1: true, kv: false, r2: false)

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site",
            workers: [indieauth], knownResources: .init()
        )

        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        let d1CreateCall = try #require(executor.cfSubcommandArguments.first { $0.first == "d1" && $0.dropFirst().first == "create" })
        #expect(d1CreateCall == ["d1", "create", "--name", "my-site-social"])
    }

    @Test("provisions V-2 D1 and KV, writes Config/cloudflare.config.ts, then deploys through DeployCommand seam")
    func provisionsV2Worker() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
            .set(.cfSubcommand(args: ["d1", "create", "--name", "my-site-social"]), exitCode: 0, output: #"{"result":{"uuid":"d1-id"}}"#)
            .set(.cfSubcommand(args: ["kv", "namespaces", "create", "--title", "my-site-social"]), exitCode: 0, output: #"{"result":{"id":"kv-id"}}"#)
            .set(.cfSubcommand(args: ["queues", "create", "--queue-name", "my-site-webmention"]), exitCode: 0, output: #"{"result":{"queue_name":"my-site-webmention"}}"#)
            .set(.cfSubcommand(args: ["d1", "migrations", "apply", "d1-id", "--dir", "worker/migrations"]), exitCode: 0, output: "Migrations applied")
        let command = SocialWorkerProvisionCommand(tokenSource: { "token" }, executor: executor, signInSecretStore: InMemorySecretStore(), workerScriptNamesSource: { _ in [] })

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: v2Workers
        )

        guard case .succeeded(let url, let resources, _) = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(url == URL(string: "https://my-site.example.workers.dev"))
        #expect(resources.d1DatabaseID == "d1-id")
        #expect(resources.kvNamespaceID == "kv-id")
        #expect(resources.r2BucketName == nil)
        #expect(resources.queueName == "my-site-webmention")
        #expect(executor.cfSubcommandArguments == [
            ["d1", "create", "--name", "my-site-social"],
            ["kv", "namespaces", "create", "--title", "my-site-social"],
            ["queues", "create", "--queue-name", "my-site-webmention"],
            ["workers", "secrets", "list", "--worker", "my-site"],
            ["d1", "migrations", "apply", "d1-id", "--dir", "worker/migrations"],
        ])
        #expect(executor.cfSubcommandCalls.allSatisfy { $0.environment["CLOUDFLARE_API_TOKEN"] == "token" })
        #expect(executor.ran(.deploy))
        #expect(executor.environment(for: .deploy)?["CLOUDFLARE_API_TOKEN"] == "token")

        let script = try String(contentsOf: CloudflareConfigFile.url(configDirectory: TestSiteLayout.configDirectory(for: site)), encoding: .utf8)
        #expect(script.contains("entrypoint: \"../../worker/worker.ts\""))
        #expect(script.contains("id: \"d1-id\""))
        #expect(script.contains("bindings.kv({ id: \"kv-id\" })"))
        #expect(!script.contains("bindings.r2("))
    }

    @Test("a running experiment on a static-only site (no active workers) provisions D1 and applies its migration")
    func runningExperimentProvisionsD1() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
            .set(.cfSubcommand(args: ["d1", "create", "--name", "my-site-social"]), exitCode: 0, output: #"{"result":{"uuid":"d1-id"}}"#)
            .set(.cfSubcommand(args: ["d1", "migrations", "apply", "d1-id", "--dir", "worker/migrations"]), exitCode: 0, output: "Migrations applied")
        let command = SocialWorkerProvisionCommand(tokenSource: { "token" }, executor: executor, workerScriptNamesSource: { _ in [] })
        let experiment = DomainConfig.Experiments.Experiment(
            id: "homepage-hero", name: "Homepage headline", page: "/",
            variant: .init(id: "b", name: "Fresh eggs headline", page: "/x/homepage-hero/b/"),
            split: 0.5, goal: .init(kind: "pageview", path: "/contact/thanks/"), status: "running"
        )

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site",
            workers: [], experiments: [experiment]
        )

        guard case .succeeded(_, let resources, _) = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(resources.d1DatabaseID == "d1-id")
        #expect(executor.cfSubcommandArguments == [
            ["d1", "create", "--name", "my-site-social"],
            ["d1", "migrations", "apply", "d1-id", "--dir", "worker/migrations"],
        ])
        let script = try String(contentsOf: CloudflareConfigFile.url(configDirectory: TestSiteLayout.configDirectory(for: site)), encoding: .utf8)
        #expect(script.contains("EXPERIMENTS_DB: bindings.d1("))
        #expect(script.contains("id: \"d1-id\""))
        #expect(script.contains(#"runWorkerFirst: ["/", "/contact/thanks/"]"#))
    }

    @Test("no running experiment never invokes the EXPERIMENTS_DB migration")
    func noRunningExperimentSkipsMigration() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
        let command = SocialWorkerProvisionCommand(tokenSource: { "token" }, executor: executor, workerScriptNamesSource: { _ in [] })

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: []
        )

        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(executor.cfSubcommandArguments.isEmpty)
    }

    @Test("mcpEnabled alone (no active workers) provisions SOCIAL_KV and composes the Worker")
    func mcpEnabledProvisionsSocialKV() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
            .set(.cfSubcommand(args: ["kv", "namespaces", "create", "--title", "my-site-social"]), exitCode: 0, output: #"{"result":{"id":"kv-id"}}"#)
        let command = SocialWorkerProvisionCommand(tokenSource: { "token" }, executor: executor, workerScriptNamesSource: { _ in [] })

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [],
            mcpEnabled: true
        )

        guard case .succeeded(_, let resources, _) = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(resources.kvNamespaceID == "kv-id")
        let script = try String(contentsOf: CloudflareConfigFile.url(configDirectory: TestSiteLayout.configDirectory(for: site)), encoding: .utf8)
        #expect(script.contains("entrypoint: \"../../worker/worker.ts\""))
        #expect(script.contains("SOCIAL_KV: bindings.kv("))
        #expect(script.contains("runWorkerFirst: [\"/mcp\"]"))
    }

    @Test("mcpEnabled false with no workers provisions nothing")
    func mcpDisabledProvisionsNothing() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
        let command = SocialWorkerProvisionCommand(tokenSource: { "token" }, executor: executor, workerScriptNamesSource: { _ in [] })

        let result = await command.provision(siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [])

        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(executor.cfSubcommandArguments.isEmpty)
    }

    @Test("threads activityPubActorType, moderators, alsoKnownAs and apProfile into the deployed Worker")
    func provisionsGroupActorWithModerators() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" },
            executor: executor,
            keyPairSource: { _ in
                .init(privateKeyPem: "PRIVATE-PEM", publicKeyPem: "PUBLIC-PEM", publishToken: "TOKEN-VALUE")
            },
            workerScriptNamesSource: { _ in [] }
        )
        // AP_ACTOR_TYPE/AP_MODERATORS are gated on `hasActivityPub`
        // (`WorkerComposition.swift`'s `workers.contains(where: { $0.id == activitypubWorkerID })`),
        // so the activitypub worker must be active for this test to observe the threaded values.
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [activitypub],
            alsoKnownAs: ["https://mastodon.social/users/alice"], apProfile: #"{"summary":"Hi"}"#,
            activityPubActorType: "Group", moderators: ["https://mod.example/actor"]
        )

        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        let script = try String(contentsOf: CloudflareConfigFile.url(configDirectory: TestSiteLayout.configDirectory(for: site)), encoding: .utf8)
        #expect(script.contains("AP_ACTOR_TYPE: bindings.text(\"Group\")"))
        #expect(script.contains("AP_MODERATORS: bindings.text(\"https://mod.example/actor\")"))
        #expect(script.contains("AP_ALSO_KNOWN_AS: bindings.text(\"https://mastodon.social/users/alice\")"))
        #expect(script.contains(##"AP_PROFILE: bindings.text("{\"summary\":\"Hi\"}")"##))
    }

    @Test("omitting activityPubActorType leaves an ordinary Person actor, unaffected")
    func provisionsWithoutActorTypeStaysUnaffected() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
        let command = SocialWorkerProvisionCommand(tokenSource: { "token" }, executor: executor, workerScriptNamesSource: { _ in [] })

        let result = await command.provision(siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [])

        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        let script = try String(contentsOf: CloudflareConfigFile.url(configDirectory: TestSiteLayout.configDirectory(for: site)), encoding: .utf8)
        #expect(!script.contains("AP_ACTOR_TYPE"))
        #expect(!script.contains("AP_MODERATORS"))
    }

    @Test("a forwarded wellKnownDynamicClaim reaches the deploy spine's collision check (#934)")
    func forwardsWellKnownDynamicClaimsToDeployer() async throws {
        // Proves `provision()` forwards `wellKnownDynamicClaims` all the way to
        // `DeployCommand.deploy` (not just to some intermediate step): a runtime claim planted at
        // the exact suffix the forwarded dynamic claim covers must collide, which is only
        // possible if the claim genuinely reached the real #744 merge. This is strictly stronger
        // than the old assertion (which only checked a fake `deployer` closure's argument
        // values) — see `DeployCommandTests.wellKnownDynamicRuntimeCollisionBlocks` for the same
        // mechanic exercised directly against `DeployCommand`.
        let site = try temporaryDirectory()
        let executor = FakeExecutor()
            .withRuntimeClaims([RuntimeOwnedPathClaim(
                id: "acme", owner: "cloudflare-managed-tls", path: "acme-challenge/", match: .prefix,
                capability: "RFC 8555 managed-TLS ownership")])
            .set(.build, exitCode: 0, output: "should not run")
        let command = SocialWorkerProvisionCommand(tokenSource: { "token" }, executor: executor, signInSecretStore: InMemorySecretStore(), workerScriptNamesSource: { _ in [] })
        let claim = WorkerRouteClaims.OwnedClaim(
            owner: "webfinger",
            claim: WorkerRouteClaim(path: "/.well-known/acme-challenge/http-01", match: .exact, methods: ["GET"], handler: "webfinger")
        )

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: v2Workers, wellKnownDynamicClaims: [claim]
        )

        guard case .blocked(let failures, _, _) = result else {
            Issue.record("expected .blocked once the forwarded claim collides with the runtime reservation, got \(result)")
            return
        }
        #expect(failures.first?.category == .wellKnownCollision)
        #expect(!executor.ran(.build), "the collision must block before any provisioning or build work runs")
    }

    @Test("provisions R2 only when a selected feature needs media")
    func provisionsR2ForMicropub() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
            .set(.cfSubcommand(args: ["d1", "create", "--name", "my-site-social"]), exitCode: 0, output: #"{"uuid":"d1-id"}"#)
            .set(.cfSubcommand(args: ["kv", "namespaces", "create", "--title", "my-site-social"]), exitCode: 0, output: #"{"id":"kv-id"}"#)
            .set(.cfSubcommand(args: ["r2", "buckets", "create", "--name", "my-site-media"]), exitCode: 0, output: "Created bucket my-site-media")
            .set(.cfSubcommand(args: ["queues", "create", "--queue-name", "my-site-webmention"]), exitCode: 0, output: #"{"result":{"queue_name":"my-site-webmention"}}"#)
            .set(.cfSubcommand(args: ["queues", "create", "--queue-name", "my-site-websub"]), exitCode: 0, output: #"{"result":{"queue_name":"my-site-websub"}}"#)
            .set(.cfSubcommand(args: ["d1", "migrations", "apply", "d1-id", "--dir", "worker/migrations"]), exitCode: 0, output: "Migrations applied")
        let command = SocialWorkerProvisionCommand(tokenSource: { "token" }, executor: executor, signInSecretStore: InMemorySecretStore(), workerScriptNamesSource: { _ in [] })

        let result = await command.provision(
            siteID: "site-1",
            siteDirectory: site,
            configDirectory: TestSiteLayout.configDirectory(for: site),
            siteName: "my-site",
            workers: v3Workers
        )

        guard case .succeeded(_, let resources, _) = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(resources.r2BucketName == "my-site-media")

        let script = try String(contentsOf: CloudflareConfigFile.url(configDirectory: TestSiteLayout.configDirectory(for: site)), encoding: .utf8)
        #expect(script.contains("bindings.r2("))
        #expect(script.contains("bindings.r2({ name: \"my-site-media\" })"))
    }

    @Test("inboxCaptureEnabled creates the INBOX_KV namespace, resolves the account id, and writes the namespace into the config")
    func provisionsInboxCapture() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
            .set(.cfSubcommand(args: ["kv", "namespaces", "create", "--title", "my-site-inbox"]), exitCode: 0, output: #"{"result":{"id":"inbox-kv-id"}}"#)
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" },
            executor: executor,
            workerScriptNamesSource: { _ in [] },
            accountIDSource: { _ in "acct-1" }
        )

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [],
            inboxCaptureEnabled: true
        )

        guard case .succeeded(_, let resources, _) = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(resources.inboxKVNamespaceID == "inbox-kv-id")
        #expect(resources.inboxAccountID == "acct-1")
        #expect(executor.cfSubcommandArguments == [
            ["kv", "namespaces", "create", "--title", "my-site-inbox"],
        ])

        let script = try String(contentsOf: CloudflareConfigFile.url(configDirectory: TestSiteLayout.configDirectory(for: site)), encoding: .utf8)
        #expect(script.contains("entrypoint: \"../../worker/worker.ts\""))
        #expect(script.contains("bindings.kv({ id: \"inbox-kv-id\" })"))
    }

    @Test("inboxCaptureEnabled + inboxForwardEmail writes a sendEmail binding into the config")
    func provisionsInboxCaptureWithForwardEmail() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
            .set(.cfSubcommand(args: ["kv", "namespaces", "create", "--title", "my-site-inbox"]), exitCode: 0, output: #"{"result":{"id":"inbox-kv-id"}}"#)
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" },
            executor: executor,
            workerScriptNamesSource: { _ in [] },
            accountIDSource: { _ in "acct-1" }
        )

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [],
            inboxCaptureEnabled: true, inboxForwardEmail: "owner@example.com"
        )

        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        let script = try String(contentsOf: CloudflareConfigFile.url(configDirectory: TestSiteLayout.configDirectory(for: site)), encoding: .utf8)
        #expect(script.contains("bindings.sendEmail("))
        #expect(script.contains("destinationAddress: \"owner@example.com\""))
        #expect(script.contains("INBOX_FORWARD_EMAIL: bindings.text(\"owner@example.com\")"))
    }

    @Test("inboxCaptureEnabled false never creates a namespace")
    func inboxCaptureDisabledNeverCreatesNamespace() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
        // `accountIDSource` is also consulted unconditionally by `CloudflareDeployTarget.publish`
        // for its own CLOUDFLARE_ACCOUNT_ID convenience (#1853) — unrelated to inbox capture, and
        // not skippable by toggling that feature off. So this counts calls instead of asserting
        // zero: exactly one (the deploy-stage resolution) proves the inbox-specific block below it
        // (gated on `inboxCaptureEnabled`) never separately consulted the same seam.
        var accountIDSourceCallCount = 0
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" },
            executor: executor,
            workerScriptNamesSource: { _ in [] },
            accountIDSource: { _ in
                accountIDSourceCallCount += 1
                return "acct-1"
            }
        )

        let result = await command.provision(siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [])

        guard case .succeeded(_, let resources, _) = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(resources.inboxKVNamespaceID == nil)
        #expect(executor.cfSubcommandArguments.isEmpty)
        #expect(accountIDSourceCallCount == 2, "must not additionally resolve an account id for disabled inbox capture")
    }

    @Test("toggling inbox capture off after provisioning drops the route/binding but keeps the namespace id")
    func inboxCaptureToggledOffAfterProvisioningDropsRouteKeepsNamespace() async throws {
        // Regression coverage for the review's "provisioned, then paused" gap: unlike
        // `inboxCaptureDisabledNeverCreatesNamespace` (which only covers "never provisioned,
        // stays off"), this starts from a site that already has a live namespace
        // (`knownResources.inboxKVNamespaceID` set) and re-provisions with the toggle off — the
        // actual de-provisioning path the Settings UI toggle exists to support.
        let site = try temporaryDirectory()
        let executor = successExecutor()
        // See `inboxCaptureDisabledNeverCreatesNamespace`'s comment: this counts calls (expecting
        // exactly two) instead of asserting zero.
        var accountIDSourceCallCount = 0
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" },
            executor: executor,
            workerScriptNamesSource: { _ in [] },
            accountIDSource: { _ in
                accountIDSourceCallCount += 1
                return "acct-1"
            }
        )

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [],
            knownResources: .init(inboxKVNamespaceID: "existing-ns", inboxAccountID: "existing-acct"),
            inboxCaptureEnabled: false
        )

        guard case .succeeded(_, let resources, _) = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        // The KV namespace and its staged submissions are never deleted by toggling off — only
        // the route and binding drop. The next re-enable reuses this same namespace
        // instead of creating a new, orphaned one.
        #expect(resources.inboxKVNamespaceID == "existing-ns")
        #expect(resources.inboxAccountID == "existing-acct")
        #expect(executor.cfSubcommandArguments.isEmpty, "must not create or delete a namespace when toggling off")
        #expect(accountIDSourceCallCount == 2, "must not additionally resolve an account id for disabled inbox capture")

        let script = try String(contentsOf: CloudflareConfigFile.url(configDirectory: TestSiteLayout.configDirectory(for: site)), encoding: .utf8)
        #expect(!script.contains("INBOX_KV"), "the KV binding must drop once inbox capture is off")
        #expect(!script.contains("/inbox"), "the /inbox route claim must drop once inbox capture is off")
    }

    @Test("a namespace id already known from settings is reused, not recreated")
    func inboxCaptureReusesKnownNamespace() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
        // See `inboxCaptureDisabledNeverCreatesNamespace`'s comment: this counts calls (expecting
        // exactly two) instead of asserting zero.
        var accountIDSourceCallCount = 0
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" },
            executor: executor,
            workerScriptNamesSource: { _ in [] },
            accountIDSource: { _ in
                accountIDSourceCallCount += 1
                return "acct-1"
            }
        )

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [],
            knownResources: .init(inboxKVNamespaceID: "existing-ns", inboxAccountID: "existing-acct"),
            inboxCaptureEnabled: true
        )

        guard case .succeeded(_, let resources, _) = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(resources.inboxKVNamespaceID == "existing-ns")
        #expect(resources.inboxAccountID == "existing-acct")
        #expect(executor.cfSubcommandArguments.isEmpty)
        #expect(accountIDSourceCallCount == 2, "must not additionally resolve an account id when it's already known")
    }

    @Test("a known namespace with a still-nil account id retries account resolution without re-creating the namespace")
    func inboxCaptureRetriesStrandedAccountID() async throws {
        // Regression coverage for the final-review finding: if a prior provisioning run created
        // the KV namespace but `accountIDSource` returned nil that time (e.g. a transient
        // Cloudflare API error), the account id must still be resolvable on a later run — it must
        // not be permanently stranded just because the namespace already exists.
        let site = try temporaryDirectory()
        let executor = successExecutor()
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" },
            executor: executor,
            workerScriptNamesSource: { _ in [] },
            accountIDSource: { _ in "acct-2" }
        )

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [],
            knownResources: .init(inboxKVNamespaceID: "existing-ns", inboxAccountID: nil),
            inboxCaptureEnabled: true
        )

        guard case .succeeded(_, let resources, _) = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(resources.inboxKVNamespaceID == "existing-ns")
        #expect(resources.inboxAccountID == "acct-2")
        #expect(executor.cfSubcommandArguments.isEmpty, "must not create a namespace that already exists")
    }

    @Test("a KV creation failure for inbox capture is reported without corrupting resources")
    func inboxCapturePartialFailure() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
            .set(.cfSubcommand(args: ["kv", "namespaces", "create", "--title", "my-site-inbox"]), exitCode: 1, output: "KV failed")
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" },
            executor: executor,
            workerScriptNamesSource: { _ in [] },
            accountIDSource: { _ in "acct-1" }
        )

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [],
            inboxCaptureEnabled: true
        )

        guard case .failed(let reason, let exitCode, let resources) = result else {
            Issue.record("expected failure, got \(result)")
            return
        }
        #expect(reason == "KV failed")
        #expect(exitCode == 1)
        #expect(resources.inboxKVNamespaceID == nil)
        #expect(!executor.ran(.deploy))
    }

    @Test("provisions Micropub (real catalog id, requires indieauth) end-to-end")
    func provisionsMicropubWithIndieauth() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
            .set(.cfSubcommand(args: ["kv", "namespaces", "create", "--title", "my-site-social"]), exitCode: 0, output: #"{"result":{"id":"kv-id"}}"#)
            .set(.cfSubcommand(args: ["d1", "create", "--name", "my-site-social"]), exitCode: 0, output: #"{"result":{"uuid":"d1-id"}}"#)
            .set(.cfSubcommand(args: ["r2", "buckets", "create", "--name", "my-site-media"]), exitCode: 0, output: "Created bucket my-site-media")
            .set(.cfSubcommand(args: ["d1", "migrations", "apply", "d1-id", "--dir", "worker/migrations"]), exitCode: 0, output: "Migrations applied")
        let command = SocialWorkerProvisionCommand(tokenSource: { "token" }, executor: executor, signInSecretStore: InMemorySecretStore(), workerScriptNamesSource: { _ in [] })
        let indieauth = worker(WorkerComposition.indieauthWorkerID, d1: true, kv: false, r2: false)
        let micropub = worker(WorkerComposition.micropubWorkerID, d1: true, kv: false, r2: true)

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site",
            workers: [indieauth, micropub]
        )

        guard case .succeeded(_, let resources, _) = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(resources.d1DatabaseID == "d1-id")
        #expect(resources.r2BucketName == "my-site-media")

        let script = try String(contentsOf: CloudflareConfigFile.url(configDirectory: TestSiteLayout.configDirectory(for: site)), encoding: .utf8)
        #expect(script.contains("MICROPUB_DB: bindings.d1("))
        #expect(script.contains("AUTH_DB: bindings.d1("))
        #expect(script.contains("bindings.r2("))
        #expect(script.contains("bindings.r2({ name: \"my-site-media\" })"))
    }

    @Test("a site whose cf isn't installed yet fails with what the owner can do about it")
    func missingCfSaysWhatToDo() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
            .set(.deploy, exitCode: CloudflareInvocation.cfMissingExitCode, output: CloudflareInvocation.cfMissingReason + "\n")
        let result = await SocialWorkerProvisionCommand(tokenSource: { "token" }, executor: executor, workerScriptNamesSource: { _ in [] }).provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site),
            siteName: "my-site", workers: [])
        guard case .failed(let reason, _, _) = result else {
            Issue.record("expected failure, got \(result)")
            return
        }
        #expect(reason == CloudflareInvocation.cfMissingReason)
    }

    /// The secrets that the deploy step was given to send with the new version (#2081), by name.
    private func sentSecrets(_ executor: FakeExecutor) -> [String: String] {
        guard let json = executor.environment(for: .deploy)?[CloudflareInvocation.deploySecretsEnvironmentKey] else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: Data(json.utf8))) ?? [:]
    }

    @Test("provisions ActivityPub: generates keys once, sends them with the deploy, writes the DO binding")
    func provisionsActivityPub() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" },
            executor: executor,
            keyPairSource: { _ in
                .init(privateKeyPem: "PRIVATE-PEM", publicKeyPem: "PUBLIC-PEM", publishToken: "TOKEN-VALUE")
            },
            workerScriptNamesSource: { _ in [] }
        )
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)

        let result = await command.provision(siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [activitypub])

        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(sentSecrets(executor) == [
            "AP_PRIVATE_KEY": "PRIVATE-PEM", "AP_PUBLIC_KEY": "PUBLIC-PEM", "AP_PUBLISH_TOKEN": "TOKEN-VALUE",
        ])

        let script = try String(contentsOf: CloudflareConfigFile.url(configDirectory: TestSiteLayout.configDirectory(for: site)), encoding: .utf8)
        #expect(script.contains("bindings.durableObject("))
    }

    @Test("no activitypub worker means keyPairSource never runs and the deploy sends no secrets")
    func noActivitypubSkipsKeyGeneration() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
        var keyPairSourceCalled = false
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" },
            executor: executor,
            keyPairSource: { _ in
                keyPairSourceCalled = true
                return .init(privateKeyPem: "x", publicKeyPem: "y", publishToken: "z")
            },
            workerScriptNamesSource: { _ in [] }
        )

        _ = await command.provision(siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [])

        #expect(!keyPairSourceCalled)
        #expect(sentSecrets(executor).isEmpty)
    }

    @Test("a key that can't be prepared fails provisioning before deploy")
    func keyFailureFailsProvisioning() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" },
            executor: executor,
            keyPairSource: { _ in throw CocoaError(.fileReadNoPermission) },
            workerScriptNamesSource: { _ in [] }
        )
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)

        let result = await command.provision(siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [activitypub])

        guard case .failed = result else {
            Issue.record("expected failure, got \(result)")
            return
        }
        #expect(!executor.ran(.deploy))
    }

    @Test("A retry after an earlier attempt made this site's Worker isn't mistaken for a foreign Worker-name conflict (#1075)")
    func retryAfterOwnWorkerDoesNotFalselyConflict() async throws {
        let site = try temporaryDirectory()
        // Mirrors the reported repro: `.site-config` already carries this site's own established
        // project name from an earlier (partially-failed) attempt.
        try "CF_PROJECT_NAME=my-site\n".write(to: site.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        let remoteNames = ToggleableWorkerNames()
        // The first attempt fails at the deploy for an unrelated reason, after Cloudflare has made
        // the Worker.
        let executor = successExecutor().set(.deploy, exitCode: 1, output: "network timeout")
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" },
            executor: executor,
            keyPairSource: { _ in
                .init(privateKeyPem: "PRIVATE-PEM", publicKeyPem: "PUBLIC-PEM", publishToken: "TOKEN-VALUE")
            },
            workerScriptNamesSource: { _ in await remoteNames.current }
        )
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)

        let firstResult = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [activitypub]
        )
        guard case .failed = firstResult else {
            Issue.record("expected the first attempt to fail for the unrelated reason, got \(firstResult)")
            return
        }

        await remoteNames.set(["my-site"])
        executor.set(.deploy, exitCode: 0, output: "Published site (0.1 sec)\n  https://my-site.example.workers.dev")
        let secondResult = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [activitypub]
        )
        guard case .succeeded = secondResult else {
            Issue.record("expected the retry to succeed instead of reporting a false worker-name conflict, got \(secondResult)")
            return
        }
    }

    @Test("A genuinely foreign name collision is caught before any cf call touches it (#1075)")
    func foreignConflictCaughtBeforeAnyProvisioning() async throws {
        let site = try temporaryDirectory()
        try "CF_PROJECT_NAME=my-site\n".write(to: site.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        let executor = successExecutor()
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" },
            executor: executor,
            keyPairSource: { _ in .init(privateKeyPem: "x", publicKeyPem: "y", publishToken: "z") },
            // The account already has a script under this exact name — a genuinely foreign
            // project this site's local config has no history with.
            workerScriptNamesSource: { _ in ["my-site"] }
        )
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: true, kv: false, r2: false)

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [activitypub]
        )

        guard case .workerNameConflict(let name, _) = result else {
            Issue.record("expected .workerNameConflict, got \(result)")
            return
        }
        #expect(name == "my-site")
        #expect(executor.calls.isEmpty, "must not touch build/preflight/deploy for a name that isn't confirmed ours")
    }

    /// An imported site can have no `.site-config`, or one without a Worker name.
    @Test("a taken name is caught when the site has no name in .site-config (#2771)", arguments: [nil, "SITE_NAME=My Site\n"])
    func conflictWithoutRecordedName(config: String?) async throws {
        let site = try temporaryDirectory()
        let configURL = site.appendingPathComponent(".site-config")
        try config?.write(to: configURL, atomically: true, encoding: .utf8)
        let executor = successExecutor()
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" }, executor: executor, signInSecretStore: InMemorySecretStore(),
            workerScriptNamesSource: { _ in ["my-site"] })
        let configDirectory = TestSiteLayout.configDirectory(for: site)

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: configDirectory, siteName: "my-site", workers: [])

        #expect(result == .workerNameConflict(name: "my-site", resources: .init()))
        #expect(executor.calls.isEmpty)
        #expect((try? String(contentsOf: configURL, encoding: .utf8)) == config, "the name isn't the site's")
        #expect(try await SiteConfigStore(configDirectory: configDirectory).load().workerProvisioned != true)
    }

    /// The first publish can't reach Cloudflare at all. That must not turn off the check for the next.
    @Test("a check that Cloudflare didn't answer is done again on the next publish (#2771)", arguments: [
        "SITE_NAME=My Site\n", "CF_PROJECT_NAME=my-site\n",
    ])
    func unansweredCheckClaimsNothing(config: String) async throws {
        let site = try temporaryDirectory()
        let configURL = site.appendingPathComponent(".site-config")
        try config.write(to: configURL, atomically: true, encoding: .utf8)
        let configDirectory = TestSiteLayout.configDirectory(for: site)
        func publish(
            _ executor: FakeExecutor, names: @escaping CloudflareDeployTarget.WorkerScriptNamesSource
        ) async -> SocialWorkerProvisionCommand.Result {
            await SocialWorkerProvisionCommand(
                tokenSource: { "token" }, executor: executor, signInSecretStore: InMemorySecretStore(),
                workerScriptNamesSource: names
            ).provision(
                siteID: "site-1", siteDirectory: site, configDirectory: configDirectory, siteName: "my-site", workers: [])
        }

        let offline = successExecutor().set(.deploy, exitCode: 1, output: "network timeout")
        guard case .failed = await publish(offline, names: { _ in throw CloudflareError.http(status: 500) }) else {
            Issue.record("expected the upload to fail"); return
        }
        #expect(offline.ran(.deploy), "an unanswered check doesn't stop the publish (#740)")
        #expect(SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: try String(contentsOf: configURL, encoding: .utf8))
            == SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: config))
        #expect(try await SiteConfigStore(configDirectory: configDirectory).load().workerProvisioned != true)

        let online = successExecutor()
        #expect(await publish(online, names: { _ in ["my-site"] })
            == .workerNameConflict(name: "my-site", resources: .init()))
        #expect(online.calls.isEmpty)
    }

    @Test("a publish that succeeds records its name, also when the check had no answer (#2771)")
    func successRecordsName() async throws {
        let site = try temporaryDirectory()
        let result = await SocialWorkerProvisionCommand(
            tokenSource: { "token" }, executor: successExecutor(), signInSecretStore: InMemorySecretStore(),
            workerScriptNamesSource: { _ in throw CloudflareError.http(status: 500) }
        ).provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site),
            siteName: "my-site", workers: [])

        guard case .succeeded = result else { Issue.record("expected success, got \(result)"); return }
        #expect(DeployCoordinator.resolveWorkerSiteName(
            siteDirectory: site, siteID: "site-1", siteName: "New Name") == "my-site")
    }

    /// Without it, a new display name would send the next publish to another Worker, unchecked.
    @Test("a first publish records the name that it found free, also when it then fails (#2771)", arguments: [Int32(0), 1])
    func recordsFreeName(exitCode: Int32) async throws {
        let site = try temporaryDirectory()
        try "SITE_NAME=My Site\n".write(to: site.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        let executor = successExecutor()
        if exitCode != 0 { executor.set(.deploy, exitCode: exitCode, output: "network timeout") }
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" }, executor: executor, signInSecretStore: InMemorySecretStore(),
            workerScriptNamesSource: { _ in ["other-site"] })

        _ = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site),
            siteName: "my-site", workers: [])

        #expect(executor.ran(.deploy))
        #expect(DeployCoordinator.resolveWorkerSiteName(
            siteDirectory: site, siteID: "site-1", siteName: "New Name") == "my-site")
    }

    @Test("fails before running cf when no token is available")
    func missingToken() async throws {
        let site = try temporaryDirectory()
        let executor = FakeExecutor()
        let command = SocialWorkerProvisionCommand(tokenSource: { nil }, executor: executor)

        let result = await command.provision(siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [])

        guard case .failed(let reason, nil, let resources) = result else {
            Issue.record("expected token failure, got \(result)")
            return
        }
        #expect(reason.contains("no CLOUDFLARE_API_TOKEN"))
        #expect(resources == .init())
        #expect(executor.calls.isEmpty)
    }

    @Test("reuses known resource ids and does not recreate Cloudflare backing stores")
    func reusesPersistedResources() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
            .set(.cfSubcommand(args: ["d1", "migrations", "apply", "d1-existing", "--dir", "worker/migrations"]), exitCode: 0, output: "Migrations applied")
        let command = SocialWorkerProvisionCommand(tokenSource: { "token" }, executor: executor, signInSecretStore: InMemorySecretStore(), workerScriptNamesSource: { _ in [] })

        let result = await command.provision(
            siteID: "site-1",
            siteDirectory: site,
            configDirectory: TestSiteLayout.configDirectory(for: site),
            siteName: "my-site",
            workers: v3Workers,
            // Every resource v3Workers could need is already known (as it would be from
            // `SiteSettings.provisionedWorkerResources`, #1015/#1821) — including the webmention
            // and websub queues, so none is created again.
            knownResources: .init(
                d1DatabaseID: "d1-existing",
                kvNamespaceID: "kv-existing",
                r2BucketName: "my-site-media",
                queueName: "my-site-webmention",
                websubQueueName: "my-site-websub"
            )
        )

        guard case .succeeded(_, let resources, _) = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(resources.d1DatabaseID == "d1-existing")
        #expect(resources.kvNamespaceID == "kv-existing")
        #expect(resources.r2BucketName == "my-site-media")
        #expect(executor.cfSubcommandArguments == [
            ["workers", "secrets", "list", "--worker", "my-site"],
            ["d1", "migrations", "apply", "d1-existing", "--dir", "worker/migrations"],
        ])
    }

    @Test("reports the D1 resources it made when KV creation fails")
    func partialFailureReportsResources() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
            .set(.cfSubcommand(args: ["d1", "create", "--name", "my-site-social"]), exitCode: 0, output: #"{"uuid":"d1-id"}"#)
            .set(.cfSubcommand(args: ["kv", "namespaces", "create", "--title", "my-site-social"]), exitCode: 1, output: "KV failed")
        let command = SocialWorkerProvisionCommand(tokenSource: { "token" }, executor: executor, signInSecretStore: InMemorySecretStore(), workerScriptNamesSource: { _ in [] })

        let result = await command.provision(siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: v2Workers)

        guard case .failed(let reason, let exitCode, let resources) = result else {
            Issue.record("expected failure, got \(result)")
            return
        }
        #expect(reason == "KV failed")
        #expect(exitCode == 1)
        #expect(resources.d1DatabaseID == "d1-id")
        #expect(resources.kvNamespaceID == nil)
        #expect(!executor.ran(.deploy))
    }

    @Test("keeps provisioned resources when DeployCommand fails after config is written")
    func deployFailureReportsResources() async throws {
        let site = try temporaryDirectory()
        let executor = FakeExecutor()
            .set(.cfSubcommand(args: ["d1", "create", "--name", "my-site-social"]), exitCode: 0, output: #"{"uuid":"d1-id"}"#)
            .set(.cfSubcommand(args: ["kv", "namespaces", "create", "--title", "my-site-social"]), exitCode: 0, output: #"{"id":"kv-id"}"#)
            .set(.cfSubcommand(args: ["queues", "create", "--queue-name", "my-site-webmention"]), exitCode: 0, output: #"{"result":{"queue_name":"my-site-webmention"}}"#)
            .set(.cfSubcommand(args: ["d1", "migrations", "apply", "d1-id", "--dir", "worker/migrations"]), exitCode: 0, output: "Migrations applied")
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: nil, output: "pre-deploy scan could not run")
        let command = SocialWorkerProvisionCommand(tokenSource: { "token" }, executor: executor, signInSecretStore: InMemorySecretStore(), workerScriptNamesSource: { _ in [] })

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: v2Workers
        )

        guard case .failed(let reason, nil, let resources) = result else {
            Issue.record("expected deploy failure, got \(result)")
            return
        }
        #expect(reason == "pre-deploy scan could not run")
        #expect(resources.d1DatabaseID == "d1-id")
        #expect(resources.kvNamespaceID == "kv-id")

        let script = try String(contentsOf: CloudflareConfigFile.url(configDirectory: TestSiteLayout.configDirectory(for: site)), encoding: .utf8)
        #expect(script.contains("id: \"d1-id\""))
        #expect(script.contains("bindings.kv({ id: \"kv-id\" })"))
    }

    @Test("a worker-name conflict from authorize is propagated, not collapsed to failed")
    func workerNameConflictPropagates() async throws {
        // `.workerNameConflict` originates solely from `CloudflareDeployTarget.authorize`'s
        // pre-build check (#1075/#740) — it can no longer surface mid-deploy the way the old fake
        // `deployer` closure could return it arbitrarily, since a genuine conflict is now always
        // caught before any D1/KV/queue resource is created (see
        // `foreignConflictCaughtBeforeAnyProvisioning` above). So the resources riding along on
        // this propagated result are always exactly the (empty) `knownResources` this call
        // started with, not partial provisioning progress.
        let site = try temporaryDirectory()
        try "CF_PROJECT_NAME=taken-name\n".write(to: site.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        let executor = successExecutor()
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" },
            executor: executor,
            signInSecretStore: InMemorySecretStore(),
            workerScriptNamesSource: { _ in ["taken-name"] }
        )

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "taken-name", workers: v2Workers
        )

        guard case .workerNameConflict(let name, let resources) = result else {
            Issue.record("expected .workerNameConflict, got \(result)"); return
        }
        #expect(name == "taken-name")
        #expect(resources == .init())
        #expect(executor.calls.isEmpty, "must not touch build/preflight/deploy once authorize() finds a conflict")
    }

    @Test("stops before deploy when the IndieAuth schema migration fails")
    func migrationFailureStopsDeploy() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
            .set(.cfSubcommand(args: ["d1", "create", "--name", "my-site-social"]), exitCode: 0, output: #"{"uuid":"d1-id"}"#)
            .set(.cfSubcommand(args: ["kv", "namespaces", "create", "--title", "my-site-social"]), exitCode: 0, output: #"{"id":"kv-id"}"#)
            .set(.cfSubcommand(args: ["queues", "create", "--queue-name", "my-site-webmention"]), exitCode: 0, output: #"{"result":{"queue_name":"my-site-webmention"}}"#)
            .set(.cfSubcommand(args: ["d1", "migrations", "apply", "d1-id", "--dir", "worker/migrations"]), exitCode: 1, output: "Migration failed")
        let command = SocialWorkerProvisionCommand(tokenSource: { "token" }, executor: executor, signInSecretStore: InMemorySecretStore(), workerScriptNamesSource: { _ in [] })

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: v2Workers
        )

        guard case .failed(let reason, let exitCode, let resources) = result else {
            Issue.record("expected migration failure, got \(result)")
            return
        }
        #expect(reason == "Migration failed")
        #expect(exitCode == 1)
        #expect(resources.d1DatabaseID == "d1-id")
        #expect(resources.kvNamespaceID == "kv-id")
        #expect(!executor.ran(.deploy))
    }

    @Test("extracts resource ids from common cf JSON shapes")
    func resourceIDExtraction() {
        #expect(SocialWorkerProvisionCommand.extractResourceID(from: #"{"result":{"uuid":"d1-id"}}"#) == "d1-id")
        #expect(SocialWorkerProvisionCommand.extractResourceID(from: #"{"id":"kv-id"}"#) == "kv-id")
        #expect(SocialWorkerProvisionCommand.extractResourceID(from: #"{"result":[{"database_id":"db-id"}]}"#) == "db-id")
        #expect(SocialWorkerProvisionCommand.extractResourceID(from: #"binding = "SOCIAL_KV"\nid = "text-id""#) == "text-id")
    }

    @Test("asDeployCommandResult maps succeeded, dropping the resources payload")
    func asDeployCommandResultMapsSucceeded() {
        let url = URL(string: "https://my-site.example.workers.dev")!
        let result = SocialWorkerProvisionCommand.Result.succeeded(
            url: url, resources: .init(d1DatabaseID: "d1-id"), duration: 3
        )
        #expect(result.asDeployCommandResult == .succeeded(url: url, duration: 3))
    }

    @Test("asDeployCommandResult maps blocked, dropping the resources payload")
    func asDeployCommandResultMapsBlocked() {
        let failure = PreDeployCheck.ScanFailure(
            category: .exposedToken, message: "API key committed", file: "src/index.md", remediation: "Remove it"
        )
        let result = SocialWorkerProvisionCommand.Result.blocked(
            failures: [failure], warnings: [], resources: .init(kvNamespaceID: "kv-id")
        )
        #expect(result.asDeployCommandResult == .blocked(failures: [failure], warnings: []))
    }

    @Test("asDeployCommandResult maps workerNameConflict, dropping the resources payload")
    func asDeployCommandResultMapsWorkerNameConflict() {
        let result = SocialWorkerProvisionCommand.Result.workerNameConflict(
            name: "taken-name", resources: .init(r2BucketName: "media")
        )
        #expect(result.asDeployCommandResult == .workerNameConflict(name: "taken-name"))
    }

    @Test("asDeployCommandResult maps failed, dropping the resources payload")
    func asDeployCommandResultMapsFailed() {
        let result = SocialWorkerProvisionCommand.Result.failed(
            reason: "KV failed", exitCode: 1, resources: .init(d1DatabaseID: "d1-id")
        )
        #expect(result.asDeployCommandResult == .failed(reason: "KV failed", exitCode: 1))
    }

    @Test("webmention worker creates its queue without asking about a paid plan")
    func webmentionCreatesQueue() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor(url: "https://example.com")
            .set(.cfSubcommand(args: ["queues", "create", "--queue-name", "my-site-webmention"]), exitCode: 0, output: #"{"result":{"queue_name":"my-site-webmention"}}"#)
        let command = SocialWorkerProvisionCommand(tokenSource: { "tok" }, executor: executor, workerScriptNamesSource: { _ in [] })
        let webmention = WorkerDescriptor(
            id: "webmention", displayName: "Webmentions", description: "test", group: "social",
            binding: .settingsActivated, resources: .init(needsD1: false, needsKV: false, needsR2: false))

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site",
            workers: [webmention], knownResources: .init(d1DatabaseID: "d1-id"))

        guard case .succeeded(_, let resources, _) = result else {
            Issue.record("expected .succeeded, got \(result)")
            return
        }
        #expect(resources.queueName == "my-site-webmention")
        #expect(executor.cfSubcommandArguments.contains(["queues", "create", "--queue-name", "my-site-webmention"]))
    }

    @Test("an already-provisioned queue is not re-created")
    func alreadyProvisionedQueueSkipsCreation() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor(url: "https://example.com")
        let command = SocialWorkerProvisionCommand(tokenSource: { "tok" }, executor: executor, workerScriptNamesSource: { _ in [] })
        let webmention = WorkerDescriptor(
            id: "webmention", displayName: "Webmentions", description: "test", group: "social",
            binding: .settingsActivated, resources: .init(needsD1: false, needsKV: false, needsR2: false))

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site",
            workers: [webmention], knownResources: .init(d1DatabaseID: "d1-id", queueName: "my-site-webmention"))

        guard case .succeeded = result else {
            Issue.record("expected .succeeded, got \(result)")
            return
        }
        #expect(!executor.cfSubcommandArguments.contains(where: { $0.first == "queues" }))
    }

    @Test("webmention receive writes WEBMENTION_RECEIVE_ENABLED into .site-config")
    func webmentionWritesReceiveEnabledFlag() async throws {
        let siteDirectory = try temporaryDirectory()
        let executor = successExecutor(url: "https://example.com")
            .set(.cfSubcommand(args: ["queues", "create", "--queue-name", "my-site-webmention"]), exitCode: 0, output: #"{"result":{"queue_name":"my-site-webmention"}}"#)
        let command = SocialWorkerProvisionCommand(tokenSource: { "tok" }, executor: executor, workerScriptNamesSource: { _ in [] })
        let webmention = WorkerDescriptor(
            id: "webmention", displayName: "Webmentions", description: "test", group: "social",
            binding: .settingsActivated, resources: .init(needsD1: false, needsKV: false, needsR2: false))

        _ = await command.provision(
            siteID: "site-1", siteDirectory: siteDirectory, configDirectory: TestSiteLayout.configDirectory(for: siteDirectory), siteName: "my-site",
            workers: [webmention])

        let config = try String(contentsOf: siteDirectory.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(SiteConfigFile.value(forKey: "WEBMENTION_RECEIVE_ENABLED", in: config) == "true")
    }

    @Test("deactivating webmention reconciles WEBMENTION_RECEIVE_ENABLED back to false")
    func webmentionDeactivationReconcilesFlagToFalse() async throws {
        let siteDirectory = try temporaryDirectory()
        let executor = successExecutor(url: "https://example.com")
            .set(.cfSubcommand(args: ["queues", "create", "--queue-name", "my-site-webmention"]), exitCode: 0, output: #"{"result":{"queue_name":"my-site-webmention"}}"#)
        let command = SocialWorkerProvisionCommand(tokenSource: { "tok" }, executor: executor, workerScriptNamesSource: { _ in [] })
        let webmention = WorkerDescriptor(
            id: "webmention", displayName: "Webmentions", description: "test", group: "social",
            binding: .settingsActivated, resources: .init(needsD1: false, needsKV: false, needsR2: false))

        _ = await command.provision(
            siteID: "site-1", siteDirectory: siteDirectory, configDirectory: TestSiteLayout.configDirectory(for: siteDirectory), siteName: "my-site",
            workers: [webmention])

        let enabledConfig = try String(contentsOf: siteDirectory.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(SiteConfigFile.value(forKey: "WEBMENTION_RECEIVE_ENABLED", in: enabledConfig) == "true")

        _ = await command.provision(
            siteID: "site-1", siteDirectory: siteDirectory, configDirectory: TestSiteLayout.configDirectory(for: siteDirectory), siteName: "my-site",
            workers: [])

        let disabledConfig = try String(contentsOf: siteDirectory.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(SiteConfigFile.value(forKey: "WEBMENTION_RECEIVE_ENABLED", in: disabledConfig) == "false")
    }

    @Test("Micropub writes MICROPUB_ENABLED into .site-config, gating BaseLayout.astro's rel=micropub discovery tag")
    func micropubWritesEnabledFlag() async throws {
        let siteDirectory = try temporaryDirectory()
        let executor = successExecutor(url: "https://example.com")
            .set(.cfSubcommand(args: ["kv", "namespaces", "create", "--title", "my-site-social"]), exitCode: 0, output: #"{"result":{"id":"kv-id"}}"#)
            .set(.cfSubcommand(args: ["d1", "create", "--name", "my-site-social"]), exitCode: 0, output: #"{"result":{"uuid":"d1-id"}}"#)
            .set(.cfSubcommand(args: ["r2", "buckets", "create", "--name", "my-site-media"]), exitCode: 0, output: "Created bucket my-site-media")
            .set(.cfSubcommand(args: ["d1", "migrations", "apply", "d1-id", "--dir", "worker/migrations"]), exitCode: 0, output: "Migrations applied")
        let command = SocialWorkerProvisionCommand(tokenSource: { "tok" }, executor: executor, signInSecretStore: InMemorySecretStore(), workerScriptNamesSource: { _ in [] })
        let indieauth = worker(WorkerComposition.indieauthWorkerID, d1: true, kv: false, r2: false)
        let micropub = worker(WorkerComposition.micropubWorkerID, d1: true, kv: false, r2: true)

        _ = await command.provision(
            siteID: "site-1", siteDirectory: siteDirectory, configDirectory: TestSiteLayout.configDirectory(for: siteDirectory), siteName: "my-site",
            workers: [indieauth, micropub])

        let config = try String(contentsOf: siteDirectory.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(SiteConfigFile.value(forKey: "MICROPUB_ENABLED", in: config) == "true")
    }

    @Test("deactivating Micropub reconciles MICROPUB_ENABLED back to false")
    func micropubDeactivationReconcilesFlagToFalse() async throws {
        let siteDirectory = try temporaryDirectory()
        let executor = successExecutor(url: "https://example.com")
            .set(.cfSubcommand(args: ["kv", "namespaces", "create", "--title", "my-site-social"]), exitCode: 0, output: #"{"result":{"id":"kv-id"}}"#)
            .set(.cfSubcommand(args: ["d1", "create", "--name", "my-site-social"]), exitCode: 0, output: #"{"result":{"uuid":"d1-id"}}"#)
            .set(.cfSubcommand(args: ["r2", "buckets", "create", "--name", "my-site-media"]), exitCode: 0, output: "Created bucket my-site-media")
            .set(.cfSubcommand(args: ["d1", "migrations", "apply", "d1-id", "--dir", "worker/migrations"]), exitCode: 0, output: "Migrations applied")
        let command = SocialWorkerProvisionCommand(tokenSource: { "tok" }, executor: executor, signInSecretStore: InMemorySecretStore(), workerScriptNamesSource: { _ in [] })
        let indieauth = worker(WorkerComposition.indieauthWorkerID, d1: true, kv: false, r2: false)
        let micropub = worker(WorkerComposition.micropubWorkerID, d1: true, kv: false, r2: true)

        _ = await command.provision(
            siteID: "site-1", siteDirectory: siteDirectory, configDirectory: TestSiteLayout.configDirectory(for: siteDirectory), siteName: "my-site",
            workers: [indieauth, micropub])

        let enabledConfig = try String(contentsOf: siteDirectory.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(SiteConfigFile.value(forKey: "MICROPUB_ENABLED", in: enabledConfig) == "true")

        _ = await command.provision(
            siteID: "site-1", siteDirectory: siteDirectory, configDirectory: TestSiteLayout.configDirectory(for: siteDirectory), siteName: "my-site",
            workers: [indieauth])

        let disabledConfig = try String(contentsOf: siteDirectory.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(SiteConfigFile.value(forKey: "MICROPUB_ENABLED", in: disabledConfig) == "false")
    }

    @Test("websub worker creates its own queue")
    func websubCreatesQueue() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor(url: "https://example.com")
            .set(.cfSubcommand(args: ["queues", "create", "--queue-name", "my-site-websub"]), exitCode: 0, output: #"{"result":{"queue_name":"my-site-websub"}}"#)
        let command = SocialWorkerProvisionCommand(tokenSource: { "tok" }, executor: executor, workerScriptNamesSource: { _ in [] })
        let websub = WorkerDescriptor(
            id: "websub", displayName: "WebSub", description: "test", group: "social",
            binding: .settingsActivated, resources: .init(needsD1: false, needsKV: false, needsR2: false))

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site",
            workers: [websub], knownResources: .init(d1DatabaseID: "d1-id"))

        guard case .succeeded(_, let resources, _) = result else {
            Issue.record("expected .succeeded, got \(result)")
            return
        }
        #expect(resources.websubQueueName == "my-site-websub")
        #expect(resources.queueName == nil, "no webmention worker, so no webmention queue")
        #expect(executor.cfSubcommandArguments.contains(["queues", "create", "--queue-name", "my-site-websub"]))
        #expect(!executor.cfSubcommandArguments.contains(["queues", "create", "--queue-name", "my-site-webmention"]))
    }

    @Test("an already-provisioned websub queue is not re-created")
    func alreadyProvisionedWebsubQueueSkipsCreation() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor(url: "https://example.com")
        let command = SocialWorkerProvisionCommand(tokenSource: { "tok" }, executor: executor, workerScriptNamesSource: { _ in [] })
        let websub = WorkerDescriptor(
            id: "websub", displayName: "WebSub", description: "test", group: "social",
            binding: .settingsActivated, resources: .init(needsD1: false, needsKV: false, needsR2: false))

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site",
            workers: [websub], knownResources: .init(d1DatabaseID: "d1-id", websubQueueName: "my-site-websub"))

        guard case .succeeded = result else {
            Issue.record("expected .succeeded, got \(result)")
            return
        }
        #expect(!executor.cfSubcommandArguments.contains(where: { $0.first == "queues" }))
    }

    @Test("webmention and websub active together create both queues under one acknowledgment")
    func webmentionAndWebsubCreateBothQueues() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor(url: "https://example.com")
            .set(.cfSubcommand(args: ["queues", "create", "--queue-name", "my-site-webmention"]), exitCode: 0, output: #"{"result":{"queue_name":"my-site-webmention"}}"#)
            .set(.cfSubcommand(args: ["queues", "create", "--queue-name", "my-site-websub"]), exitCode: 0, output: #"{"result":{"queue_name":"my-site-websub"}}"#)
        let command = SocialWorkerProvisionCommand(tokenSource: { "tok" }, executor: executor, workerScriptNamesSource: { _ in [] })
        let webmention = WorkerDescriptor(
            id: "webmention", displayName: "Webmentions", description: "test", group: "social",
            binding: .settingsActivated, resources: .init(needsD1: false, needsKV: false, needsR2: false))
        let websub = WorkerDescriptor(
            id: "websub", displayName: "WebSub", description: "test", group: "social",
            binding: .settingsActivated, resources: .init(needsD1: false, needsKV: false, needsR2: false))

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site",
            workers: [webmention, websub], knownResources: .init(d1DatabaseID: "d1-id"))

        guard case .succeeded(_, let resources, _) = result else {
            Issue.record("expected .succeeded, got \(result)")
            return
        }
        #expect(resources.queueName == "my-site-webmention")
        #expect(resources.websubQueueName == "my-site-websub")
    }

    @Test("websub writes WEBSUB_ENABLED into .site-config, and deactivation reconciles it to false")
    func websubWritesEnabledFlagAndReconciles() async throws {
        let siteDirectory = try temporaryDirectory()
        let executor = successExecutor(url: "https://example.com")
            .set(.cfSubcommand(args: ["queues", "create", "--queue-name", "my-site-websub"]), exitCode: 0, output: #"{"result":{"queue_name":"my-site-websub"}}"#)
        let command = SocialWorkerProvisionCommand(tokenSource: { "tok" }, executor: executor, workerScriptNamesSource: { _ in [] })
        let websub = WorkerDescriptor(
            id: "websub", displayName: "WebSub", description: "test", group: "social",
            binding: .settingsActivated, resources: .init(needsD1: false, needsKV: false, needsR2: false))

        _ = await command.provision(
            siteID: "site-1", siteDirectory: siteDirectory, configDirectory: TestSiteLayout.configDirectory(for: siteDirectory), siteName: "my-site",
            workers: [websub])

        let enabledConfig = try String(contentsOf: siteDirectory.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(SiteConfigFile.value(forKey: "WEBSUB_ENABLED", in: enabledConfig) == "true")

        _ = await command.provision(
            siteID: "site-1", siteDirectory: siteDirectory, configDirectory: TestSiteLayout.configDirectory(for: siteDirectory), siteName: "my-site",
            workers: [])

        let disabledConfig = try String(contentsOf: siteDirectory.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(SiteConfigFile.value(forKey: "WEBSUB_ENABLED", in: disabledConfig) == "false")
    }

    @Test("microsub worker creates its own queue")
    func microsubCreatesQueue() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor(url: "https://example.com")
            .set(.cfSubcommand(args: ["queues", "create", "--queue-name", "my-site-microsub"]), exitCode: 0, output: #"{"result":{"queue_name":"my-site-microsub"}}"#)
        let command = SocialWorkerProvisionCommand(tokenSource: { "tok" }, executor: executor, workerScriptNamesSource: { _ in [] })
        let microsub = WorkerDescriptor(
            id: "microsub", displayName: "Microsub", description: "test", group: "publishing",
            binding: .settingsActivated, resources: .init(needsD1: false, needsKV: false, needsR2: false))

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site",
            workers: [microsub], knownResources: .init(d1DatabaseID: "d1-id"))

        guard case .succeeded(_, let resources, _) = result else {
            Issue.record("expected .succeeded, got \(result)")
            return
        }
        #expect(resources.microsubQueueName == "my-site-microsub")
        #expect(executor.cfSubcommandArguments.contains(["queues", "create", "--queue-name", "my-site-microsub"]))
    }

    @Test("an already-provisioned microsub queue is not re-created")
    func alreadyProvisionedMicrosubQueueSkipsCreation() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor(url: "https://example.com")
        let command = SocialWorkerProvisionCommand(tokenSource: { "tok" }, executor: executor, workerScriptNamesSource: { _ in [] })
        let microsub = WorkerDescriptor(
            id: "microsub", displayName: "Microsub", description: "test", group: "publishing",
            binding: .settingsActivated, resources: .init(needsD1: false, needsKV: false, needsR2: false))

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site",
            workers: [microsub], knownResources: .init(d1DatabaseID: "d1-id", microsubQueueName: "my-site-microsub"))

        guard case .succeeded = result else {
            Issue.record("expected .succeeded, got \(result)")
            return
        }
        #expect(!executor.cfSubcommandArguments.contains(where: { $0.first == "queues" }))
    }

    @Test("provisions solid-pod's own BLOBS bucket, distinct from micropub's MEDIA bucket")
    func provisionsSolidPodBlobsBucket() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
            .set(.cfSubcommand(args: ["kv", "namespaces", "create", "--title", "my-site-social"]), exitCode: 0, output: #"{"result":{"id":"kv-id"}}"#)
            .set(.cfSubcommand(args: ["d1", "create", "--name", "my-site-social"]), exitCode: 0, output: #"{"result":{"uuid":"d1-id"}}"#)
            .set(.cfSubcommand(args: ["r2", "buckets", "create", "--name", "my-site-media"]), exitCode: 0, output: "Created bucket my-site-media")
            .set(.cfSubcommand(args: ["r2", "buckets", "create", "--name", "my-site-pod-blobs"]), exitCode: 0, output: "Created bucket my-site-pod-blobs")
            .set(.cfSubcommand(args: ["queues", "create", "--queue-name", "my-site-webmention"]), exitCode: 0, output: #"{"result":{"queue_name":"my-site-webmention"}}"#)
            .set(.cfSubcommand(args: ["d1", "migrations", "apply", "d1-id", "--dir", "worker/migrations"]), exitCode: 0, output: "Migrations applied")
        let command = SocialWorkerProvisionCommand(tokenSource: { "token" }, executor: executor, signInSecretStore: InMemorySecretStore(), workerScriptNamesSource: { _ in [] })
        let micropubWorker = worker(WorkerComposition.micropubWorkerID, d1: true, kv: false, r2: true)
        let indieauthWorker = worker(WorkerComposition.indieauthWorkerID, d1: true, kv: false, r2: false)
        let webmentionWorker = worker(WorkerComposition.webmentionWorkerID, d1: true, kv: false, r2: false)

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site",
            workers: [indieauthWorker, webmentionWorker, micropubWorker, solidPodWorker]
        )

        guard case .succeeded(_, let resources, _) = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(resources.r2BucketName == "my-site-media")
        #expect(resources.podBlobsR2BucketName == "my-site-pod-blobs")
        #expect(executor.cfSubcommandArguments.contains(["r2", "buckets", "create", "--name", "my-site-media"]))
        #expect(executor.cfSubcommandArguments.contains(["r2", "buckets", "create", "--name", "my-site-pod-blobs"]))

        let script = try String(contentsOf: CloudflareConfigFile.url(configDirectory: TestSiteLayout.configDirectory(for: site)), encoding: .utf8)
        #expect(script.contains("MEDIA: bindings.r2({ name: \"my-site-media\" })"))
        #expect(script.contains("BLOBS: bindings.r2({ name: \"my-site-pod-blobs\" })"))
    }

    @Test("solid-oidc and webdav push their secrets via the injected key/pepper sources")
    func pushesSolidOidcAndWebdavSecrets() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
            .set(.cfSubcommand(args: ["kv", "namespaces", "create", "--title", "my-site-social"]), exitCode: 0, output: #"{"result":{"id":"kv-id"}}"#)
            .set(.cfSubcommand(args: ["d1", "create", "--name", "my-site-social"]), exitCode: 0, output: #"{"result":{"uuid":"d1-id"}}"#)
            .set(.cfSubcommand(args: ["r2", "buckets", "create", "--name", "my-site-pod-blobs"]), exitCode: 0, output: "Created bucket my-site-pod-blobs")
            .set(.cfSubcommand(args: ["d1", "migrations", "apply", "d1-id", "--dir", "worker/migrations"]), exitCode: 0, output: "Migrations applied")
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" },
            executor: executor,
            solidOidcSigningKeySource: { _ in #"{"kty":"EC","crv":"P-256","x":"X","y":"Y","d":"D"}"# },
            webdavPepperSource: { _ in "PEPPER-VALUE" },
            signInSecretStore: InMemorySecretStore(),
            workerScriptNamesSource: { _ in [] }
        )
        let indieauthWorker = worker(WorkerComposition.indieauthWorkerID, d1: true, kv: false, r2: false)

        let result = await command.provision(
            siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site",
            workers: [indieauthWorker, solidOidcWorker, solidPodWorker, webdavWorker]
        )

        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        let secrets = sentSecrets(executor)
        #expect(secrets["OIDC_SIGNING_KEY"]?.contains("P-256") == true)
        #expect(secrets["WEBDAV_PEPPER"] == "PEPPER-VALUE")
    }

    @Test("no solid-oidc/webdav worker means their sources and secret pushes never run")
    func noSolidOidcOrWebdavMeansNoSecretPush() async throws {
        let site = try temporaryDirectory()
        let executor = successExecutor()
        var solidOidcSourceCalled = false
        var webdavSourceCalled = false
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "token" },
            executor: executor,
            solidOidcSigningKeySource: { _ in
                solidOidcSourceCalled = true
                return "unused"
            },
            webdavPepperSource: { _ in
                webdavSourceCalled = true
                return "unused"
            },
            workerScriptNamesSource: { _ in [] }
        )

        _ = await command.provision(siteID: "site-1", siteDirectory: site, configDirectory: TestSiteLayout.configDirectory(for: site), siteName: "my-site", workers: [])

        #expect(!solidOidcSourceCalled)
        #expect(!webdavSourceCalled)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SocialWorkerProvisionCommandTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// A mutable account-wide Worker-script-name list, so a test can have a failed attempt leave this
/// site's own Worker behind (#1075).
private actor ToggleableWorkerNames {
    private var names: [String] = []
    func set(_ new: [String]) { names = new }
    var current: [String] { names }
}
