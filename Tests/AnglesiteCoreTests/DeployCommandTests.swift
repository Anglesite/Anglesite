import Testing
import Foundation
import AnglesiteTestSupport
@testable import AnglesiteCore

struct DeployCommandTests {
    /// A real, existing directory — the host executor `cd`s into the site dir before spawning, so a
    /// nonexistent path would fail `process.run()` before our fixture script even runs.
    ///
    /// Deliberately the process-wide `NSTemporaryDirectory()`, not a per-test UUID subdirectory:
    /// most tests here only ever hand it to a `FakeExecutor`, which never touches disk. Do NOT
    /// derive `configDirectory` from it with `TestSiteLayout.configDirectory(for:)` — every test
    /// sharing this same `tmpDir` would resolve to the identical `Config/` path, and a successful
    /// deploy really does write there (`DeployedRoutesSnapshot`, `SiteConfigStore`'s
    /// `workerDeployed`/`workerProvisioned` markers, #1960), so concurrently-run tests would race
    /// on the same files on disk. Use ``freshConfigDirectory()`` instead.
    private let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)

    /// A fresh, unique `Config/`-equivalent directory for one deploy call — the counterpart to
    /// `tmpDir` that's actually safe to write into. See `tmpDir`'s doc comment for why deriving
    /// this from the shared `tmpDir` via `TestSiteLayout` would be unsafe here.
    private func freshConfigDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("DeployCommandTests-Config-\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: Fake executor

    /// A `DeployExecutor` that returns canned `DeployStepResult`s per step, records the
    /// environment it was handed per step, and counts how many times each step ran. Lets the
    /// flow tests drive build→preflight→deploy without a subprocess.
    private final class FakeExecutor: DeployExecutor, @unchecked Sendable {
        struct Call: Sendable { let step: DeployStep; let environment: [String: String]; let source: String }

        private let lock = NSLock()
        private var byStep: [String: DeployStepResult] = [:]
        private(set) var calls: [Call] = []
        /// Optional hook fired (inside `run`) when a given step runs — used to assert a step is
        /// NOT reached (the parallel to the old `confirmation(expectedCount: 0)` resolver guards).
        private var onRun: [String: @Sendable () -> Void] = [:]
        /// Fed back by `reportOwnedPathClaims()` — #744's pre-build well-known collision check.
        private var runtimeClaims: [RuntimeOwnedPathClaim] = []

        init() {}

        @discardableResult
        func withRuntimeClaims(_ claims: [RuntimeOwnedPathClaim]) -> FakeExecutor {
            lock.lock(); runtimeClaims = claims; lock.unlock()
            return self
        }

        func reportOwnedPathClaims() async -> [RuntimeOwnedPathClaim] {
            lock.withLock { runtimeClaims }
        }

        private func key(_ step: DeployStep) -> String {
            switch step {
            case .build: return "build"
            case .preflight: return "preflight"
            case .deploy: return "deploy"
            case .bundleUpload: return "bundleUpload"
            case .githubPagesPublish: return "githubPagesPublish"
            case .cfSubcommand(let args): return "cfSubcommand:\(args.joined(separator: " "))"
            }
        }

        @discardableResult
        func set(_ step: DeployStep, exitCode: Int32?, output: String) -> FakeExecutor {
            lock.lock(); byStep[key(step)] = DeployStepResult(exitCode: exitCode, output: output); lock.unlock()
            return self
        }

        @discardableResult
        func onRun(_ step: DeployStep, _ body: @escaping @Sendable () -> Void) -> FakeExecutor {
            lock.lock(); onRun[key(step)] = body; lock.unlock()
            return self
        }

        func ran(_ step: DeployStep) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return calls.contains { key($0.step) == key(step) }
        }

        func environment(for step: DeployStep) -> [String: String]? {
            lock.lock(); defer { lock.unlock() }
            return calls.first { key($0.step) == key(step) }?.environment
        }

        func run(step: DeployStep, siteDirectory: URL, environment: [String: String], source: String) async -> DeployStepResult {
            let (hook, result) = lock.withLock {
                calls.append(Call(step: step, environment: environment, source: source))
                return (onRun[key(step)], byStep[key(step)] ?? DeployStepResult(exitCode: 0, output: ""))
            }
            hook?()
            return result
        }
    }

    /// Build the JSON payload the plugin's `pre-deploy-check.ts --json` emits.
    private func scanJSON(ok: Bool) -> String {
        ok ? #"{"version":1,"ok":true,"failures":[],"warnings":[]}"#
           : #"{"version":1,"ok":false,"failures":[{"category":"pii-email","message":"email","file":"dist/index.html","remediation":"wrap it"}],"warnings":[]}"#
    }

    @Test("default host resolvers fail explicitly after host Node retirement")
    func defaultHostResolversUnavailable() async {
        #expect(
            DeployCommand.resolveBuildCommand(tmpDir)
                == .unavailable(reason: "site build must run in the container runtime; host Node has been retired")
        )
        #expect(
            DeployCommand.resolveDeployCommand(tmpDir)
                == .unavailable(reason: "deploy must run in the container runtime; host Node has been retired")
        )
        #expect(
            await DeployCommand.defaultPreflight(tmpDir)
                == .error(reason: "pre-deploy check must run in the container runtime; host Node has been retired")
        )
    }

    // MARK: Full flow through the fake executor

    @Test("Drives build → preflight → deploy and succeeds with the extracted URL")
    func fullFlowSucceeds() async {
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "building…")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published angle-app (1.23 sec)\n  https://angle-app.example.workers.dev")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let result = await cmd.deploy(siteID: "s", siteDirectory: tmpDir, configDirectory: freshConfigDirectory())
        guard case .succeeded(let url, let duration) = result else {
            Issue.record("expected .succeeded, got \(result)"); return
        }
        #expect(url == URL(string: "https://angle-app.example.workers.dev")!)
        #expect(duration >= 0)
        #expect(exec.ran(.build) && exec.ran(.preflight) && exec.ran(.deploy))
    }

    @Test("Environment contract: build/preflight get no token, deploy gets CLOUDFLARE_API_TOKEN")
    func environmentContractPerStep() async {
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "secret-tok" }), executor: exec)
        _ = await cmd.deploy(siteID: "s", siteDirectory: tmpDir, configDirectory: freshConfigDirectory())
        #expect(exec.environment(for: .build)?["CLOUDFLARE_API_TOKEN"] == nil)
        #expect(exec.environment(for: .preflight)?["CLOUDFLARE_API_TOKEN"] == nil)
        #expect(exec.environment(for: .deploy)?["CLOUDFLARE_API_TOKEN"] == "secret-tok")
    }

    // MARK: #1853 CLOUDFLARE_ACCOUNT_ID

    @Test("deploy gets CLOUDFLARE_ACCOUNT_ID when accountIDSource resolves one")
    func deployGetsResolvedAccountID() async {
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")
        let cmd = DeployCommand(
            target: CloudflareDeployTarget(tokenSource: { "secret-tok" }, accountIDSource: { token in
                #expect(token == "secret-tok")
                return "acct-123"
            }),
            executor: exec
        )
        _ = await cmd.deploy(siteID: "s", siteDirectory: tmpDir, configDirectory: freshConfigDirectory())
        #expect(exec.environment(for: .deploy)?["CLOUDFLARE_ACCOUNT_ID"] == "acct-123")
    }

    @Test("a token whose account can't be resolved still deploys, just without CLOUDFLARE_ACCOUNT_ID (fail open)")
    func cfFallsBackToAutoDiscoveryWhenAccountUnresolved() async {
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")
        // The default `accountIDSource` (unset here) always returns nil — mirrors a token that
        // authenticates but can't list accounts (#1853's reported scenario).
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "secret-tok" }), executor: exec)
        let result = await cmd.deploy(siteID: "s", siteDirectory: tmpDir, configDirectory: freshConfigDirectory())
        #expect(exec.environment(for: .deploy)?["CLOUDFLARE_ACCOUNT_ID"] == nil)
        guard case .succeeded = result else {
            Issue.record("expected .succeeded (deploy proceeds; cf's own auto-discovery is unaffected by this seam), got \(result)")
            return
        }
    }

    // MARK: #744 well-known collision check

    /// A fresh temp site directory (unlike the shared `tmpDir`, isolated per test) with the given
    /// `public/.well-known/<relative path>: content` files written.
    private func makeWellKnownSiteDirectory(wellKnownFiles: [String: String] = [:]) throws -> URL {
        let siteDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeployCommandTests-\(UUID().uuidString)", isDirectory: true)
        let wellKnownDir = siteDirectory.appendingPathComponent("public/.well-known", isDirectory: true)
        try FileManager.default.createDirectory(at: wellKnownDir, withIntermediateDirectories: true)
        for (relativePath, content) in wellKnownFiles {
            let fileURL = wellKnownDir.appendingPathComponent(relativePath)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
        }
        return siteDirectory
    }

    @Test("a committed static file colliding with a runtime-reported claim blocks before build runs")
    func wellKnownCollisionBlocksBeforeBuild() async throws {
        let siteDirectory = try makeWellKnownSiteDirectory(wellKnownFiles: ["acme-challenge/mine": "token"])
        defer { try? FileManager.default.removeItem(at: siteDirectory) }
        let exec = FakeExecutor()
            .withRuntimeClaims([RuntimeOwnedPathClaim(
                id: "acme", owner: "cloudflare-managed-tls", path: "acme-challenge/", match: .prefix,
                capability: "RFC 8555 managed-TLS ownership")])
            .set(.build, exitCode: 0, output: "should not run")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDirectory, configDirectory: TestSiteLayout.configDirectory(for: siteDirectory))
        guard case .blocked(let failures, _) = result else {
            Issue.record("expected .blocked, got \(result)"); return
        }
        #expect(failures.count == 1)
        #expect(failures.first?.category == .wellKnownCollision)
        #expect(failures.first?.message.contains("acme-challenge/mine") == true)
        #expect(!exec.ran(.build), "a declared collision must block before spending time on a build")
    }

    @Test("an active dynamic route claim colliding with a runtime reservation blocks before build")
    func wellKnownDynamicRuntimeCollisionBlocks() async throws {
        let siteDirectory = try makeWellKnownSiteDirectory()
        defer { try? FileManager.default.removeItem(at: siteDirectory) }
        let exec = FakeExecutor()
            .withRuntimeClaims([RuntimeOwnedPathClaim(
                id: "acme", owner: "cloudflare-managed-tls", path: "acme-challenge/", match: .prefix,
                capability: "RFC 8555 managed-TLS ownership")])
            .set(.build, exitCode: 0, output: "should not run")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let claim = WorkerRouteClaims.OwnedClaim(
            owner: "some-worker",
            claim: WorkerRouteClaim(path: "/.well-known/acme-challenge/http-01", match: .exact, methods: ["GET"], handler: "h"))
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDirectory, configDirectory: TestSiteLayout.configDirectory(for: siteDirectory), wellKnownDynamicClaims: [claim])
        guard case .blocked = result else {
            Issue.record("expected .blocked, got \(result)"); return
        }
        #expect(!exec.ran(.build))
    }

    @Test("a rejected well-known file (symlink) becomes an advisory warning, not a blocker")
    func wellKnownScanFindingBecomesWarning() async throws {
        let siteDirectory = try makeWellKnownSiteDirectory()
        defer { try? FileManager.default.removeItem(at: siteDirectory) }
        let wellKnownDir = siteDirectory.appendingPathComponent("public/.well-known", isDirectory: true)
        let outside = siteDirectory.appendingPathComponent("secret")
        try "shh".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: wellKnownDir.appendingPathComponent("linked"), withDestinationURL: outside)

        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let observedOutcome = LockedValue<PreDeployCheck.Outcome?>(nil)
        let result = await cmd.deploy(
            siteID: "s", siteDirectory: siteDirectory,
            configDirectory: TestSiteLayout.configDirectory(for: siteDirectory),
            onPreflight: { observedOutcome.value = $0 })
        guard case .succeeded = result else {
            Issue.record("expected .succeeded (a rejected file is advisory, not blocking), got \(result)"); return
        }
        guard case .passed(let warnings) = observedOutcome.value else {
            Issue.record("expected .passed with warnings, got \(String(describing: observedOutcome.value))"); return
        }
        #expect(warnings.contains { $0.category == .wellKnownArtifact })
        #expect(exec.ran(.build) && exec.ran(.preflight) && exec.ran(.deploy))
    }

    @Test("no well-known content and no claims deploys unaffected")
    func wellKnownCheckIsNoOpWhenEmpty() async throws {
        let siteDirectory = try makeWellKnownSiteDirectory()
        defer { try? FileManager.default.removeItem(at: siteDirectory) }
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDirectory, configDirectory: TestSiteLayout.configDirectory(for: siteDirectory))
        guard case .succeeded = result else {
            Issue.record("expected .succeeded, got \(result)"); return
        }
    }

    // MARK: #744/#748 build-seam wiring

    /// A `DeployExecutor` that implements the well-known build seam, records the manifest it was
    /// handed, and returns a canned outcome. Everything else delegates to the plain fake.
    private final class SeamExecutor: DeployExecutor, @unchecked Sendable {
        private let inner = FakeExecutor()
        private let lock = NSLock()
        private var outcome: WellKnownBuildSeamOutcome = .unsupported
        private(set) var receivedManifest: WellKnownClaimManifest?

        @discardableResult
        func returning(_ outcome: WellKnownBuildSeamOutcome) -> SeamExecutor {
            lock.lock(); self.outcome = outcome; lock.unlock()
            return self
        }

        @discardableResult
        func set(_ step: DeployStep, exitCode: Int32?, output: String) -> SeamExecutor {
            inner.set(step, exitCode: exitCode, output: output)
            return self
        }

        func ran(_ step: DeployStep) -> Bool { inner.ran(step) }

        func run(step: DeployStep, siteDirectory: URL, environment: [String: String], source: String) async -> DeployStepResult {
            await inner.run(step: step, siteDirectory: siteDirectory, environment: environment, source: source)
        }

        func runBuildWithClaimManifest(
            siteDirectory: URL, environment: [String: String], source: String, claimManifest: WellKnownClaimManifest
        ) async -> WellKnownBuildSeamOutcome {
            lock.withLock {
                receivedManifest = claimManifest
                return outcome
            }
        }
    }

    /// The whole point of the seam: the orchestrator owns the complete inventory (Worker activation
    /// lives in `Config/`, provider capabilities are host-side), so the runtime can only rescan its
    /// clone against what it is handed.
    @Test("the derived claim manifest carries every effective claim with its delivery class")
    func seamManifestCarriesEffectiveClaims() async throws {
        let siteDirectory = try makeWellKnownSiteDirectory(wellKnownFiles: ["humans.txt": "hi"])
        defer { try? FileManager.default.removeItem(at: siteDirectory) }
        let exec = SeamExecutor()
            .returning(.completed(DeployStepResult(exitCode: 0, output: ""), WellKnownBuildSeamResult(
                observedArtifacts: ["humans.txt"])))
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")
        let claim = WorkerRouteClaims.OwnedClaim(
            owner: "webfinger",
            claim: WorkerRouteClaim(path: "/.well-known/webfinger", match: .exact, methods: ["GET"], handler: "h"))

        _ = await DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
            .deploy(siteID: "s", siteDirectory: siteDirectory, configDirectory: TestSiteLayout.configDirectory(for: siteDirectory), wellKnownDynamicClaims: [claim])

        let entries = try #require(exec.receivedManifest?.entries)
        #expect(entries.contains { $0.path == "humans.txt" && $0.delivery == "userStatic" })
        #expect(entries.contains { $0.path == "webfinger" && $0.delivery == "dynamic" && $0.owner == "webfinger" })
        #expect(!exec.ran(.build), "the seam replaces the plain build step, it doesn't run alongside it")
    }

    @Test("an executor without the seam falls back to the plain build step")
    func seamUnsupportedFallsBackToPlainBuild() async throws {
        let siteDirectory = try makeWellKnownSiteDirectory()
        defer { try? FileManager.default.removeItem(at: siteDirectory) }
        let exec = SeamExecutor()
            .returning(.unsupported)
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")

        let result = await DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
            .deploy(siteID: "s", siteDirectory: siteDirectory, configDirectory: TestSiteLayout.configDirectory(for: siteDirectory))

        guard case .succeeded = result else { Issue.record("expected .succeeded, got \(result)"); return }
        #expect(exec.ran(.build))
    }

    @Test("a collision the runtime found in its own clone blocks the deploy with both owners named")
    func seamRuntimeCollisionBlocks() async throws {
        let siteDirectory = try makeWellKnownSiteDirectory()
        defer { try? FileManager.default.removeItem(at: siteDirectory) }
        let exec = SeamExecutor()
            .returning(.completed(
                DeployStepResult(exitCode: 1, output: "build failed"),
                WellKnownBuildSeamResult(findings: [.init(
                    path: "webfinger",
                    message: ".well-known/webfinger (static file in the site source) collides with /.well-known/webfinger claimed by webfinger (dynamic)")])))
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))

        let observedOutcome = LockedValue<PreDeployCheck.Outcome?>(nil)
        let result = await DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
            .deploy(siteID: "s", siteDirectory: siteDirectory, configDirectory: TestSiteLayout.configDirectory(for: siteDirectory), onPreflight: { observedOutcome.value = $0 })

        guard case .blocked(let failures, _) = result else {
            Issue.record("expected .blocked, got \(result)"); return
        }
        #expect(failures.count == 1)
        #expect(failures.first?.category == .wellKnownCollision)
        #expect(failures.first?.file == "public/.well-known/webfinger")
        #expect(failures.first?.message.contains("claimed by webfinger (dynamic)") == true)
        if case .blocked = observedOutcome.value {} else {
            Issue.record("expected the preflight observer to see .blocked, got \(String(describing: observedOutcome.value))")
        }
        #expect(!exec.ran(.preflight), "a collision stops the deploy before the security scan runs")
    }

    /// An ordinary build failure carries no findings; it must stay a plain `.failed`, not get
    /// dressed up as a security block.
    @Test("a build failure with no seam findings stays a plain failure")
    func seamBuildFailureWithoutFindingsIsNotBlocked() async throws {
        let siteDirectory = try makeWellKnownSiteDirectory()
        defer { try? FileManager.default.removeItem(at: siteDirectory) }
        let exec = SeamExecutor()
            .returning(.completed(DeployStepResult(exitCode: 2, output: "syntax error"), WellKnownBuildSeamResult()))

        let result = await DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
            .deploy(siteID: "s", siteDirectory: siteDirectory, configDirectory: TestSiteLayout.configDirectory(for: siteDirectory))

        guard case .failed(_, let exitCode) = result else {
            Issue.record("expected .failed, got \(result)"); return
        }
        #expect(exitCode == 2)
    }

    @Test("a static claim missing from the built output becomes an advisory warning")
    func seamMissingArtifactBecomesWarning() async throws {
        let siteDirectory = try makeWellKnownSiteDirectory(wellKnownFiles: ["humans.txt": "hi"])
        defer { try? FileManager.default.removeItem(at: siteDirectory) }
        let exec = SeamExecutor()
            .returning(.completed(DeployStepResult(exitCode: 0, output: ""), WellKnownBuildSeamResult()))
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")

        let observedOutcome = LockedValue<PreDeployCheck.Outcome?>(nil)
        let result = await DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
            .deploy(siteID: "s", siteDirectory: siteDirectory, configDirectory: TestSiteLayout.configDirectory(for: siteDirectory), onPreflight: { observedOutcome.value = $0 })

        guard case .succeeded = result else { Issue.record("expected .succeeded, got \(result)"); return }
        guard case .passed(let warnings) = observedOutcome.value else {
            Issue.record("expected .passed with warnings, got \(String(describing: observedOutcome.value))"); return
        }
        #expect(warnings.contains {
            $0.category == .wellKnownArtifact && $0.file == "dist/.well-known/humans.txt"
        })
    }

    @Test("a cancelled seam build reports termination rather than a spurious failure reason")
    func seamCancelledBuildTerminates() async throws {
        let siteDirectory = try makeWellKnownSiteDirectory()
        defer { try? FileManager.default.removeItem(at: siteDirectory) }
        let exec = SeamExecutor().returning(.cancelled)

        let result = await DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
            .deploy(siteID: "s", siteDirectory: siteDirectory, configDirectory: TestSiteLayout.configDirectory(for: siteDirectory))

        #expect(result == .failed(reason: "build was terminated", exitCode: nil))
    }

    // MARK: Host environment curation

    @Test("hostDeployEnvironment retains PATH, HOME, and CI")
    func hostEnvRetainsEssentials() {
        let env = DeployCommand.hostDeployEnvironment([
            "PATH": "/usr/bin:/bin",
            "HOME": "/Users/dev",
            "CI": "true",
            "UNRELATED_SECRET": "leaked",
        ])
        #expect(env["PATH"] == "/usr/bin:/bin")
        #expect(env["HOME"] == "/Users/dev")
        #expect(env["CI"] == "true")
        #expect(env["UNRELATED_SECRET"] == nil)
    }

    @Test("hostDeployEnvironment excludes unrelated secrets")
    func hostEnvExcludesSecrets() {
        let env = DeployCommand.hostDeployEnvironment([
            "PATH": "/usr/bin",
            "HOME": "/tmp",
            "AWS_SECRET_ACCESS_KEY": "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            "GITHUB_TOKEN": "ghp_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
            "NPM_TOKEN": "npm_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
            "DATABASE_URL": "postgres://user:pass@host/db",
        ])
        #expect(env["AWS_SECRET_ACCESS_KEY"] == nil, "AWS key must not leak into build/preflight")
        #expect(env["GITHUB_TOKEN"] == nil, "GitHub token must not leak into build/preflight")
        #expect(env["NPM_TOKEN"] == nil, "npm token must not leak into build/preflight")
        #expect(env["DATABASE_URL"] == nil, "database URL must not leak into build/preflight")
        #expect(env["PATH"] == "/usr/bin", "PATH must be retained")
        #expect(env["HOME"] == "/tmp", "HOME must be retained")
    }

    @Test("hostDeployEnvironment excludes CLOUDFLARE_API_TOKEN")
    func hostEnvExcludesCloudflareToken() {
        let env = DeployCommand.hostDeployEnvironment([
            "PATH": "/usr/bin",
            "CLOUDFLARE_API_TOKEN": "cf-secret-token",
        ])
        #expect(env["CLOUDFLARE_API_TOKEN"] == nil,
                "CLOUDFLARE_API_TOKEN must not reach build/preflight — it's added only to the deploy step")
        #expect(env["PATH"] == "/usr/bin")
    }

    @Test("hostDeployEnvironment passes through PUBLIC_*, VITE_*, and ASTRO_* prefixed vars")
    func hostEnvPassesThroughBuildPrefixes() {
        let env = DeployCommand.hostDeployEnvironment([
            "PATH": "/usr/bin",
            "PUBLIC_API_URL": "https://api.example.com",
            "PUBLIC_SITE_NAME": "My Site",
            "VITE_APP_TITLE": "Title",
            "ASTRO_TELEMETRY_DISABLED": "1",
            "SECRET_KEY": "should-be-stripped",
        ])
        #expect(env["PUBLIC_API_URL"] == "https://api.example.com")
        #expect(env["PUBLIC_SITE_NAME"] == "My Site")
        #expect(env["VITE_APP_TITLE"] == "Title")
        #expect(env["ASTRO_TELEMETRY_DISABLED"] == "1")
        #expect(env["SECRET_KEY"] == nil)
    }

    // MARK: Pre-spawn refusal (no work wasted)

    @Test("Refuses before any step when token source returns nil")
    func refusesBeforeStepsWhenTokenNil() async {
        let exec = FakeExecutor().onRun(.build, { Issue.record("build must not run when token is missing") })
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { nil }), executor: exec)
        let result = await cmd.deploy(siteID: "mysite", siteDirectory: tmpDir, configDirectory: freshConfigDirectory())
        guard case .failed(let reason, let exit) = result else {
            Issue.record("expected .failed, got \(result)"); return
        }
        #expect(reason.contains("CLOUDFLARE_API_TOKEN"))
        #expect(exit == nil)
        #expect(!exec.ran(.build))
    }

    @Test("Refuses before any step when token source returns empty string")
    func refusesBeforeStepsWhenTokenEmpty() async {
        let exec = FakeExecutor()
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "" }), executor: exec)
        let result = await cmd.deploy(siteID: "mysite", siteDirectory: tmpDir, configDirectory: freshConfigDirectory())
        guard case .failed(let reason, _) = result else {
            Issue.record("expected .failed, got \(result)"); return
        }
        #expect(reason.contains("CLOUDFLARE_API_TOKEN"))
        #expect(!exec.ran(.build))
    }

    // MARK: Build step

    @Test("Fails when build exits non-zero, and does not run preflight or the deploy")
    func failsWhenBuildExitsNonZero() async {
        let exec = FakeExecutor().set(.build, exitCode: 2, output: "astro: type error")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let result = await cmd.deploy(siteID: "mysite", siteDirectory: tmpDir, configDirectory: freshConfigDirectory())
        guard case .failed(let reason, let exit) = result else {
            Issue.record("expected .failed, got \(result)"); return
        }
        #expect(exit == 2)
        #expect(reason.contains("build") && reason.contains("2"))
        #expect(!exec.ran(.preflight) && !exec.ran(.deploy))
    }

    @Test("Fails with the executor's reason when build is unavailable (nil exit)")
    func failsWhenBuildUnavailable() async {
        let exec = FakeExecutor().set(.build, exitCode: nil, output: "vendored npm not found — rebuild the app")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let result = await cmd.deploy(siteID: "mysite", siteDirectory: tmpDir, configDirectory: freshConfigDirectory())
        guard case .failed(let reason, _) = result else {
            Issue.record("expected .failed, got \(result)"); return
        }
        #expect(reason.contains("vendored npm"))
    }

    // MARK: Preflight step

    @Test("Returns blocked and does not deploy when preflight JSON blocks")
    func blockedPreflightShortCircuits() async {
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: false))
            .onRun(.deploy, { Issue.record("the deploy must not run when preflight blocks") })
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let result = await cmd.deploy(siteID: "mysite", siteDirectory: tmpDir, configDirectory: freshConfigDirectory())
        guard case .blocked(let failures, _) = result else {
            Issue.record("expected .blocked, got \(result)"); return
        }
        #expect(failures.count == 1)
        #expect(failures[0].category == .piiEmail)
        #expect(failures[0].file == "dist/index.html")
        #expect(!exec.ran(.deploy))
    }

    @Test("Fails when preflight output is not parseable JSON (and does not deploy)")
    func failsWhenPreflightErrors() async {
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 1, output: "Error: tsx not installed")
            .onRun(.deploy, { Issue.record("the deploy must not run when preflight errored") })
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let result = await cmd.deploy(siteID: "mysite", siteDirectory: tmpDir, configDirectory: freshConfigDirectory())
        guard case .failed(let reason, _) = result else {
            Issue.record("expected .failed, got \(result)"); return
        }
        #expect(reason.lowercased().contains("pre-deploy scan"))
        #expect(!exec.ran(.deploy))
    }

    @Test("Fires onPreflight with the resolved outcome")
    func firesOnPreflight() async {
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: #"{"version":1,"ok":true,"failures":[],"warnings":[{"category":"missing-og-image","message":"no og image","remediation":"add one"}]}"#)
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")
        let observed = Mutex<PreDeployCheck.Outcome?>(nil)
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        _ = await cmd.deploy(siteID: "t", siteDirectory: tmpDir, configDirectory: freshConfigDirectory(), onPreflight: { observed.set($0) })
        guard case .passed(let warnings) = observed.get() else {
            Issue.record("expected .passed outcome observed"); return
        }
        #expect(warnings.first?.category == .missingOgImage)
    }

    // MARK: Deploy failure surfacing

    @Test("Fails when cf exits non-zero")
    func failsWhenCfExitsNonZero() async {
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 10, output: "Error: authentication failed")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let result = await cmd.deploy(siteID: "mysite", siteDirectory: tmpDir, configDirectory: freshConfigDirectory())
        guard case .failed(let reason, let exit) = result else {
            Issue.record("expected .failed, got \(result)"); return
        }
        #expect(exit == 10)
        #expect(reason.contains("10"))
    }

    @Test("Fails semantically when cf exits 0 but no published URL")
    func failsWhenZeroExitButNoURL() async {
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Did some thing.\nNo anchor here.")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let result = await cmd.deploy(siteID: "mysite", siteDirectory: tmpDir, configDirectory: freshConfigDirectory())
        guard case .failed(let reason, let exit) = result else {
            Issue.record("expected .failed, got \(result)"); return
        }
        #expect(exit == 0)
        #expect(reason.lowercased().contains("url"))
    }

    @Test("Ignores URLs before the published anchor")
    func ignoresURLsBeforeAnchor() async {
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "See https://developers.cloudflare.com/workers for help.\nPublished angle-app (1.23 sec)\n  https://angle-app.example.workers.dev")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let result = await cmd.deploy(siteID: "mysite", siteDirectory: tmpDir, configDirectory: freshConfigDirectory())
        guard case .succeeded(let url, _) = result else {
            Issue.record("expected .succeeded, got \(result)"); return
        }
        #expect(url.host == "angle-app.example.workers.dev")
    }

    // MARK: Worker-name collision (#740)

    /// A fresh, empty subdirectory under the system temp dir — distinct from the shared `tmpDir`
    /// (which is the temp root itself, used elsewhere only as a `cd`-able path) because these
    /// tests write real `.site-config` contents that must not leak between test runs.
    private func makeSiteDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("A successful deploy records workerDeployed in Config/settings.plist, never in .site-config (#1960)")
    func successfulDeployMarksWorkerDeployed() async throws {
        let siteDir = makeSiteDirectory()
        let configDir = TestSiteLayout.configDirectory(for: siteDir)
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: configDir)
        guard case .succeeded = result else { Issue.record("expected .succeeded, got \(result)"); return }
        let settings = try await SiteConfigStore(configDirectory: configDir).load()
        #expect(settings.workerDeployed == true)
        let config = (try? String(contentsOf: siteDir.appendingPathComponent(".site-config"), encoding: .utf8)) ?? ""
        #expect(SiteConfigFile.value(forKey: "CF_WORKER_DEPLOYED", in: config) == nil,
                "deploy history is app-owned state and must not be written into the clonable Source/ repo")
    }

    @Test("workerDeployed and SITE_URL are both recorded for a .transfer-domain site (#1085)")
    func workerDeployedMarkerNotConfoundedByCustomDomain() async throws {
        let siteDir = makeSiteDirectory()
        let configDir = TestSiteLayout.configDirectory(for: siteDir)
        let configURL = siteDir.appendingPathComponent(".site-config")
        try? "DOMAIN=example.com\n".write(to: configURL, atomically: true, encoding: .utf8)
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: configDir)
        guard case .succeeded = result else { Issue.record("expected .succeeded, got \(result)"); return }
        let config = try! String(contentsOf: configURL, encoding: .utf8)
        // Nothing attaches DOMAIN to a live Worker yet (#1077), so SITE_URL must still be
        // recorded as the real, reachable fallback (#1085) — it's no longer skipped just
        // because a custom domain is configured.
        #expect(SiteConfigFile.value(forKey: "SITE_URL", in: config) == "https://x.workers.dev")
        let settings = try await SiteConfigStore(configDirectory: configDir).load()
        #expect(settings.workerDeployed == true)
    }

    /// Writes `.site-config` with the given `CF_PROJECT_NAME` and, if `deployedBefore`, the
    /// `SiteSettings.workerDeployed` marker into the site's test `Config/` — the two inputs
    /// `checkWorkerNameConflict` reads (#1960).
    private func makeSiteDirectory(projectName: String?, deployedBefore: Bool) -> URL {
        let dir = makeSiteDirectory()
        if let projectName {
            try? "CF_PROJECT_NAME=\(projectName)\n"
                .write(to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        }
        if deployedBefore {
            try? SiteConfigStore.write(SiteSettings(workerDeployed: true), to: TestSiteLayout.configDirectory(for: dir))
        }
        return dir
    }

    @Test("First deploy with a name that already exists remotely returns .workerNameConflict before any step runs")
    func firstDeployNameTakenReturnsConflict() async {
        let siteDir = makeSiteDirectory(projectName: "taken-name", deployedBefore: false)
        let exec = FakeExecutor().onRun(.build, { Issue.record("build must not run on a worker-name conflict") })
        let cmd = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "tok" },
                workerScriptNamesSource: { _ in ["taken-name", "other-site"] }
            ),
            executor: exec
        )
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: TestSiteLayout.configDirectory(for: siteDir))
        guard case .workerNameConflict(let name) = result else {
            Issue.record("expected .workerNameConflict, got \(result)"); return
        }
        #expect(name == "taken-name")
        #expect(!exec.ran(.build))
    }

    @Test("First deploy with a name that's free proceeds to build")
    func firstDeployNameFreeProceeds() async {
        let siteDir = makeSiteDirectory(projectName: "my-new-site", deployedBefore: false)
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")
        let cmd = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "tok" },
                workerScriptNamesSource: { _ in ["some-other-site"] }
            ),
            executor: exec
        )
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: TestSiteLayout.configDirectory(for: siteDir))
        guard case .succeeded = result else { Issue.record("expected .succeeded, got \(result)"); return }
        #expect(exec.ran(.build))
    }

    @Test("With no Worker name from the caller or .site-config there is nothing to check")
    func noProjectNameSkipsCheck() async {
        let siteDir = makeSiteDirectory(projectName: nil, deployedBefore: false)
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")
        let cmd = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "tok" },
                workerScriptNamesSource: { _ in Issue.record("must not be called without a name to check"); return [] }
            ),
            executor: exec
        )
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: TestSiteLayout.configDirectory(for: siteDir))
        guard case .succeeded = result else { Issue.record("expected .succeeded, got \(result)"); return }
    }

    @Test("workerDeployed already set skips the check regardless of remote state (no regression on redeploys)")
    func alreadyDeployedSkipsCheck() async {
        let siteDir = makeSiteDirectory(projectName: "my-site", deployedBefore: true)
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")
        let cmd = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "tok" },
                // Even though the name is "taken" by this same call, a redeploy must not be blocked.
                workerScriptNamesSource: { _ in ["my-site"] }
            ),
            executor: exec
        )
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: TestSiteLayout.configDirectory(for: siteDir))
        guard case .succeeded = result else { Issue.record("expected .succeeded, got \(result)"); return }
    }

    @Test("workerProvisioned already set skips the check regardless of remote state (#1075)")
    func alreadyProvisionedSkipsCheck() async {
        let siteDir = makeSiteDirectory(projectName: "my-site", deployedBefore: false)
        // Marks the name as confirmed-ours without a full deploy ever having succeeded — the
        // signal `SocialWorkerProvisionCommand.provision()` persists once its own pre-provisioning
        // check passes, even if that attempt then fails for an unrelated reason.
        await CloudflareDeployTarget.persistWorkerProvisioned(configDirectory: TestSiteLayout.configDirectory(for: siteDir))
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")
        let cmd = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "tok" },
                // Even though the name is "taken" by this same call, a retry of this site's own
                // provisioning must not be blocked.
                workerScriptNamesSource: { _ in ["my-site"] }
            ),
            executor: exec
        )
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: TestSiteLayout.configDirectory(for: siteDir))
        guard case .succeeded = result else { Issue.record("expected .succeeded, got \(result)"); return }
    }

    @Test("persistWorkerProvisioned is idempotent, never clears an already-set flag, and keeps other settings")
    func persistWorkerProvisionedIsIdempotent() async throws {
        let configDir = TestSiteLayout.configDirectory(for: makeSiteDirectory())
        try SiteConfigStore.write(SiteSettings(displayName: "Kept"), to: configDir)
        await CloudflareDeployTarget.persistWorkerProvisioned(configDirectory: configDir)
        await CloudflareDeployTarget.persistWorkerProvisioned(configDirectory: configDir)
        let settings = try await SiteConfigStore(configDirectory: configDir).load()
        #expect(settings.workerProvisioned == true)
        #expect(settings.displayName == "Kept", "a marker write is a read-modify-write, never a whole-file replace")
    }

    // MARK: First-deploy detection

    @Test("hasDeployedBefore is false when workerDeployed is absent")
    func hasDeployedBeforeFalseWhenAbsent() async throws {
        let dir = makeSiteDirectory()
        #expect(await !CloudflareDeployTarget.hasDeployedBefore(configDirectory: TestSiteLayout.configDirectory(for: dir)))
    }

    @Test("hasDeployedBefore is true when workerDeployed is set")
    func hasDeployedBeforeTrueWhenSet() async throws {
        let dir = makeSiteDirectory(projectName: nil, deployedBefore: true)
        #expect(await CloudflareDeployTarget.hasDeployedBefore(configDirectory: TestSiteLayout.configDirectory(for: dir)))
    }

    @Test("When Cloudflare doesn't answer the name check, only a published site goes on (#2771)", arguments: [true, false])
    func unansweredNameCheck(deployedBefore: Bool) async {
        let siteDir = makeSiteDirectory(projectName: "my-new-site", deployedBefore: deployedBefore)
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")
        let cmd = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "tok" },
                workerScriptNamesSource: { _ in throw CloudflareError.http(status: 500) }
            ),
            executor: exec
        )
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: TestSiteLayout.configDirectory(for: siteDir))
        if deployedBefore {
            guard case .succeeded = result else { Issue.record("expected .succeeded, got \(result)"); return }
        } else {
            guard case .failed(let reason, nil) = result else { Issue.record("expected .failed, got \(result)"); return }
            #expect(OwnerPhrasing.operationKind(for: reason) == .nameCheckUnavailable)
            #expect(!exec.ran(.build))
        }
    }

    @Test("A name check that Cloudflare refuses for the sign-in asks for a new sign-in, before the build", arguments: [
        CloudflareError.unauthorized, .http(status: 400), .api(message: "no Cloudflare account visible to this token"),
    ])
    func refusedSignIn(error: CloudflareError) async {
        let siteDir = makeSiteDirectory(projectName: "my-new-site", deployedBefore: false)
        let exec = FakeExecutor()
        let cmd = DeployCommand(
            target: CloudflareDeployTarget(tokenSource: { "old-token" }, workerScriptNamesSource: { _ in throw error }),
            executor: exec)
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: TestSiteLayout.configDirectory(for: siteDir))
        guard case .failed(let reason, nil) = result else { Issue.record("expected .failed, got \(result)"); return }
        #expect(OwnerPhrasing.operationKind(for: reason).needsCloudflareSignIn)
        #expect(!exec.ran(.build))
    }

    @Test("A sign-in that couldn't be renewed with no connection doesn't ask for a new one")
    func unavailableRefresh() async {
        let siteDir = makeSiteDirectory(projectName: "my-new-site", deployedBefore: true)
        let exec = FakeExecutor()
        let cmd = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { throw CloudflareOAuthError.refreshUnavailable("offline") },
                workerScriptNamesSource: { _ in [] }),
            executor: exec)
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: TestSiteLayout.configDirectory(for: siteDir))
        guard case .failed(let reason, nil) = result else { Issue.record("expected .failed, got \(result)"); return }
        #expect(OwnerPhrasing.operationKind(for: reason) == .cloudflareUnreachable)
        #expect(!exec.ran(.build))
    }

    // MARK: Domain config drift (#1173)

    /// Writes `anglesite.json` declaring only `domain.hostname` (nothing else — the drift source
    /// closure supplies canned findings directly, so no DNS/edge sections are needed).
    private func makeSiteDirectory(declaredHostname: String?) -> URL {
        let dir = makeSiteDirectory()
        if let declaredHostname {
            var config = DomainConfig()
            config.domain = DomainConfig.Domain(hostname: declaredHostname)
            try? DomainConfigStore(sourceDirectory: dir).save(config)
        }
        return dir
    }

    private func makeFinding(title: String = "Missing managed DNS record") -> DomainConfigAudit.Finding {
        DomainConfigAudit.Finding(
            category: .dns, title: title, detail: "detail", remediation: .informational)
    }

    @Test("Drift found for a declared domain returns .domainConfigDrift before any step runs")
    func declaredDomainWithDriftReturnsDomainConfigDrift() async {
        let siteDir = makeSiteDirectory(declaredHostname: "example.com")
        let exec = FakeExecutor().onRun(.build, { Issue.record("build must not run when domain config drift is found") })
        let finding = makeFinding()
        let cmd = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "tok" },
                domainConfigDriftSource: { _, _, _ in [finding] }
            ),
            executor: exec
        )
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: TestSiteLayout.configDirectory(for: siteDir))
        guard case .domainConfigDrift(let findings) = result else {
            Issue.record("expected .domainConfigDrift, got \(result)"); return
        }
        #expect(findings == [finding])
        #expect(!exec.ran(.build))
    }

    @Test("No drift for a declared domain proceeds to build")
    func declaredDomainWithNoDriftProceeds() async {
        let siteDir = makeSiteDirectory(declaredHostname: "example.com")
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")
        let cmd = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "tok" },
                domainConfigDriftSource: { _, _, _ in [] }
            ),
            executor: exec
        )
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: TestSiteLayout.configDirectory(for: siteDir))
        guard case .succeeded = result else { Issue.record("expected .succeeded, got \(result)"); return }
    }

    @Test("A check that couldn't be made doesn't block a deploy, and isn't counted beside real drift")
    func uncheckedDomainSettingIsNotDrift() async {
        let siteDir = makeSiteDirectory(declaredHostname: "example.com")
        let unchecked = DomainConfigAudit.Finding(
            category: .edge, title: "Bot Fight Mode couldn't be checked", detail: "x",
            remediation: .informational, isDrift: false)
        let drift = makeFinding()
        #expect(await CloudflareDeployTarget.checkDomainConfigDrift(
            siteDirectory: siteDir, apiToken: "tok", domainConfigDriftSource: { _, _, _ in [unchecked] }) == nil)
        guard case .domainConfigDrift(let findings) = await CloudflareDeployTarget.checkDomainConfigDrift(
            siteDirectory: siteDir, apiToken: "tok", domainConfigDriftSource: { _, _, _ in [unchecked, drift] })
        else { Issue.record("expected .domainConfigDrift"); return }
        #expect(findings == [drift])
    }

    @Test("No declared domain skips the check entirely (fail open, source never called)")
    func noDeclaredDomainSkipsDriftCheck() async {
        let siteDir = makeSiteDirectory(declaredHostname: nil)
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")
        let cmd = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "tok" },
                domainConfigDriftSource: { _, _, _ in
                    Issue.record("must not be called when no domain is declared")
                    return []
                }
            ),
            executor: exec
        )
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: TestSiteLayout.configDirectory(for: siteDir))
        guard case .succeeded = result else { Issue.record("expected .succeeded, got \(result)"); return }
    }

    @Test("A thrown error from domainConfigDriftSource fails open and proceeds to build")
    func domainConfigDriftSourceErrorFailsOpen() async {
        let siteDir = makeSiteDirectory(declaredHostname: "example.com")
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published x (0.1 sec)\n  https://x.workers.dev")
        let cmd = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "tok" },
                domainConfigDriftSource: { _, _, _ in throw CloudflareError.http(status: 500) }
            ),
            executor: exec
        )
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: TestSiteLayout.configDirectory(for: siteDir))
        guard case .succeeded = result else { Issue.record("expected .succeeded (fail open), got \(result)"); return }
    }

    @Test("Finds the URL in the Uploaded/Deployed wording")
    func findsURLWithUploadedDeployedWording() async {
        // cf does not print a "Published" line — it prints separate
        // "Uploaded"/"Deployed" status lines. The workers.dev URL itself is the version-independent
        // signal `extractDeployedURL` should key off.
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: """
                Total Upload: 12.34 KiB / gzip: 5.67 KiB
                Uploaded angle-app (1.23 sec)
                Deployed angle-app triggers (0.45 sec)
                  https://angle-app.example.workers.dev
                Current Version ID: abc-123
                """)
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let result = await cmd.deploy(siteID: "mysite", siteDirectory: tmpDir, configDirectory: freshConfigDirectory())
        guard case .succeeded(let url, _) = result else {
            Issue.record("expected .succeeded, got \(result)"); return
        }
        #expect(url.host == "angle-app.example.workers.dev")
    }

    @Test("extractDeployedURL finds a workers.dev URL with no recognized anchor line at all")
    func extractDeployedURLFindsWorkersDevWithoutAnchor() {
        let url = CloudflareDeployTarget.extractDeployedURL(from: "some future cf wording\n  https://angle-app.example.workers.dev\ndone")
        #expect(url?.host == "angle-app.example.workers.dev")
    }

    @Test("extractDeployedURL falls back to the Deployed/Uploaded anchor for a custom-domain deploy with no workers.dev URL")
    func extractDeployedURLCustomDomainAnchorFallback() {
        let url = CloudflareDeployTarget.extractDeployedURL(from: "Deployed angle-app triggers (0.45 sec)\n  https://example.com")
        #expect(url == URL(string: "https://example.com"))
    }

    @Test("extractDeployedURL reads cf deploy's report inside its | gutter, past a bindings table that names a URL (#2081)")
    func extractDeployedURLReadsCfGutter() {
        // `cf deploy` prints its status lines inside its log gutter. The bindings table
        // before them carries the site's own URL as a text binding, which must not be taken.
        let output = """
            ├  Deploy
            |  Your Worker has access to the following bindings:
            |  env.SITE_URL ("https://example.com")                    Environment Variable
            |  Uploaded angle-app (3.10 sec)
            |  Deployed angle-app triggers (0.52 sec)
            |    https://www.example.com
            |  Current Version ID: 0b5f1a7e-1234-4cde-8f00-0123456789ab
            """
        #expect(CloudflareDeployTarget.extractDeployedURL(from: output) == URL(string: "https://www.example.com"))
        #expect(CloudflareDeployTarget.withoutLogGutter("|    https://www.example.com") == "https://www.example.com")
        #expect(CloudflareDeployTarget.withoutLogGutter("\u{2502}  Deployed x") == "Deployed x")
        #expect(CloudflareDeployTarget.withoutLogGutter("Deployed x") == "Deployed x")
        #expect(CloudflareDeployTarget.withoutLogGutter("  Uploaded x") == "  Uploaded x", "other lines stay as they are")
    }

    @Test("extractDeployedURL prefers the anchored workers.dev URL over an incidental one mentioned earlier")
    func extractDeployedURLIgnoresIncidentalWorkersDevBeforeAnchor() {
        // A workers.dev URL mentioned before the anchor line (e.g. an "you already have a
        // subdomain" notice) must not outrank the actual deploy result after the anchor.
        let url = CloudflareDeployTarget.extractDeployedURL(from: """
            Note: your account already has a workers.dev subdomain: https://myaccount.workers.dev
            Deployed angle-app triggers (0.45 sec)
              https://angle-app.example.workers.dev
            """)
        #expect(url?.host == "angle-app.example.workers.dev")
    }

    // MARK: Scan report parsing helper

    @Test("parseScanReport maps ok/blocked/error correctly")
    func parseScanReport() {
        if case .passed(let w) = DeployCommand.parseScanReport(output: scanJSON(ok: true), exitCode: 0) {
            #expect(w.isEmpty)
        } else { Issue.record("expected .passed") }

        if case .blocked(let f, _) = DeployCommand.parseScanReport(output: scanJSON(ok: false), exitCode: 0) {
            #expect(f.first?.category == .piiEmail)
        } else { Issue.record("expected .blocked") }

        if case .error(let reason) = DeployCommand.parseScanReport(output: "not json", exitCode: 1) {
            #expect(reason.contains("exit 1"))
        } else { Issue.record("expected .error for non-JSON exit 1") }

        if case .error(let reason) = DeployCommand.parseScanReport(output: "not json", exitCode: 0) {
            #expect(reason.contains("no JSON"))
        } else { Issue.record("expected .error for non-JSON exit 0") }
    }

    // MARK: Host-executor parity (real subprocess via HostDeployExecutor)

    /// One end-to-end test that runs the REAL `HostDeployExecutor` against `/bin/sh` fixtures so the
    /// host spawn/snapshot/parse path stays covered. Per-step resolvers are injected so no vendored
    /// Node bundle is required.
    @Test("Host executor parity: real build + preflight + deploy sh fixtures → succeeded")
    func hostExecutorParity() async {
        let center = LogCenter()
        let exec = HostDeployExecutor(
            supervisor: ProcessSupervisor(),
            logCenter: center,
            resolveCommand: { step in
                { _ in
                    switch step {
                    case .build:
                        return .run(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo building; exit 0"])
                    case .preflight:
                        return .run(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", #"echo '{"version":1,"ok":true,"failures":[],"warnings":[]}'; exit 0"#])
                    case .deploy:
                        return .run(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo 'Published angle-app (1.23 sec)'; echo '  https://angle-app.example.workers.dev'; exit 0"])
                    case .bundleUpload:
                        return .unavailable(reason: "not exercised in this test")
                    case .githubPagesPublish:
                        return .unavailable(reason: "not exercised in this test")
                    case .cfSubcommand:
                        return .unavailable(reason: "not exercised in this test")
                    }
                }
            }
        )
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "fake-token" }), executor: exec)
        let result = await cmd.deploy(siteID: "mysite", siteDirectory: tmpDir, configDirectory: freshConfigDirectory())
        guard case .succeeded(let url, _) = result else {
            Issue.record("expected .succeeded, got \(result)"); return
        }
        #expect(url == URL(string: "https://angle-app.example.workers.dev")!)
        // Build output reached LogCenter under the build source.
        let lines = await center.snapshot()
        #expect(lines.contains { $0.source == "deploy:mysite:build" && $0.text == "building" })
    }

    @Test("Host executor parity: deploy step sees CLOUDFLARE_API_TOKEN in its environment")
    func hostExecutorPassesToken() async {
        let center = LogCenter()
        let exec = HostDeployExecutor(
            supervisor: ProcessSupervisor(),
            logCenter: center,
            resolveCommand: { step in
                { _ in
                    switch step {
                    case .build:
                        return .run(executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: [])
                    case .preflight:
                        return .run(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", #"echo '{"version":1,"ok":true,"failures":[],"warnings":[]}'"#])
                    case .deploy:
                        return .run(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo \"TOKEN=$CLOUDFLARE_API_TOKEN\"; echo 'Published x (0.1 sec)'; echo '  https://x.workers.dev'"])
                    case .bundleUpload:
                        return .unavailable(reason: "not exercised in this test")
                    case .githubPagesPublish:
                        return .unavailable(reason: "not exercised in this test")
                    case .cfSubcommand:
                        return .unavailable(reason: "not exercised in this test")
                    }
                }
            }
        )
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "secret-token-abc" }), executor: exec)
        let result = await cmd.deploy(siteID: "mysite", siteDirectory: tmpDir, configDirectory: freshConfigDirectory())
        guard case .succeeded = result else { Issue.record("expected .succeeded, got \(result)"); return }
        let lines = await center.snapshot()
        #expect(lines.first(where: { $0.text.contains("TOKEN=") })?.text == "TOKEN=secret-token-abc")
    }

    // MARK: Cancellation (real HostDeployExecutor → SIGTERM)

    /// Poll `center` for a marker line up to `timeout`. Returns true once it appears.
    private func waitForMarker(_ marker: String, in center: LogCenter, timeout: Duration = .seconds(3)) async -> Bool {
        (try? await waitUntil("marker '\(marker)'", timeout: timeout) {
            await center.snapshot().contains { $0.text.contains(marker) }
        }) != nil
    }

    /// Budget for observing the fixture's readiness marker — a "has the deploy step started
    /// yet" wait, generous because the build and preflight steps run first. The SIGTERM marker
    /// itself is no longer polled for: see `cancellationTerminatesDeploy`.
    private static let startObservationTimeout: Duration = .seconds(30)

    @Test("Cancelling the task actually SIGTERMs the in-flight deploy subprocess")
    func cancellationTerminatesDeploy() async {
        // Token + build (/usr/bin/true) + preflight pass quickly, then the deploy blocks. Cancelling
        // the deploy must kill it: `.failed(terminated)` AND the process reports the SIGTERM
        // trap. The fixture arms the trap, then echoes __STARTED__ so we cancel exactly once
        // the deploy is running. Cancellation resolves only after the child has really exited and
        // its output is drained (`ProcessSupervisor.waitForExitOrTerminate`, #1758), so the marker
        // is asserted from that settled state — no polling, no wall-clock budget. See
        // `SIGTERMTrapFixture` (AuditCommandTests) for why the fixture backgrounds its `sleep`.
        let center = LogCenter()
        let exec = HostDeployExecutor(
            supervisor: ProcessSupervisor(),
            logCenter: center,
            resolveCommand: { step in
                { _ in
                    switch step {
                    case .build:
                        return .run(executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: [])
                    case .preflight:
                        return .run(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", #"echo '{"version":1,"ok":true,"failures":[],"warnings":[]}'"#])
                    case .deploy:
                        return .run(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", SIGTERMTrapFixture.script])
                    case .bundleUpload:
                        return .unavailable(reason: "not exercised in this test")
                    case .githubPagesPublish:
                        return .unavailable(reason: "not exercised in this test")
                    case .cfSubcommand:
                        return .unavailable(reason: "not exercised in this test")
                    }
                }
            }
        )
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let task = Task { await cmd.deploy(siteID: "site", siteDirectory: dir, configDirectory: freshConfigDirectory()) }
        #expect(await waitForMarker("__STARTED__", in: center, timeout: Self.startObservationTimeout), "the deploy never started")
        task.cancel()
        let result = await task.value
        guard case .failed(let reason, _) = result else {
            Issue.record("expected .failed(terminated), got \(result)"); return
        }
        #expect(reason.contains("terminated"))
        let texts = await center.snapshot().map(\.text)
        #expect(texts.contains("__SIGTERM__"), "the deploy subprocess was not actually SIGTERM'd: \(texts)")
        #expect(!texts.contains("__COMPLETED__"), "the deploy ran to completion despite cancellation: \(texts)")
    }

    // MARK: Route coverage (#530)

    @Test("a fresh Config/ with no deployed-routes snapshot: no route-coverage warnings")
    func routeCoverageQuietWithoutSnapshot() async {
        let configDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeployCommandTests-config-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: configDir) }
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "building…")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published s (1.0 sec)\n  https://s.example.workers.dev")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let outcomes = Locked<[PreDeployCheck.Outcome]>([])
        _ = await cmd.deploy(
            siteID: "s", siteDirectory: tmpDir,
            configDirectory: configDir,
            onPreflight: { outcomes.append($0) })
        guard case .passed(let warnings) = outcomes.get().first else {
            Issue.record("expected .passed"); return
        }
        #expect(warnings.isEmpty)
    }

    @Test("orphaned route with no redirect adds a warning to the preflight outcome")
    func orphanedRouteAddsWarning() async {
        let configDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeployCommandTests-config-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: configDir) }
        try? DeployedRoutesSnapshot.save(["/about", "/old-page"], to: configDir)

        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "building…")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published s (1.0 sec)\n  https://s.example.workers.dev")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let outcomes = Locked<[PreDeployCheck.Outcome]>([])
        let result = await cmd.deploy(
            siteID: "s", siteDirectory: tmpDir,
            configDirectory: configDir, currentRoutes: ["/about"],
            onPreflight: { outcomes.append($0) })

        guard case .passed(let warnings) = outcomes.get().first else {
            Issue.record("expected .passed"); return
        }
        #expect(warnings.contains { $0.category == .orphanedRoute && $0.message.contains("/old-page") })
        guard case .succeeded = result else { Issue.record("expected .succeeded, got \(result)"); return }
        #expect(DeployedRoutesSnapshot.load(from: configDir) == ["/about"])
    }

    @Test("a route covered by redirects.json does not warn")
    func coveredRouteDoesNotWarn() async {
        let configDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeployCommandTests-config-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: configDir) }
        try? DeployedRoutesSnapshot.save(["/about", "/old-page"], to: configDir)
        // A private site directory, NOT the shared `tmpDir`: this test's redirects.json must not
        // be visible to `orphanedRouteAddsWarning`, which reads redirects from its own
        // `siteDirectory` concurrently (suite tests run in parallel).
        let siteDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeployCommandTests-site-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: siteDir) }
        try? RedirectsStore(sourceDirectory: siteDir).save(
            [RedirectsStore.RedirectEntry(source: "/old-page", destination: "/about", code: .permanent)])

        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "building…")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published s (1.0 sec)\n  https://s.example.workers.dev")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let outcomes = Locked<[PreDeployCheck.Outcome]>([])
        _ = await cmd.deploy(
            siteID: "s", siteDirectory: siteDir,
            configDirectory: configDir, currentRoutes: ["/about"],
            onPreflight: { outcomes.append($0) })

        guard case .passed(let warnings) = outcomes.get().first else {
            Issue.record("expected .passed"); return
        }
        #expect(!warnings.contains { $0.category == .orphanedRoute })
    }

    // MARK: SITE_URL persistence (#702)

    private func privateSiteDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeployCommandTests-site-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("a successful deploy writes SITE_URL into .site-config")
    func successfulDeployWritesSiteURL() async {
        let siteDir = privateSiteDir()
        defer { try? FileManager.default.removeItem(at: siteDir) }
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "building…")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published s (1.0 sec)\n  https://s.example.workers.dev")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: TestSiteLayout.configDirectory(for: siteDir))
        guard case .succeeded = result else { Issue.record("expected .succeeded, got \(result)"); return }

        let config = try? String(contentsOf: siteDir.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(config?.contains("SITE_URL=https://s.example.workers.dev") == true)
    }

    @Test("a custom DOMAIN already in .site-config does not stop SITE_URL from being recorded (#1085)")
    func customDomainDoesNotStopSiteURLPersistence() async {
        let siteDir = privateSiteDir()
        defer { try? FileManager.default.removeItem(at: siteDir) }
        try? "DOMAIN=example.com\n".write(
            to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        let exec = FakeExecutor()
            .set(.build, exitCode: 0, output: "building…")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Published s (1.0 sec)\n  https://s.example.workers.dev")
        let cmd = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "tok" }), executor: exec)
        let result = await cmd.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: TestSiteLayout.configDirectory(for: siteDir))
        guard case .succeeded = result else { Issue.record("expected .succeeded, got \(result)"); return }

        // Nothing in the deploy pipeline actually attaches a custom domain yet (#1077), so
        // `DOMAIN` is never verified to be live — SITE_URL must still be recorded as the real,
        // reachable fallback `DeployCoordinator.resolveSiteURL` prefers (#1085).
        let config = try? String(contentsOf: siteDir.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(config?.contains("DOMAIN=example.com") == true)
        #expect(config?.contains("SITE_URL=https://s.example.workers.dev") == true)
    }

    @Test("persistSiteURL upserts without clobbering unrelated keys")
    func persistSiteURLUpsertsInPlace() {
        let siteDir = privateSiteDir()
        defer { try? FileManager.default.removeItem(at: siteDir) }
        try? "SITE_NAME=Acme\nSITE_URL=https://old.example.workers.dev\n".write(
            to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        CloudflareDeployTarget.persistSiteURL(URL(string: "https://new.example.workers.dev")!, siteDirectory: siteDir)

        let config = try! String(contentsOf: siteDir.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(config.contains("SITE_NAME=Acme"))
        #expect(config.contains("SITE_URL=https://new.example.workers.dev"))
        #expect(!config.contains("old.example.workers.dev"))
    }

    @Test("persistSiteURL records the custom domain once CF_DOMAIN_ATTACHED confirms it (#1077, #2602)", arguments: [
        "DOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\n",
        "SITE_URL=https://old.example.workers.dev\nDOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\n",
    ])
    func persistSiteURLRecordsConfirmedCustomDomain(config original: String) {
        let siteDir = privateSiteDir()
        defer { try? FileManager.default.removeItem(at: siteDir) }
        // Unlike `customDomainDoesNotStopSiteURLPersistence` above (DOMAIN configured but never
        // verified live), CF_DOMAIN_ATTACHED here matches DOMAIN exactly — the same "confirmed"
        // signal `CustomDomainAttachCommand.attach` itself checks — so the custom domain is the
        // site's real, verified address and must not be shadowed by the workers.dev host.
        try? original.write(
            to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        CloudflareDeployTarget.persistSiteURL(URL(string: "https://new.example.workers.dev")!, siteDirectory: siteDir)

        let config = try! String(contentsOf: siteDir.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(SiteConfigFile.value(forKey: "SITE_URL", in: config) == "https://example.com")
    }

    // MARK: Bundle-upload orchestration (#799)

    @Test("a successful deploy uploads the source bundle when CF_SOURCE_BUCKET is configured")
    func successfulDeployUploadsBundleWhenBucketConfigured() async throws {
        let siteDir = try makeGitRepo()   // see makeGitRepo below for this helper
        defer { try? FileManager.default.removeItem(at: siteDir) }
        let configDir = tmpDir.appendingPathComponent("deploy-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: configDir) }
        // The bucket is app-owned provisioning state in Config/ (#1960), not a .site-config key.
        try await SiteConfigStore(configDirectory: configDir).save(SiteSettings(sourceBundleBucket: "my-site-source"))

        let executor = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Deployed my-site (1.2 sec)\n https://my-site.example.workers.dev")
            .set(.bundleUpload, exitCode: 0, output: "")
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }), executor: executor)

        let result = await command.deploy(siteID: "test", siteDirectory: siteDir, configDirectory: configDir)
        guard case .succeeded = result else {
            Issue.record("expected .succeeded, got \(result)")
            return
        }
        #expect(executor.ran(.bundleUpload))
        #expect(
            executor.environment(for: .bundleUpload)?["CLOUDFLARE_API_TOKEN"] == "test-token",
            "bundle-upload runs `cf r2 objects put`, which needs the same CLOUDFLARE_API_TOKEN the .deploy step gets — not the token-stripped base environment"
        )

        let settings = try await SiteConfigStore(configDirectory: configDir).load()
        #expect(settings.deployedSourceBundleCommit != nil)
    }

    @Test("a successful deploy skips the bundle-upload step when no source bundle bucket is configured")
    func successfulDeploySkipsBundleUploadWithoutBucket() async throws {
        let siteDir = try makeGitRepo()
        defer { try? FileManager.default.removeItem(at: siteDir) }
        // No sourceBundleBucket in settings — matches every real site today (no provisioning writes it yet).
        let configDir = tmpDir.appendingPathComponent("deploy-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: configDir) }

        let executor = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Deployed my-site (1.2 sec)\n https://my-site.example.workers.dev")
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }), executor: executor)

        let result = await command.deploy(siteID: "test", siteDirectory: siteDir, configDirectory: configDir)
        guard case .succeeded = result else {
            Issue.record("expected .succeeded, got \(result)")
            return
        }
        #expect(!executor.ran(.bundleUpload))
    }

    /// A minimal real git repo (`git init` + one commit) at a fresh temp directory — the
    /// bundle-upload orchestration reads `Source/`'s HEAD SHA via `InProcessGit`, which needs a
    /// real repository, not just a directory.
    private func makeGitRepo() throws -> URL {
        let dir = tmpDir.appendingPathComponent("deploy-source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "hello".write(to: dir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["sh", "-c", "git init -q && git config user.email t@example.com && git config user.name Test && git add -A && git commit -q -m init"]
        process.currentDirectoryURL = dir
        try process.run()
        process.waitUntilExit()
        return dir
    }

    @Test("ContainerDeployExecutor maps .bundleUpload to a tar+cf-r2-put argv naming the configured bucket")
    func bundleUploadArgvNamesConfiguredBucket() throws {
        let siteDir = tmpDir.appendingPathComponent("bundle-upload-argv-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: siteDir) }
        // The bucket is app-owned provisioning state in Config/settings.plist (#1960).
        let configDir = TestSiteLayout.configDirectory(for: siteDir)
        defer { try? FileManager.default.removeItem(at: configDir) }
        try SiteConfigStore.write(SiteSettings(sourceBundleBucket: "my-site-source"), to: configDir)

        let argv = ContainerDeployExecutorTestHook.guestArgv(for: .bundleUpload, siteDirectory: siteDir, configDirectory: configDir)
        // The bucket must be a separate positional argv element (passed as `$1` to `sh -c`), not
        // interpolated into the script text — that's what makes it injection-safe (see the
        // adjoining injection test).
        #expect(argv.contains("my-site-source"))
        #expect(argv.contains { $0.contains(#""$cf" r2 objects put"#) })
    }

    @Test(
        """
        ContainerDeployExecutor's .bundleUpload argv passes the sourceBundleBucket value as a positional \
        shell parameter, so shell metacharacters in it cannot execute as commands
        """
    )
    func bundleUploadArgvIsSafeAgainstShellInjectionInBucketName() throws {
        // `Config/settings.plist` is app-written but hand-editable, and its raw value flows
        // straight into `guestArgv` unvalidated — this proves a malicious/malformed bucket name
        // can't break out of the intended tar/cf invocation when the produced argv is
        // actually executed by `sh`, not just that the argv strings "look" quoted.
        let siteDir = tmpDir.appendingPathComponent("bundle-upload-injection-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: siteDir) }
        let configDir = TestSiteLayout.configDirectory(for: siteDir)
        defer { try? FileManager.default.removeItem(at: configDir) }

        let markerFile = tmpDir.appendingPathComponent("bundle-upload-pwned-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: markerFile) }
        #expect(!FileManager.default.fileExists(atPath: markerFile.path))

        let payload = "my-bucket'; touch \(markerFile.path); echo '"
        try SiteConfigStore.write(SiteSettings(sourceBundleBucket: payload), to: configDir)

        let argv = ContainerDeployExecutorTestHook.guestArgv(for: .bundleUpload, siteDirectory: siteDir, configDirectory: configDir)
        #expect(argv.contains(payload))

        // Stub `tar`/`npx` on PATH so the script doesn't need a real workspace or network — the
        // point is only to observe whether the shell executes the injected `touch`, not whether
        // the real tar/cf commands succeed.
        let binDir = tmpDir.appendingPathComponent("bundle-upload-injection-bin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: binDir) }
        for name in ["tar", "npx"] {
            let stub = binDir.appendingPathComponent(name)
            try "#!/bin/sh\nexit 0\n".write(to: stub, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        }

        // argv is ["sh", "-c", script, "sh", bucket] — feed it to a real `sh` exactly as
        // `ContainerDeployExecutor` would hand it to the guest's exec call.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = Array(argv.dropFirst())
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = binDir.path + ":" + (environment["PATH"] ?? "")
        process.environment = environment
        try process.run()
        process.waitUntilExit()

        #expect(
            !FileManager.default.fileExists(atPath: markerFile.path),
            "shell metacharacters in CF_SOURCE_BUCKET executed as commands — injection is not blocked")
    }

    // MARK: Domain-attach orchestration (#1077)

    @Test("a successful deploy reports .skipped via onDomainAttach when no transfer domain is configured")
    func successfulDeployReportsSkippedWithoutTransferDomain() async throws {
        let siteDir = tmpDir.appendingPathComponent("domain-attach-deploy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: siteDir) }

        let executor = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Deployed my-site (1.2 sec)\n https://my-site.example.workers.dev")
        let writer = FakeCloudflareWriting()
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                customDomainAttachCommand: CustomDomainAttachCommand(client: writer)
            ),
            executor: executor
        )

        let observed = LockedValue<CustomDomainAttachCommand.Result?>(nil)
        let result = await command.deploy(
            siteID: "test", siteDirectory: siteDir,
            configDirectory: TestSiteLayout.configDirectory(for: siteDir),
            onDomainAttach: { observed.value = $0 }
        )
        guard case .succeeded = result else {
            Issue.record("expected .succeeded, got \(result)")
            return
        }
        #expect(observed.value == .skipped)
        #expect(writer.calls.isEmpty)
    }

    @Test("a successful deploy reports .confirmed via onDomainAttach and persists CF_DOMAIN_ATTACHED")
    func successfulDeployReportsConfirmedDomainAttach() async throws {
        let siteDir = tmpDir.appendingPathComponent("domain-attach-deploy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: siteDir) }
        try "DOMAIN_CHOICE=transfer\nDOMAIN=example.com\nCF_PROJECT_NAME=my-site\n".write(
            to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        let executor = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Deployed my-site (1.2 sec)\n https://my-site.example.workers.dev")
        let writer = FakeCloudflareWriting()
        writer.result = .success(.attached)
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                workerScriptNamesSource: { _ in [] },
                customDomainAttachCommand: CustomDomainAttachCommand(client: writer),
                markdownForAgentsCommand: MarkdownForAgentsCommand(client: writer)
            ),
            executor: executor
        )

        let observed = LockedValue<CustomDomainAttachCommand.Result?>(nil)
        let observedMarkdown = LockedValue<MarkdownForAgentsCommand.Result?>(nil)
        let result = await command.deploy(
            siteID: "test", siteDirectory: siteDir,
            configDirectory: TestSiteLayout.configDirectory(for: siteDir),
            onDomainAttach: { observed.value = $0 },
            onMarkdownForAgents: { observedMarkdown.value = $0 }
        )
        guard case .succeeded = result else {
            Issue.record("expected .succeeded, got \(result)")
            return
        }
        #expect(observed.value == .confirmed(hostname: "example.com"))
        #expect(observedMarkdown.value == .applied(hostname: "example.com"))
        let config = try String(contentsOf: siteDir.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(config.contains("CF_DOMAIN_ATTACHED=example.com"))
        // #1124: a domain confirmed attached *in this same deploy* must win immediately —
        // `persistSiteURL` must record it, not the workers.dev host (#2602), so the next build and
        // `DeployModel`'s succeeded-phase display URL both use the custom domain.
        #expect(SiteConfigFile.value(forKey: "SITE_URL", in: config) == "https://example.com")
    }

    @Test("a domain-attach outcome of .notConnected doesn't block the deploy from succeeding")
    func domainNotConnectedDoesNotBlockDeploy() async throws {
        let siteDir = tmpDir.appendingPathComponent("domain-attach-deploy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: siteDir) }
        try "DOMAIN_CHOICE=transfer\nDOMAIN=example.com\nCF_PROJECT_NAME=my-site\n".write(
            to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        let executor = FakeExecutor()
            .set(.build, exitCode: 0, output: "")
            .set(.preflight, exitCode: 0, output: scanJSON(ok: true))
            .set(.deploy, exitCode: 0, output: "Deployed my-site (1.2 sec)\n https://my-site.example.workers.dev")
        let writer = FakeCloudflareWriting()
        writer.result = .success(.zoneNotFound)
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                workerScriptNamesSource: { _ in [] },
                customDomainAttachCommand: CustomDomainAttachCommand(client: writer)
            ),
            executor: executor
        )

        let observed = LockedValue<CustomDomainAttachCommand.Result?>(nil)
        let result = await command.deploy(
            siteID: "test", siteDirectory: siteDir,
            configDirectory: TestSiteLayout.configDirectory(for: siteDir),
            onDomainAttach: { observed.value = $0 }
        )
        guard case .succeeded = result else {
            Issue.record("expected .succeeded even when the domain isn't connected yet, got \(result)")
            return
        }
        #expect(observed.value == .notConnected(hostname: "example.com"))
    }

    /// Minimal thread-safe box for recording values appended from `@Sendable` closures.
    private final class Locked<T>: @unchecked Sendable {
        private let lock = NSLock(); private var value: T
        init(_ v: T) { value = v }
        func append<E>(_ e: E) where T == [E] { lock.lock(); value.append(e); lock.unlock() }
        func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    }
}

/// Minimal lock wrapper since `onPreflight` fires from inside `DeployCommand`'s actor
/// isolation and the test needs to observe the value from outside.
private final class Mutex<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ v: T) { value = v }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
}
