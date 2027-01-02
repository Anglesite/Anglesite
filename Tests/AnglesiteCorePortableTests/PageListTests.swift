import Foundation
import Testing
@testable import AnglesiteCore

/// Which addresses are pages of the old website (#1615).
@Suite("The pages of an old website")
struct PageListTests {
    private let home = URL(string: "https://www.old.example/")!

    private func list(_ links: [String], from source: PageList.Source = .link, base: String? = nil) -> PageList {
        var list = PageList(home: home)
        list.add(links, from: source, base: base.flatMap(URL.init(string:)))
        return list
    }

    @Test("One page has one address")
    func samePage() {
        let links = [
            "/about", "about/", "http://old.example/about#team", "https://WWW.old.example/about?utm_source=x&fbclid=1", "/", "/index.html", "", " ", "#top",
            "/b?y=2&x=1", "/b?x=1&y=2", "/caf%c3%a9", "/café",
        ]
        #expect(list(links).pages == [
            "https://www.old.example/", "https://www.old.example/about", "https://www.old.example/b?y=2&x=1", "https://www.old.example/caf%c3%a9",
        ])
    }

    @Test("A link starts from its page")
    func relative() {
        #expect(list(["two", "../c"], base: "https://old.example/a/one").pages.dropFirst() == ["https://www.old.example/a/two", "https://www.old.example/c"])
    }

    @Test("Other websites and addresses that aren't for a browser", arguments: [
        "https://other.example/a", "https://old.example.com/", "https://blog.old.example/", "https://old.example:8443/", "mailto:me@old.example",
        "javascript:void(0)", "https://me@old.example/", "tel:+1", "ftp://old.example/a",
    ])
    func otherSites(link: String) {
        let list = list([link])
        #expect(list.pages.count == 1 && list.leftOut.isEmpty)
    }

    @Test("Links that don't lead to content are named", arguments: [
        ("/wp-admin/edit.php", PageList.Reason.notContent), ("/cart/", .notContent), ("/blog/feed/", .notContent), ("/files/menu.PDF", .notAPage),
        ("/calendar/2031-04/", .neverEnding), ("/2024/05/", .neverEnding), ("/events/2031/4/12", .neverEnding), ("/shop?orderby=price", .neverEnding),
        ("/?s=pots", .neverEnding), ("/post?replytocom=5", .neverEnding), ("/a/b/a/b/a/b", .neverEnding),
    ])
    func leftOut(link: String, reason: PageList.Reason) {
        #expect(list([link]).leftOut[reason]?.examples == ["https://www.old.example\(link)"])
        // The owner's own site map says that it is a page.
        #expect(list([link], from: .list).pages.count == 2)
    }

    @Test("Posts and pages with a date or a number stay", arguments: [
        "/2024/05/my-post", "/2024/05/12/my-post/", "/?p=12", "/?page_id=3", "/history/1995", "/page/2", "/v1.2", "/team/j.smith", "/register",
    ])
    func stay(link: String) {
        #expect(list([link]).pages.count == 2)
    }

    @Test("A page with too many versions of itself, and a site with too many pages")
    func limits() {
        let versions = list((0..<150).map { "/p?color=\($0)" })
        #expect(versions.pages.count == 1 + PageList.maximumQueries)
        #expect(versions.leftOut[.neverEnding]?.count == 50)
        let large = list((0..<5_010).map { "/p\($0)" }, from: .list)
        #expect(large.pages.count == PageList.maximumPages)
        #expect(large.leftOut[.tooMany]?.count == 11)
    }

    @Test("A page that leads to another one is opened a single time")
    func redirects() {
        var list = list(["/old", "/new", "/older", "/away", "/fresh"])
        func open(_ address: String) -> Bool { list.open(landingOn: URL(string: "https://www.old.example\(address)")!) }
        #expect(open("/"))
        #expect(open("/new/"))    // /old leads to a page that waits.
        #expect(!open("/new"))    // /older leads to one that is open.
        let isPage = list.open(landingOn: URL(string: "https://other.example/")!)
        #expect(!isPage)
        #expect(open("/moved"))   // And /fresh to one that no link leads to.
        #expect(list.next == nil)
        #expect(list.pages == ["https://www.old.example/", "https://www.old.example/new/", "https://www.old.example/moved"])
        #expect(list.leftOut.mapValues(\.count) == [.otherSite: 1])
        list.add(["/old", "/older", "/moved", "/away"], from: .link)
        #expect(list.next == nil)
    }

    @Test("A page that leads to a sign-in or a search isn't one, unless the site map has it")
    func signIn() {
        var list = list(["/members/a", "/members/b", "/found", "/mapped"])
        list.add(["/search"], from: .list)
        func open(_ address: String) -> Bool { list.open(landingOn: URL(string: "https://www.old.example\(address)")!) }
        #expect(open("/"))
        #expect(!open("/login?next=/a"))
        #expect(!open("/login?next=/b"))
        #expect(!open("/?s=x"))
        #expect(open("/search"))
        #expect(list.leftOut.mapValues(\.count) == [.notContent: 2, .neverEnding: 1])
    }

    @Test("The number of a visit isn't a part of the address")
    func sessions() {
        let links = ["/a?PHPSESSID=1", "/a?sid=2&PHPSESSID=3", "/a", "/b.jsp;jsessionid=AB12?x=1", "/b.jsp;JSESSIONID=CD34?x=1"]
        #expect(list(links).pages.dropFirst() == ["https://www.old.example/a", "https://www.old.example/b.jsp?x=1"])
    }

    @Test("A page that doesn't answer gets another try after the others")
    func tries() {
        var list = list(["/a", "/b"])
        list.open(landingOn: home)
        list.postponeNext(siteAnswers: false)
        #expect(list.next?.path == "/b")
        list.postponeNext(siteAnswers: false)
        list.postponeNext(siteAnswers: false)   // /a, when nothing answers.
        #expect(list.waitingCount == 2 && list.leftOut.isEmpty)
        list.postponeNext(siteAnswers: true)    // /b, when others do.
        #expect(list.leftOut[.noAnswer]?.examples == ["https://www.old.example/b"])
        list.postponeNext(siteAnswers: false)   // /a for the third time.
        #expect(list.next == nil)
    }

    @Test("It is the same after it was saved")
    func saved() throws {
        var list = list(["/a", "/b", "/?s=x"])
        list.open(landingOn: home)
        #expect(try JSONDecoder().decode(PageList.self, from: JSONEncoder().encode(list)) == list)
    }
}
