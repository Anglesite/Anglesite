// Insert ▸ Article, Section, Dialog and the other elements that hold blocks (#2831): what each one
// starts with, and where the HTML standard allows it.
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Elements of the Insert menu (#2831)")
struct WYSIWYGPageElementTests {
    private let words = WYSIWYGPageElement.Words(
        details: "Details", open: "Open", close: "Close", navigation: "Related pages", search: "Search", progress: "Progress", meter: "Level")

    /// A page in short: `main(h1,section(h2,p))`. Each block's id is its tag and its place among those
    /// with the same tag, such as `p1`.
    private func model(_ outline: String) -> BlockModel {
        var blocks: [BlockId: BlockNode] = [:]
        var counts: [String: Int] = [:]
        var rest = Substring(outline)
        let texts: Set = ["p", "h1", "h2", "h3", "h6", "li", "dt", "dd", "th", "td", "summary", "label", "figcaption", "button"]
        func list() -> [BlockId] {
            var ids: [BlockId] = []
            while let first = rest.first, first != ")" {
                if first == "," { rest.removeFirst() }
                let tag = String(rest.prefix { $0 != "," && $0 != "(" && $0 != ")" })
                rest.removeFirst(tag.count)
                counts[tag, default: 0] += 1
                let id = "\(tag)#\(counts[tag]!)"
                var children: [BlockId] = []
                if rest.first == "(" {
                    rest.removeFirst()
                    children = list()
                    rest.removeFirst()
                }
                blocks[id] = BlockNode(
                    id: id, kind: children.isEmpty && texts.contains(tag) ? .text : .element, componentName: tag == "{}" ? "" : tag, props: [:],
                    slots: children.isEmpty ? [:] : ["default": children], sourceSpan: [0, 0])
                ids.append(id)
            }
            return ids
        }
        let roots = list()
        return BlockModel(path: "src/pages/index.astro", version: "v", rootIds: roots, blocks: blocks)
    }

    private func outline(_ block: WYSIWYGSlashMenuItem.Block) -> String {
        block.componentName + (block.text.map { "'\($0)'" } ?? "") + (block.children.isEmpty ? "" : "(\(block.children.map(outline).joined(separator: ",")))")
    }

    private func outline(_ new: NewBlock) -> String {
        if new.existing { return "=\(new.node.id)" }
        return new.node.componentName + (new.children.isEmpty ? "" : "(\(new.children.map(outline).joined(separator: ",")))")
    }

    private func added(_ element: WYSIWYGPageElement, to page: String, at selected: BlockId?) -> String? {
        switch model(page).addition(of: element, selected: selected, words: words, id: "ang-1") {
        case nil: return nil
        case .block(let block): return outline(block)
        case .change(.replaceBlocks(let parent, _, let removed, let inserted), let selecting):
            func name(of id: BlockId, in new: [NewBlock]) -> String? {
                new.lazy.compactMap { $0.node.id == id ? $0.node.componentName : name(of: id, in: $0.children) }.first
            }
            return "\(parent): \(removed.map(\.id).joined(separator: ",")) > \(inserted.map(outline).joined(separator: ",")) [\(name(of: selecting, in: inserted) ?? "?")]"
        case .change: return "?"
        }
    }

    @Test("Each element starts with what it needs", arguments: [
        (WYSIWYGPageElement.article, "article(h2,p)"), (.section, "section(h2,p)"), (.aside, "aside(h2,p)"), (.hgroup, "hgroup(h2,p)"),
        (.nav, "nav(ul(li))"), (.search, "search(form(label'Search',input,button'Search'))"), (.figure, "figure(img,figcaption)"),
        (.details, "details(summary'Details',p)"), (.dialog, "div(button'Open',dialog(h2'Details',p,button'Close'))"),
        (.progress, "p(label'Progress',progress)"), (.meter, "p(label'Level',meter)"),
    ])
    func starts(element: WYSIWYGPageElement, expected: String) {
        #expect(added(element, to: "main(h1,p)", at: "p#1") == expected)
        #expect(added(element, to: "main(h1,p)", at: nil) == expected)
    }

    @Test("The heading of a new part is one level below the heading around it")
    func headingLevels() {
        #expect(added(.section, to: "main(h1,section(h2,p))", at: "p#1") == "section(h3,p)")
        #expect(added(.article, to: "section(header(hgroup(h3,p)),div(p))", at: "p#2") == "article(h4,p)")
        #expect(added(.section, to: "section(h6,p)", at: "p#1") == "section(h6,p)")
        // A heading of another part doesn't count, nor does a section that has none yet.
        #expect(added(.hgroup, to: "section(article(h3,p),p)", at: "p#2") == "hgroup(h2,p)")
        #expect(added(.section, to: "section(h2,p)", at: "section#1") == "section(h2,p)")
    }

    @Test("A figure goes around the selected picture, and a heading group around the selected heading")
    func wraps() {
        #expect(added(.figure, to: "main(p,img)", at: "img#1") == "main#1: img#1 > figure(=img#1,figcaption) [figcaption]")
        #expect(added(.hgroup, to: "section(h3,p)", at: "h3#1") == "section#1: h3#1 > hgroup(=h3#1,p) [p]")
        #expect(added(.figure, to: "figure(img,figcaption)", at: "img#1") == nil)
        #expect(added(.hgroup, to: "hgroup(h2,p)", at: "h2#1") == nil)
        #expect(added(.figure, to: "{}(img)", at: "img#1") == nil)
    }

    @Test("A header takes the heading of its section, and a footer goes to the end")
    func headerAndFooter() {
        #expect(added(.header, to: "article(h2,p,p)", at: "p#2") == "article#1: h2#1 > header(=h2#1,p) [p]")
        #expect(added(.header, to: "article(hgroup(h2,p),p)", at: "article#1") == "article#1: hgroup#1 > header(=hgroup#1,p) [p]")
        #expect(added(.header, to: "section(p)", at: "p#1") == "section#1: p#1 > header(p),=p#1 [p]")
        #expect(added(.footer, to: "article(h2,p,ul(li))", at: "li#1") == "article#1: ul#1 > =ul#1,footer(p) [p]")
    }

    @Test("A page has one main header, and a section has one header")
    func noSecondHeader() {
        for element in [WYSIWYGPageElement.header, .footer] {
            #expect(added(element, to: "main(h1,p)", at: "p#1") == nil)
            #expect(added(element, to: "main(h1,section(h2,p))", at: nil) == nil)
            #expect(added(element, to: "section(header(h2,p),p,footer(p))", at: "p#2") == nil)
            #expect(added(element, to: "header(section(h2,p))", at: "p#1") == nil)
        }
    }

    @Test("What the HTML standard doesn't allow is not offered")
    func contentModel() {
        for element in [WYSIWYGPageElement.article, .section, .aside, .nav, .hgroup, .dialog] {
            #expect(added(element, to: "address(div(p))", at: "p#1") == nil)
            #expect(added(element, to: "blockquote(p)", at: "p#1") != nil)
        }
        #expect(added(.search, to: "form(p)", at: "p#1") == nil)
        #expect(added(.details, to: "address(p)", at: "p#1") != nil)
    }

    @Test("A new block goes after a paragraph with a label, a heading group or a caption, not in it", arguments: [
        ("p(label,progress)", "label#1"), ("p(label,progress)", "progress#1"), ("hgroup(h2,p)", "p#1"), ("figure(img,figcaption)", "figcaption#1"),
        ("details(summary,p)", "details#1"),
    ])
    func placeAfterText(page: String, selected: String) {
        let place = model("main(\(page),p)").placeForNewBlock(after: selected)
        #expect(place.parentId == "main#1" && place.index == 1)
    }

    @Test("The button and the dialog name each other, and the heading names the dialog")
    func dialogIDs() throws {
        guard case .block(let block)? = model("p").addition(of: .dialog, selected: nil, words: words, id: "ang-1") else { return #expect(Bool(false)) }
        #expect(block.content().markup == """
            <div><button command="show-modal" commandfor="ang-1" type="button">Open</button>\
            <dialog aria-labelledby="ang-1-title" id="ang-1"><h2 id="ang-1-title">Details</h2><p></p>\
            <button command="close" commandfor="ang-1" type="button">Close</button></dialog></div>
            """)
        let sent = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(block.children[0])) as? [String: Any])
        #expect((sent["richText"] as? [[String: Any]])?.first?["text"] as? String == "Open")
        #expect(block.newBlock().children[0].node.richText == [.init(kind: .text, text: "Open")])
    }

    @Test("The words are text in the page's file, and not code")
    func escapesWords() {
        var words = words
        words.meter = "a < b & {c}"
        guard case .block(let block)? = model("p").addition(of: .meter, selected: nil, words: words, id: "x\"{y}") else { return #expect(Bool(false)) }
        #expect(block.content().markup == """
            <p><label for="x&quot;&#123;y&#125;">a &lt; b &amp; &#123;c&#125;</label>\
            <meter id="x&quot;&#123;y&#125;" max="100" min="0" value="50"></meter></p>
            """)
    }

    @Test func newIDsDiffer() {
        #expect(Set((0..<50).map { _ in BlockModel.newElementID() }).count == 50)
    }
}
