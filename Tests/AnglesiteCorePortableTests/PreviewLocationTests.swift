import Foundation
import Testing
@testable import AnglesiteCore

@Suite("The page that a preview shows")
struct PreviewLocationTests {
    private let base = URL(string: "http://127.0.0.1:4321")!
    private func address(_ route: String) -> URL { URL(string: "http://127.0.0.1:4321\(route)")! }
    private let elsewhere = URL(string: "https://example.com/")!

    @Test("a page asked for before the site is ready is the one that loads first")
    func beforeReady() {
        var page = PreviewLocation()
        #expect(page.request("/visit", base: nil, shown: nil) == nil)
        #expect(page.url(base: base) == address("/visit"))
        #expect(!page.isRequestedPageComing)
    }

    @Test("a requested page is coming until it finishes, and one that finishes in between says nothing")
    func requestedPage() {
        var page = PreviewLocation()
        #expect(page.request("/visit", base: base, shown: address("/")) == nil)
        #expect(page.isRequestedPageComing)
        // The page that the app left finishes late.
        #expect(page.landing(at: address("/about"), base: base) == nil)
        #expect(page.route == "/visit")

        _ = page.request("/about", base: base, shown: address("/"))
        #expect(page.landing(at: address("/about/"), base: base) == .page(route: "/about/"))
        #expect(!page.isRequestedPageComing)
    }

    @Test("a page that the web view shows already isn't coming")
    func alreadyShown() {
        var page = PreviewLocation()
        #expect(page.request("/visit", base: base, shown: address("/visit/")) == nil)
        #expect(!page.isRequestedPageComing)
    }

    @Test("a link in the page moves the preview to its page")
    func follow() {
        var page = PreviewLocation(route: "/visit")
        #expect(page.landing(at: address("/about"), base: base) == .page(route: "/about"))
        let same = page.follow(to: "/visit/", base: base)
        #expect(!same)
        let other = page.follow(to: "/about", base: base)
        #expect(other && page.route == "/about")
        let home = page.follow(to: "/", base: base)
        #expect(home && page.route == nil)
    }

    @Test("after a link out of the site, the page that the owner left loads again")
    func backFromElsewhere() {
        var page = PreviewLocation(route: "/visit")
        #expect(page.landing(at: elsewhere, base: base) == .elsewhere)
        #expect(page.request("/visit", base: base, shown: elsewhere) == address("/visit"))
        #expect(page.isRequestedPageComing)
        // It is on its way, so a second click loads nothing.
        #expect(page.request("/visit", base: base, shown: elsewhere) == nil)
    }

    @Test("a load that failed is over, but not one that a newer load replaced")
    func failedLoad() {
        var page = PreviewLocation()
        _ = page.request("/visit", base: base, shown: address("/"))
        page.loadDidFail(cancelled: true)
        #expect(page.isRequestedPageComing)
        page.loadDidFail(cancelled: false)
        #expect(!page.isRequestedPageComing)
    }

    @Test("the address has the mode of the ESI tags")
    func esi() {
        #expect(PreviewLocation(route: "/visit").url(base: base, unprocessedESI: true)
            == address("/visit?esiPreview=unprocessed"))
    }
}
