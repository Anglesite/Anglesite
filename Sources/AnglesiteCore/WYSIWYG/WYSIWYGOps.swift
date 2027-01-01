import Foundation

// The ops protocol (spec: docs/superpowers/specs/2026-08-03-modern-wysiwyg-editor-design.md §3.2).
// Wire-compatible with JS/wysiwyg-engine/src/types.ts — every Codable shape here mirrors that
// file's JSON exactly (flat "kind"/"status" discriminator, matching field names) because the JS
// engine on the other side of the bridge is the source of truth for the wire format.

public typealias BlockId = String

public indirect enum PropValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case object([String: PropValue])
    case array([PropValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null; return }
        if let v = try? container.decode(Bool.self) { self = .bool(v); return }
        if let v = try? container.decode(Double.self) { self = .number(v); return }
        if let v = try? container.decode(String.self) { self = .string(v); return }
        if let v = try? container.decode([String: PropValue].self) { self = .object(v); return }
        if let v = try? container.decode([PropValue].self) { self = .array(v); return }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unrecognized PropValue")
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let v): try container.encode(v)
        case .number(let v): try container.encode(v)
        case .bool(let v): try container.encode(v)
        case .null: try container.encodeNil()
        case .object(let v): try container.encode(v)
        case .array(let v): try container.encode(v)
        }
    }
}

public struct RichTextRun: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case text, link
        /// The inline elements that a text can have, by their tags (`FormatKind` in `types.ts`). `<bdo>` has
        /// one for each direction.
        case bdi, ins, del, strong, b, em, i, u, s, mark, small, q, cite, dfn, abbr, code, kbd, samp, `var`, sup, sub
        /// A line break inside the block (`<br>`). Its `text` is a newline, so that joined text
        /// keeps the words on each side apart (#2831). Matches TS `"break"`.
        case lineBreak = "break"
        case bdoLeftToRight = "bdo-ltr", bdoRightToLeft = "bdo-rtl"
        /// The elements with a `value`: a date, or the reading of a `<ruby>`.
        case time, ruby
        /// A place where a long word can break (`<wbr>`). Its `text` is a zero-width space.
        case wordBreak = "wbr"
        /// A MathML formula. Its `text` is only a sign for it, and its `value` is the `<math>` element, as the
        /// page's file has it.
        case math

        /// Every inline element, in the order that the page's file has them in when a text has more than
        /// one, outermost first (`MARKS` in the sidecar's `text-run-edit.mjs`).
        public static let marks: [Kind] = [
            .bdi, .bdoLeftToRight, .bdoRightToLeft,
            .ins, .del, .strong, .b, .em, .i, .u, .s, .mark, .small, .q, .cite, .dfn, .abbr, .code, .kbd, .samp, .var, .sup, .sub,
        ]

        /// All that this app can show and write back, for the sidecar. It locks a text with any other
        /// element, which an edit here would lose.
        static let known: [String] = (marks + [.time, .ruby, .wordBreak, .math]).map(\.rawValue) + ["ruby-pairs"]
    }
    /// Where the text of a `.ruby` starts, when its run alone doesn't say. Matches TS `RichTextRun.start`.
    public enum RubyStart: String, Codable, Sendable {
        /// In the same `<ruby>` as the run before it: the next part of the text, with its own reading.
        case pair
        /// In a new `<ruby>`, right after one with the same reading.
        case ruby
    }
    public var kind: Kind
    public var text: String
    public var href: String?
    /// The date of a `.time` in the form that computers read, empty where it has none, or the reading of
    /// a `.ruby`. The reading isn't part of `text`. Of a `.math`, all of the formula.
    public var value: String?
    public var start: RubyStart?
    /// The two `<rp>` around the reading of a `.ruby`, for a reader that can't show it over the text.
    public var brackets: [String]?
    public var children: [RichTextRun]?

    public init(
        kind: Kind, text: String, href: String? = nil, value: String? = nil, start: RubyStart? = nil, brackets: [String]? = nil,
        children: [RichTextRun]? = nil
    ) {
        self.kind = kind
        self.text = text
        self.href = href
        self.value = value
        self.start = start
        self.brackets = brackets
        self.children = children
    }

    public static let lineBreak = RichTextRun(kind: .lineBreak, text: "\n")

    /// The runs' text as the reader sees it: a newline for each line break and nowhere else. A line
    /// wrap in the page's source is only a space there, so `plain(_:)` must not get it as a newline. A
    /// formula is its LaTeX (`formulaInText`).
    public static func plainText(_ runs: [RichTextRun]) -> String {
        var text = ""
        func dropSpace() { if text.last == " " { text.removeLast() } }
        func read(_ run: RichTextRun) {
            if run.kind == .lineBreak {
                dropSpace()
                text.unicodeScalars.append("\n")
            } else if let children = run.children, !children.isEmpty {
                children.forEach(read)
            } else if let formula = run.formulaInText {
                text += formula
            } else if run.kind != .wordBreak {
                for scalar in run.text.unicodeScalars {
                    if !" \t\n\r\u{c}".unicodeScalars.contains(scalar) {
                        text.unicodeScalars.append(scalar)
                    } else if let last = text.last, last != " ", last != "\n" {
                        text.append(" ")
                    }
                }
            }
        }
        runs.forEach(read)
        dropSpace()
        return text
    }

    /// Plain text as runs, with a line break for each newline between two lines.
    public static func plain(_ text: String) -> [RichTextRun] {
        let lines = text.trimmingCharacters(in: .newlines).split(separator: "\n", omittingEmptySubsequences: false)
        return Array(lines.map { $0.isEmpty ? [] : [RichTextRun(kind: .text, text: String($0))] }.joined(separator: [.lineBreak]))
    }
}

