import Testing
import Foundation
@testable import AnglesiteCore

/// A gate that always passes — the seam every `BackupCommand`/`RepoBootstrap` test that isn't
/// about the gate itself injects, since production offers no "no gate" value (#1959).
extension SourcePublishGate {
    static let passing = SourcePublishGate(
        templateDirectory: { nil },
        runtime: { _ in Runtime(scriptsCopy: nil, scan: { _ in .passed(warnings: []) }) },
        logCenter: LogCenter(), gitCommitBatch: { _, _, _ in nil }, history: { _ in .found([]) })

    /// A gate whose scan is canned; integrity still runs against `template` (or is unverifiable
    /// when `nil`).
    static func canned(_ outcome: PreDeployCheck.Outcome, template: URL? = nil) -> SourcePublishGate {
        SourcePublishGate(
            templateDirectory: { template },
            runtime: { _ in Runtime(scriptsCopy: nil, scan: { _ in outcome }) },
            logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" }, history: { _ in .found([]) })
    }

    /// A gate for a site that isn't open: no runtime is registered (#2456 review).
    static let siteClosed = SourcePublishGate(
        templateDirectory: { nil },
        runtime: { _ in nil },
        logCenter: LogCenter(), gitCommitBatch: { _, _, _ in nil })
}

/// #1959 (owner decision D5): every push of `Source/` off-device that isn't a deploy runs behind
/// the same two-part gate — app-owned script integrity (#1958), then the source-scan subset of
/// the pre-deploy check — and a refusal has no override.
@Suite struct SourcePublishGateTests {
    private func tmpDirs() -> (source: URL, template: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("spg-\(UUID().uuidString)")
        let source = root.appendingPathComponent("Source")
        let template = root.appendingPathComponent("Template")
        for d in [source, template] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        return (source, template)
    }

