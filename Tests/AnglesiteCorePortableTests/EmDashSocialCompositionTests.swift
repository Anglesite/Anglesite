// Portable target: composing the social endpoints into an EmDash Worker is Foundation plus the
// same injected seams as `EmDashDeployTargetTests`, and this is the target the Linux CI leg runs.
import AnglesiteSiteModel
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("EmDash social composition (#2162)")
struct EmDashSocialCompositionTests {
    private typealias FakeExecutor = EmDashDeployTargetTests.FakeExecutor
    private typealias Secrets = EmDashDeployTargetTests.Secrets

    private static func worker(_ id: String, needsD1: Bool = true, needsKV: Bool = true) -> WorkerDescriptor {
        WorkerDescriptor(
            id: id, displayName: id.capitalized, description: id, group: "social", binding: .settingsActivated,
            resources: .init(needsD1: needsD1, needsKV: needsKV, needsR2: false))
    }

    private static let webmention = worker(WorkerComposition.webmentionWorkerID)
    private static let indieauth = worker(WorkerComposition.indieauthWorkerID)
    private static let activitypub = worker(WorkerComposition.activitypubWorkerID, needsD1: false, needsKV: false)
    private static let micropub = worker(WorkerComposition.micropubWorkerID)

    /// A fresh account, as in `EmDashDeployTargetTests`, plus the social endpoints' resources.
    private static let created: [String: DeployStepResult] = [
        "d1 list --json": .init(exitCode: 0, output: "[]"),
        "d1 create news-cms": .init(exitCode: 0, output: #"{"uuid":"0f2c1d3e-aaaa-bbbb-cccc-1234567890ab"}"#),
        "r2 bucket info news-cms-media --json": .init(exitCode: 1, output: "The specified bucket does not exist."),
        "kv namespace list": .init(exitCode: 0, output: "[]"),
        "kv namespace create news-cms-session": .init(exitCode: 0, output: #"{ binding = "news-cms-session", id = "5a5b5c5d5e5f" }"#),
        "secret list --format json": .init(exitCode: 1, output: "Worker \"news\" not found."),
        "d1 create news-social": .init(exitCode: 0, output: #"{"uuid":"9e8d7c6b-aaaa-bbbb-cccc-1234567890ab"}"#),
        "kv namespace create news-social": .init(exitCode: 0, output: #"{ binding = "news-social", id = "6a6b6c6d6e6f" }"#),
    ]

    private static func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("emdash-social-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Source"), withIntermediateDirectories: true)
        return url
    }

    private static func context(_ dir: URL, executor: any DeployExecutor) -> DeployTargetContext {
        DeployTargetContext(
            siteID: "news", siteDirectory: dir.appendingPathComponent("Source"), configDirectory: dir.appendingPathComponent("Config"),
            currentRoutes: [], credential: "tok", baseEnvironment: [:], executor: executor,
            onDomainAttach: nil, onMarkdownForAgents: nil, onProgress: nil)
    }

    /// This Mac's secrets for signing in to the site (#2707), made at an earlier publish.
    private static func signInStore() throws -> EmDashDeployTargetTests.MemorySecretStore {
        let store = EmDashDeployTargetTests.MemorySecretStore()
        try store.write("signing", account: SecretAccounts.tokenSigningKey(siteID: "news"))
        try store.write("password", account: SecretAccounts.ownerPassword(siteID: "news"))
        return store
    }

    private static func target(_ secrets: Secrets, workers: [WorkerDescriptor]) throws -> EmDashDeployTarget {
        let signIn = try signInStore()
        let cloudflareTarget = CloudflareDeployTarget(tokenSource: { "tok" })
        return EmDashDeployTarget(
            cloudflareTarget: cloudflareTarget, siteName: "news",
            encryptionKeySource: { _ in "emdash_enc_v1_key" }, secretRunner: secrets.runner,
            social: { composeInto in
                SocialWorkerProvisionTarget(
                    cloudflareTarget: cloudflareTarget, siteName: "news", workers: workers,
                    siteURL: "https://news.example", displayName: "News",
                    keyPairSource: { _ in .init(privateKeyPem: "private", publicKeyPem: "public", publishToken: "publish") },
                    solidOidcSigningKeySource: { _ in "jwk" }, webdavPepperSource: { _ in "pepper" },
                    signInSecretStore: signIn,
                    secretRunner: secrets.runner, accountIDSource: { _ in nil }, composeInto: composeInto)
            })
    }

    @Test("an EmDash site's social endpoints are provisioned into its Worker's config, before the build")
    func provisionsIntoEmDashWorker() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let executor = FakeExecutor(Self.created)
        let secrets = Secrets()
        let context = Self.context(dir, executor: executor)
        let target = try Self.target(secrets, workers: [Self.webmention, Self.indieauth, Self.activitypub])

        #expect(await target.prepare(context: context) == nil)

        // EmDash's resources first, then the social endpoints'; the migration names the config
        // just written rather than a previous build's.
        #expect(executor.steps.prefix(6) == ["cf --version", "d1 list --json", "d1 create news-cms", "r2 bucket info news-cms-media --json", "r2 bucket create news-cms-media", "kv namespace list"])
        #expect(executor.steps.contains("queues create news-webmention"))
        #expect(executor.steps.last == "d1 migrations apply AUTH_DB --remote --config wrangler.toml")
        #expect(secrets.pushed.map(\.name) == ["EMDASH_ENCRYPTION_KEY", "AP_PRIVATE_KEY", "AP_PUBLIC_KEY", "AP_PUBLISH_TOKEN",
                                               "TOKEN_SIGNING_KEY", "INDIEAUTH_OWNER_PASSWORD"])

