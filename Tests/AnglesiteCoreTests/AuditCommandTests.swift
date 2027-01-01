import Testing
import Foundation
import AnglesiteTestSupport
@testable import AnglesiteCore

/// Shell fixture shared by the SIGTERM-cancellation tests here, in `DeployCommandTests`, and in
/// `ProcessSupervisorShutdownTests`: arms a TERM trap that reports itself, announces readiness,
/// then blocks.
///
/// The blocking child is started *in the background and awaited with `wait`* on purpose. bash
/// (what macOS `/bin/sh` is) defers a trapped signal that arrives while a *foreground* command
/// runs until that command finishes, and a SIGTERM that lands in the child's `fork()`→`exec`
/// window is consumed by the shell's own trap handler and never reaches the exec'd `sleep` — so
/// with a foreground `sleep` the trap could legitimately never run before the supervisor's
/// SIGKILL escalation, and observing the marker was a race the tests lost under load (#1758).
/// POSIX requires `wait` to return the moment a trapped signal is delivered, so this form runs
/// the trap deterministically; the trap reaps its own child so no orphan keeps the log pipe open.
enum SIGTERMTrapFixture {
    static let script = #"sleep 20 & c=$!; trap "kill $c 2>/dev/null; wait $c; echo __SIGTERM__; exit 143" TERM; echo __STARTED__; wait $c; echo __COMPLETED__"#
}

/// Tests for `AuditCommand` — the deterministic structured-audit path that replaces
/// the chat-routed `/anglesite:check` pill for one-click audits (#86).
///
/// The actor owns a build step + a list of pluggable `AuditRunner`s. Tests use a
/// `FakeAuditRunner` to script `[Finding]` results without spawning `tsx`. The
/// `JSONAuditRunnerTests` cover the parser separately so `AuditCommand` only has to
/// know about runner success/failure, not the audit script's JSON shape.
struct AuditCommandTests {

