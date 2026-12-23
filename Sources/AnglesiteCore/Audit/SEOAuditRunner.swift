import Foundation

/// `AuditRunner` for the basic signals behind search results and link cards (#2004, #1995): a
/// `<title>`, a `<meta name="description">` of a sensible length, a `<link rel="canonical">`, a
/// share image (`og:image`) big enough for a large card, and a share image at all on a page with
/// a large picture of its own.
///
/// Runs the template's `scripts/seo-audit.ts` with `--json` through the shared `AuditExecutor`
/// and maps its structured output into `[AuditReport.Finding]`, as `PageWeightAuditRunner` does
/// for `page-weight.ts`. The scan has to happen in the container: the build writes `dist/` to the
/// guest's own clone of the site, never to the host's `Source/`, so a runner that reads `dist/`
/// from the host finds nothing to check. It also keeps image parsing out of `AnglesiteCore`,
/// which carries no image dependency (see ``StandardSiteImageBlob``).
public struct SEOAuditRunner: AuditRunner {
    /// ``AuditRunner`` conformance — these findings file under the report's SEO section.
    public let category: AuditReport.Finding.Category = .seo

    /// Nothing to configure — the runner is stateless (see the type doc).
    public init() {}

    /// Runs the script through `executor`, parses its `--json` stdout, and maps the problems into
    /// findings, in the script's order. One summary line per run goes to `logCenter`/`source` on
    /// top of the script's own streamed output.
    ///
    /// Exit codes 0 (clean) and 1 (problems found) both mean "the script ran". Exit code 2 is the
    /// script's own "couldn't scan" (no `dist/`), and a nil exit code is a pre-spawn refusal; both
    /// throw so `AuditCommand` records a skipped runner rather than a clean result.
    ///
    /// - Throws: ``Error`` when the script didn't run, produced no JSON, or used a vocabulary this
    ///   runner doesn't recognize.
    public func run(
        siteDirectory: URL,
        executor: any AuditExecutor,
        logCenter: LogCenter,
        source: String
    ) async throws -> [AuditReport.Finding] {
        let result = await executor.run(step: .seo, siteDirectory: siteDirectory, source: source)
        guard let exitCode = result.exitCode, [0, 1].contains(exitCode) else {
            throw Error.scriptFailed(exitCode: result.exitCode, output: result.output)
        }
        guard let jsonStart = result.output.firstIndex(of: "{") else {
            throw Error.noJSONInOutput
        }
        let report = try Self.parse(json: Data(result.output[jsonStart...].utf8))
        await logCenter.append(
            source: source,
            stream: .stdout,
            text: "search and sharing check: \(report.pagesScanned) page\(report.pagesScanned == 1 ? "" : "s"), "
                + "\(report.problems.count) problem\(report.problems.count == 1 ? "" : "s")")
        return Self.findings(from: report)
    }

    /// Why a run produced no findings at all. Owner-facing `description` for the same reason as
    /// ``PageWeightAuditRunner/Error``: `AuditCommand` renders it verbatim in the audit sheet.
    public enum Error: Swift.Error, Equatable, CustomStringConvertible {
        /// The script exited with an unexpected code (its own `2` = "no built pages"), or never
        /// spawned at all (`exitCode` nil).
        case scriptFailed(exitCode: Int32?, output: String)
        /// The script ran (accepted exit code) but its stdout contained no JSON object.
        case noJSONInOutput
        /// The report used a problem kind this runner doesn't know, or left out a value that kind
        /// needs — thrown rather than guessed at, so a change in `seo-audit.ts` fails loudly.
        case unrecognizedProblem(String)

        /// Owner-facing text — see the enum doc.
        public var description: String {
            switch self {
            case .scriptFailed(let exitCode, let output):
                if !output.isEmpty { return output }
                return "the search and sharing check exited unexpectedly (code \(exitCode?.description ?? "unknown"))"
            case .noJSONInOutput:
                return "the search and sharing check didn’t produce a report — see the Debug pane for details."
            case .unrecognizedProblem(let raw):
                return "the search and sharing check reported a problem this version doesn’t recognize (\"\(raw)\")."
            }
        }
    }

    // MARK: - Wire format

    /// `scripts/seo-audit.ts --json` output. Mirrors the script's `SEOReport`.
    public struct Report: Sendable, Equatable {
        /// HTML pages checked (`404.html` isn't).
        public let pagesScanned: Int
        /// See ``Problem``; already sorted by the script (pages first, then share images).
        public let problems: [Problem]

        /// Memberwise; public so tests can build reports without going through JSON.
        public init(pagesScanned: Int, problems: [Problem]) {
            self.pagesScanned = pagesScanned
            self.problems = problems
        }
    }

