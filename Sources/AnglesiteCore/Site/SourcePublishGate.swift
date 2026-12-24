import Foundation
import Synchronization

/// The gate in front of every push of `Source/` off-device that isn't a deploy — "Publish to
/// GitHub" (`RepoBootstrap.publish`) and every subsequent backup push (`BackupCommand`) — per
/// owner decision **D5** (2026-09-08; #1959). Before #1959 those pushes shipped all of `Source/`
/// after only a dotenv-filename refusal; the deploy's PII/token/restricted-content scan never
/// ran. Two halves, in order:
///
/// 1. **Integrity** — `AppOwnedScriptsGate.enforce` (#1958): the scan below is the site's own
///    copy of `scripts/pre-deploy-check.ts`, so it is only worth trusting once that copy — in the
///    host repo and in the runtime that will execute it — is verified against the app's. A
///    mismatch refuses the push, restores the app's copy, and commits it, exactly as a deploy
///    does.
/// 2. **History** — `EnvFileHistory` (#2350): an environment file that commits the remote doesn't
///    have yet add or change, and the current files no longer hold. The scan below reads only the
///    committed tip, but a push sends those commits too. Run on the host, against `Source/`'s git
///    repository. A snapshot backup (``check(siteID:sourceDirectory:configDirectory:source:includeHistory:)``
///    with `includeHistory: false`) skips it, because it sends the current files only.
/// 3. **Scan** — the source subset of the pre-deploy check (`pre-deploy-check.ts --json
///    --source`): `anglesite.json` validity, restricted (`visibility: contacts`) content in
///    `src/content/`, and secret/token patterns and dotenv files anywhere in the source tree.
///    `.blocked` refuses the push; `.error` (the scan couldn't run) refuses it too, since a gate
///    that can't run must not be mistaken for one that passed.
///
/// The scan runs where the deploy scan runs — in the site's container — reached through the
/// ``Runtime`` a site's open window registers in `SourcePublishGateRegistry`. A site with no
/// registered runtime (not open, or its preview still booting) is refused with an actionable
/// message, never skipped.
public struct SourcePublishGate: Sendable {
    /// What a site's live runtime offers the gate: the copy of the site it will run the scan
    /// from (for the integrity half), and the scan itself.
    public struct Runtime: Sendable {
        /// The runtime's own copy of the app-owned scripts, for `AppOwnedScriptsGate`; `nil`
        /// when the scan runs directly against the host directory.
        public let scriptsCopy: AppOwnedScriptsGate.RuntimeCopy?
        /// Runs the source scan against the site and returns the parsed outcome.
        public let scan: @Sendable (_ sourceDirectory: URL) async -> PreDeployCheck.Outcome

        /// Memberwise — production runtimes come from ``containerRuntime(control:siteID:configDirectory:syncFromHost:logCenter:)``,
        /// tests build one around a canned outcome.
        public init(
            scriptsCopy: AppOwnedScriptsGate.RuntimeCopy?,
            scan: @escaping @Sendable (_ sourceDirectory: URL) async -> PreDeployCheck.Outcome
        ) {
            self.scriptsCopy = scriptsCopy
            self.scan = scan
        }
    }

    /// Resolves the runtime for a site id at check time, or `nil` when the site has none.
    public typealias RuntimeProvider = @Sendable (_ siteID: String) async -> Runtime?

    /// The gate's decision for one push.
    public enum Outcome: Sendable, Equatable {
        /// The push may proceed; `warnings` are advisory and never block.
        case passed(warnings: [PreDeployCheck.ScanWarning])
        /// The push must not happen. Carries the same structures the deploy's blocked sheet
        /// renders (`BlockedDeploySheetView`), so both surfaces share one presentation.
        case blocked(failures: [PreDeployCheck.ScanFailure], warnings: [PreDeployCheck.ScanWarning])
        /// The gate couldn't run at all; the push must not happen either. `reason` is owner-facing.
        case error(reason: String)
        /// The gate couldn't run because the site isn't open (no runtime is registered), so the
        /// push must not happen. Its own case, not an `.error`, so callers can give the one next
        /// step that works: open the site (#2456 review).
        case siteNotRunning
    }

    /// The text for ``Outcome/siteNotRunning`` where a caller only has room for a reason string.
    public static let siteNotRunningReason =
        "the site's runtime isn't running — open the site in Anglesite, wait for its preview to start, then try again"

    private let templateDirectory: @Sendable () -> URL?
    private let runtime: RuntimeProvider
    private let logCenter: LogCenter
    private let gitCommitBatch: @Sendable (URL, [String], String) async -> String?
    private let history: EnvFileHistory.Check

