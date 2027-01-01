import Foundation
import Testing
@testable import AnglesiteCore

/// The full accessibility check: which pages it opens, and what the owner reads about them.
@Suite("Full page check")
struct PageCheckTests {
    private func page(_ route: String) -> SiteContentGraph.Page {
        .init(id: route, siteID: "s", route: route, filePath: route, title: nil, lastModified: .distantPast)
    }

    private func post(_ slug: String, day: Double, draft: Bool = false) -> SiteContentGraph.Post {
        .init(
            id: slug, siteID: "s", collection: "posts", slug: slug, title: slug, draft: draft,
            publishDate: Date(timeIntervalSince1970: day * 86_400), tags: [], filePath: slug, lastModified: .distantPast)
    }

    private func problem(
        _ rule: String, _ selector: String? = "a", impact: String = "serious", ratio: Double? = nil, needed: Double? = nil
    ) -> PageCheck.Problem {
        .init(rule: rule, impact: impact, help: "axe's words", selector: selector, ratio: ratio, needed: needed)
    }

    private func checked(_ route: String, _ problems: [PageCheck.Problem], dark: [PageCheck.Problem]? = nil) -> PageCheck.Page {
        .init(route: route, light: .init(isDark: false, problems: problems), dark: dark.map { .init(isDark: true, problems: $0) })
    }

    // MARK: Which pages

    @Test("opens the site's pages, then its newest published posts")
    func routes() {
        let result = PageCheck.routes(
            pages: [page("/contact"), page("/"), page("/posts/[slug]"), page("/404")],
            posts: [post("old", day: 1), post("new", day: 3), post("draft", day: 4, draft: true)])
        #expect(result.routes == ["/", "/contact", "/posts/new/", "/posts/old/"])
        #expect(result.total == 4)
    }

    @Test("stops at the limit, and says how many pages there are")
    func routesStop() {
        let result = PageCheck.routes(pages: [page("/")], posts: (1...9).map { post("p\($0)", day: Double($0)) }, limit: 3)
        #expect(result.routes == ["/", "/posts/p9/", "/posts/p8/"])
        #expect(result.total == 10)
    }

    // MARK: What the owner reads

    @Test("a problem that is on many pages is listed once")
    func samePartOfManyPages() throws {
        let findings = PageCheck.findings(for: [
            checked("/", [problem("link-name", ".menu > a")]),
            checked("/about/", [problem("link-name", ".menu > a"), problem("link-name", "main a")]),
            checked("/contact/", [problem("link-name", ".menu > a")]),
        ])
        #expect(findings.map(\.location) == ["/ and 2 more pages", "/about/"])
        #expect(findings.map(\.element?.selector) == [".menu > a", "main a"])
        #expect(findings.first?.element?.page == "/")
        #expect(Set(findings.map(\.id)).count == 2)
    }

    @Test("the contrast is in numbers, and dark mode adds only what is new there")
    func contrast() {
        let light = problem("color-contrast", ".low", ratio: 4.48, needed: 4.5)
        let findings = PageCheck.findings(for: [
            checked("/", [light], dark: [light, problem("color-contrast", "h1", ratio: 1.49, needed: 3)])
        ])
        #expect(findings.map(\.title) == ["Text is hard to read", "Text is hard to read in dark mode"])
        // Never rounded up to the number that it must have.
        #expect(findings[0].detail.contains("is 4.4 to 1. It must be at least 4.5 to 1."))
        #expect(findings[1].detail.contains("is 1.4 to 1. It must be at least 3 to 1."))
        #expect(findings.map(\.element?.isDark) == [false, true])
    }

    @Test("a page that stayed light says nothing about dark mode")
    func darkModeThatDidNotStart() {
        let page = PageCheck.Page(
            route: "/", light: .init(isDark: false, problems: []),
            dark: .init(isDark: false, problems: [problem("color-contrast", "h1")]))
        #expect(PageCheck.findings(for: [page]).isEmpty)
    }

    @Test("a rule without advice keeps axe-core's words, and a part without a selector has no place to show")
    func unknownRule() throws {
        let finding = try #require(PageCheck.findings(for: [checked("/", [problem("td-headers-attr", nil, impact: "moderate")])]).first)
        #expect(finding.title == "axe's words")
        #expect(finding.detail.contains("td-headers-attr"))
        #expect(finding.severity == .warning)
        #expect(finding.element == nil)
    }

