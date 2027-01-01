import Foundation

/// An HTML element that Insert adds together with what it needs to help a visitor: a section gets a
/// heading, a dialog gets a button that opens it, and a progress bar gets a label. What may be in what
/// is from the HTML standard (https://html.spec.whatwg.org/multipage/#toc-semantics).
public enum WYSIWYGPageElement: String, CaseIterable, Sendable {
    case article, section, aside, header, footer, hgroup, nav, search
    case figure, details, dialog, progress, meter

    /// The words that a new element starts with, in the owner's language. Each is text for the owner to
    /// change, and the element has a name for a screen reader until then.
    public struct Words: Sendable {
        public var details, open, close, navigation, search, progress, meter: String

        public init(details: String, open: String, close: String, navigation: String, search: String, progress: String, meter: String) {
            self.details = details
            self.open = open
            self.close = close
            self.navigation = navigation
            self.search = search
            self.progress = progress
            self.meter = meter
        }
    }

    /// The new element, with a heading of `headingLevel` where it has one. `id` is for the attributes
    /// that name another element, so it must be new on the page.
    func block(headingLevel: Int, words: Words, id: String) -> WYSIWYGSlashMenuItem.Block {
        typealias Block = WYSIWYGSlashMenuItem.Block
        func element(_ tag: String, _ props: [String: String] = [:], _ children: [Block] = []) -> Block {
            Block(kind: .element, componentName: tag, props: props.mapValues(PropValue.string), children: children)
        }
        func text(_ tag: String, _ words: String? = nil, _ props: [String: String] = [:]) -> Block {
            Block(kind: .text, componentName: tag, props: props.mapValues(PropValue.string), text: words)
        }
        let heading = text("h\(headingLevel)")
        switch self {
        case .article, .section, .aside: return element(rawValue, [:], [heading, text("p")])
        case .header, .footer: return element(rawValue, [:], [text("p")])
        case .hgroup: return element("hgroup", [:], [heading, text("p")])
        case .nav: return element("nav", ["aria-label": words.navigation], [element("ul", [:], [text("li")])])
        case .search:
            return element("search", [:], [
                element("form", ["action": Self.searchPage], [
                    text("label", words.search, ["for": id]),
                    element("input", ["type": "search", "id": id, "name": "q"]),
                    text("button", words.search),
                ]),
            ])
        case .figure: return element("figure", [:], [element("img"), text("figcaption")])
        case .details: return element("details", [:], [text("summary", words.details), text("p")])
        case .dialog:
            // The browser opens and closes it, with no script. One element holds both, so that the button
            // can't stay when the dialog is deleted.
            return element("div", [:], [
                text("button", words.open, ["type": "button", "command": "show-modal", "commandfor": id]),
                element("dialog", ["id": id, "aria-labelledby": "\(id)-title"], [
                    text("h2", words.details, ["id": "\(id)-title"]),
                    text("p"),
                    text("button", words.close, ["type": "button", "command": "close", "commandfor": id]),
                ]),
            ])
        case .progress:
            return element("p", [:], [text("label", words.progress, ["for": id]), element("progress", ["id": id, "value": "50", "max": "100"])])
        case .meter:
            return element("p", [:], [
                text("label", words.meter, ["for": id]), element("meter", ["id": id, "value": "50", "min": "0", "max": "100"]),
            ])
        }
    }

    /// The template's search page, which takes the words from the address.
    static let searchPage = "/search/"
    public static let searchPageSource = "src/pages/search.astro"

    /// The elements that this one can't be inside of, at any depth.
    private var notInside: Set<String> {
        switch self {
        case .article, .section, .aside, .nav, .hgroup: ["address", "dt", "th"]
        case .header, .footer: ["address", "dt", "th", "header", "footer"]
        // It has a heading of its own.
        case .dialog: ["address", "dt", "th"]
        case .search: ["form"]
        case .figure, .details, .progress, .meter: []
        }
    }

    func isAllowed(inside ancestors: [String]) -> Bool {
        notInside.isDisjoint(with: ancestors)
    }
}

extension BlockModel {
    /// What Insert does for an element.
    public enum Addition: Equatable, Sendable {
        /// A new block, which goes where every new block goes.
        case block(WYSIWYGSlashMenuItem.Block)
        /// A change around blocks that are there, and the new block to select.
        case change(Op, selecting: BlockId)
    }

