import Foundation

/// One block that the owner can add with `/` in a page's text (#2831). The app builds the list, in
/// the owner's language; the engine (`JS/wysiwyg-engine/src/slash-menu.ts`) narrows it while the
/// owner types and says which items to show.
public struct WYSIWYGSlashMenuItem: Encodable, Equatable, Identifiable, Sendable {
    /// The new block, as the engine's `BlockSpec`: a `BlockNode` with no id yet.
    public struct Block: Encodable, Equatable, Sendable {
        public var kind: BlockKind
        public var componentName: String
        public var manifestName: String?
        /// What the new block says from the start, such as which form it shows.
        public var props: [String: PropValue]
        /// New blocks inside this one, such as the first item of a list. The first one with nothing
        /// inside it gets the text and the caret.
        public var children: [Block]
        /// The words that a new text starts with. The first one with nothing inside it has them selected,
        /// so that typing takes their place.
        public var text: String?
        /// A formula that a new text has in place of words: the whole `<math>` element.
        public var math: String?

        public init(
            kind: BlockKind, componentName: String, manifestName: String? = nil, props: [String: PropValue] = [:],
            children: [Block] = [], text: String? = nil, math: String? = nil
        ) {
            self.kind = kind
            self.componentName = componentName
            self.manifestName = manifestName
            self.props = props
            self.children = children
            self.text = text
            self.math = math
        }

        var runs: [RichTextRun] {
            if let math { return [RichTextRun(kind: .math, text: RichTextRun.formulaText, value: math)] }
            return text.map { [RichTextRun(kind: .text, text: $0)] } ?? []
        }

        private enum CodingKeys: String, CodingKey {
            case kind, componentName, manifestName, children, props, slots, sourceSpan, richText
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(kind, forKey: .kind)
            try container.encode(componentName, forKey: .componentName)
            try container.encodeIfPresent(manifestName, forKey: .manifestName)
            if !children.isEmpty { try container.encode(children, forKey: .children) }
            try container.encode(props, forKey: .props)
            try container.encode([String: String](), forKey: .slots)
            try container.encode([0, 0], forKey: .sourceSpan)
            if text != nil || math != nil { try container.encode(runs, forKey: .richText) }
        }
    }

    public var id: String
    public var title: String
    /// Other words that find it.
    public var keywords: [String]
    /// The SF Symbol beside the title. The engine doesn't use it.
    public var symbolName: String
    public var block: Block

    public init(id: String, title: String, keywords: [String] = [], symbolName: String, block: Block) {
        self.id = id
        self.title = title
        self.keywords = keywords
        self.symbolName = symbolName
        self.block = block
    }
}

extension WYSIWYGSlashMenuItem.Block {
    /// The new block for one of the HTML elements that each page can have, with what it needs to have a
    /// place to type: a list has an item, and a table has two columns with their names and an empty row.
    public static func element(_ tag: String) -> Self {
        func text(_ tag: String) -> Self { .init(kind: .text, componentName: tag) }
        func element(_ tag: String, _ children: [Self] = []) -> Self { .init(kind: .element, componentName: tag, children: children) }
        return switch tag {
        case "ul", "ol": element(tag, [text("li")])
        case "dl": element(tag, [text("dt"), text("dd")])
        case "blockquote": element(tag, [text("p")])
        case "table":
            element(tag, [
                element("thead", [element("tr", [text("th"), text("th")])]),
                element("tbody", [element("tr", [text("td"), text("td")])]),
            ])
        // The page model reports a plain tag as an element. The engine pairs the new block with the one in
        // the answer, so the two kinds must be the same.
        case "hr", "img", WYSIWYGTextType.equation: element(tag)
        default: text(tag)
        }
    }
}