    @Test("reads what page-check.js gives back")
    func decode() throws {
        let json = #"{"isDark":true,"problems":[{"rule":"color-contrast","impact":"serious","help":"h","selector":"p","ratio":2.32,"needed":4.5},{"rule":"label","impact":"critical","help":"h","selector":null}]}"#
        let report = try JSONDecoder().decode(PageCheck.Report.self, from: Data(json.utf8))
        #expect(report == .init(isDark: true, problems: [
            .init(rule: "color-contrast", impact: "serious", help: "h", selector: "p", ratio: 2.32, needed: 4.5),
            .init(rule: "label", impact: "critical", help: "h", selector: nil),
        ]))
    }

    // MARK: With the audit script

    private struct Script: AuditRunner {
        let category: AuditReport.Finding.Category = .accessibility
        var handChecks: [AuditReport.HandCheck] { [.init(criterion: "2.5.7", name: "n", instruction: "i")] }
        var findings: [AuditReport.Finding] = []

        func run(siteDirectory: URL, executor: any AuditExecutor, logCenter: LogCenter, source: String) async throws -> [AuditReport.Finding] {
            findings
        }
    }

    private struct Checker: PageChecking {
        struct NoBrowser: Error {}
        var pages: [PageCheck.Page]?

        func check(routes: [String]) async throws -> [PageCheck.Page] {
            guard let pages else { throw NoBrowser() }
            return pages
        }
    }

    private func estimate(_ rule: String, on page: String) -> AuditReport.Finding {
        .init(category: .accessibility, severity: .critical, title: rule, detail: "", remediation: nil, location: page)
    }

    private func run(_ runner: RenderedAccessibilityRunner) async throws -> [AuditReport.Finding] {
        try await runner.run(siteDirectory: URL(fileURLWithPath: "/"), executor: HostAuditExecutor(), logCenter: LogCenter(), source: "t")
    }

    @Test("what the web view saw replaces the script's estimate for that page only")
    func estimates() async throws {
        let script = Script(findings: [
            estimate("color-contrast", on: "about/index.html"), estimate("color-contrast", on: "posts/old/index.html"),
            estimate("heading-skip", on: "about/index.html"), estimate("img-alt-missing", on: "index.html"),
        ])
        let runner = RenderedAccessibilityRunner(
            script: script, checker: Checker(pages: [checked("/about", []), checked("/", [problem("image-alt", "img")])]),
            routes: ["/", "/about"], total: 3)
        let findings = try await run(runner)
        #expect(findings.map(\.title) == [
            "color-contrast", "heading-skip", "An image has no description", "Not every page got the full check",
        ])
        #expect(findings.last?.detail.hasPrefix("Anglesite opened 2 of 3 pages") == true)
        #expect(findings.last?.severity == .info)
        #expect(runner.handChecks == script.handChecks)
    }

    @Test("says nothing about coverage when every page was opened")
    func fullCoverage() async throws {
        let runner = RenderedAccessibilityRunner(script: Script(), checker: Checker(pages: [checked("/", [])]), routes: ["/"], total: 1)
        #expect(try await run(runner).isEmpty)
    }

    @Test("without a web view, the script's findings stay, and the report says what wasn't checked")
    func noWebView() async throws {
        let script = Script(findings: [estimate("color-contrast", on: "index.html")])
        let runner = RenderedAccessibilityRunner(script: script, checker: Checker(), routes: ["/", "/about"], total: 2)
        let findings = try await run(runner)
        #expect(findings.map(\.title) == ["color-contrast", "Not every page got the full check"])
        #expect(findings.last?.location == "/, /about")
    }

    // MARK: Show on the Page

    @Test("a selector can't break out of the script that marks it")
    func script() {
        let target = BlockedFindingTarget(element: .init(page: "/", selector: #"img[src="a.png"]"#))
        #expect(target.hasMark)
        #expect(target.element?.script == #"JSON.stringify(window.anglesite?._revealElement?.("img[src=\"a.png\"]") ?? null)"#)
    }
}
