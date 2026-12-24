import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("The secrets for signing in to a site (#2707)")
struct OwnerSignInTests {
    private typealias FakeExecutor = EmDashDeployTargetTests.FakeExecutor
    private typealias Secrets = EmDashDeployTargetTests.Secrets

    private static let names = [OwnerSignIn.signingKeyName, OwnerSignIn.passwordName]
    private static let noWorker = DeployStepResult(exitCode: 1, output: "Worker \"news\" not found.")

    private static func holding(_ names: [String]) -> DeployStepResult {
        .init(exitCode: 0, output: "[" + names.map { #"{"name":"\#($0)","type":"secret_text"}"# }.joined(separator: ",") + "]")
    }

    /// Provisions a site that has only IndieAuth on, whose Worker answers `secret list` with `listed`.
    private static func provision(
        listed: DeployStepResult, store: any SecretStore, tool: SocialWorkerProvisionTarget.Tool = .wrangler
    ) async throws -> (
        failure: DeployCommand.Result?, sent: [String: String], target: SocialWorkerProvisionTarget, executor: FakeExecutor
    ) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sign-in-\(UUID().uuidString)")
        let source = directory.appendingPathComponent("Source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = Secrets()
        let executor = FakeExecutor(["secret list --format json": listed, "cf workers secrets list --worker news": listed])
        let target = SocialWorkerProvisionTarget(
            cloudflareTarget: CloudflareDeployTarget(tokenSource: { "tok" }), siteName: "news",
            workers: [WorkerDescriptor(
                id: WorkerComposition.indieauthWorkerID, displayName: "IndieAuth", description: "", group: "identity",
                binding: .settingsActivated, resources: .init(needsD1: true, needsKV: false, needsR2: false))],
            knownResources: .init(d1DatabaseID: "db", kvNamespaceID: "kv"),
            keyPairSource: { _ in .init(privateKeyPem: "private", publicKeyPem: "public", publishToken: "publish") },
            solidOidcSigningKeySource: { _ in "jwk" }, webdavPepperSource: { _ in "pepper" },
            signInSecretStore: store, secretRunner: secrets.runner, accountIDSource: { _ in nil })
        let failure = await target.provision(
            context: DeployTargetContext(
                siteID: "s", siteDirectory: source, configDirectory: directory.appendingPathComponent("Config"),
                currentRoutes: [], credential: "tok", baseEnvironment: [:], executor: executor,
                onDomainAttach: nil, onMarkdownForAgents: nil, onProgress: nil),
            tool: tool)
        let sent = Dictionary(secrets.pushed.map { ($0.name, $0.value) }, uniquingKeysWith: { $1 })
        return (failure, sent, target, executor)
    }

    @Test("the first publish makes both, and the owner can read the password")
    func firstPublish() async throws {
        let store = InMemorySecretStore()
        let first = try await Self.provision(listed: Self.noWorker, store: store)
        #expect(first.failure == nil)
        #expect(Set(first.sent.keys) == Set(Self.names))
        let password = try OwnerSignIn.password(siteID: "s", secretStore: store)
        #expect(password?.value == first.sent[OwnerSignIn.passwordName])
        #expect(password?.isPublished == true)
        #expect(Data(base64Encoded: first.sent[OwnerSignIn.signingKeyName] ?? "")?.count == 32)
        // The Worker's name comes from the config, and the endpoints open after the secrets are there.
        #expect(first.executor.steps.suffix(2) == ["secret list --format json", "d1 migrations apply AUTH_DB --remote"])

        // The next publish finds them on the Worker, and leaves them.
        let second = try await Self.provision(listed: Self.holding(Self.names), store: store)
        #expect(second.failure == nil)
        #expect(second.sent.isEmpty)
        #expect(try OwnerSignIn.password(siteID: "s", secretStore: store) == password)
    }

    @Test("a value that is on the Worker already is never replaced, whoever set it", arguments: OwnerSignInTests.names)
    func keepsWhatTheWorkerHas(name: String) async throws {
        // This Mac has none: a second Mac, or secrets that someone set by hand.
        let store = InMemorySecretStore()
        let publish = try await Self.provision(listed: Self.holding([name]), store: store)
        #expect(publish.failure == nil)
        #expect(Array(publish.sent.keys) == Self.names.filter { $0 != name })
        let password = try OwnerSignIn.password(siteID: "s", secretStore: store)
        #expect(password?.value == publish.sent[OwnerSignIn.passwordName])
    }

    @Test("a password that the owner made goes to the site at the next publish, once, and the signing key stays")
    func newPassword() async throws {
        let store = InMemorySecretStore()
        _ = try await Self.provision(listed: Self.noWorker, store: store)
        let made = try OwnerSignIn.makeNewPassword(siteID: "s", secretStore: store)
        #expect(!made.isPublished)
        #expect(try OwnerSignIn.password(siteID: "s", secretStore: store) == made)

        #expect(try await Self.provision(listed: Self.holding(Self.names), store: store).sent
            == [OwnerSignIn.passwordName: made.value])
        #expect(try OwnerSignIn.password(siteID: "s", secretStore: store) == .init(value: made.value, isPublished: true))
        #expect(try await Self.provision(listed: Self.holding(Self.names), store: store).sent.isEmpty)
    }

    @Test("a password made during a publish still waits for the next one")
    func newPasswordDuringPublish() throws {
        let store = InMemorySecretStore()
        let sent = try OwnerSignIn.makeNewPassword(siteID: "s", secretStore: store)
        let newer = try OwnerSignIn.makeNewPassword(siteID: "s", secretStore: store)
        try OwnerSignIn.didSend(password: sent.value, siteID: "s", secretStore: store)
        #expect(try OwnerSignIn.password(siteID: "s", secretStore: store) == newer)
    }

    @Test("a list that can't be read stops the publish, and nothing is sent", arguments: [
        DeployStepResult(exitCode: 1, output: "Authentication error [code: 10000]"),
        DeployStepResult(exitCode: 0, output: "not a list"),
    ])
    func unreadableList(listed: DeployStepResult) async throws {
        let publish = try await Self.provision(listed: listed, store: InMemorySecretStore())
        guard case .failed(let reason, _)? = publish.failure else { Issue.record("expected a failure"); return }
        #expect(reason.contains(listed.output))
        #expect(publish.sent.isEmpty)
    }

    @Test("a locked keychain stops only a publish that needs a value from it")
    func lockedStore() async throws {
        struct Locked: SecretStore {
            struct Refused: Error {}
            func read(account: String) throws -> String? { throw Refused() }
            func write(_ value: String, account: String) throws { throw Refused() }
            func delete(account: String) throws { throw Refused() }
        }
        #expect(try await Self.provision(listed: Self.holding(Self.names), store: Locked()).failure == nil)
        // The site keeps its password, and the log says why a new one didn't go.
        #expect(await LogCenter.shared.snapshot().contains {
            $0.source == "worker-provision:s" && $0.text.contains("site owner password") && $0.text.contains("Refused")
        })
        let publish = try await Self.provision(listed: Self.noWorker, store: Locked())
        #expect(publish.failure != nil)
        #expect(publish.sent.isEmpty)
    }

    @Test("with cf, the password counts as published only after the deploy that carries it")
    func cfSendsWithTheDeploy() async throws {
        let store = InMemorySecretStore()
        let publish = try await Self.provision(listed: Self.noWorker, store: store, tool: .cf(accountID: nil))
        #expect(publish.failure == nil)
        #expect(publish.sent.isEmpty)
        let carried = await publish.target.deploySecrets
        #expect(Set(carried.keys) == Set(Self.names))
        let password = try #require(carried[OwnerSignIn.passwordName])
        #expect(try OwnerSignIn.password(siteID: "s", secretStore: store) == .init(value: password, isPublished: false))

        await publish.target.didDeploySecrets(siteID: "s")
        #expect(try OwnerSignIn.password(siteID: "s", secretStore: store) == .init(value: password, isPublished: true))
    }

    @Test("a password is easy to type and different each time")
    func generatedPassword() {
        let passwords = (0..<50).map { _ in OwnerSignIn.generatePassword() }
        #expect(Set(passwords).count == 50)
        for password in passwords {
            #expect(password.wholeMatch(of: #/[a-hjkmnp-z2-9]{5}(-[a-hjkmnp-z2-9]{5}){3}/#) != nil, "\(password)")
        }
    }

    @Test("the secrets are the ones that the template's Worker reads")
    func workerReadsThem() throws {
        let schema = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Template/.env.schema")
        let lines = try String(contentsOf: schema, encoding: .utf8).split(separator: "\n")
        for name in Self.names { #expect(lines.contains("\(name)=")) }
    }
}
