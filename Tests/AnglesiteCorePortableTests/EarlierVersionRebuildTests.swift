import AnglesiteSiteModel
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

/// Going back to a version whose files Cloudflare no longer has (#2483).
@Suite("EarlierVersionRebuild (#2483)")
struct EarlierVersionRebuildTests {
    private static let commit = String(repeating: "e", count: 40)
    private static let rebuiltFiles: AssetManifest = ["/index.html": .init(hash: "rebuilt", size: 12)]
    private static let deployed = """
        Uploaded my-site (1.2 sec)
        Deployed my-site triggers (0.3 sec)
          https://my-site.example.workers.dev
        Current Version ID: v3
        """

    /// Runs nothing: answers each step, and keeps what it was asked.
    private actor FakeExecutor: DeployExecutor {
        private(set) var steps: [String] = []
        private(set) var deployEnvironment: [String: String] = [:]
        private(set) var claimedPaths: [String] = []
        let buildExit: Int32
        let scan: String
        /// The files that the earlier version has under `public/.well-known/`.
        let wellKnownFiles: [String]
        let deployed: String

        init(
            buildExit: Int32 = 0, scan: String = #"{"version":1,"ok":true,"failures":[],"warnings":[]}"#,
            wellKnownFiles: [String] = [], deployed: String = EarlierVersionRebuildTests.deployed
        ) {
            self.deployed = deployed
            self.wellKnownFiles = wellKnownFiles
            self.buildExit = buildExit
            self.scan = scan
        }

        func run(step: DeployStep, siteDirectory: URL, environment: [String: String], source: String) async -> DeployStepResult {
            switch step {
            case .build:
                steps.append("build")
                return .init(exitCode: buildExit, output: "")
            case .preflight:
                steps.append("preflight")
                return .init(exitCode: 0, output: scan)
            case .deploy:
                steps.append("deploy")
                deployEnvironment = environment
                return .init(exitCode: 0, output: deployed)
            default:
                steps.append("\(step)")
                return .init(exitCode: 0, output: "")
            }
        }

        /// Checks the version's own files, as `scripts/well-known.ts` does in the checkout.
        func runBuildWithClaimManifest(
            siteDirectory: URL, environment: [String: String], source: String, claimManifest: WellKnownClaimManifest
        ) async -> WellKnownBuildSeamOutcome {
            claimedPaths = claimManifest.entries.map(\.path)
            let collisions = claimedPaths.filter(wellKnownFiles.contains)
            guard collisions.isEmpty else {
                steps.append("collision")
                return .completed(
                    .init(exitCode: 1, output: ""),
                    WellKnownBuildSeamResult(findings: collisions.map { .init(path: $0, message: "\($0) has two owners") }))
            }
            return .completed(
                await run(step: .build, siteDirectory: siteDirectory, environment: environment, source: source),
                WellKnownBuildSeamResult())
        }

        func assetManifest(siteDirectory: URL, source: String) async -> AssetManifest? { EarlierVersionRebuildTests.rebuiltFiles }
        func builtHeaders(source: String) async -> String? { "/*\n  X-Frame-Options: DENY\n" }
        func publishedCommit() async -> String? { EarlierVersionRebuildTests.commit }
    }

