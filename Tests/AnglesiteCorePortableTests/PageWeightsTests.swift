// Portable target for the same reason as `PageWeightAuditRunnerTests`: this is the test target the
// Linux CI leg executes, and nothing here needs a Mac. Running the script in a container is
// covered by `PageWeightsMeasureTests` in AnglesiteCoreTests, which has the container fake.
import Testing
import Foundation
@testable import AnglesiteCore

@Suite("PageWeights (#2170)")
struct PageWeightsTests {
    private static let list = #"{"version":1,"pages":[{"page":"/","bytes":571392,"level":"ok","shipsScript":false},{"page":"/gallery/","bytes":5242880,"level":"very-heavy","shipsScript":true}]}"#

    // MARK: - Reading the script's output

    @Test("reads the page list, with npx notices around it")
    func parsesList() throws {
        let weights = try #require(PageWeights.parse("npm notice\n\(Self.list)\nnpm notice 2\n"))
        #expect(weights.count == 2)
        #expect(weights.page(at: "/") == .init(route: "/", bytes: 571_392, level: .ok, shipsScript: false))
        #expect(weights.page(at: "/gallery/") == .init(route: "/gallery/", bytes: 5_242_880, level: .veryHeavy, shipsScript: true))
    }

    @Test("anything but a list this app understands is no list", arguments: [
        "",
        "Page-weight check: 2 page(s), heaviest 40 KB, 0 problem(s)",
        #"{"version":2,"pages":[]}"#,
        #"{"version":1,"pages":[{"page":"/","bytes":1,"level":"enormous","shipsScript":false}]}"#,
    ])
    func rejectsOtherOutput(stdout: String) {
        #expect(PageWeights.parse(stdout) == nil)
    }

    // MARK: - Finding a page

    @Test("a preview address finds its page however the address is written", arguments: [
        ("/about/", "/about"), ("/about/", "/about/"), ("/about/", "/about/index.html"),
        ("/about", "/about/"), ("/about", "/about.html"),
        ("/", "/"), ("/", ""), ("/", "/index.html"),
    ])
    func findsPage(route: String, path: String) {
        let page = PageWeights.Page(route: route, bytes: 1, level: .ok, shipsScript: false)
        #expect(PageWeights(pages: [page]).page(at: path) == page)
    }

    @Test("a page the built site doesn't have has no weight")
    func unknownPage() {
        let weights = PageWeights(pages: [.init(route: "/", bytes: 1, level: .ok, shipsScript: false)])
        #expect(weights.page(at: "/new/") == nil)
    }

    // MARK: - The audit's words

    @Test("a heavy page's finding is the one the audit reports for it", arguments: [
        (PageWeights.Page.Level.heavy, PageWeightAuditRunner.Problem.Kind.heavyPage),
        (.veryHeavy, .veryHeavyPage),
    ])
    func findingMatchesAudit(level: PageWeights.Page.Level, kind: PageWeightAuditRunner.Problem.Kind) throws {
        let page = PageWeights.Page(route: "/gallery/", bytes: 5_242_880, level: level, shipsScript: false)
        let audit = PageWeightAuditRunner.findings(from: .init(
            pagesScanned: 9, heaviestPageBytes: 9_000_000, externalReferencesSkipped: 4,
            problems: [.init(kind: kind, page: "/gallery/", bytes: 5_242_880)]))
        let finding = try #require(page.finding)
        #expect(finding == audit.first)
    }

    @Test("a page within budget has no finding, and its size reads as in the audit")
    func okPage() {
        let page = PageWeights.Page(route: "/", bytes: 571_392, level: .ok, shipsScript: false)
        #expect(page.finding == nil)
        #expect(page.formattedSize == "558 KB")
    }
}

@Suite("PageWeightModel (#2170)")
@MainActor
struct PageWeightModelTests {
    private static let home = PageWeights.Page(route: "/", bytes: 10, level: .ok, shipsScript: false)
    private static let about = PageWeights.Page(route: "/about/", bytes: 20, level: .heavy, shipsScript: true)
    private static let weights = PageWeights(pages: [home, about])

    @Test("shows nothing until the site is measured, then follows the preview from page to page")
    func followsPreview() {
        let model = PageWeightModel()
        model.open(siteID: "a")
        #expect(model.page == nil)

        model.record(Self.weights, from: .publish, siteID: "a")
        #expect(model.page == Self.home)
        #expect(model.measurement?.origin == .publish)

        model.showPage(at: "/about")
        #expect(model.page == Self.about)
        model.showPage(at: "/new/")
        #expect(model.page == nil)
    }

    @Test("a later measurement replaces the earlier one")
    func laterMeasurementWins() {
        let model = PageWeightModel()
        model.open(siteID: "a")
        model.record(Self.weights, from: .publish, siteID: "a")
        let date = Date(timeIntervalSince1970: 1_000)
        let lighter = PageWeights.Page(route: "/", bytes: 5, level: .ok, shipsScript: false)
        model.record(PageWeights(pages: [lighter]), from: .audit, siteID: "a", at: date)
        #expect(model.page == lighter)
        #expect(model.measurement?.origin == .audit)
        #expect(model.measurement?.date == date)
    }

    @Test("a measurement of a site that is no longer open is dropped")
    func dropsOtherSite() {
        let model = PageWeightModel()
        model.open(siteID: "b")
        model.record(Self.weights, from: .publish, siteID: "a")
        #expect(model.measurement == nil)
    }

    @Test("another site starts empty at its home page; the same site again keeps its numbers")
    func switchingSites() {
        let model = PageWeightModel()
        model.open(siteID: "a")
        model.record(Self.weights, from: .publish, siteID: "a")
        model.showPage(at: "/about/")
        model.open(siteID: "a")
        #expect(model.page == Self.about)

        model.open(siteID: "b")
        #expect(model.measurement == nil)
        #expect(model.path == "/")
    }
}
