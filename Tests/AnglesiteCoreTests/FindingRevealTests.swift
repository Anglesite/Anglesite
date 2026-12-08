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
