import Testing
import Foundation
import AnglesiteTestSupport
@testable import AnglesiteCore

@Suite("ContainerDeployExecutor")
struct ContainerDeployExecutorTests {

    // MARK: Helpers

    /// `configDirectory` defaults to a location with no `Config/wrangler.toml`, so the #1084/#1960
    /// staging exec never runs unless a test opts in by pointing at a directory that has one.
    private func makeExecutor(
        fake: FakeLocalContainerControl,
        siteID: String = "site-abc",
        configDirectory: URL = URL(fileURLWithPath: "/host/no-config-\(UUID().uuidString)", isDirectory: true),
        logCenter: LogCenter = LogCenter()
    ) -> ContainerDeployExecutor {
        ContainerDeployExecutor(control: fake, siteID: siteID, configDirectory: configDirectory, logCenter: logCenter)
    }

    private static let noConfigDirectory = URL(fileURLWithPath: "/host/no-config", isDirectory: true)

    /// The `.wrangler` step's argv (#2081): the guest script that picks `cf deploy --prebuilt` or
    /// `wrangler deploy` from the build's layout, with `$0` filled.
    private static let deployArgv = ["sh", "-c", WranglerInvocation.deployScript, "sh"]

    private func fakePassing(lines: [String] = []) -> FakeLocalContainerControl {
        FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(exitCode: 0, stdout: "ok", stderr: ""),
            execStdoutLines: lines
        )
    }

    // MARK: - argv mapping

    @Test("wrangler step sends correct argv")
    func wranglerArgv() async {
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake)
        _ = await executor.run(
            step: .wrangler,
            siteDirectory: Self.emdashSource,
            environment: ["CLOUDFLARE_API_TOKEN": "tok123"],
            source: "deploy:site-abc"
        )
        let calls = await fake.execCalls
        #expect(calls.count == 1)
        #expect(calls[0].argv == Self.deployArgv)
    }

    // MARK: - Publish history (#2213)

    @Test("wrangler step carries the deploy message as --tag and --message, and the env key stays out of the guest")
    func wranglerArgvCarriesDeployMessage() async {
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake)
        _ = await executor.run(
            step: .wrangler,
            siteDirectory: Self.emdashSource,
            environment: ["CLOUDFLARE_API_TOKEN": "tok123", DeployVersionMessage.environmentKey: "Changed /, /menu/"],
            source: "deploy:site-abc"
        )
        let calls = await fake.execCalls
        #expect(calls.count == 1)
        #expect(calls[0].argv == Self.deployArgv + ["--tag", "anglesite", "--message", "Changed /, /menu/"])
        #expect(calls[0].env[DeployVersionMessage.environmentKey] == nil)
    }

    @Test("only the wrangler step gets the deploy message")
    func buildArgvIgnoresDeployMessage() async {
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake)
        _ = await executor.run(
            step: .build,
            siteDirectory: Self.emdashSource,
            environment: [DeployVersionMessage.environmentKey: "Changed /"],
            source: "deploy:site-abc:build"
        )
        #expect(await fake.execCalls.first?.argv == ["npm", "run", "build"])
    }

    @Test("assetManifest runs the template script and reads its manifest, keeping it out of the log")
    func assetManifestSuccess() async {
        let json = #"{"version":1,"directory":"dist","manifest":{"/index.html":{"hash":"abc","size":12}}}"#
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(exitCode: 0, stdout: json, stderr: ""),
            execStdoutLines: [json]
        )
        let logCenter = LogCenter()
        let executor = makeExecutor(fake: fake, logCenter: logCenter)
        let manifest = await executor.assetManifest(
            siteDirectory: Self.emdashSource, source: "deploy:site-abc")
        #expect(manifest == ["/index.html": AssetManifestFile(hash: "abc", size: 12)])
        #expect(await fake.execCalls.first?.argv == ContainerDeployExecutor.assetManifestArgv)
        #expect(await logCenter.snapshot().allSatisfy { !$0.text.contains("\"manifest\"") })
    }

    @Test("assetManifest logs why a publish has no manifest", arguments: [
        ContainerExecResult(exitCode: 2, stdout: "", stderr: "hash-wasm is missing"),
        ContainerExecResult(exitCode: 1, stdout: "", stderr: "_worker.js with no .assetsignore"),
        ContainerExecResult(exitCode: 0, stdout: "not json", stderr: ""),
    ])
    func assetManifestFailureIsLogged(result: ContainerExecResult) async {
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable), execResult: result)
        let logCenter = LogCenter()
        let executor = makeExecutor(fake: fake, logCenter: logCenter)
        let manifest = await executor.assetManifest(
            siteDirectory: Self.emdashSource, source: "deploy:site-abc")
        #expect(manifest == nil)
        let log = await logCenter.snapshot().map(\.text)
        #expect(log.contains { $0.hasPrefix(ContainerDeployExecutor.noManifestPrefix) })
    }

    @Test("build step sends correct argv")
    func buildArgv() async {
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake)
        _ = await executor.run(
            step: .build,
            siteDirectory: Self.emdashSource,
            environment: [:],
            source: "deploy:site-abc:build"
        )
        let calls = await fake.execCalls
        #expect(calls.count == 1)
        #expect(calls[0].argv == ["npm", "run", "build"])
    }

    @Test("preflight step sends correct argv")
    func preflightArgv() async {
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake)
        _ = await executor.run(
            step: .preflight,
            siteDirectory: Self.emdashSource,
            environment: [:],
            source: "deploy:site-abc:preflight"
        )
        let calls = await fake.execCalls
        #expect(calls.count == 1)
        #expect(calls[0].argv == ["npx", "tsx", "scripts/pre-deploy-check.ts", "--json"])
    }

    @Test("wranglerSubcommand argv and env allowlist")
    func wranglerSubcommandArgvAndEnv() {
        let argv = ContainerDeployExecutorTestHook.guestArgv(
            for: .wranglerSubcommand(args: ["d1", "create", "site-social"]),
            siteDirectory: URL(fileURLWithPath: "/tmp/site"), configDirectory: Self.noConfigDirectory)
        #expect(argv == ["npx", "wrangler", "d1", "create", "site-social"])
    }

    @Test("wranglerSubcommand forwards CLOUDFLARE_API_TOKEN in env, but NOT CLOUDFLARE_ACCOUNT_ID")
    func wranglerSubcommandForwardsTokenOnly() async {
        // Unlike `.wrangler`/`.bundleUpload` (which forward both CLOUDFLARE_API_TOKEN and
        // CLOUDFLARE_ACCOUNT_ID — see `wranglerForwardsToken` and #1853), `.wranglerSubcommand`'s
        // allowlist is token-only (`guestEnvAllowlist` in DeployExecutor.swift). This runs through
        // `ContainerDeployExecutor.run` end-to-end (not just `guestArgv`) so a regression that
        // widens the allowlist back to include the account id would actually fail this test.
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake)
        _ = await executor.run(
            step: .wranglerSubcommand(args: ["d1", "create", "site-social"]),
            siteDirectory: Self.emdashSource,
            environment: [
                "CLOUDFLARE_API_TOKEN": "supersecret",
                "CLOUDFLARE_ACCOUNT_ID": "should-not-leak"
            ],
            source: "deploy:site-abc:wranglerSubcommand"
        )
        let env = await fake.execCalls[0].env
        #expect(env["CLOUDFLARE_API_TOKEN"] == "supersecret")
        #expect(env["CLOUDFLARE_ACCOUNT_ID"] == nil)
    }

    @Test("wranglerSubcommand falls back to stderr when stdout is empty")
    func wranglerSubcommandFallsBackToStderrOnEmptyStdout() async {
        // Mirrors a real `wrangler d1 create` failure (e.g. a name conflict) that writes its
        // error to stderr with empty stdout — exactly the case the `.wranglerSubcommand`-only
        // fallback in `ContainerDeployExecutor.run` exists to preserve (see #1821 / the comment
        // just above that `if case .wranglerSubcommand` branch in DeployExecutor.swift).
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(exitCode: 1, stdout: "", stderr: "database already exists")
        )
        let executor = makeExecutor(fake: fake)

        let result = await executor.run(
            step: .wranglerSubcommand(args: ["d1", "create", "site-social"]),
            siteDirectory: Self.emdashSource,
            environment: ["CLOUDFLARE_API_TOKEN": "tok"],
            source: "deploy:site-abc:wranglerSubcommand"
        )

        #expect(result.exitCode == 1)
        #expect(result.output == "database already exists")
    }

    @Test("the stdout-or-stderr fallback does NOT leak into other steps — .wrangler stays stdout-only")
    func wranglerStepStaysStdoutOnlyEvenWithEmptyStdout() async {
        // The safety-critical half of the property: a fallback that leaked into `.wrangler`
        // would risk corrupting `CloudflareDeployTarget.extractDeployedURL`'s input on the real
        // deploy path, since that parser only ever expects stdout. Use a Config/ with no
        // wrangler.toml so the #1084/#1960 staging step is skipped (see
        // `wranglerStepSkipsStagingWhenHostFileMissing`) and the fake's `execResult` is what
        // the main `wrangler deploy` exec call returns.
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(exitCode: 1, stdout: "", stderr: "some stderr noise")
        )
        let executor = makeExecutor(fake: fake)

        let result = await executor.run(
            step: .wrangler,
            siteDirectory: Self.emdashSource,
            environment: ["CLOUDFLARE_API_TOKEN": "tok"],
            source: "deploy:site-abc"
        )

        #expect(result.exitCode == 1)
        #expect(result.output.isEmpty)
    }

    // MARK: - .githubPagesPublish argv (#1015 slice 2a)

    /// A fresh host site directory with `anglesite.json` declaring the given GitHub Pages
    /// owner/repo — mirrors `DeployCommandTests`'s `makeSiteDirectory(...)` helpers for the
    /// Cloudflare-specific config it reads the same way.
    private func makeSiteDirectory(githubPagesOwner owner: String, repo: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var config = DomainConfig()
        config.githubPages = .init(owner: owner, repo: repo)
        try DomainConfigStore(sourceDirectory: dir).save(config)
        return dir
    }

    @Test("ContainerDeployExecutor maps .githubPagesPublish to a git-push argv naming the configured owner/repo")
    func githubPagesPublishArgvNamesConfiguredRepo() throws {
        let siteDir = try makeSiteDirectory(githubPagesOwner: "acme", repo: "my-site-pages")
        defer { try? FileManager.default.removeItem(at: siteDir) }

        let argv = ContainerDeployExecutorTestHook.guestArgv(for: .githubPagesPublish, siteDirectory: siteDir, configDirectory: Self.noConfigDirectory)
        // Owner and repo must be separate positional argv elements (passed as `$1`/`$2` to `sh
        // -c`), not interpolated into the script text — that's what makes it injection-safe (see
        // the adjoining injection test).
        #expect(argv.contains("acme"))
        #expect(argv.contains("my-site-pages"))
        #expect(argv.contains { $0.contains("git push") })
        #expect(argv.contains { $0.contains("$GITHUB_PAGES_TOKEN") })
        // Without `.nojekyll` at the repo root, GitHub Pages' default Jekyll processing drops
        // every underscore-prefixed path — including Astro's `dist/_astro/` asset directory —
        // so a real deploy would silently serve an unstyled, scriptless site.
        #expect(argv.contains { $0.contains(".nojekyll") })
    }

    @Test("ContainerDeployExecutor's .githubPagesPublish argv fails loudly when anglesite.json has no githubPages section")
    func githubPagesPublishArgvFailsWithoutConfig() throws {
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: siteDir) }

        let argv = ContainerDeployExecutorTestHook.guestArgv(for: .githubPagesPublish, siteDirectory: siteDir, configDirectory: Self.noConfigDirectory)
        #expect(argv.contains { $0.contains("exit 1") })
    }

    @Test(
        """
        ContainerDeployExecutor's .githubPagesPublish argv passes owner/repo as positional shell \
        parameters, so shell metacharacters in either cannot execute as commands
        """
    )
    func githubPagesPublishArgvIsSafeAgainstShellInjection() throws {
        // anglesite.json's githubPages section is app-written today, but nothing about guestArgv
        // itself validates its contents — this proves a malformed repo name can't break out of
        // the intended git invocation when the produced argv is actually executed by `sh`, not
        // just that the argv strings "look" quoted. Mirrors DeployCommandTests's
        // bundleUploadArgvIsSafeAgainstShellInjectionInBucketName exactly.
        let markerFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("github-pages-pwned-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: markerFile) }
        #expect(!FileManager.default.fileExists(atPath: markerFile.path))

        let payload = "evil-repo'; touch \(markerFile.path); echo '"
        let siteDir = try makeSiteDirectory(githubPagesOwner: "acme", repo: payload)
        defer { try? FileManager.default.removeItem(at: siteDir) }
        try FileManager.default.createDirectory(
            at: siteDir.appendingPathComponent("dist"), withIntermediateDirectories: true)

        let argv = ContainerDeployExecutorTestHook.guestArgv(for: .githubPagesPublish, siteDirectory: siteDir, configDirectory: Self.noConfigDirectory)
        #expect(argv.contains(payload))

        // Stub `git` on PATH so the script doesn't need a real repo or network — the point is
        // only to observe whether the shell executes the injected `touch`, not whether git itself
        // succeeds. Mirrors the bundle-upload injection test's `tar`/`npx` stubbing.
        let binDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("github-pages-injection-bin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: binDir) }
        let gitStub = binDir.appendingPathComponent("git")
        try "#!/bin/sh\nexit 0\n".write(to: gitStub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gitStub.path)

        // argv is ["sh", "-c", script, "sh", owner, repo] — feed it to a real `sh` exactly as
        // ContainerDeployExecutor would hand it to the guest's exec call.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = Array(argv.dropFirst())
        process.currentDirectoryURL = siteDir
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = binDir.path + ":" + (environment["PATH"] ?? "")
        environment["GITHUB_PAGES_TOKEN"] = "test-token"
        process.environment = environment
        try process.run()
        process.waitUntilExit()

        #expect(
            !FileManager.default.fileExists(atPath: markerFile.path),
            "shell metacharacters in the GitHub Pages repo name executed as commands — injection is not blocked")
    }

    @Test("githubPagesPublish forwards GITHUB_PAGES_TOKEN in env, and nothing else")
    func githubPagesPublishForwardsToken() async {
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake)
        _ = await executor.run(
            step: .githubPagesPublish,
            siteDirectory: Self.emdashSource,
            environment: [
                "GITHUB_PAGES_TOKEN": "supersecret",
                "CLOUDFLARE_API_TOKEN": "should-not-leak",
                "PATH": "/opt/homebrew/bin:/usr/bin"
            ],
            source: "deploy:site-abc"
        )
        let env = await fake.execCalls[0].env
        #expect(env["GITHUB_PAGES_TOKEN"] == "supersecret")
        #expect(env["CLOUDFLARE_API_TOKEN"] == nil)
        #expect(env["PATH"] == nil)
    }

    // MARK: - committed checkout (#2255)

    @Test("a committed executor prepares the checkout once, then runs every step in it")
    func committedWorkTreeRunsInCheckout() async {
        let commit = String(repeating: "c", count: 40)
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(exitCode: 0, stdout: "\(commit)\n", stderr: ""))
        let executor = ContainerDeployExecutor(
            control: fake, siteID: "site-abc", configDirectory: Self.noConfigDirectory,
            logCenter: LogCenter(), workTree: .committed)

        for step in [DeployStep.build, .preflight, .wrangler] {
            _ = await executor.run(step: step, siteDirectory: Self.emdashSource, environment: [:], source: "deploy")
        }

        let calls = await fake.execCalls
        #expect(calls.count == 4)
        // First, once: the checkout, prepared from the preview's working copy.
        #expect(calls[0].argv == PublishCheckout.prepareArgv(path: executor.checkoutPath))
        #expect(calls[0].cwd == "/workspace/site")
        // Then every step in this attempt's own checkout.
        #expect(executor.checkoutPath.hasPrefix("/workspace/publish/"))
        #expect(calls.dropFirst().map(\.cwd) == Array(repeating: executor.checkoutPath, count: 3))
        #expect(calls.dropFirst().map(\.argv) == [["npm", "run", "build"], ["npx", "tsx", "scripts/pre-deploy-check.ts", "--json"], Self.deployArgv])
    }

    @Test("a committed executor refuses to run when the checkout can't be prepared")
    func committedWorkTreeFailureStops() async {
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(exitCode: 128, stdout: "", stderr: "fatal: no upstream"))
        let executor = ContainerDeployExecutor(
            control: fake, siteID: "site-abc", configDirectory: Self.noConfigDirectory,
            logCenter: LogCenter(), workTree: .committed)

        let result = await executor.run(step: .wrangler, siteDirectory: Self.emdashSource, environment: [:], source: "deploy")
        #expect(result.exitCode == nil)
        #expect(result.output.contains("fatal: no upstream"))
        // Nothing was deployed from anywhere else.
        #expect(await fake.execCalls.map(\.argv) == [PublishCheckout.prepareArgv(path: executor.checkoutPath)])
    }

    @Test("each committed executor gets its own checkout, so concurrent attempts never share one")
    func committedExecutorsDontShare() {
        let make = {
            ContainerDeployExecutor(
                control: self.fakePassing(),
                siteID: "site-abc", configDirectory: Self.noConfigDirectory, logCenter: LogCenter(), workTree: .committed)
        }
        #expect(make().checkoutPath != make().checkoutPath)
    }

    @Test("the source bundle carries the history as a git bundle, not the checkout's .git pointer")
    func bundleUploadCarriesHistory() {
        let argv = ContainerDeployExecutorTestHook.guestArgv(for: .bundleUpload, siteDirectory: Self.emdashSource, configDirectory: Self.noConfigDirectory)
        let script = argv.count > 2 ? argv[2] : ""
        #expect(script.contains("git bundle create /tmp/source-history/.git.bundle HEAD"))
        #expect(script.contains("--exclude=.git "))
        #expect(script.contains("-C /tmp/source-history .git.bundle"))
    }

    // MARK: - cwd is always /workspace/site

    @Test("exec always uses /workspace/site as working directory")
    func workingDirectory() async {
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake)
        _ = await executor.run(
            step: .build,
            siteDirectory: Self.emdashSource,
            environment: [:],
            source: "src"
        )
        let calls = await fake.execCalls
        #expect(calls[0].cwd == "/workspace/site")
    }

    // MARK: - CLOUDFLARE_API_TOKEN forwarded, not logged

    @Test("wrangler forwards CLOUDFLARE_API_TOKEN in env")
    func wranglerForwardsToken() async {
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake)
        _ = await executor.run(
            step: .wrangler,
            siteDirectory: Self.emdashSource,
            environment: ["CLOUDFLARE_API_TOKEN": "supersecret"],
            source: "deploy:site-abc"
        )
        let calls = await fake.execCalls
        #expect(calls[0].env["CLOUDFLARE_API_TOKEN"] == "supersecret")
    }

    @Test("host-only env (PATH/HOME/Apple vars) is NOT forwarded into the Linux guest")
    func curatesHostEnvOutOfGuest() async {
        // DeployCommand passes the full host (macOS) environment; the guest must not receive it —
        // a macOS PATH would shadow the guest's Linux PATH and break node/wrangler resolution, and
        // HOME/__CF* are host-only noise. Only deploy-relevant vars (the token) should cross.
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake)
        _ = await executor.run(
            step: .wrangler,
            siteDirectory: Self.emdashSource,
            environment: [
                "CLOUDFLARE_API_TOKEN": "tok",
                "PATH": "/opt/homebrew/bin:/usr/bin",
                "HOME": "/Users/dev",
                "__CFBundleIdentifier": "com.apple.dt.Xcode"
            ],
            source: "deploy:site-abc"
        )
        let env = await fake.execCalls[0].env
        #expect(env["CLOUDFLARE_API_TOKEN"] == "tok")
        #expect(env["PATH"] == nil)
        #expect(env["HOME"] == nil)
        #expect(env["__CFBundleIdentifier"] == nil)
    }

    @Test("token does not appear in log output")
    func tokenNotLogged() async {
        let logCenter = LogCenter()
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(exitCode: 0, stdout: "done", stderr: ""),
            execStdoutLines: ["build complete"]
        )
        let executor = makeExecutor(fake: fake, logCenter: logCenter)
        _ = await executor.run(
            step: .wrangler,
            siteDirectory: Self.emdashSource,
            environment: ["CLOUDFLARE_API_TOKEN": "mysecrettoken"],
            source: "deploy:site-abc"
        )
        let snapshot = await logCenter.snapshot()
        for line in snapshot {
            #expect(!line.text.contains("mysecrettoken"))
        }
    }

    // MARK: - stdout lines reach LogCenter

    @Test("stdout lines from exec are appended to LogCenter under source")
    func stdoutToLogCenter() async {
        let logCenter = LogCenter()
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(exitCode: 0, stdout: "full", stderr: ""),
            execStdoutLines: ["line one", "line two"]
        )
        let executor = makeExecutor(fake: fake, logCenter: logCenter)
        _ = await executor.run(
            step: .build,
            siteDirectory: Self.emdashSource,
            environment: [:],
            source: "deploy:site-abc:build"
        )
        let snapshot = await logCenter.snapshot()
        let texts = snapshot
            .filter { $0.source == "deploy:site-abc:build" }
            .map(\.text)
        #expect(texts.contains("line one"))
        #expect(texts.contains("line two"))
    }

    // MARK: - exit code surfaced

    @Test("non-zero exit code surfaces in DeployStepResult")
    func nonZeroExitCode() async {
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(exitCode: 127, stdout: "not found", stderr: ""),
            execStdoutLines: []
        )
        let executor = makeExecutor(fake: fake)
        let result = await executor.run(
            step: .build,
            siteDirectory: Self.emdashSource,
            environment: [:],
            source: "src"
        )
        #expect(result.exitCode == 127)
    }

    @Test("zero exit code surfaces in DeployStepResult")
    func zeroExitCode() async {
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake)
        let result = await executor.run(
            step: .build,
            siteDirectory: Self.emdashSource,
            environment: [:],
            source: "src"
        )
        #expect(result.exitCode == 0)
    }

    // MARK: - thrown exec surfaces as nil exitCode

    @Test("thrown exec returns nil exitCode and error message")
    func thrownExecReturnsNilExitCode() async {
        let fake = ThrowingFakeLocalContainerControl()
        let executor = ContainerDeployExecutor(
            control: fake,
            siteID: "site-abc",
            configDirectory: Self.noConfigDirectory,
            logCenter: LogCenter()
        )
        let result = await executor.run(
            step: .build,
            siteDirectory: Self.emdashSource,
            environment: [:],
            source: "src"
        )
        #expect(result.exitCode == nil)
        #expect(result.output.contains("couldn't exec in the container"))
    }

    // MARK: - cancellation does not hang and surfaces termination

    @Test("a cancelled exec resolves (does not hang) and surfaces termination, not an exec error")
    func cancelledExecTerminates() async {
        // The fake's `exec` parks until the running Task is cancelled (then throws CancellationError),
        // mirroring a real long-running guest process that the deploy cancels mid-flight. The deploy
        // task must resolve promptly with a nil exitCode + empty output (the "terminated" signal),
        // NOT hang and NOT bury cancellation under a "couldn't exec" string.
        let fake = CancelParkingFakeContainerControl()
        let executor = ContainerDeployExecutor(control: fake, siteID: "s", configDirectory: Self.noConfigDirectory, logCenter: LogCenter())

        let task = Task {
            await executor.run(
                step: .wrangler,
                siteDirectory: Self.emdashSource,
                environment: ["CLOUDFLARE_API_TOKEN": "tok"],
                source: "deploy:s"
            )
        }
        // Let `exec` reach its park point, then cancel.
        await fake.waitUntilParked()
        task.cancel()

        let result = await task.value
        #expect(result.exitCode == nil)
        #expect(result.output.isEmpty, "cancellation must not surface a generic exec-error string")
    }

    // MARK: - siteID forwarded to exec

    @Test("siteID is forwarded to exec")
    func siteIDForwarded() async {
        let fake = fakePassing()
        let executor = ContainerDeployExecutor(
            control: fake,
            siteID: "my-special-site",
            configDirectory: Self.noConfigDirectory,
            logCenter: LogCenter()
        )
        _ = await executor.run(
            step: .build,
            siteDirectory: Self.emdashSource,
            environment: [:],
            source: "src"
        )
        let calls = await fake.execCalls
        #expect(calls[0].siteID == "my-special-site")
    }

    // MARK: - #1084/#1960: Config/wrangler.toml staging before wrangler reads its config

    /// A real host `Config/` directory with a `wrangler.toml` on disk, modelling the site
    /// package's `Config/` after `SocialWorkerProvisionTarget.persistConfig` has written a
    /// features-enabled config there (#1960 — the file never lives in `Source/` any more).
    private func makeHostConfigDirectory(wranglerToml: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try WranglerConfigFile.write(wranglerToml, configDirectory: dir)
        return dir
    }

    /// The `Source/` of a site that holds `config` as its `cloudflare.config.ts`, and the
    /// `Config/` beside it.
    private func makeSite(kind: AnglesitePackage.SiteKind, config: String) throws -> (source: URL, config: URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).anglesite", isDirectory: true)
        let (package, _) = try AnglesitePackage.createSkeleton(at: url, displayName: "Site", kind: kind)
        try WranglerConfigFile.write("name = \"my-site\"\n", configDirectory: package.configURL)
        try CloudflareConfigFile.write(config, configDirectory: package.configURL)
        return (package.sourceURL, package.configURL)
    }

    /// An EmDash site: only its build reads the staged files, and only its scripts know wrangler.
    /// A static site's publish is in `StaticSiteDeployTests`.
    private static let emdashSource: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).anglesite", isDirectory: true)
        return try! AnglesitePackage.createSkeleton(at: url, displayName: "Site", kind: .emdash).0.sourceURL
    }()

    private var hostSiteDirectory: URL { Self.emdashSource }

    @Test("wrangler step stages the host's current Config/wrangler.toml into the guest before deploying")
    func wranglerStepStagesTomlBeforeDeploy() async throws {
        // The guest's /workspace/site is a clone of Source/, which carries no wrangler.toml at all
        // since #1960 — the HOST Config/wrangler.toml, just written by
        // SocialWorkerProvisionTarget.persistConfig, is the only copy with `main` and the worker's
        // bindings. Without staging it, `wrangler deploy` would have no configuration to publish
        // from (and, pre-#1960, would have published a Worker with no script attached at all).
        let freshToml = "name = \"my-site\"\nmain = \"worker/worker.ts\"\n\n[assets]\ndirectory = \"dist\"\n"
        let configDirectory = try makeHostConfigDirectory(wranglerToml: freshToml)
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake, configDirectory: configDirectory)

        let result = await executor.run(
            step: .wrangler,
            siteDirectory: hostSiteDirectory,
            environment: ["CLOUDFLARE_API_TOKEN": "tok123"],
            source: "deploy:site-abc"
        )

        let calls = await fake.execCalls
        #expect(calls.count == 2, "expected a staging exec followed by the deploy exec")

        // First call: writes the host content into the guest's wrangler.toml, never
        // interpolating the content directly into the shell string.
        #expect(calls[0].argv[0] == "sh")
        #expect(calls[0].argv[1] == "-c")
        #expect(calls[0].argv[2].contains("base64 -d > wrangler.toml"))
        #expect(!calls[0].argv[2].contains("main = "), "content must travel base64-encoded, never spliced in literally")
        #expect(calls[0].cwd == "/workspace/site")

        // Decode what was actually sent and confirm it's the host content.
        let script = calls[0].argv[2]
        let base64Part = script
            .replacingOccurrences(of: "echo ", with: "")
            .replacingOccurrences(of: " | base64 -d > wrangler.toml", with: "")
        let decoded = Data(base64Encoded: base64Part).flatMap { String(data: $0, encoding: .utf8) }
        #expect(decoded == freshToml)

        // Second call: the actual deploy, unchanged.
        #expect(calls[1].argv == Self.deployArgv)
        #expect(result.exitCode == 0)
    }

    @Test("wranglerSubcommand steps stage Config/wrangler.toml too — `d1 migrations apply` resolves its binding from it")
    func wranglerSubcommandStagesToml() async throws {
        let configDirectory = try makeHostConfigDirectory(wranglerToml: "name = \"my-site\"\n")
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake, configDirectory: configDirectory)

        _ = await executor.run(
            step: .wranglerSubcommand(args: ["d1", "migrations", "apply", "AUTH_DB", "--remote"]),
            siteDirectory: hostSiteDirectory,
            environment: ["CLOUDFLARE_API_TOKEN": "tok"],
            source: "deploy:site-abc"
        )

        let calls = await fake.execCalls
        #expect(calls.count == 2)
        #expect(calls[0].argv[2].contains("base64 -d > wrangler.toml"))
        #expect(calls[1].argv == ["npx", "wrangler", "d1", "migrations", "apply", "AUTH_DB", "--remote"])
    }

    @Test("the build stages wrangler.toml (an EmDash site's adapter reads it); the preflight scan doesn't")
    func buildStagesPreflightSkips() async throws {
        let configDirectory = try makeHostConfigDirectory(wranglerToml: "name = \"my-site\"\n")
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake, configDirectory: configDirectory)

        _ = await executor.run(step: .build, siteDirectory: hostSiteDirectory, environment: [:], source: "src")
        _ = await executor.run(step: .preflight, siteDirectory: hostSiteDirectory, environment: [:], source: "src")

        let calls = await fake.execCalls
        #expect(calls.count == 3, "one staging call, before the build only")
        #expect(calls[0].argv[2].contains("base64 -d > wrangler.toml"))
        #expect(calls[1].argv == ["npm", "run", "build"])
        #expect(calls[2].argv == ["npx", "tsx", "scripts/pre-deploy-check.ts", "--json"])
    }

    @Test("the claim-manifest build stages wrangler.toml before it runs")
    func claimManifestBuildStagesToml() async throws {
        let configDirectory = try makeHostConfigDirectory(wranglerToml: "name = \"my-site\"\n")
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake, configDirectory: configDirectory)

        _ = await executor.runBuildWithClaimManifest(
            siteDirectory: hostSiteDirectory, environment: [:], source: "src", claimManifest: WellKnownClaimManifest())

        let calls = await fake.execCalls
        #expect(calls.count == 2)
        #expect(calls[0].argv[2].contains("base64 -d > wrangler.toml"))
    }

    // MARK: - cf and adapter 15 (#2081)

    @Test("the build's staging also carries Config/cloudflare.config.ts, base64-encoded as $1, for the guest to write only on adapter 15")
    func buildStagingCarriesCloudflareConfig() async throws {
        let script = "import { defineConfig } from \"cf/config\";\nexport default defineConfig({ worker: { name: \"my-site\" } });\n"
        let site = try makeSite(kind: .emdash, config: script)
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake, configDirectory: site.config)

        _ = await executor.run(step: .build, siteDirectory: site.source, environment: [:], source: "src")

        let calls = await fake.execCalls
        #expect(calls.count == 2, "still one staging exec before the build")
        let staging = calls[0].argv
        #expect(staging.count == 5)
        #expect(Array(staging.prefix(2)) == ["sh", "-c"])
        #expect(staging[2].contains("base64 -d > wrangler.toml"))
        #expect(staging[2].contains(WranglerInvocation.cloudflareToolchainTest))
        #expect(staging[2].contains("base64 -d > cloudflare.config.ts"))
        #expect(staging[2].contains("else rm -f cloudflare.config.ts"))
        #expect(!staging[2].contains("defineConfig"), "content must travel base64-encoded, never spliced in literally")
        #expect(staging[3] == "sh")
        #expect(Data(base64Encoded: staging[4]).flatMap { String(data: $0, encoding: .utf8) } == script)
        #expect(calls[1].argv == ["npm", "run", "build"])
    }

    @Test("with no Config/cloudflare.config.ts the build's staging passes an empty $1, which the guest refuses on adapter 15")
    func buildStagingWithoutCloudflareConfig() async throws {
        let configDirectory = try makeHostConfigDirectory(wranglerToml: "name = \"my-site\"\n")
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake, configDirectory: configDirectory)

        _ = await executor.runBuildWithClaimManifest(
            siteDirectory: hostSiteDirectory, environment: [:], source: "src", claimManifest: WellKnownClaimManifest())

        let calls = await fake.execCalls
        #expect(calls[0].argv.last == "")
        #expect(calls[0].argv[2].contains("exit \(WranglerInvocation.cloudflareConfigMissingExitCode)"))
    }

    @Test("an adapter 15 build with no cloudflare.config.ts stops before the build, with the guest's reason")
    func missingCloudflareConfigStopsBuild() async throws {
        let configDirectory = try makeHostConfigDirectory(wranglerToml: "name = \"my-site\"\n")
        let reason = "This site builds with Cloudflare's adapter 15, but Anglesite has no cloudflare.config.ts for it."
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(
                exitCode: WranglerInvocation.cloudflareConfigMissingExitCode, stdout: "", stderr: reason + "\n"))
        let executor = makeExecutor(fake: fake, configDirectory: configDirectory)

        let result = await executor.run(step: .build, siteDirectory: hostSiteDirectory, environment: [:], source: "src")

        #expect(await fake.execCalls.count == 1, "must not run the build")
        #expect(result.exitCode == nil)
        #expect(result.output == reason)
    }

    @Test("the deploy script publishes a Build Output v1 build with cf --prebuilt, not forced, and anything else with wrangler")
    func deployScriptPicksTheTool() {
        let script = WranglerInvocation.deployScript
        let key = WranglerInvocation.deploySecretsEnvironmentKey
        #expect(script.hasPrefix("if [ -n \"$\(key)\" ]; then set -- \"$@\" --secrets-file /dev/stdin; fi; "))
        #expect(script.contains("if [ -f .cloudflare/output/v1/config.json ]; then "))
        #expect(script.contains("| (unset \(key); exec node_modules/.bin/cf deploy --prebuilt --no-provision \"$@\" 2>&1); exit $?;"))
        #expect(!script.contains("--no-provision --force"))
        #expect(!script.contains("npx cf"), "never let npx fetch a cf the site didn't install")
        #expect(script.hasSuffix("| (unset \(key); exec npx wrangler deploy \"$@\")"))
    }

    /// Runs the `.wrangler` step's script in `siteDir` with fake `cf` and `npx` tools that print
    /// their arguments and what they read on stdin, as the guest would run it.
    private static func runDeployScript(
        in siteDir: URL, secrets: String?, arguments: [String] = ["--tag", "anglesite"]
    ) throws -> (status: Int32, out: String) {
        let bin = siteDir.appendingPathComponent("node_modules/.bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let key = WranglerInvocation.deploySecretsEnvironmentKey
        let fakeTool = "#!/bin/sh\nprintf 'args:%s\\n' \"$*\"\nprintf 'env:%s\\n' \"${\(key)+set}\"\nprintf 'stdin:'\ncat\nprintf '\\n'\n"
        for name in ["cf", "npx"] {
            let url = bin.appendingPathComponent(name)
            try fakeTool.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = Array(Self.deployArgv.dropFirst()) + arguments
        process.currentDirectoryURL = siteDir
        var environment = ["PATH": bin.path + ":/usr/bin:/bin"]
        if let secrets { environment[WranglerInvocation.deploySecretsEnvironmentKey] = secrets }
        process.environment = environment
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let out = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, out)
    }

    @Test("a Build Output v1 deploy reads the site's secrets from stdin, with --secrets-file /dev/stdin, never from argv")
    func deployScriptSendsSecretsToCfOnStdin() throws {
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent("cf-secrets-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: siteDir) }
        let output = siteDir.appendingPathComponent(".cloudflare/output/v1", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try "{}".write(to: output.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        let secrets = #"{"EMDASH_ENCRYPTION_KEY":"k$y'1"}"#

        let sent = try Self.runDeployScript(in: siteDir, secrets: secrets)
        #expect(sent.status == 0)
        #expect(sent.out.contains("args:deploy --prebuilt --no-provision --tag anglesite --secrets-file /dev/stdin\n"))
        #expect(sent.out.contains("stdin:\(secrets)\n"))
        #expect(!sent.out.contains("args:wrangler"), "a cf deploy never falls through to wrangler")
        #expect(sent.out.contains("env:\n"), "cf, and anything it starts, never has the secrets in its environment")

        let none = try Self.runDeployScript(in: siteDir, secrets: nil)
        #expect(none.out.contains("args:deploy --prebuilt --no-provision --tag anglesite\n"))
        #expect(!none.out.contains("--secrets-file"))
    }

    @Test("only cf is told to replace a live version the app made")
    func deployScriptReplacesLiveVersion() throws {
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent("cf-replace-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: siteDir) }
        let arguments = ["--message", "Changed /a b/", WranglerInvocation.replaceLiveVersionFlag]
        #expect(try Self.runDeployScript(in: siteDir, secrets: "{}", arguments: arguments).out
            .contains("args:wrangler deploy --message Changed /a b/ --secrets-file /dev/stdin\n"))
        let output = siteDir.appendingPathComponent(".cloudflare/output/v1", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try "{}".write(to: output.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        #expect(try Self.runDeployScript(in: siteDir, secrets: nil, arguments: arguments).out
            .contains("args:deploy --prebuilt --no-provision --message Changed /a b/ --force\n"))
    }

    @Test("a wrangler deploy takes the same secrets the same way")
    func deployScriptSendsSecretsToWranglerOnStdin() throws {
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent("wrangler-secrets-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: siteDir) }
        let sent = try Self.runDeployScript(in: siteDir, secrets: #"{"A":"b"}"#)
        #expect(sent.out.contains("args:wrangler deploy --tag anglesite --secrets-file /dev/stdin\n"))
        #expect(sent.out.contains(#"stdin:{"A":"b"}"#))
        #expect(sent.out.contains("env:\n"), "wrangler, and anything it starts, never has the secrets in its environment")
    }

    @Test("a cf step runs the site's own cf with stdin closed, and stops with its own exit code on a site that isn't on cf")
    func cfSubcommandArgvAndScript() throws {
        let argv = ContainerDeployExecutorTestHook.guestArgv(
            for: .cfSubcommand(args: ["d1", "list", "--name", "news-cms"]),
            siteDirectory: Self.emdashSource, configDirectory: Self.noConfigDirectory)
        #expect(argv == ["sh", "-c", WranglerInvocation.cfSubcommandScript, "sh", "d1", "list", "--name", "news-cms"])
        #expect(WranglerInvocation.cfSubcommandScript.contains("exec node_modules/.bin/cf \"$@\" </dev/null"))
        #expect(!WranglerInvocation.cfSubcommandScript.contains("npx"), "never let npx fetch a cf the site didn't install")

        // A site with no cf installed: the script says so with its own exit code, which the
        // EmDash target reads as "publish with wrangler".
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent("no-cf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: siteDir) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = Array(argv.dropFirst())
        process.currentDirectoryURL = siteDir
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == WranglerInvocation.notCloudflareToolchainExitCode)
    }

    @Test("a cf step carries the token and the account, stages no wrangler.toml, and falls back to stderr")
    func cfSubcommandEnvironment() async throws {
        let configDirectory = try makeHostConfigDirectory(wranglerToml: "name = \"my-site\"\n")
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(exitCode: 1, stdout: "", stderr: "[10007] This Worker does not exist on your account.")
        )
        let executor = makeExecutor(fake: fake, configDirectory: configDirectory)
        let result = await executor.run(
            step: .cfSubcommand(args: ["workers", "secrets", "list", "--worker", "news"]),
            siteDirectory: hostSiteDirectory,
            environment: [
                "CLOUDFLARE_API_TOKEN": "tok", "CLOUDFLARE_ACCOUNT_ID": "acct",
                WranglerInvocation.deploySecretsEnvironmentKey: "{}",
            ],
            source: "emdash-provision:site-abc"
        )
        let calls = await fake.execCalls
        #expect(calls.count == 1, "no wrangler.toml staging for a cf step")
        #expect(calls[0].env == ["CLOUDFLARE_API_TOKEN": "tok", "CLOUDFLARE_ACCOUNT_ID": "acct"])
        #expect(result.output == "[10007] This Worker does not exist on your account.")
    }

    @Test("only the deploy step carries the site's secrets into the guest")
    func onlyTheDeployCarriesSecrets() async {
        let environment = [
            "CLOUDFLARE_API_TOKEN": "tok",
            WranglerInvocation.deploySecretsEnvironmentKey: #"{"EMDASH_ENCRYPTION_KEY":"k"}"#,
        ]
        let deployFake = fakePassing()
        _ = await makeExecutor(fake: deployFake).run(
            step: .wrangler, siteDirectory: Self.emdashSource,
            environment: environment, source: "deploy:site-abc")
        let deployCalls = await deployFake.execCalls
        #expect(deployCalls[0].env[WranglerInvocation.deploySecretsEnvironmentKey] == #"{"EMDASH_ENCRYPTION_KEY":"k"}"#)
        #expect(!deployCalls[0].argv.joined(separator: " ").contains("EMDASH_ENCRYPTION_KEY"))

        let uploadFake = fakePassing()
        _ = await makeExecutor(fake: uploadFake).run(
            step: .bundleUpload, siteDirectory: Self.emdashSource,
            environment: environment, source: "deploy:site-abc")
        let uploadCalls = await uploadFake.execCalls
        #expect(uploadCalls.allSatisfy { $0.env[WranglerInvocation.deploySecretsEnvironmentKey] == nil })
    }

    @Test("a Build Output v1 build with no cf installed stops with the reason on stdout, which the step's result carries")
    func deployScriptReportsMissingCfOnStdout() throws {
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent("cf-missing-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: siteDir) }
        let output = siteDir.appendingPathComponent(".cloudflare/output/v1", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try "{}".write(to: output.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)

        // The script exactly as the guest runs it, with the step's own arguments after it.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = Array(Self.deployArgv.dropFirst()) + ["--tag", "anglesite", "--message", "m"]
        process.currentDirectoryURL = siteDir
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let out = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let err = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()

        #expect(process.terminationStatus == WranglerInvocation.cfMissingExitCode)
        #expect(out.trimmingCharacters(in: .whitespacesAndNewlines) == WranglerInvocation.cfMissingReason)
        #expect(err.isEmpty, "the step's result carries stdout only: \(err)")
        #expect(!WranglerInvocation.cfMissingReason.contains("npm"), "the owner never deals with npm")
    }

    @Test("wrangler step skips the staging when the host has no Config/wrangler.toml yet")
    func wranglerStepSkipsStagingWhenHostFileMissing() async {
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake)

        _ = await executor.run(
            step: .wrangler,
            siteDirectory: hostSiteDirectory,
            environment: ["CLOUDFLARE_API_TOKEN": "tok"],
            source: "deploy:site-abc"
        )

        let calls = await fake.execCalls
        #expect(calls.count == 1)
        #expect(calls[0].argv == Self.deployArgv)
    }

    @Test("a failed wrangler.toml staging fails the step without ever attempting `wrangler deploy`")
    func failedStagingPreventsDeploy() async throws {
        let configDirectory = try makeHostConfigDirectory(wranglerToml: "name = \"my-site\"\n")
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(exitCode: 1, stdout: "", stderr: "disk full")
        )
        let executor = makeExecutor(fake: fake, configDirectory: configDirectory)

        let result = await executor.run(
            step: .wrangler,
            siteDirectory: hostSiteDirectory,
            environment: ["CLOUDFLARE_API_TOKEN": "tok"],
            source: "deploy:site-abc"
        )

        let calls = await fake.execCalls
        #expect(calls.count == 1, "must not fall through to `wrangler deploy` after a failed staging")
        #expect(result.exitCode == nil)
        #expect(result.output.contains("copy the site's Cloudflare settings"))
    }

    // MARK: - #748 capability defaults

    @Test("HostDeployExecutor reports no owned path claims by default")
    func hostExecutorReportsNoOwnedClaims() async {
        let executor = HostDeployExecutor()
        let claims = await executor.reportOwnedPathClaims()
        #expect(claims.isEmpty)
    }

    @Test("HostDeployExecutor's build seam is unsupported by default")
    func hostExecutorSeamIsUnsupported() async {
        let executor = HostDeployExecutor()
        let outcome = await executor.runBuildWithClaimManifest(
            siteDirectory: Self.emdashSource,
            environment: [:],
            source: "src",
            claimManifest: WellKnownClaimManifest()
        )
        #expect(outcome == .unsupported)
    }

    // MARK: - #748 build seam: manifest transport in

    @Test("build seam writes the manifest to guest /tmp, never /workspace/site, via a positional-parameter shell script")
    func seamArgvUsesInjectionSafePositionalParameter() async {
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake)
        let manifest = WellKnownClaimManifest(entries: [
            .init(id: "acme", path: "acme-challenge/", match: .prefix, owner: "cloudflare-managed-tls")
        ])
        _ = await executor.runBuildWithClaimManifest(
            siteDirectory: Self.emdashSource,
            environment: [:],
            source: "src",
            claimManifest: manifest
        )
        let calls = await fake.execCalls
        #expect(calls.count == 1)
        let argv = calls[0].argv
        #expect(argv.count == 5)
        #expect(argv[0] == "sh")
        #expect(argv[1] == "-c")
        #expect(argv[3] == "sh")
        // The script must reference the guest manifest/result paths and the env vars a future
        // build script reads, and must never touch /workspace/site for the manifest itself.
        let script = argv[2]
        #expect(script.contains("/tmp/anglesite-wellknown-manifest.json"))
        #expect(!script.contains("/workspace/site/anglesite-wellknown"))
        #expect(script.contains(WellKnownClaimManifest.environmentVariableName))
        #expect(script.contains(WellKnownClaimManifest.resultPathEnvironmentVariable))
        #expect(script.contains("npm run build"))
        // Cleanup trap covers cancellation/failure per #748's cleanup requirement.
        #expect(script.contains("trap"))
        #expect(script.contains("EXIT INT TERM"))
        // The manifest payload itself travels as $1, a positional parameter — never spliced into
        // the script string — mirroring the existing bundleUpload injection-safety pattern.
        let manifestBase64 = argv[4]
        let decodedData = try? Data(base64Encoded: manifestBase64, options: .ignoreUnknownCharacters).map { $0 }
        #expect(decodedData != nil)
        let decodedManifest = decodedData.flatMap { try? JSONDecoder().decode(WellKnownClaimManifest.self, from: $0) }
        #expect(decodedManifest == manifest)
    }

    @Test("build seam round-trips an empty manifest")
    func seamRoundTripsEmptyManifest() async {
        let fake = fakePassing()
        let executor = makeExecutor(fake: fake)
        _ = await executor.runBuildWithClaimManifest(
            siteDirectory: Self.emdashSource,
            environment: [:],
            source: "src",
            claimManifest: WellKnownClaimManifest()
        )
        let argv = await fake.execCalls[0].argv
        let decoded = Data(base64Encoded: argv[4], options: .ignoreUnknownCharacters)
            .flatMap { try? JSONDecoder().decode(WellKnownClaimManifest.self, from: $0) }
        #expect(decoded == WellKnownClaimManifest())
    }

    // MARK: - #748 build seam: output round trip

    @Test("build seam parses the marker-delimited result blob out of stdout")
    func seamParsesResultBlob() async {
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(
                exitCode: 0,
                stdout: """
                building...
                done
                ---ANGLESITE-WELLKNOWN-RESULT---
                {"observedArtifacts":["security.txt"],"findings":[]}
                """,
                stderr: ""
            )
        )
        let executor = makeExecutor(fake: fake)
        let outcome = await executor.runBuildWithClaimManifest(
            siteDirectory: Self.emdashSource,
            environment: [:],
            source: "src",
            claimManifest: WellKnownClaimManifest()
        )
        guard case .completed(let stepResult, let seamResult) = outcome else {
            Issue.record("expected .completed, got \(outcome)")
            return
        }
        #expect(stepResult.exitCode == 0)
        #expect(stepResult.output == "building...\ndone")
        #expect(seamResult.observedArtifacts == ["security.txt"])
        #expect(seamResult.findings.isEmpty)
    }

    @Test("build seam degrades to an empty result when the marker is missing entirely")
    func seamDegradesWhenMarkerMissing() async {
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(exitCode: 0, stdout: "plain build output, no seam marker", stderr: "")
        )
        let executor = makeExecutor(fake: fake)
        let outcome = await executor.runBuildWithClaimManifest(
            siteDirectory: Self.emdashSource,
            environment: [:],
            source: "src",
            claimManifest: WellKnownClaimManifest()
        )
        guard case .completed(let stepResult, let seamResult) = outcome else {
            Issue.record("expected .completed, got \(outcome)")
            return
        }
        #expect(stepResult.output == "plain build output, no seam marker")
        #expect(seamResult == WellKnownBuildSeamResult())
    }

    @Test("build seam degrades to an empty result when the blob after the marker is malformed")
    func seamDegradesOnMalformedBlob() async {
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(
                exitCode: 1,
                stdout: "build failed\n---ANGLESITE-WELLKNOWN-RESULT---\nnot json at all",
                stderr: ""
            )
        )
        let executor = makeExecutor(fake: fake)
        let outcome = await executor.runBuildWithClaimManifest(
            siteDirectory: Self.emdashSource,
            environment: [:],
            source: "src",
            claimManifest: WellKnownClaimManifest()
        )
        guard case .completed(let stepResult, let seamResult) = outcome else {
            Issue.record("expected .completed, got \(outcome)")
            return
        }
        #expect(stepResult.exitCode == 1)
        #expect(stepResult.output == "build failed")
        #expect(seamResult == WellKnownBuildSeamResult())
    }

    @Test("build seam splits on the LAST marker occurrence, not the first, when the build's own output coincidentally contains the marker line")
    func seamSplitsOnLastMarkerOccurrence() async {
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(
                exitCode: 0,
                stdout: """
                building...
                ---ANGLESITE-WELLKNOWN-RESULT---
                done
                ---ANGLESITE-WELLKNOWN-RESULT---
                {"observedArtifacts":["security.txt"],"findings":[]}
                """,
                stderr: ""
            )
        )
        let executor = makeExecutor(fake: fake)
        let outcome = await executor.runBuildWithClaimManifest(
            siteDirectory: Self.emdashSource,
            environment: [:],
            source: "src",
            claimManifest: WellKnownClaimManifest()
        )
        guard case .completed(let stepResult, let seamResult) = outcome else {
            Issue.record("expected .completed, got \(outcome)")
            return
        }
        // The real, guest-script-echoed marker is always the LAST occurrence — everything before
        // it (including a stray earlier occurrence in the build's own stdout) is build output.
        #expect(stepResult.output == "building...\n---ANGLESITE-WELLKNOWN-RESULT---\ndone")
        #expect(seamResult.observedArtifacts == ["security.txt"])
        #expect(seamResult.findings.isEmpty)
    }

    // MARK: - #748 build seam: cancellation

    @Test("a cancelled build seam resolves as .cancelled, not a hang")
    func seamCancellationResolves() async {
        let fake = CancelParkingFakeContainerControl()
        let executor = ContainerDeployExecutor(control: fake, siteID: "s", configDirectory: Self.noConfigDirectory, logCenter: LogCenter())

        let task = Task {
            await executor.runBuildWithClaimManifest(
                siteDirectory: Self.emdashSource,
                environment: [:],
                source: "src",
                claimManifest: WellKnownClaimManifest()
            )
        }
        await fake.waitUntilParked()
        task.cancel()

        let outcome = await task.value
        #expect(outcome == .cancelled)
    }
}