    /// One problem the script found.
    public enum Problem: Sendable, Equatable {
        /// The page at this route has no `<title>`, or an empty one.
        case missingTitle(page: String)
        /// The page at this route has no `<meta name="description">`, or an empty one.
        case missingDescription(page: String)
        /// The page's description is `length` characters, over the script's 160.
        case longDescription(page: String, length: Int)
        /// The page at this route has no `<link rel="canonical">`, or an empty one.
        case missingCanonical(page: String)
        /// The page has no `og:image`, but shows the picture at `asset`, which is big enough to be
        /// one. Only for a page whose owner can name it (see `unsharedPictureIn` in the script).
        case unsharedPicture(page: String, asset: String)
        /// The image at `asset` is `width` × `height` pixels, under 1200 × 630. One problem per
        /// image: `pages` are all the pages that share it.
        case smallShareImage(asset: String, width: Int, height: Int, pages: [String])
    }

    /// The script's JSON as decoded, before each kind's own fields are required.
    private struct WireReport: Decodable {
        struct WireProblem: Decodable {
            let kind: String
            let page: String?
            let length: Int?
            let asset: String?
            let width: Int?
            let height: Int?
            let pages: [String]?

            var problem: Problem? {
                switch kind {
                case "missing-title": return page.map(Problem.missingTitle(page:))
                case "missing-description": return page.map(Problem.missingDescription(page:))
                case "missing-canonical": return page.map(Problem.missingCanonical(page:))
                case "long-description":
                    guard let page, let length else { return nil }
                    return .longDescription(page: page, length: length)
                case "unshared-picture":
                    guard let page, let asset else { return nil }
                    return .unsharedPicture(page: page, asset: asset)
                case "small-share-image":
                    guard let asset, let width, let height else { return nil }
                    return .smallShareImage(asset: asset, width: width, height: height, pages: pages ?? [])
                default: return nil
                }
            }
        }
        let pagesScanned: Int
        let problems: [WireProblem]
    }

    /// Parses a `seo-audit.ts --json` report. Exposed for tests.
    ///
    /// - Throws: ``Error/unrecognizedProblem(_:)`` for a `kind` this runner doesn't know or can't
    ///   use, or the decoder's own error for malformed JSON.
    public static func parse(json data: Data) throws -> Report {
        let wire = try JSONDecoder().decode(WireReport.self, from: data)
        let problems = try wire.problems.map { wireProblem in
            guard let problem = wireProblem.problem else { throw Error.unrecognizedProblem(wireProblem.kind) }
            return problem
        }
        return Report(pagesScanned: wire.pagesScanned, problems: problems)
    }

    // MARK: - Findings

    /// One finding per problem, in the report's order. Pure and static so tests can exercise the
    /// wording without a script.
    static func findings(from report: Report) -> [AuditReport.Finding] {
        report.problems.map { problem in
            switch problem {
            case .missingTitle(let page):
                return AuditReport.Finding(
                    category: .seo,
                    severity: .critical,
                    title: "Missing page title",
                    detail: "\(page) has no <title>.",
                    remediation: "Add a title: field to this page's frontmatter.",
                    location: page)
            case .missingDescription(let page):
                return AuditReport.Finding(
                    category: .seo,
                    severity: .warning,
                    title: "Missing meta description",
                    detail: "\(page) has no <meta name=\"description\">.",
                    remediation: "Add a description: field to this page's frontmatter (summary: for an article).",
                    location: page)
            case .longDescription(let page, let length):
                return AuditReport.Finding(
                    category: .seo,
                    severity: .info,
                    title: "Description is too long",
                    detail: "\(page)'s description is \(length) characters; search results and share previews truncate past 160.",
                    remediation: "Shorten this page's description: field to 160 characters or fewer.",
                    location: page)
            case .missingCanonical(let page):
                return AuditReport.Finding(
                    category: .seo,
                    severity: .warning,
                    title: "Missing canonical link",
                    detail: "\(page) has no <link rel=\"canonical\">.",
                    remediation: "Verify this page's canonical URL is configured correctly.",
                    location: page)
            case .unsharedPicture(let page, let asset):
                return AuditReport.Finding(
                    category: .seo,
                    severity: .warning,
                    title: "Shared without its picture",
                    detail: "When someone shares \(page), no picture shows, although the page has one that is big enough.",
                    remediation: "Add image=\"\(asset)\" to the <BaseLayout> tag in this page's file.",
                    location: page)
            case .smallShareImage(let asset, let width, let height, let pages):
                return AuditReport.Finding(
                    category: .seo,
                    severity: .warning,
                    title: "Share image is small",
                    detail: "“\(asset)” is \(width) × \(height) pixels. When someone shares \(sharedPages(pages)), social apps can show it blurry or only as a small thumbnail.",
                    remediation: "Use an image at least 1200 pixels wide and 630 pixels high.",
                    location: asset)
            }
        }
    }

    /// "/a/", "/a/ or /b/", "/a/, /b/ or 3 more pages".
    private static func sharedPages(_ pages: [String]) -> String {
        switch pages.count {
        case 0: return "a page that uses it"
        case 1: return pages[0]
        case 2: return "\(pages[0]) or \(pages[1])"
        case 3: return "\(pages[0]), \(pages[1]) or \(pages[2])"
        default: return "\(pages[0]), \(pages[1]) or \(pages.count - 2) more pages"
        }
    }
}