public enum BlockKind: String, Codable, Sendable {
    case astro
    case customElement = "custom-element"
    case text
    /// A plain HTML element with no block-manifest registration — a wrapper/container node
    /// that's still a valid `insertBlock`/`moveBlock` target even though it's not itself a
    /// theme-authored block. Added for the sidecar-backed transport (#1222); the JS engine side
    /// (`JS/wysiwyg-engine/src/types.ts`) needs the matching case added in lockstep — check it
    /// compiles against the wire string `"element"` before assuming parity.
    case element
    /// The page's synthetic fragment root, or any nested fragment. Never itself editable, but
    /// still addressable as a `parentId`.
    case fragment
}

/// Full block node, including its `id` — matches TS `BlockNode`.
public struct BlockNode: Codable, Equatable, Sendable {
    public var id: BlockId
    public var kind: BlockKind
    public var componentName: String
    public var props: [String: PropValue]
    public var slots: [String: [BlockId]]
    /// `[start, end)` byte offsets into the source file — a 2-element array, matching TS's tuple.
    public var sourceSpan: [Int]
    public var richText: [RichTextRun]?
    /// The `blocks.manifest.json` entry's owner-facing `name` (e.g. `"H-Card"`), when this node
    /// resolved to one (`PageModel.Node.block?.name` — see `PageModelBlockAdapter`). `nil` for a
    /// plain element/component the manifest doesn't know about. Lets `WYSIWYGOpTranslator` emit
    /// the sidecar-resolved `insertBlock(manifestBlock:)` wire form instead of guessing a
    /// `componentPath` from the bare tag name (#1602 item 3).
    public var manifestName: String?
    /// Where the node starts in the page source, 1-based (`PageModel.Node.loc`). The engine pairs
    /// it with Astro's dev-only `data-astro-source-loc` to find the block's element on the live
    /// preview (#2239). `nil` when the page model didn't report one.
    public var sourceLoc: PageModel.Loc?
    /// The project-relative `.astro` file a manifest component is defined in
    /// (`PageModel.Node.block?.manifestPath`, e.g. `src/components/Hero.astro`) — the file its
    /// rendered elements name in `data-astro-source-file` (#2239). `nil` for anything else.
    public var componentPath: String?
    /// `true` on an element whose text the canvas must not edit, because it also holds content
    /// a text edit can't keep (a component, a live value, …) — `PageModel.Node.textEditable ==
    /// false` (#2393). The engine shows the owner why in place of starting an edit. `nil`
    /// (absent on the wire) everywhere else.
    public var textLocked: Bool?
    /// `true` when the source has an HTML comment between this block and the one before it
    /// (`PageModel.Node.commentBefore`, #2831), so the engine doesn't join the two. `nil` everywhere
    /// else.
    public var commentBefore: Bool?
    /// `true` when the source has an HTML comment beside this block's children
    /// (`PageModel.Node.commentInside`, #2831), so the engine doesn't take the last item out of the list.
    public var commentInside: Bool?
    /// The source of a `<math>` element that isn't in a text (`PageModel.Node.math`), which the Equation
    /// sheet changes. `nil` everywhere else.
    public var math: String?

