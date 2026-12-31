import Foundation

// MARK: - Types

/// Identifies one logical step in the deploy sequence.
public enum DeployStep: Sendable {
    /// `npm run build` — produces `dist/`.
    case build
    /// `npx tsx scripts/pre-deploy-check.ts --json` — the bundled plugin's security scan.
    case preflight
    /// Publishes the built site to Cloudflare Workers with the site's own `cf`: an EmDash site as
    /// its build left it (``CloudflareInvocation/deployScript``), a static site as `dist/` with
    /// Anglesite's Worker (`CloudflareInvocation.staticSiteDeployScript`).
    case deploy
    /// Tars `Source/` and uploads it to the site's configured R2 bucket via `cf r2 objects
    /// put` — the code side of a future Worker-triggered bake (#799, spec §C.4). Only reached
    /// when `SiteSettings.sourceBundleBucket` is set (#1960); `CloudflareDeployTarget` skips this
    /// step entirely otherwise (today, for every site — no provisioning flow writes it yet).
    case bundleUpload
    /// Force-pushes the built `dist/` to the site's dedicated GitHub Pages repo (#1015 slice 2a),
    /// declared in `Source/anglesite.json`'s `githubPages` section. Only meaningful for
    /// `ContainerDeployExecutor` — `dist/` lives in the guest's filesystem, never synced to the
    /// host, so this step (like `.deploy`) must run in-guest. Not yet reached by any
    /// `DeployTarget` — the conformer that calls it is a later slice.
    case githubPagesPublish
    /// A `cf <args>` subcommand outside the fixed pipeline (#1821, #2081): the deploy targets create
    /// and look up a Worker's resources with the site's own `cf` (`CloudflareResourceSteps.swift`).
    case cfSubcommand(args: [String])
}

/// The result of running a single deploy step.
///
/// - `exitCode`: the process exit code, or `nil` for pre-spawn failures (resolver reported
///   `.unavailable`, or the process could not be spawned at all). Mirrors the `exitCode`
///   convention in `DeployCommand.Result.failed`.
/// - `output`: captured stdout, used for URL/scan parsing by the caller. Also streamed
///   line-by-line to `LogCenter` under the caller-supplied source during execution.
public struct DeployStepResult: Sendable, Equatable {
    /// The process exit code, or `nil` for pre-spawn failures — see the type-level convention
    /// above.
    public let exitCode: Int32?
    /// Captured stdout for the caller to parse — see the type-level note above; the same lines
    /// were already streamed live to `LogCenter` during execution.
    public let output: String

    /// Memberwise initializer — public so executors in other files (and test fakes) can
    /// construct results directly.
    public init(exitCode: Int32?, output: String) {
        self.exitCode = exitCode
        self.output = output
    }

    /// How `output` starts when the container stopped answering while a command ran in it.
    static let lostContactReason = "couldn't exec in the container"

    /// Why a `cf` command that sets up the site on Cloudflare failed. Only what Cloudflare or `cf`
    /// answered is named as that (``OwnerPhrasing/OperationKind/cloudflareSetupFailed``): a missing
    /// tool or container has a reason of its own already.
    var cloudflareSetupFailureReason: String {
        guard let exitCode else { return output.isEmpty ? "cf was terminated" : output }
        if let reason = CloudflareInvocation.stopReason(exitCode: exitCode, output: output) { return reason }
        return OwnerPhrasing.cloudflareSetupReason + (output.isEmpty ? "cf exited with code \(exitCode)" : output)
    }
}

// MARK: - Protocol

/// Abstraction over the execution substrate for one deploy step.
///
/// `HostDeployExecutor` is retained as the generic process-backed executor for tests and injected
/// tooling. Its production defaults fail explicitly after host Node retirement; deploys should use
/// `ContainerDeployExecutor` once a container control is available.
///
/// The `source` parameter is the `LogCenter` source tag (e.g. `"deploy:<id>:build"`,
/// `"deploy:<id>"`). Callers supply it so the right log row receives the output.
public protocol DeployExecutor: Sendable {
    /// Runs one deploy step at `siteDirectory`, streaming output to `LogCenter` under `source`.
    ///
    /// Deliberately non-throwing: every failure mode (unavailable substrate, spawn failure,
    /// non-zero exit, cancellation) is encoded in ``DeployStepResult`` instead, so
    /// ``DeployCommand`` renders one uniform failure path rather than juggling thrown errors
    /// alongside exit codes.
    func run(
        step: DeployStep,
        siteDirectory: URL,
        environment: [String: String],
        source: String
    ) async -> DeployStepResult

    /// Paths this deploy provider affirmatively owns (e.g. ACME managed-TLS challenge paths) —
    /// see docs/superpowers/specs/2026-07-14-well-known-support-design.md. Defaults to no claims;
    /// override only when this executor can prove ownership, never speculatively.
    func reportOwnedPathClaims() async -> [RuntimeOwnedPathClaim]

    /// Runs the `.build` step with `claimManifest` made available to the build, returning the
    /// observed `.well-known` artifact inventory and findings alongside the normal step result.
    /// Defaults to `.unsupported` — #744 must not claim cross-owner collision protection when
    /// this returns `.unsupported`.
    func runBuildWithClaimManifest(
        siteDirectory: URL,
        environment: [String: String],
        source: String,
        claimManifest: WellKnownClaimManifest
    ) async -> WellKnownBuildSeamOutcome

    /// The static-asset manifest the next `.deploy` step will upload, from the template's
    /// `scripts/asset-manifest.ts` run on the built site (#2213). `nil` when it couldn't be
    /// recorded; the publish goes ahead either way, with no manifest in its history entry.
    /// Defaults to `nil`.
    func assetManifest(siteDirectory: URL, source: String) async -> AssetManifest?

    /// The built site's `dist/_headers`, or `nil` when it couldn't be read (#2601). Defaults to `nil`.
    func builtHeaders(source: String) async -> String?

    /// Runs ``OldAddressPublisher``'s command where this executor publishes from, with the
    /// Cloudflare token and account of `environment` (#2693). `nil` when it can't. Defaults to `nil`.
    func publishOldPosts(argv: [String], environment: [String: String], source: String) async -> DeployStepResult?

