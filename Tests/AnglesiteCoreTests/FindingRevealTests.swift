import Foundation
import Testing
@testable import AnglesiteCore

@Suite("FindingReveal (#2306)")
struct FindingRevealTests {
    private let location = PreDeployCheck.Location(line: 3, column: 9, excerpt: "•••-••-••89")

    @Test("page-text categories with a location get a reveal")
    func pageTextCategories() {
        #expect(FindingReveal(category: .piiSSN, location: location) == .init(kind: .ssn, excerpt: "•••-••-••89"))
        #expect(FindingReveal(category: .piiPhone, location: location)?.kind == .phone)
        #expect(FindingReveal(category: .piiEmail, location: location)?.kind == .email)
    }

    @Test("other categories, or no location, get none")
    func noReveal() {
        #expect(FindingReveal(category: .exposedToken, location: location) == nil)
        #expect(FindingReveal(category: .piiEmail, location: nil) == nil)
    }

    @Test("the script JSON-encodes both arguments")
    func scriptEncodes() {
        let reveal = FindingReveal(kind: .email, excerpt: #"a"…\b"#)
        #expect(reveal.script == #"JSON.stringify(window.anglesite?._revealFinding?.("email", "a\"…\\b") ?? null)"#)
    }

    @Test("the page's answer decodes; null or junk does not")
    func resultDecodes() {
        #expect(FindingReveal.Result.decode(#"{"found":true,"exact":true,"blockId":"b2"}"#)
            == .init(found: true, exact: true, blockId: "b2"))
        #expect(FindingReveal.Result.decode(#"{"found":false,"exact":false,"blockId":null}"#)?.blockId == nil)
        #expect(FindingReveal.Result.decode("null") == nil)
        #expect(FindingReveal.Result.decode("{") == nil)
    }

    @Test("the same page with or without a trailing slash", arguments: [
        ("/contact", "/contact/", true),
        ("/contact/", "/contact", true),
        ("/", "/", true),
        ("", "/", true),
        ("/contact", "/about/", false),
    ])
    func samePage(path: String, address: String, same: Bool) {
        #expect(BlockedFindingDestination.isSamePage(path: path, address: address) == same)
    }
}

@Suite("FindingRevealTiming (#2328 review)")
struct FindingRevealTimingTests {
    private let home = URL(string: "http://localhost:4321/")!
    private let contact = URL(string: "http://localhost:4321/contact/")!

    @Test("a changed display URL waits for the load")
    func changedWaits() {
        #expect(FindingRevealTiming.afterNavigation(displayBefore: home, displayAfter: contact, shownPath: "/contact/", page: "/contact/") == .wait)
    }

    @Test("the owner clicked through to the page inside the preview: the route change reloads it, so wait")
    func clickedThroughWaits() {
        // activeRoute was home; the web view shows /contact; Show the Page sets the route.
        #expect(FindingRevealTiming.afterNavigation(displayBefore: home, displayAfter: contact, shownPath: "/contact", page: "/contact/") == .wait)
    }

    @Test("no load follows and the page is showing: reveal now")
    func sameRevealsNow() {
        #expect(FindingRevealTiming.afterNavigation(displayBefore: contact, displayAfter: contact, shownPath: "/contact", page: "/contact/") == .reveal)
    }

    @Test("no load follows and another page is showing (cancelled, or moved away): drop")
    func sameElsewhereDrops() {
        #expect(FindingRevealTiming.afterNavigation(displayBefore: home, displayAfter: home, shownPath: "/", page: "/contact/") == .drop)
        #expect(FindingRevealTiming.afterNavigation(displayBefore: nil, displayAfter: nil, shownPath: nil, page: "/contact/") == .drop)
    }

    @Test("a load of the page reveals; an earlier load keeps waiting; a load elsewhere drops")
    func onLoad() {
        #expect(FindingRevealTiming.onLoad(loadedPath: "/contact", headingToPath: "/contact/", page: "/contact/") == .reveal)
        #expect(FindingRevealTiming.onLoad(loadedPath: "/", headingToPath: "/contact/", page: "/contact/") == .wait)
        #expect(FindingRevealTiming.onLoad(loadedPath: "/about/", headingToPath: "/about/", page: "/contact/") == .drop)
        #expect(FindingRevealTiming.onLoad(loadedPath: nil, headingToPath: nil, page: "/contact/") == .drop)
    }
}