    public init(id: BlockId, kind: BlockKind, componentName: String, props: [String: PropValue], slots: [String: [BlockId]], sourceSpan: [Int], richText: [RichTextRun]? = nil, manifestName: String? = nil, sourceLoc: PageModel.Loc? = nil, componentPath: String? = nil, textLocked: Bool? = nil, commentBefore: Bool? = nil, commentInside: Bool? = nil, math: String? = nil) {
        self.id = id
        self.kind = kind
        self.componentName = componentName
        self.props = props
        self.slots = slots
        self.sourceSpan = sourceSpan
        self.richText = richText
        self.manifestName = manifestName
        self.sourceLoc = sourceLoc
        self.componentPath = componentPath
        self.textLocked = textLocked
        self.commentBefore = commentBefore
        self.commentInside = commentInside
        self.math = math
    }
}


/// A block that `Op.replaceBlocks` puts on the page (#2831) — matches TS `NewBlock`, which is a
/// `BlockNode` with three more fields.
public struct NewBlock: Codable, Equatable, Sendable {
    public var node: BlockNode
    /// Copies the attributes of this replaced block, so that both halves of a split paragraph keep
    /// its class. `nil` gives the new block `node.props`.
    public var attrsFrom: BlockId?
    /// This is one of the replaced blocks (`node.id`), put back as it is, with everything inside it.
    public var existing: Bool
    /// New blocks inside this one, such as the first item of a list.
    public var children: [NewBlock]

    public init(_ node: BlockNode, attrsFrom: BlockId? = nil, existing: Bool = false, children: [NewBlock] = []) {
        self.node = node
        self.attrsFrom = attrsFrom
        self.existing = existing
        self.children = children
    }

    /// `node` with its new children in place.
    var placedNode: BlockNode {
        guard !children.isEmpty else { return node }
        var placed = node
        placed.slots = ["default": children.map(\.node.id)]
        return placed
    }

    private enum CodingKeys: String, CodingKey { case attrsFrom, existing, children }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        node = try BlockNode(from: decoder)
        attrsFrom = try container.decodeIfPresent(BlockId.self, forKey: .attrsFrom)
        existing = try container.decodeIfPresent(Bool.self, forKey: .existing) ?? false
        children = try container.decodeIfPresent([NewBlock].self, forKey: .children) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        try node.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(attrsFrom, forKey: .attrsFrom)
        if existing { try container.encode(true, forKey: .existing) }
        if !children.isEmpty { try container.encode(children, forKey: .children) }
    }
}

/// `BlockNode` without `id` — matches TS's `Omit<BlockNode, "id">`, used by `insertBlock`'s payload
/// (the id travels separately as `newId`).
public struct BlockNodeContent: Codable, Equatable, Sendable {
    public var kind: BlockKind
    public var componentName: String
    public var props: [String: PropValue]
    public var slots: [String: [BlockId]]
    public var sourceSpan: [Int]
    public var richText: [RichTextRun]?
    /// See `BlockNode.manifestName`'s doc comment — identical purpose, `BlockNodeContent` is
    /// `BlockNode` minus `id`.
    public var manifestName: String?
    /// The id of the existing block this insert copies, with its whole subtree (#2351). Set only
    /// by Duplicate. A host that has the page source copies that block's markup itself
    /// (`SidecarWYSIWYGHostTransport` sends the sidecar's `duplicateBlock` op), because the other
    /// fields here describe only the block's own tag, props, and text: `slots` names the
    /// original's children, and copying those ids would make the two blocks share children.
    /// `StubWYSIWYGHostTransport` deep-copies the subtree with fresh ids.
    ///
    /// When this is set, the op's `parentId`/`slot`/`index` are ignored on the sidecar: the copy
    /// always lands as the original's next sibling. Set it only for an insert at that position.
    ///
    /// Swift-only addition to TS's `Omit<BlockNode, "id">`: the synthesized `Codable` encodes it
    /// when set, but the JS engine never sets it, and it ignores the key if it ever sees it.
    public var duplicateOf: BlockId?