    /// Uploads the built `dist/` as a Worker Preview, which leaves the live site as it is
    /// (``DraftSharing``, #2781). `nil` when this executor can't. Defaults to `nil`.
    ///
    /// - Parameters:
    ///   - config: The preview's own `cloudflare.config.ts`.
    ///   - previewName: The preview's name.
    ///   - environment: Carries the Cloudflare token and account.
    ///   - source: The log source for the output.
    /// - Returns: What `cf` printed on stdout or, when it failed, why.
    func uploadDraft(
        config: String, previewName: String, environment: [String: String], source: String
    ) async -> DeployStepResult?

    /// The commit this executor publishes, once its steps have run, or `nil` when it doesn't know
    /// (#2213 records it in the publish history). Defaults to `nil`.
    func publishedCommit() async -> String?
}

public extension DeployExecutor {
    /// Default: no claims — an executor must override to opt in only when it can prove path
    /// ownership (see the requirement's doc), so a new executor never inherits a speculative
    /// claim by accident.
    func reportOwnedPathClaims() async -> [RuntimeOwnedPathClaim] { [] }

    /// Default: `.unsupported`, so callers can tell "this substrate has no manifest seam" apart
    /// from a build that ran and produced no findings — the distinction #744's cross-owner
    /// collision protection depends on (see the requirement's doc).
    func runBuildWithClaimManifest(
        siteDirectory: URL,
        environment: [String: String],
        source: String,
        claimManifest: WellKnownClaimManifest
    ) async -> WellKnownBuildSeamOutcome {
        .unsupported
    }

    /// Default: no manifest, so a publish through this executor is recorded without one.
    func assetManifest(siteDirectory: URL, source: String) async -> AssetManifest? { nil }

    /// Default: unread.
    func builtHeaders(source: String) async -> String? { nil }

    /// Default: it can't.
    func publishOldPosts(argv: [String], environment: [String: String], source: String) async -> DeployStepResult? { nil }

    /// Default: it can't.
    func uploadDraft(
        config: String, previewName: String, environment: [String: String], source: String
    ) async -> DeployStepResult? { nil }

    /// Default: unknown.
    func publishedCommit() async -> String? { nil }
}

/// The deploy summary `cf deploy` attaches to the version it makes (`--message`), passed to
/// the `.deploy` step in its environment under ``DeployVersionMessage/environmentKey`` (#2213).
/// The environment is the channel per-publish values already take into that step (the token and
/// account id), and it keeps the step's shape unchanged. `ContainerDeployExecutor` turns it into
/// `--tag anglesite --message <text>`; it never reaches the guest's environment.
public enum DeployVersionMessage {
    public static let environmentKey = "ANGLESITE_DEPLOY_MESSAGE"
    /// Marks the versions the app made, in Cloudflare's own version list.
    public static let tag = "anglesite"

    /// The arguments `cf deploy` gets for `environment`: none when it carries no message.
    public static func arguments(from environment: [String: String]) -> [String] {
        guard let message = environment[environmentKey], !message.isEmpty else { return [] }
        return ["--tag", tag, "--message", message]
    }
}

// MARK: - ContainerDeployExecutor

/// Runs deploy steps inside a running container via `LocalContainerControl.exec`.
///
/// The site is cloned to `/workspace/site` in the guest at boot time; Node 22 and the
/// site's `node_modules` are already installed there. Each step is mapped to an in-guest
/// argv and executed at that working directory.
///
/// `CLOUDFLARE_API_TOKEN` is forwarded through the `environment` dict that the caller
/// supplies — it is never added here and never written to logs.
public struct ContainerDeployExecutor: DeployExecutor {
    // control/siteID/logCenter are module-internal (not `private`) so
    // `AppOwnedScriptsRuntimeCheck.swift`'s extension -- the #1958 runtime-copy verification --
    // can exec through the same control this executor runs every other step through.
    let control: any LocalContainerControl
    let siteID: String
    private let configDirectory: URL
    let logCenter: LogCenter
    /// Which copy of the site the steps run in. Publish uses ``WorkTree/committed`` (#2255).
    let workTree: WorkTree
    /// The committed checkout this executor prepared, pinned for its lifetime (one Publish attempt).
    private let checkoutPin = PublishCheckout.Pin()
    /// This executor's own checkout directory, so concurrent attempts never share one (#2255).
    let checkoutPath = PublishCheckout.newPath()

    /// Which copy of the site in the guest an executor works in.
    public enum WorkTree: Sendable, Equatable {
        /// The preview's working copy, `/workspace/site`, uncommitted outside edits included.
        case preview
        /// A clean checkout of the site's committed work (``PublishCheckout``), prepared once,
        /// before the executor's first step. What Publish builds, scans and deploys (#2255).
        case committed
        /// The same for an earlier version of the site, to build it again (#2483).
        case earlier(PublishCheckout.Earlier)
    }

    /// Whether the steps run in a checkout of this executor's own, not in the preview's copy.
    private var usesCheckout: Bool { workTree != .preview }

    /// The guest directory every step runs in.
    var guestDirectory: String {
        usesCheckout ? checkoutPath : PublishCheckout.workingCopy
    }

    /// Creates an executor that runs steps in `siteID`'s container through `control`.
    /// `configDirectory` is the site package's `Config/` — the host home of the generated
    /// `cloudflare.config.ts` this executor stages into the guest before each step that reads
    /// it, and of `SiteSettings.sourceBundleBucket` (#1960). `logCenter` is injectable for tests;
    /// production uses the shared instance.
    public init(
        control: any LocalContainerControl,
        siteID: String,
        configDirectory: URL,
        logCenter: LogCenter = .shared,
        workTree: WorkTree = .preview
    ) {
        self.control = control
        self.siteID = siteID
        self.configDirectory = configDirectory
        self.logCenter = logCenter
        self.workTree = workTree
    }