    /// What to do to add `element` with `selected` selected. `nil` where the HTML standard doesn't allow
    /// it, or where it wouldn't help: then the menu item is gray.
    ///
    /// - A figure goes around the selected picture, and a heading group around the selected heading.
    /// - A header goes to the start of the article or the section around the selected block, with its
    ///   heading in it, and a footer goes to its end. Each has one of both. The header and the footer of
    ///   the page itself come from the site's layout, and a second one would confuse a screen reader.
    public func addition(
        of element: WYSIWYGPageElement, selected: BlockId?, words: WYSIWYGPageElement.Words, id: String = BlockModel.newElementID()
    ) -> Addition? {
        switch element {
        case .header, .footer:
            return headerOrFooter(element, selected: selected, words: words)
        case .figure, .hgroup:
            if let selected, let block = blocks[selected], let place = place(of: selected),
               element == .figure ? block.componentName == "img" : Self.headingLevel(of: block.componentName) != nil {
                let around = ancestors(of: place.parentId)
                guard element.isAllowed(inside: around), !around.contains(element.rawValue), takesBlocks(place.parentId) else { return nil }
                var new = element.block(headingLevel: 2, words: words, id: id).newBlock()
                // The caption, or the line under the heading, goes after what is there.
                new.children[0] = NewBlock(block, existing: true)
                return .change(
                    .replaceBlocks(parentId: place.parentId, slot: place.slot, removed: [block], inserted: [new]),
                    selecting: new.children[1].node.id)
            }
        default: break
        }
        let place = placeForNewBlock(after: selected)
        guard element.isAllowed(inside: ancestors(of: place.parentId)) else { return nil }
        return .block(element.block(headingLevel: newHeadingLevel(in: place.parentId), words: words, id: id))
    }

    /// A short id for an element that another one names.
    public static func newElementID() -> String { styleClassPrefix + UUID().uuidString.prefix(6).lowercased() }

    private func headerOrFooter(_ element: WYSIWYGPageElement, selected: BlockId?, words: WYSIWYGPageElement.Words) -> Addition? {
        var id = selected
        while let current = id, blocks[current].map({ !["article", "section", "aside"].contains($0.componentName) }) ?? true {
            id = place(of: current)?.parentId
        }
        guard let id, let part = blocks[id], let slot = part.slots.keys.sorted().first,
              element.isAllowed(inside: ancestors(of: id)) else { return nil }
        let inside = children(of: id, slot: slot)
        guard !inside.contains(where: { blocks[$0]?.componentName == element.rawValue }),
              let next = element == .header ? inside.first : inside.last, let neighbor = blocks[next],
              // The sidecar can't keep bare text as a block of its own.
              !(neighbor.kind == .text && neighbor.componentName.isEmpty) else { return nil }
        var new = element.block(headingLevel: 2, words: words, id: "").newBlock()
        let selecting = new.children[0].node.id
        let stays = NewBlock(neighbor, existing: true)
        let inserted: [NewBlock]
        if element == .footer {
            inserted = [stays, new]
        } else if Self.headingLevel(of: neighbor.componentName) != nil || neighbor.componentName == "hgroup" {
            new.children.insert(stays, at: 0)
            inserted = [new]
        } else {
            inserted = [new, stays]
        }
        return .change(.replaceBlocks(parentId: id, slot: slot, removed: [neighbor], inserted: inserted), selecting: selecting)
    }

    /// The names of `id` and of all that is around it.
    private func ancestors(of id: ParentRef) -> [String] {
        var names: [String] = []
        var next: BlockId? = id
        while let current = next, let block = blocks[current] {
            names.append(block.componentName)
            next = place(of: current)?.parentId
        }
        return names
    }

    /// Nothing can go around a block that the page shows only sometimes (`{open && <p>…</p>}`).
    private func takesBlocks(_ parentId: ParentRef) -> Bool {
        guard let parent = blocks[parentId] else { return true }
        return parent.kind == .fragment || !parent.componentName.isEmpty
    }

    /// The level of a heading that starts a new part of the page in `parentId`: one below the heading of
    /// the article or the section around it. The page's own heading is the first level.
    private func newHeadingLevel(in parentId: ParentRef) -> Int {
        var next: BlockId? = parentId
        while let current = next, let block = blocks[current] {
            if ["article", "section", "aside", "nav"].contains(block.componentName), let level = ownHeadingLevel(of: block) {
                return min(level + 1, 6)
            }
            next = place(of: current)?.parentId
        }
        return 2
    }

    /// The first heading in `block`, also in its header, but not in a section of its own.
    private func ownHeadingLevel(of block: BlockNode) -> Int? {
        for child in block.slots.values.joined().compactMap({ blocks[$0] }) {
            if let level = Self.headingLevel(of: child.componentName) { return level }
            if !["article", "section", "aside", "nav", "dialog"].contains(child.componentName), let level = ownHeadingLevel(of: child) { return level }
        }
        return nil
    }

    private static func headingLevel(of tag: String) -> Int? {
        guard tag.count == 2, tag.first == "h", let level = tag.last?.wholeNumberValue, (1...6).contains(level) else { return nil }
        return level
    }
}