        let toml = try #require(WranglerConfigFile.read(configDirectory: context.configDirectory))
        #expect(toml.contains(#"main = "./src/worker.ts""#))
        #expect(!toml.contains("[assets]"))
        #expect(toml.components(separatedBy: "binding = \"DB\"").count == 2, "only EmDash's database is bound as DB")
        #expect(toml.components(separatedBy: "\nname = \"news\"\n").count == 2, "one Worker name")
        for binding in ["AUTH_DB", "WEBMENTION_INBOX", "WEBMENTION_QUEUE", "SOCIAL_KV"] {
            #expect(toml.contains("binding = \"\(binding)\""))
        }
        #expect(toml.contains(#"class_name = "ActivityPubObject""#))
        #expect(toml.contains(#"database_id = "9e8d7c6b-aaaa-bbbb-cccc-1234567890ab""#))
        #expect(toml.contains(#"SITE_URL = "https://news.example""#))
        #expect(toml.contains(#"crons = ["* * * * *"]"#))

        // The same Worker, social bindings included, for `cf` and adapter 15 (#2081).
        let script = try #require(CloudflareConfigFile.read(configDirectory: context.configDirectory))
        #expect(script.contains(#"DB: bindings.d1({ name: "news-cms""#))
        for binding in ["AUTH_DB", "WEBMENTION_INBOX", "WEBMENTION_QUEUE", "SOCIAL_KV", "ACTOR"] {
            #expect(script.contains("\(binding): bindings."))
        }
        #expect(script.contains("ActivityPubObject: exports.durableObject("))
        #expect(script.contains(#"SITE_URL: bindings.text("https://news.example")"#))

