import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AnglesiteCore

/// #2685: a site that comes with a live Worker keeps it, and what it stores.
@Suite("Existing Worker")
struct ExistingWorkerTests {
    private static let database = "00000000-0000-4000-8000-000000002685"

    /// Answers as Cloudflare's API does, by the end of the path.
    private static func client(_ answers: [String: String]) -> HTTPCloudflareClient {
        HTTPCloudflareClient { request in
            let url = request.url!
            let answer = answers.first { url.path.hasSuffix($0.key) }?.value
            let body = answer.map { #"{"success":true,"result":\#($0)}"# } ?? #"{"success":false,"errors":[]}"#
            return (Data(body.utf8), HTTPURLResponse(
                url: url, statusCode: answer == nil ? 500 : 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private static func d1(_ name: String, _ id: String = database) -> String {
        #"{"type":"d1","name":"\#(name)","id":"\#(id)","database_id":"\#(id)"}"#
    }

    /// A Worker with the bindings of dwk.io's own: one database for every feature, queues with
    /// names of its own, and classes that the template doesn't have.
    private static func answers(bindings: [String]? = nil, sqlite: Bool = true) -> [String: String] {
        let bindings = bindings ?? [
            d1("AUTH_DB"), d1("MICROPUB_DB"), d1("WEBMENTION_INBOX"), d1("WEBSUB_DB"), d1("MICROSUB_DB"),
            d1("VC_STATUS_DB", "another-database"),
            #"{"type":"r2_bucket","name":"MEDIA","bucket_name":"home-media"}"#,
            #"{"type":"r2_bucket","name":"BLOBS","bucket_name":"home-blobs"}"#,
            #"{"type":"kv_namespace","name":"SOCIAL_KV","namespace_id":"kv1"}"#,
            #"{"type":"queue","name":"WEBMENTION_QUEUE","queue_name":"home-webmention-verify"}"#,
            #"{"type":"queue","name":"WEBSUB_QUEUE","queue_name":"home-websub"}"#,
            #"{"type":"queue","name":"MICROSUB_QUEUE","queue_name":"home-microsub"}"#,
            #"{"type":"secret_text","name":"WEBDAV_PEPPER"}"#,
            #"{"type":"plain_text","name":"ACCESS_AUD","text":"x"}"#, #"{"type":"assets","name":"ASSETS"}"#,
        ]
        return [
            "/accounts": #"[{"id":"acct"}]"#,
            "/workers/scripts/home/settings": #"{"bindings":[\#(bindings.joined(separator: ","))]}"#,
            "/workers/durable_objects/namespaces": """
                [{"script":"home","class":"WebAuthnObject","use_sqlite":true},
                 {"script":"home","class":"ActivityPubObject","use_sqlite":\(sqlite)},
                 {"script":"other","class":"SolidPodObject","use_sqlite":true}]
                """,
            "/workers/domains": #"[{"hostname":"www.example.com","service":"home"},{"hostname":"example.com","service":"home"},{"hostname":"other.example","service":"other"}]"#,
            "/d1/database/\(database)": #"{"name":"home-indieauth"}"#,
        ]
    }

    @Test("its database, buckets, namespace and the queues with a known name become the site's")
    func resources() async throws {
        let worker = try await Self.client(Self.answers()).existingWorker(name: "home", apiToken: "t")

        #expect(worker.problem == nil)
        #expect(worker.hostnames == ["example.com", "www.example.com"])
        #expect(worker.resources == .init(
            d1DatabaseID: Self.database, d1DatabaseName: "home-indieauth", kvNamespaceID: "kv1",
            r2BucketName: "home-media", queueName: nil, websubQueueName: "home-websub",
            microsubQueueName: "home-microsub", podBlobsR2BucketName: "home-blobs"))
        #expect(worker.durableObjectClasses.map(\.name) == ["ActivityPubObject", "WebAuthnObject"])
        #expect(worker.featureIDs == ["indieauth", "micropub", "webmention", "websub", "microsub", "activitypub"])
        #expect(worker.hasWebdavPasswords)

        // The next publish binds them under their own names, and names a new queue as the Worker needs.
        let feature = { (id: String) in
            WorkerDescriptor(
                id: id, displayName: id, description: id, group: "social", binding: .settingsActivated,
                resources: .init(needsD1: true, needsKV: false, needsR2: false))
        }
        let env = try WorkerComposition.compose(
            siteName: "home", workers: [feature("indieauth"), feature("webmention"), feature("micropub")],
            resources: worker.resources).bindings.env
        #expect(env.first { $0.name == "AUTH_DB" }?.binding == .d1(databaseName: "home-indieauth", id: Self.database))
        #expect(env.first { $0.name == "MEDIA" }?.binding == .r2(bucketName: "home-media"))
        #expect(env.first { $0.name == "WEBMENTION_QUEUE" }?.binding == .queue(queueName: "home-webmention"))
    }

    @Test("data that a publish couldn't keep is a problem")
    func problems() async throws {
        func problem(bindings: [String]? = nil, sqlite: Bool = true) async throws -> ExistingWorker.Problem? {
            try await Self.client(Self.answers(bindings: bindings, sqlite: sqlite))
                .existingWorker(name: "home", apiToken: "t").problem
        }
        #expect(try await problem(bindings: [Self.d1("AUTH_DB"), Self.d1("MICROPUB_DB", "db2")]) == .severalDatabases)
        #expect(try await problem(sqlite: false) == .objectsNotKept)
        #expect(ExistingWorker(
            name: "home", hostnames: [], bindings: [], durableObjectClasses: [.init(name: "My_Object")],
            accountID: "acct").problem == .objectsNotKept)
    }

    /// A class or a database missing from the answer would be missing from the next publish.
    @Test("a part that can't be read fails the whole read", arguments: [
        "/workers/scripts/home/settings", "/workers/durable_objects/namespaces", "/workers/domains",
        "/d1/database/00000000-0000-4000-8000-000000002685",
    ])
    func unreadable(part: String) async {
        var answers = Self.answers()
        answers[part] = nil
        await #expect(throws: CloudflareError.self) { [answers] in
            try await Self.client(answers).existingWorker(name: "home", apiToken: "t")
        }
    }

