// Portable target: composing the social endpoints into an EmDash Worker is Foundation plus the
// same injected seams as `EmDashDeployTargetTests`, and this is the target the Linux CI leg runs.
import AnglesiteSiteModel
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("EmDash social composition (#2162)")
struct EmDashSocialCompositionTests {
    private typealias FakeExecutor = EmDashDeployTargetTests.FakeExecutor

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
        "cf d1 list --name news-cms": .init(exitCode: 0, output: "[]"),
        "cf d1 create --name news-cms": .init(exitCode: 0, output: #"{"uuid":"0f2c1d3e-aaaa-bbbb-cccc-1234567890ab","name":"news-cms"}"#),
        "cf r2 buckets get news-cms-media": .init(exitCode: 1, output: "[10006] The specified bucket does not exist."),
        "cf kv namespaces list --per-page 100 --page 1": .init(exitCode: 0, output: "[]"),
        "cf kv namespaces create --title news-cms-session": .init(exitCode: 0, output: #"{"id":"5a5b5c5d5e5f","title":"news-cms-session"}"#),
        "cf workers secrets list --worker news": .init(
            exitCode: 1, output: "[10007] This Worker does not exist on your account.\n404 Not Found"),
        "cf d1 create --name news-social": .init(exitCode: 0, output: #"{"uuid":"9e8d7c6b-aaaa-bbbb-cccc-1234567890ab","name":"news-social"}"#),
        "cf kv namespaces create --title news-social": .init(exitCode: 0, output: #"{"id":"6a6b6c6d6e6f","title":"news-social"}"#),
        "deploy": .init(exitCode: 1, output: ""),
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

    private static func target(
        workers: [WorkerDescriptor], accountID: String? = "acct-1",
        signIn: EmDashDeployTargetTests.MemorySecretStore = .init()
    ) -> EmDashDeployTarget {
        let cloudflareTarget = CloudflareDeployTarget(tokenSource: { "tok" }, accountIDSource: { _ in accountID })
        return EmDashDeployTarget(
            cloudflareTarget: cloudflareTarget, siteName: "news",
            encryptionKeySource: { _ in "emdash_enc_v1_key" },
            social: { composeInto in
                SocialWorkerProvisionTarget(
                    cloudflareTarget: cloudflareTarget, siteName: "news", workers: workers,
                    siteURL: "https://news.example", displayName: "News",
                    keyPairSource: { _ in .init(privateKeyPem: "private", publicKeyPem: "public", publishToken: "publish") },
                    solidOidcSigningKeySource: { _ in "jwk" }, webdavPepperSource: { _ in "pepper" },
                    signInSecretStore: signIn,
                    accountIDSource: { _ in nil }, composeInto: composeInto)
            })
    }

    @Test("an EmDash site's social endpoints are provisioned into its Worker's config, before the build")
    func provisionsIntoEmDashWorker() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let executor = FakeExecutor(Self.created)
        let context = Self.context(dir, executor: executor)
        let target = Self.target(
            workers: [Self.webmention, Self.indieauth, Self.activitypub], signIn: try Self.signInStore())

        #expect(await target.prepare(context: context) == nil)
        // EmDash's resources first, then the social endpoints'.
        #expect(executor.steps.first == "cf d1 list --name news-cms")

        let script = try #require(CloudflareConfigFile.read(configDirectory: context.configDirectory))
        #expect(script.contains(#"entrypoint: "./src/worker.ts""#))
        #expect(script.components(separatedBy: " DB: bindings.d1(").count == 2, "only EmDash's database is bound as DB")
        #expect(script.contains(#"triggers.scheduled({ schedule: "* * * * *" })"#))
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

    @Test("the social endpoints are created in the same account, and their secrets go with the deploy")
    func provisionsSocial() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let executor = FakeExecutor(Self.created)
        let context = Self.context(dir, executor: executor)
        let signIn = try Self.signInStore()
        let password = try OwnerSignIn.makeNewPassword(siteID: "news", secretStore: signIn)
        let target = Self.target(
            workers: [Self.webmention, Self.indieauth, Self.activitypub], signIn: signIn)

        #expect(await target.prepare(context: context) == nil)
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
        // No secret is on a command line.
        #expect(!executor.steps.contains { $0.contains("private") || $0.contains("publish") || $0.contains("signing") || $0.contains(password.value) })

        let script = try #require(CloudflareConfigFile.read(configDirectory: context.configDirectory))
        #expect(script.contains("AUTH_DB: bindings.d1("))
        #expect(script.contains(#"id: "9e8d7c6b-aaaa-bbbb-cccc-1234567890ab""#))
        #expect(await target.socialResources == .init(
            d1DatabaseID: "9e8d7c6b-aaaa-bbbb-cccc-1234567890ab", kvNamespaceID: "6a6b6c6d6e6f",
            queueName: "news-webmention"))

        _ = await target.publish(context: context)
        let json = try #require(executor.environments["deploy"]?[CloudflareInvocation.deploySecretsEnvironmentKey])
        let sent = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String]
        #expect(sent == [
            "EMDASH_ENCRYPTION_KEY": "emdash_enc_v1_key",
            "AP_PRIVATE_KEY": "private", "AP_PUBLIC_KEY": "public", "AP_PUBLISH_TOKEN": "publish",
            "TOKEN_SIGNING_KEY": "signing", "INDIEAUTH_OWNER_PASSWORD": password.value,
        ])

        // That deploy failed, so the owner's new password isn't on the site before one succeeds (#2707).
        #expect(try OwnerSignIn.password(siteID: "news", secretStore: signIn) == password)
        let deployed = FakeExecutor([
            "deploy": .init(exitCode: 0, output: "Published news (0.1 sec)\n  https://news.example.workers.dev"),
        ])
        guard case .succeeded = await target.publish(context: Self.context(dir, executor: deployed)) else {
            Issue.record("expected the deploy to succeed")
            return
        }
        #expect(try OwnerSignIn.password(siteID: "news", secretStore: signIn)
            == .init(value: password.value, isPublished: true))
    }

    @Test("resources that a stopped publish made, but whose ids weren't saved, are used again")
    func adoptsExisting() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exists = DeployStepResult(exitCode: 1, output: "[7502] it already exists")
        let executor = FakeExecutor(Self.created.merging([
            "cf d1 create --name news-social": exists,
            "cf d1 list --name news-social": .init(exitCode: 0, output: #"[{"uuid":"db-existing","name":"news-social"}]"#),
            "cf kv namespaces create --title news-social": exists,
            "cf kv namespaces list --per-page 100 --page 1": .init(
                exitCode: 0, output: #"[{"id":"kv-other","title":"blog"},{"id":"kv-existing","title":"news-social"}]"#),
            "cf queues create --queue-name news-webmention": exists,
            "cf queues list --name news-webmention": .init(exitCode: 0, output: #"[{"queue_id":"q1","queue_name":"news-webmention"}]"#),
        ]) { $1 })
        let target = Self.target(workers: [Self.webmention])
        #expect(await target.prepare(context: Self.context(dir, executor: executor)) == nil)
        #expect(await target.socialResources == .init(
            d1DatabaseID: "db-existing", kvNamespaceID: "kv-existing", queueName: "news-webmention"))
    }

    @Test("a social endpoint that cf can't create for want of an account gets the same hint as EmDash's own")
    func socialAccountHint() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var outputs = Self.created
        outputs["cf d1 create --name news-social"] = .init(
            exitCode: 1, output: "More than one account available, but no account ID was given.")
        let executor = FakeExecutor(outputs)
        let target = Self.target(workers: [Self.webmention], accountID: nil)

        let result = await target.prepare(context: Self.context(dir, executor: executor))
        guard case .failed(let reason, _)? = result else {
            Issue.record("expected a failure, got \(String(describing: result))")
            return
        }
        #expect(reason.hasPrefix(OwnerPhrasing.cloudflareSetupReason + "More than one account available"))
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
            encryptionKeySource: { _ in "emdash_enc_v1_key" })

        #expect(await target.prepare(context: context) == nil)
        #expect(try String(contentsOf: config, encoding: .utf8) == "SITE_NAME=News\nWEBSUB_ENABLED=false\nMICROPUB_ENABLED=false\n")
    }

    @Test("the social crons join EmDash's, which keeps its own")
    func mergesCrons() throws {
        let resources = EmDashWorkerConfig.Resources(
            d1DatabaseName: "news-cms", d1DatabaseID: "db", mediaBucketName: "news-cms-media", sessionKVNamespaceID: "kv")
        let social = try WorkerComposition.compose(
            siteName: "news", workers: [Self.worker(WorkerComposition.microsubWorkerID), Self.indieauth], host: .emdash)
        #expect(social.cronSchedules == ["0 * * * *"])
        let worker = WorkerComposition.ProvisionedResources(d1DatabaseID: "db2", kvNamespaceID: "kv2")
        let provisioned = try WorkerComposition.compose(
            siteName: "news", workers: [Self.worker(WorkerComposition.microsubWorkerID), Self.indieauth],
            resources: worker, host: .emdash)
        let script = try EmDashWorkerConfig.cloudflareConfig(workerName: "news", resources: resources, social: provisioned)
        #expect(script.contains("""
            triggers: [
              triggers.scheduled({ schedule: "* * * * *" }),
              triggers.scheduled({ schedule: "0 * * * *" }),
        """))
    }

    @Test("a queue-backed endpoint gets its Queue with no question about a paid plan, as on any site")
    func createsQueueWithoutAsking() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let executor = FakeExecutor(Self.created)
        let target = Self.target(workers: [Self.webmention])
        #expect(await target.prepare(context: Self.context(dir, executor: executor)) == nil)
        #expect(executor.steps.contains { $0.hasPrefix("cf queues create") })
    }

    @Test("the deployed-set record omits Micropub, and the sign-in to its private posts, on an EmDash site only (#2165)")
    func recordedDeployedIDsOmitLeftOffWorkers() {
        let active: Set<String> = [
            WorkerComposition.webmentionWorkerID, WorkerComposition.micropubWorkerID, WorkerComposition.activitypubWorkerID,
            WorkerComposition.atprotoSignInWorkerID,
        ]
        #expect(EmDashSocialComposition.deployedIDs(effectiveActiveIDs: active, serverRenderedDeploy: true)
            == [WorkerComposition.webmentionWorkerID, WorkerComposition.activitypubWorkerID])
        // A static site's Worker serves Micropub, so its baseline is the full set.
        #expect(EmDashSocialComposition.deployedIDs(effectiveActiveIDs: active, serverRenderedDeploy: false) == active)
    }

    @Test("features an EmDash site doesn't offer are left out, and named")
    func leavesOutGitFeatures() throws {
        let accountSignIn = Self.worker(WorkerComposition.atprotoSignInWorkerID)
        #expect(EmDashSocialComposition.composableWorkers(
            [Self.webmention, Self.micropub, Self.activitypub, accountSignIn]).map(\.id)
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
            try WorkerComposition.compose(siteName: "news", workers: [Self.micropub], host: .emdash)
        }
        #expect(throws: WorkerComposition.ConfigError.self) {
            try WorkerComposition.compose(siteName: "news", workers: [Self.webmention], mcpEnabled: true, host: .emdash)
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
        let social = try WorkerComposition.compose(siteName: "news", workers: every, host: .emdash)
        #expect(!social.cronSchedules.isEmpty)
        #expect(!social.cronSchedules.contains(EmDashWorkerConfig.cron))
    }
}