    /// Unless it's ``WorkTree/preview``, prepares the checkout on the first call and reuses it after;
    /// returns why it couldn't be prepared, or `nil` when the steps can run. Always `nil` for
    /// ``WorkTree/preview``.
    func ensureWorkTree(source: String) async -> String? {
        guard usesCheckout else { return nil }
        let control = control, siteID = siteID, logCenter = logCenter, path = checkoutPath
        let earlier: PublishCheckout.Earlier? = if case .earlier(let version) = workTree { version } else { nil }
        let outcome = await checkoutPin.commit {
            do {
                let result = try await CloudflareInvocation.exec(
                    control: control, siteID: siteID, argv: PublishCheckout.prepareArgv(path: path, earlier: earlier),
                    environment: [:], workingDirectory: PublishCheckout.workingCopy,
                    logCenter: logCenter, source: source)
                guard result.exitCode == 0, let commit = PublishCheckout.preparedCommit(from: result.stdout) else {
                    let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    return .failure(PublishCheckout.PrepareError(detail.isEmpty ? "exit \(result.exitCode)" : detail))
                }
                await logCenter.append(source: source, stream: .stdout, text: "\(earlier == nil ? "publishing committed work" : "building an earlier version again") at \(commit)")
                return .success(commit)
            } catch {
                return .failure(PublishCheckout.PrepareError("\(error)"))
            }
        }
        switch outcome {
        case .success: return nil
        case .failure(let error):
            return "couldn't get the site's saved history ready to publish: \(error.detail)"
        }
    }

    /// Removes this executor's committed checkout, once the attempt is over. Best effort: a
    /// checkout left behind is pruned by a later prepare. No-op for ``WorkTree/preview``.
    func releaseWorkTree(source: String) async {
        guard usesCheckout else { return }
        do {
            _ = try await CloudflareInvocation.exec(
                control: control, siteID: siteID, argv: PublishCheckout.releaseArgv(path: checkoutPath),
                environment: [:], workingDirectory: PublishCheckout.workingCopy,
                logCenter: logCenter, source: source)
        } catch {
            await logCenter.append(source: source, stream: .stderr, text: "couldn't remove the publish checkout: \(error)")
        }
    }

    // MARK: DeployExecutor

    /// Runs `step` in the guest at `/workspace/site`, streaming output live to `LogCenter`.
    ///
    /// `siteDirectory` is the HOST path — the guest always executes in its own boot-time clone.
    /// The host path is consulted only where the clone can be stale or incomplete: the site's
    /// Cloudflare configuration, staged before each step that reads it (#1084, #1960), and
    /// `SiteSettings.sourceBundleBucket` for `.bundleUpload` (see the inline rationale for both).
    public func run(
        step: DeployStep,
        siteDirectory: URL,
        environment: [String: String],
        source: String
    ) async -> DeployStepResult {
        // `siteDirectory` is the HOST path — the guest always uses /workspace/site.
        //
        // #1084/#1960: that is a `git clone` of the site's `Source/` repo, which has no Cloudflare
        // configuration: the site's own (bindings, resource ids, routes) is in the package's
        // `Config/`, which the guest never sees. So the host's current file is staged into the
        // guest before each step that reads it (`stageCloudflareConfig`). Without it, a deploy
        // would publish a Worker with no code, and every dynamic route would answer 404. The
        // staged copies are gitignored in the guest (the template's `.gitignore` lists them), so
        // they can never travel back into the repo.
        if let reason = await ensureWorkTree(source: source) {
            return DeployStepResult(exitCode: nil, output: reason)
        }
        if let failure = await stageCloudflareConfig(source: source, step: step, siteDirectory: siteDirectory) {
            return failure
        }
        if case .build = step { await stageAppWrittenValues(siteDirectory: siteDirectory, source: source) }
        // Stream guest output to LogCenter LIVE (matching the host path) and drain fully on every
        // exit path (success or thrown error) — `CloudflareInvocation.exec` (#1821) owns that
        // AsyncStream/detached-task mechanics now, so there's no local `continuation`/`drain` to
        // finish here; a `catch` below must NOT attempt to drain again. Never log the environment
        // dict — CLOUDFLARE_API_TOKEN stays off disk and out of logs.
        var argv = Self.guestArgv(for: step, siteDirectory: siteDirectory, configDirectory: configDirectory)
        if case .deploy = step {
            argv += DeployVersionMessage.arguments(from: environment)
            // The app itself made the version that's live, through Cloudflare's API.
            if Self.rendersOnServer(siteDirectory),
               EarlierVersions.isGoneBack(in: await PublishHistoryStore(configDirectory: configDirectory).entries()) {
                argv.append(CloudflareInvocation.replaceLiveVersionFlag)
            }
        }
        let result: ContainerExecResult
        do {
            result = try await CloudflareInvocation.exec(
                control: control, siteID: siteID, argv: argv,
                environment: Self.guestEnvironment(from: environment, step: step),
                workingDirectory: guestDirectory,
                logCenter: logCenter, source: source)
        } catch is CancellationError {
            // A cancelled deploy: surface a termination (nil exitCode, empty output).
            // `DeployCommand` checks `Task.isCancelled` and renders "terminated" — we must NOT bury
            // cancellation under a generic exec-error string. (The `DeployExecutor` seam is
            // non-throwing, so we signal termination via the nil/empty result rather than
            // re-throwing; `Task.isCancelled` carries the intent.)
            return DeployStepResult(exitCode: nil, output: "")
        } catch let error as LocalContainerError {
            // A dead/never-booted container surfaces as `.bootFailed`; give the user an actionable
            // message instead of the raw error (the Deploy-button gating half lives app-side).
            if case .bootFailed = error {
                return DeployStepResult(
                    exitCode: nil,
                    output: "Container isn't running — open/start the site's preview first.")
            }
            return DeployStepResult(exitCode: nil, output: "\(DeployStepResult.lostContactReason): \(error)")
        } catch let error {
            return DeployStepResult(exitCode: nil, output: "\(DeployStepResult.lostContactReason): \(error)")
        }
        // A failed `cf` subcommand can write its error to stderr with empty stdout, e.g. a name
        // conflict on `d1 create`; every other step keeps stdout-only capture.
        switch step {
        case .cfSubcommand:
            let output = result.stdout.isEmpty ? result.stderr : result.stdout
            return DeployStepResult(
                exitCode: result.exitCode, output: result.exitCode == 0 ? output : CloudflareInvocation.cfFailureText(output))
        default:
            return DeployStepResult(exitCode: result.exitCode, output: result.stdout)
        }
    }

    // MARK: Publish history (#2213)

    /// The command that prints the built site's asset manifest (`Resources/Template/scripts/asset-manifest.ts`).
    static let assetManifestArgv = ["npx", "tsx", "scripts/asset-manifest.ts"]