    private func writeFile(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func intactFixture() throws -> (source: URL, template: URL) {
        let (source, template) = tmpDirs()
        try writeFile("gate", to: template.appendingPathComponent("scripts/pre-deploy-check.ts"))
        try writeFile("gate", to: source.appendingPathComponent("scripts/pre-deploy-check.ts"))
        return (source, template)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var calls = 0
        func hit() { lock.lock(); calls += 1; lock.unlock() }
    }

    @Test func aPassingScanPassesWithItsWarnings() async throws {
        let (source, template) = try intactFixture()
        let warning = PreDeployCheck.ScanWarning(category: .other, message: "fyi")
        let gate = SourcePublishGate.canned(.passed(warnings: [warning]), template: template)
        let outcome = await gate.check(siteID: "s", sourceDirectory: source, configDirectory: nil, source: "test")
        #expect(outcome == .passed(warnings: [warning]))
    }

    @Test func aBlockedScanBlocksWithTheScansFindings() async throws {
        let (source, template) = try intactFixture()
        let failure = PreDeployCheck.ScanFailure(category: .exposedToken, message: "Possible AWS key exposed", file: "src/content/x.md")
        let gate = SourcePublishGate.canned(.blocked(failures: [failure], warnings: []), template: template)
        let outcome = await gate.check(siteID: "s", sourceDirectory: source, configDirectory: nil, source: "test")
        #expect(outcome == .blocked(failures: [failure], warnings: []))
    }

    @Test func aSiteThatIsNotOpenGetsItsOwnOutcome() async throws {
        // Its own case, not `.error`, so callers can say "open your site" (#2456 review).
        let (source, _) = try intactFixture()
        let outcome = await SourcePublishGate.siteClosed.check(
            siteID: "s", sourceDirectory: source, configDirectory: nil, source: "test")
        #expect(outcome == .siteNotRunning)
    }

    @Test func aScanThatCannotRunRefusesThePushInsteadOfPassing() async throws {
        let (source, template) = try intactFixture()
        let logCenter = LogCenter()
        let gate = SourcePublishGate(
            templateDirectory: { template },
            runtime: { _ in .init(scriptsCopy: nil, scan: { _ in .error(reason: "no tsx") }) },
            logCenter: logCenter, gitCommitBatch: { _, _, _ in "sha" }, history: { _ in .found([]) })
        let outcome = await gate.check(siteID: "s", sourceDirectory: source, configDirectory: nil, source: "test")
        guard case .error(let reason) = outcome else { Issue.record("expected .error, got \(outcome)"); return }
        #expect(reason.contains("couldn't run its safety check"))
        let lines = await logCenter.snapshot()
        #expect(lines.contains { $0.text.contains("no tsx") })
    }

    @Test func aTamperedGateScriptBlocksBeforeTheScanEverRunsAndIsRestored() async throws {
        // The integrity half runs first: the scan is the site's own script, so it's only worth
        // running once that script is known to be the app's.
        let (source, template) = try intactFixture()
        try writeFile("export {} // disabled", to: source.appendingPathComponent("scripts/pre-deploy-check.ts"))
        let scans = Counter()
        let gate = SourcePublishGate(
            templateDirectory: { template },
            runtime: { _ in .init(scriptsCopy: nil, scan: { _ in scans.hit(); return .passed(warnings: []) }) },
            logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" }, history: { _ in .found([]) })

        let outcome = await gate.check(siteID: "s", sourceDirectory: source, configDirectory: nil, source: "test")

        guard case .blocked(let failures, _) = outcome else { Issue.record("expected .blocked, got \(outcome)"); return }
        #expect(failures.first?.category == .appOwnedScriptRestored)
        #expect(scans.calls == 0, "a changed gate script must never be executed")
        let restored = try String(contentsOf: source.appendingPathComponent("scripts/pre-deploy-check.ts"), encoding: .utf8)
        #expect(restored == "gate")
    }

    @Test func theRuntimesOwnCopyOfTheGateScriptIsVerifiedBeforeTheScan() async throws {
        // An in-guest edit never reaches the host repo; the runtime copy is what would run.
        let (source, template) = try intactFixture()
        let scans = Counter()
        let restores = Counter()
        let runtimeCopy = AppOwnedScriptsGate.RuntimeCopy(
            digests: { _ in .digests(["scripts/pre-deploy-check.ts": PortableSHA256.hexDigest(of: Data("disabled".utf8))]) },
            restore: { pins in restores.hit(); return pins.map(\.relativePath) })
        let gate = SourcePublishGate(
            templateDirectory: { template },
            runtime: { _ in .init(scriptsCopy: runtimeCopy, scan: { _ in scans.hit(); return .passed(warnings: []) }) },
            logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" }, history: { _ in .found([]) })

        let outcome = await gate.check(siteID: "s", sourceDirectory: source, configDirectory: nil, source: "test")

        guard case .blocked(let failures, _) = outcome else { Issue.record("expected .blocked, got \(outcome)"); return }
        #expect(failures.first?.category == .appOwnedScriptRestored)
        #expect(restores.calls == 1)
        #expect(scans.calls == 0)
    }

    @Test func aRuntimeCopyThatCannotBeReadIsAnErrorNotAPass() async throws {
        let (source, template) = try intactFixture()
        let runtimeCopy = AppOwnedScriptsGate.RuntimeCopy(
            digests: { _ in .failed(reason: "exec failed") }, restore: { _ in [] })
        let gate = SourcePublishGate(
            templateDirectory: { template },
            runtime: { _ in .init(scriptsCopy: runtimeCopy, scan: { _ in .passed(warnings: []) }) },
            logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" }, history: { _ in .found([]) })
        let outcome = await gate.check(siteID: "s", sourceDirectory: source, configDirectory: nil, source: "test")
        guard case .error(let reason) = outcome else { Issue.record("expected .error, got \(outcome)"); return }
        #expect(reason.contains("couldn't confirm this site's safety check"))
    }

    @Test func theLiveGateRefusesASiteWithNoRegisteredRuntime() async throws {
        let (source, template) = try intactFixture()
        let registry = SourcePublishGateRegistry()
        let gate = SourcePublishGate(
            templateDirectory: { template }, runtime: SourcePublishGate.registryProvider(registry),
            logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" }, history: { _ in .found([]) })
        let outcome = await gate.check(siteID: "unopened", sourceDirectory: source, configDirectory: nil, source: "test")
        // Its own outcome, not `.error`, so callers can say "open the site" (#2456 review).
        #expect(outcome == .siteNotRunning)
    }

    /// Callers with room only for a reason string show this text for `.siteNotRunning`, so it must
    /// name the steps that work: open the site, then wait for its preview (#2456 review).
    @Test func siteNotRunningReasonTellsTheOwnerToOpenTheSite() {
        #expect(SourcePublishGate.siteNotRunningReason.contains("open the site in Anglesite"))
        #expect(SourcePublishGate.siteNotRunningReason.contains("wait for its preview to start"))
    }

    @Test func theLiveGateRoutesToTheRegisteredRuntimeAndRefusesAgainOnceItIsGone() async throws {
        let (source, template) = try intactFixture()
        let registry = SourcePublishGateRegistry()
        let scans = Counter()
        let generation = registry.register({
            SourcePublishGate.Runtime(scriptsCopy: nil, scan: { _ in scans.hit(); return .passed(warnings: []) })
        }, for: "opened")
        let gate = SourcePublishGate(
            templateDirectory: { template }, runtime: SourcePublishGate.registryProvider(registry),
            logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" }, history: { _ in .found([]) })

        #expect(await gate.check(siteID: "opened", sourceDirectory: source, configDirectory: nil, source: "test") == .passed(warnings: []))
        #expect(scans.calls == 1)

        registry.unregister(siteID: "opened", generation: generation)
        #expect(
            await gate.check(siteID: "opened", sourceDirectory: source, configDirectory: nil, source: "test") == .siteNotRunning,
            "an unregistered site must be refused again")
    }

    @Test func aDeferredUnregisterDoesNotClobberAFreshRegistrationForTheSameSiteID() async throws {
        let (source, template) = try intactFixture()
        let registry = SourcePublishGateRegistry()
        let staleGeneration = registry.register({
            SourcePublishGate.Runtime(scriptsCopy: nil, scan: { _ in .passed(warnings: []) })
        }, for: "reopened")

        // The site closed and reopened before the closing window's deferred unregister (e.g.
        // waiting on an in-flight Backup, PR #1981 review) actually ran.
        let scans = Counter()
        registry.register({
            SourcePublishGate.Runtime(scriptsCopy: nil, scan: { _ in scans.hit(); return .passed(warnings: []) })
        }, for: "reopened")

        // The stale unregister must not remove the fresh registration.
        registry.unregister(siteID: "reopened", generation: staleGeneration)

        let gate = SourcePublishGate(
            templateDirectory: { template }, runtime: SourcePublishGate.registryProvider(registry),
            logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" }, history: { _ in .found([]) })
        #expect(await gate.check(siteID: "reopened", sourceDirectory: source, configDirectory: nil, source: "test") == .passed(warnings: []))
        #expect(scans.calls == 1)
    }

    @Test func aRegisteredProviderWithNoRuntimeYetIsRefusedAsStillBooting() async throws {
        let (source, template) = try intactFixture()
        let registry = SourcePublishGateRegistry()
        registry.register({ nil }, for: "booting")
        let gate = SourcePublishGate(
            templateDirectory: { template }, runtime: SourcePublishGate.registryProvider(registry),
            logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" }, history: { _ in .found([]) })
        #expect(
            await gate.check(siteID: "booting", sourceDirectory: source, configDirectory: nil, source: "test") == .siteNotRunning,
            "a runtime that isn't up yet must refuse")
    }

    // MARK: Environment file in history (#2350)

    private func historyGate(
        template: URL, scan: PreDeployCheck.Outcome, history: @escaping EnvFileHistory.Check, scans: Counter = Counter()
    ) -> SourcePublishGate {
        SourcePublishGate(
            templateDirectory: { template },
            runtime: { _ in .init(scriptsCopy: nil, scan: { _ in scans.hit(); return scan }) },
            logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" }, history: history)
    }

    @Test func anEnvFileInHistoryBlocksAPassingScanWithASnapshotFix() async throws {
        let (source, template) = try intactFixture()
        let gate = historyGate(template: template, scan: .passed(warnings: []), history: { _ in .found([".env"]) })
        let outcome = await gate.check(siteID: "s", sourceDirectory: source, configDirectory: nil, source: "test")
        guard case .blocked(let failures, _) = outcome else { Issue.record("expected .blocked, got \(outcome)"); return }
        #expect(failures.count == 1)
        #expect(failures.first?.category == .envFileInHistory)
        #expect(failures.first?.file == ".env")
        #expect(failures.first?.fix == .snapshotBackup)
    }

    @Test func historyBlockersJoinTheScansBlockersAndKeepItsWarnings() async throws {
        let (source, template) = try intactFixture()
        let scanFailure = PreDeployCheck.ScanFailure(category: .exposedToken, message: "key", file: "src/x.md")
        let warning = PreDeployCheck.ScanWarning(category: .other, message: "fyi")
        let gate = historyGate(
            template: template, scan: .blocked(failures: [scanFailure], warnings: [warning]),
            history: { _ in .found([".env.local"]) })
        let outcome = await gate.check(siteID: "s", sourceDirectory: source, configDirectory: nil, source: "test")
        #expect(outcome == .blocked(
            failures: [scanFailure, SourcePublishGate.historyFailure(path: ".env.local")], warnings: [warning]))
    }

    @Test func historyThatCannotBeReadRefusesWithoutScanning() async throws {
        let (source, template) = try intactFixture()
        let scans = Counter()
        let gate = historyGate(template: template, scan: .passed(warnings: []), history: { _ in .unreadable }, scans: scans)
        let outcome = await gate.check(siteID: "s", sourceDirectory: source, configDirectory: nil, source: "test")
        guard case .error(let reason) = outcome else { Issue.record("expected .error, got \(outcome)"); return }
        #expect(reason.contains("earlier saved versions"))
        #expect(scans.calls == 0)
    }

    @Test func anOriginThatCannotBeReachedRefusesWithoutScanning() async throws {
        let (source, template) = try intactFixture()
        let scans = Counter()
        let gate = historyGate(
            template: template, scan: .passed(warnings: []), history: { _ in .unreachable(reason: "offline") }, scans: scans)
        let outcome = await gate.check(siteID: "s", sourceDirectory: source, configDirectory: nil, source: "test")
        guard case .error(let reason) = outcome else { Issue.record("expected .error, got \(outcome)"); return }
        #expect(reason.contains("couldn't reach your backup copy"))
        #expect(scans.calls == 0)
    }

    @Test func aSnapshotBackupSkipsTheHistoryCheck() async throws {
        let (source, template) = try intactFixture()
        let reads = Counter()
        let gate = historyGate(
            template: template, scan: .passed(warnings: []), history: { _ in reads.hit(); return .found([".env"]) })
        let outcome = await gate.check(
            siteID: "s", sourceDirectory: source, configDirectory: nil, source: "test", includeHistory: false)
        #expect(outcome == .passed(warnings: []))
        #expect(reads.calls == 0)
    }
}