        #expect(await target.socialResources == .init(
            d1DatabaseID: "9e8d7c6b-aaaa-bbbb-cccc-1234567890ab", kvNamespaceID: "6a6b6c6d6e6f",
            queueName: "news-webmention"))
        // Bundled into the server build, so the pages advertise the endpoint the Worker serves.
        let siteConfig = try String(contentsOf: context.siteDirectory.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(siteConfig.contains("WEBMENTION_RECEIVE_ENABLED=true"))
    }

    /// A fresh account for a site that publishes with `cf` (#2081): EmDash's resources, then the
    /// social endpoints'.
    private static let createdWithCf: [String: DeployStepResult] = [
        "cf --version": .init(exitCode: 0, output: "1.1.0"),
        "cf d1 list --name news-cms": .init(exitCode: 0, output: "[]"),
        "cf d1 create --name news-cms": .init(exitCode: 0, output: #"{"uuid":"0f2c1d3e-aaaa-bbbb-cccc-1234567890ab","name":"news-cms"}"#),
        "cf r2 buckets get news-cms-media": .init(exitCode: 1, output: "[10006] The specified bucket does not exist."),
        "cf kv namespaces list --per-page 100 --page 1": .init(exitCode: 0, output: "[]"),
        "cf kv namespaces create --title news-cms-session": .init(exitCode: 0, output: #"{"id":"5a5b5c5d5e5f","title":"news-cms-session"}"#),
        "cf workers secrets list --worker news": .init(
            exitCode: 1, output: "[10007] This Worker does not exist on your account.\n404 Not Found"),
        "cf d1 create --name news-social": .init(exitCode: 0, output: #"{"uuid":"9e8d7c6b-aaaa-bbbb-cccc-1234567890ab","name":"news-social"}"#),
        "cf kv namespaces create --title news-social": .init(exitCode: 0, output: #"{"id":"6a6b6c6d6e6f","title":"news-social"}"#),
        "wrangler": .init(exitCode: 1, output: ""),
    ]

    private static func cfTarget(
        _ secrets: Secrets, workers: [WorkerDescriptor], accountID: String? = "acct-1",
        signIn: EmDashDeployTargetTests.MemorySecretStore = .init()
    ) -> EmDashDeployTarget {
        let cloudflareTarget = CloudflareDeployTarget(tokenSource: { "tok" }, accountIDSource: { _ in accountID })
        return EmDashDeployTarget(
            cloudflareTarget: cloudflareTarget, siteName: "news",
            encryptionKeySource: { _ in "emdash_enc_v1_key" }, secretRunner: secrets.runner,
            social: { composeInto in
                SocialWorkerProvisionTarget(
                    cloudflareTarget: cloudflareTarget, siteName: "news", workers: workers,
                    siteURL: "https://news.example", displayName: "News",
                    keyPairSource: { _ in .init(privateKeyPem: "private", publicKeyPem: "public", publishToken: "publish") },
                    solidOidcSigningKeySource: { _ in "jwk" }, webdavPepperSource: { _ in "pepper" },
                    signInSecretStore: signIn,
                    secretRunner: secrets.runner, accountIDSource: { _ in nil }, composeInto: composeInto)
            })
    }

    @Test("a cf site's social endpoints are created with cf, in the same account, and their secrets go with the deploy")
    func provisionsSocialWithCf() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let executor = FakeExecutor(Self.createdWithCf)
        let secrets = Secrets()
        let context = Self.context(dir, executor: executor)
        let signIn = try Self.signInStore()
        let password = try OwnerSignIn.makeNewPassword(siteID: "news", secretStore: signIn)
        let target = Self.cfTarget(
            secrets, workers: [Self.webmention, Self.indieauth, Self.activitypub], signIn: signIn)

        #expect(await target.prepare(context: context) == nil)
        #expect(!executor.steps.contains { !$0.hasPrefix("cf ") }, "no wrangler call on a cf site")
        let socialSteps = [
            "cf d1 create --name news-social",
            "cf kv namespaces create --title news-social",
            "cf queues create --queue-name news-webmention",
            "cf workers secrets list --worker news",
            "cf d1 migrations apply 9e8d7c6b-aaaa-bbbb-cccc-1234567890ab --dir worker/migrations",
        ]
        #expect(Array(executor.steps.suffix(socialSteps.count)) == socialSteps)
        for step in socialSteps {
            #expect(executor.environments[step]?["CLOUDFLARE_ACCOUNT_ID"] == "acct-1", "\(step)")
            #expect(executor.environments[step]?["CLOUDFLARE_API_TOKEN"] == "tok", "\(step)")
        }
        // Nothing is pushed before the build, and no secret is on a command line.
        #expect(secrets.pushed.isEmpty)
        #expect(!executor.steps.contains { $0.contains("private") || $0.contains("publish") || $0.contains("signing") || $0.contains(password.value) })

        let script = try #require(CloudflareConfigFile.read(configDirectory: context.configDirectory))
        #expect(script.contains("AUTH_DB: bindings.d1("))
        #expect(script.contains(#"id: "9e8d7c6b-aaaa-bbbb-cccc-1234567890ab""#))
        #expect(await target.socialResources == .init(
            d1DatabaseID: "9e8d7c6b-aaaa-bbbb-cccc-1234567890ab", kvNamespaceID: "6a6b6c6d6e6f",
            queueName: "news-webmention"))

        _ = await target.publish(context: context)
        let json = try #require(executor.environments["wrangler"]?[WranglerInvocation.deploySecretsEnvironmentKey])
        let sent = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String]
        #expect(sent == [
            "EMDASH_ENCRYPTION_KEY": "emdash_enc_v1_key",
            "AP_PRIVATE_KEY": "private", "AP_PUBLIC_KEY": "public", "AP_PUBLISH_TOKEN": "publish",
            "TOKEN_SIGNING_KEY": "signing", "INDIEAUTH_OWNER_PASSWORD": password.value,
        ])

        // That deploy failed, so the owner's new password isn't on the site before one succeeds (#2707).
        #expect(try OwnerSignIn.password(siteID: "news", secretStore: signIn) == password)
        let deployed = FakeExecutor([
            "wrangler": .init(exitCode: 0, output: "Published news (0.1 sec)\n  https://news.example.workers.dev"),
        ])
        guard case .succeeded = await target.publish(context: Self.context(dir, executor: deployed)) else {
            Issue.record("expected the deploy to succeed")
            return
        }
        #expect(try OwnerSignIn.password(siteID: "news", secretStore: signIn)
            == .init(value: password.value, isPublished: true))
    }

    @Test("a cf site's social endpoint that cf can't create for want of an account gets the same hint as EmDash's own")
    func socialAccountHintWithCf() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var outputs = Self.createdWithCf
        outputs["cf d1 create --name news-social"] = .init(
            exitCode: 1, output: "More than one account available, but no account ID was given.")
        let executor = FakeExecutor(outputs)
        let target = Self.cfTarget(Secrets(), workers: [Self.webmention], accountID: nil)

        let result = await target.prepare(context: Self.context(dir, executor: executor))
        guard case .failed(let reason, _)? = result else {
            Issue.record("expected a failure, got \(String(describing: result))")
            return
        }
        #expect(reason.hasPrefix("More than one account available"))
        #expect(reason.hasSuffix(EmDashDeployTarget.accountHint))
        #expect(executor.environments["cf d1 create --name news-social"]?["CLOUDFLARE_ACCOUNT_ID"] == nil)
    }

    @Test("a site that turned off its last social endpoint stops advertising the ones it had")
    func lastEndpointTurnedOff() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let context = Self.context(dir, executor: FakeExecutor(Self.created))
        let config = context.siteDirectory.appendingPathComponent(".site-config")
        try "SITE_NAME=News\nWEBSUB_ENABLED=true\nMICROPUB_ENABLED=false\n".write(to: config, atomically: true, encoding: .utf8)
        // As `SocialWorkerProvisionCommand` builds it when no worker can be composed.
        let target = EmDashDeployTarget(
            cloudflareTarget: CloudflareDeployTarget(tokenSource: { "tok" }), siteName: "news",
            encryptionKeySource: { _ in "emdash_enc_v1_key" }, secretRunner: Secrets().runner)

        #expect(await target.prepare(context: context) == nil)
        #expect(try String(contentsOf: config, encoding: .utf8) == "SITE_NAME=News\nWEBSUB_ENABLED=false\nMICROPUB_ENABLED=false\n")
    }

    @Test("the social crons join EmDash's, which keeps its own")
    func mergesCrons() throws {
        let resources = EmDashWorkerConfig.Resources(
            d1DatabaseName: "news-cms", d1DatabaseID: "db", mediaBucketName: "news-cms-media", sessionKVNamespaceID: "kv")
        let social = try WorkerComposition.generateWranglerToml(
            siteName: "news", workers: [Self.worker(WorkerComposition.microsubWorkerID), Self.indieauth], host: .emdash)
        #expect(social.cronSchedules == ["0 * * * *"])
        #expect(!social.toml.contains("[triggers]"))
        let toml = try EmDashWorkerConfig.toml(workerName: "news", resources: resources, social: social)
        #expect(toml.contains(#"crons = ["* * * * *", "0 * * * *"]"#))
        #expect(toml.components(separatedBy: "[triggers]").count == 2)
    }

    @Test("a queue-backed endpoint gets its Queue with no question about a paid plan, as on any site")
    func createsQueueWithoutAsking() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let executor = FakeExecutor(Self.created)
        let target = try Self.target(Secrets(), workers: [Self.webmention])
        #expect(await target.prepare(context: Self.context(dir, executor: executor)) == nil)
        #expect(executor.steps.contains { $0.hasPrefix("queues create") })
    }

    @Test("the deployed-set record omits Micropub on an EmDash site only (#2165)")
    func recordedDeployedIDsOmitLeftOffWorkers() {
        let active: Set<String> = [
            WorkerComposition.webmentionWorkerID, WorkerComposition.micropubWorkerID, WorkerComposition.activitypubWorkerID,
        ]
        #expect(EmDashSocialComposition.deployedIDs(effectiveActiveIDs: active, serverRenderedDeploy: true)
            == [WorkerComposition.webmentionWorkerID, WorkerComposition.activitypubWorkerID])
        // A static site's Worker serves Micropub, so its baseline is the full set.
        #expect(EmDashSocialComposition.deployedIDs(effectiveActiveIDs: active, serverRenderedDeploy: false) == active)
    }

    @Test("features an EmDash site doesn't offer are left out, and named")
    func leavesOutGitFeatures() throws {
        #expect(EmDashSocialComposition.composableWorkers([Self.webmention, Self.micropub, Self.activitypub]).map(\.id)
            == [WorkerComposition.webmentionWorkerID, WorkerComposition.activitypubWorkerID])
        let running = DomainConfig.Experiments.Experiment(
            id: "hero", name: "Hero", page: "/", variant: .init(id: "b", name: "B", page: "/b/"), split: 0.5,
            goal: .init(kind: "pageview", path: "/thanks"), status: "running")
        #expect(EmDashSocialComposition.leftOff(
            workers: [Self.webmention, Self.micropub], inboxCaptureEnabled: true, experiments: [running], mcpEnabled: true)
            == ["Micropub", "Inbox Capture", "experiments", "MCP"])
        #expect(EmDashSocialComposition.leftOff(workers: [Self.webmention], inboxCaptureEnabled: false, experiments: [], mcpEnabled: false).isEmpty)

        // The backstop: EmDash's own bindings can never be shadowed.
        #expect(throws: WorkerComposition.ConfigError.self) {
            try WorkerComposition.generateWranglerToml(siteName: "news", workers: [Self.micropub], host: .emdash)
        }
        #expect(throws: WorkerComposition.ConfigError.self) {
            try WorkerComposition.generateWranglerToml(siteName: "news", workers: [Self.webmention], mcpEnabled: true, host: .emdash)
        }
    }

    @Test("well-known claims of a left-off worker don't count as served")
    func filtersLeftOffClaims() {
        let claim = { (owner: String, path: String) in
            WorkerRouteClaims.OwnedClaim(owner: owner, claim: .init(path: path, match: .exact, methods: ["GET"], handler: owner))
        }
        let claims = [
            claim(WorkerComposition.micropubWorkerID, "/.well-known/micropub-check"),
            claim(WorkerComposition.webmentionWorkerID, "/.well-known/webmention-check"),
            claim(WorkerComposition.apiCatalogOwnerID, "/.well-known/api-catalog"),
        ]
        #expect(EmDashSocialComposition.composableClaims(claims, workers: [Self.webmention, Self.micropub]).map(\.owner)
            == [WorkerComposition.webmentionWorkerID, WorkerComposition.apiCatalogOwnerID])
    }

    /// The overlay's `src/worker.ts` routes a scheduled event to EmDash by string equality with
    /// its own copy of the cron, so the two must never drift, and no social cron may equal it.
    @Test("the overlay Worker's EmDash cron is the one Anglesite schedules, and no social cron shadows it")
    func cronMatchesOverlay() throws {
        let worker = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Template/emdash/src/worker.ts")
        let source = try String(contentsOf: worker, encoding: .utf8)
        let declaration = "const EMDASH_CRON = \""
        let start = try #require(source.range(of: declaration)).upperBound
        let end = try #require(source[start...].firstIndex(of: "\""))
        #expect(String(source[start..<end]) == EmDashWorkerConfig.cron)

        let every = [WorkerComposition.microsubWorkerID, WorkerComposition.solidPodWorkerID, WorkerComposition.webdavWorkerID,
                     WorkerComposition.webmentionWorkerID, WorkerComposition.websubWorkerID, WorkerComposition.indieauthWorkerID,
                     WorkerComposition.activitypubWorkerID, WorkerComposition.solidOidcWorkerID].map { Self.worker($0) }
        let social = try WorkerComposition.generateWranglerToml(siteName: "news", workers: every, host: .emdash)
        #expect(!social.cronSchedules.isEmpty)
        #expect(!social.cronSchedules.contains(EmDashWorkerConfig.cron))
    }

    /// The config `scripts/check-emdash-overlay.sh` builds and boots an EmDash site with, so the
    /// check exercises exactly what `EmDashWorkerConfig` writes. Local ids stand in for Cloudflare's.
    @Test("the overlay check's Worker config is the one Anglesite writes")
    func overlayCheckFixture() throws {
        let resources = EmDashWorkerConfig.Resources(
            d1DatabaseName: "anglesite-check-cms", d1DatabaseID: "00000000-0000-4000-8000-000000002162",
            mediaBucketName: "anglesite-check-cms-media", sessionKVNamespaceID: "00000000000000000000000000002162")
        let social = try WorkerComposition.generateWranglerToml(
            siteName: "anglesite-check", workers: [Self.webmention, Self.indieauth, Self.activitypub],
            resources: .init(
                d1DatabaseID: "00000000-0000-4000-8000-000000002163", kvNamespaceID: "00000000000000000000000000002163",
                queueName: "anglesite-check-webmention"),
            siteURL: "https://example.com", displayName: "Anglesite Check", host: .emdash)
        let toml = try EmDashWorkerConfig.toml(workerName: "anglesite-check", resources: resources, social: social)
        let fixture = try #require(Bundle.module.url(
            forResource: "composed-wrangler", withExtension: "toml", subdirectory: "Fixtures/EmDash"))
        #expect(toml == (try String(contentsOf: fixture, encoding: .utf8)))
    }
}
