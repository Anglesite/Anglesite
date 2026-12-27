import AnglesiteSiteModel
import AnglesiteTestSupport
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AnglesiteCore

/// Sharing a copy of the site with a link, without a change to the live site (#2781).
@Suite("DraftSharing (#2781)")
struct DraftSharingTests {
    private static let link = "https://k7mq2w9xbd-my-site.example.workers.dev"
    /// What `cf previews deploy` 1.2.0 prints on stdout.
    private static func printed(urls: [String]) -> String {
        let list = urls.map { "\"\($0)\"" }.joined(separator: ", ")
        return """
            {
              "type": "preview",
              "version": 1,
              "preview_id": "p1",
              "preview_name": "k7mq2w9xbd",
              "preview_slug": "k7mq2w9xbd",
              "preview_urls": [\(list)],
              "deployment_id": "d1",
              "deployment_urls": []
            }
            """
    }

    // MARK: Fakes

    /// Runs nothing: answers each step, and keeps what it was asked.
    private actor FakeExecutor: DeployExecutor {
        private(set) var steps: [String] = []
        private(set) var uploads: [(config: String, name: String, environment: [String: String])] = []
        private(set) var claimedPaths: [String] = []
        let buildExit: Int32
        let scan: String
        let upload: DeployStepResult?
        /// Runs as the build starts.
        let onBuild: @Sendable () -> Void

        init(
            buildExit: Int32 = 0, scan: String = #"{"version":1,"ok":true,"failures":[],"warnings":[]}"#,
            upload: DeployStepResult? = .init(
                exitCode: 0, output: DraftSharingTests.printed(urls: [DraftSharingTests.link])),
            onBuild: @escaping @Sendable () -> Void = {}
        ) {
            self.buildExit = buildExit
            self.scan = scan
            self.upload = upload
            self.onBuild = onBuild
        }

        func run(step: DeployStep, siteDirectory: URL, environment: [String: String], source: String) async -> DeployStepResult {
            steps.append("\(step)")
            switch step {
            case .build:
                onBuild()
                return .init(exitCode: buildExit, output: "")
            case .preflight: return .init(exitCode: 0, output: scan)
            default: return .init(exitCode: 0, output: "")
            }
        }

        func runBuildWithClaimManifest(
            siteDirectory: URL, environment: [String: String], source: String, claimManifest: WellKnownClaimManifest
        ) async -> WellKnownBuildSeamOutcome {
            claimedPaths = claimManifest.entries.map(\.path)
            return .completed(
                await run(step: .build, siteDirectory: siteDirectory, environment: environment, source: source),
                WellKnownBuildSeamResult())
        }

        func uploadDraft(
            config: String, previewName: String, environment: [String: String], source: String
        ) async -> DeployStepResult? {
            steps.append("draft")
            uploads.append((config, previewName, environment))
            return upload
        }
    }

    /// Answers the calls that sharing makes, and keeps them.
    private final class FakeCloudflare: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [String] = []
        var workerExists = true
        /// The status of every answer.
        var status = 200
        var offline = false
        /// One JSON object per page of the list.
        var pages = ["[]"]

        /// Method and path, with the query of a list.
        func calls() -> [String] { lock.withLock { requests } }
        /// The calls that aren't reads.
        func changes() -> [String] { calls().filter { !$0.hasPrefix("GET ") } }