    private let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)

    private func makeCommand(
        runners: [any AuditRunner],
        build: @escaping AuditCommand.CommandResolver = { _ in
            .run(executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: [])
        }
    ) -> (AuditCommand, LogCenter) {
        let center = LogCenter()
        // Isolated supervision, mirroring DeployExecutorTests.makeExecutor — HostAuditExecutor's
        // default (`.shared`) would otherwise route this suite's real subprocess spawns through
        // the same process-wide actor every other `.shared`-using suite contends on under
        // `swift test --parallel`, which is exactly the kind of cross-suite scheduling pressure
        // documented as a recurring CI flake source (see VsockTCPProxyTests' `.serialized` note).
        let supervisor = ProcessSupervisor()
        let hostExecutor = HostAuditExecutor(
            supervisor: supervisor,
            logCenter: center,
            resolveCommand: { step in
                switch step {
                case .build: return build
                case .a11y: return { _ in .unavailable(reason: "a11y step not used by this fixture") }
                case .brokenLinks: return { _ in .unavailable(reason: "broken-links step not used by this fixture") }
                case .pageWeight: return { _ in .unavailable(reason: "page-weight step not used by this fixture") }
                case .seo: return { _ in .unavailable(reason: "SEO step not used by this fixture") }
                }
            }
        )
        let cmd = AuditCommand(logCenter: center, executor: hostExecutor, runners: runners)
        return (cmd, center)
    }

    private func shFixture(_ script: String) -> AuditCommand.LaunchPlan {
        .run(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script])
    }

    @Test("default build resolver fails explicitly after host Node retirement")
    func defaultBuildResolverUnavailable() {
        #expect(
            AuditCommand.resolveBuildCommand(tmpDir)
                == .unavailable(reason: "audit build must run in the container runtime; host Node has been retired")
        )
    }

    @Test("default a11y resolver fails explicitly after host Node retirement")
    func defaultA11yResolverUnavailable() {
        #expect(
            AuditCommand.resolveA11yCommand(tmpDir)
                == .unavailable(reason: "accessibility audit must run in the container runtime; host Node has been retired")
        )
    }

    @Test("HostAuditExecutor's default resolver fails explicitly for both steps")
    func hostExecutorDefaultUnavailableForBothSteps() async {
        let executor = HostAuditExecutor()
        let buildResult = await executor.run(step: .build, siteDirectory: tmpDir, source: "test")
        let a11yResult = await executor.run(step: .a11y, siteDirectory: tmpDir, source: "test")
        #expect(buildResult.exitCode == nil)
        #expect(buildResult.output == "audit build must run in the container runtime; host Node has been retired")
        #expect(a11yResult.exitCode == nil)
        #expect(a11yResult.output == "accessibility audit must run in the container runtime; host Node has been retired")
    }

    // MARK: Cancellation

    @Test("Cancelling the task actually SIGTERMs the in-flight build subprocess")
    func cancellationTerminatesBuild() async throws {
        // The fixture arms a SIGTERM trap, echoes __STARTED__, then blocks. We cancel exactly once
        // the build is running (synchronized on __STARTED__, not a fixed delay). Cancellation
        // resolves only after the child has really exited and its output is drained
        // (`ProcessSupervisor.waitForExitOrTerminate`, #1758), so the result and the trap's
        // marker are asserted from that settled state — no polling, no wall-clock budget. (The
        // previous shape — a fire-and-forget SIGTERM plus a 30 s poll for the marker — raced the
        // kill against the fixture's own fork window and lost under load; see
        // `SIGTERMTrapFixture`.)
        let (cmd, center) = makeCommand(
            runners: [FakeAuditRunner(category: .accessibility, result: .success([]))],
            build: { _ in self.shFixture(SIGTERMTrapFixture.script) }
        )
        let task = Task { await cmd.audit(siteID: "site", siteDirectory: tmpDir) }
        try await waitUntil("build never started", timeout: .seconds(10)) {
            await center.snapshot().contains { $0.text.contains("__STARTED__") }
        }
        task.cancel()
        let result = await task.value
        guard case .failed(let reason, _, let tail) = result else {
            Issue.record("expected .failed(terminated), got \(result)")
            return
        }
        #expect(reason.contains("terminated"))
        let texts = await center.snapshot().map(\.text)
        #expect(texts.contains("__SIGTERM__"), "build subprocess was not actually SIGTERM'd: \(texts)")
        #expect(!texts.contains("__COMPLETED__"), "build ran to completion despite cancellation: \(texts)")
        #expect(tail.contains { $0.text == "__SIGTERM__" },
                "logTail must carry the drained output, not a snapshot taken before the kill landed")
    }

    // MARK: Build failure

    @Test("Fails when the build step exits non-zero")
    func failsWhenBuildExitsNonZero() async {
        let (cmd, _) = makeCommand(
            runners: [FakeAuditRunner(category: .accessibility, result: .success([]))],
            build: { _ in self.shFixture("exit 1") }
        )
        let result = await cmd.audit(siteID: "site", siteDirectory: tmpDir)
        guard case .failed(let reason, let exit, _) = result else {
            Issue.record("expected .failed, got \(result)")
            return
        }
        #expect(reason.lowercased().contains("build"), "reason should name the failing step: \(reason)")
        #expect(!reason.lowercased().contains("exit"), "exit code lives in the exitCode field; encoding it into reason caused the view to render '(exit N) (exit N)'")
        #expect(exit == 1)
    }

    @Test("Failed build carries its captured stdout+stderr as logTail so the failure sheet can show why")
    func failedBuildCapturesLogTail() async {
        let (cmd, _) = makeCommand(
            runners: [FakeAuditRunner(category: .accessibility, result: .success([]))],
            build: { _ in self.shFixture("echo build-started; echo build-broke >&2; exit 1") }
        )
        let result = await cmd.audit(siteID: "site", siteDirectory: tmpDir)
        guard case .failed(_, _, let tail) = result else {
            Issue.record("expected .failed, got \(result)")
            return
        }
        let texts = tail.map(\.text)
        #expect(texts.contains("build-started"), "stdout line missing from logTail: \(texts)")
        #expect(texts.contains("build-broke"), "stderr line missing from logTail: \(texts)")
        #expect(tail.allSatisfy { $0.source == "audit:site:build" },
                "logTail must only contain this build's output, not unrelated LogCenter sources")
        #expect(tail.contains { $0.stream == .stderr },
                "stderr stream metadata must be preserved so the sheet can color it red")
    }

    @Test("Fails when the build resolver reports unavailable")
    func failsWhenBuildResolverReportsUnavailable() async {
        let (cmd, _) = makeCommand(
            runners: [FakeAuditRunner(category: .accessibility, result: .success([]))],
            build: { _ in .unavailable(reason: "vendored npm not found — rebuild the app") }
        )
        let result = await cmd.audit(siteID: "site", siteDirectory: tmpDir)
        guard case .failed(let reason, let exit, let tail) = result else {
            Issue.record("expected .failed, got \(result)")
            return
        }
        #expect(reason == "vendored npm not found — rebuild the app")
        #expect(exit == nil)
        #expect(tail.isEmpty, "pre-spawn refusals have no build output to show")
    }

    // MARK: Empty runner list

    @Test("Empty runners list returns a success with no findings")
    func emptyRunnersListReturnsSuccessWithNoFindings() async {
        let (cmd, _) = makeCommand(runners: [])
        let result = await cmd.audit(siteID: "site", siteDirectory: tmpDir)
        guard case .succeeded(let report, _) = result else {
            Issue.record("expected .succeeded, got \(result)")
            return
        }
        #expect(report.findings.isEmpty)
        #expect(report.runnersExecuted.isEmpty)
        #expect(report.runnersSkipped.isEmpty)
    }

    // MARK: Happy path — single runner

    @Test("Single accessibility runner: findings are returned and category is recorded")
    func singleAccessibilityRunnerSucceeds() async {
        let finding = AuditReport.Finding(
            category: .accessibility,
            severity: .critical,
            title: "Missing alt text",
            detail: "<img> on /about/ has no alt attribute",
            remediation: "Add a one-sentence description",
            location: "src/pages/about.astro"
        )
        let (cmd, _) = makeCommand(
            runners: [FakeAuditRunner(category: .accessibility, result: .success([finding]))]
        )
        let result = await cmd.audit(siteID: "site", siteDirectory: tmpDir)
        guard case .succeeded(let report, _) = result else {
            Issue.record("expected .succeeded, got \(result)")
            return
        }
        #expect(report.findings == [finding])
        #expect(report.runnersExecuted == [.accessibility])
        #expect(report.runnersSkipped.isEmpty)
    }

    // MARK: Runner failure → skipped, not fatal

    @Test("A runner that throws is recorded as skipped — the audit still succeeds")
    func runnerThatThrowsIsRecordedAsSkipped() async {
        struct BoomError: Error { var localizedDescription: String { "a11y tooling missing" } }
        let accessibilityFinding = AuditReport.Finding(
            category: .accessibility, severity: .info, title: "fine", detail: "", remediation: nil, location: nil
        )
        let (cmd, _) = makeCommand(runners: [
            FakeAuditRunner(category: .accessibility, result: .success([accessibilityFinding])),
            FakeAuditRunner(category: .performance, result: .failure(BoomError()))
        ])
        let result = await cmd.audit(siteID: "site", siteDirectory: tmpDir)
        guard case .succeeded(let report, _) = result else {
            Issue.record("expected .succeeded (runner failures are not fatal), got \(result)")
            return
        }
        #expect(report.findings == [accessibilityFinding])
        #expect(report.runnersExecuted == [.accessibility])
        #expect(report.runnersSkipped.count == 1)
        #expect(report.runnersSkipped.first?.category == .performance)
    }

    // MARK: Rules for the owner to try

    @Test("A completed runner's hand checks are in the report; those of a runner that throws are not")
    func handChecksComeFromCompletedRunners() async {
        struct BoomError: Error {}
        let check = AuditReport.HandCheck(criterion: "2.4.11", name: "Focus", instruction: "Press Tab.")
        let other = AuditReport.HandCheck(criterion: "9.9.9", name: "Never", instruction: "Never ran.")
        let (cmd, _) = makeCommand(runners: [
            FakeAuditRunner(category: .accessibility, result: .success([]), handChecks: [check]),
            FakeAuditRunner(category: .performance, result: .failure(BoomError()), handChecks: [other]),
            FakeAuditRunner(category: .seo, result: .success([]))
        ])
        let result = await cmd.audit(siteID: "site", siteDirectory: tmpDir)
        guard case .succeeded(let report, _) = result else {
            Issue.record("expected .succeeded, got \(result)")
            return
        }
        #expect(report.handChecks == [check])
    }

    // MARK: Multiple runners — order preserved

    @Test("Findings from multiple runners are concatenated in runner order")
    func findingsFromMultipleRunnersAreConcatenated() async {
        let a = AuditReport.Finding(category: .accessibility, severity: .critical, title: "a", detail: "", remediation: nil, location: nil)
        let s = AuditReport.Finding(category: .seo, severity: .warning, title: "s", detail: "", remediation: nil, location: nil)
        let p = AuditReport.Finding(category: .performance, severity: .info, title: "p", detail: "", remediation: nil, location: nil)
        let (cmd, _) = makeCommand(runners: [
            FakeAuditRunner(category: .accessibility, result: .success([a])),
            FakeAuditRunner(category: .seo, result: .success([s])),
            FakeAuditRunner(category: .performance, result: .success([p]))
        ])
        let result = await cmd.audit(siteID: "site", siteDirectory: tmpDir)
        guard case .succeeded(let report, _) = result else {
            Issue.record("expected .succeeded, got \(result)")
            return
        }
        #expect(report.findings == [a, s, p])
        #expect(report.runnersExecuted == [.accessibility, .seo, .performance])
    }
}

// MARK: - Fake runner

private struct FakeAuditRunner: AuditRunner {
    let category: AuditReport.Finding.Category
    let result: Result<[AuditReport.Finding], Error>
    var handChecks: [AuditReport.HandCheck] = []

    func run(siteDirectory: URL, executor: any AuditExecutor, logCenter: LogCenter, source: String) async throws -> [AuditReport.Finding] {
        switch result {
        case .success(let findings): return findings
        case .failure(let error):    throw error
        }
    }
}