    /// Runs the template's `scripts/asset-manifest.ts` in the checkout the publish builds from,
    /// after the build. Exit 0 carries the manifest; any other status means none is recorded
    /// (the script's header lists them). Only the script's stderr goes to the deploy log: its
    /// stdout is the manifest itself, one line per file, which would bury the rest of the log.
    public func assetManifest(siteDirectory: URL, source: String) async -> AssetManifest? {
        if await ensureWorkTree(source: source) != nil { return nil }
        let logCenter = logCenter
        let (lines, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .unbounded)
        let drain = Task.detached(priority: .utility) {
            for await line in lines { await logCenter.append(source: source, stream: .stderr, text: line) }
        }
        let result: ContainerExecResult
        do {
            result = try await control.exec(
                siteID: siteID, argv: Self.assetManifestArgv, environment: [:],
                workingDirectory: guestDirectory,
                onOutput: { line, stream in if stream == .stderr { continuation.yield(line) } })
            continuation.finish()
            _ = await drain.value
        } catch {
            continuation.finish()
            _ = await drain.value
            await logCenter.append(source: source, stream: .stderr,
                                   text: "\(Self.noManifestPrefix)couldn't run scripts/asset-manifest.ts: \(error)")
            return nil
        }
        guard result.exitCode == 0 else {
            await logCenter.append(source: source, stream: .stderr,
                                   text: "\(Self.noManifestPrefix)scripts/asset-manifest.ts exited with code \(result.exitCode)")
            return nil
        }
        guard let manifest = Self.parseAssetManifest(result.stdout) else {
            await logCenter.append(source: source, stream: .stderr,
                                   text: "\(Self.noManifestPrefix)scripts/asset-manifest.ts printed something other than a manifest")
            return nil
        }
        return manifest
    }

    static let noManifestPrefix = "this publish can't be gone back to: its file list wasn't recorded. "

    /// The `manifest` of the script's JSON output, or `nil` if the output isn't that.
    static func parseAssetManifest(_ stdout: String) -> AssetManifest? {
        struct Output: Decodable {
            let version: Int
            let manifest: AssetManifest
        }
        guard let data = stdout.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let output = try? JSONDecoder().decode(Output.self, from: data),
              output.version == 1
        else { return nil }
        return output.manifest
    }

    /// Measures every page of the site this executor just built, for the toolbar's page-weight
    /// chip (#2170). Call it after the publish, so it never holds one up: the checkout stays in
    /// the guest until a later prepare prunes it.
    ///
    /// - Parameter source: The log source for the script's stderr.
    /// - Returns: `nil` when the site couldn't be measured.
    public func pageWeights(source: String) async -> PageWeights? {
        if await ensureWorkTree(source: source) != nil { return nil }
        return await PageWeights.measure(
            control: control, siteID: siteID, workingDirectory: guestDirectory,
            logCenter: logCenter, source: source)
    }

    /// The links to other sites on the pages this executor just built, for ``LinkArchiveKeeper``
    /// (#2807). Call it after the publish, as ``pageWeights(source:)``.
    ///
    /// - Parameter source: The log source for the script's stderr.
    /// - Returns: `nil` when the links couldn't be read.
    public func outboundLinks(source: String) async -> OutboundLinks? {
        if await ensureWorkTree(source: source) != nil { return nil }
        return await OutboundLinks.read(
            control: control, siteID: siteID, workingDirectory: guestDirectory,
            logCenter: logCenter, source: source)
    }

    /// Reads `dist/_headers` where this executor built the site. The file's contents don't go to
    /// the deploy log; a failure to read it does.
    public func builtHeaders(source: String) async -> String? {
        if await ensureWorkTree(source: source) != nil { return nil }
        let reason: String
        do {
            let result = try await control.exec(
                siteID: siteID, argv: ["cat", "dist/_headers"], environment: [:],
                workingDirectory: guestDirectory, onOutput: { _, _ in })
            if result.exitCode == 0 { return result.stdout }
            reason = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            reason = "\(error)"
        }
        await logCenter.append(
            source: source, stream: .stderr,
            text: "couldn't read the published security headers, so the domain check can't compare them: \(reason)")
        return nil
    }

    /// Runs `argv` in the checkout the site was published from. Its output goes to the deploy log.
    public func publishOldPosts(argv: [String], environment: [String: String], source: String) async -> DeployStepResult? {
        if let reason = await ensureWorkTree(source: source) { return DeployStepResult(exitCode: nil, output: reason) }
        do {
            let result = try await CloudflareInvocation.exec(
                control: control, siteID: siteID, argv: argv,
                environment: CloudflareInvocation.guestEnvironment(from: environment),
                workingDirectory: guestDirectory, logCenter: logCenter, source: source)
            return DeployStepResult(exitCode: result.exitCode, output: result.stdout)
        } catch {
            return DeployStepResult(exitCode: nil, output: "\(DeployStepResult.lostContactReason): \(error)")
        }
    }

    /// Runs `cf previews deploy` in the checkout that this executor built.
    public func uploadDraft(
        config: String, previewName: String, environment: [String: String], source: String
    ) async -> DeployStepResult? {
        if let reason = await ensureWorkTree(source: source) { return DeployStepResult(exitCode: nil, output: reason) }
        do {
            let result = try await CloudflareInvocation.exec(
                control: control, siteID: siteID,
                argv: CloudflareInvocation.draftUploadArgv(config: config, previewName: previewName),
                environment: CloudflareInvocation.guestEnvironment(from: environment),
                workingDirectory: guestDirectory, logCenter: logCenter, source: source)
            if result.exitCode == 0 { return DeployStepResult(exitCode: 0, output: result.stdout) }
            let reason = CloudflareInvocation.stopReason(exitCode: result.exitCode, output: result.stdout)
                ?? CloudflareInvocation.cfFailureText(result.stderr)
            return DeployStepResult(exitCode: result.exitCode, output: reason)
        } catch {
            return DeployStepResult(exitCode: nil, output: "\(DeployStepResult.lostContactReason): \(error)")
        }
    }

    public func publishedCommit() async -> String? {
        guard usesCheckout else { return nil }
        return await checkoutPin.preparedCommit
    }

    // MARK: Well-known claim manifest seam (#748)