        var client: HTTPCloudflareClient {
            HTTPCloudflareClient(transport: { [self] request in
                let url = request.url!
                let path = url.path.replacingOccurrences(of: "/client/v4", with: "")
                let method = request.httpMethod ?? "GET"
                lock.withLock { requests.append("\(method) \(path)") }
                if offline { throw URLError(.notConnectedToInternet) }
                func reply(_ status: Int, _ body: String) -> (Data, HTTPURLResponse) {
                    (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
                }
                let refusal = #"{"success":false,"errors":[{"code":10000,"message":"refused"}],"result":null}"#
                guard status == 200 else { return reply(status, refusal) }
                switch (method, path) {
                case ("GET", "/accounts"):
                    return reply(200, #"{"success":true,"result":[{"id":"acct"}]}"#)
                case ("GET", "/accounts/acct/workers/scripts/my-site/versions"):
                    return workerExists ? reply(200, #"{"success":true,"result":{"items":[]}}"#) : reply(404, refusal)
                case ("GET", "/accounts/acct/workers/workers/my-site/previews"):
                    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                    let page = query.first { $0.name == "page" }?.value.flatMap(Int.init) ?? 1
                    return reply(200, """
                        {"success":true,"result":\(pages[page - 1]),"result_info":{"page":\(page),"total_pages":\(pages.count)}}
                        """)
                case ("DELETE", let path) where path.hasPrefix("/accounts/acct/workers/workers/my-site/previews/"):
                    return path.hasSuffix("/gone") ? reply(404, refusal) : reply(200, #"{"success":true,"result":null}"#)
                default:
                    return reply(500, refusal)
                }
            })
        }
    }

    // MARK: Site

    /// A published site whose Worker has a database, storage and code.
    private static func site(
        _ kind: AnglesitePackage.SiteKind = .anglesite, published: Bool = true
    ) async throws -> (package: AnglesitePackage, site: DraftSharing.Site) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("draft-\(UUID().uuidString).anglesite", isDirectory: true)
        let (package, _) = try AnglesitePackage.createSkeleton(at: url, displayName: "News", kind: kind)
        try CloudflareConfigFile.write(liveConfig, configDirectory: package.configURL)
        if published {
            await CloudflareDeployTarget.persistWorkerDeployed(configDirectory: package.configURL)
            try DeployedRoutesSnapshot.save(["/", "/menu/"], to: package.configURL)
        }
        return (package, .init(id: "s", sourceDirectory: package.sourceURL, configDirectory: package.configURL))
    }

    private static let liveConfig = """
        import { bindings, defineConfig } from "cf/config";

        export default defineConfig({
          worker: {
            name: "my-site",
            entrypoint: "../../worker/worker.ts",
            env: {
              AUTH_DB: bindings.d1({ name: "my-site-social", id: "live-db" }),
              KV: bindings.kv({ id: "live-kv" }),
              MEDIA: bindings.r2({ name: "live-media" }),
            },
          },
        });

        """

    private static func sharing(
        _ cloudflare: FakeCloudflare = FakeCloudflare(), token: String? = "token", logs: LogCenter = LogCenter()
    ) -> DraftSharing {
        DraftSharing(tokenSource: { token }, client: cloudflare.client, templateDirectory: { nil }, logCenter: logs)
    }

    /// Everything in the package's `Config/` and `Source/`, by path.
    private static func contents(of package: AnglesitePackage) throws -> [String: Data] {
        var files: [String: Data] = [:]
        for root in [package.configURL, package.sourceURL] {
            for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
                files["\(root.lastPathComponent)/\(path)"] = FileManager.default.contents(
                    atPath: root.appendingPathComponent(path).path)
            }
        }
        return files
    }

    // MARK: The live site

    @Test("a draft is built and checked like a publish, and nothing that runs can change the live site")
    func liveSiteStays() async throws {
        let (package, site) = try await Self.site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        let cloudflare = FakeCloudflare()
        let executor = FakeExecutor()
        let before = try Self.contents(of: package)

        let draft = try await Self.sharing(cloudflare).share(site, wellKnownClaims: [], executor: executor).get()

        #expect(draft.id == "p1")
        #expect(draft.url?.absoluteString == Self.link)
        #expect(await executor.steps == ["build", "preflight", "draft"], "and never a deploy")
        #expect(cloudflare.changes().isEmpty)
        #expect(try Self.contents(of: package) == before, "no history, routes, address or settings")
    }

    @Test("a draft's configuration names the site's Worker, and has no code, bindings or secrets")
    func configuration() async throws {
        let (package, site) = try await Self.site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        let executor = FakeExecutor()

        _ = try await Self.sharing().share(site, wellKnownClaims: [], executor: executor).get()

        let upload = try #require(await executor.uploads.first)
        #expect(upload.config.hasPrefix("import { defineConfig } from \"cf/config\";\n"))
        #expect(upload.config.contains("    name: \"my-site\",\n"))
        for key in ["entrypoint", "env", "exports", "triggers", "runWorkerFirst", "live-"] {
            #expect(!upload.config.contains(key))
        }
        #expect(upload.environment["CLOUDFLARE_API_TOKEN"] == "token")
        #expect(upload.environment["CLOUDFLARE_ACCOUNT_ID"] == "acct")
        #expect(upload.environment[CloudflareInvocation.deploySecretsEnvironmentKey] == nil)
    }

    @Test("a site that the pre-deploy check refuses is never uploaded")
    func refusedByTheCheck() async throws {
        let (package, site) = try await Self.site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        let executor = FakeExecutor(scan: #"{"version":1,"ok":false,"failures":[{"category":"pii-email","message":"An email address is on the page.","remediation":"Remove it."}],"warnings":[]}"#)

        let result = await Self.sharing().share(site, wellKnownClaims: [], executor: executor)

        guard case .failure(.blocked(let failures)) = result else {
            Issue.record("expected a refusal, got \(result)")
            return
        }
        #expect(failures.map(\.category) == [.piiEmail])
        #expect(await executor.steps == ["build", "preflight"])
    }

    @Test("the check knows the addresses that the site's Worker answers")
    func claims() async throws {
        let (package, site) = try await Self.site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        let executor = FakeExecutor()
        let claim = WorkerRouteClaims.OwnedClaim(
            owner: "webfinger",
            claim: WorkerRouteClaim(path: "/.well-known/webfinger", match: .exact, methods: ["GET"], handler: "handler"))

        _ = try await Self.sharing().share(site, wellKnownClaims: [claim], executor: executor).get()

        #expect(await executor.claimedPaths.contains("webfinger"))
    }

    // MARK: What stops it

    @Test("a site that was never published, or whose Worker is gone, isn't shared: cf would make the Worker")
    func notPublished() async throws {
        let (package, site) = try await Self.site(published: false)
        defer { try? FileManager.default.removeItem(at: package.url) }
        let cloudflare = FakeCloudflare()
        let executor = FakeExecutor()

        #expect(await Self.sharing(cloudflare).share(site, wellKnownClaims: [], executor: executor) == .failure(.notPublished))
        #expect(cloudflare.calls().isEmpty)

        await CloudflareDeployTarget.persistWorkerDeployed(configDirectory: package.configURL)
        cloudflare.workerExists = false
        #expect(await Self.sharing(cloudflare).share(site, wellKnownClaims: [], executor: executor) == .failure(.notPublished))
        #expect(await executor.steps.isEmpty)
        #expect(cloudflare.changes().isEmpty)
    }

    @Test("an EmDash site isn't shared")
    func emDash() async throws {
        let (package, site) = try await Self.site(.emdash)
        defer { try? FileManager.default.removeItem(at: package.url) }
        let executor = FakeExecutor()
        #expect(await Self.sharing().share(site, wellKnownClaims: [], executor: executor) == .failure(.emDashSite))
        #expect(await Self.sharing().drafts(of: site) == .failure(.emDashSite))
        #expect(await executor.steps.isEmpty)
    }

    @Test("no sign-in, a refused one and no connection each have their own failure")
    func signInAndConnection() async throws {
        let (package, site) = try await Self.site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        #expect(await Self.sharing(token: nil).drafts(of: site) == .failure(.signInNeeded))
        let refused = FakeCloudflare()
        refused.status = 403
        #expect(await Self.sharing(refused).drafts(of: site) == .failure(.signInNeeded))
        #expect(await Self.sharing(refused).delete("p1", of: site) == .signInNeeded)
        let offline = FakeCloudflare()
        offline.offline = true
        #expect(await Self.sharing(offline).drafts(of: site) == .failure(.offline))
    }

    @Test("a site that doesn't build, and one that the owner stops, are never uploaded")
    func stops() async throws {
        let (package, site) = try await Self.site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        let broken = FakeExecutor(buildExit: 1)
        #expect(await Self.sharing().share(site, wellKnownClaims: [], executor: broken)
            == .failure(.buildFailed(detail: "npm run build failed (exit 1)")))
        #expect(await broken.steps == ["build"])

        let gate = PublishCancellation()
        let stopped = FakeExecutor(onBuild: { gate.requestCancel() })
        let result = await PublishCancellation.$current.withValue(gate) {
            await Self.sharing().share(site, wellKnownClaims: [], executor: stopped)
        }
        #expect(result == .failure(.canceled))
        #expect(await stopped.steps == ["build"])
    }

    @Test("a draft with no workers.dev address is deleted, because nobody can open it", arguments: [
        [], ["https://draft.example.com"], ["http://a.workers.dev"], ["https://workers.dev.example.com"],
    ])
    func noLink(urls: [String]) async throws {
        let (package, site) = try await Self.site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        let cloudflare = FakeCloudflare()
        let executor = FakeExecutor(upload: .init(exitCode: 0, output: Self.printed(urls: urls)))

        #expect(await Self.sharing(cloudflare).share(site, wellKnownClaims: [], executor: executor) == .failure(.noLink))

        let name = try #require(await executor.uploads.first?.name)
        #expect(cloudflare.changes() == ["DELETE /accounts/acct/workers/workers/my-site/previews/\(name)"])
    }

    @Test("a failed upload leaves no half-made draft, and says why")
    func failedUpload() async throws {
        let (package, site) = try await Self.site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        let cloudflare = FakeCloudflare()
        let executor = FakeExecutor(upload: .init(exitCode: 1, output: "[10000] Too many files"))
        #expect(await Self.sharing(cloudflare).share(site, wellKnownClaims: [], executor: executor)
            == .failure(.failed(detail: "[10000] Too many files (exit code 1)")))
        #expect(cloudflare.changes().count == 1)
    }

