import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AnglesiteCore

/// Going back (#2213, design doc §3), against the responses Cloudflare gave in the 2026-12-08
/// spike (account-identifying fields replaced).
@Suite("PublishGoBack (#2213)")
struct PublishGoBackTests {
    /// `GET …/versions/{v1}` from the spike: a Wrangler deploy with `run_worker_first` routes,
    /// `nodejs_compat`, a KV binding and a plain-text variable.
    static let chosenDetail = #"""
    {"id":"v1","number":2,"metadata":{"created_on":"2026-12-08T04:53:58.016511Z","source":"wrangler","author_id":"author","author_email":"","has_preview":true},"annotations":{"workers/message":"spike v1","workers/triggered_by":"version_upload"},"resources":{"script":{"etag":"530527f9ca8a0d6f604d1384445cda4592b5c3edd160954ec68d2f5d618accf0","handlers":["fetch"],"last_deployed_from":"wrangler"},"script_runtime":{"assets":{"html_handling":"drop-trailing-slash","not_found_handling":"404-page","static_routing":{"user_worker":["/x/*","/mcp"]},"serve_directly":true,"raw_run_worker_first":["/x/*","/mcp"],"base_path":"/"},"compatibility_date":"2026-11-01","compatibility_flags":["nodejs_compat"],"usage_model":"standard"},"bindings":[{"name":"ASSETS","type":"assets"},{"name":"KV","namespace_id":"kv-id","type":"kv_namespace"},{"name":"PLAIN","text":"v1","type":"plain_text"}]}}
    """#

    /// The new version as Cloudflare read it back: today's secret added, uploaded by API.
    static let copyDetail = #"""
    {"id":"v3","number":5,"metadata":{"created_on":"2026-12-08T05:00:00Z","source":"api"},"resources":{"script":{"etag":"530527f9ca8a0d6f604d1384445cda4592b5c3edd160954ec68d2f5d618accf0","handlers":["fetch"],"last_deployed_from":"api"},"script_runtime":{"assets":{"html_handling":"drop-trailing-slash","not_found_handling":"404-page","static_routing":{"user_worker":["/x/*","/mcp"]},"serve_directly":true,"raw_run_worker_first":["/x/*","/mcp"],"base_path":"/"},"compatibility_date":"2026-11-01","compatibility_flags":["nodejs_compat"],"usage_model":"standard"},"bindings":[{"name":"ASSETS","type":"assets"},{"name":"KV","namespace_id":"kv-id","type":"kv_namespace"},{"name":"PLAIN","text":"v1","type":"plain_text"},{"name":"SECRET","type":"secret_text"}]}}
    """#

    /// What the first spike's copy read back as when the routes were sent the way they're read.
    static let copyWithoutRoutes = copyDetail.replacingOccurrences(
        of: #""static_routing":{"user_worker":["/x/*","/mcp"]},"serve_directly":true,"raw_run_worker_first":["/x/*","/mcp"]"#,
        with: #""serve_directly":true,"raw_run_worker_first":false"#)

    static let workerJS = Data("export default { fetch() {} };\r\n--not-a-boundary\r\n".utf8)
    static let sourceMap = Data(#"{"version":3}"#.utf8)

    // MARK: Fake Cloudflare

    final class FakeCloudflare: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var requests: [URLRequest] = []
        var chosenDetail = PublishGoBackTests.chosenDetail
        var copyDetail = PublishGoBackTests.copyDetail
        var chosenStatus = 200
        var scriptExists = true
        var buckets = "[]"
        /// `GET …/durable_objects/namespaces`, which lists a whole account's.
        var namespaces = "[]"
        var uploadResponse: (Int, String) = (200, #"{"success":true,"errors":[],"result":{"id":"v3"}}"#)
        var transportError: (any Error)?

        func paths() -> [String] { lock.withLock { requests.map { "\($0.httpMethod ?? "?") \($0.url!.path)" } } }
        func request(_ method: String, _ suffix: String) -> URLRequest? {
            lock.withLock { requests.first { $0.httpMethod == method && $0.url!.path.hasSuffix(suffix) } }
        }

        var transport: CloudflareTransport {
            { [self] request in
                lock.withLock { requests.append(request) }
                if let transportError { throw transportError }
                let path = request.url!.path
                let method = request.httpMethod ?? "GET"
                func reply(_ status: Int, _ body: String, headers: [String: String] = ["Content-Type": "application/json"]) -> (Data, HTTPURLResponse) {
                    (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
                }
                func envelope(_ result: String) -> String { #"{"success":true,"errors":[],"result":\#(result)}"# }
                switch (method, path) {
                case ("GET", let p) where p.hasSuffix("/versions/v1"):
                    return chosenStatus == 200 ? reply(200, envelope(chosenDetail))
                        : reply(chosenStatus, #"{"success":false,"errors":[{"code":10007,"message":"not found"}],"result":null}"#)
                case ("GET", let p) where p.hasSuffix("/versions/v3"):
                    return reply(200, envelope(copyDetail))
                case ("GET", let p) where p.hasSuffix("/content/v2"):
                    // The spike's order: the source map first.
                    let body = MultipartFormData.build([
                        MultipartPart(name: "worker.js.map", filename: "worker.js.map", contentType: "application/source-map", data: PublishGoBackTests.sourceMap),
                        MultipartPart(name: "worker.js", filename: "worker.js", contentType: "application/javascript+module", data: PublishGoBackTests.workerJS),
                    ], boundary: "cfboundary")
                    return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: [
                        "Content-Type": "multipart/form-data; boundary=cfboundary", "cf-entrypoint": "worker.js"])!)
                case ("GET", let p) where p.hasSuffix("/workers/durable_objects/namespaces"):
                    return reply(200, envelope(namespaces))
                case ("POST", let p) where p.hasSuffix("/assets-upload-session"):
                    return reply(200, envelope(#"{"jwt":"completion-token","buckets":\#(buckets)}"#))
                case ("GET", let p) where p.hasSuffix("/versions"):
                    return scriptExists ? reply(200, envelope("{\"items\":[]}"))
                        : reply(404, #"{"success":false,"errors":[{"code":10007,"message":"not found"}],"result":null}"#)
                case ("POST", let p) where p.hasSuffix("/versions"):
                    return reply(uploadResponse.0, uploadResponse.1)
                case ("POST", let p) where p.hasSuffix("/deployments"):
                    return reply(200, envelope(#"{"id":"d3","created_on":"2026-12-08T05:00:05.123456Z","versions":[{"version_id":"v3","percentage":100}]}"#))
                default:
                    return reply(404, #"{"success":false,"errors":[{"code":0,"message":"unexpected \#(method) \#(path)"}]}"#)
                }
            }
        }
    }

    // MARK: Site

    private func site() async throws -> (URL, PublishHistoryEntry) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PublishGoBackTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try CloudflareConfigFile.write("    name: \"my-site\",\n", configDirectory: dir)
        let store = PublishHistoryStore(configDirectory: dir)
        let chosen = try await store.append(
            PublishHistoryEntry(versionID: "v1", deploymentID: "d1", publishedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                sourceCommit: "c1", origin: .edit),
            manifest: ["/index.html": AssetManifestFile(hash: "home1", size: 10)])
        try await store.append(
            PublishHistoryEntry(versionID: "v2", deploymentID: "d2", publishedAt: Date(timeIntervalSince1970: 1_800_000_600),
                                sourceCommit: "c2", origin: .edit),
            manifest: ["/index.html": AssetManifestFile(hash: "home2", size: 11)])
        return (dir, chosen)
    }

    private func goBack(_ fake: FakeCloudflare, _ dir: URL, _ entry: PublishHistoryEntry, logs: LogCenter = LogCenter(),
                        accountID: String? = "acct") async -> Result<PublishHistoryEntry, PublishGoBack.Failure> {
        await PublishGoBack(client: HTTPCloudflareClient(transport: fake.transport), logCenter: logs).goBack(.init(
            configDirectory: dir, siteDirectory: dir, accountID: accountID, apiToken: "token", entry: entry,
            message: "Went back to the version from December 1", logSource: "goback:test"))
    }

    private func json(_ data: Data?) throws -> [String: JSONValue] {
        guard case .object(let object)? = JSONValue.from(try JSONSerialization.jsonObject(with: try #require(data))) else {
            Issue.record("not a JSON object"); return [:]
        }
        return object
    }

    private func detail(_ text: String) throws -> [String: JSONValue] { try json(Data(text.utf8)) }

    // MARK: Tests

    @Test("going back uploads a copy of the chosen version, checks it, puts it live and records it")
    func goesBack() async throws {
        let (dir, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeCloudflare()
        try PublishedHeaders.record("/*\n  X-Frame-Options: DENY\n", in: dir)
        let entry = try await goBack(fake, dir, chosen).get()

        #expect(PublishedHeaders.load(from: dir) == nil, "the kept headers are the last publish's, not this version's")
        #expect(fake.paths() == [
            "GET /client/v4/accounts/acct/workers/scripts/my-site/versions/v1",
            "GET /client/v4/accounts/acct/workers/scripts/my-site/content/v2",
            "POST /client/v4/accounts/acct/workers/scripts/my-site/assets-upload-session",
            "POST /client/v4/accounts/acct/workers/scripts/my-site/versions",
            "GET /client/v4/accounts/acct/workers/scripts/my-site/versions/v3",
            "POST /client/v4/accounts/acct/workers/scripts/my-site/deployments",
        ])
        #expect(fake.request("GET", "/content/v2")?.url?.query == "version=v1")

        // The session asked for the manifest recorded for v1.
        let session = try json(fake.request("POST", "/assets-upload-session")?.httpBody)
        #expect(session["manifest"] == .object(["/index.html": .object(["hash": .string("home1"), "size": .int(10)])]))

        // The upload re-sends both modules byte for byte, after the metadata.
        let upload = try #require(fake.request("POST", "/versions"))
        let boundary = try #require(MultipartFormData.boundary(fromContentType: upload.value(forHTTPHeaderField: "Content-Type") ?? ""))
        let uploadBody = try #require(upload.httpBody)
        let parts = try #require(MultipartFormData.parse(uploadBody, boundary: boundary))
        #expect(parts.map(\.name) == ["metadata", "worker.js.map", "worker.js"])
        #expect(parts[2] == MultipartPart(name: "worker.js", filename: "worker.js", contentType: "application/javascript+module", data: Self.workerJS))
        let metadata = try json(parts[0].data)
        #expect(metadata["main_module"] == .string("worker.js"))
        #expect(metadata["keep_bindings"] == .array([.string("secret_key"), .string("secret_text")]))
        // The version itself doesn't claim the site went back; only the deployment does.
        #expect(metadata["annotations"] == .object([
            "workers/message": .string("Copy of version v1, for going back"), "workers/tag": .string("anglesite")]))

        let deploy = try json(fake.request("POST", "/deployments")?.httpBody)
        #expect(deploy["versions"] == .array([.object(["version_id": .string("v3"), "percentage": .int(100)])]))
        #expect(deploy["annotations"] == .object(["workers/message": .string("Went back to the version from December 1")]))

        #expect(entry.versionID == "v3")
        #expect(entry.deploymentID == "d3")
        #expect(entry.origin == .wentBack)
        #expect(entry.restoredFrom == "v1")
        #expect(entry.sourceCommit == "c1")
        #expect(entry.assetManifest == "v1", "a reference to v1's manifest, not a copy")
        #expect(entry.changedPages == ["/"], "against v2, which was live")
        let store = PublishHistoryStore(configDirectory: dir)
        #expect(await store.entries().map(\.versionID) == ["v1", "v2", "v3"])
        #expect(await store.manifest(for: entry) == ["/index.html": AssetManifestFile(hash: "home1", size: 10)])
    }

    @Test("the upload metadata reproduces the chosen version's settings, routes under their upload name")
    func metadataFromSpike() throws {
        let metadata = try #require(PublishGoBack.uploadMetadata(
            version: try detail(Self.chosenDetail), entrypoint: "worker.js", assetsJWT: "jwt", message: "Went back"))
        // Exactly what the spike sent for a copy whose read-back matched.
        let expected = #"""
        {"annotations":{"workers/message":"Went back","workers/tag":"anglesite"},"assets":{"config":{"base_path":"/","html_handling":"drop-trailing-slash","not_found_handling":"404-page","run_worker_first":["/x/*","/mcp"]},"jwt":"jwt"},"bindings":[{"name":"ASSETS","type":"assets"},{"name":"KV","namespace_id":"kv-id","type":"kv_namespace"},{"name":"PLAIN","text":"v1","type":"plain_text"}],"compatibility_date":"2026-11-01","compatibility_flags":["nodejs_compat"],"keep_bindings":["secret_key","secret_text"],"main_module":"worker.js"}
        """#
        #expect(PublishGoBack.describe(metadata) == expected)
    }

    @Test("a site that an Anglesite with Wrangler published last goes back too: its settings name the Worker (#2081)")
    func publishedBeforeCf() async throws {
        let (dir, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.removeItem(at: CloudflareConfigFile.url(configDirectory: dir))
        let fake = FakeCloudflare()
        #expect(await goBack(fake, dir, chosen) == .failure(.notRestorable))
        try "SITE_NAME=My Site\nCF_PROJECT_NAME=my-site\n".write(
            to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        _ = try await goBack(fake, dir, chosen).get()
        #expect(fake.request("POST", "/deployments")?.url?.path.contains("/scripts/my-site/") == true)
    }

    @Test("a site published with cf declares every Durable Object class that Cloudflare holds for it (#2081)")
    func durableObjects() async throws {
        let (dir, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: dir) }
        try CloudflareConfigFile.write(
            "    name: \"my-site\",\n    exports: {\n      ActivityPubObject: exports.durableObject({ storage: \"sqlite\" }),\n    },\n", configDirectory: dir)
        let fake = FakeCloudflare()
        fake.namespaces = #"""
        [{"id":"n1","name":"my-site_SolidPodObject","script":"my-site","class":"SolidPodObject","use_sqlite":true},
         {"id":"n2","name":"my-site_ActivityPubObject","script":"my-site","class":"ActivityPubObject","use_sqlite":true},
         {"id":"n3","name":"other_Counter","script":"other","class":"Counter","use_sqlite":false}]
        """#
        // Cloudflare may say which classes and which migration a version came with; neither is a setting to match.
        fake.copyDetail = Self.copyDetail.replacingOccurrences(
            of: #""script_runtime":{"#, with: #""script_runtime":{"migration_tag":"v2","exports":{"SolidPodObject":{}},"#)
        try #require(fake.copyDetail != Self.copyDetail)
        _ = try await goBack(fake, dir, chosen).get()

        let upload = try #require(fake.request("POST", "/versions"))
        let boundary = try #require(MultipartFormData.boundary(fromContentType: upload.value(forHTTPHeaderField: "Content-Type") ?? ""))
        let body = try #require(upload.httpBody)
        let parts = try #require(MultipartFormData.parse(body, boundary: boundary))
        let live: JSONValue = .object(["type": .string("durable-object"), "storage": .string("sqlite")])
        #expect(try json(parts[0].data)["exports"] == .object(["ActivityPubObject": live, "SolidPodObject": live]))
    }

    @Test("a copy matches when only secrets and where it came from differ, and not when routes are lost")
    func comparison() throws {
        let chosen = PublishGoBack.comparableResources(of: try detail(Self.chosenDetail))
        #expect(chosen == PublishGoBack.comparableResources(of: try detail(Self.copyDetail)))
        #expect(chosen != PublishGoBack.comparableResources(of: try detail(Self.copyWithoutRoutes)))
    }

    @Test("a copy that doesn't match is never put live")
    func mismatchNotDeployed() async throws {
        let (dir, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeCloudflare()
        fake.copyDetail = Self.copyWithoutRoutes
        let logs = LogCenter()
        #expect(await goBack(fake, dir, chosen, logs: logs) == .failure(.failed))
        #expect(fake.request("POST", "/deployments") == nil)
        #expect(await logs.snapshot().contains {
            $0.text.contains("doesn't match version v1") && $0.text.contains("differs in: script_runtime.assets\n")
        })
        #expect(await PublishHistoryStore(configDirectory: dir).entries().count == 2)
    }

    @Test("a secret then that isn't one today stops going back: the old code would lose it")
    func secretNoLongerASecret() async throws {
        let (dir, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeCloudflare()
        fake.chosenDetail = Self.chosenDetail.replacingOccurrences(
            of: #"{"name":"PLAIN","text":"v1","type":"plain_text"}"#,
            with: #"{"name":"PLAIN","text":"v1","type":"plain_text"},{"name":"TOKEN","type":"secret_text"}"#)
        let logs = LogCenter()
        #expect(await goBack(fake, dir, chosen, logs: logs) == .failure(.failed))
        #expect(fake.request("POST", "/deployments") == nil)
        #expect(await logs.snapshot().contains { $0.text.contains("secret TOKEN") })
    }

    @Test("a Worker that's gone (renamed or deleted) isn't mistaken for a version that's gone")
    func workerGone() async throws {
        let (dir, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeCloudflare()
        fake.chosenStatus = 404
        fake.scriptExists = false
        #expect(await goBack(fake, dir, chosen) == .failure(.notRestorable))
    }

    @Test("the mismatch log names each differing key")
    func differingKeys() {
        let a: JSONValue = .object(["script": .object(["etag": .string("1")]), "script_runtime": .object(["usage_model": .string("standard"), "x": .int(1)])])
        let b: JSONValue = .object(["script": .object(["etag": .string("1")]), "script_runtime": .object(["usage_model": .string("bundled"), "x": .int(1)]), "extra": .bool(true)])
        #expect(PublishGoBack.differingKeys(a, b) == ["extra", "script_runtime.usage_model"])
        #expect(PublishGoBack.differingKeys(a, a).isEmpty)
    }

    @Test("files Cloudflare no longer holds stop going back before anything is uploaded")
    func filesNoLongerKept() async throws {
        let (dir, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeCloudflare()
        fake.buckets = #"[["home1"]]"#
        #expect(await goBack(fake, dir, chosen) == .failure(.filesNoLongerKept))
        #expect(fake.request("POST", "/versions") == nil)
    }

    @Test("a version Cloudflare no longer keeps")
    func versionNoLongerKept() async throws {
        let (dir, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeCloudflare()
        fake.chosenStatus = 404
        #expect(await goBack(fake, dir, chosen) == .failure(.versionNoLongerKept))
    }

    @Test("Cloudflare's refusals map to what the owner is told", arguments: [
        (400, 10021, PublishGoBack.Failure.settingsChanged),
        (422, 10021, PublishGoBack.Failure.settingsChanged),
        (429, 971, PublishGoBack.Failure.failed),
        (409, 10000, PublishGoBack.Failure.failed),
        (400, 10220, PublishGoBack.Failure.failed),
        (403, 10000, PublishGoBack.Failure.signInNeeded),
        (500, 10013, PublishGoBack.Failure.failed),
    ])
    func refusals(status: Int, code: Int, expected: PublishGoBack.Failure) async throws {
        let (dir, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeCloudflare()
        fake.uploadResponse = (status, #"{"success":false,"errors":[{"code":\#(code),"message":"refused"}],"result":null}"#)
        #expect(await goBack(fake, dir, chosen) == .failure(expected))
        #expect(fake.request("POST", "/deployments") == nil)
    }

    @Test("no connection")
    func offline() async throws {
        let (dir, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeCloudflare()
        fake.transportError = URLError(.notConnectedToInternet)
        #expect(await goBack(fake, dir, chosen) == .failure(.offline))
    }

    @Test("a version without a recorded file list, or without the account, can't be gone back to")
    func notRestorable() async throws {
        let (dir, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeCloudflare()
        var noManifest = chosen
        noManifest.assetManifest = nil
        #expect(await goBack(fake, dir, noManifest) == .failure(.notRestorable))
        #expect(await goBack(fake, dir, chosen, accountID: nil) == .failure(.notRestorable))
        #expect(fake.paths().isEmpty)
    }

    @Test("multipart bodies round-trip byte for byte, including CRLFs inside a part")
    func multipart() throws {
        let parts = [
            MultipartPart(name: "metadata", contentType: "application/json", data: Data("{}".utf8)),
            MultipartPart(name: "worker.js", filename: "worker.js", contentType: "application/javascript+module", data: Self.workerJS),
            MultipartPart(name: "blob", filename: "a \"quoted\" name", data: Data([0, 13, 10, 45, 45, 255])),
        ]
        let body = MultipartFormData.build(parts, boundary: "b0undary")
        #expect(MultipartFormData.parse(body, boundary: "b0undary") == parts)
        #expect(MultipartFormData.boundary(fromContentType: "multipart/form-data; boundary=\"b0undary\"") == "b0undary")
        #expect(MultipartFormData.boundary(fromContentType: "application/json") == nil)
        #expect(MultipartFormData.parse(Data("junk".utf8), boundary: "b0undary") == nil)
    }
}
