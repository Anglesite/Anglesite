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

    /// Where the tests' container keeps what the app brings: `ANGLESITE_HOME` in ``run(_:in:secrets:)``.
    private static func home(for site: URL) -> URL {
        site.deletingLastPathComponent().appendingPathComponent("home", isDirectory: true)
    }

    /// Installs two of `cf`, the site's and the app's own, that say which they are, where they run,
    /// with what, and what they can see.
    private static func installTools(in site: URL, buildStatus: Int = 0) throws {
        try installTool("cf", at: site.appendingPathComponent("node_modules/.bin/cf"), buildStatus: buildStatus)
        try installTool("app's cf", at: home(for: site).appendingPathComponent("publish-tool/node_modules/cf/bin/cf"))
        let plugin = site.appendingPathComponent("node_modules/@cloudflare/vite-plugin/package.json")
        let worker = site.appendingPathComponent(StaticSiteWorker.entryPath)
        for file in [plugin, worker] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try "{}".write(to: plugin, atomically: true, encoding: .utf8)
        try "export default {};\n".write(to: worker, atomically: true, encoding: .utf8)
    }

    private static func installTool(_ name: String, at bin: URL, buildStatus: Int = 0) throws {
        try FileManager.default.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
        let key = CloudflareInvocation.deploySecretsEnvironmentKey
        try """
            #!/bin/sh
            echo "$(basename "$PWD"): \(name) $*"
            if [ "\(name)" != cf ] && [ -z "$CF_DELEGATION" ]; then echo "would hand over to the site's cf"; fi
            echo "secrets:${\(key)-none} token:${CLOUDFLARE_API_TOKEN-none} stdin:$(cat)"
            if [ "$1" = build ]; then exit \(buildStatus); fi
            """.write(to: bin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
    }

    /// Not `Process.waitUntilExit()`, which can wait for ever on Linux.
    private static func run(_ argv: [String], in site: URL, secrets: String? = nil) async throws -> (status: Int32, output: String) {
        var environment = ["PATH": "/usr/bin:/bin", "CLOUDFLARE_API_TOKEN": "tok"]
        environment[CloudflareInvocation.deploySecretsEnvironmentKey] = secrets
        environment["ANGLESITE_HOME"] = home(for: site).path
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
            publish: app's cf deploy --prebuilt --no-provision --force --message 2 changes --secrets-file /dev/stdin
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
            worker: app's cf deploy ../../dist --no-provision --force --message 2 changes
            secrets:none token:tok stdin:

            """)
        // Its `cloudflare.config.ts` imports `cf/config`, which must come from the app's copy too.
        // The site's packages have no such file here. (`ln -s` makes a copy in the shell on Windows.)
        let modules = package.sourceURL.appendingPathComponent(CloudflareConfigFile.staticSiteDirectory + "/node_modules")
        #expect(try String(contentsOf: modules.appendingPathComponent("cf/bin/cf"), encoding: .utf8).contains("app's cf"))
    }

    @Test("a Worker that doesn't build is never deployed")
    func failedBundle() async throws {
        let package = try Self.makeSite(config: Self.withWorker)
        defer { try? FileManager.default.removeItem(at: package.url) }
        try Self.installTools(in: package.sourceURL, buildStatus: 7)
        let result = try await Self.publish(package)
        // Not the build's own status: the app then took this for an upload that Cloudflare refused.
        #expect(CloudflareInvocation.stopReason(exitCode: result.status, output: result.output)
            == CloudflareInvocation.staticSiteWorkerBuildFailedReason)
        #expect(OwnerPhrasing.operationKind(for: CloudflareInvocation.staticSiteWorkerBuildFailedReason) == .buildFailed)
        #expect(!result.output.contains("deploy"))
    }

    @Test("a site without cf's packages, or with Astro's Cloudflare adapter, stops with a reason that the owner sees", .enabled(if: HostPlatform.isPOSIX, "runs the container's script"))
    func stops() async throws {
        let package = try Self.makeSite(config: Self.withWorker)
        defer { try? FileManager.default.removeItem(at: package.url) }
        func reason() async throws -> String? {
            let result = try await Self.publish(package)
            return CloudflareInvocation.stopReason(exitCode: result.status, output: result.output)
        }
        #expect(try await reason() == CloudflareInvocation.toolMissingReason)
        try Self.installTools(in: package.sourceURL)
        #expect(try await reason() == nil)
        let siteTool = package.sourceURL.appendingPathComponent("node_modules/.bin/cf")
        try FileManager.default.moveItem(at: siteTool, to: siteTool.appendingPathExtension("away"))
        #expect(try await reason() == CloudflareInvocation.cfMissingReason)
        try FileManager.default.moveItem(at: siteTool.appendingPathExtension("away"), to: siteTool)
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

    @Test("a cf step runs the app's own cf, away from the site's directory, and a missing one stops the publish")
    func cfStep() async throws {
        let package = try Self.makeSite(config: nil)
        defer { try? FileManager.default.removeItem(at: package.url) }
        let argv = ContainerDeployExecutor.guestArgv(
            for: .cfSubcommand(args: ["d1", "create", "--name", "news $(id)"]),
            siteDirectory: package.sourceURL, configDirectory: package.configURL)
        let missing = try await Self.run(argv, in: package.sourceURL)
        #expect(missing.status == CloudflareInvocation.toolMissingExitCode)
        #expect(missing.output.contains(CloudflareInvocation.toolMissingReason))
        try Self.installTools(in: package.sourceURL)
        #expect(try await Self.run(argv, in: package.sourceURL).output == """
            publish-tool: app's cf d1 create --name news $(id)
            secrets:none token:tok stdin:

            """)
        // The migrations are in the site, so their directory gets its whole path. The shell on Windows
        // has more than one way to write the start of it.
        let migrations = ContainerDeployExecutor.guestArgv(
            for: .cfSubcommand(args: ["d1", "migrations", "apply", "db", "--dir", "worker/migrations"]),
            siteDirectory: package.sourceURL, configDirectory: package.configURL)
        let applied = try await Self.run(migrations, in: package.sourceURL).output
        #expect(applied.contains("app's cf d1 migrations apply db --dir "))
        #expect(applied.contains("/\(package.url.lastPathComponent)/Source/worker/migrations\n"))
    }

    @Test("an EmDash build is deployed with the app's own cf, from a directory with nothing else of the site",
          .enabled(if: HostPlatform.isPOSIX, "runs the container's script"))
    func prebuiltDirectory() async throws {
        let package = try Self.makeSite(config: nil)
        defer { try? FileManager.default.removeItem(at: package.url) }
        try Self.installTools(in: package.sourceURL)
        let tool = Self.home(for: package.sourceURL).appendingPathComponent("publish-tool/node_modules/cf/bin/cf")
        try "#!/bin/sh\nfind . -type f\necho \"$*\"\nexit 9\n".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let headers = package.sourceURL.appendingPathComponent(".cloudflare/output/v1/workers/default/assets/_headers")
        try FileManager.default.createDirectory(at: headers.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "/*\n".write(to: headers, atomically: true, encoding: .utf8)
        try "".write(to: package.sourceURL.appendingPathComponent("cloudflare.config.ts"), atomically: true, encoding: .utf8)

        let result = try await Self.run(
            ["sh", "-c", CloudflareInvocation.deployScript, "sh", "--message", "m"], in: package.sourceURL)

        #expect(result.status == 9)
        #expect(result.output == """
            ./.cloudflare/output/v1/workers/default/assets/_headers
            deploy --prebuilt --no-provision --message m

            """)
        // The domain check reads it after the publish.
        #expect(FileManager.default.fileExists(atPath: headers.path))
    }

    @Test("check-static-worker.sh gets the tool ready with the script that a publish runs")
    func toolFixture() throws {
        #expect(try Self.fixture("prepare-tool.sh") == CloudflareInvocation.prepareTool)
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
            "&& cd \"$tool\" && export CF_DELEGATION=1 && \"$cf\" r2 objects put \"source/$1.tar.gz\" --bucket-name \"$1\" --file /tmp/source-bundle.tar.gz </dev/null"))
    }
}