    /// Creates a gate. `templateDirectory` defaults to the running app's template
    /// (`TemplateRuntime.resolve()`, the same resolution the deploy gate and site-open sync use);
    /// `runtime` has no default on purpose — where the scan runs depends on the site's runtime,
    /// so every caller states it explicitly, the same rule `PreDeployCheck.init` follows.
    public init(
        templateDirectory: @escaping @Sendable () -> URL? = { TemplateRuntime.resolve().url },
        runtime: @escaping RuntimeProvider,
        logCenter: LogCenter = .shared,
        gitCommitBatch: (@Sendable (URL, [String], String) async -> String?)? = nil,
        history: EnvFileHistory.Check? = nil
    ) {
        self.templateDirectory = templateDirectory
        self.runtime = runtime
        self.logCenter = logCenter
        // #1990: an async closure parameter must not default to a function reference — Swift 6.3.3
        // (CI's Xcode 26.6) re-emits the synthesized default-argument closure in every client
        // module with a different context size and the linker mixes the copies, so the task
        // allocator aborts. Optional parameter, resolved here, is the safe shape.
        self.gitCommitBatch = gitCommitBatch ?? InboxSubmissionCommitter.processGitCommitBatch
        // Optional and resolved here for the same reason as `gitCommitBatch` (#1990).
        self.history = history ?? EnvFileHistory.live
    }

    /// The production gate: integrity against the running app's template, and a scan routed
    /// through `SourcePublishGateRegistry.shared` to whatever runtime the site's window
    /// registered. A site with no registered runtime is refused, never skipped.
    public static let live = SourcePublishGate(runtime: registryProvider(.shared))

    /// A provider that looks `siteID` up in `registry` at check time.
    public static func registryProvider(_ registry: SourcePublishGateRegistry) -> RuntimeProvider {
        { siteID in await registry.runtime(for: siteID) }
    }

    /// Integrity first, then history and the scan. `configDirectory` is threaded to the integrity
    /// restore's baseline and commit bookkeeping when known. `includeHistory: false` is for a
    /// snapshot backup, which sends no history (#2350). Never throws.
    public func check(
        siteID: String, sourceDirectory: URL, configDirectory: URL?, source: String, includeHistory: Bool = true
    ) async -> Outcome {
        guard let runtime = await runtime(siteID) else {
            await logCenter.append(
                source: source, stream: .stderr,
                text: "source scan could not run: no runtime is registered for \(siteID)")
            return .siteNotRunning
        }

        let integrity = await AppOwnedScriptsGate.enforce(
            sourceDirectory: sourceDirectory, configDirectory: configDirectory,
            templateDirectory: templateDirectory(), runtimeCopy: runtime.scriptsCopy, source: source,
            logCenter: logCenter, gitCommitBatch: gitCommitBatch)
        if let failure = AppOwnedScriptsGate.scanFailure(for: integrity) {
            return .blocked(failures: [failure], warnings: [])
        }
        if let reason = AppOwnedScriptsGate.failureReason(for: integrity) {
            return .error(reason: reason)
        }

        var historyFailures: [PreDeployCheck.ScanFailure] = []
        if includeHistory {
            switch await history(sourceDirectory) {
            case .found(let paths):
                historyFailures = paths.map(Self.historyFailure(path:))
            case .unreadable:
                await logCenter.append(source: source, stream: .stderr, text: "history check could not read the site's saved versions")
                return .error(reason: "Anglesite couldn't check the earlier saved versions of this site.")
            case .unreachable(let reason):
                // #2389 (owner decision: fail closed) — what the backup copy already has decides
                // which versions would be sent, so the check can't run without asking it.
                await logCenter.append(source: source, stream: .stderr, text: "history check could not list origin: \(reason)")
                return .error(reason: "Anglesite couldn't reach your backup copy to see what it already has. Check your internet connection and your GitHub or Cloudflare sign-in, then try again.")
            }
        }

        switch await runtime.scan(sourceDirectory) {
        case .passed(let warnings):
            return historyFailures.isEmpty
                ? .passed(warnings: warnings)
                : .blocked(failures: historyFailures, warnings: warnings)
        case .blocked(let failures, let warnings):
            return .blocked(failures: failures + historyFailures, warnings: warnings)
        case .error(let reason):
            await logCenter.append(source: source, stream: .stderr, text: "source scan could not run: \(reason)")
            return .error(reason: "Anglesite couldn't run its safety check on this site (\(reason)).")
        }
    }

    /// The blocker for an environment file in unpushed history (#2350). Its fix is a snapshot
    /// backup, which sends the current files only (owner decision 2026-12-08: never rewrite
    /// history).
    static func historyFailure(path: String) -> PreDeployCheck.ScanFailure {
        PreDeployCheck.ScanFailure(
            category: .envFileInHistory,
            message: "Environment file in commits not yet pushed: \(path)",
            file: path,
            remediation: "These commits would send \(path). Change any passwords or keys it holds. Back up the current files only, so earlier commits are not sent.",
            fix: .snapshotBackup)
    }

