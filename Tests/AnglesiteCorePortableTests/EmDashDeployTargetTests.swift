// Portable target: EmDash provisioning is Foundation plus injected seams (executor, secret push,
// key source), and this is the AnglesiteCore test target the Linux CI leg runs.
import AnglesiteSiteModel
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("EmDash provisioning (#2103)")
struct EmDashDeployTargetTests {
    /// Answers each step from `outputs` (keyed by the wrangler arguments, or `cf` and its
    /// arguments) and records the order and each step's environment. The `cf --version` probe
    /// answers as a site still on adapter 14 unless `outputs` says otherwise (#2081 slice 4).
    final class FakeExecutor: DeployExecutor, @unchecked Sendable {
        private let lock = NSLock()
        private var outputs: [String: DeployStepResult]
        private(set) var steps: [String] = []
        private(set) var environments: [String: [String: String]] = [:]

        private let manifest: AssetManifest?
        private let headers: String?

        init(_ outputs: [String: DeployStepResult], manifest: AssetManifest? = nil, headers: String? = nil) {
            self.outputs = outputs
            self.manifest = manifest
            self.headers = headers
        }

        func builtHeaders(source: String) async -> String? { headers }

        func assetManifest(siteDirectory: URL, source: String) async -> AssetManifest? { manifest }

        static func key(_ step: DeployStep) -> String {
            switch step {
            case .wranglerSubcommand(let args): return args.joined(separator: " ")
            case .cfSubcommand(let args): return (["cf"] + args).joined(separator: " ")
            case .build: return "build"
            case .preflight: return "preflight"
            case .wrangler: return "wrangler"
            case .bundleUpload: return "bundleUpload"
            case .githubPagesPublish: return "githubPagesPublish"
            }
        }

        func run(step: DeployStep, siteDirectory: URL, environment: [String: String], source: String) async -> DeployStepResult {
            let key = Self.key(step)
            return lock.withLock {
                steps.append(key)
                environments[key] = environment
                if key == "cf --version", outputs[key] == nil {
                    return DeployStepResult(exitCode: WranglerInvocation.notCloudflareToolchainExitCode, output: "")
                }
                return outputs[key] ?? DeployStepResult(exitCode: 0, output: "")
            }
        }
    }

