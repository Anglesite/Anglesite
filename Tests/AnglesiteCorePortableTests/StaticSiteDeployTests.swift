// Portable target: the scripts are the guest's own, and they run here with a stand-in `cf`.
import Foundation
import Testing
import AnglesiteSiteModel
import AnglesiteTestSupport
@testable import AnglesiteCore

@Suite("Static site publish with cf (#2081)")
struct StaticSiteDeployTests {
    private static let filesOnly = "export default defineConfig({\n  worker: {\n    name: \"news\",\n  },\n});\n"
    private static let withWorker =
        "export default defineConfig({\n  worker: {\n    name: \"news\",\n    entrypoint: \"../../worker/worker.ts\",\n  },\n});\n"

    /// A site's package with `config` in its `Config/`.
    private static func makeSite(config: String?, kind: AnglesitePackage.SiteKind = .anglesite) throws -> AnglesitePackage {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("static-deploy-\(UUID().uuidString).anglesite", isDirectory: true)
        let (package, _) = try AnglesitePackage.createSkeleton(at: url, displayName: "News", kind: kind)
        if let config { try CloudflareConfigFile.write(config, configDirectory: package.configURL) }
        return package
    }

    /// Installs a `cf` that says where it runs, with what, and what it can see.
    private static func installTools(in site: URL, buildStatus: Int = 0) throws {
        let bin = site.appendingPathComponent("node_modules/.bin/cf")
        let plugin = site.appendingPathComponent("node_modules/@cloudflare/vite-plugin/package.json")
        let worker = site.appendingPathComponent(StaticSiteWorker.entryPath)
        for file in [bin, plugin, worker] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try "{}".write(to: plugin, atomically: true, encoding: .utf8)
        try "export default {};\n".write(to: worker, atomically: true, encoding: .utf8)
        let key = CloudflareInvocation.deploySecretsEnvironmentKey
        try """
            #!/bin/sh
            echo "$(basename "$PWD"): cf $*"
            echo "secrets:${\(key)-none} token:${CLOUDFLARE_API_TOKEN-none} stdin:$(cat)"
            if [ "$1" = build ]; then exit \(buildStatus); fi
            """.write(to: bin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
    }

    /// Not `Process.waitUntilExit()`, which can wait for ever on Linux.
    private static func run(_ argv: [String], in site: URL, secrets: String? = nil) async throws -> (status: Int32, output: String) {
        var environment = ["PATH": "/usr/bin:/bin", "CLOUDFLARE_API_TOKEN": "tok"]
        environment[CloudflareInvocation.deploySecretsEnvironmentKey] = secrets
        let result = try await ProcessSupervisor.shared.run(
            source: "test", executable: URL(fileURLWithPath: "/usr/bin/env"), arguments: argv, environment: environment,
            currentDirectoryURL: site, logCenter: LogCenter())
        return (result.exitCode, result.stdout)
    }

    /// Runs the two guest commands of a static site's publish in the site's own directory.
    private static func publish(_ package: AnglesitePackage, secrets: String? = nil) async throws -> (status: Int32, output: String) {
        let staging = try #require(CloudflareInvocation.staticSiteStagingArgv(configDirectory: package.configURL))
        try #require(await run(staging, in: package.sourceURL).status == 0)
        let deploy = ContainerDeployExecutor.guestArgv(
            for: .deploy, siteDirectory: package.sourceURL, configDirectory: package.configURL)
        return try await run(deploy + ["--message", "2 changes"], in: package.sourceURL, secrets: secrets)
    }

    private static func fixture(_ name: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/StaticSite"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test("a site with a Worker is bundled first, without the token or the secrets, then deployed as built")
    func workerSite() async throws {
        let package = try Self.makeSite(config: Self.withWorker)
        defer { try? FileManager.default.removeItem(at: package.url) }
        try Self.installTools(in: package.sourceURL)

        let result = try await Self.publish(package, secrets: #"{"K":"k$y'1"}"#)

        #expect(result.status == 0)
        #expect(result.output == """
            worker: cf build
            secrets:none token:none stdin:
            worker: cf deploy --no-provision --force --prebuilt --message 2 changes --secrets-file /dev/stdin
            secrets:none token:tok stdin:{"K":"k$y'1"}

            """)
        // `Fixtures/StaticSite/` is the project that `check-static-worker.sh` builds with the real `cf`.
        let project = package.sourceURL.appendingPathComponent(CloudflareConfigFile.staticSiteDirectory)
        for name in ["package.json", "vite.config.ts"] {
            #expect(try String(contentsOf: project.appendingPathComponent(name), encoding: .utf8) == Self.fixture(name))
        }
        #expect(try String(contentsOf: project.appendingPathComponent("cloudflare.config.ts"), encoding: .utf8) == Self.withWorker)
        #expect(FileManager.default.fileExists(atPath: project.appendingPathComponent("node_modules/.bin/cf").path))
    }

    @Test("the classes that only an earlier Worker had are staged as code beside the configuration (#2685)")
    func keptClasses() async throws {
        let config = try CloudflareConfigScript.render(try #require(WorkerComposition.compose(
            siteName: "news", workers: [], heldDurableObjectClasses: ["RemoteStorageObject", "WebAuthnObject"]).staticSiteWorker))
        let package = try Self.makeSite(config: config)
        defer { try? FileManager.default.removeItem(at: package.url) }
        try Self.installTools(in: package.sourceURL)

        #expect(try await Self.publish(package).status == 0)

        let project = package.sourceURL.appendingPathComponent(CloudflareConfigFile.staticSiteDirectory)
        #expect(try String(contentsOf: project.appendingPathComponent("kept-classes.ts"), encoding: .utf8)
            == Self.fixture("kept-classes.ts"))
    }

    @Test("a site with only files is deployed from dist, with nothing to bundle, also after it had a Worker")
    func filesOnlySite() async throws {
        let package = try Self.makeSite(config: Self.withWorker)
        defer { try? FileManager.default.removeItem(at: package.url) }
        try Self.installTools(in: package.sourceURL)
        _ = try await Self.publish(package)
        try CloudflareConfigFile.write(Self.filesOnly, configDirectory: package.configURL)

        let result = try await Self.publish(package)

        #expect(result.output == """
            worker: cf deploy --no-provision --force ../../dist --message 2 changes
            secrets:none token:tok stdin:

            """)
    }

    @Test("a Worker that doesn't build is never deployed")
    func failedBundle() async throws {
        let package = try Self.makeSite(config: Self.withWorker)
        defer { try? FileManager.default.removeItem(at: package.url) }
        try Self.installTools(in: package.sourceURL, buildStatus: 7)
        let result = try await Self.publish(package)
        #expect(result.status == 7)
        #expect(!result.output.contains("cf deploy"))
    }

    @Test("a site without cf's packages, or with Astro's Cloudflare adapter, stops with a reason that the owner sees", .enabled(if: HostPlatform.isPOSIX, "runs the container's script"))
    func stops() async throws {
        let package = try Self.makeSite(config: Self.withWorker)
        defer { try? FileManager.default.removeItem(at: package.url) }
        func reason() async throws -> String? {
            let result = try await Self.publish(package)
            return CloudflareInvocation.stopReason(exitCode: result.status, output: result.output)
        }
        #expect(try await reason() == CloudflareInvocation.cfMissingReason)
        try Self.installTools(in: package.sourceURL)
        #expect(try await reason() == nil)
        // #2773: a feature needs the Worker, and the site has none.
        let worker = package.sourceURL.appendingPathComponent(StaticSiteWorker.entryPath)
        try FileManager.default.moveItem(at: worker, to: worker.appendingPathExtension("away"))
        #expect(try await reason() == CloudflareInvocation.staticSiteWorkerMissingReason)
        #expect(OwnerPhrasing.operationKind(for: CloudflareInvocation.staticSiteWorkerMissingReason) == .unknown)
        try FileManager.default.moveItem(at: worker.appendingPathExtension("away"), to: worker)
        let modules = package.sourceURL.appendingPathComponent("node_modules")
        try FileManager.default.removeItem(at: modules.appendingPathComponent("@cloudflare/vite-plugin"))
        #expect(try await reason() == CloudflareInvocation.cfMissingReason)
        // #2776: the app left the plugin out of the site's packages, so a restart doesn't bring it.
        let packageJSON = package.sourceURL.appendingPathComponent("package.json")
        try Data(#"{ "devDependencies": { "cf": "1.2.0", "vite": "^6.0.0" } }"#.utf8).write(to: packageJSON)
        #expect(try await reason() == CloudflareInvocation.staticSiteBundlerLeftOutReason)
        try Data(#"{ "devDependencies": { "@cloudflare/vite-plugin": "2.2.0" } }"#.utf8).write(to: packageJSON)
        #expect(try await reason() == CloudflareInvocation.cfMissingReason)
        try FileManager.default.createDirectory(
            at: modules.appendingPathComponent("@astrojs/cloudflare"), withIntermediateDirectories: true)
        #expect(try await reason() == CloudflareInvocation.staticSiteAdapterReason)
        #expect(CloudflareInvocation.stopReason(exitCode: 2, output: "cf's own failure") == nil)
    }

    @Test("a cf step runs the site's own cf, and a missing one stops the publish")
    func cfStep() async throws {
        let package = try Self.makeSite(config: nil)
        defer { try? FileManager.default.removeItem(at: package.url) }
        let argv = ContainerDeployExecutor.guestArgv(
            for: .cfSubcommand(args: ["d1", "create", "--name", "news $(id)"]),
            siteDirectory: package.sourceURL, configDirectory: package.configURL)
        let missing = try await Self.run(argv, in: package.sourceURL)
        #expect(missing.status == CloudflareInvocation.cfMissingExitCode)
        #expect(missing.output.contains(CloudflareInvocation.cfMissingReason))
        try Self.installTools(in: package.sourceURL)
        #expect(try await Self.run(argv, in: package.sourceURL).output.contains("cf d1 create --name news $(id)\n"))
    }

    @Test("only the deploy stages the site's Cloudflare settings, and stops when there are none")
    func staging() async throws {
        let package = try Self.makeSite(config: Self.filesOnly)
        defer { try? FileManager.default.removeItem(at: package.url) }
        let control = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable), execResult: .init(exitCode: 0, stdout: "", stderr: ""))
        let executor = ContainerDeployExecutor(
            control: control, siteID: "news", configDirectory: package.configURL, logCenter: LogCenter())
        for step in [DeployStep.build, .preflight, .cfSubcommand(args: ["d1", "list"])] {
            _ = await executor.run(step: step, siteDirectory: package.sourceURL, environment: [:], source: "test")
        }
        #expect(await control.execCalls.count == 3)
        _ = await executor.run(step: .deploy, siteDirectory: package.sourceURL, environment: [:], source: "test")
        #expect(await control.execCalls.dropFirst(3).first?.argv
            == CloudflareInvocation.staticSiteStagingArgv(configDirectory: package.configURL))
        #expect(await control.execCalls.count == 5)

        try FileManager.default.removeItem(at: CloudflareConfigFile.url(configDirectory: package.configURL))
        let result = await executor.run(step: .deploy, siteDirectory: package.sourceURL, environment: [:], source: "test")
        #expect(result.exitCode == nil)
        #expect(result.output == CloudflareInvocation.staticSiteConfigMissingReason)
        #expect(await control.execCalls.count == 5)
    }

    @Test("an EmDash publish tells cf to replace the live version only after going back to an earlier one")
    func replacesGoneBackVersion() async throws {
        let package = try Self.makeSite(config: "// the Worker\n", kind: .emdash)
        defer { try? FileManager.default.removeItem(at: package.url) }
        let control = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable), execResult: .init(exitCode: 0, stdout: "", stderr: ""))
        let executor = ContainerDeployExecutor(
            control: control, siteID: "news", configDirectory: package.configURL, logCenter: LogCenter())
        let history = PublishHistoryStore(configDirectory: package.configURL)
        func deployArguments(after origin: PublishHistoryEntry.Origin) async throws -> [String] {
            try await history.append(
                PublishHistoryEntry(versionID: UUID().uuidString, deploymentID: "d", publishedAt: Date(), sourceCommit: "c", origin: origin),
                manifest: nil)
            _ = await executor.run(step: .deploy, siteDirectory: package.sourceURL, environment: [:], source: "test")
            return try #require(await control.execCalls.last?.argv)
        }
        #expect(try await deployArguments(after: .edit).last == "sh")
        #expect(try await deployArguments(after: .wentBack).last == "--force")
        #expect(try await deployArguments(after: .edit).last == "sh")
    }

    /// As `cf` 1.2.0 answers with no terminal when Cloudflare has no Worker of that name.
    private static let workerNotFound =
        #"{"error":{"kind":"api","message":"This Worker does not exist on your account.","status":404,"errors":[{"code":10007,"message":"This Worker does not exist on your account."}],"messages":[]}}"#

    @Test("a failed cf step answers with cf's message and Cloudflare's error code, not a line of JSON")
    func cfFailure() async throws {
        let package = try Self.makeSite(config: nil)
        defer { try? FileManager.default.removeItem(at: package.url) }
        let executor = ContainerDeployExecutor(
            control: FakeLocalContainerControl(
                startResult: .failure(.virtualizationUnavailable),
                execResult: .init(exitCode: 1, stdout: "", stderr: "\n\(Self.workerNotFound)\n")),
            siteID: "news", configDirectory: package.configURL, logCenter: LogCenter())
        let listed = await executor.run(
            step: .cfSubcommand(args: ["workers", "secrets", "list", "--worker", "news"]),
            siteDirectory: package.sourceURL, environment: [:], source: "test")
        #expect(listed == .init(exitCode: 1, output: "[10007] This Worker does not exist on your account."))
        // A Worker that isn't there yet holds no secrets: a first publish goes on.
        #expect(EmDashDeployTarget.secretNames(in: listed).failure == nil)

        #expect(CloudflareInvocation.cfFailureText(#"{"error":{"kind":"transport","message":"fetch failed"}}"#) == "fetch failed")
        #expect(CloudflareInvocation.cfFailureText("node: not found\n") == "node: not found\n")
    }

    // MARK: Local preview

    @Test("the local preview runs the site's Worker with local data, in a directory outside the site that is kept")
    func localPreview() async throws {
        let package = try Self.makeSite(config: nil)
        defer { try? FileManager.default.removeItem(at: package.url) }
        try Self.installTools(in: package.sourceURL)
        let site = package.sourceURL.path, directory = package.url.appendingPathComponent("dev").path
        let workers = [WorkerDescriptor(
            id: "indieauth", displayName: "IndieAuth", description: "d", group: "identity",
            binding: .settingsActivated, resources: .init(needsD1: true, needsKV: true, needsR2: false))]
        let staging = try CloudflareInvocation.localWorkerStagingArgv(
            siteName: "news", workers: workers, siteRoot: site, directory: directory)

        for start in 1...2 {
            try #require(await Self.run(staging, in: package.url).status == 0)
            // What `cf` keeps between starts.
            let data = URL(fileURLWithPath: directory).appendingPathComponent(".cloudflare/state")
            if start == 1 { try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true) }
            #expect(FileManager.default.fileExists(atPath: data.path))
            let result = try await Self.run(
                CloudflareInvocation.localWorkerArgv(directory: directory, port: 8787), in: package.url)
            #expect(result.status == 0)
            #expect(result.output.hasPrefix("dev: cf dev --port 8787 --strictPort --host 127.0.0.1\n"))
        }

        let config = try String(contentsOfFile: "\(directory)/cloudflare.config.ts", encoding: .utf8)
        #expect(config.contains("entrypoint: \"\(site)/worker/worker.ts\""))
        #expect(config.contains("AUTH_DB: bindings.d1({ name: \"news-social\", id: \"local\" })"))
        #expect(config.contains("SOCIAL_KV: bindings.kv({ id: \"local\" })"))
        let vite = try String(contentsOfFile: "\(directory)/vite.config.ts", encoding: .utf8)
        #expect(vite.contains("publicDir: \"\(site)/dist\""))
        // Not the default in `node_modules`, which is the site's own and in use by `astro dev`.
        #expect(vite.contains("cacheDir: \".vite\""))
        #expect(try FileManager.default.contentsOfDirectory(atPath: site).contains(".cloudflare") == false)
    }

    @Test("the local preview says what to do when cf or its Vite plugin isn't installed yet")
    func localPreviewWithoutCf() async throws {
        let package = try Self.makeSite(config: nil)
        defer { try? FileManager.default.removeItem(at: package.url) }

        for removed in ["node_modules/@cloudflare/vite-plugin", "node_modules/.bin/cf"] {
            try Self.installTools(in: package.sourceURL)
            try FileManager.default.removeItem(at: package.sourceURL.appendingPathComponent(removed))
            let result = try await Self.run(
                CloudflareInvocation.localWorkerArgv(directory: package.sourceURL.path, port: 8787), in: package.url)
            #expect(result.status == CloudflareInvocation.cfMissingExitCode, "\(removed)")
            #expect(result.output == CloudflareInvocation.localWorkerToolMissingReason + "\n", "\(removed)")
        }
    }

    @Test("a site with no feature that runs code has no Worker to preview")
    func noLocalWorker() {
        #expect(throws: CloudflareInvocation.LocalWorkerError.noWorker) {
            try CloudflareInvocation.localWorkerStagingArgv(siteName: "news", workers: [], siteRoot: "/site", directory: "/dev")
        }
    }

    // MARK: Source upload

    @Test("the source upload names the bucket and the key as arguments, never as script text")
    func sourceUpload() async throws {
        let package = try Self.makeSite(config: nil)
        defer { try? FileManager.default.removeItem(at: package.url) }
        try await SiteConfigStore(configDirectory: package.configURL).update { $0.sourceBundleBucket = "news-src" }

        let argv = ContainerDeployExecutor.guestArgv(
            for: .bundleUpload, siteDirectory: package.sourceURL, configDirectory: package.configURL)

        #expect(argv.suffix(2) == ["sh", "news-src"])
        #expect(argv[2].hasSuffix(
            "&& node_modules/.bin/cf r2 objects put \"source/$1.tar.gz\" --bucket-name \"$1\" --file /tmp/source-bundle.tar.gz </dev/null"))
    }
}