    private func site(_ kind: AnglesitePackage.SiteKind = .anglesite) async throws -> (AnglesitePackage, PublishHistoryEntry) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("rebuild-\(UUID().uuidString).anglesite", isDirectory: true)
        let (package, _) = try AnglesitePackage.createSkeleton(at: url, displayName: "News", kind: kind)
        try CloudflareConfigFile.write("    name: \"my-site\",\n", configDirectory: package.configURL)
        try DeployedRoutesSnapshot.save(["/", "/menu/"], to: package.configURL)
        // The source bundle is the current work's, so going back must not replace it.
        try await SiteConfigStore(configDirectory: package.configURL).update { $0.sourceBundleBucket = "bundles" }
        let store = PublishHistoryStore(configDirectory: package.configURL)
        let chosen = try await store.append(
            PublishHistoryEntry(versionID: "v1", deploymentID: "d1", publishedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                sourceCommit: Self.commit, origin: .edit),
            manifest: ["/index.html": .init(hash: "home1", size: 10)])
        try await store.append(
            PublishHistoryEntry(versionID: "v2", deploymentID: "d2", publishedAt: Date(timeIntervalSince1970: 1_800_000_600),
                                sourceCommit: "c2", origin: .edit),
            manifest: ["/index.html": .init(hash: "home2", size: 11)])
        return (package, chosen)
    }

    private func rebuild(_ logs: LogCenter = LogCenter(), showsDeployment: Bool = true) -> EarlierVersionRebuild {
        let target = CloudflareDeployTarget(
            tokenSource: { nil },
            // Checks for a publish of the current work, which going back doesn't make.
            workerScriptNamesSource: { _ in ["my-site"] },
            accountIDSource: { _ in "acct" },
            publishHistoryRecorder: PublishHistoryRecorder(
                latestDeployment: { _, _, _ in
                    guard showsDeployment else { return nil }
                    return WorkerDeploymentSummary(deploymentID: "d3", versionID: "v3", createdOn: Date(timeIntervalSince1970: 1_800_001_200))
                },
                sessionNeedsFiles: { _, _, _, _ in false }, sleep: { _ in }, logCenter: logs))
        return EarlierVersionRebuild(target: target, templateDirectory: { nil }, logCenter: logs)
    }

    private func request(
        _ package: AnglesitePackage, _ entry: PublishHistoryEntry, claims: [WorkerRouteClaims.OwnedClaim] = []
    ) -> EarlierVersionRebuild.Request {
        .init(siteID: "s", siteDirectory: package.sourceURL, configDirectory: package.configURL, apiToken: "token",
              entry: entry, message: "Went back to the version from December 1", wellKnownClaims: claims)
    }

    @Test("it builds, checks and publishes the version, and records it as a go-back with files of its own",
          arguments: [AnglesitePackage.SiteKind.anglesite, .emdash])
    func goesBack(kind: AnglesitePackage.SiteKind) async throws {
        let (package, chosen) = try await site(kind)
        defer { try? FileManager.default.removeItem(at: package.url) }
        let executor = FakeExecutor()

        #expect(await rebuild().run(request(package, chosen), executor: executor) == nil)

        #expect(await executor.steps == ["build", "preflight", "deploy"], "and no source bundle")
        let environment = await executor.deployEnvironment
        #expect(environment["CLOUDFLARE_API_TOKEN"] == "token")
        #expect(environment[DeployVersionMessage.environmentKey] == "Went back to the version from December 1")

        let store = PublishHistoryStore(configDirectory: package.configURL)
        let entries = await store.entries()
        let newest = try #require(entries.last)
        #expect(newest.versionID == "v3")
        #expect(newest.origin == .wentBack)
        #expect(newest.restoredFrom == "v1")
        #expect(newest.sourceCommit == Self.commit)
        #expect(await store.manifest(for: newest) == Self.rebuiltFiles)
        let live = try #require(EarlierVersions.rows(from: entries).first { $0.isLive })
        #expect(live.id == "v1")
        #expect(live.isRebuilt)
        #expect(DeployedRoutesSnapshot.load(from: package.configURL) == ["/", "/menu/"], "the current work's routes stay")
    }

    @Test("a version that is live is recorded even when Cloudflare doesn't show it, so Resume Publishing still asks")
    func unseenDeployment() async throws {
        let (package, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: package.url) }

        #expect(await rebuild(showsDeployment: false).run(request(package, chosen), executor: FakeExecutor()) == nil)

        let entries = await PublishHistoryStore(configDirectory: package.configURL).entries()
        #expect(entries.map(\.versionID) == ["v1", "v2", "v3"], "the ID that `cf deploy` printed")
        #expect(EarlierVersions.isGoneBack(in: entries))
        let live = try #require(EarlierVersions.rows(from: entries).first { $0.isLive })
        #expect(live.id == "v1")
        #expect(live.isRebuilt)
        #expect(ResumeDecision.decide(entries: entries, hasNewerWork: true)
            == .ask(liveVersionDate: chosen.publishedAt, restoring: Self.commit))
    }

    @Test("a version that is live counts as gone back when `cf` prints no address, and is recorded")
    func noAddress() async throws {
        let (package, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        let executor = FakeExecutor(deployed: "Current Version ID: v3")

        #expect(await rebuild().run(request(package, chosen), executor: executor) == nil)

        let newest = try #require(await PublishHistoryStore(configDirectory: package.configURL).entries().last)
        #expect(newest.versionID == "v3")
        #expect(newest.origin == .wentBack)
        #expect(newest.restoredFrom == "v1")
    }

    @Test("a version with a file at a /.well-known/ address that the site's Worker answers never goes live")
    func wellKnownCollision() async throws {
        let (package, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        let claims = try Self.webfingerClaims()
        let executor = FakeExecutor(wellKnownFiles: ["webfinger"])

        #expect(await rebuild().run(request(package, chosen, claims: claims), executor: executor) == .rebuildRefused)

        #expect(await executor.steps == ["collision"])
        #expect(await PublishHistoryStore(configDirectory: package.configURL).entries().count == 2)
    }

    @Test("a /.well-known/ file of the current work doesn't stop a version without it")
    func currentWellKnownFile() async throws {
        let (package, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        let directory = package.sourceURL.appendingPathComponent("public/.well-known", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: directory.appendingPathComponent("webfinger"))
        let executor = FakeExecutor()

        #expect(await rebuild().run(request(package, chosen, claims: try Self.webfingerClaims()), executor: executor) == nil)

        #expect(await executor.claimedPaths.contains("webfinger"))
    }

    @Test("the claims are those of the workers that the last publish deployed")
    func publishedClaims() throws {
        let claims = try Self.webfingerClaims()
        #expect(claims.contains { $0.owner == "webfinger" && $0.claim.path == "/.well-known/webfinger" })
        #expect(claims.contains { $0.owner == WorkerComposition.apiCatalogOwnerID })
        #expect(!claims.contains { $0.claim.path == "/not-well-known" })
        #expect(try DeployCoordinator.publishedWellKnownClaims(
            settings: SiteSettings(activeWorkerIDs: ["webfinger"]), catalog: Self.catalog, issuesEnabled: true).isEmpty,
            "turned on, but not published yet")
    }

    private static let catalog = [WorkerDescriptor(
        id: "webfinger", displayName: "WebFinger", description: "", group: "social", binding: .settingsActivated,
        resources: .init(needsD1: false, needsKV: false, needsR2: false),
        routes: ["/.well-known/webfinger", "/not-well-known"].map {
            WorkerRouteClaim(path: $0, match: .exact, methods: ["GET"], handler: "handler")
        })]

    private static func webfingerClaims() throws -> [WorkerRouteClaims.OwnedClaim] {
        try DeployCoordinator.publishedWellKnownClaims(
            settings: SiteSettings(lastDeployedWorkerIDs: ["webfinger"]), catalog: catalog, issuesEnabled: false)
    }

    @Test("a version that the pre-deploy check refuses never goes live")
    func refused() async throws {
        let (package, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        let executor = FakeExecutor(scan: #"{"version":1,"ok":false,"failures":[{"category":"pii-email","message":"An email address is on the page.","remediation":"Remove it."}],"warnings":[]}"#)
        let logs = LogCenter()

        #expect(await rebuild(logs).run(request(package, chosen), executor: executor) == .rebuildRefused)

        #expect(await executor.steps == ["build", "preflight"])
        #expect(await PublishHistoryStore(configDirectory: package.configURL).entries().count == 2)
        #expect(await logs.snapshot().contains { $0.text.contains("An email address is on the page.") })
    }

    @Test("a version that no longer builds leaves the live site as it is")
    func doesNotBuild() async throws {
        let (package, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        let executor = FakeExecutor(buildExit: 1)
        let logs = LogCenter()

        #expect(await rebuild(logs).run(request(package, chosen), executor: executor) == .rebuildFailed)

        #expect(await executor.steps == ["build"])
        #expect(await PublishHistoryStore(configDirectory: package.configURL).entries().count == 2)
        #expect(await logs.snapshot().contains { $0.text.contains("npm run build failed (exit 1)") })
    }

    @Test("only a version that Cloudflare no longer has is built again, and only from a recorded commit")
    func applies() async throws {
        let failures: [PublishGoBack.Failure] = [
            .notRestorable, .versionNoLongerKept, .filesNoLongerKept, .settingsChanged, .signInNeeded, .offline, .failed]
        #expect(failures.filter(\.isMissingFromCloudflare) == [.versionNoLongerKept, .filesNoLongerKept])

        let (package, chosen) = try await site()
        defer { try? FileManager.default.removeItem(at: package.url) }
        #expect(rebuild().checkout(for: chosen, siteDirectory: package.sourceURL)?.commit == Self.commit)
        var unknown = chosen
        unknown.sourceCommit = nil
        #expect(rebuild().checkout(for: unknown, siteDirectory: package.sourceURL) == nil)
    }

    @Test("the check's own files, the packages and the Worker stay today's; on an EmDash site, all of the app's files do")
    func currentPaths() async throws {
        let template = try templateRoot()
        let (plain, _) = try await site()
        defer { try? FileManager.default.removeItem(at: plain.url) }
        let paths = EarlierVersionRebuild.currentPaths(siteDirectory: plain.sourceURL, templateDirectory: template)
        for path in ["scripts", "src/lib", "worker", "utm-codes.json", "forms.json", "package.json", "package-lock.json", "astro.config.ts"] {
            #expect(paths.contains(path), "\(path)")
        }
        #expect(!paths.contains { $0.hasPrefix("src/pages") || $0.hasPrefix("src/content") || $0 == "src" })

        let (emdash, _) = try await site(.emdash)
        defer { try? FileManager.default.removeItem(at: emdash.url) }
        let appOwned = TemplateScriptsManifest.appOwnedFiles(templateRoot: template, sourceDirectory: emdash.sourceURL).map(\.sitePath)
        let kept = EarlierVersionRebuild.currentPaths(siteDirectory: emdash.sourceURL, templateDirectory: template)
        #expect(appOwned.contains("src/worker.ts"))
        #expect(appOwned.allSatisfy { path in kept.contains { path == $0 || path.hasPrefix($0 + "/") } })
        #expect(Set(kept).count == kept.count)
    }
}
