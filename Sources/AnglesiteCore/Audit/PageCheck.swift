import Foundation

/// The full accessibility check: each page opens in a web view, where axe-core looks at what a
/// visitor gets. The audit script reads only the built files, so it can't see the color that text
/// has in the end, or the size of a button.
///
/// The web view is the app's (``PageChecking``). What to open, what the results mean and how the
/// owner reads them is here. axe-core and the script around it are in `Resources/PageCheck`.
public enum PageCheck {
    /// The most pages that one audit opens. The script has read every page by then, and the entries
    /// of one collection share a layout, so a large site doesn't wait long for the same answer.
    public static let maxPages = 50

    /// What `page-check.js` gives back for one page.
    public struct Report: Sendable, Equatable, Decodable {
        /// Whether the page was in dark mode. A second look counts only if this is so.
        public let isDark: Bool
        public let problems: [Problem]

        public init(isDark: Bool, problems: [Problem]) {
            self.isDark = isDark
            self.problems = problems
        }
    }

    /// One element that breaks one rule.
    public struct Problem: Sendable, Equatable, Decodable {
        /// axe-core's id of the rule, such as `color-contrast`.
        public let rule: String
        /// axe-core's `minor`, `moderate`, `serious` or `critical`.
        public let impact: String
        /// The rule in axe-core's own words, for a rule that ``Advice`` doesn't know.
        public let help: String
        /// Finds the element on the page; `nil` when no selector can.
        public let selector: String?
        /// The contrast that the element has and the one it needs, for `color-contrast`.
        public let ratio: Double?
        public let needed: Double?

        public init(
            rule: String, impact: String, help: String, selector: String?, ratio: Double? = nil, needed: Double? = nil
        ) {
            self.rule = rule
            self.impact = impact
            self.help = help
            self.selector = selector
            self.ratio = ratio
            self.needed = needed
        }
    }

    /// One page after both looks at it.
    public struct Page: Sendable, Equatable {
        public let route: String
        public let light: Report
        /// Only the colors. `nil` when the page couldn't be shown in dark mode.
        public let dark: Report?

        public init(route: String, light: Report, dark: Report?) {
            self.route = route
            self.light = light
            self.dark = dark
        }
    }

    // MARK: - Which pages

    /// The pages to open: the site's own pages first, then its newest published posts. `total` says
    /// how many there are.
    public static func routes(
        pages: [SiteContentGraph.Page], posts: [SiteContentGraph.Post], limit: Int = maxPages
    ) -> (routes: [String], total: Int) {
        let published = posts.filter { !$0.draft }.sorted {
            ($0.publishDate ?? $0.lastModified, $1.slug) > ($1.publishDate ?? $1.lastModified, $0.slug)
        }
        let pageRoutes = pages.map(\.route).filter { route in
            // A route with a parameter is a layout for posts, and an error page answers with its error.
            !route.contains("[") && !["404", "500"].contains(route.trimmingCharacters(in: ["/"]))
        }.sorted()
        var seen: Set<String> = []
        let all = (pageRoutes + published.compactMap(postAddress(for:))).filter { seen.insert(key($0)).inserted }
        return (Array(all.prefix(limit)), all.count)
    }

    /// A route without the slash at its end, or the path of a built file: `about/index.html` and
    /// `/about` are the same page.
    static func key(_ page: String) -> String {
        var path = page.removingPercentEncoding ?? page
        if path.hasSuffix("index.html") {
            path = String(path.dropLast("index.html".count))
        } else if path.hasSuffix(".html") {
            path = String(path.dropLast(".html".count))
        }
        return path.trimmingCharacters(in: ["/"])
    }

    // MARK: - What the owner reads