// MARK: - ThrowingFakeLocalContainerControl

private actor ThrowingFakeLocalContainerControl: LocalContainerControl {
    enum ExecError: Error { case boom }

    func start(
        siteID: String, sourceRepo: URL, ref: String,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> LocalContainerSession {
        throw ExecError.boom
    }
    func stop(siteID: String) async throws {}
    func exec(
        siteID: String,
        argv: [String],
        environment: [String: String],
        workingDirectory: String,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> ContainerExecResult {
        throw ExecError.boom
    }

    func execInteractive(
        siteID: String,
        argv: [String],
        environment: [String: String],
        workingDirectory: String,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> InteractiveExecHandle {
        throw ExecError.boom
    }
    func startWorkersDev(
        siteID: String,
        workers: [WorkerDescriptor],
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> URL {
        throw ExecError.boom
    }
    func stopWorkersDev(siteID: String) async throws {
        throw ExecError.boom
    }
}

// MARK: - CancelParkingFakeContainerControl

/// A `LocalContainerControl` whose `exec` suspends until the calling Task is cancelled, then throws
/// `CancellationError` — modelling a long-running guest process that the deploy aborts mid-flight.
/// `waitUntilParked()` lets the test rendezvous with the park point before cancelling, so the test
/// is deterministic (no sleeps) and proves the deploy resolves rather than hanging.
private actor CancelParkingFakeContainerControl: LocalContainerControl {
    private var parkedContinuation: CheckedContinuation<Void, Never>?

    /// Resolves once `exec` has reached its suspension point.
    func waitUntilParked() async {
        await withCheckedContinuation { cont in parkedContinuation = cont }
    }

    func start(
        siteID: String, sourceRepo: URL, ref: String,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> LocalContainerSession {
        throw LocalContainerError.virtualizationUnavailable
    }
    func stop(siteID: String) async throws {}

    func exec(
        siteID: String,
        argv: [String],
        environment: [String: String],
        workingDirectory: String,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> ContainerExecResult {
        // Signal we've parked, then sleep "forever" — `Task.sleep` throws `CancellationError` the
        // instant the Task is cancelled, which is exactly the abort path we want to exercise.
        signalParked()
        try await Task.sleep(for: .seconds(3600))  // sleep-is-subject: cancellation sentinel, never meant to elapse
        return ContainerExecResult(exitCode: 0, stdout: "", stderr: "")
    }

    func execInteractive(
        siteID: String,
        argv: [String],
        environment: [String: String],
        workingDirectory: String,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> InteractiveExecHandle {
        InteractiveExecHandle(write: { _ in }, terminate: {})
    }

    func startWorkersDev(
        siteID: String,
        workers: [WorkerDescriptor],
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> URL {
        URL(string: "http://127.0.0.1:51003")!
    }

    func stopWorkersDev(siteID: String) async throws {}

    private func signalParked() {
        parkedContinuation?.resume()
        parkedContinuation = nil
    }
}
