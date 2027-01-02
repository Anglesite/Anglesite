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

    private func outline(_ items: String, leavingOut: [SwitchedOffPage] = [], menu: ImportedMenu? = nil, copies: Int = 1) async throws -> ImportOutline {
        let export = try WXRParser.parse(Data("""
        <rss xmlns:content="c" xmlns:wp="w"><channel><title>Pots</title><link>https://old.example</link>\(items)</channel></rss>
        """.utf8))
        let exports = Array(repeating: export, count: copies)
        let (items, problems) = await WXRRung.items(from: exports, leavingOut: Set(leavingOut.map(\.id)), convert: Converter())
        return ImportOutline(
            exports: exports, content: ResolvedContent(items: items, homepage: nil, skippedURLs: [], problems: problems), menu: menu,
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
                + item("Settings", type: "wp_global_styles") + item("Block", type: "elementor_library", link: "https://old.example/?e=block")
                // A picture can have the address of a post, and comes first.
                + item("Kiln", type: "attachment", status: "inherit") + item("Order 7", type: "shop_order", status: "wc-completed", text: "")
                + item("Ana Example", type: "feedback") + item("Ana", type: "team", link: "https://old.example/?post_type=team&amp;p=3", text: "")
                + item("Plate", type: "product", status: "draft") + item("Offer", type: "e-landing-page")
                + item("", type: "testimonial", link: "https://old.example/said/1") + item("", type: "slide", link: "https://old.example/slide/1", text: ""),
            leavingOut: [SwitchedOffPage(id: "old.example/prices", title: "Prices")], copies: copies)
        #expect(outline.plan.counts == ["blog": 2, "pages": 2] && outline.plan.imageCount == 1 && outline.fileCount == 1)
        #expect(outline.passwordDrafts == ["Secret"] && !outline.isEmpty)
        #expect(outline.left == [
            .init(reason: .switchedOff, count: 1, names: ["Prices"]),
            .init(reason: .password, count: 1, names: ["Family"]),
            .init(reason: .notPublished, count: 1, names: ["Later"]),
            .init(reason: .emptyPages, count: 1, names: ["Empty"]),
            .init(reason: .products, count: 2, names: ["Cup", "Plate"]),
            .init(reason: .orders, count: 1),
            .init(reason: .events, count: 1, names: ["Fair"]),
            .init(reason: .otherContent, count: 4, names: ["Mug wall", "Ana", "Offer", "https://old.example/said/1"]),
            .init(reason: .forms, count: 1, names: ["Write"]),
            .init(reason: .messages, count: 1),
            .init(reason: .comments, count: 2),
        ])
    }

    @Test("Files of other kinds, links of the menu, and comments on a post with a password")
    func more() async throws {
        let menu = ImportedMenu(siteURL: "https://old.example", links: [
            .init(label: "About", url: "/about"), .init(label: "Blog", url: "/blog"), .init(label: "Cups", url: "/product-category/cups"),
        ])
        let outline = try await outline(
            item("About", text: "[Film](https://old.example/u/tour.mp4) ![A](https://old.example/a.jpg)")
                + item("Kiln", type: "post", text: "![A](https://old.example/a.jpg)", password: "x", more: comment("1")),
            menu: menu)
        #expect(outline.hasMenu && outline.fileCount == 0)
        #expect(outline.left == [
            .init(reason: .comments, count: 1), .init(reason: .files, count: 1, names: ["tour.mp4"]), .init(reason: .menuLinks, count: 1, names: ["Cups"]),
        ])
    }

    @Test("The forms of the usual plugins", arguments: [
        #"[contact-form-7 id="4"]"#, #"[gravityform id="1"]"#, "[wpforms id=2]", "[et_pb_contact_form title='x']", "[forminator_form id=3]",
        "<!-- wp:jetpack/contact-form -->", "<!-- wp:kadence/advanced-form {} /-->", "<!-- wp:fluentfom/guten-block /-->", "<form action='/x'>",
    ])
    func forms(text: String) async throws {
        #expect(try await outline(item("Write", text: text)).left.map(\.reason) == [.forms])
        #expect(try await outline(item("Write", text: "[information] Words about a [gallery]")).left.isEmpty)
    }

    @Test("A Squarespace file says what it never has")
    func squarespace() async throws {
        #expect(try await outline(item("About", text: "![A](https://images.squarespace-cdn.com/a.jpg)")).left.map(\.reason) == [.notInSquarespaceFile])
    }

    @Test("A block that is on more than one page is in each of them")
    func sharedBlocks() {
        let blocks = ["12": "<p>Open daily.</p><!-- wp:block {\"ref\":13} /-->", "13": "<p>Call us.</p>", "14": "<!-- wp:block {\"ref\":14} /-->x"]
        #expect(WXRRung.withSharedBlocks("<p>A</p><!-- wp:block {\"ref\":12} /--><p>B</p>", blocks: blocks).html == "<p>A</p><p>Open daily.</p><p>Call us.</p><p>B</p>")
        #expect(WXRRung.withSharedBlocks("<!-- wp:block {\"ref\":14} /-->", blocks: blocks).html.hasSuffix("xxx"))
        #expect(WXRRung.withSharedBlocks("<!-- wp:block {\"ref\":99} /-->", blocks: blocks) == ("", true))
    }

    @Test("A block and a picture can be in another file, and a missing block is named")
    func moreFiles() async throws {
        func export(_ items: String) throws -> (channel: WXRChannel, entries: [WXREntry]) {
            try WXRParser.parse(Data("""
            <rss xmlns:content="c" xmlns:wp="w"><channel><title>Pots</title><link>https://old.example</link>\(items)</channel></rss>
            """.utf8))
        }
        func block(_ id: Int) -> String { "<!-- wp:block {\"ref\":\(id)} /-->" }
        let pages = item("Hours", text: "A \(block(12))") + item("Visit", text: "B \(block(13))") + item("Gone", text: "C \(block(99))")
            + item("Cups", text: "[gallery ids=\"20\"]")
        let parts = item("Open", type: "wp_block", text: "Open daily.", more: "<wp:post_id>12</wp:post_id>")
            + item("Off", type: "wp_block", status: "draft", text: "Not yet.", more: "<wp:post_id>13</wp:post_id>")
            + item("Cup", type: "attachment", status: "inherit", more: "<wp:post_id>20</wp:post_id><wp:attachment_url>https://old.example/cup.jpg</wp:attachment_url>")
        let exports = try [export(pages), export(parts)]
        let (items, problems) = await WXRRung.items(from: exports, convert: Converter())
        #expect(items.map { $0.markdown.trimmingCharacters(in: .whitespacesAndNewlines) }.prefix(3) == ["A Open daily.", "B", "C"])
        #expect(items.last?.images.count == 1)
        #expect(problems.map(\.kind) == [.partMissing])
        let outline = ImportOutline(
            exports: exports, content: ResolvedContent(items: items, homepage: nil, skippedURLs: [], problems: problems), menu: nil, now: Self.now)
        #expect(outline.left == [.init(reason: .missingParts, count: 1, names: ["Gone"])])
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
}
