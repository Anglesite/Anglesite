// Portable target: writing `cloudflare.config.ts` is string work on Foundation types only.
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("EmDash cloudflare.config.ts (#2081)")
struct EmDashCloudflareConfigTests {
    private static let resources = EmDashWorkerConfig.Resources(
        d1DatabaseName: "news-cms", d1DatabaseID: "0f2c1d3e-aaaa-bbbb-cccc-1234567890ab",
        mediaBucketName: "news-cms-media", sessionKVNamespaceID: "5a5b5c5d5e5f")

    private static func worker(_ id: String, needsD1: Bool = true, needsKV: Bool = true) -> WorkerDescriptor {
        WorkerDescriptor(
            id: id, displayName: id.capitalized, description: id, group: "social", binding: .settingsActivated,
            resources: .init(needsD1: needsD1, needsKV: needsKV, needsR2: false))
    }

    private static let socialResources = WorkerComposition.ProvisionedResources(
        d1DatabaseID: "9e8d7c6b-aaaa-bbbb-cccc-1234567890ab", kvNamespaceID: "6a6b6c6d6e6f")

    private static func social(
        resources: WorkerComposition.ProvisionedResources? = nil
    ) throws -> WorkerComposition.WranglerConfiguration {
        try WorkerComposition.generateWranglerToml(
            siteName: "news",
            workers: [
                worker(WorkerComposition.webmentionWorkerID),
                worker(WorkerComposition.indieauthWorkerID),
                worker(WorkerComposition.activitypubWorkerID, needsD1: false, needsKV: false),
                worker(WorkerComposition.solidPodWorkerID, needsD1: false, needsKV: false),
            ],
            resources: resources ?? socialResources, siteURL: "https://news.example", displayName: "News",
            host: .emdash)
    }

