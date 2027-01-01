import Foundation

/// Decoded response from the sidecar's `get_page_model` MCP tool: a block-annotated template
/// tree for one page (`server/page-model.mjs`'s `buildPageModel`). Node shape mirrors
/// ``ComponentModel/Node`` (same `toPublicNode` serializer on the sidecar side) plus a `block`
/// annotation on component instances that resolve to a `blocks.manifest.json` entry.
public struct PageModel: Sendable, Equatable, Codable {
    /// Content-hash version of the source this model was parsed from — passed back as
    /// `baseVersion` on the next edit so the sidecar can refuse a stale write.
    public let version: String
    /// Project-relative page path this model describes, e.g. `src/pages/index.astro`.
    public let path: String
    /// The page's template tree, rooted at a synthetic `.fragment` node.
    public let tree: Node

    public init(version: String, path: String, tree: Node) {
        self.version = version
        self.path = path
        self.tree = tree
    }

    public struct Node: Sendable, Equatable, Codable, Identifiable {
        public let id: String
        public let kind: Kind
        public let tag: String?
        public let attrs: [Attr]
        public let span: Span
        public let loc: Loc?
        public let text: String?
        public let children: [Node]
        /// Present only when this node is a `.component` instance resolving to a
        /// `blocks.manifest.json` entry by its local import path.
        public let block: BlockInfo?
        /// The node's full text, when `editText` can rewrite it without loss: its whole content
        /// is text with bold, italic, code and links (#2393). Unlike `text`, never cut short.
        /// `nil` from a sidecar that predates the field, and on every other node.
        public let runs: [TextRun]?
        /// The text of a list item before the lists in it (#2831), which `editText` can rewrite without
        /// touching them. `nil` on every other node.
        public let ownRuns: [TextRun]?
        /// `false` when the node has its own text but also content `editText` would refuse to
        /// rewrite (a component, a live value, a line break, …), so the canvas must not offer to
        /// edit it (#2393). `nil` otherwise.
        public let textEditable: Bool?
        /// `true` when the source has an HTML comment between this node and the sibling before it. The
        /// tree has no node for it, and an edit that joins the two would delete it (#2831).
        public let commentBefore: Bool?
        /// `true` when the source has an HTML comment beside this node's children (#2831).
        public let commentInside: Bool?
        /// The source of a `<math>` element that isn't in a text. It has no children here.
        public let math: String?

        public init(id: String, kind: Kind, tag: String?, attrs: [Attr], span: Span, loc: Loc?, text: String?, children: [Node], block: BlockInfo?, runs: [TextRun]? = nil, ownRuns: [TextRun]? = nil, textEditable: Bool? = nil, commentBefore: Bool? = nil, commentInside: Bool? = nil, math: String? = nil) {
            self.id = id
            self.kind = kind
            self.tag = tag
            self.attrs = attrs
            self.span = span
            self.loc = loc
            self.text = text
            self.children = children
            self.block = block
            self.runs = runs
            self.ownRuns = ownRuns
            self.textEditable = textEditable
            self.commentBefore = commentBefore
            self.commentInside = commentInside
            self.math = math
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            kind = try c.decode(Kind.self, forKey: .kind)
            tag = try c.decodeIfPresent(String.self, forKey: .tag)
            attrs = try c.decodeIfPresent([Attr].self, forKey: .attrs) ?? []
            span = try c.decodeIfPresent(Span.self, forKey: .span) ?? Span(start: nil, end: nil)
            loc = try c.decodeIfPresent(Loc.self, forKey: .loc)
            text = try c.decodeIfPresent(String.self, forKey: .text)
            children = try c.decodeIfPresent([Node].self, forKey: .children) ?? []
            block = try c.decodeIfPresent(BlockInfo.self, forKey: .block)
            runs = try c.decodeIfPresent([TextRun].self, forKey: .runs)
            ownRuns = try c.decodeIfPresent([TextRun].self, forKey: .ownRuns)
            textEditable = try c.decodeIfPresent(Bool.self, forKey: .textEditable)
            commentBefore = try c.decodeIfPresent(Bool.self, forKey: .commentBefore)
            commentInside = try c.decodeIfPresent(Bool.self, forKey: .commentInside)
            math = try c.decodeIfPresent(String.self, forKey: .math)
        }

