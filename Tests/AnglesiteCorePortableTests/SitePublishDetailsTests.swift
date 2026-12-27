// What a site's own settings add to a publish, and the handle change that needs the owner's answer.
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("A site's own settings in a publish (#2606)")
struct SitePublishDetailsTests {
    /// Publishes a site with these settings through the `details` overload, and returns the
    /// configuration that the publish wrote.
    private static func publishedConfig(
        siteConfig: String, settings: SiteSettings, workers: [String], domain: DomainConfig? = nil
    ) async throws -> String {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("publish-details-\(UUID().uuidString)")
        let source = directory.appendingPathComponent("Source"), config = directory.appendingPathComponent("Config")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try siteConfig.write(to: source.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        if let domain { try DomainConfigStore(sourceDirectory: source).save(domain) }
        // Linux can't make the key, so this Mac has one from an earlier publish.
        let store = InMemorySecretStore()
        try store.write("push-key", account: SecretAccounts.webPushKey(siteID: "s"))
        let command = SocialWorkerProvisionCommand(
            tokenSource: { "tok" },
            executor: EmDashDeployTargetTests.FakeExecutor([
                "cf workers secrets list --worker news": .init(exitCode: 0, output: "[]"),
                "preflight": .init(exitCode: 0, output: #"{"version":1,"ok":true,"failures":[],"warnings":[]}"#),
                "deploy": .init(exitCode: 0, output: "Published news (0.1 sec)\n  https://news.example.workers.dev"),
            ]),
            keyPairSource: { _ in .init(privateKeyPem: "private", publicKeyPem: "public", publishToken: "publish") },
            signInSecretStore: store, workerScriptNamesSource: { _ in [] }, accountIDSource: { _ in "acct" })
        let result = await command.provision(
            siteID: "s", siteDirectory: source, configDirectory: config, siteName: "news",
            workers: workers.map {
                WorkerDescriptor(
                    id: $0, displayName: $0, description: "", group: "social", binding: .settingsActivated,
                    resources: .init(needsD1: true, needsKV: true, needsR2: false))
            },
            routeClaims: [], knownResources: settings.provisionedWorkerResources ?? .init(),
            details: SitePublishDetails(settings: settings, siteDirectory: source),
            wellKnownDynamicClaims: [], issuesEnabled: false, issuesProof: nil)
        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return ""
        }
        return try #require(CloudflareConfigFile.read(configDirectory: config))
    }

    @Test("a publish sends the site's Fediverse, address and inbox settings")
    func perSiteSettings() async throws {
        let script = try await Self.publishedConfig(
            siteConfig: """
                SITE_URL=https://cafe.example
                AP_USERNAME=alice
                AP_ICON=/images/alice.jpg
                AP_ACTOR_SLUG=amy
                AP_SHARED_INBOX=true
                INDIEAUTH_BEARER_TOKENS_SINCE=2026-12-23T23:45:00Z
                AP_PUBLISHED=2020-10-21T00:00:00Z

                """,
            settings: SiteSettings(
                displayName: "Alice's Cafe",
                provisionedWorkerResources: .init(
                    d1DatabaseID: "d1-id", kvNamespaceID: "kv-id", r2BucketName: "cafe-media", queueName: "cafe-webmention",
                    inboxKVNamespaceID: "inbox-kv-id", inboxAccountID: "account-id"),
                inboxCaptureEnabled: true),
            workers: ["activitypub", "webmention", "micropub"],
            domain: DomainConfig(email: .init(inboxForwardAddress: "alice@cafe.example")))

        #expect(script.contains(#"AP_USERNAME: bindings.text("alice")"#))
        #expect(script.contains(#"AP_DISPLAY_NAME: bindings.text("Alice's Cafe")"#))
        #expect(script.contains(#"AP_ICON: bindings.text("/images/alice.jpg")"#))
        #expect(script.contains(#"AP_ACTOR_SLUG: bindings.text("amy")"#))
        #expect(script.contains(#"AP_SHARED_INBOX: bindings.text("true")"#))
        #expect(script.contains(#"INDIEAUTH_BEARER_TOKENS_SINCE: bindings.text("2026-12-23T23:45:00Z")"#))
        #expect(script.contains(#"AP_PUBLISHED: bindings.text("2020-10-21T00:00:00Z")"#))
        #expect(script.contains(#"SITE_URL: bindings.text("https://cafe.example")"#))
        #expect(script.contains("inbox-kv-id"))
        #expect(script.contains(#"INBOX_FORWARD_EMAIL: bindings.text("alice@cafe.example")"#))
    }

    @Test("a hosted community is a Group with its moderators")
    func hostedCommunity() async throws {
        let script = try await Self.publishedConfig(
            siteConfig: SiteConfigFile.upsert([
                ("SITE_TYPE", SiteType.community.rawValue),
                (MovedFromAccounts.configKey, "https://old.example/users/club"),
            ], into: ""),
            settings: SiteSettings(
                provisionedWorkerResources: .init(d1DatabaseID: "d1-id", kvNamespaceID: "kv-id"),
                moderators: ["https://mastodon.social/users/mod"]),
            workers: ["activitypub"])

        #expect(script.contains(#"AP_ACTOR_TYPE: bindings.text("Group")"#))
        #expect(script.contains(#"AP_MODERATORS: bindings.text("https://mastodon.social/users/mod")"#))
        #expect(script.contains(#"AP_ALSO_KNOWN_AS: bindings.text("https://old.example/users/club")"#))
    }

    @Test("a handle change that would disconnect followers waits for the owner's answer")
    func handleChange() async throws {
        let site = try writeSiteTree(prefix: "handle-change", ["Source/.site-config": "AP_USERNAME=bob\n"])
        defer { try? FileManager.default.removeItem(at: site) }
        let source = site.appendingPathComponent("Source"), config = site.appendingPathComponent("Config")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        // A synced post means the actor has federated, with no network lookup.
        try ActivityPubOutboxLedger(entries: [
            .init(canonicalURL: "https://cafe.example/hello/", activityID: "a1", syncedAt: Date(timeIntervalSince1970: 0)),
        ]).save(to: config)
        var settings = SiteSettings(lastDeployedAPUsername: "alice")

        let change = await DeployCoordinator.unconfirmedActivityPubHandleRename(
            settings: settings, siteDirectory: source, configDirectory: config)
        #expect(change?.from == "alice")
        #expect(change?.to == "bob")

        settings.activityPubHandleRenameAcknowledged = "bob"
        let confirmed = await DeployCoordinator.unconfirmedActivityPubHandleRename(
            settings: settings, siteDirectory: source, configDirectory: config)
        #expect(confirmed == nil)
    }
}