    // MARK: The drafts that exist

    @Test("the list has every page of drafts, and leaves out one that nothing was uploaded to")
    func list() async throws {
        let (package, site) = try await Self.site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        let cloudflare = FakeCloudflare()
        cloudflare.pages = [
            #"[{"id":"p2","name":"b","urls":["https://b.example.com","https://b-my-site.example.workers.dev"],"created_on":"2026-12-26T10:00:00.5Z","deployed_on":"2026-12-26T10:00:05Z"},{"id":"p0","name":"empty","urls":[],"created_on":"2026-12-26T09:00:00Z","deployed_on":null}]"#,
            #"[{"id":"p1","name":"a","urls":[],"created_on":"2026-12-25T10:00:00Z","deployed_on":"2026-12-25T10:00:05Z"}]"#,
        ]

        let drafts = try await Self.sharing(cloudflare).drafts(of: site).get()

        #expect(drafts.map(\.id) == ["p2", "p1"])
        #expect(drafts.map(\.url?.host) == ["b-my-site.example.workers.dev", nil])
        #expect(cloudflare.changes().isEmpty)
    }

    @Test("deleting removes that one draft, and one that's already gone counts as deleted", arguments: ["p1", "gone"])
    func delete(id: String) async throws {
        let (package, site) = try await Self.site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        let cloudflare = FakeCloudflare()
        #expect(await Self.sharing(cloudflare).delete(id, of: site) == nil)
        #expect(cloudflare.changes() == ["DELETE /accounts/acct/workers/workers/my-site/previews/\(id)"])
    }

