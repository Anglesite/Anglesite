import AnglesiteCore
import Foundation
import Testing

/// #2831: the one list of blocks behind the `/` menu, the Insert menu and the palette, and the place on
/// the page where a new block goes.
struct WYSIWYGBlockPaletteTests {
    private static let paragraph = WYSIWYGSlashMenuItem(
        id: "p", title: "Paragraph", symbolName: "text.alignleft", block: .init(kind: .text, componentName: "p"))
    private static let image = WYSIWYGSlashMenuItem(
        id: "img", title: "Image", symbolName: "photo", block: .init(kind: .element, componentName: "img"))

    /// The template's own manifest, which each new site gets.
    private static func template() throws -> BlockManifest {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try BlockManifest.load(siteDirectory: root.appendingPathComponent("Resources/Template"))
    }

    private static func entries(_ manifest: BlockManifest) -> [WYSIWYGBlockPaletteEntry] {
        WYSIWYGBlockPalette.entries(text: [paragraph], image: image, manifest: manifest)
    }

    @Test("has every block of the site, the text blocks first and the effects last")
    func listsTheTemplate() throws {
        let manifest = try Self.template()
        let entries = Self.entries(manifest)
        #expect(entries.prefix(2).map(\.id) == ["p", "img"])
        let names = Set(manifest.blocks.map(\.name))
        #expect(names.count >= 27)
        // A badge goes in a line of text, only the template's pages have a note for the owner, and this
        // site has no forms.
        #expect(names.subtracting(entries.map(\.id)) == ["Badge", "Owner Note", "Form"])
        #expect(Set(entries.map(\.id)).count == entries.count)
        let firstEffect = try #require(entries.firstIndex { $0.group == .effect })
        #expect(entries[firstEffect...].allSatisfy { $0.group == .effect })
        #expect(entries.dropFirst(2).allSatisfy { !$0.details.isEmpty && $0.item.block.manifestName == $0.id })
    }

    @Test("a site with no manifest has the text blocks and a picture")
    func noManifest() {
        #expect(Self.entries(.init(blocks: [])).map(\.id) == ["p", "img"])
    }

    @Test("a new block that holds others starts with a place to type", arguments: [
        ("Callout", "Callout(p)"), ("Tabs", "Tabs(Tab(p),Tab(p))"), ("Card Grid", "CardGrid(Card(p),Card(p))"),
        ("Gallery", "Gallery(GalleryImage)"), ("Steps", "Steps(li)"), ("Audio Player", "AudioPlayer"),
        ("Diagram", "MermaidDiagram"), ("Embed", "Embed"),
    ])
    func startingContent(id: String, expected: String) throws {
        func shape(_ block: WYSIWYGSlashMenuItem.Block) -> String {
            block.componentName + (block.children.isEmpty ? "" : "(\(block.children.map(shape).joined(separator: ",")))")
        }
        let entry = try #require(Self.entries(try Self.template()).first { $0.id == id })
        #expect(shape(entry.item.block) == expected)
    }

    @Test("the fields of the template's blocks have good labels, and each is a field of the manifest")
    func fields() throws {
        let manifest = try Self.template()
        let entries = Self.entries(manifest)
        for block in manifest.blocks {
            let props = WYSIWYGBlockPalette.props(of: block.componentName, in: entries)
            #expect(Set(props.map(\.name)).isSubset(of: block.props.map(\.name)), "\(block.name)")
        }
        let variant = try #require(WYSIWYGBlockPalette.props(of: "Callout", in: entries).first)
        #expect(variant.enumOptions == ["note", "tip", "warning", "danger"])
        #expect(variant.defaultValue == "note")
        #expect(WYSIWYGBlockPalette.props(of: "RaisedSign", in: entries).map(\.kind).contains(.themeColor))
        #expect(WYSIWYGBlockPalette.props(of: "Accordion", in: entries).map(\.label) == ["Summary", "Open", "Group"])
        #expect(WYSIWYGBlockPalette.props(of: "Embed", in: entries).map(\.kind) == [.embedAddress, .text, .number, .embedLoading])
        // Also for a block that is on the page of a site with no manifest.
        #expect(WYSIWYGBlockPalette.props(of: "Callout", in: []).count == 2)
        #expect(WYSIWYGBlockPalette.props(of: "Mine", in: entries).isEmpty)
    }