        enum CodingKeys: String, CodingKey {
            case id, kind, tag, attrs, span, loc, text, children, block, runs, ownRuns, textEditable, commentBefore, commentInside, math
        }

        public enum Kind: String, Sendable, Codable {
            case fragment, element, component, expression, slot, text
        }
    }

    /// One run of a node's text, in the sidecar's flat `editText` shape: the text, the inline
    /// marks on it (`RichTextRun.Kind.marks`), and the link it sits in, if any. `br` marks a
    /// line break, whose text is a newline, and `wbr` a place where a word can break, whose text is a
    /// zero-width space. `time` and `ruby` are the value of that element around the text. `math` is a
    /// formula: the whole `<math>` element, as the source has it.
    /// `rubyStart` and `rp` are for a `<ruby>` with more than one reading, or with brackets around them
    /// (`RichTextRun.start` and `brackets`).
    public struct TextRun: Sendable, Equatable, Codable {
        public let text: String
        public let marks: [String]
        public let href: String?
        public let br: Bool
        public let time: String?
        public let ruby: String?
        public let rubyStart: RichTextRun.RubyStart?
        public let rp: [String]?
        public let wbr: Bool
        public let math: String?

        public init(
            text: String, marks: [String] = [], href: String? = nil, br: Bool = false, time: String? = nil, ruby: String? = nil,
            rubyStart: RichTextRun.RubyStart? = nil, rp: [String]? = nil, wbr: Bool = false, math: String? = nil
        ) {
            self.text = text
            self.marks = marks
            self.href = href
            self.br = br
            self.time = time
            self.ruby = ruby
            self.rubyStart = rubyStart
            self.rp = rp
            self.wbr = wbr
            self.math = math
        }

        enum CodingKeys: String, CodingKey { case text, marks, href, br, time, ruby, rubyStart, rp, wbr, math }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = try c.decode(String.self, forKey: .text)
            marks = try c.decodeIfPresent([String].self, forKey: .marks) ?? []
            href = try c.decodeIfPresent(String.self, forKey: .href)
            br = try c.decodeIfPresent(Bool.self, forKey: .br) ?? false
            time = try c.decodeIfPresent(String.self, forKey: .time)
            ruby = try c.decodeIfPresent(String.self, forKey: .ruby)
            rubyStart = try c.decodeIfPresent(RichTextRun.RubyStart.self, forKey: .rubyStart)
            rp = try c.decodeIfPresent([String].self, forKey: .rp)
            wbr = try c.decodeIfPresent(Bool.self, forKey: .wbr) ?? false
            math = try c.decodeIfPresent(String.self, forKey: .math)
        }
    }

    public struct Attr: Sendable, Equatable, Codable {
        public let name: String
        public let value: String?
        public init(name: String, value: String?) {
            self.name = name
            self.value = value
        }
    }

    /// Wire format is a two-element array `[start, end]`, either may be null.
    public struct Span: Sendable, Equatable, Codable {
        public let start: Int?
        public let end: Int?

        public init(start: Int?, end: Int?) {
            self.start = start
            self.end = end
        }

        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            start = try c.decodeIfPresent(Int.self) ?? nil
            end = try c.decodeIfPresent(Int.self) ?? nil
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(start)
            try c.encode(end)
        }
    }

    public struct Loc: Sendable, Equatable, Codable {
        public let line: Int
        public let column: Int
        public init(line: Int, column: Int) {
            self.line = line
            self.column = column
        }
    }

    /// Owner-facing metadata from `blocks.manifest.json`, annotated onto a resolved component
    /// instance by the sidecar's `annotateBlocks`.
    public struct BlockInfo: Sendable, Equatable, Codable {
        public let manifestPath: String
        public let name: String
        public let description: String
        public let icon: String?
        public let slots: [String]

        public init(manifestPath: String, name: String, description: String, icon: String?, slots: [String]) {
            self.manifestPath = manifestPath
            self.name = name
            self.description = description
            self.icon = icon
            self.slots = slots
        }

        enum CodingKeys: String, CodingKey {
            case manifestPath, name, description, icon, slots
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            manifestPath = try c.decode(String.self, forKey: .manifestPath)
            name = try c.decode(String.self, forKey: .name)
            description = try c.decode(String.self, forKey: .description)
            icon = try c.decodeIfPresent(String.self, forKey: .icon)
            slots = try c.decodeIfPresent([String].self, forKey: .slots) ?? []
        }
    }
}
