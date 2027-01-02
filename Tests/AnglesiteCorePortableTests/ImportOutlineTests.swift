import Foundation
import Testing
@testable import AnglesiteCore

/// What the owner reads before an import makes the new site (#1615). All websites here are invented.
@Suite("What comes and what stays behind")
struct ImportOutlineTests {
    private struct Converter: ImportHTMLConverter {
        func convert(html: String) async -> (markdown: String, images: [String]) {
            (html, html.matches(of: #/https:\S+\.jpg/#).map { String($0.output) })
        }
    }

    private static let now = Date(timeIntervalSince1970: 0)

    private func outline(_ items: String, leavingOut: [SwitchedOffPage] = [], copies: Int = 1) async throws -> ImportOutline {
        let export = try WXRParser.parse(Data("""
        <rss xmlns:content="c" xmlns:wp="w"><channel><title>Pots</title><link>https://old.example</link>\(items)</channel></rss>
        """.utf8))
        let exports = Array(repeating: export, count: copies)
        let (items, problems) = await WXRRung.items(from: exports, leavingOut: Set(leavingOut.map(\.id)), convert: Converter())
        return ImportOutline(
            exports: exports, content: ResolvedContent(items: items, homepage: nil, skippedURLs: [], problems: problems), hasMenu: false,
            leavingOut: leavingOut, now: Self.now)
    }

    private func item(
        _ title: String, type: String = "page", status: String = "publish", link: String? = nil, text: String = "Words.", password: String = "", more: String = ""
    ) -> String {
        """
        <item><title>\(title)</title><link>\(link ?? "https://old.example/\(title.lowercased())")</link><wp:post_type>\(type)</wp:post_type>\
        <wp:status>\(status)</wp:status><wp:post_password>\(password)</wp:post_password><content:encoded><![CDATA[\(text)]]></content:encoded>\(more)</item>
        """
    }

    private func comment(_ approved: String, type: String = "") -> String {
        "<wp:comment><wp:comment_approved>\(approved)</wp:comment_approved><wp:comment_type>\(type)</wp:comment_type></wp:comment>"
    }

    @Test("An export file, also when two files have the same items", arguments: [1, 2])
    func exportFile(copies: Int) async throws {
        let outline = try await outline(
            item("About", text: "![A](https://old.example/a.jpg) ![A](https://old.example/a.jpg)")
                + item("Write", text: #"[contact-form-7 id="4"] ![A](https://old.example/a.jpg) [Menu](/menu.pdf)"#)
                + item("Kiln", type: "post", more: comment("1") + comment("1", type: "comment") + comment("0") + comment("1", type: "pingback"))
                + item("Secret", type: "post", password: "x") + item("Family", password: "x")
                + item("Later", type: "post", status: "future") + item("Old", status: "trash") + item("Empty", text: "")
                + item("Prices") + item("Cup", type: "product") + item("Fair", type: "tribe_events") + item("Mug wall", type: "portfolio", link: "https://old.example/work/mug")
                + item("Settings", type: "wp_global_styles") + item("Block", type: "elementor_library", link: "https://old.example/?e=block"),
            leavingOut: [SwitchedOffPage(id: "old.example/prices", title: "Prices")], copies: copies)
        #expect(outline.plan.counts == ["blog": 2, "pages": 2] && outline.plan.imageCount == 1 && outline.fileCount == 1)
        #expect(outline.passwordDrafts == ["Secret"] && !outline.isEmpty)
        #expect(outline.left == [
            .init(reason: .switchedOff, count: 1, names: ["Prices"]),
            .init(reason: .password, count: 1, names: ["Family"]),
            .init(reason: .notPublished, count: 1, names: ["Later"]),
            .init(reason: .noText, count: 1, names: ["Empty"]),
            .init(reason: .products, count: 1, names: ["Cup"]),
            .init(reason: .events, count: 1, names: ["Fair"]),
            .init(reason: .otherContent, count: 1, names: ["Mug wall"]),
            .init(reason: .forms, count: 1, names: ["Write"]),
            .init(reason: .comments, count: 2),
        ])
    }

    @Test("A file without a published page brings nothing")
    func nothing() async throws {
        #expect(try await outline(item("Later", status: "draft")).isEmpty)
    }

    @Test("A copied website")
    func copy() {
        func page(_ path: String, kind: PageCapture.Kind? = nil, forms: [CapturedForm] = []) -> PageCapture {
            PageCapture(extraction: ExtractionRecord(title: path, markdown: "Words."), address: "https://old.example" + path, kind: kind, forms: forms)
        }
        var list = PageList(home: URL(string: "https://old.example/")!)
        list.add(["/", "/journal", "/locked", "/cart", "/more"], from: .link, base: list.home)
        for _ in ["/", "/journal"] { _ = list.next.map { list.open(landingOn: $0) } }
        list.leaveNext(for: .locked)
        let copy = CopiedSite(
            url: list.home,
            pages: [page("/", forms: [CapturedForm(title: nil, fields: [.init(label: "Name", type: "text")])]), page("/journal", kind: .list)])
        let outline = ImportOutline(copy: copy, list: list, content: copy.content(), now: Self.now)
        #expect(outline.plan.counts == ["pages": 1] && !outline.hasMenu)
        #expect(outline.left == [
            .init(reason: .locked, count: 1, names: ["https://old.example/locked"]),
            .init(reason: .notCopiedYet, count: 1),
            .init(reason: .partOfTheProgram, count: 1, names: ["https://old.example/cart"]),
            .init(reason: .forms, count: 1, names: ["https://old.example/"]),
            .init(reason: .lists, count: 1, names: ["https://old.example/journal"]),
        ])
    }

    @Test("The colors of an old website for a theme")
    func colors() {
        #expect(SiteLook(background: "#fffaf0", accent: "#aa3300").themeColors == ThemeColors(main: "#aa3300", paper: "#fffaf0"))
        #expect(SiteLook(background: "#101010").themeColors == ThemeColors(night: "#101010"))
        #expect(SiteLook().themeColors.isEmpty)
    }
}