    /// Marks the boundary in `.build` stdout between ordinary build output and the seam's JSON
    /// result blob. `wellKnownSeamArgv`'s guest script echoes this line itself, after the build
    /// exits — a future template-side consumer (#744) only needs to write its result JSON to
    /// `wellKnownResultGuestPath`; it must NOT also echo this marker itself, or the script's own
    /// `cat` would emit it twice and break the host-side split.
    static let wellKnownResultMarker = "---ANGLESITE-WELLKNOWN-RESULT---"
    /// Guest-side scratch path for the incoming manifest — deliberately under `/tmp`, never
    /// `/workspace/site` (the guest's clone of `Source/`).
    static let wellKnownManifestGuestPath = "/tmp/anglesite-wellknown-manifest.json"
    /// Guest-side scratch path a future build script writes its result JSON to — also `/tmp`,
    /// for the same "never inside Source/" reason.
    static let wellKnownResultGuestPath = "/tmp/anglesite-wellknown-result.json"

    /// Stages the configuration that `step` reads into the guest (see
    /// ``run(step:siteDirectory:environment:source:)``), or returns the failed step result if it
    /// couldn't. On a static site only the deploy itself reads one.
    private func stageCloudflareConfig(source: String, step: DeployStep, siteDirectory: URL) async -> DeployStepResult? {
        let staging: [String]?
        switch step {
        case .deploy where !Self.rendersOnServer(siteDirectory):
            staging = CloudflareInvocation.staticSiteStagingArgv(configDirectory: configDirectory)
            if staging == nil {
                return DeployStepResult(exitCode: nil, output: CloudflareInvocation.staticSiteConfigMissingReason)
            }
        case .build:
            // An EmDash site's build writes its Worker from this file; a static site's reads none.
            staging = CloudflareInvocation.buildConfigStagingArgv(siteDirectory: siteDirectory, configDirectory: configDirectory)
        // An EmDash site deploys what its build wrote. `cf` resource commands take ids and names on
        // the command line; none reads a config.
        case .deploy, .preflight, .bundleUpload, .githubPagesPublish, .cfSubcommand:
            staging = nil
        }
        guard let syncArgv = staging else { return nil }
        do {
            // Routed through `CloudflareInvocation.exec` (not a raw `control.exec` with a no-op
            // `onOutput`) so a staging failure's actual stderr -- a guest disk-full or permission
            // error, say -- reaches `logCenter` the same way every other call's output
            // does, rather than only the generic exit-code message below being visible (logs are
            // sacred).
            let syncResult = try await CloudflareInvocation.exec(
                control: control,
                siteID: siteID,
                argv: syncArgv,
                environment: [:],
                workingDirectory: guestDirectory,
                logCenter: logCenter,
                source: source
            )
            if syncResult.exitCode == CloudflareInvocation.cloudflareConfigMissingExitCode, case .build = step {
                return DeployStepResult(
                    exitCode: nil, output: syncResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            guard syncResult.exitCode == 0 else {
                return DeployStepResult(
                    exitCode: nil,
                    output: "couldn't copy the site's Cloudflare settings into the container (exit \(syncResult.exitCode))"
                )
            }
            return nil
        } catch is CancellationError {
            return DeployStepResult(exitCode: nil, output: "")
        } catch {
            return DeployStepResult(exitCode: nil, output: "couldn't copy the site's Cloudflare settings into the container: \(error)")
        }
    }

    /// Puts the `.site-config` values the app writes itself while publishing into the committed
    /// checkout before the build (``appWrittenValues(siteDirectory:)``). Publish builds committed
    /// work (#2255) and nothing commits these, so without this the build would use old ones, or
    /// none: `https://example.com` as the site's address, no webmention link (#2630), and no
    /// Standard.site verification links. Only the throwaway checkout is changed, never the site's
    /// repository.
    ///
    /// Best effort: a failure builds with the committed values and stops nothing. No-op for
    /// ``WorkTree/preview`` and for a site with none of the values yet.
    private func stageAppWrittenValues(siteDirectory: URL, source: String) async {
        guard usesCheckout,
              let argv = Self.appWrittenValuesStagingArgv(siteDirectory: siteDirectory) else { return }
        let failure = "couldn't bring the site's address and publishing settings into this build"
        do {
            let result = try await CloudflareInvocation.exec(
                control: control, siteID: siteID, argv: argv, environment: [:],
                workingDirectory: guestDirectory, logCenter: logCenter, source: source)
            guard result.exitCode != 0 else { return }
            await logCenter.append(source: source, stream: .stderr, text: "\(failure) (exit \(result.exitCode))")
        } catch {
            await logCenter.append(source: source, stream: .stderr, text: "\(failure): \(error)")
        }
    }

    /// The values a publish writes to the host's `.site-config` that the template's build reads:
    /// - `SITE_URL`, as ``SiteAddress/published(in:)`` gives it, so a domain confirmed since the
    ///   last publish is used at once (#2602);
    /// - the flags `SocialWorkerProvisionTarget.prepare` sets, before the build, for the endpoints
    ///   this version's Worker serves;
    /// - the Atmosphere identity, only when both of its values are there.
    ///
    /// A key the host's file doesn't have is left out, so a committed value stays.
    static func appWrittenValues(siteDirectory: URL) -> [(key: String, value: String)] {
        guard let config = try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory) else { return [] }
        func present(_ keys: [String]) -> [(key: String, value: String)] {
            keys.compactMap { key in
                SiteConfigFile.value(forKey: key, in: config).flatMap { $0.isEmpty ? nil : (key, $0) }
            }
        }
        let address = SiteAddress.published(in: config).map { [(key: "SITE_URL", value: $0)] } ?? []
        let identityKeys = [StandardSitePublishCommand.didConfigKey, StandardSitePublishCommand.siteIDConfigKey]
        let identity = present(identityKeys)
        return address + present(SocialWorkerProvisionTarget.liveEndpointFlags)
            + (identity.count == identityKeys.count ? identity : [])
    }

    /// The guest command that sets ``appWrittenValues(siteDirectory:)`` in the working directory's
    /// `.site-config`, or `nil` when there are none. The values travel as positional parameters,
    /// never spliced into the script.
    static func appWrittenValuesStagingArgv(siteDirectory: URL) -> [String]? {
        let values = appWrittenValues(siteDirectory: siteDirectory)
        guard !values.isEmpty else { return nil }
        let patterns = values.map { "-e '^\($0.key)='" }.joined(separator: " ")
        let script = """
            f=.site-config; t=.site-config.anglesite; \
            { if [ -f "$f" ]; then grep -v \(patterns) "$f"; fi; printf '%s\\n' "$@"; } > "$t" && mv -f "$t" "$f"
            """
        return ["sh", "-c", script, "sh"] + values.map { "\($0.key)=\($0.value)" }
    }

    /// Runs the `.build` step with the #748 claim manifest delivered through `/tmp` scratch
    /// files in the guest (never `/workspace/site` — see the path constants above), then splits
    /// the seam's JSON result blob out of stdout at the marker line so the ordinary build output
    /// still reaches the caller intact. An encode failure or exec error degrades to
    /// `.completed` with an empty seam result rather than throwing — same non-throwing contract
    /// as ``run(step:siteDirectory:environment:source:)``.
    public func runBuildWithClaimManifest(
        siteDirectory: URL,
        environment: [String: String],
        source: String,
        claimManifest: WellKnownClaimManifest
    ) async -> WellKnownBuildSeamOutcome {
        guard let manifestData = try? JSONEncoder().encode(claimManifest) else {
            return .completed(
                DeployStepResult(exitCode: nil, output: "couldn't encode well-known claim manifest"),
                WellKnownBuildSeamResult())
        }
        let argv = Self.wellKnownSeamArgv(manifestBase64: manifestData.base64EncodedString())
        if let reason = await ensureWorkTree(source: source) {
            return .completed(DeployStepResult(exitCode: nil, output: reason), WellKnownBuildSeamResult())
        }
        if let failure = await stageCloudflareConfig(source: source, step: .build, siteDirectory: siteDirectory) {
            return .completed(failure, WellKnownBuildSeamResult())
        }
        await stageAppWrittenValues(siteDirectory: siteDirectory, source: source)

        // `CloudflareInvocation.exec` (#1821) owns the stream-to-LogCenter/drain mechanics now — it
        // drains fully on both the success and throw paths, so there's no local
        // `continuation`/`drain` to finish here.
        let result: ContainerExecResult
        do {
            result = try await CloudflareInvocation.exec(
                control: control, siteID: siteID, argv: argv,
                environment: Self.guestEnvironment(from: environment, step: .build),
                workingDirectory: guestDirectory,
                logCenter: logCenter, source: source)
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .completed(
                DeployStepResult(exitCode: nil, output: "\(DeployStepResult.lostContactReason): \(error)"),
                WellKnownBuildSeamResult())
        }

        let outputLines = result.stdout.components(separatedBy: "\n")
        let seamResult: WellKnownBuildSeamResult
        let buildOutput: String
        // `lastIndex`, not `firstIndex`: the guest script echoes this marker exactly once, as the
        // last thing it does before `cat`-ing the result file (see `wellKnownSeamArgv` below), so
        // the real split point is always the LAST occurrence in stdout. `firstIndex` would
        // misparse if `npm run build`'s own output ever coincidentally contained this exact line,
        // or if a future #744 build script violated the "never echo this marker yourself"
        // contract documented on `wellKnownResultMarker` above.
        if let markerIndex = outputLines.lastIndex(of: Self.wellKnownResultMarker) {
            buildOutput = outputLines[..<markerIndex].joined(separator: "\n")
            seamResult = .parsing(outputLines[(markerIndex + 1)...].joined(separator: "\n"))
        } else {
            buildOutput = result.stdout
            seamResult = WellKnownBuildSeamResult()
        }
        return .completed(DeployStepResult(exitCode: result.exitCode, output: buildOutput), seamResult)
    }

    /// Builds the guest shell command that: (1) writes the base64-decoded manifest to
    /// `/tmp` — passed as `$1`, a positional parameter, never spliced into the script string,
    /// mirroring `guestArgv`'s `.bundleUpload` injection-safety pattern; (2) runs `npm run build`
    /// with both #748 env vars pointed at their `/tmp` paths; (3) echoes the result marker plus
    /// whatever the build wrote to the result path; and (4) traps EXIT/INT/TERM to remove both
    /// `/tmp` scratch files on every path this shell can gracefully reach (a hard-killed guest
    /// process's `/tmp` is still disposed of when its ephemeral VM is next torn down or rebooted).
    static func wellKnownSeamArgv(manifestBase64: String) -> [String] {
        let script = """
        trap 'rm -f \(wellKnownManifestGuestPath) \(wellKnownResultGuestPath)' EXIT INT TERM
        printf '%s' "$1" | base64 -d > \(wellKnownManifestGuestPath)
        \(WellKnownClaimManifest.environmentVariableName)=\(wellKnownManifestGuestPath) \
        \(WellKnownClaimManifest.resultPathEnvironmentVariable)=\(wellKnownResultGuestPath) npm run build
        code=$?
        echo "\(wellKnownResultMarker)"
        cat \(wellKnownResultGuestPath) 2>/dev/null || true
        exit $code
        """
        return ["sh", "-c", script, "sh", manifestBase64]
    }

    /// `DeployCommand` hands every step the full HOST (macOS) environment; almost none of it is valid
    /// in the Linux guest. We must NOT forward it wholesale: the host `PATH` (`/opt/homebrew/bin:…`)
    /// would shadow the guest's Linux PATH and break `node`/`npm` resolution, and
    /// `HOME`/`TMPDIR`/`XPC_*`/`__CF*` are host-only noise. The guest provides its own PATH/HOME; the
    /// only host-originated values the deploy ever needs across the boundary are per-step secrets —
    /// the Cloudflare token and the account id that `CloudflareDeployTarget.publish` resolves for the
    /// steps that run `cf`, so it never has to pick an account itself (#1853), and the GitHub Pages
    /// token for `.githubPagesPublish`. Scoped per step, not merely per key: a secret for one deploy
    /// target must never reach a step that has no business seeing it, e.g. a GitHub Pages push must
    /// never see `CLOUDFLARE_API_TOKEN` even when both happen to be present in the caller-supplied
    /// environment dict.
    private static func guestEnvironment(from hostEnvironment: [String: String], step: DeployStep) -> [String: String] {
        switch step {
        case .build, .preflight:
            return [:]
        case .deploy:
            // Plus the secrets the target sends with this version (#2081 slice 4), which the
            // deploy script hands to `cf` on stdin as `--secrets-file`.
            return CloudflareInvocation.guestEnvironment(from: hostEnvironment)
                .merging(hostEnvironment.filter { $0.key == CloudflareInvocation.deploySecretsEnvironmentKey }) { $1 }
        case .bundleUpload, .cfSubcommand:
            return CloudflareInvocation.guestEnvironment(from: hostEnvironment)
        case .githubPagesPublish:
            return hostEnvironment.filter { $0.key == "GITHUB_PAGES_TOKEN" }
        }
    }

    // MARK: argv mapping

    static func guestArgv(for step: DeployStep, siteDirectory: URL, configDirectory: URL) -> [String] {
        switch step {
        case .build:
            return ["npm", "run", "build"]
        case .preflight:
            return ["npx", "tsx", "scripts/pre-deploy-check.ts", "--json"]
        case .deploy:
            // An EmDash site deploys what its build wrote; a static site, `dist/` and Anglesite's
            // Worker (#2081). `"sh"` fills `$0`, so the step's arguments arrive as `"$@"`.
            let script = rendersOnServer(siteDirectory)
                ? CloudflareInvocation.deployScript : CloudflareInvocation.staticSiteDeployScript
            return ["sh", "-c", script, "sh"]
        case .bundleUpload:
            let bucket = bundleUploadBucket(configDirectory: configDirectory) ?? ""
            // `bucket` is owner-influenceable config (`Config/settings.plist`) that must
            // never be spliced into shell script text. Instead of interpolating it, the script
            // references it only via `$1`, a POSITIONAL shell parameter: `sh -c 'script' sh
            // "$bucket"` sets `$1` to `bucket`'s value as a single opaque word. The shell
            // substitutes that word without re-parsing its *content* as syntax, so characters
            // like `;`, `` ` ``, `$()`, or quotes inside `bucket` can't break out of the
            // intended command — verified locally with
            // `sh -c 'echo "$1"' sh '$(echo pwned)'` printing the literal string, not executing
            // it. `"sh"` (the second argv element) fills the `$0`/argv0 slot that `sh -c` expects
            // before the first real positional parameter; it is never itself used as `$1`.
            return [
                "sh", "-c",
                CloudflareInvocation.prepareTool +
                // `-C .`: the step's working directory, the committed checkout when publishing (#2255).
                // There `.git` is only a pointer file into the guest, so the history goes in as a
                // git bundle at the archive root instead (`git clone .git.bundle` restores it).
                "rm -rf /tmp/source-history && mkdir -p /tmp/source-history " +
                "&& git bundle create /tmp/source-history/.git.bundle HEAD " +
                "&& tar czf /tmp/source-bundle.tar.gz --exclude=.git --exclude=dist --exclude=node_modules -C . . " +
                "-C /tmp/source-history .git.bundle " +
                "&& cd \"$tool\" && export CF_DELEGATION=1 && \"$cf\" r2 objects put \"source/$1.tar.gz\" --bucket-name \"$1\" " +
                "--file /tmp/source-bundle.tar.gz </dev/null",
                "sh", bucket
            ]
        case .githubPagesPublish:
            guard let (owner, repo) = githubPagesRepo(siteDirectory: siteDirectory) else {
                return ["sh", "-c", "echo 'GitHub Pages repo is not configured in anglesite.json' >&2; exit 1"]
            }
            // Fresh, force-pushed commit each deploy (#1015 slice 2a design decision) — no
            // incremental history, matching how the ecosystem's gh-pages tool and
            // peaceiris/actions-gh-pages both work by default. `owner`/`repo` come from
            // anglesite.json — attacker/owner-controlled content that must never be spliced into
            // shell script text. Instead of interpolating them, the script references them only
            // via `$1`/`$2`, POSITIONAL shell parameters, the same injection-safety pattern
            // `.bundleUpload` uses for the source bundle bucket above. The token crosses the host→guest
            // boundary only via `$GITHUB_PAGES_TOKEN` (an environment variable, never a shell
            // argument, never logged) — see `guestEnvironment`. `touch .nojekyll` before staging:
            // GitHub Pages' branch-source publish path runs the site through Jekyll by default,
            // which excludes every underscore-prefixed path — including Astro's `dist/_astro/`
            // asset directory — unless `.nojekyll` exists at the repo root. Without it, a deploy
            // reports success but silently serves an unstyled, scriptless site. Both ecosystem
            // tools cited above (`gh-pages`, `peaceiris/actions-gh-pages`) write this file by
            // default too.
            //
            // Pages serves the repository in a folder (`owner.github.io/repo/`), where the template's
            // addresses from the domain's root lead out of the site. `relative-links.ts` makes them
            // relative first. A site made before the script existed gets it when the app opens it, and
            // publishes as before until then. GitHub serves a repository with the name
            // `owner.github.io` at the domain's root.
            let folder = repo.lowercased() == "\(owner.lowercased()).github.io" ? "/" : "/\(repo)/"
            return [
                "sh", "-c",
                "{ [ ! -f scripts/relative-links.ts ] || npx tsx scripts/relative-links.ts --base \"$3\" dist; } && " +
                "cd dist && touch .nojekyll && git init -q && git checkout -q -B main && git add -A && " +
                "git -c user.email=deploy@anglesite.app -c user.name=Anglesite commit -q -m Deploy && " +
                "git push -q --force \"https://x-access-token:$GITHUB_PAGES_TOKEN@github.com/$1/$2.git\" HEAD:main",
                "sh", owner, repo, folder
            ]
        case .cfSubcommand(let args):
            // `"sh"` fills `$0`; the arguments arrive as `"$@"`, never spliced into the script.
            return ["sh", "-c", CloudflareInvocation.cfSubcommandScript, "sh"] + args
        }
    }

    /// Whether the site is an EmDash one, whose build writes its Worker.
    private static func rendersOnServer(_ siteDirectory: URL) -> Bool {
        SiteEditingSurfaces.forSourceDirectory(siteDirectory).serverRenderedDeploy
    }

    /// Reads `SiteSettings.sourceBundleBucket` from the HOST package's `Config/settings.plist`
    /// (#1960 — formerly `.site-config`'s `CF_SOURCE_BUCKET`) — `nil` when unset, which
    /// `CloudflareDeployTarget` treats as "skip this step" before it ever reaches the executor.
    private static func bundleUploadBucket(configDirectory: URL) -> String? {
        (try? SiteConfigStore.read(from: configDirectory))?.sourceBundleBucket
    }

    /// Reads `Source/anglesite.json`'s `githubPages.owner`/`.repo` from the HOST `siteDirectory`
    /// (the guest's copy is a clone of the same repo, so the value is identical) — `nil` when
    /// either is unset, mirroring `bundleUploadBucket`'s "not configured" precedent. Unlike
    /// `.bundleUpload` (where "not configured" means `DeployCommand.deploy` skips the step
    /// entirely before it ever reaches the executor), a `.githubPagesPublish` step that's reached
    /// with no configured repo is a real misconfiguration — the caller above returns a script
    /// that fails loudly instead of silently pushing to a malformed URL.
    private static func githubPagesRepo(siteDirectory: URL) -> (owner: String, repo: String)? {
        guard let config = try? DomainConfigStore(sourceDirectory: siteDirectory).load(),
              let owner = config.githubPages?.owner, !owner.isEmpty,
              let repo = config.githubPages?.repo, !repo.isEmpty
        else { return nil }
        return (owner, repo)
    }
}

/// Test-only visibility onto `ContainerDeployExecutor`'s argv mapping — `guestArgv` itself is
/// `static` and package-internal so `@testable import AnglesiteCore` sees it directly; this
/// wrapper exists only so tests don't depend on `ContainerDeployExecutor`'s internal method name
/// staying `guestArgv` specifically. Kept minimal since it's exercised by exactly one test.
enum ContainerDeployExecutorTestHook {
    static func guestArgv(for step: DeployStep, siteDirectory: URL, configDirectory: URL) -> [String] {
        ContainerDeployExecutor.guestArgv(for: step, siteDirectory: siteDirectory, configDirectory: configDirectory)
    }
}

// MARK: - HostDeployExecutor

/// Runs deploy steps through `ProcessSupervisor` when a caller injects explicit commands.
///
/// Injecting a custom `resolveCommand` lets tests drive arbitrary shell fixtures without
/// requiring a container to be present (same pattern as `DeployCommand`'s `CommandResolver`
/// injection).
///
/// Normally (i.e. not in tests) the default resolver returns explicit unavailability for every
/// deploy step. This prevents silent host subprocess fallback after embedded Node retirement.
///
/// Output is streamed line-by-line to `logCenter` under `source` *and* accumulated into
/// `DeployStepResult.output` so callers can parse the deployed URL or scan JSON.
public struct HostDeployExecutor: DeployExecutor {
    private let supervisor: ProcessSupervisor
    private let logCenter: LogCenter
    /// Injectable per-step command resolver. Defaults to `HostDeployExecutor.defaultResolver`.
    private let resolveCommand: @Sendable (DeployStep) -> DeployCommand.CommandResolver