    // MARK: Names and output

    @Test("each draft's name is its own, and fits in one DNS label with the longest Worker name")
    func names() {
        let names = (0..<200).map { _ in DraftSharing.newPreviewName() }
        #expect(Set(names).count == names.count)
        for name in names {
            #expect(name.count + 1 + WorkerSiteName.maxLength <= 63)
            #expect(name.range(of: "^[a-z][a-z0-9]{9}$", options: .regularExpression) != nil)
        }
    }

    @Test("output without a preview is no draft")
    func unreadableOutput() {
        #expect(DraftSharing.draft(fromUploadOutput: "") == nil)
        #expect(DraftSharing.draft(fromUploadOutput: "Uploaded") == nil)
        #expect(DraftSharing.draft(fromUploadOutput: "a warning\n" + Self.printed(urls: [Self.link]))?.id == "p1")
    }

    // MARK: The guest's command

    /// Runs the upload's own script in a site with a `cf` that says what it was asked, and the
    /// configuration that it read.
    private static func runScript(
        in package: AnglesitePackage, installed: Bool = true
    ) async throws -> (status: Int32, output: String) {
        let home = package.url.appendingPathComponent("home", isDirectory: true)
        let cf = home.appendingPathComponent("publish-tool/node_modules/cf/bin/cf")
        if installed {
            try FileManager.default.createDirectory(at: cf.deletingLastPathComponent(), withIntermediateDirectories: true)
            try """
                #!/bin/sh
                echo "$(basename "$PWD"): cf $*"
                echo "stdin:$(cat) delegation:$CF_DELEGATION"
                ls -A
                cat cloudflare.config.ts
                """.write(to: cf, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cf.path)
        }
        let result = try await ProcessSupervisor.shared.run(
            source: "test", executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: CloudflareInvocation.draftUploadArgv(
                config: try DraftSharing.config(workerName: "my-site"), previewName: "k7mq2w9xbd"),
            environment: ["PATH": "/usr/bin:/bin", "ANGLESITE_HOME": home.path],
            currentDirectoryURL: package.sourceURL, logCenter: LogCenter())
        return (result.exitCode, result.stdout)
    }