    final class Secrets: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var pushed: [(name: String, value: String)] = []
        var runner: SocialWorkerProvisionCommand.SecretRunner {
            { [self] _, name, value, _, _ in
                lock.withLock { pushed.append((name, value)) }
                return .init(stdout: "", stderr: "", exitCode: 0)
            }
        }
    }

    final class MemorySecretStore: SecretStore, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]
        func read(account: String) throws -> String? { lock.withLock { values[account] } }
        func write(_ value: String, account: String) throws { lock.withLock { values[account] = value.isEmpty ? nil : value } }
        func delete(account: String) throws { _ = lock.withLock { values.removeValue(forKey: account) } }
    }

    /// A fresh account: nothing exists yet, and the Worker hasn't been deployed.
    private static let created: [String: DeployStepResult] = [
        "d1 list --json": .init(exitCode: 0, output: #"[{"uuid":"other-db","name":"blog-cms"}]"#),
        "d1 create news-cms": .init(exitCode: 0, output: #"{"uuid":"0f2c1d3e-aaaa-bbbb-cccc-1234567890ab"}"#),
        "r2 bucket info news-cms-media --json": .init(exitCode: 1, output: "The specified bucket does not exist."),
        "r2 bucket create news-cms-media": .init(exitCode: 0, output: "Created bucket news-cms-media"),
        "kv namespace list": .init(exitCode: 0, output: "[]"),
        "kv namespace create news-cms-session": .init(exitCode: 0, output: #"{ binding = "news-cms-session", id = "5a5b5c5d5e5f" }"#),
        "secret list --format json": .init(exitCode: 1, output: "Worker \"news\" not found.\nIf this is a new Worker, run `wrangler deploy` first to create it."),
    ]

    private static let freshSteps = [
        "cf --version",
        "d1 list --json", "d1 create news-cms",
        "r2 bucket info news-cms-media --json", "r2 bucket create news-cms-media",
        "kv namespace list", "kv namespace create news-cms-session",
        "secret list --format json",
    ]

    private static func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("emdash-provision-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func context(_ dir: URL, executor: any DeployExecutor) -> DeployTargetContext {
        DeployTargetContext(
            siteID: "news", siteDirectory: dir.appendingPathComponent("Source"), configDirectory: dir.appendingPathComponent("Config"),
            currentRoutes: [], credential: "tok", baseEnvironment: [:], executor: executor,
            onDomainAttach: nil, onMarkdownForAgents: nil, onProgress: nil)
    }

    private static func target(_ secrets: Secrets, key: String = "emdash_enc_v1_key") -> EmDashDeployTarget {
        EmDashDeployTarget(
            cloudflareTarget: CloudflareDeployTarget(tokenSource: { "tok" }), siteName: "news",
            encryptionKeySource: { _ in key }, secretRunner: secrets.runner)
    }

    @Test("a first publish creates the database, bucket and session store, writes the Worker config and pushes the key")
    func provisionsFreshSite() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let executor = FakeExecutor(Self.created)
        let secrets = Secrets()
        let context = Self.context(dir, executor: executor)

        let failure = await Self.target(secrets).prepare(context: context)
        #expect(failure == nil)
        #expect(executor.steps == Self.freshSteps)

        let settings = try await SiteConfigStore(configDirectory: context.configDirectory).load()
        #expect(settings.emdashResources == .init(
            d1DatabaseName: "news-cms", d1DatabaseID: "0f2c1d3e-aaaa-bbbb-cccc-1234567890ab",
            mediaBucketName: "news-cms-media", sessionKVNamespaceID: "5a5b5c5d5e5f"))
        #expect(settings.emdashD1DatabaseID == "0f2c1d3e-aaaa-bbbb-cccc-1234567890ab")

        let toml = try #require(WranglerConfigFile.read(configDirectory: context.configDirectory))
        #expect(toml.contains(#"main = "./src/worker.ts""#))
        #expect(toml.contains(#"database_id = "0f2c1d3e-aaaa-bbbb-cccc-1234567890ab""#))
        #expect(toml.contains(#"bucket_name = "news-cms-media""#))
        // Not asked about the Workers plan (a background publish): the Worker doesn't cache.
        #expect(toml.contains("[cache]\nenabled = false"))
        #expect(secrets.pushed.map(\.name) == ["EMDASH_ENCRYPTION_KEY"])
        #expect(secrets.pushed.first?.value == "emdash_enc_v1_key")

        // The same Worker for `cf` and adapter 15 (#2081), beside the TOML.
        let script = try #require(CloudflareConfigFile.read(configDirectory: context.configDirectory))
        #expect(script.contains(#"import { bindings, defineConfig"#))
        #expect(script.contains(#"name: "news","#))
        #expect(script.contains(#"DB: bindings.d1({ name: "news-cms", id: "0f2c1d3e-aaaa-bbbb-cccc-1234567890ab" })"#))
        #expect(script.contains(#"MEDIA: bindings.r2({ name: "news-cms-media" })"#))
        #expect(script.contains(#"SESSION: bindings.kv({ id: "5a5b5c5d5e5f" })"#))
        #expect(script.contains("cache: { enabled: false }"))
    }

    @Test("a publish after a partial one creates only what's missing")
    func resumes() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let executor = FakeExecutor(Self.created)
        let context = Self.context(dir, executor: executor)
        _ = try await SiteConfigStore(configDirectory: context.configDirectory).update {
            $0.emdashResources = .init(d1DatabaseName: "news-cms", d1DatabaseID: "db1")
        }
        #expect(await Self.target(Secrets()).prepare(context: context) == nil)
        #expect(executor.steps == ["cf --version"] + Self.freshSteps.dropFirst(3))
    }

    @Test("resources already on the account (an interrupted publish, lost settings) are adopted, not created again")
    func adoptsExisting() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var outputs = Self.created
        outputs["d1 list --json"] = .init(exitCode: 0, output: """
            ▲ [WARNING] Proxy environment variables detected. We'll use your proxy for fetch requests.
            [{"uuid":"other-db","name":"blog-cms"},{"uuid":"db-existing","name":"news-cms"}]
            """)
        outputs["r2 bucket info news-cms-media --json"] = .init(exitCode: 0, output: #"{"name":"news-cms-media"}"#)
        outputs["kv namespace list"] = .init(exitCode: 0, output: #"[{"id":"kv-existing","title":"news-cms-session"}]"#)
        let executor = FakeExecutor(outputs)
        let context = Self.context(dir, executor: executor)

        #expect(await Self.target(Secrets()).prepare(context: context) == nil)
        #expect(!executor.steps.contains { $0.contains(" create ") })
        let resources = try await SiteConfigStore(configDirectory: context.configDirectory).load().emdashResources
        #expect(resources == .init(
            d1DatabaseName: "news-cms", d1DatabaseID: "db-existing",
            mediaBucketName: "news-cms-media", sessionKVNamespaceID: "kv-existing"))
    }

    @Test("a Worker that already holds the encryption key keeps it: nothing is pushed and no key is made")
    func keepsWorkersKey() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var outputs = Self.created
        outputs["secret list --format json"] = .init(exitCode: 0, output: #"[{"name":"EMDASH_ENCRYPTION_KEY","type":"secret_text"}]"#)
        let secrets = Secrets()
        let target = EmDashDeployTarget(
            cloudflareTarget: CloudflareDeployTarget(tokenSource: { "tok" }), siteName: "news",
            encryptionKeySource: { _ in
                Issue.record("a key must not be read or made when the Worker already has one")
                return "new-key"
            },
            secretRunner: secrets.runner)
        #expect(await target.prepare(context: Self.context(dir, executor: FakeExecutor(outputs))) == nil)
        #expect(secrets.pushed.isEmpty)
    }

    @Test("a Worker without the key gets it; one whose secrets can't be read stops the publish")
    func keyPushRules() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var outputs = Self.created
        outputs["secret list --format json"] = .init(exitCode: 0, output: "[]")
        let secrets = Secrets()
        #expect(await Self.target(secrets).prepare(context: Self.context(dir, executor: FakeExecutor(outputs))) == nil)
        #expect(secrets.pushed.map(\.name) == ["EMDASH_ENCRYPTION_KEY"])

        let other = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: other) }
        outputs["secret list --format json"] = .init(exitCode: 1, output: "Authentication error [code: 10000]")
        let blocked = Secrets()
        let failure = await Self.target(blocked).prepare(context: Self.context(other, executor: FakeExecutor(outputs)))
        #expect(failure == .failed(reason: "Authentication error [code: 10000]", exitCode: 1))
        #expect(blocked.pushed.isEmpty)

        #expect(EmDashDeployTarget.isWorkerNotFound(#"Worker "news" not found."#))
        #expect(EmDashDeployTarget.isWorkerNotFound(#"Worker "news" (env: production) not found."#))
        #expect(!EmDashDeployTarget.isWorkerNotFound("Authentication error"))
    }

    // MARK: - A site that publishes with cf (#2081 slice 4)

    /// A fresh account for a site whose installed packages are adapter 15 and `cf`.
    private static let createdWithCf: [String: DeployStepResult] = [
        "cf --version": .init(exitCode: 0, output: "1.1.0"),
        "cf d1 list --name news-cms": .init(exitCode: 0, output: "[]"),
        "cf d1 create --name news-cms": .init(exitCode: 0, output: #"{"uuid":"0f2c1d3e-aaaa-bbbb-cccc-1234567890ab","name":"news-cms"}"#),
        "cf r2 buckets get news-cms-media": .init(exitCode: 1, output: "[10006] The specified bucket does not exist."),
        "cf r2 buckets create --name news-cms-media": .init(exitCode: 0, output: #"{"name":"news-cms-media"}"#),
        "cf kv namespaces list --per-page 100 --page 1": .init(exitCode: 0, output: "[]"),
        "cf kv namespaces create --title news-cms-session": .init(exitCode: 0, output: #"{"id":"5a5b5c5d5e5f","title":"news-cms-session"}"#),
        "cf workers secrets list --worker news": .init(
            exitCode: 1, output: "[10007] This Worker does not exist on your account.\n404 Not Found"),
        "wrangler": .init(exitCode: 1, output: ""),
    ]

    private static let freshStepsWithCf = [
        "cf --version",
        "cf d1 list --name news-cms", "cf d1 create --name news-cms",
        "cf r2 buckets get news-cms-media", "cf r2 buckets create --name news-cms-media",
        "cf kv namespaces list --per-page 100 --page 1", "cf kv namespaces create --title news-cms-session",
        "cf workers secrets list --worker news",
    ]

    private static func cfTarget(_ secrets: Secrets, key: String = "emdash_enc_v1_key") -> EmDashDeployTarget {
        EmDashDeployTarget(
            cloudflareTarget: CloudflareDeployTarget(tokenSource: { "tok" }, accountIDSource: { _ in "acct-1" }),
            siteName: "news", encryptionKeySource: { _ in key }, secretRunner: secrets.runner)
    }

    @Test("a cf site's first publish creates its resources with cf, by name and id, in the resolved account")
    func provisionsWithCf() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let executor = FakeExecutor(Self.createdWithCf)
        let secrets = Secrets()
        let context = Self.context(dir, executor: executor)

        #expect(await Self.cfTarget(secrets).prepare(context: context) == nil)
        #expect(executor.steps == Self.freshStepsWithCf)
        #expect(!executor.steps.contains { !$0.hasPrefix("cf ") }, "no wrangler call on a cf site")
        for step in Self.freshStepsWithCf.dropFirst() {
            #expect(executor.environments[step]?["CLOUDFLARE_ACCOUNT_ID"] == "acct-1", "\(step)")
            #expect(executor.environments[step]?["CLOUDFLARE_API_TOKEN"] == "tok", "\(step)")
        }

        let settings = try await SiteConfigStore(configDirectory: context.configDirectory).load()
        #expect(settings.emdashResources == .init(
            d1DatabaseName: "news-cms", d1DatabaseID: "0f2c1d3e-aaaa-bbbb-cccc-1234567890ab",
            mediaBucketName: "news-cms-media", sessionKVNamespaceID: "5a5b5c5d5e5f"))
        let script = try #require(CloudflareConfigFile.read(configDirectory: context.configDirectory))
        #expect(script.contains(#"SESSION: bindings.kv({ id: "5a5b5c5d5e5f" })"#))
        // Nothing is pushed before the build: the key goes with the deploy.
        #expect(secrets.pushed.isEmpty)
    }

    @Test("a cf site keeps declaring the Durable Objects Cloudflare holds, also when that list can't be read the next time (#2081)")
    func keepsHeldDurableObjects() async throws {
        struct Offline: Error {}
        func script(_ source: @escaping CloudflareDeployTarget.DurableObjectClassesSource) async throws -> String? {
            let dir = try Self.tempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let context = Self.context(dir, executor: FakeExecutor(Self.createdWithCf))
            let target = EmDashDeployTarget(
                cloudflareTarget: CloudflareDeployTarget(
                    tokenSource: { "tok" }, accountIDSource: { _ in "acct-1" }, durableObjectClassesSource: source),
                siteName: "news", encryptionKeySource: { _ in "emdash_enc_v1_key" }, secretRunner: Secrets().runner)
            #expect(await target.prepare(context: context) == nil)
            return CloudflareConfigFile.read(configDirectory: context.configDirectory)
        }
        let kept = try #require(try await script { account, worker, token in
            #expect([account, worker, token] == ["acct-1", "news", "tok"])
            return [.init(name: "ActivityPubObject")]
        })
        #expect(kept.contains(#"ActivityPubObject: exports.durableObject({ storage: "sqlite" }),"#))
        #expect(!kept.contains("ACTOR"))
        let none = try #require(try await script { _, _, _ in throw Offline() })
        #expect(!none.contains("exports"))
    }

    @Test("a cf site's encryption key goes with the deploy, on stdin, never on a command line")
    func sendsKeyWithDeploy() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let executor = FakeExecutor(Self.createdWithCf)
        let context = Self.context(dir, executor: executor)
        let target = Self.cfTarget(Secrets(), key: #"emdash_enc_v1_k"ey"#)

        #expect(await target.prepare(context: context) == nil)
        _ = await target.publish(context: context)
        let environment = try #require(executor.environments["wrangler"])
        let json = try #require(environment[WranglerInvocation.deploySecretsEnvironmentKey])
        let sent = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String]
        #expect(sent == ["EMDASH_ENCRYPTION_KEY": #"emdash_enc_v1_k"ey"#])
        #expect(!executor.steps.contains { $0.contains("emdash_enc_v1") })
    }

    @Test("a cf site whose Worker already holds the key sends no secrets with the deploy")
    func cfKeepsWorkersKey() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var outputs = Self.createdWithCf
        outputs["cf workers secrets list --worker news"] = .init(
            exitCode: 0, output: #"[{"name":"EMDASH_ENCRYPTION_KEY","type":"secret_text"}]"#)
        let executor = FakeExecutor(outputs)
        let context = Self.context(dir, executor: executor)
        let target = EmDashDeployTarget(
            cloudflareTarget: CloudflareDeployTarget(tokenSource: { "tok" }), siteName: "news",
            encryptionKeySource: { _ in
                Issue.record("a key must not be read or made when the Worker already has one")
                return "new-key"
            },
            secretRunner: Secrets().runner)

        #expect(await target.prepare(context: context) == nil)
        _ = await target.publish(context: context)
        #expect(executor.environments["wrangler"]?[WranglerInvocation.deploySecretsEnvironmentKey] == nil)
        // No account resolved: cf is left to pick the token's only account, or say why it can't.
        #expect(executor.environments["cf d1 list --name news-cms"]?["CLOUDFLARE_ACCOUNT_ID"] == nil)
    }

    @Test("the deploy message says design or code changed, whatever the static files say (#2484)")
    func deployMessageNamesNoPages() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let manifest: AssetManifest = ["/404.html": AssetManifestFile(hash: "404", size: 10)]
        let executor = FakeExecutor([:], manifest: manifest)
        let context = Self.context(dir, executor: executor)
        try await PublishHistoryStore(configDirectory: context.configDirectory).append(
            PublishHistoryEntry(
                versionID: "v1", deploymentID: "d1", publishedAt: Date(timeIntervalSince1970: 0), origin: .manual),
            manifest: manifest)
        let target = EmDashDeployTarget(
            cloudflareTarget: CloudflareDeployTarget(
                tokenSource: { "tok" },
                publishHistoryRecorder: PublishHistoryRecorder(
                    latestDeployment: { _, _, _ in nil }, sessionNeedsFiles: { _, _, _, _ in false }, sleep: { _ in })),
            siteName: "news", encryptionKeySource: { _ in "key" }, secretRunner: Secrets().runner)

        _ = await target.publish(context: context)
        #expect(executor.environments["wrangler"]?[DeployVersionMessage.environmentKey] == "Design or code changed")
    }

    @Test("cf lists namespaces a page at a time, so the lookup reads on until a short page")
    func pagesThroughNamespaces() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let full = "[" + (1...100).map { #"{"id":"other\#($0)","title":"site-\#($0)"}"# }.joined(separator: ",") + "]"
        var outputs = Self.createdWithCf
        outputs["cf kv namespaces list --per-page 100 --page 1"] = .init(exitCode: 0, output: full)
        outputs["cf kv namespaces list --per-page 100 --page 2"] = .init(
            exitCode: 0, output: #"[{"id":"kv-existing","title":"news-cms-session"}]"#)
        let executor = FakeExecutor(outputs)
        let context = Self.context(dir, executor: executor)

        #expect(await Self.cfTarget(Secrets()).prepare(context: context) == nil)
        #expect(!executor.steps.contains("cf kv namespaces create --title news-cms-session"))
        #expect(!executor.steps.contains("cf kv namespaces list --per-page 100 --page 3"))
        let resources = try await SiteConfigStore(configDirectory: context.configDirectory).load().emdashResources
        #expect(resources?.sessionKVNamespaceID == "kv-existing")
    }

    @Test("a cf list that isn't a JSON array stops the publish instead of creating a duplicate", arguments: [
        "cf d1 list --name news-cms", "cf kv namespaces list --per-page 100 --page 1",
    ])
    func unreadableCfListStops(step: String) async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var outputs = Self.createdWithCf
        outputs[step] = .init(exitCode: 0, output: #"{"unexpected":true}"#)
        let executor = FakeExecutor(outputs)
        let failure = await Self.cfTarget(Secrets()).prepare(context: Self.context(dir, executor: executor))
        guard case .some(.failed(let reason, _)) = failure else {
            Issue.record("expected a failure, got \(String(describing: failure))")
            return
        }
        #expect(reason.hasPrefix("couldn't read cf's list of "))
        #expect(reason.hasSuffix(#"{"unexpected":true}"#))
        let create = step.hasPrefix("cf d1") ? "cf d1 create --name news-cms" : "cf kv namespaces create --title news-cms-session"
        #expect(!executor.steps.contains(create))
    }

    @Test("a cf that can't run stops the publish before anything is created")
    func cfThatCantRunStops() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var outputs = Self.createdWithCf
        outputs["cf --version"] = .init(exitCode: 127, output: "node: not found")
        let executor = FakeExecutor(outputs)
        let failure = await Self.cfTarget(Secrets()).prepare(context: Self.context(dir, executor: executor))
        #expect(failure == .failed(reason: "node: not found", exitCode: 127))
        #expect(executor.steps == ["cf --version"])

        #expect(EmDashDeployTarget.isWorkerNotFound("[10007] This Worker does not exist on your account."))
        #expect(!EmDashDeployTarget.isWorkerNotFound("[10000] Authentication error"))
        #expect(EmDashDeployTarget.deploySecretsJSON([:]) == nil)
    }

    @Test("when the account can't be looked up, cf runs without one, and an account error from cf gets a hint the owner can act on")
    func unresolvedAccountHint() async throws {
        let accountError = "More than one account available but unable to select one in non-interactive mode."
        func publish(accountID: String?, d1ListOutput: String) async throws -> (DeployCommand.Result?, FakeExecutor) {
            let dir = try Self.tempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            var outputs = Self.createdWithCf
            outputs["cf d1 list --name news-cms"] = .init(exitCode: 1, output: d1ListOutput)
            let executor = FakeExecutor(outputs)
            let target = EmDashDeployTarget(
                cloudflareTarget: CloudflareDeployTarget(tokenSource: { "tok" }, accountIDSource: { _ in accountID }),
                siteName: "news", encryptionKeySource: { _ in "emdash_enc_v1_key" }, secretRunner: Secrets().runner)
            return (await target.prepare(context: Self.context(dir, executor: executor)), executor)
        }

        let (unresolved, executor) = try await publish(accountID: nil, d1ListOutput: accountError)
        #expect(unresolved == .failed(reason: accountError + "\n\n" + EmDashDeployTarget.accountHint, exitCode: 1))
        #expect(executor.environments["cf d1 list --name news-cms"]?["CLOUDFLARE_ACCOUNT_ID"] == nil)

        // A failure that isn't about the account keeps cf's own reason only.
        let (otherFailure, _) = try await publish(accountID: nil, d1ListOutput: "[10000] Authentication error")
        #expect(otherFailure == .failed(reason: "[10000] Authentication error", exitCode: 1))

        // With the account known, cf's reason is passed on as it is.
        let (resolved, _) = try await publish(accountID: "acct-1", d1ListOutput: accountError)
        #expect(resolved == .failed(reason: accountError, exitCode: 1))
    }

    @Test("a failed step stops the publish and keeps what was already created")
    func failureKeepsProgress() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var outputs = Self.created
        outputs["r2 bucket create news-cms-media"] = .init(exitCode: 1, output: "R2 isn't enabled on this account")
        let secrets = Secrets()
        let context = Self.context(dir, executor: FakeExecutor(outputs))

        let failure = await Self.target(secrets).prepare(context: context)
        #expect(failure == .failed(reason: "R2 isn't enabled on this account", exitCode: 1))
        let settings = try await SiteConfigStore(configDirectory: context.configDirectory).load()
        #expect(settings.emdashResources?.d1DatabaseID == "0f2c1d3e-aaaa-bbbb-cccc-1234567890ab")
        #expect(settings.emdashResources?.mediaBucketName == nil)
        #expect(WranglerConfigFile.read(configDirectory: context.configDirectory) == nil)
        #expect(CloudflareConfigFile.read(configDirectory: context.configDirectory) == nil)
        #expect(secrets.pushed.isEmpty)
    }

    @Test("a cloudflare.config.ts that can't be written doesn't stop the publish, and no old copy is left behind (#2081)")
    func cloudflareConfigFailureIsLogged() throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try CloudflareConfigFile.write("// an older Worker\n", configDirectory: dir)
        struct Refused: Error {}
        let reason = EmDashDeployTarget.writeCloudflareConfig(configDirectory: dir, render: { throw Refused() })
        #expect(reason?.hasPrefix("couldn't write cloudflare.config.ts") == true)
        #expect(CloudflareConfigFile.read(configDirectory: dir) == nil)
        #expect(EmDashDeployTarget.writeCloudflareConfig(configDirectory: dir, render: { "// the Worker\n" }) == nil)
        #expect(CloudflareConfigFile.read(configDirectory: dir) == "// the Worker\n")
    }

    @Test("an id that isn't a plain identifier is refused, not saved")
    func refusesOddID() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var outputs = Self.created
        outputs["d1 create news-cms"] = .init(exitCode: 0, output: #"database_id = "abc\"\n[vars]""#)
        let context = Self.context(dir, executor: FakeExecutor(outputs))
        let failure = await Self.target(Secrets()).prepare(context: context)
        #expect(failure == .failed(reason: "wrangler created D1 database news-cms but no database id was found", exitCode: 0))
        #expect(try await SiteConfigStore(configDirectory: context.configDirectory).load().emdashResources == nil)
    }

    @Test("the Worker config binds EmDash's database, media and sessions, and refuses anything but plain identifiers")
    func workerConfig() throws {
        let resources = EmDashWorkerConfig.Resources(
            d1DatabaseName: "news-cms", d1DatabaseID: "db1", mediaBucketName: "news-cms-media", sessionKVNamespaceID: "kv1")
        let toml = try EmDashWorkerConfig.toml(workerName: "news", resources: resources)
        #expect(toml.contains("[cache]\nenabled = false"))
        #expect(try EmDashWorkerConfig.toml(workerName: "news", resources: resources, cache: true).contains("[cache]\nenabled = true"))
        for line in [
            #"name = "news""#, #"compatibility_flags = ["nodejs_compat"]"#, #"crons = ["* * * * *"]"#,
            #"binding = "DB""#, #"binding = "MEDIA""#, #"binding = "SESSION""#, #"id = "kv1""#,
        ] {
            #expect(toml.contains(line), "\(line)")
        }
        #expect(throws: EmDashWorkerConfig.ConfigError.incomplete) {
            try EmDashWorkerConfig.toml(workerName: "news", resources: .init(d1DatabaseName: "news-cms"))
        }
        var odd = resources
        odd.sessionKVNamespaceID = "kv1\"\n[vars]"
        #expect(throws: EmDashWorkerConfig.ConfigError.invalidValue("kv1\"\n[vars]")) {
            try EmDashWorkerConfig.toml(workerName: "news", resources: odd)
        }
    }

    @Test("the Worker caches only when the owner said the account is on the Workers Paid plan")
    func cacheFollowsTheOwnersAnswer() async throws {
        for (answer, enabled) in [(true, true), (false, false)] {
            let dir = try Self.tempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let context = Self.context(dir, executor: FakeExecutor(Self.created))
            try await EmDashDeployTarget.recordWorkersPlan(paid: answer, configDirectory: context.configDirectory)
            #expect(await Self.target(Secrets()).prepare(context: context) == nil)
            let toml = try #require(WranglerConfigFile.read(configDirectory: context.configDirectory))
            #expect(toml.contains("[cache]\nenabled = \(enabled)"), "answer \(answer)")
        }
    }

    @Test("Publish Site asks about the Workers plan once, and only for an EmDash site")
    func asksOnceForEmDash() async throws {
        let root = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (emdash, _) = try AnglesitePackage.createSkeleton(
            at: root.appendingPathComponent("News.anglesite"), displayName: "News", kind: .emdash)
        let (anglesite, _) = try AnglesitePackage.createSkeleton(
            at: root.appendingPathComponent("Blog.anglesite"), displayName: "Blog")
        #expect(EmDashDeployTarget.needsWorkersPlanAnswer(sourceDirectory: emdash.sourceURL, configDirectory: emdash.configURL))
        #expect(!EmDashDeployTarget.needsWorkersPlanAnswer(sourceDirectory: anglesite.sourceURL, configDirectory: anglesite.configURL))

        // Publish Site doesn't ask again after either answer: "Free Plan" is recorded too.
        try await EmDashDeployTarget.recordWorkersPlan(paid: false, configDirectory: emdash.configURL)
        #expect(!EmDashDeployTarget.needsWorkersPlanAnswer(sourceDirectory: emdash.sourceURL, configDirectory: emdash.configURL))
        #expect(try await SiteConfigStore(configDirectory: emdash.configURL).load().emdashWorkersPaidPlan == false)
    }

    @Test("the Website inspector shows the Workers plan only for an EmDash site, and changes the answer")
    func inspectorSetting() async throws {
        let root = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (emdash, _) = try AnglesitePackage.createSkeleton(
            at: root.appendingPathComponent("News.anglesite"), displayName: "News", kind: .emdash)
        let (anglesite, _) = try AnglesitePackage.createSkeleton(
            at: root.appendingPathComponent("Blog.anglesite"), displayName: "Blog")
        #expect(EmDashDeployTarget.workersPaidPlanSetting(sourceDirectory: anglesite.sourceURL, configDirectory: anglesite.configURL) == nil)
        // Unanswered reads as off, like the cache it leaves off.
        #expect(EmDashDeployTarget.workersPaidPlanSetting(sourceDirectory: emdash.sourceURL, configDirectory: emdash.configURL) == false)

        for paid in [true, false] {
            try await EmDashDeployTarget.recordWorkersPlan(paid: paid, configDirectory: emdash.configURL)
            #expect(EmDashDeployTarget.workersPaidPlanSetting(sourceDirectory: emdash.sourceURL, configDirectory: emdash.configURL) == paid)
            #expect(!EmDashDeployTarget.needsWorkersPlanAnswer(sourceDirectory: emdash.sourceURL, configDirectory: emdash.configURL))
        }
    }

    @Test("resource names fit Cloudflare's limits for the longest Worker name Anglesite allows")
    func namesFit() {
        let longest = String(repeating: "a", count: 52)
        #expect(WorkerSiteName.isValidR2BucketName(EmDashWorkerConfig.mediaBucketName(siteName: longest)))
        #expect(EmDashWorkerConfig.databaseName(siteName: longest).count <= 63)
    }

    @Test("the encryption key is EmDash's format, generated once and then reused")
    func encryptionKey() throws {
        let key = EmDashWorkerConfig.generateEncryptionKey()
        #expect(key.hasPrefix("emdash_enc_v1_"))
        let body = key.dropFirst("emdash_enc_v1_".count)
        #expect(body.count == 43)
        #expect(body.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        #expect(EmDashWorkerConfig.generateEncryptionKey() != key)

        let store = MemorySecretStore()
        let first = try EmDashWorkerConfig.encryptionKey(siteID: "news", secretStore: store)
        #expect(try EmDashWorkerConfig.encryptionKey(siteID: "news", secretStore: store) == first)
        #expect(try EmDashWorkerConfig.encryptionKey(siteID: "other", secretStore: store) != first)
    }

    @Test("Open EmDash goes to the admin on the published https address")
    func adminURL() {
        #expect(EmDashDeployTarget.adminURL(siteURL: URL(string: "https://news.example.workers.dev")!)?.absoluteString
            == "https://news.example.workers.dev/_emdash/admin")
        #expect(EmDashDeployTarget.adminURL(siteURL: URL(string: "https://news.example/articles/?x=1")!)?.absoluteString
            == "https://news.example/_emdash/admin")
        #expect(EmDashDeployTarget.adminURL(siteURL: URL(string: "http://news.example")!) == nil)
    }

    @Test("the deploy takes an EmDash site through the EmDash target, and refuses the wrong pairing")
    func deployPairsKindAndTarget() async throws {
        let root = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (emdash, _) = try AnglesitePackage.createSkeleton(
            at: root.appendingPathComponent("News.anglesite"), displayName: "News", kind: .emdash)
        let (anglesite, _) = try AnglesitePackage.createSkeleton(
            at: root.appendingPathComponent("Blog.anglesite"), displayName: "Blog")
        let emdashTarget = EmDashDeployTarget(
            cloudflareTarget: CloudflareDeployTarget(tokenSource: { nil }), siteName: "news",
            encryptionKeySource: { _ in "k" }, secretRunner: Secrets().runner)
        let command = DeployCommand(target: emdashTarget, templateDirectory: { nil })

        let refused = await command.deploy(siteID: "blog", siteDirectory: anglesite.sourceURL, configDirectory: anglesite.configURL)
        #expect(refused == .failed(reason: SiteEditingSurfaces.serverRenderedDeployUnavailableReason, exitCode: nil))

        // Past the kind check: it stops at the missing Cloudflare token instead.
        let emdashResult = await command.deploy(siteID: "news", siteDirectory: emdash.sourceURL, configDirectory: emdash.configURL)
        #expect(emdashResult != .failed(reason: SiteEditingSurfaces.staticDeployUnavailableReason, exitCode: nil))
        #expect(emdashResult != .failed(reason: SiteEditingSurfaces.serverRenderedDeployUnavailableReason, exitCode: nil))

        #expect(SiteEditingSurfaces.publishRefusal(sourceDirectory: emdash.sourceURL) == nil)
        #expect(SiteEditingSurfaces.publishRefusal(sourceDirectory: anglesite.sourceURL) == nil)
        try FileManager.default.removeItem(at: anglesite.infoPlistURL)
        #expect(SiteEditingSurfaces.publishRefusal(sourceDirectory: anglesite.sourceURL) == SiteEditingSurfaces.siteKindUnconfirmedReason)
    }
}
