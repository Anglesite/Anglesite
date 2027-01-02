import AnglesiteCore
import Foundation
import Testing
@testable import AnglesiteAppCore

@Suite("The summary before an import (#1615)")
struct ImportOutlineCopyTests {
    private func outline(_ items: [ImportItem] = [], menu: ImportedMenu? = nil) -> ImportOutline {
        ImportOutline(
            exports: [], content: ResolvedContent(items: items, homepage: nil, skippedURLs: [], problems: []), menu: menu,
            now: Date(timeIntervalSince1970: 0))
    }

    @Test("what comes")
    func comes() {
        var post = ImportItem(sourceURL: "https://old.example/a", title: "Kiln", markdown: "Words.", rung: .wxr, hint: .wpPost)
        post.files = ["https://old.example/menu.pdf"]
        var secret = post
        secret.sourceURL = "https://old.example/b"
        secret.title = "Secret\u{202E}"
        secret.hadPassword = true
        var outline = outline([post, secret], menu: ImportedMenu(siteURL: "https://old.example", links: [.init(label: "Kiln", url: "/a")]))
        #expect(ImportOutlineCopy.comes(outline) == [
            "2 posts", "1 file, such as PDFs", "Your menu", "As drafts, because they have a password: Secret. Their pictures and files stay on your old website.",
        ])
        outline.switchedOffPagesUnknown = true
        #expect(ImportOutlineCopy.comes(outline).count == 5)
    }

    @Test("what stays, with a few of the names")
    func stays() {
        var outline = outline()
        outline.left = [
            .init(reason: .products, count: 8, names: ["A", "B", "C", "D", "E", "F", "G", "H"]), .init(reason: .comments, count: 2),
        ]
        let rows = ImportOutlineCopy.stays(outline)
        #expect(rows.map(\.title) == ["8 products", "2 comments"])
        #expect(rows[0].text == "Anglesite doesn't import them yet. Copy what you need.\nA, B, C, D, E, and 3 more")
        #expect(!rows[1].text.contains("\n"))
    }

    @Test("each reason has its words")
    func reasons() {
        var outline = outline()
        outline.left = ImportOutline.Reason.allCases.map { .init(reason: $0, count: 1) }
        let rows = ImportOutlineCopy.stays(outline)
        #expect(rows.count == ImportOutline.Reason.allCases.count && rows.allSatisfy { !$0.title.isEmpty && !$0.text.isEmpty })
    }
}