    /// Creates a host-process executor. Inject `resolveCommand` in tests to point each step at a
    /// shell fixture; the production default (``defaultResolver``) reports every step
    /// unavailable, per the host-Node retirement rationale in the type doc.
    public init(
        supervisor: ProcessSupervisor = .shared,
        logCenter: LogCenter = .shared,
        resolveCommand: @escaping @Sendable (DeployStep) -> DeployCommand.CommandResolver =
            HostDeployExecutor.defaultResolver
    ) {
        self.supervisor = supervisor
        self.logCenter = logCenter
        self.resolveCommand = resolveCommand
    }

    // MARK: DeployExecutor

    /// Resolves `step` to a host command and spawns it via `ProcessSupervisor`. An
    /// `.unavailable` resolution short-circuits to a nil-exit-code result carrying the reason as
    /// its output — the same shape a pre-spawn failure takes, so callers surface both
    /// identically.
    public func run(
        step: DeployStep,
        siteDirectory: URL,
        environment: [String: String],
        source: String
    ) async -> DeployStepResult {
        let resolver = resolveCommand(step)
        let plan = resolver(siteDirectory)

        switch plan {
        case .unavailable(let reason):
            return DeployStepResult(exitCode: nil, output: reason)
        case .run(let executable, let arguments):
            return await spawn(
                executable: executable,
                arguments: arguments,
                environment: environment,
                siteDirectory: siteDirectory,
                source: source
            )
        }
    }