    // MARK: - The offer

    private static func withSite<T>(_ config: String, _ body: (URL) async throws -> T) async throws -> T {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("existing-worker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: site) }
        try config.write(to: site.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        return try await body(site)
    }

    /// Serves one actor, at `address`.
    private static func actor(at address: String) -> ActorProfileFetcher.Transport {
        { request in
            let url = request.url!
            let found = url.absoluteString == address
            return (Data(#"{"preferredUsername":"alice"}"#.utf8), HTTPURLResponse(
                url: url, statusCode: found ? 200 : 404, httpVersion: nil, headerFields: nil)!)
        }
    }

    @Test("a new site isn't asked about a Worker that has nothing of a site's")
    func newSite() async throws {
        try await Self.withSite("CF_PROJECT_NAME=home\nSITE_URL=https://example.com\n") { site in
            let foreign = await WorkerTakeoverOffer.offer(
                for: ExistingWorker(name: "home"), siteDirectory: site, catalog: [], activeIDs: [])
            #expect(foreign == nil)
            let own = await WorkerTakeoverOffer.offer(
                for: ExistingWorker(name: "home", featureIDs: ["micropub"]), siteDirectory: site, catalog: [], activeIDs: [])
            #expect(own?.stoppingFeatures == ["micropub"])
        }
        try await Self.withSite("CF_PROJECT_NAME=home\nSITE_URL=https://home.me.workers.dev\n") { site in
            let published = await WorkerTakeoverOffer.offer(
                for: ExistingWorker(name: "home"), siteDirectory: site, catalog: [], activeIDs: [])
            #expect(published != nil, "the site was published before, so this can be its own Worker")
        }
    }

    @Test("a yes records the resources, and the account's address and handle as those of the last publish")
    func record() async throws {
        let worker = ExistingWorker(
            name: "home", resources: .init(d1DatabaseID: "d1", d1DatabaseName: "home-db"),
            featureIDs: ["activitypub", "indieauth"], hasWebdavPasswords: true)
        let config = "CF_PROJECT_NAME=home\nDOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\nAP_ACTOR_SLUG=alice\n"
        try await Self.withSite(config) { site in
            let offer = try #require(await WorkerTakeoverOffer.offer(
                for: worker, siteDirectory: site, catalog: [], activeIDs: ["activitypub", "webdav"],
                actorTransport: Self.actor(at: "https://example.com/users/alice")))
            #expect(offer.fediverseAccount == .found(slug: "alice", username: "alice"))
            #expect(offer.stoppingFeatures == ["indieauth"])
            #expect(offer.replacesWebdavPasswords)

            let configDirectory = site.appendingPathComponent("Config")
            try await offer.record(configDirectory: configDirectory)
            let settings = try await SiteConfigStore(configDirectory: configDirectory).load()
            #expect(settings.provisionedWorkerResources == worker.resources)
            #expect(settings.workerProvisioned == true)
            #expect(settings.lastDeployedAPActorSlug == "alice")
            #expect(settings.lastDeployedAPUsername == "alice")
        }
    }

    @Test("an account at another address is said, and isn't recorded as the site's")
    func accountElsewhere() async throws {
        let worker = ExistingWorker(name: "home", featureIDs: ["activitypub"])
        try await Self.withSite("DOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\n") { site in
            let offer = try #require(await WorkerTakeoverOffer.offer(
                for: worker, siteDirectory: site, catalog: [], activeIDs: ["activitypub"],
                actorTransport: Self.actor(at: "https://example.com/users/alice")))
            #expect(offer.fediverseAccount == .notFound(address: "https://example.com/users/site"))
            let configDirectory = site.appendingPathComponent("Config")
            try await offer.record(configDirectory: configDirectory)
            #expect(try await SiteConfigStore(configDirectory: configDirectory).load().lastDeployedAPActorSlug == nil)
        }
        // With no address of its own yet, the site has none to look at.
        try await Self.withSite("") { site in
            let offer = await WorkerTakeoverOffer.offer(for: worker, siteDirectory: site, catalog: [], activeIDs: [])
            #expect(offer?.fediverseAccount == .notFound(address: nil))
        }
    }
}
