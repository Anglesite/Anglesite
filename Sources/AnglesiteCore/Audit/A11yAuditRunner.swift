import Foundation

/// `AuditRunner` for accessibility: runs `scripts/a11y-audit.ts` with `--json` via the shared
/// `AuditExecutor` (container-routed when a container is live; explicitly unavailable on host,
/// matching `AuditCommand`'s build step), and parses its structured output into
/// `[AuditReport.Finding]`.
///
/// The script's report shape (`A11yAuditReport`) maps to `Finding`s as:
///   - `issue.severity == "error"`   → `.critical`
///   - `issue.severity == "warning"` → `.warning`
///   - `issue.severity == "notice"`  → `.info`
///   - `issue.rule`                  → `title`
///   - `issue.message`               → `detail`
///   - `issue.suggestion`            → `remediation`
///   - `issue.page`                  → `location`
///
/// The runner stays thin and stateless — all the parsing is a single static method
/// so it's trivially testable without spawning `tsx`.
public struct A11yAuditRunner: AuditRunner {
    /// Fixed to `.accessibility` — `AuditCommand` uses the category to attribute this runner's
    /// findings and to record it in `runnersExecuted`/`runnersSkipped`.
    public let category: AuditReport.Finding.Category = .accessibility

    /// The rules that are new in WCAG 2.2 at levels A and AA. The script finds only some of the
    /// ways to break them. Its own report has the same list (`HAND_CHECKS` in the template's
    /// `scripts/wcag22.ts`), and `A11yAuditRunnerTests` compares the two.
    public let handChecks: [AuditReport.HandCheck] = [
        .init(
            criterion: "2.4.11",
            name: "Focus is not hidden",
            instruction: "Press Tab through each page. The link or field that you are on must never be fully behind a bar or a banner."
        ),
        .init(
            criterion: "2.5.7",
            name: "No need to drag",
            instruction: "If you can drag something, such as a slider or a map, a simple press must do the same."
        ),
        .init(
            criterion: "2.5.8",
            name: "Large enough to press",
            instruction: "On a phone, press each small link and button. It must be easy to press the correct one."
        ),
        .init(
            criterion: "3.2.6",
            name: "Help in the same place",
            instruction: "If your pages have a phone number, a contact link or a chat, it must be in the same place on each page."
        ),
        .init(
            criterion: "3.3.7",
            name: "Ask only once",
            instruction: "If a form has more than one step, it must not ask again for something the visitor already gave."
        ),
        .init(
            criterion: "3.3.8",
            name: "Sign-in without a memory test",
            instruction: "Sign in with a password manager and by paste. Both must work, and there must be no puzzle."
        ),
    ]

    /// Nothing to configure — the runner is stateless by design (see the type doc); everything
    /// it needs arrives per-call in `run(...)`.
    public init() {}

    /// Runs the audit script through `executor` and parses its `--json` stdout into findings.
    ///
    /// Exit codes 0/1/2 all mean "the script ran" — the code encodes severity, which the
    /// returned findings already reflect, so none of them is treated as a failure. Anything
    /// else (including a nil exit code from a pre-spawn refusal) throws `Error.scriptFailed`,
    /// so the UI can say "the audit couldn't run" instead of silently reporting a clean result.
    public func run(
        siteDirectory: URL,
        executor: any AuditExecutor,
        logCenter: LogCenter,
        source: String
    ) async throws -> [AuditReport.Finding] {
        let result = await executor.run(step: .a11y, siteDirectory: siteDirectory, source: source)

        // The script writes a markdown report to `reports/a11y-report.md` *and* prints the
        // JSON on stdout when `--json` is passed. Exit code is severity-aware:
        //   0 → no errors AND no warnings
        //   1 → at least one WCAG violation
        //   2 → warnings only
        // We treat all three as "the script ran" — the findings list reflects the severity.
        // Anything else (including a nil exit code — pre-spawn refusal, container not running,
        // or a thrown exec) is unexpected; mirror it as a runner failure so the UI can show
        // "audit script couldn't run" rather than silently ignoring the issue.
        guard let exitCode = result.exitCode, [0, 1, 2].contains(exitCode) else {
            throw Error.scriptFailed(exitCode: result.exitCode, output: result.output)
        }

        // The output may contain the markdown report (always written) plus the JSON object.
        // Find the JSON object by scanning for the first `{` and parsing from there.
        guard let jsonStart = result.output.firstIndex(of: "{") else {
            throw Error.noJSONInOutput
        }
        let jsonString = String(result.output[jsonStart...])
        return try Self.parse(json: Data(jsonString.utf8))
    }

    /// Why a run produced no findings at all. Conforms to `CustomStringConvertible` because
    /// `AuditCommand` records a thrown runner error via `"\(error)"` interpolation — see the
    /// `description` note below for why that text must stay owner-facing.
    public enum Error: Swift.Error, Equatable, CustomStringConvertible {
        /// The script exited with an unexpected code — or never spawned at all (`exitCode` nil:
        /// pre-spawn refusal, container not running, or a thrown exec). `output` carries whatever
        /// it printed, which is often already an owner-facing message.
        case scriptFailed(exitCode: Int32?, output: String)
        /// The script ran (accepted exit code) but its stdout contained no JSON object to parse.
        case noJSONInOutput
        /// The report used a severity outside the known `"error"`/`"warning"`/`"notice"` set.
        /// Thrown rather than guessed at, so a vocabulary change in `a11y-audit.ts` fails loudly
        /// instead of silently miscategorizing findings.
        case unknownSeverity(String)

        /// Owner-facing text — this is what ends up in `AuditReport.SkippedRunner.reason` (via
        /// `AuditCommand`'s `"\(error)"` interpolation) and gets rendered verbatim in
        /// `AuditSheetView`, so it must never be the raw enum dump. `.scriptFailed` usually
        /// already carries an owner-facing message in `output` (e.g. `ContainerAuditExecutor`'s
        /// "Container isn't running…" or a build-tool error) — surface it as-is rather than
        /// re-wrapping it in jargon.
        public var description: String {
            switch self {
            case .scriptFailed(let exitCode, let output):
                if !output.isEmpty { return output }
                return "the accessibility check exited unexpectedly (code \(exitCode?.description ?? "unknown"))"
            case .noJSONInOutput:
                return "the accessibility check didn't produce a report — see the Debug pane for details."
            case .unknownSeverity(let raw):
                return "the accessibility check reported an unrecognized severity (\"\(raw)\")."
            }
        }
    }

    // MARK: - JSON parsing

    /// Parses an `a11y-audit.ts --json` report into `[Finding]`. Exposed for tests.
    public static func parse(json data: Data) throws -> [AuditReport.Finding] {
        let decoded = try JSONDecoder().decode(WireReport.self, from: data)
        return try decoded.issues.map { issue in
            AuditReport.Finding(
                category: .accessibility,
                severity: try mapSeverity(issue.severity),
                title: issue.rule,
                detail: issue.message,
                remediation: issue.suggestion,
                location: issue.page
            )
        }
    }

    private static func mapSeverity(_ raw: String) throws -> AuditReport.Finding.Severity {
        switch raw {
        case "error":   return .critical
        case "warning": return .warning
        case "notice":  return .info
        default:        throw Error.unknownSeverity(raw)
        }
    }

    /// Wire shape of the audit script's `--json` output. We only decode the fields we use.
    private struct WireReport: Decodable {
        let issues: [WireIssue]

        struct WireIssue: Decodable {
            let page: String
            let rule: String
            let severity: String
            let message: String
            let suggestion: String?
        }
    }
}
