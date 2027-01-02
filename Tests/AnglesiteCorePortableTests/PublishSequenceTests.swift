// The one publish sequence: what stops it, what it saves, and what it sends out afterward.
import AnglesiteTestSupport
import Foundation
import Synchronization
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AnglesiteCore

@Suite("The publish sequence")
struct PublishSequenceTests {
    struct Offline: Error {}

    /// A site on disk, and everything a publish of it would reach outside this process.
    struct Fixture {
        let directory: URL
        let executor: EmDashDeployTargetTests.FakeExecutor
        /// The addresses that the hub was told about.
        let pinged = Requests()
        let secrets = InMemorySecretStore()
        let log = LogCenter()
        var workers: [WorkerDescriptor]

        var source: URL { directory.appendingPathComponent("Source") }
        var config: URL { directory.appendingPathComponent("Config") }
        var settings: SiteConfigStore { SiteConfigStore(configDirectory: config) }

        init(
            siteConfig: String = "", settings: SiteSettings, workers: [WorkerDescriptor],
            outputs: [String: DeployStepResult] = [:]
        ) async throws {
            directory = try writeSiteTree(prefix: "publish-sequence", ["Source/.site-config": siteConfig])
            executor = EmDashDeployTargetTests.FakeExecutor([
                "cf workers secrets list --worker news": .init(exitCode: 0, output: "[]"),
                "cf d1 create --name news-social": .init(exitCode: 0, output: #"{"uuid":"d1-id"}"#),
                "preflight": .init(exitCode: 0, output: #"{"version":1,"ok":true,"failures":[],"warnings":[]}"#),
                "deploy": .init(exitCode: 0, output: "Published news (0.1 sec)\n  https://news.example.workers.dev"),
            ].merging(outputs) { $1 })
            self.workers = workers
            // Linux can't make the key, so this Mac has one from an earlier publish.
            try secrets.write("push-key", account: SecretAccounts.webPushKey(siteID: "s"))
            try await self.settings.save(settings)
        }

        var sequence: PublishSequence {
            let workers = workers, pinged = pinged
            return PublishSequence(
                webmentions: WebmentionSendCommand(transport: { _ in throw Offline() }),
                standardSite: StandardSitePublishCommand(
                    credentials: { _, _ in .init() }, transport: { _ in throw Offline() },
                    articleTransport: { _ in throw Offline() }),
                standardSiteGraph: StandardSiteGraphPublishCommand(
                    credentials: { _, _ in .init() }, transport: { _ in throw Offline() }),
                posse: POSSESyndicationCommand(credentials: { _, _ in .init() }, transport: { _ in throw Offline() }),
                websubPing: WebSubPublishPing { request in
                    pinged.add(request.httpMethod == "POST" ? request.url?.absoluteString : nil)
                    return (Data(), HTTPURLResponse(url: request.url!, statusCode: 202, httpVersion: nil, headerFields: nil)!)
                },
                outboxBackfill: ActivityPubOutboxBackfill { _ in throw Offline() },
                secrets: secrets, contentGraph: SiteContentGraph(), workerCatalog: { workers },
                conformance: { .init(packages: [:]) }, logCenter: log)
        }

        /// - Parameters:
        ///   - keys: Makes the site's Fediverse keys.
        ///   - whileRunning: Called after the publish has read the site's settings, and before it uploads.
        func publish(
            name: String = "News", to otherHost: (any DeployTarget)? = nil,
            keys: @escaping SocialWorkerProvisionCommand.KeyPairSource = { _ in
                .init(privateKeyPem: "private", publicKeyPem: "public", publishToken: "token")
            },
            whileRunning: @escaping @Sendable () throws -> Void = {}
        ) async -> PublishSequence.Outcome {
            var sequence = sequence
            sequence.activityPubKeys = keys
            return await sequence.publish(
                .init(id: "s", name: name, sourceDirectory: source, configDirectory: config, ownerIsPresent: false),
                to: otherHost ?? CloudflareDeployTarget(
                    tokenSource: { "tok" },
                    workerScriptNamesSource: { _ in
                        try whileRunning()
                        return []
                    }),
                with: executor)
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }
    }

    final class Requests: Sendable {
        private let urls = Mutex<[String]>([])
        var all: [String] { urls.withLock { $0 } }
        func add(_ url: String?) { if let url { urls.withLock { $0.append(url) } } }
    }

    static func worker(_ id: String, kv: Bool = false, routes: [WorkerRouteClaim]? = nil) -> WorkerDescriptor {
        WorkerDescriptor(
            id: id, displayName: id, description: "", group: "social", binding: .settingsActivated,
            resources: .init(needsD1: true, needsKV: kv, needsR2: false), routes: routes)
    }

    // MARK: What stops a publish before it builds

    @Test("a site on another host stops with a reason that doesn't ask for a Cloudflare sign-in")
    func otherHost() async throws {
        let site = try await Fixture(settings: SiteSettings(), workers: [])
        defer { site.remove() }

        guard case .refused(let reason) = await site.publish(to: GitHubPagesDeployTarget(tokenSource: { "gh" })) else {
            Issue.record("expected the publish to stop")
            return
        }
        #expect(!OwnerPhrasing.operationKind(for: reason).needsCloudflareSignIn)
    }

    @Test("a copy of a website that isn't proven to be the owner's makes nothing in Cloudflare (#1615)")
    func unprovenCopy() async throws {
        let copied = CopiedWebsite(address: URL(string: "https://example.com/")!)
        let site = try await Fixture(
            siteConfig: "CF_PROJECT_NAME=news\n", settings: SiteSettings(activeWorkerIDs: ["guestbook"], copiedWebsite: copied),
            workers: [Self.worker("guestbook")])
        defer { site.remove() }

        guard case .refused(let reason) = await site.publish() else {
            Issue.record("expected the publish to stop")
            return
        }
        #expect(reason.contains("copy of another website"))
        #expect(site.executor.steps.isEmpty)

        try await WebsiteProof.record(configDirectory: site.config)
        guard case .finished = await site.publish() else {
            Issue.record("expected the publish to go ahead")
            return
        }
    }

    @Test("two Workers that claim the same route stop the publish before the build")
    func overlappingRoutes() async throws {
        let claim = WorkerRouteClaim(path: "/inbox", match: .exact, methods: ["POST"], handler: "handler")
        let site = try await Fixture(
            settings: SiteSettings(activeWorkerIDs: ["one", "two"]),
            workers: [Self.worker("one", routes: [claim]), Self.worker("two", routes: [claim])])
        defer { site.remove() }

        guard case .refused(let reason) = await site.publish() else {
            Issue.record("expected the publish to stop")
            return
        }
        #expect(reason.hasPrefix("worker route claims are invalid"))
        #expect(site.executor.steps.isEmpty)
    }

    @Test("a handle change that would disconnect followers waits for the owner, then goes ahead (#1239)")
    func handleChange() async throws {
        let site = try await Fixture(
            siteConfig: "CF_PROJECT_NAME=news\nAP_USERNAME=bob\n",
            settings: SiteSettings(
                activeWorkerIDs: ["activitypub"], provisionedWorkerResources: .init(d1DatabaseID: "d1-id", kvNamespaceID: "kv-id"),
                lastDeployedAPUsername: "alice"),
            workers: [Self.worker("activitypub")])
        defer { site.remove() }
        // A synced post means the actor has federated, with no network lookup.
        try ActivityPubOutboxLedger(entries: [
            .init(canonicalURL: "https://cafe.example/hello/", activityID: "a1", syncedAt: Date(timeIntervalSince1970: 0)),
        ]).save(to: site.config)

        guard case .handleChangeUnconfirmed("alice", "bob") = await site.publish() else {
            Issue.record("expected the publish to wait for an answer")
            return
        }
        #expect(site.executor.steps.isEmpty)

        // The owner's yes, as the sheet saves it.
        try await site.settings.update { $0.activityPubHandleRenameAcknowledged = "bob" }
        guard case .finished = await site.publish() else {
            Issue.record("expected the publish to go ahead")
            return
        }
        #expect(!site.executor.steps.isEmpty)
    }

    @Test("a change of the actor's address stops the publish, with no question (#2684)")
    func actorAddressChange() async throws {
        // With no known site address the followers can't be looked up, so it stops without a network.
        let site = try await Fixture(
            siteConfig: "AP_USERNAME=alice\n",
            settings: SiteSettings(
                activeWorkerIDs: ["activitypub"], lastDeployedAPUsername: "alice", lastDeployedAPActorSlug: "alice"),
            workers: [Self.worker("activitypub")])
        defer { site.remove() }

        guard case .refused(let reason) = await site.publish() else {
            Issue.record("expected the publish to stop")
            return
        }
        #expect(reason.contains("from /users/alice to /users/site"))
        #expect(site.executor.steps.isEmpty)
    }

    // MARK: What a publish saves

    @Test("a publish saves its Workers and what it made for them")
    func saves() async throws {
        let site = try await Fixture(
            siteConfig: "CF_PROJECT_NAME=news\n", settings: SiteSettings(activeWorkerIDs: ["guestbook"]),
            workers: [Self.worker("guestbook")])
        defer { site.remove() }

        guard case .finished(let published) = await site.publish(name: "Another Name"),
              case .succeeded(let url, _) = published.result
        else {
            Issue.record("expected success")
            return
        }
        #expect(url.absoluteString == "https://news.example.workers.dev")
        #expect(published.activeWorkerIDs == ["guestbook"])
        let saved = try await site.settings.load()
        #expect(saved.lastDeployedWorkerIDs == ["guestbook"])
        #expect(saved.provisionedWorkerResources?.d1DatabaseID == "d1-id")
    }

    @Test("a handle and an address that change during a publish aren't saved as the ones it served (#1239, #2684)")
    func servedActor() async throws {
        let site = try await Fixture(
            siteConfig: "CF_PROJECT_NAME=news\nAP_USERNAME=alice\nAP_ACTOR_SLUG=alice\n",
            settings: SiteSettings(activeWorkerIDs: ["activitypub"]), workers: [Self.worker("activitypub")])
        defer { site.remove() }
        let source = site.source

        let outcome = await site.publish(whileRunning: {
            try SiteConfigFile.upsert(
                [("AP_USERNAME", "bob"), ("AP_ACTOR_SLUG", "bob")],
                into: WebsiteAnalyticsAsset.loadConfig(siteDirectory: source)
            ).write(to: source.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        })

        guard case .finished(let published) = outcome, case .succeeded = published.result else {
            Issue.record("expected success: \(outcome) \(site.executor.steps)")
            return
        }
        let saved = try await site.settings.load()
        #expect(saved.lastDeployedAPUsername == "alice")
        #expect(saved.lastDeployedAPActorSlug == "alice")
    }

    @Test("a publish that stops halfway saves what it made, so the next one doesn't make it again (#1821)")
    func partialFailure() async throws {
        let site = try await Fixture(
            siteConfig: "CF_PROJECT_NAME=news\n", settings: SiteSettings(activeWorkerIDs: ["guestbook"]),
            workers: [Self.worker("guestbook", kv: true)],
            outputs: ["cf kv namespaces create --title news-social": .init(exitCode: 1, output: "network error")])
        defer { site.remove() }

        for _ in 1...2 {
            guard case .finished(let published) = await site.publish(), case .failed = published.result else {
                Issue.record("expected the publish to fail: \(site.executor.steps)")
                return
            }
        }
        let saved = try await site.settings.load()
        #expect(saved.provisionedWorkerResources?.d1DatabaseID == "d1-id")
        #expect(saved.lastDeployedWorkerIDs == nil)
        #expect(site.executor.steps.filter { $0.hasPrefix("cf d1 create") }.count == 1)
    }

    @Test("a publish that fails has an error in its log, however the tool words it") func failureIsLogged() async throws {
        let site = try await Fixture(
            settings: SiteSettings(), workers: [], outputs: ["build": .init(exitCode: 1, output: "no luck")])
        defer { site.remove() }
        guard case .finished(let published) = await site.publish(), case .failed(let reason, _) = published.result else {
            Issue.record("expected the publish to fail: \(site.executor.steps)")
            return
        }
        #expect(await site.log.snapshot().filter { $0.level == .error }.map(\.text) == [reason])
    }

    // MARK: What goes out afterward

    @Test("a site goes online without its form's storage when Cloudflare doesn't make it, and the next publish tries again")
    func formWithoutStorage() async throws {
        let create = "cf kv namespaces create --title news-inbox"
        let site = try await Fixture(
            settings: SiteSettings(inboxCaptureEnabled: true), workers: [],
            outputs: [create: .init(exitCode: 1, output: "Authentication error [code: 10000]")])
        defer { site.remove() }
        guard case .finished(let published) = await site.publish(), case .succeeded = published.result else {
            Issue.record("expected the publish to succeed")
            return
        }
        #expect(published.inboxStorageFailed)
        #expect(try await site.settings.load().provisionedWorkerResources?.inboxKVNamespaceID == nil)
        #expect(try await site.settings.load().inboxCaptureEnabled == true)
        let config = try String(contentsOf: CloudflareConfigFile.url(configDirectory: site.config), encoding: .utf8)
        #expect(!config.contains("INBOX_KV") && !config.contains("/inbox"))

        site.executor.set(create, .init(exitCode: 0, output: #"{"id":"inbox-id"}"#))
        guard case .finished(let again) = await site.publish(), case .succeeded = again.result else {
            Issue.record("expected the publish to succeed")
            return
        }
        #expect(!again.inboxStorageFailed)
        #expect(try await site.settings.load().provisionedWorkerResources?.inboxKVNamespaceID == "inbox-id")
        #expect(try String(contentsOf: CloudflareConfigFile.url(configDirectory: site.config), encoding: .utf8).contains("inbox-id"))
    }

    @Test("only a site with a live hub tells it about the new version", arguments: [true, false])
    func hub(hasQueue: Bool) async throws {
        let site = try await Fixture(
            siteConfig: "CF_PROJECT_NAME=news\nSITE_URL=https://news.example\n",
            settings: SiteSettings(activeWorkerIDs: [hasQueue ? "websub" : "guestbook"]),
            workers: [Self.worker("websub"), Self.worker("guestbook")])
        defer { site.remove() }
        guard case .finished(let published) = await site.publish(), case .succeeded(let url, _) = published.result else {
            Issue.record("expected success: \(site.executor.steps)")
            return
        }

        var phases: [String] = []
        await site.sequence.sendOut(published, deployedAt: url) { phases.append($0.phase) }

        #expect(phases.first == "webmentions")
        #expect(phases.count == 8)
        #expect(site.pinged.all.contains("https://news.example/websub") == hasQueue)
    }
}