    /// The block's whole source markup, children and text included, when the app has it — set
    /// only by block Paste (#2316), from the markup the sidecar returned when the block was cut.
    /// When present, `WYSIWYGOpTranslator` inserts it verbatim as a `raw` node and
    /// `SidecarWYSIWYGHostTransport` sends no prop/text follow-ups, because the markup already
    /// carries them. App-side only: the JS engine never sets or reads it.
    public var markup: String?
    /// The component imports `markup` needs (#2316) — sent with the raw insert so the sidecar
    /// adds any the destination page lacks. Ignored when `markup` is `nil`.
    public var imports: [ComponentStructureEditBuilder.RawImport]?

    public init(kind: BlockKind, componentName: String, props: [String: PropValue], slots: [String: [BlockId]], sourceSpan: [Int], richText: [RichTextRun]? = nil, manifestName: String? = nil, markup: String? = nil, imports: [ComponentStructureEditBuilder.RawImport]? = nil, duplicateOf: BlockId? = nil) {
        self.kind = kind
        self.componentName = componentName
        self.props = props
        self.slots = slots
        self.sourceSpan = sourceSpan
        self.richText = richText
        self.manifestName = manifestName
        self.markup = markup
        self.imports = imports
        self.duplicateOf = duplicateOf
    }
}

/// Sentinel parent for blocks that live at the page root — matches TS `ROOT_PARENT_ID`.
public let rootParentID: BlockId = "__root__"
public typealias ParentRef = BlockId

public struct BlockModel: Codable, Equatable, Sendable {
    public var path: String
    public var version: String
    public var rootIds: [BlockId]
    public var blocks: [BlockId: BlockNode]

    public init(path: String, version: String, rootIds: [BlockId], blocks: [BlockId: BlockNode]) {
        self.path = path
        self.version = version
        self.rootIds = rootIds
        self.blocks = blocks
    }

    /// The blocks in one slot of `parentId`, or the page's top blocks for ``rootParentID``.
    public func children(of parentId: ParentRef, slot: String) -> [BlockId] {
        parentId == rootParentID ? rootIds : blocks[parentId]?.slots[slot] ?? []
    }

    /// The start of a class that Anglesite gives one element, so that a style can be its alone. The
    /// site's `edit-style` tool makes classes with the same start.
    static let styleClassPrefix = "ang-"

    /// The class that `id` got from Anglesite for its own style, unless a copy of the block has it too.
    public func ownStyleClass(of id: BlockId) -> String? {
        func styleClasses(_ block: BlockNode?) -> [String] {
            guard case .string(let value)? = block?.props["class"] else { return [] }
            return value.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.hasPrefix(Self.styleClassPrefix) }
        }
        return styleClasses(blocks[id]).first { name in
            !blocks.contains { $0.key != id && styleClasses($0.value).contains(name) }
        }
    }

    public static func newStyleClass() -> String {
        styleClassPrefix + UUID().uuidString.prefix(6).lowercased()
    }

    /// The id that this model has for a block that `op` put on the page `before` (#2831). The engine
    /// makes up an id for a new block, and the sidecar then numbers the blocks in page order. The
    /// parent comes before the change, so it keeps its id. `nil` when `op` placed no block `id`.
    public func placedId(of id: BlockId, by op: Op, on before: BlockModel) -> BlockId? {
        if case .insertBlock(let parentId, let slot, let index, id, _) = op {
            let siblings = children(of: parentId, slot: slot)
            return siblings.indices.contains(index) ? siblings[index] : nil
        }
        guard case .replaceBlocks(let parentId, let slot, let removed, let inserted) = op,
              let first = removed.first,
              let index = before.children(of: parentId, slot: slot).firstIndex(of: first.id)
        else { return nil }
        return Self.find(id, in: inserted, at: children(of: parentId, slot: slot).dropFirst(index), of: self)
    }

    /// The id at the place of the new block `id`, where `ids` are the model's ids for `new`.
    private static func find(_ id: BlockId, in new: [NewBlock], at ids: ArraySlice<BlockId>, of model: BlockModel) -> BlockId? {
        for (block, placed) in zip(new, ids) {
            if block.node.id == id { return placed }
            let inside = model.children(of: placed, slot: "default")
            if let found = find(id, in: block.children, at: inside[...], of: model) { return found }
        }
        return nil
    }
}