    /// The problems of all pages. One that is on many pages, such as in the menu, is listed once.
    public static func findings(for pages: [Page]) -> [AuditReport.Finding] {
        struct Key: Hashable {
            let rule: String
            let selector: String?
            let isDark: Bool
        }
        var order: [Key] = []
        var found: [Key: (problem: Problem, routes: [String])] = [:]
        func add(_ problem: Problem, on route: String, isDark: Bool) {
            let key = Key(rule: problem.rule, selector: problem.selector, isDark: isDark)
            if found[key] == nil {
                order.append(key)
                found[key] = (problem, [])
            }
            if found[key]?.routes.last != route { found[key]?.routes.append(route) }
        }
        for page in pages {
            for problem in page.light.problems { add(problem, on: page.route, isDark: false) }
            guard let dark = page.dark, dark.isDark else { continue }
            let known = Set(page.light.problems.filter { $0.rule == "color-contrast" }.map(\.selector))
            for problem in dark.problems where !known.contains(problem.selector) {
                add(problem, on: page.route, isDark: true)
            }
        }
        return order.compactMap { key in
            guard let (problem, routes) = found[key], let first = routes.first else { return nil }
            let advice = Advice(problem, isDark: key.isDark)
            return AuditReport.Finding(
                category: .accessibility,
                severity: severity(of: problem.impact),
                title: advice.title,
                detail: advice.detail,
                remediation: advice.remedy,
                location: routes.count == 1 ? first : "\(first) and \(routes.count - 1) more page\(routes.count == 2 ? "" : "s")",
                element: key.selector.map { .init(page: first, selector: $0, isDark: key.isDark) }
            )
        }
    }

    /// The same scale as the audit script's `classifyAxeSeverity`.
    static func severity(of impact: String) -> AuditReport.Finding.Severity {
        switch impact {
        case "critical", "serious": .critical
        case "moderate": .warning
        default: .info
        }
    }

    /// The audit script's names for what axe-core also looks for. It only estimates these.
    private static let scriptRules = ["img-alt-missing", "link-text-empty", "color-contrast", "target-size"]

    /// Takes out what the script says about a page that was also opened: the web view saw it as it is.
    static func withoutEstimates(_ findings: [AuditReport.Finding], openedPages: [String]) -> [AuditReport.Finding] {
        let opened = Set(openedPages.map(key))
        return findings.filter { finding in
            guard scriptRules.contains(finding.title), let location = finding.location else { return true }
            return !opened.contains(key(location))
        }
    }

    /// A rule in the owner's words, and what to do about it in Anglesite.
    struct Advice: Equatable {
        let title: String
        let detail: String
        let remedy: String?

        init(_ problem: Problem, isDark: Bool) {
            if problem.rule == "color-contrast" {
                title = isDark ? "Text is hard to read in dark mode" : "Text is hard to read"
                if let ratio = problem.ratio, let needed = problem.needed {
                    detail = "The contrast of this text with its background is \(Self.number(ratio)) to 1. It must be at least \(Self.number(needed)) to 1."
                } else {
                    detail = "This text has too little contrast with its background."
                }
                remedy = "Choose a darker or a lighter color for the text or for its background."
            } else if let known = Self.known[problem.rule] {
                (title, detail, remedy) = known
            } else {
                title = problem.help
                detail = "This part of the page breaks an accessibility rule (\(problem.rule))."
                remedy = nil
            }
        }

        private static func number(_ value: Double) -> String {
            value == value.rounded() ? String(Int(value)) : String(format: "%.1f", (value * 10).rounded(.down) / 10)
        }

