import Foundation

/// What a first visit to each built page downloads: the numbers behind the toolbar's page-weight
/// chip (#2170).
///
/// It comes from the template's `scripts/page-weight.ts --pages`, the same scan that
/// ``PageWeightAuditRunner`` runs with `--json`, so the chip and the audit agree on every page's
/// total and on which pages are too heavy. The thresholds live in the script alone; the app only
/// reads the ``Page/Level`` it assigned.
public struct PageWeights: Sendable, Equatable {
    /// One page's weight.
    public struct Page: Sendable, Equatable {
        /// Which side of the script's two page thresholds the weight falls on. Raw values are the
        /// script's wire vocabulary.
        public enum Level: String, Sendable, Equatable, Decodable {
            /// Within the audit's budget.
            case ok
            /// The audit reports a warning.
            case heavy
            /// The audit reports a critical finding.
            case veryHeavy = "very-heavy"
        }

        /// The page's route as built, for example `/about/`.
        public let route: String
        /// The page's total weight. A lower bound, as in the audit: fonts and images referenced
        /// from CSS, media and off-site files aren't counted.
        public let bytes: Int
        /// See ``Level``.
        public let level: Level
        /// Whether the page carries a script that runs in the visitor's browser.
        public let shipsScript: Bool

        /// Memberwise; public so tests and previews can build pages directly.
        public init(route: String, bytes: Int, level: Level, shipsScript: Bool) {
            self.route = route
            self.bytes = bytes
            self.level = level
            self.shipsScript = shipsScript
        }

        /// The size as the audit sheet writes it, for example "558 KB".
        public var formattedSize: String { PageWeightAuditRunner.formatBytes(bytes) }

        /// The audit's own finding for this page's weight, or `nil` when it's within budget. Built
        /// by ``PageWeightAuditRunner``, so the chip explains a heavy page in the audit's words.
        public var finding: AuditReport.Finding? {
            let kind: PageWeightAuditRunner.Problem.Kind
            switch level {
            case .ok: return nil
            case .heavy: kind = .heavyPage
            case .veryHeavy: kind = .veryHeavyPage
            }
            let report = PageWeightAuditRunner.Report(
                pagesScanned: 1, heaviestPageBytes: bytes, externalReferencesSkipped: 0,
                problems: [.init(kind: kind, page: route, bytes: bytes)])
            return PageWeightAuditRunner.findings(from: report).first
        }
    }

    private let pagesByPath: [String: Page]

    /// - Parameter pages: The built pages. If two share an address, the first one wins.
    public init(pages: [Page]) {
        pagesByPath = Dictionary(pages.map { (Self.normalized($0.route), $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The number of pages measured.
    public var count: Int { pagesByPath.count }

    /// The weight of the page at a preview URL's path.
    ///
    /// - Parameter path: The URL's path. `/about`, `/about/` and `/about.html` are the same page:
    ///   the preview and the built site don't always write an address the same way.
    /// - Returns: `nil` for a page the built site doesn't have, such as one added since.
    public func page(at path: String) -> Page? {
        pagesByPath[Self.normalized(path)]
    }

    private static func normalized(_ path: String) -> String {
        var path = Substring(path)
        if path.hasSuffix("/index.html") {
            path = path.dropLast("index.html".count)
        } else if path.hasSuffix(".html") {
            path = path.dropLast(".html".count)
        }
        while path.count > 1, path.hasSuffix("/") { path = path.dropLast() }
        return path.isEmpty ? "/" : String(path)
    }

    // MARK: - Reading the script

    /// The command that prints every page's weight.
    static let argv = ["npx", "tsx", "scripts/page-weight.ts", "--pages"]

    /// How much of an unreadable answer to log. Enough to see what the script printed, without
    /// filing a large site's whole list.
    static let maximumLoggedOutput = 4000

    /// Measures the built site in a container directory by running the script there.
    ///
    /// The script's list goes to the caller, not to the log: it is one line that grows with the
    /// site. Its stderr goes to the log. When nothing could be read, so do the reason and what the
    /// script printed instead, up to the first 4,000 characters.
    ///
    /// - Parameters:
    ///   - control: The container to run in.
    ///   - siteID: The site whose container it is.
    ///   - workingDirectory: The guest directory whose `dist/` was just built.
    ///   - logCenter: Where the script's stderr goes.
    ///   - source: The log source to file it under.
    /// - Returns: `nil` when the site couldn't be measured. That is never an error to show: the
    ///   chip keeps its last numbers.
    public static func measure(
        control: any LocalContainerControl,
        siteID: String,
        workingDirectory: String,
        logCenter: LogCenter,
        source: String
    ) async -> PageWeights? {
        let (lines, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .unbounded)
        let drain = Task.detached(priority: .utility) {
            for await line in lines { await logCenter.append(source: source, stream: .stderr, text: line) }
        }
        let outcome: Result<ContainerExecResult, any Error>
        do {
            outcome = .success(try await control.exec(
                siteID: siteID, argv: argv, environment: [:], workingDirectory: workingDirectory,
                onOutput: { line, stream in if stream == .stderr { continuation.yield(line) } }))
        } catch {
            outcome = .failure(error)
        }
        continuation.finish()
        _ = await drain.value

        let problem: String
        var printed = ""
        switch outcome {
        case .failure(let error):
            problem = "couldn't run scripts/page-weight.ts: \(error)"
        case .success(let result) where result.exitCode != 0:
            problem = "scripts/page-weight.ts exited with code \(result.exitCode)"
            printed = result.stdout
        case .success(let result):
            if let weights = parse(result.stdout) { return weights }
            problem = "scripts/page-weight.ts printed something other than a page list"
            printed = result.stdout
        }
        await logCenter.append(source: source, stream: .stderr, text: "page weights not updated: \(problem)")
        for line in printed.prefix(maximumLoggedOutput).split(whereSeparator: \.isNewline) {
            await logCenter.append(source: source, stream: .stdout, text: String(line))
        }
        if printed.count > maximumLoggedOutput {
            await logCenter.append(source: source, stream: .stderr, text: "the rest of the script's output was left out")
        }
        return nil
    }

    /// The page list in the script's output, or `nil` if there isn't one this app understands.
    static func parse(_ stdout: String) -> PageWeights? {
        struct Output: Decodable {
            struct WirePage: Decodable {
                let page: String
                let bytes: Int
                let level: Page.Level
                let shipsScript: Bool
            }
            let version: Int
            let pages: [WirePage]
        }
        // The list is one line, and `npx` can print notices of its own around it.
        guard let line = stdout.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("{") }),
              let output = try? JSONDecoder().decode(Output.self, from: Data(line.utf8)),
              output.version == 1
        else { return nil }
        return PageWeights(pages: output.pages.map {
            Page(route: $0.page, bytes: $0.bytes, level: $0.level, shipsScript: $0.shipsScript)
        })
    }
}