    @Test("an EmDash Worker on its own is written with EmDash's bindings and cron")
    func emdashOnly() throws {
        let file = try EmDashWorkerConfig.cloudflareConfig(workerName: "news", resources: Self.resources)
        #expect(file == """
        // Written by Anglesite for this EmDash site (#2103, #2081). App-owned: it lives in the site's
        // Config/, never in its repository, and is rewritten on every publish.
        import { bindings, defineConfig, triggers } from "cf/config";

        export default defineConfig({
          worker: {
            name: "news",
            compatibilityDate: "2026-07-15",
            compatibilityFlags: ["nodejs_compat"],
            entrypoint: "./src/worker.ts",
            observability: { enabled: true },
            cache: { enabled: false },
            triggers: [
              triggers.scheduled({ schedule: "* * * * *" }),
            ],
            env: {
              DB: bindings.d1({ name: "news-cms", id: "0f2c1d3e-aaaa-bbbb-cccc-1234567890ab" }),
              MEDIA: bindings.r2({ name: "news-cms-media" }),
              SESSION: bindings.kv({ id: "5a5b5c5d5e5f" }),
            },
          },
        });

        """)
    }

    @Test("the Worker Loader and Workers Caching are written when the site has them")
    func loaderAndCache() throws {
        var resources = Self.resources
        resources.workerLoader = true
        let file = try EmDashWorkerConfig.cloudflareConfig(workerName: "news", resources: resources, cache: true)
        #expect(file.contains("    cache: { enabled: true },\n"))
        #expect(file.contains("      LOADER: bindings.workerLoader(),\n"))
    }

    @Test("an EmDash Worker whose resources aren't all created yet is not written")
    func incomplete() {
        var resources = Self.resources
        resources.sessionKVNamespaceID = nil
        #expect(throws: EmDashWorkerConfig.ConfigError.incomplete) {
            try EmDashWorkerConfig.cloudflareConfig(workerName: "news", resources: resources)
        }
    }

    @Test("a resource name that isn't a plain identifier is refused, as for wrangler.toml")
    func invalidValue() {
        var resources = Self.resources
        resources.mediaBucketName = #"x" }), EVIL: bindings.text("y"#
        #expect(throws: EmDashWorkerConfig.ConfigError.self) {
            try EmDashWorkerConfig.cloudflareConfig(workerName: "news", resources: resources)
        }
    }

    @Test("the social endpoints' bindings, queues, crons and Durable Objects join EmDash's")
    func withSocial() throws {
        let file = try EmDashWorkerConfig.cloudflareConfig(
            workerName: "news", resources: Self.resources, social: try Self.social())
        #expect(file.contains(#"import { bindings, defineConfig, exports, triggers } from "cf/config";"#))
        // EmDash's cron first, then the social endpoints'.
        #expect(file.contains("""
            triggers: [
              triggers.scheduled({ schedule: "* * * * *" }),
              triggers.scheduled({ schedule: "*/5 * * * *" }),
              triggers.queue({ name: "news-webmention", maxBatchSize: 10, maxBatchTimeout: 30, maxRetries: 3 }),
            ],
        """))
        for line in [
            #"AUTH_DB: bindings.d1({ name: "news-social", id: "9e8d7c6b-aaaa-bbbb-cccc-1234567890ab" }),"#,
            #"WEBMENTION_INBOX: bindings.d1({ name: "news-social", id: "9e8d7c6b-aaaa-bbbb-cccc-1234567890ab" }),"#,
            #"WEBMENTION_QUEUE: bindings.queue({ name: "news-webmention" }),"#,
            #"SOCIAL_KV: bindings.kv({ id: "6a6b6c6d6e6f" }),"#,
            #"BLOBS: bindings.r2({ name: "news-pod-blobs" }),"#,
            #"ACTOR: bindings.durableObject({ worker: "news", exportName: "ActivityPubObject" }),"#,
            #"POD: bindings.durableObject({ worker: "news", exportName: "SolidPodObject" }),"#,
            #"SITE_URL: bindings.text("https://news.example"),"#,
            #"AP_DISPLAY_NAME: bindings.text("News"),"#,
        ] {
            #expect(file.contains("      \(line)\n"), "missing: \(line)")
        }
        #expect(file.contains("""
            exports: {
              ActivityPubObject: exports.durableObject({ storage: "sqlite" }),
              SolidPodObject: exports.durableObject({ storage: "sqlite" }),
            },
        """))
        // No Wrangler-only keys.
        #expect(!file.contains("migrations"))
    }

    @Test("a social D1 database or KV namespace with no ID yet stops the write, so cf never creates one")
    func socialResourceMissing() throws {
        let social = try Self.social(resources: .init(kvNamespaceID: "6a6b6c6d6e6f"))
        #expect(throws: CloudflareConfigScript.RenderError.missingResourceID(binding: "AUTH_DB")) {
            try EmDashWorkerConfig.cloudflareConfig(workerName: "news", resources: Self.resources, social: social)
        }
    }

    @Test("every binding in the composed wrangler.toml is also in the binding set")
    func bindingSetMatchesToml() throws {
        let configuration = try WorkerComposition.generateWranglerToml(
            siteName: "news",
            workers: [
                Self.worker(WorkerComposition.webmentionWorkerID),
                Self.worker(WorkerComposition.indieauthWorkerID),
                Self.worker(WorkerComposition.micropubWorkerID),
                Self.worker(WorkerComposition.websubWorkerID),
                Self.worker(WorkerComposition.microsubWorkerID),
                Self.worker(WorkerComposition.activitypubWorkerID, needsD1: false, needsKV: false),
                Self.worker(WorkerComposition.solidPodWorkerID, needsD1: false, needsKV: false),
            ],
            resources: Self.socialResources, inboxCaptureEnabled: true, inboxKVNamespaceID: "7a7b7c",
            inboxForwardEmail: "owner@news.example", siteURL: "https://news.example", displayName: "News",
            apUsername: "news")
        let names = Set(configuration.bindings.env.map(\.name))
        var tomlNames: Set<String> = []
        var inVars = false
        for raw in configuration.toml.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { inVars = line == "[vars]" }
            if inVars, let key = line.split(separator: " ").first, line.contains(" = ") {
                tomlNames.insert(String(key))
            }
            for prefix in [#"binding = ""#, #"name = ""#] where line.hasPrefix(prefix) {
                tomlNames.insert(String(line.dropFirst(prefix.count).dropLast()))
            }
        }
        // The Worker's own `name` and the static-assets binding are not `env` bindings: the
        // Cloudflare adapter adds ASSETS itself.
        tomlNames.remove("news")
        tomlNames.remove("ASSETS")
        #expect(tomlNames == names)
        #expect(configuration.bindings.durableObjectClasses == ["ActivityPubObject", "SolidPodObject"])
        #expect(configuration.bindings.d1MigrationsDirectories == ["AUTH_DB": "worker/migrations"])
    }

    /// The same Worker as `Fixtures/EmDash/composed-wrangler.toml`, which
    /// `scripts/check-emdash-overlay.sh` builds with, written as `cloudflare.config.ts`. The
    /// overlay check moves to this file when the template moves to `@astrojs/cloudflare` 15.
    @Test("the overlay check's cloudflare.config.ts is the one Anglesite writes")
    func overlayCheckFixture() throws {
        let resources = EmDashWorkerConfig.Resources(
            d1DatabaseName: "anglesite-check-cms", d1DatabaseID: "00000000-0000-4000-8000-000000002162",
            mediaBucketName: "anglesite-check-cms-media", sessionKVNamespaceID: "00000000000000000000000000002162")
        let social = try WorkerComposition.generateWranglerToml(
            siteName: "anglesite-check",
            workers: [
                Self.worker(WorkerComposition.webmentionWorkerID),
                Self.worker(WorkerComposition.indieauthWorkerID),
                Self.worker(WorkerComposition.activitypubWorkerID, needsD1: false, needsKV: false),
            ],
            resources: .init(
                d1DatabaseID: "00000000-0000-4000-8000-000000002163", kvNamespaceID: "00000000000000000000000000002163",
                queueName: "anglesite-check-webmention"),
            siteURL: "https://example.com", displayName: "Anglesite Check", host: .emdash)
        let file = try EmDashWorkerConfig.cloudflareConfig(
            workerName: "anglesite-check", resources: resources, social: social)
        let fixture = try #require(Bundle.module.url(
            forResource: "composed-cloudflare.config", withExtension: "ts", subdirectory: "Fixtures/EmDash"))
        #expect(file == (try String(contentsOf: fixture, encoding: .utf8)))
    }

    @Test("string literals can't end early")
    func literalEscaping() {
        #expect(CloudflareConfigScript.literal(#"a"b\c"#) == #""a\"b\\c""#)
        #expect(CloudflareConfigScript.literal("a\nb\u{2028}c\u{0}") == #""a\nb\u2028c\u0000""#)
        #expect(CloudflareConfigScript.literal("a\rb\tc\u{2029}d") == #""a\rb\tc\u2029d""#)
        #expect(CloudflareConfigScript.literal("a\u{1F}b\u{7F}c") == #""a\u001Fb\u007Fc""#)
    }

    @Test("binding names must be plain upper-case identifiers, and appear once")
    func names() {
        var bindings = WorkerBindingSet()
        bindings.add("DB", .text("a"))
        bindings.add("DB", .text("b"))
        let worker = CloudflareConfigScript.Worker(
            name: "news", compatibilityDate: "2026-07-15", compatibilityFlags: [], entrypoint: "./src/worker.ts",
            observabilityEnabled: true, cacheEnabled: false, cronSchedules: [], bindings: bindings)
        #expect(throws: CloudflareConfigScript.RenderError.duplicateName("DB")) {
            try CloudflareConfigScript.render(worker)
        }
        #expect(CloudflareConfigScript.isBindingName("AUTH_DB"))
        #expect(!CloudflareConfigScript.isBindingName("db"))
        #expect(!CloudflareConfigScript.isBindingName("1DB"))
        #expect(!CloudflareConfigScript.isBindingName("A-B"))
        #expect(CloudflareConfigScript.isClassName("ActivityPubObject"))
        #expect(!CloudflareConfigScript.isClassName("Bad Class"))
    }
}