    @Test("the script runs only `cf previews deploy`, on the built files, away from the live site's configuration",
          .enabled(if: HostPlatform.isPOSIX, "runs the container's script"))
    func script() async throws {
        let (package, _) = try await Self.site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        // What a publish and an earlier draft left behind.
        for directory in [CloudflareConfigFile.staticSiteDirectory, CloudflareInvocation.draftDirectory] {
            let url = package.sourceURL.appendingPathComponent(directory, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Self.liveConfig.write(to: url.appendingPathComponent("cloudflare.config.ts"), atomically: true, encoding: .utf8)
            try "{}".write(to: url.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        }

        let result = try await Self.runScript(in: package)

        #expect(result.status == 0)
        #expect(result.output == """
            draft: cf previews deploy ../../dist --preview-name k7mq2w9xbd
            stdin: delegation:1
            cloudflare.config.ts
            node_modules
            \(try DraftSharing.config(workerName: "my-site"))
            """)
        #expect(!CloudflareInvocation.draftUploadScript.contains("cf\" deploy"))
    }

    @Test("a site without cf, or with Astro's Cloudflare adapter, stops with a reason",
          .enabled(if: HostPlatform.isPOSIX, "runs the container's script"))
    func scriptStops() async throws {
        let (package, _) = try await Self.site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        let missing = try await Self.runScript(in: package, installed: false)
        #expect(CloudflareInvocation.stopReason(exitCode: missing.status, output: missing.output)
            == CloudflareInvocation.toolMissingReason)
        try FileManager.default.createDirectory(
            at: package.sourceURL.appendingPathComponent("node_modules/@astrojs/cloudflare"), withIntermediateDirectories: true)
        let adapter = try await Self.runScript(in: package)
        #expect(CloudflareInvocation.stopReason(exitCode: adapter.status, output: adapter.output)
            == CloudflareInvocation.staticSiteAdapterReason)
    }

    @Test("the container gets the token and the account, and nothing else from the environment")
    func guestEnvironment() async throws {
        let (package, _) = try await Self.site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        let failure = #"{"error":{"message":"Request failed","errors":[{"code":10000,"message":"Authentication error"}]}}"#
        let control = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: .init(exitCode: 1, stdout: "", stderr: failure))
        let executor = ContainerDeployExecutor(
            control: control, siteID: "s", configDirectory: package.configURL, logCenter: LogCenter())

        let result = await executor.uploadDraft(
            config: "config", previewName: "k7mq2w9xbd",
            environment: ["CLOUDFLARE_API_TOKEN": "t", "CLOUDFLARE_ACCOUNT_ID": "a",
                          CloudflareInvocation.deploySecretsEnvironmentKey: "{}", "HOME": "/"],
            source: "test")

        #expect(result == DeployStepResult(exitCode: 1, output: "[10000] Authentication error"))
        let calls = await control.execCalls
        #expect(calls.map(\.argv) == [CloudflareInvocation.draftUploadArgv(config: "config", previewName: "k7mq2w9xbd")])
        #expect(calls.first?.env == ["CLOUDFLARE_API_TOKEN": "t", "CLOUDFLARE_ACCOUNT_ID": "a"])
    }
}
