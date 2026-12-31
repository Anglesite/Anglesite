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

    @Test("a phone number can be allowed, with or without a place on the page")
    func allowPhone() throws {
        let phone = FindingReveal(kind: .phone, excerpt: "•••-•••-••42")
        #expect(FindingRepair(fix: .allowPhone, file: "dist/index.html", page: "/", reveal: phone)
            == .allowPhone(excerpt: "•••-•••-••42"))
        #expect(FindingRepair(fix: .allowPhone, file: "dist/rss.xml", page: nil, reveal: nil) == .allowPhone(excerpt: nil))
        let fix = try JSONDecoder().decode([PreDeployCheck.Fix].self, from: Data(#"["allow-phone"]"#.utf8))
        #expect(fix == [.allowPhone])
    }

    @Test("a snapshot-backup fix is the current-files-only button (#2350)")
    func snapshotBackup() {
        #expect(FindingRepair(fix: .snapshotBackup, file: ".env", page: nil, reveal: nil) == .snapshotBackup)
        let failure = SourcePublishGate.historyFailure(path: ".env.local")
        #expect(FindingRepair(fix: failure.fix, file: failure.file, page: nil, reveal: nil) == .snapshotBackup)
    }

    @Test("a typeset-source fix on a Markdown file under src/ is Fix Punctuation (#2557)")
    func typesetSource() {
        #expect(FindingRepair(fix: .typesetSource, file: "src/content/blog/hello.md", page: nil, reveal: nil)
            == .typesetSource(path: "src/content/blog/hello.md"))
        #expect(FindingRepair(fix: .typesetSource, file: "./src/pages/about.mdx", page: nil, reveal: nil)
            == .typesetSource(path: "src/pages/about.mdx"))
        for bad in ["src/../README.md", "README.md", "src/lib/rsl.ts", "/src/a.md", nil] as [String?] {
            #expect(FindingRepair(fix: .typesetSource, file: bad, page: nil, reveal: nil) == nil, "\(bad ?? "nil")")
        }
    }

    @Test("an advisory's typeset-source fix and category decode from the scan's report (#2557)")
    func typesetSourceDecodes() throws {
        let json = #"{"version":1,"ok":true,"failures":[],"warnings":[{"severity":"warning","category":"typography-source","message":"m","file":"src/content/blog/a.md","location":{"line":4,"column":10,"excerpt":"\" → “"},"fix":"typeset-source"}]}"#
        guard case .passed(let warnings) = PreDeployCheck.parse(output: json, exitCode: 0) else {
            Issue.record("expected .passed")
            return
        }
        #expect(warnings.map(\.category) == [.typographySource])
        #expect(warnings.map(\.fix) == [.typesetSource])
        #expect(warnings.first?.location == .init(line: 4, column: 10, excerpt: "\" → “"))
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
