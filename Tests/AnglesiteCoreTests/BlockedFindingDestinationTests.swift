import Testing
@testable import AnglesiteCore

/// #2288: "Show the Page" on a blocked-publish finding goes to the navigator row for that page
/// when one exists, so the window takes the same path as a sidebar click.
@Suite("BlockedFindingDestination (#2288)")
struct BlockedFindingDestinationTests {
    private let routeIDs = [
        "/": "home",
        "/contact": "page-contact",
        "/notes/": "dir:/notes/",
    ]

    @Test("an index page address matches the navigator's slash-less page route")
    func indexAddressMatchesPageRoute() {
        #expect(BlockedFindingDestination.resolve(pageAddress: "/contact/", navigatorRouteIDs: routeIDs)
            == .navigator(id: "page-contact"))
    }

    @Test("the home page matches the root route")
    func homeMatchesRoot() {
        #expect(BlockedFindingDestination.resolve(pageAddress: "/", navigatorRouteIDs: routeIDs)
            == .navigator(id: "home"))
    }

    @Test("a slash-less address matches a directory route")
    func slashlessMatchesDirectory() {
        #expect(BlockedFindingDestination.resolve(pageAddress: "/notes", navigatorRouteIDs: routeIDs)
            == .navigator(id: "dir:/notes/"))
    }

    @Test("an exact match wins over the other form")
    func exactMatchWins() {
        let ids = ["/a/": "dir", "/a": "page"]
        #expect(BlockedFindingDestination.resolve(pageAddress: "/a/", navigatorRouteIDs: ids) == .navigator(id: "dir"))
        #expect(BlockedFindingDestination.resolve(pageAddress: "/a", navigatorRouteIDs: ids) == .navigator(id: "page"))
    }

    @Test("with no matching row, the preview shows the address")
    func unmatchedFallsBackToPreview() {
        #expect(BlockedFindingDestination.resolve(pageAddress: "/404", navigatorRouteIDs: routeIDs)
            == .preview(route: "/404"))
        #expect(BlockedFindingDestination.resolve(pageAddress: "/contact/", navigatorRouteIDs: [:])
            == .preview(route: "/contact/"))
    }
}
