// Portable target for the same reason as `PageWeightAuditRunnerTests`: the runner is pure
// Foundation, and this is the test target the Linux CI leg executes. The scan itself is
// `scripts/seo-audit.ts`, covered by `scripts/seo-audit.test.ts` in the template's suite.
import Testing
import Foundation
@testable import AnglesiteCore

@Suite("SEOAuditRunner (#2004, #1995)")
struct SEOAuditRunnerTests {

    private actor StepRecorder {
        var steps: [AuditStep] = []
        func record(_ step: AuditStep) { steps.append(step) }
    }

    private struct CannedExecutor: AuditExecutor {
        let result: AuditStepResult
        let recorder: StepRecorder
        func run(step: AuditStep, siteDirectory: URL, source: String) async -> AuditStepResult {
            await recorder.record(step)
            return result
        }
    }

    private static func run(
        exitCode: Int32?,
        output: String,
        logCenter: LogCenter = LogCenter()
    ) async throws -> (findings: [AuditReport.Finding], steps: [AuditStep]) {
        let recorder = StepRecorder()
        let executor = CannedExecutor(result: .init(exitCode: exitCode, output: output), recorder: recorder)
        // A directory that doesn't exist: the runner must take everything from the script, since
        // the host's copy of a site has no `dist/`.
        let findings = try await SEOAuditRunner().run(
            siteDirectory: URL(fileURLWithPath: "/site/Source"), executor: executor, logCenter: logCenter, source: "test")
        return (findings, await recorder.steps)
    }

    private static func json(_ problems: [String], pages: Int = 2) -> String {
        #"{"version":1,"pagesScanned":\#(pages),"problems":[\#(problems.joined(separator: ","))]}"#
    }

    // MARK: - Running the script

    @Test("asks the executor for the SEO step and treats a clean exit 0 as no findings")
    func cleanRun() async throws {
        let logCenter = LogCenter()
        let (findings, steps) = try await Self.run(exitCode: 0, output: Self.json([]), logCenter: logCenter)
        #expect(findings.isEmpty)
        #expect(steps == [.seo])
        let lines = await logCenter.snapshot().filter { $0.source == "test" }.map(\.text)
        #expect(lines == ["search and sharing check: 2 pages, 0 problems"])
    }

    @Test("exit 1 still counts as a completed run, with noise before the JSON ignored")
    func problemsRun() async throws {
        let logCenter = LogCenter()
        let (findings, _) = try await Self.run(
            exitCode: 1, output: "npm noise\n" + Self.json([#"{"kind":"missing-title","page":"/"}"#], pages: 1), logCenter: logCenter)
        #expect(findings.map(\.title) == ["Missing page title"])
        let lines = await logCenter.snapshot().filter { $0.source == "test" }.map(\.text)
        #expect(lines == ["search and sharing check: 1 page, 1 problem"])
    }

    @Test("exit 2 (no dist/) and a pre-spawn refusal both throw, so the runner is recorded as skipped",
          arguments: [Int32?.some(2), nil])
    func failedRunThrows(exitCode: Int32?) async {
        await #expect(throws: SEOAuditRunner.Error.scriptFailed(exitCode: exitCode, output: "no dist")) {
            _ = try await Self.run(exitCode: exitCode, output: "no dist")
        }
    }

    @Test("output without JSON throws")
    func noJSON() async {
        await #expect(throws: SEOAuditRunner.Error.noJSONInOutput) {
            _ = try await Self.run(exitCode: 0, output: "nothing to see")
        }
    }

    @Test("a problem this runner can't use throws, naming its kind", arguments: [
        (#"{"kind":"missing-emoji","page":"/"}"#, "missing-emoji"),
        (#"{"kind":"missing-title"}"#, "missing-title"),
        (#"{"kind":"long-description","page":"/"}"#, "long-description"),
        (#"{"kind":"small-share-image","asset":"/a.png","width":1}"#, "small-share-image"),
        (#"{"kind":"unshared-picture","page":"/a/"}"#, "unshared-picture"),
    ])
    func unrecognizedProblem(problem: String, kind: String) async {
        await #expect(throws: SEOAuditRunner.Error.unrecognizedProblem(kind)) {
            _ = try await Self.run(exitCode: 1, output: Self.json([problem]))
        }
    }

    // MARK: - Findings

    @Test("each kind maps to its severity and location, all under .seo")
    func severityMapping() async throws {
        let (findings, _) = try await Self.run(exitCode: 1, output: Self.json([
            #"{"kind":"missing-title","page":"/a/"}"#,
            #"{"kind":"missing-description","page":"/a/"}"#,
            #"{"kind":"missing-canonical","page":"/a/"}"#,
            #"{"kind":"long-description","page":"/b/","length":161}"#,
            #"{"kind":"unshared-picture","page":"/c/","asset":"/images/hero.png"}"#,
            #"{"kind":"small-share-image","asset":"/images/a.png","width":800,"height":600,"pages":["/a/"]}"#,
        ]))
        #expect(findings.map(\.severity) == [.critical, .warning, .warning, .info, .warning, .warning])
        #expect(findings.map(\.location) == ["/a/", "/a/", "/a/", "/b/", "/c/", "/images/a.png"])
        #expect(findings.allSatisfy { $0.category == .seo })
    }

    @Test("a small share image names its size and the pages people would share", arguments: [
        (["/a/"], "When someone shares /a/, "),
        (["/a/", "/b/"], "When someone shares /a/ or /b/, "),
        (["/a/", "/b/", "/c/"], "When someone shares /a/, /b/ or /c/, "),
        (["/a/", "/b/", "/c/", "/d/"], "When someone shares /a/, /b/ or 2 more pages, "),
    ])
    func smallShareImageWording(pages: [String], expected: String) throws {
        let report = SEOAuditRunner.Report(
            pagesScanned: 4, problems: [.smallShareImage(asset: "/a.png", width: 800, height: 600, pages: pages)])
        let finding = try #require(SEOAuditRunner.findings(from: report).first)
        #expect(finding.title == "Share image is small")
        #expect(finding.detail.hasPrefix("“/a.png” is 800 × 600 pixels. " + expected))
        #expect(finding.remediation == "Use an image at least 1200 pixels wide and 630 pixels high.")
    }

    @Test("a page shared without its picture is told which picture to name")
    func unsharedPictureWording() throws {
        let report = SEOAuditRunner.Report(pagesScanned: 1, problems: [.unsharedPicture(page: "/team/", asset: "/images/team.jpg")])
        let finding = try #require(SEOAuditRunner.findings(from: report).first)
        #expect(finding.title == "Shared without its picture")
        #expect(finding.detail == "When someone shares /team/, no picture shows, although the page has one that is big enough.")
        #expect(finding.remediation == #"Add image="/images/team.jpg" to the <BaseLayout> tag in this page's file."#)
    }

    @Test("the default runner set includes the SEO runner")
    func registered() {
        #expect(AuditCommand.defaultRunners.contains { $0 is SEOAuditRunner })
    }
}