/// Engine -> host semantic ops (spec §3.2). Every case here MUST have a matching case in
/// `WYSIWYGOpInverter.invert` — see that file's header comment.
public enum Op: Equatable, Sendable {
    case insertBlock(parentId: ParentRef, slot: String, index: Int, newId: BlockId, block: BlockNodeContent)
    case deleteBlock(parentId: ParentRef, slot: String, index: Int, blockId: BlockId, block: BlockNode)
    case moveBlock(blockId: BlockId, fromParentId: ParentRef, fromSlot: String, fromIndex: Int, toParentId: ParentRef, toSlot: String, toIndex: Int)
    /// Replaces siblings that follow each other with other blocks, in one edit (#2831). Each list
    /// has at least one block. An id in both lists is the same block, changed; an id the engine
    /// made up for a new block lasts until the answer comes.
    case replaceBlocks(parentId: ParentRef, slot: String, removed: [BlockNode], inserted: [NewBlock])
    case setProp(blockId: BlockId, propName: String, value: PropValue, previousValue: PropValue)
    case editText(blockId: BlockId, runs: [RichTextRun], previousRuns: [RichTextRun])
    case setDesignToken(tokenName: String, value: String, previousValue: String)
}

extension Op: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, parentId, slot, index, newId, block
        case blockId, fromParentId, fromSlot, fromIndex, toParentId, toSlot, toIndex
        case removed, inserted
        case propName, value, previousValue
        case runs, previousRuns
        case tokenName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "insertBlock":
            self = .insertBlock(
                parentId: try container.decode(ParentRef.self, forKey: .parentId),
                slot: try container.decode(String.self, forKey: .slot),
                index: try container.decode(Int.self, forKey: .index),
                newId: try container.decode(BlockId.self, forKey: .newId),
                block: try container.decode(BlockNodeContent.self, forKey: .block))
        case "deleteBlock":
            self = .deleteBlock(
                parentId: try container.decode(ParentRef.self, forKey: .parentId),
                slot: try container.decode(String.self, forKey: .slot),
                index: try container.decode(Int.self, forKey: .index),
                blockId: try container.decode(BlockId.self, forKey: .blockId),
                block: try container.decode(BlockNode.self, forKey: .block))
        case "moveBlock":
            self = .moveBlock(
                blockId: try container.decode(BlockId.self, forKey: .blockId),
                fromParentId: try container.decode(ParentRef.self, forKey: .fromParentId),
                fromSlot: try container.decode(String.self, forKey: .fromSlot),
                fromIndex: try container.decode(Int.self, forKey: .fromIndex),
                toParentId: try container.decode(ParentRef.self, forKey: .toParentId),
                toSlot: try container.decode(String.self, forKey: .toSlot),
                toIndex: try container.decode(Int.self, forKey: .toIndex))
        case "replaceBlocks":
            self = .replaceBlocks(
                parentId: try container.decode(ParentRef.self, forKey: .parentId),
                slot: try container.decode(String.self, forKey: .slot),
                removed: try container.decode([BlockNode].self, forKey: .removed),
                inserted: try container.decode([NewBlock].self, forKey: .inserted))
        case "setProp":
            self = .setProp(
                blockId: try container.decode(BlockId.self, forKey: .blockId),
                propName: try container.decode(String.self, forKey: .propName),
                value: try container.decode(PropValue.self, forKey: .value),
                previousValue: try container.decode(PropValue.self, forKey: .previousValue))
        case "editText":
            self = .editText(
                blockId: try container.decode(BlockId.self, forKey: .blockId),
                runs: try container.decode([RichTextRun].self, forKey: .runs),
                previousRuns: try container.decode([RichTextRun].self, forKey: .previousRuns))
        case "setDesignToken":
            self = .setDesignToken(
                tokenName: try container.decode(String.self, forKey: .tokenName),
                value: try container.decode(String.self, forKey: .value),
                previousValue: try container.decode(String.self, forKey: .previousValue))
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "Unrecognized op kind: \(kind)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .insertBlock(let parentId, let slot, let index, let newId, let block):
            try container.encode("insertBlock", forKey: .kind)
            try container.encode(parentId, forKey: .parentId)
            try container.encode(slot, forKey: .slot)
            try container.encode(index, forKey: .index)
            try container.encode(newId, forKey: .newId)
            try container.encode(block, forKey: .block)
        case .deleteBlock(let parentId, let slot, let index, let blockId, let block):
            try container.encode("deleteBlock", forKey: .kind)
            try container.encode(parentId, forKey: .parentId)
            try container.encode(slot, forKey: .slot)
            try container.encode(index, forKey: .index)
            try container.encode(blockId, forKey: .blockId)
            try container.encode(block, forKey: .block)
        case .moveBlock(let blockId, let fromParentId, let fromSlot, let fromIndex, let toParentId, let toSlot, let toIndex):
            try container.encode("moveBlock", forKey: .kind)
            try container.encode(blockId, forKey: .blockId)
            try container.encode(fromParentId, forKey: .fromParentId)
            try container.encode(fromSlot, forKey: .fromSlot)
            try container.encode(fromIndex, forKey: .fromIndex)
            try container.encode(toParentId, forKey: .toParentId)
            try container.encode(toSlot, forKey: .toSlot)
            try container.encode(toIndex, forKey: .toIndex)
        case .replaceBlocks(let parentId, let slot, let removed, let inserted):
            try container.encode("replaceBlocks", forKey: .kind)
            try container.encode(parentId, forKey: .parentId)
            try container.encode(slot, forKey: .slot)
            try container.encode(removed, forKey: .removed)
            try container.encode(inserted, forKey: .inserted)
        case .setProp(let blockId, let propName, let value, let previousValue):
            try container.encode("setProp", forKey: .kind)
            try container.encode(blockId, forKey: .blockId)
            try container.encode(propName, forKey: .propName)
            try container.encode(value, forKey: .value)
            try container.encode(previousValue, forKey: .previousValue)
        case .editText(let blockId, let runs, let previousRuns):
            try container.encode("editText", forKey: .kind)
            try container.encode(blockId, forKey: .blockId)
            try container.encode(runs, forKey: .runs)
            try container.encode(previousRuns, forKey: .previousRuns)
        case .setDesignToken(let tokenName, let value, let previousValue):
            try container.encode("setDesignToken", forKey: .kind)
            try container.encode(tokenName, forKey: .tokenName)
            try container.encode(value, forKey: .value)
            try container.encode(previousValue, forKey: .previousValue)
        }
    }
}

