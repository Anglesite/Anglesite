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

@Suite("FindingRepair (#2306)")
struct FindingRepairTests {
    private let email = FindingReveal(kind: .email, excerpt: "jo…om")

    @Test("an ignore-file fix on an environment file is Remove It")
    func ignoreFile() {
        #expect(FindingRepair(fix: .ignoreFile, file: ".env.production", page: nil, reveal: nil)
            == .ignoreFile(path: ".env.production"))
        #expect(FindingRepair(fix: .ignoreFile, file: "../.env", page: nil, reveal: nil) == nil)
        #expect(FindingRepair(fix: .ignoreFile, file: nil, page: nil, reveal: nil) == nil)
    }

    @Test("a mailto-link fix with a page and an email reveal is Make It a Link")
    func linkEmail() {
        #expect(FindingRepair(fix: .mailtoLink, file: "dist/index.html", page: "/", reveal: email)
            == .linkEmail(BlockedFindingTarget(page: "/", reveal: email, makeLink: true)))
        #expect(FindingRepair(fix: .mailtoLink, file: "dist/index.html", page: nil, reveal: email) == nil)
        #expect(FindingRepair(fix: .mailtoLink, file: "dist/index.html", page: "/",
                              reveal: FindingReveal(kind: .phone, excerpt: "•••-••34")) == nil)
    }

    @Test("no fix, or one this build doesn't know, offers no repair")
    func noRepair() {
        #expect(FindingRepair(fix: nil, file: ".env", page: nil, reveal: nil) == nil)
        #expect(FindingRepair(fix: .unsupported, file: ".env", page: nil, reveal: nil) == nil)
    }

    @Test("makeLink holds only for an email")
    func makeLinkOnlyForEmail() {
        #expect(!BlockedFindingTarget(page: "/", reveal: FindingReveal(kind: .ssn, excerpt: "x"), makeLink: true).makeLink)
        #expect(!BlockedFindingTarget(page: "/", reveal: nil, makeLink: true).makeLink)
    }

    @Test("the link script JSON-encodes the excerpt, and its answer decodes")
    func linkScript() {
        #expect(FindingReveal(kind: .email, excerpt: #"a"…"#).linkScript
            == #"JSON.stringify(window.anglesite?._linkFinding?.("a\"…") ?? null)"#)
        #expect(FindingReveal.LinkResult.decode(#"{"linked":true,"blockId":"b2"}"#) == .init(linked: true, blockId: "b2"))
        #expect(FindingReveal.LinkResult.decode(#"{"linked":false,"reason":"not-editable","blockId":null}"#)
            == .init(linked: false, reason: .notEditable, blockId: nil))
        #expect(FindingReveal.LinkResult.decode("null") == nil)
    }

    @Test("a scan fix this build doesn't know decodes as unsupported, not a failed report")
    func tolerantFix() throws {
        let json = #"{"version":1,"ok":false,"failures":[{"category":"exposed-token","message":"m","file":".env","fix":"ignore-file"},{"category":"pii-email","message":"m","fix":"rewrite-it"}],"warnings":[]}"#
        guard case .blocked(let failures, _) = PreDeployCheck.parse(output: json, exitCode: 1) else {
            Issue.record("expected .blocked")
            return
        }
        #expect(failures.map(\.fix) == [.ignoreFile, .unsupported])
    }
}