    // MARK: Spawn helpers

    private func spawn(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        siteDirectory: URL,
        source: String
    ) async -> DeployStepResult {
        let handle: ProcessSupervisor.Handle
        do {
            handle = try await supervisor.launch(
                source: source,
                executable: executable,
                arguments: arguments,
                environment: environment,
                currentDirectoryURL: siteDirectory,
                logCenter: logCenter
            )
        } catch {
            return DeployStepResult(exitCode: nil, output: "couldn't spawn process: \(error)")
        }

        // On cancellation this SIGTERMs the child and returns only once it has really exited and
        // its log pipes are drained — so the snapshot below is complete and `.terminated` means
        // "dead", not "kill requested" (#1758).
        let reason = await supervisor.waitForExitOrTerminate(handle)

        // Snapshot stdout from LogCenter — identical to DeployCommand's approach.
        let snapshot = await logCenter.snapshot()
        let output = snapshot
            .filter { $0.source == source && $0.stream == .stdout }
            .map(\.text)
            .joined(separator: "\n")

        switch reason {
        case .exited(let code):
            return DeployStepResult(exitCode: code, output: output)
        case .terminated:
            return DeployStepResult(exitCode: nil, output: output)
        case .retriesExhausted(let lastCode):
            return DeployStepResult(exitCode: lastCode, output: output)
        }
    }

    // MARK: Default command resolvers

    /// Returns the appropriate `CommandResolver` for each step, mirroring `DeployCommand`'s
    /// static resolvers exactly.
    public static let defaultResolver: @Sendable (DeployStep) -> DeployCommand.CommandResolver = { step in
        switch step {
        case .build:
            return DeployCommand.resolveBuildCommand
        case .preflight:
            return preflightResolver
        case .deploy:
            return DeployCommand.resolveDeployCommand
        case .bundleUpload:
            return { _ in .unavailable(reason: HostNodeRetirement.reason("source bundle upload")) }
        case .githubPagesPublish:
            return { _ in .unavailable(reason: HostNodeRetirement.reason("GitHub Pages publish")) }
        case .cfSubcommand:
            return { _ in .unavailable(reason: HostNodeRetirement.reason("Cloudflare provisioning")) }
        }
    }

    /// Host-side preflight is retired with embedded Node. Container runtimes must provide the
    /// executable preflight path.
    public static let preflightResolver: DeployCommand.CommandResolver = { siteDirectory in
        .unavailable(reason: HostNodeRetirement.reason("pre-deploy check"))
    }
}