public struct OpEnvelope: Codable, Equatable, Sendable {
    public var id: String
    /// The model version (content hash) this op was computed against — spec §9.
    public var targetVersion: String
    public var op: Op

    public init(id: String, targetVersion: String, op: Op) {
        self.id = id
        self.targetVersion = targetVersion
        self.op = op
    }
}

public enum OpRejectionReason: String, Codable, Sendable {
    case versionMismatch = "version-mismatch"
    case invalidTarget = "invalid-target"
    case hostError = "host-error"
    /// The edit couldn't be saved because the same file also changed in another app (#2251). A
    /// copy was kept with the site and the page was put back to its saved version, which comes
    /// with the rejection as the fresh model.
    case setAside = "set-aside"
}

public enum OpResult: Equatable, Sendable {
    case applied(model: BlockModel)
    case rejected(reason: OpRejectionReason, message: String?, freshModel: BlockModel?)
}

extension OpResult: Codable {
    private enum CodingKeys: String, CodingKey { case status, model, reason, message, freshModel }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let status = try container.decode(String.self, forKey: .status)
        switch status {
        case "applied":
            self = .applied(model: try container.decode(BlockModel.self, forKey: .model))
        case "rejected":
            self = .rejected(
                reason: try container.decode(OpRejectionReason.self, forKey: .reason),
                message: try container.decodeIfPresent(String.self, forKey: .message),
                freshModel: try container.decodeIfPresent(BlockModel.self, forKey: .freshModel))
        default:
            throw DecodingError.dataCorruptedError(forKey: .status, in: container, debugDescription: "Unrecognized status: \(status)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .applied(let model):
            try container.encode("applied", forKey: .status)
            try container.encode(model, forKey: .model)
        case .rejected(let reason, let message, let freshModel):
            try container.encode("rejected", forKey: .status)
            try container.encode(reason, forKey: .reason)
            try container.encodeIfPresent(message, forKey: .message)
            try container.encodeIfPresent(freshModel, forKey: .freshModel)
        }
    }
}