    /// The runtime behind a booted container: a clean checkout of the host's committed tip in the
    /// guest (``PublishCheckout``, #2255) is the copy `AppOwnedScriptsGate` verifies (through
    /// `ContainerDeployExecutor`, the same seam a deploy uses), and the scan is
    /// `scripts/pre-deploy-check.ts --json --source` run there. The caller commits before gating,
    /// so the scan sees exactly the commit about to be pushed — and, unlike the preview's working
    /// copy, nothing uncommitted from another app (#2244). `syncFromHost` still runs first, to keep
    /// the preview current, but the scan doesn't depend on it: the checkout fetches the host's
    /// commits itself, so a failed sync is logged and the scan goes ahead. A checkout or exec
    /// failure is an `.error`, never a pass. The checkout is removed once the scan is done.
    public static func containerRuntime(
        control: any LocalContainerControl,
        siteID: String,
        configDirectory: URL,
        syncFromHost: @escaping @Sendable () async throws -> Void,
        logCenter: LogCenter = .shared
    ) -> Runtime {
        let executor = ContainerDeployExecutor(
            control: control, siteID: siteID, configDirectory: configDirectory, logCenter: logCenter,
            workTree: .committed)
        let source = "publish:\(siteID):scan"
        return Runtime(
            scriptsCopy: AppOwnedScriptsGate.RuntimeCopy(executor: executor, source: source),
            scan: { _ in
                do {
                    try await syncFromHost()
                } catch {
                    await logCenter.append(
                        source: source, stream: .stderr,
                        text: "couldn't bring the preview up to date (\(error)); checking the saved site anyway")
                }
                if let reason = await executor.ensureWorkTree(source: source) {
                    await executor.releaseWorkTree(source: source)
                    return .error(reason: reason)
                }
                let check = PreDeployCheck(invoke: { _ in
                    let result = try await CloudflareInvocation.exec(
                        control: control, siteID: siteID,
                        argv: ["npx", "tsx", "scripts/pre-deploy-check.ts", "--json", "--source"],
                        environment: [:], workingDirectory: executor.guestDirectory,
                        logCenter: logCenter, source: source)
                    return (stdout: result.stdout, exitCode: result.exitCode)
                })
                let verdict = await check.check(siteID: siteID, siteDirectory: URL(fileURLWithPath: executor.guestDirectory))
                await executor.releaseWorkTree(source: source)
                return verdict
            })
    }
}

/// Where a site's live runtime publishes the ``SourcePublishGate/Runtime`` that
/// `SourcePublishGate.live` checks through — keyed by site id, so a headless caller
/// (`SiteOperations.backup`, App Intents/Siri) and the window-bound models (`BackupModel`,
/// `PublishModel`) reach the same in-container scan without either holding a reference to the
/// other. `SiteWindowModel` registers a provider when a site opens and unregisters it when the
/// window closes; a site with nothing registered has no runtime to scan in, and the gate
/// refuses the push with an actionable message rather than skipping (#1959). Mirrors
/// `PreviewAnnotationProviderRegistry`'s shape.
public final class SourcePublishGateRegistry: Sendable {
    /// Resolves a site's runtime at check time — `nil` while its container is still booting.
    public typealias Provider = @Sendable () async -> SourcePublishGate.Runtime?

    /// Identifies one `register` call for a site id, returned by `register(_:for:)` so a caller
    /// that must defer its `unregister` (a closing window waiting for an in-flight Backup/Publish
    /// to reach its own gate check first, #1959) can pass it back to
    /// `unregister(siteID:generation:)`. That guards against a since-reopened window's fresh
    /// registration for the same site id being clobbered by the stale, deferred unregister
    /// (PR #1981 review).
    public struct Generation: Sendable, Equatable {
        fileprivate let value: UInt64
    }

    /// The process-wide registry every live gate consults.
    public static let shared = SourcePublishGateRegistry()

    /// What the lock guards.
    private struct Table {
        var providers: [String: (generation: Generation, provider: Provider)] = [:]
        var nextGenerationValue: UInt64 = 0
    }

    private let table = Mutex(Table())

    /// Creates an empty registry — tests use their own instance; production uses ``shared``.
    public init() {}

    /// Publishes `provider` as the way to reach `siteID`'s runtime, replacing any prior one, and
    /// returns a token identifying this registration for a later, possibly-deferred
    /// `unregister(siteID:generation:)`.
    @discardableResult
    public func register(_ provider: @escaping Provider, for siteID: String) -> Generation {
        table.withLock { table in
            table.nextGenerationValue += 1
            let generation = Generation(value: table.nextGenerationValue)
            table.providers[siteID] = (generation, provider)
            return generation
        }
    }

    /// Removes `siteID`'s provider — but only when it is still the one `generation` names; a
    /// later registration for the same site id (the site reopened before this fired) is left
    /// alone. A later gate check for a site with nothing registered refuses the push.
    public func unregister(siteID: String, generation: Generation) {
        table.withLock { table in
            if table.providers[siteID]?.generation == generation {
                table.providers[siteID] = nil
            }
        }
    }

    /// `siteID`'s runtime right now, or `nil` when none is registered or its provider has no
    /// runtime yet.
    public func runtime(for siteID: String) async -> SourcePublishGate.Runtime? {
        let provider = table.withLock { $0.providers[siteID]?.provider }
        guard let provider else { return nil }
        return await provider()
    }
}
