import Testing
import Foundation
@testable import AnglesiteCore

struct PreviewNavigationTests {
    static let base = URL(string: "http://localhost:4321/")!

    @Test("absolute route is composed onto the base host/port")
    func absoluteRoute() {
        #expect(PreviewNavigation.targetURL(base: Self.base, route: "/about")
                == URL(string: "http://localhost:4321/about")!)
    }

    @Test("route without a leading slash is normalized")
    func normalizesLeadingSlash() {
        #expect(PreviewNavigation.targetURL(base: Self.base, route: "about")
                == URL(string: "http://localhost:4321/about")!)
    }

    @Test("nested route is preserved")
    func nestedRoute() {
        #expect(PreviewNavigation.targetURL(base: Self.base, route: "/blog/post-1")
                == URL(string: "http://localhost:4321/blog/post-1")!)
    }

    @Test("root route returns the base")
    func rootRoute() {
        #expect(PreviewNavigation.targetURL(base: Self.base, route: "/") == Self.base)
    }

    @Test("empty / whitespace route returns the base")
    func emptyRoute() {
        #expect(PreviewNavigation.targetURL(base: Self.base, route: "") == Self.base)
        #expect(PreviewNavigation.targetURL(base: Self.base, route: "   ") == Self.base)
    }

    @Test("base without a trailing slash does not double up")
    func baseNoTrailingSlash() {
        let base = URL(string: "http://localhost:4321")!
        #expect(PreviewNavigation.targetURL(base: base, route: "/about")
                == URL(string: "http://localhost:4321/about")!)
    }

    @Test("a path in the base is kept, as a Control Worker's preview address needs")
    func baseWithPath() {
        let base = URL(string: "https://editor.example.workers.dev/__anglesite/preview/s1")!
        #expect(PreviewNavigation.targetURL(base: base, route: "/about?preview=1")
                == URL(string: "https://editor.example.workers.dev/__anglesite/preview/s1/about?preview=1")!)
        #expect(PreviewNavigation.targetURL(base: base, route: "/") == base)
    }

    @Test("a query string and fragment in the route are carried over, not encoded into the path")
    func routeWithQueryAndFragment() {
        #expect(PreviewNavigation.targetURL(base: Self.base, route: "/about?preview=1")
                == URL(string: "http://localhost:4321/about?preview=1")!)
        #expect(PreviewNavigation.targetURL(base: Self.base, route: "/about#top")
                == URL(string: "http://localhost:4321/about#top")!)
    }

    @Test("applyingEsiPreviewMode: unprocessed=false leaves the URL untouched")
    func esiPreviewModeOffIsNoop() {
        #expect(PreviewNavigation.applyingEsiPreviewMode(Self.base, unprocessed: false) == Self.base)
    }

    @Test("applyingEsiPreviewMode: unprocessed=true appends the query parameter")
    func esiPreviewModeOnAppendsQuery() {
        #expect(PreviewNavigation.applyingEsiPreviewMode(Self.base, unprocessed: true)
                == URL(string: "http://localhost:4321/?esiPreview=unprocessed")!)
    }

    @Test("applyingEsiPreviewMode: preserves an existing query item")
    func esiPreviewModePreservesExistingQuery() {
        let withQuery = URL(string: "http://localhost:4321/about?preview=1")!
        let result = PreviewNavigation.applyingEsiPreviewMode(withQuery, unprocessed: true)
        let comps = URLComponents(url: result, resolvingAgainstBaseURL: false)!
        let items = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value) })
        #expect(items["preview"] == "1")
        #expect(items["esiPreview"] == "unprocessed")
    }

    @Test("applyingEsiPreviewMode: replaces a stale esiPreview value rather than duplicating it")
    func esiPreviewModeReplacesStaleValue() {
        let stale = URL(string: "http://localhost:4321/?esiPreview=live")!
        let result = PreviewNavigation.applyingEsiPreviewMode(stale, unprocessed: true)
        let comps = URLComponents(url: result, resolvingAgainstBaseURL: false)!
        let matches = (comps.queryItems ?? []).filter { $0.name == "esiPreview" }
        #expect(matches.count == 1)
        #expect(matches.first?.value == "unprocessed")
    }

    // MARK: - Which page is open

    @Test("a page's address gives its route back, without the query and the place in the page", arguments: [
        ("http://localhost:4321", "/"), ("http://localhost:4321/", "/"), ("http://localhost:4321/visit", "/visit"),
        ("http://localhost:4321/visit/?utm=1#hours", "/visit/"), ("http://localhost:4321/caf%C3%A9", "/caf%C3%A9"),
    ])
    func routeOfAddress(address: String, route: String) throws {
        #expect(PreviewNavigation.route(of: try #require(URL(string: address)), base: Self.base) == route)
    }

    @Test("an address outside the preview has no route", arguments: [
        "https://localhost:4321/visit", "http://localhost:4322/visit", "https://example.com/visit", "about:blank",
    ])
    func addressElsewhere(address: String) throws {
        #expect(PreviewNavigation.route(of: try #require(URL(string: address)), base: Self.base) == nil)
    }

    @Test("a preview below a path keeps that path out of the route")
    func routeBelowAPath() throws {
        let base = try #require(URL(string: "https://control.example/__anglesite/preview/a/"))
        for route in ["/", "/visit"] {
            #expect(PreviewNavigation.route(of: PreviewNavigation.targetURL(base: base, route: route), base: base) == route)
        }
        #expect(PreviewNavigation.route(of: try #require(URL(string: "https://control.example/__anglesite/preview/ab")), base: base) == nil)
        #expect(PreviewNavigation.route(of: try #require(URL(string: "https://control.example/visit")), base: base) == nil)
    }

    @Test("a slash at the end and percent-encoding don't make another page")
    func samePage() {
        #expect(PreviewNavigation.isSamePage("/visit", "/visit/"))
        #expect(PreviewNavigation.isSamePage("/café", "/caf%C3%A9/"))
        #expect(PreviewNavigation.isSamePage("/", ""))
        #expect(!PreviewNavigation.isSamePage("/", "/visit"))
        #expect(!PreviewNavigation.isSamePage("/visit", "/visit/hours"))
    }

    @Test("a page that is open needs no load, unless the target asks for more than the page", arguments: [
        ("/visit", "/visit", true), ("/visit", "/visit/?utm=1#hours", true), ("/", "", true),
        ("/visit", "/", false), ("/visit#hours", "/visit", false), ("/visit?preview=1", "/visit", false),
        ("/visit?esiPreview=unprocessed", "/visit", false), ("/visit", "/visit?esiPreview=unprocessed", false),
        ("/visit?esiPreview=unprocessed", "/visit?esiPreview=unprocessed", true),
    ])
    func isShowing(target: String, shown: String, expected: Bool) throws {
        let target = try #require(URL(string: "http://localhost:4321" + target))
        let shown = try #require(URL(string: "http://localhost:4321" + shown))
        #expect(PreviewNavigation.isShowing(target, in: shown) == expected)
    }

    @Test("the same page of a restarted server needs a load")
    func isShowingAnotherPort() throws {
        let shown = try #require(URL(string: "http://localhost:4322/visit"))
        #expect(!PreviewNavigation.isShowing(try #require(URL(string: "http://localhost:4321/visit")), in: shown))
    }
}