    @Test("a site's own version of a template block shows the fields that it has")
    func changedBlock() {
        func fields(_ names: [String]) -> [String] {
            let manifest = BlockManifest(blocks: [.init(
                path: "src/components/Callout.astro", componentName: "Callout", name: "Callout",
                props: names.map { .init(name: $0, label: $0, kind: .text) })])
            return WYSIWYGBlockPalette.props(of: "Callout", in: Self.entries(manifest)).map(\.label)
        }
        #expect(fields(["title", "tone"]) == ["Title"])
        #expect(fields(["tone"]) == ["tone"])
    }

    @Test("a dropped sound or video file starts its player")
    func mediaPlayers() throws {
        for (kind, name) in [(WYSIWYGMediaFileKind.audio, "Audio Player"), (.video, "Video Player")] {
            let entry = try #require(WYSIWYGBlockPalette.mediaPlayer(for: kind))
            #expect(entry.item.block.manifestName == name)
            #expect(entry.props.contains { $0.fileKind == kind })
        }
        #expect(WYSIWYGBlockPalette.mediaPlayer(for: .image) == nil)
    }

    // MARK: Where it goes

    /// `Name(child child)`, with the name as the id. A `*` marks a block of the manifest.
    private func model(_ outline: String) -> BlockModel {
        var blocks: [String: BlockNode] = [:]
        var stack: [[String]] = [[]]
        var name = ""
        func finish() {
            guard !name.isEmpty else { return }
            let isManifest = name.hasSuffix("*")
            let id = name.replacingOccurrences(of: "*", with: "")
            blocks[id] = BlockNode(
                id: id, kind: isManifest ? .astro : id.hasPrefix("text") ? .text : .element,
                // `if` is a value that is worked out, and `text` is words with no tag.
                componentName: id.hasPrefix("if") || id.hasPrefix("text")
                    ? "" : id.replacingOccurrences(of: "\\d", with: "", options: .regularExpression),
                props: id == "aside" ? ["slot": .string("side")] : [:], slots: [:], sourceSpan: [0, 0], manifestName: isManifest ? id : nil)
            stack[stack.count - 1].append(id)
            name = ""
        }
        for character in outline {
            switch character {
            case " ": finish()
            case "(": finish(); stack.append([])
            case ")": finish(); let children = stack.removeLast(); blocks[stack.last!.last!]!.slots["default"] = children
            default: name.append(character)
            }
        }
        finish()
        return BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: stack[0], blocks: blocks)
    }

    @Test("goes at the end of the page, inside the page's layout", arguments: [
        ("", rootParentID, 0), ("p1 p2", rootParentID, 2), ("BaseLayout(h p)", "BaseLayout", 2),
        ("BaseLayout(h p) style", "BaseLayout", 2), ("html(head body(p1 p2))", "body", 2),
        // A block, or a component next to others, is not the page's layout.
        ("Callout*(p)", rootParentID, 1), ("p1 Hero(p2)", rootParentID, 2), ("Hero", rootParentID, 1),
        ("BaseLayout", "BaseLayout", 0),
    ])
    func atTheEnd(outline: String, parent: String, index: Int) {
        let place = model(outline).placeForNewBlock(after: nil)
        #expect(place.parentId == parent)
        #expect(place.index == index)
    }

    @Test("goes after the selected block, and after a list or a table that it is in", arguments: [
        ("BaseLayout(h p)", "h", "BaseLayout", 1), ("BaseLayout(p1 ul(li1(ul2(li2)) li3) p2)", "li2", "BaseLayout", 2),
        ("table(tbody(tr(td))) p", "td", rootParentID, 1), ("blockquote(p1 p2)", "p1", "blockquote", 1),
        ("Callout*(ul(li))", "li", "Callout", 1), ("BaseLayout(h p)", "BaseLayout", "BaseLayout", 2),
        ("p1 p2", "gone", rootParentID, 2),
        ("BaseLayout(p1 if(img) p2)", "img", "BaseLayout", 2), ("BaseLayout(ul(if(li)) p)", "li", "BaseLayout", 1),
        ("BaseLayout(Steps*(li1 li2) p)", "li1", "BaseLayout", 1), ("My*(tr(td))", "td", rootParentID, 1),
    ])
    func afterTheSelection(outline: String, selected: String, parent: String, index: Int) {
        let place = model(outline).placeForNewBlock(after: selected)
        #expect(place.parentId == parent)
        #expect(place.index == index)
    }

    @Test("goes in the same named slot as the block before it, and at the end of the page in none")
    func namedSlot() {
        let page = model("BaseLayout(p aside)")
        let place = page.placeForNewBlock(after: "aside")
        #expect(place.slotName == "side")
        guard case .replaceBlocks(_, _, _, let inserted) = page.inserting(Self.list, at: place),
              case .insertBlock(_, _, _, _, let content) = page.inserting(Self.paragraph.block, at: place) else {
            Issue.record("unexpected op")
            return
        }
        #expect(inserted.last?.node.props == ["slot": .string("side")])
        #expect(content.props == ["slot": .string("side")])
        #expect(page.placeForNewBlock(after: nil).slotName == nil)
        #expect(page.placeForNewBlock(after: "p").slotName == nil)
    }

    @Test("next to bare text it goes in with the block on the other side, or by itself")
    func besideBareText() {
        let page = model("text1 p text2")
        guard case .replaceBlocks(_, _, let removed, let inserted) =
                page.inserting(Self.list, at: .init(parentId: rootParentID, slot: "main", index: 1)),
              case .insertBlock(_, _, 3, _, let content) =
                page.inserting(Self.list, at: .init(parentId: rootParentID, slot: "main", index: 3)) else {
            Issue.record("unexpected op")
            return
        }
        #expect(removed.map(\.id) == ["p"])
        #expect(inserted.map(\.existing) == [false, true])
        #expect(content.markup == "<ul><li></li></ul>")
    }

    private static let list = WYSIWYGSlashMenuItem.Block(
        kind: .element, componentName: "ul", children: [.init(kind: .text, componentName: "li")])

    @Test("a block with blocks in it goes in together with the one next to it")
    func insertsWithContent() throws {
        for (index, expected) in [(1, ["p1", nil, "p2"]), (0, [nil, "p1", "p2"])] as [(Int, [String?])] {
            let before = model("BaseLayout(p1 p2)")
            let op = before.inserting(Self.list, at: .init(parentId: "BaseLayout", slot: "default", index: index))
            guard case .replaceBlocks(let parent, _, let removed, let inserted) = op else {
                Issue.record("expected replaceBlocks")
                return
            }
            #expect(parent == "BaseLayout")
            #expect(removed.map(\.id) == ["p1"])
            #expect(inserted.map { $0.existing ? $0.node.id : nil } == Array(expected.prefix(2)))
            let new = try #require(inserted.first { !$0.existing })
            #expect(new.node.componentName == "ul")
            #expect(new.children.map(\.node.componentName) == ["li"])
            #expect(new.children[0].node.richText == [])
        }
    }

    @Test("on an empty page a list brings its first item as markup, and a component starts empty")
    func insertsOnEmptyPage() {
        let end = BlockModel.Place(parentId: rootParentID, slot: "main", index: 0)
        let callout = WYSIWYGSlashMenuItem.Block(
            kind: .astro, componentName: "Callout", manifestName: "Callout", children: [Self.paragraph.block])
        for (block, markup) in [(Self.list, "<ul><li></li></ul>"), (callout, nil), (Self.paragraph.block, nil)] as [(WYSIWYGSlashMenuItem.Block, String?)] {
            guard case .insertBlock(_, _, 0, _, let content) = model("").inserting(block, at: end) else {
                Issue.record("expected insertBlock")
                return
            }
            #expect(content.markup == markup)
            let op = Op.insertBlock(parentId: "BaseLayout", slot: "default", index: 1, newId: "new", block: content)
            #expect(model("BaseLayout(p1 p2)").placedId(of: "new", by: op, on: model("BaseLayout(p1)")) == "p2")
            #expect(content.manifestName == block.manifestName)
            #expect(content.componentName == block.componentName)
        }
    }
}
