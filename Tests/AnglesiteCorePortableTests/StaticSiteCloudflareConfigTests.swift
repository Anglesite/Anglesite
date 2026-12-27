// Portable target: writing `cloudflare.config.ts` is string work on Foundation types only.
import Foundation
import Testing
import AnglesiteTestSupport
@testable import AnglesiteCore

@Suite("Static site cloudflare.config.ts (#2081)")
struct StaticSiteCloudflareConfigTests {
    private static func worker(_ id: String) -> WorkerDescriptor {
        WorkerDescriptor(
            id: id, displayName: id, description: id, group: "social", binding: .settingsActivated,
            resources: .init(needsD1: false, needsKV: false, needsR2: false))
    }

    /// The file for `configuration`, as a publish writes it into a new `Config/`.
    private static func written(_ configuration: WorkerComposition.Composition) throws -> String? {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("static-config-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: config) }
        try CloudflareConfigFile.writeStaticSite(try #require(configuration.staticSiteWorker), configDirectory: config)
        return CloudflareConfigFile.read(configDirectory: config)
    }

    @Test("a site with only files has a name and no Worker code")
    func filesOnly() throws {
        let file = try Self.written(WorkerComposition.compose(siteName: "news", workers: []))
        #expect(file == """
        // Written by Anglesite for this site (#2081). App-owned: it lives in the site's Config/,
        // never in its repository, and is rewritten on every publish.
        import { defineConfig } from "cf/config";

        export default defineConfig({
          worker: {
            name: "news",
            compatibilityDate: "2026-07-15",
            compatibilityFlags: ["nodejs_compat"],
          },
        });

        """)
    }

    /// `Fixtures/StaticSite/worker-cloudflare.config.ts` has every kind of binding that a static
    /// site's Worker can have.
    @Test("a site with every feature has all its bindings, routes, schedules and queues")
    func everyFeature() throws {
        let configuration = try WorkerComposition.compose(
            siteName: "anglesite-check",
            workers: [
                WorkerComposition.webmentionWorkerID, WorkerComposition.indieauthWorkerID,
                WorkerComposition.micropubWorkerID, WorkerComposition.websubWorkerID,
                WorkerComposition.microsubWorkerID, WorkerComposition.activitypubWorkerID,
                WorkerComposition.solidPodWorkerID,
            ].map(Self.worker),
            routeClaims: [
                WorkerRouteClaim(path: "/.well-known/webfinger", match: .exact, methods: ["GET"], handler: "webfinger"),
                WorkerRouteClaim(
                    path: "/users", match: .prefix, methods: ["GET", "POST"], handler: "activitypub",
                    specificationURL: URL(string: "https://www.w3.org/TR/activitypub/")),
            ],
            resources: .init(
                d1DatabaseID: "00000000-0000-4000-8000-000000002081", kvNamespaceID: "00000000000000000000000000002081"),
            inboxCaptureEnabled: true, inboxKVNamespaceID: "00000000000000000000000000002082",
            inboxForwardEmail: "owner@example.com", siteURL: "https://example.com", displayName: "Anglesite Check",
            mcpEnabled: true, issuesEnabled: true)
        let fixture = try #require(Bundle.module.url(
            forResource: "worker-cloudflare.config", withExtension: "ts", subdirectory: "Fixtures/StaticSite"))
        #expect(try Self.written(configuration) == String(contentsOf: fixture, encoding: .utf8))
        // Both files send the same paths to the Worker's code first.
        #expect(configuration.staticSiteWorker?.workerFirstRoutes == configuration.effectiveRoutes)
    }

    @Test("a class that Cloudflare holds objects for stays declared, with the Worker's code, after its feature is off")
    func heldDurableObjects() throws {
        let off = try WorkerComposition.compose(
            siteName: "news", workers: [], heldDurableObjectClasses: ["SolidPodObject"])
        let file = try #require(try Self.written(off))
        #expect(file.contains("""
                entrypoint: "../../worker/worker.ts",
            """))
        #expect(file.contains("""
                env: {
                  ASSETS: bindings.assets(),
                },
            """))
        #expect(file.contains("""
                exports: {
                  SolidPodObject: exports.durableObject({ storage: "sqlite" }),
                },
            """))

        // Declared once while its feature is on.
        let on = try WorkerComposition.compose(
            siteName: "news", workers: [Self.worker(WorkerComposition.activitypubWorkerID)],
            heldDurableObjectClasses: ["ActivityPubObject", "SolidPodObject"])
        #expect(on.bindings.durableObjectClasses == ["ActivityPubObject", "SolidPodObject"])
        #expect(on.bindings.env.map(\.name).filter { ["ACTOR", "POD"].contains($0) } == ["ACTOR"])
    }

    /// `Fixtures/StaticSite/kept-classes.ts` is what `check-static-worker.sh` builds with the real `cf`.
    @Test("a class that only the Worker before this one had stays declared, and the code has it too (#2685)")
    func heldClassTheTemplateLacks() throws {
        let configuration = try WorkerComposition.compose(
            siteName: "news", workers: [Self.worker(WorkerComposition.activitypubWorkerID)],
            heldDurableObjectClasses: ["ActivityPubObject", "RemoteStorageObject", "SolidPodObject", "WebAuthnObject"])
        let file = try #require(try Self.written(configuration))
        #expect(file.contains("""
                entrypoint: "./kept-classes.ts",
            """))
        #expect(file.contains("""
                exports: {
                  ActivityPubObject: exports.durableObject({ storage: "sqlite" }),
                  SolidPodObject: exports.durableObject({ storage: "sqlite" }),
                  RemoteStorageObject: exports.durableObject({ storage: "sqlite" }),
                  WebAuthnObject: exports.durableObject({ storage: "sqlite" }),
                },
            """))
        #expect(CloudflareConfigFile.runsWorker(file))
        let fixture = try #require(Bundle.module.url(
            forResource: "kept-classes", withExtension: "ts", subdirectory: "Fixtures/StaticSite"))
        #expect(try CloudflareConfigFile.keptClassesModule(for: file) == String(contentsOf: fixture, encoding: .utf8))

        let plain = try #require(try Self.written(
            WorkerComposition.compose(siteName: "news", workers: [], heldDurableObjectClasses: ["SolidPodObject"])))
        #expect(CloudflareConfigFile.keptClassesModule(for: plain) == nil)
        // An EmDash site's Worker is its own build, which this can't add a class to.
        let emdash = try WorkerComposition.compose(
            siteName: "news", workers: [], host: .emdash, heldDurableObjectClasses: ["WebAuthnObject"])
        #expect(emdash.bindings.durableObjectClasses.isEmpty)
    }

    @Test("a Worker with a D1 database or KV namespace that wasn't created isn't written, and leaves no old file")
    func missingResource() throws {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("static-config-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: config) }
        try CloudflareConfigFile.write("// an older Worker", configDirectory: config)
        let configuration = try WorkerComposition.compose(
            siteName: "news", workers: [Self.worker(WorkerComposition.indieauthWorkerID)])
        let worker = try #require(configuration.staticSiteWorker)
        #expect(throws: CloudflareConfigScript.RenderError.self) {
            try CloudflareConfigFile.writeStaticSite(worker, configDirectory: config)
        }
        #expect(CloudflareConfigFile.read(configDirectory: config) == nil)
    }

    @Test("a site that an Anglesite with Wrangler published last has server code by its settings, until a publish writes the file")
    func runsWorkerBeforeCf() async throws {
        func runs(_ settings: SiteSettings?, file: String? = nil) async throws -> Bool {
            let config = FileManager.default.temporaryDirectory.appendingPathComponent("runs-worker-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: config) }
            try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
            if let settings { try await SiteConfigStore(configDirectory: config).save(settings) }
            if let file { try CloudflareConfigFile.write(file, configDirectory: config) }
            return await CloudflareConfigFile.runsWorker(configDirectory: config)
        }
        #expect(try await !runs(nil))
        #expect(try await !runs(SiteSettings(lastDeployedWorkerIDs: [], provisionedWorkerResources: .init())))
        let webmention = SiteSettings(lastDeployedWorkerIDs: ["webmention"])
        #expect(try await runs(webmention))
        #expect(try await runs(SiteSettings(provisionedWorkerResources: .init(d1DatabaseID: "d1"))))
        #expect(try await !runs(webmention, file: "    name: \"news\",\n"), "the file is newer than the settings")
    }

    @Test("an EmDash composition has no static-site Worker")
    func emdash() throws {
        let configuration = try WorkerComposition.compose(
            siteName: "news", workers: [Self.worker(WorkerComposition.webmentionWorkerID)], host: .emdash)
        #expect(configuration.staticSiteWorker == nil)
    }

    /// `cf` reads the entry's path from the folder that the file is staged into.
    @Test("the entry is the template's Worker, seen from the staging folder")
    func entrypoint() {
        let site = URL(fileURLWithPath: "/site", isDirectory: true)
        let staged = site.appendingPathComponent(CloudflareConfigFile.staticSiteDirectory, isDirectory: true)
        #expect(staged.appendingPathComponent(CloudflareConfigFile.staticSiteEntrypoint).standardizedFileURL.path
            == site.appendingPathComponent(StaticSiteWorker.entryPath).path)
    }
}
