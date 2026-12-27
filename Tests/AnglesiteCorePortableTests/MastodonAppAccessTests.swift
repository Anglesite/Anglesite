// What Mastodon apps may do with the site's account, and what a publish sends for them.
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Mastodon apps that post and make changes")
struct MastodonAppAccessTests {
    private struct Unreadable: Error {}

    private static func worker(_ id: String) -> WorkerDescriptor {
        WorkerDescriptor(
            id: id, displayName: id, description: "", group: "social", binding: .settingsActivated,
            resources: .init(needsD1: id == WorkerComposition.indieauthWorkerID, needsKV: false, needsR2: false))
    }

    private static let workers = [
        WorkerComposition.indieauthWorkerID, WorkerComposition.activitypubWorkerID, WorkerComposition.mastodonApiWorkerID,
    ].map(worker)

    /// Publishes a site with `siteConfig`, and returns what the publish wrote and sent.
    /// `held` has the classes of data that Cloudflare keeps for the Worker, `nil` when the list can't
    /// be read, and `secrets` the names of the Worker's secrets.
    private static func publish(
        siteConfig: String, held: [String]? = [], secrets: [String] = [],
        workers: [WorkerDescriptor] = MastodonAppAccessTests.workers, bucket: String? = nil
    ) async throws -> (siteConfig: String, script: String, steps: [String], secrets: [String: String]) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mastodon-apps-\(UUID().uuidString)")
        let source = directory.appendingPathComponent("Source"), config = directory.appendingPathComponent("Config")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configURL = source.appendingPathComponent(".site-config")
        try siteConfig.write(to: configURL, atomically: true, encoding: .utf8)
        // Linux can't make the key, so this Mac has one from an earlier publish.
        let store = InMemorySecretStore()
        try store.write("push-key", account: SecretAccounts.webPushKey(siteID: "s"))
        let list = secrets.map { #"{"name":"\#($0)","type":"secret_text"}"# }.joined(separator: ",")
        let executor = EmDashDeployTargetTests.FakeExecutor([
            "cf workers secrets list --worker news": .init(exitCode: 0, output: "[\(list)]"),
            "preflight": .init(exitCode: 0, output: #"{"version":1,"ok":true,"failures":[],"warnings":[]}"#),
            "deploy": .init(exitCode: 0, output: "Published news (0.1 sec)\n  https://news.example.workers.dev"),
        ])
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "tok" }, executor: executor,
            keyPairSource: { _ in .init(privateKeyPem: "private", publicKeyPem: "public", publishToken: "publish") },
            signInSecretStore: store, workerScriptNamesSource: { _ in [] }, accountIDSource: { _ in "acct" },
            durableObjectClassesSource: { _, _, _ in
                guard let held else { throw Unreadable() }
                return held.map { .init(name: $0) }
            })
        let result = await command.provision(
            siteID: "s", siteDirectory: source, configDirectory: config, siteName: "news", workers: workers,
            routeClaims: [], knownResources: .init(d1DatabaseID: "db", kvNamespaceID: "kv", r2BucketName: bucket),
            details: SitePublishDetails(settings: SiteSettings(), siteDirectory: source),
            wellKnownDynamicClaims: [], issuesEnabled: false, issuesProof: nil)
        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            throw Unreadable()
        }
        let sent = executor.environments["deploy"]?[CloudflareInvocation.deploySecretsEnvironmentKey] ?? "{}"
        return (
            try String(contentsOf: configURL, encoding: .utf8),
            try #require(CloudflareConfigFile.read(configDirectory: config)), executor.steps,
            try JSONDecoder().decode([String: String].self, from: Data(sent.utf8)))
    }

    @Test("the setting is a time, and another one each time it is turned on")
    func setting() {
        let file = "SITE_URL=https://example.com\n"
        let first = Date(timeIntervalSince1970: 1_767_225_600)
        #expect(MastodonAppAccess.writesSince(in: file) == nil)
        #expect(MastodonAppAccess.writesSince(in: file + "MASTODON_API_WRITES_SINCE=true\n") == nil)
        let on = MastodonAppAccess.setting(true, in: file, now: first)
        #expect(on == file + "MASTODON_API_WRITES_SINCE=2026-01-01T00:00:00Z\n")
        #expect(MastodonAppAccess.writesSince(in: on) == "2026-01-01T00:00:00Z")
        #expect(MastodonAppAccess.setting(true, in: on) == on)
        #expect(MastodonAppAccess.setting(false, in: on) == file)
        #expect(MastodonAppAccess.setting(true, in: file, now: first + 60) != on)
    }

    @Test("with changes on, a publish tells the Worker and gives it a place for pictures")
    func writes() async throws {
        let on = try await Self.publish(siteConfig: "MASTODON_API_WRITES_SINCE=2026-12-23T23:45:00Z\n")
        #expect(on.script.contains(#"MASTODON_API_WRITES_SINCE: bindings.text("2026-12-23T23:45:00Z")"#))
        #expect(on.script.contains(#"MEDIA: bindings.r2("#))
        #expect(on.steps.contains("cf r2 buckets create --name news-media"))

        let off = try await Self.publish(siteConfig: "")
        #expect(!off.script.contains("MASTODON_API_WRITES_SINCE"))
        #expect(!off.script.contains("MEDIA: "))
        #expect(!off.steps.contains { $0.contains("r2 buckets create") })
    }

    @Test("the pictures stay after changes are off, and nothing of it is there without the Mastodon API")
    func writesOffAgain() async throws {
        let off = try await Self.publish(siteConfig: "", bucket: "news-media")
        #expect(off.script.contains(#"MEDIA: bindings.r2("#))

        let without = try await Self.publish(
            siteConfig: "MASTODON_API_WRITES_SINCE=2026-12-23T23:45:00Z\n",
            workers: Self.workers.filter { $0.id != WorkerComposition.mastodonApiWorkerID }, bucket: "news-media")
        #expect(!without.script.contains("MASTODON_API"))
        #expect(!without.script.contains("MEDIA: "))
        #expect(without.secrets["WEB_PUSH_KEY"] == nil)
    }

    @Test("the Worker gets a key for notifications once, and keeps the one that it has")
    func pushKey() async throws {
        #expect(try await Self.publish(siteConfig: "").secrets["WEB_PUSH_KEY"] == "push-key")
        #expect(try await Self.publish(siteConfig: "", secrets: ["WEB_PUSH_KEY"]).secrets["WEB_PUSH_KEY"] == nil)
    }

    @Test("the publish that makes the account writes its join date, and the next ones keep it")
    func joinDate() async throws {
        let first = try await Self.publish(siteConfig: "SITE_URL=https://news.example\n")
        let date = try #require(SiteConfigFile.value(forKey: "AP_PUBLISHED", in: first.siteConfig))
        let made = try #require(ISO8601Timestamp.date(from: date))
        #expect(abs(made.timeIntervalSinceNow) < 600)
        #expect(first.script.contains(#"AP_PUBLISHED: bindings.text("\#(date)")"#))

        let next = try await Self.publish(siteConfig: "AP_PUBLISHED=2020-10-21T00:00:00Z\n", held: ["ActivityPubObject"])
        #expect(next.script.contains(#"AP_PUBLISHED: bindings.text("2020-10-21T00:00:00Z")"#))
        #expect(SiteConfigFile.value(forKey: "AP_PUBLISHED", in: next.siteConfig) == "2020-10-21T00:00:00Z")
    }

    @Test("an account that is older, or that may be, gets no date", arguments: [
        ("", ["ActivityPubObject"]), ("", nil), ("AP_ACTOR_SLUG=alice\n", []),
    ] as [(String, [String]?)])
    func olderAccount(siteConfig: String, held: [String]?) async throws {
        let publish = try await Self.publish(siteConfig: siteConfig, held: held)
        #expect(!publish.siteConfig.contains("AP_PUBLISHED"))
        #expect(!publish.script.contains("AP_PUBLISHED"))
    }

    @Test("the names are the ones that the template's Worker reads")
    func workerReadsThem() throws {
        let schema = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Template/.env.schema")
        let lines = try String(contentsOf: schema, encoding: .utf8).split(separator: "\n")
        for name in [MastodonAppAccess.configKey, MastodonAppAccess.pushKeyName, ActivityPubActor.publishedKey] {
            #expect(lines.contains("\(name)="))
        }
    }
}