        /// The rules that a site from Anglesite can break. axe-core has more, and for those its own
        /// words must do.
        private static let known: [String: (title: String, detail: String, remedy: String?)] = [
            "image-alt": (
                "An image has no description",
                "Somebody who can't see this image doesn't learn what it shows.",
                "Select the image, then type what it shows under Alt Text. If it is only decoration, choose that instead."),
            "link-name": (
                "A link has no name",
                "A screen reader can say only \u{201C}link\u{201D} here.",
                "Type text in the link. If it holds only an image, describe where the link goes in the image's Alt Text."),
            "button-name": (
                "A button has no name",
                "A screen reader can say only \u{201C}button\u{201D} here.",
                "Type text in the button that says what it does."),
            "label": (
                "A form field has no label",
                "Nothing says what to type in this field.",
                "Give the field a label. The gray text inside a field isn't one, because it goes away."),
            "select-name": (
                "A form menu has no label",
                "Nothing says what to choose in this menu.",
                "Give the menu a label."),
            "frame-title": (
                "An embedded page has no name",
                "A screen reader can't say what this map, video or other embed is.",
                "Give it a title that says what it shows."),
            "target-size": (
                "A link or button is too small to press",
                "It is less than 24 points high or wide, and too close to the next one.",
                "Make it larger, or leave more room around it."),
            "document-title": (
                "The page has no title",
                "Browsers and search results show the title, and a screen reader says it first.",
                "Type a title in the page's settings."),
            "html-has-lang": (
                "The page doesn't say its language",
                "A screen reader can then use the wrong voice.",
                "Choose the language of the site in its settings."),
            "link-in-text-block": (
                "A link in a text looks like the text",
                "Only its color shows that it is a link, and not everybody sees that color.",
                "Underline links in text."),
            "video-caption": (
                "A video has no captions",
                "Somebody who can't hear the video misses what is said.",
                "Add captions to the video."),
            "list": (
                "A list holds something else than list items",
                "A screen reader then counts the list wrong.",
                "Move the other text out of the list."),
            "meta-viewport": (
                "Visitors can't zoom the page",
                "Somebody who needs larger text can't make it larger on a phone.",
                "In the layout, take user-scalable and maximum-scale out of the viewport setting."),
        ]
    }
}

/// Opens pages in a web view and runs the check in each.
public protocol PageChecking: Sendable {
    /// The pages that could be opened, in any order. Throws only when no page can be checked at all.
    func check(routes: [String]) async throws -> [PageCheck.Page]
}

/// The accessibility check of the app: the audit script, which reads each built page, and then
/// ``PageCheck``, which opens them. Together they are one line in the audit.
public struct RenderedAccessibilityRunner: AuditRunner {
    public let category: AuditReport.Finding.Category = .accessibility
    public var handChecks: [AuditReport.HandCheck] { script.handChecks }

    private let script: any AuditRunner
    private let checker: any PageChecking
    private let routes: [String]
    private let total: Int

    /// `total` is how many pages the site has, when `routes` are only some of them.
    public init(script: any AuditRunner = A11yAuditRunner(), checker: any PageChecking, routes: [String], total: Int) {
        self.script = script
        self.checker = checker
        self.routes = routes
        self.total = total
    }

    /// Throws only what the script throws. A page that can't be opened isn't a reason to lose the
    /// rest, but the report says so: no findings must not look like "checked".
    public func run(
        siteDirectory: URL, executor: any AuditExecutor, logCenter: LogCenter, source: String
    ) async throws -> [AuditReport.Finding] {
        let scripted = try await script.run(
            siteDirectory: siteDirectory, executor: executor, logCenter: logCenter, source: source)
        let pages: [PageCheck.Page]
        do {
            pages = try await checker.check(routes: routes)
        } catch {
            await logCenter.append(source: source, stream: .stderr, text: "full page check failed: \(error)")
            pages = []
        }
        await logCenter.append(
            source: source, stream: .stdout, text: "full page check: \(pages.count) of \(total) pages opened")
        return PageCheck.withoutEstimates(scripted, openedPages: pages.map(\.route))
            + PageCheck.findings(for: pages) + [coverage(opened: Set(pages.map(\.route)))].compactMap(\.self)
    }

    private func coverage(opened: Set<String>) -> AuditReport.Finding? {
        guard opened.count < total else { return nil }
        let failed = routes.filter { !opened.contains($0) }
        let detail = opened.isEmpty
            ? "Anglesite couldn't open the pages to check their colors and the size of their buttons. It checked only their text and structure."
            : "Anglesite opened \(opened.count) of \(total) pages to check their colors and the size of their buttons. It checked the others only for their text and structure."
        return AuditReport.Finding(
            category: .accessibility, severity: .info, title: "Not every page got the full check", detail: detail,
            remediation: failed.isEmpty ? nil : "Look at the page in the preview, then audit the site again.",
            location: failed.isEmpty ? nil : failed.prefix(3).joined(separator: ", ") + (failed.count > 3 ? " and more" : ""))
    }
}
