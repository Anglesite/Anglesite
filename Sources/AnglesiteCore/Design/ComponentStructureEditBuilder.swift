import Foundation

/// Builds the wire-format `EditMessage` payloads for the four Component Editor structure write
/// ops (`insert-node`, `move-node`, `remove-node`, `set-attr`). Pure and testable — no MCP/router
/// dependency, mirrors `ComponentStyleEditBuilder`'s shape exactly.
public enum ComponentStructureEditBuilder {
    /// One component import a raw insert needs — mirrors the sidecar's `component.node.imports`
    /// entry (`anglesite-skills#475`). Exactly one of `componentPath` (project-relative `.astro`;
    /// the sidecar computes the specifier for the edited file) or `specifier` (verbatim, e.g. an
    /// `@/` alias or a package) is set. The sidecar validates both; the app only carries them.
    public struct RawImport: Equatable, Codable, Sendable {
        public var localName: String
        public var componentPath: String?
        public var specifier: String?

        public init(localName: String, componentPath: String? = nil, specifier: String? = nil) {
            self.localName = localName
            self.componentPath = componentPath
            self.specifier = specifier
        }

        /// Reads one entry from a sidecar reply (the delete inverse's `node.imports`). `nil` when
        /// the entry has no string `localName` or neither source field.
        public init?(json: JSONValue) {
            guard case .object(let obj) = json, case .string(let name)? = obj["localName"] else { return nil }
            var path: String?
            var spec: String?
            if case .string(let p)? = obj["componentPath"] { path = p }
            if case .string(let s)? = obj["specifier"] { spec = s }
            guard path != nil || spec != nil else { return nil }
            self.init(localName: name, componentPath: path, specifier: spec)
        }

        var jsonValue: JSONValue {
            var obj: [String: JSONValue] = ["localName": .string(localName)]
            if let componentPath { obj["componentPath"] = .string(componentPath) }
            if let specifier { obj["specifier"] = .string(specifier) }
            return .object(obj)
        }
    }

    /// New-node spec for `insertNode` — mirrors the plugin's `component.node` schema.
    public enum NodeSpec: Equatable, Codable, Sendable {
        /// A plain HTML element, inserted by tag name — the plugin owns what the new element's
        /// markup looks like, so the app only names the tag.
        case element(tag: String)
        /// A project-component instance. `componentPath` is the component's project-relative
        /// path — the plugin resolves the actual import specifier relative to the *edited*
        /// file and adds the frontmatter `import` itself, so the app never computes `../`
        /// chains.
        case component(tag: String, componentPath: String)
        /// A `<slot>` outlet; `name` maps to the wire's `slotName` for a named slot, omitted
        /// entirely (not sent as null) for the default slot.
        case slot(name: String? = nil)
        /// Pre-serialized markup, inserted verbatim — used when reinstating a block whose
        /// content the app already has (e.g. undo of a delete, or block Paste #2316), not when
        /// creating a brand-new empty node. `imports` are the component imports the markup needs;
        /// the sidecar adds each one the edited file lacks (`anglesite-skills#475`). Empty is
        /// omitted from the wire, so a plain raw insert keeps its `{kind, markup}` shape.
        case raw(markup: String, imports: [RawImport] = [])

        var jsonValue: JSONValue {
            switch self {
            case .element(let tag):
                return .object(["kind": .string("element"), "tag": .string(tag)])
            case .component(let tag, let componentPath):
                return .object(["kind": .string("component"), "tag": .string(tag), "componentPath": .string(componentPath)])
            case .slot(let name):
                var obj: [String: JSONValue] = ["kind": .string("slot")]
                if let name { obj["slotName"] = .string(name) }
                return .object(obj)
            case .raw(let markup, let imports):
                var obj: [String: JSONValue] = ["kind": .string("raw"), "markup": .string(markup)]
                if !imports.isEmpty { obj["imports"] = .array(imports.map(\.jsonValue)) }
                return .object(obj)
            }
        }
    }

    /// Builds the `insert-node` message: add `node` under `parentId` at child position `index`.
    /// `baseVersion` is the model's content hash (``ComponentModel/version``) — the plugin
    /// rejects the edit if the file changed since that model was fetched, which is the only
    /// thing keeping node-id-addressed edits safe against concurrent modification.
    public static func insertNode(
        id: String,
        path: String,
        baseVersion: String,
        parentId: String,
        index: Int,
        node: NodeSpec
    ) -> EditMessage {
        EditMessage(
            id: id,
            path: path,
            selector: nil,
            op: EditMessage.Op.insertNode,
            component: .object([
                "path": .string(path),
                "baseVersion": .string(baseVersion),
                "parentId": .string(parentId),
                "index": .int(index),
                "node": node.jsonValue,
            ]),
            value: nil
        )
    }

    /// Builds the `insertBlock` message: insert the `blocks.manifest.json`-registered block
    /// named `manifestBlock` under `parentId` at child position `index`. The sidecar resolves
    /// `manifestBlock` to `{tag, componentPath}` itself and handles the frontmatter import —
    /// the caller only names the block, mirroring `insertNode`'s shape but without a `NodeSpec`.
    public static func insertBlock(
        id: String,
        path: String,
        baseVersion: String,
        parentId: String,
        index: Int,
        manifestBlock: String
    ) -> EditMessage {
        EditMessage(
            id: id,
            path: path,
            selector: nil,
            op: EditMessage.Op.insertBlock,
            component: .object([
                "path": .string(path),
                "baseVersion": .string(baseVersion),
                "parentId": .string(parentId),
                "index": .int(index),
                "manifestBlock": .string(manifestBlock),
            ]),
            value: nil
        )
    }

    /// Builds the `move-node` message: reparent/reorder `nodeId` under `newParentId` at
    /// `newIndex`. The plugin computes `newIndex` against the child list *after* removing the
    /// dragged node — a same-parent move where the node started earlier must pre-adjust via
    /// ``ComponentOutline/adjustedMoveIndex(targetIndex:draggedIndex:)`` or land one slot off.
    public static func moveNode(
        id: String,
        path: String,
        baseVersion: String,
        nodeId: String,
        newParentId: String,
        newIndex: Int
    ) -> EditMessage {
        EditMessage(
            id: id,
            path: path,
            selector: nil,
            op: EditMessage.Op.moveNode,
            component: .object([
                "path": .string(path),
                "baseVersion": .string(baseVersion),
                "nodeId": .string(nodeId),
                "newParentId": .string(newParentId),
                "newIndex": .int(newIndex),
            ]),
            value: nil
        )
    }

    /// Builds the `remove-node` message: delete `nodeId` and its whole subtree. Same
    /// `baseVersion` staleness guard as ``insertNode(id:path:baseVersion:parentId:index:node:)``.
    public static func removeNode(
        id: String,
        path: String,
        baseVersion: String,
        nodeId: String
    ) -> EditMessage {
        EditMessage(
            id: id,
            path: path,
            selector: nil,
            op: EditMessage.Op.removeNode,
            component: .object([
                "path": .string(path),
                "baseVersion": .string(baseVersion),
                "nodeId": .string(nodeId),
            ]),
            value: nil
        )
    }

    /// Carve the subtree rooted at `nodeId` out into a brand-new `.astro` component, replacing the
    /// extracted markup with a self-closing instance + import. The plugin applies this as one
    /// atomic two-file edit. `newName` is a bare PascalCase identifier (no path, no `.astro`
    /// suffix) — the server derives the full path itself as `src/components/<newName>.astro` and
    /// validates the name against a strict PascalCase-identifier regex. Adds `newName` to the
    /// standard `{ path, baseVersion, nodeId }` structure-op payload.
    public static func extractComponent(
        id: String,
        path: String,
        baseVersion: String,
        nodeId: String,
        newName: String
    ) -> EditMessage {
        EditMessage(
            id: id,
            path: path,
            selector: nil,
            op: EditMessage.Op.extractComponent,
            component: .object([
                "path": .string(path),
                "baseVersion": .string(baseVersion),
                "nodeId": .string(nodeId),
                "newName": .string(newName),
            ]),
            value: nil
        )
    }

    /// `value: nil` removes the attribute (encodes as an explicit JSON `null`, distinct from
    /// omitting the field — the plugin schema treats `value === null` as "remove").
    public static func setAttr(
        id: String,
        path: String,
        baseVersion: String,
        nodeId: String,
        name: String,
        value: String?
    ) -> EditMessage {
        EditMessage(
            id: id,
            path: path,
            selector: nil,
            op: EditMessage.Op.setAttr,
            component: .object([
                "path": .string(path),
                "baseVersion": .string(baseVersion),
                "nodeId": .string(nodeId),
                "name": .string(name),
                "value": value.map(JSONValue.string) ?? .null,
            ]),
            value: nil
        )
    }

    /// Builds the `moveBlock` message: reparent/reorder `nodeId` under `newParentId` at
    /// `newIndex`. Wire-identical to `moveNode`'s payload — a distinct name because the WYSIWYG
    /// engine and the Component Editor are separate protocol-facing callers of the same resolver.
    public static func moveBlock(
        id: String,
        path: String,
        baseVersion: String,
        nodeId: String,
        newParentId: String,
        newIndex: Int
    ) -> EditMessage {
        EditMessage(
            id: id,
            path: path,
            selector: nil,
            op: EditMessage.Op.moveBlock,
            component: .object([
                "path": .string(path),
                "baseVersion": .string(baseVersion),
                "nodeId": .string(nodeId),
                "newParentId": .string(newParentId),
                "newIndex": .int(newIndex),
            ]),
            value: nil
        )
    }

    /// Builds the `deleteBlock` message: delete `nodeId` and its whole subtree. Wire-identical to
    /// `removeNode`'s payload.
    public static func deleteBlock(
        id: String,
        path: String,
        baseVersion: String,
        nodeId: String
    ) -> EditMessage {
        EditMessage(
            id: id,
            path: path,
            selector: nil,
            op: EditMessage.Op.deleteBlock,
            component: .object([
                "path": .string(path),
                "baseVersion": .string(baseVersion),
                "nodeId": .string(nodeId),
            ]),
            value: nil
        )
    }

    /// Builds the `duplicateBlock` message (#2351): the sidecar copies `nodeId`'s exact source
    /// markup, children included, in again right after it, as its next sibling. The reply's
    /// `inverse` is a `deleteBlock` of the copy, so the reply's `inverseNodeId` is the copy's id.
    public static func duplicateBlock(
        id: String,
        path: String,
        baseVersion: String,
        nodeId: String
    ) -> EditMessage {
        EditMessage(
            id: id,
            path: path,
            selector: nil,
            op: EditMessage.Op.duplicateBlock,
            component: .object([
                "path": .string(path),
                "baseVersion": .string(baseVersion),
                "nodeId": .string(nodeId),
            ]),
            value: nil
        )
    }

    /// Builds the `editText` message: replace `textNodeId`'s rich-text runs. `runs` encodes to
    /// the sidecar's ACTUAL wire shape — `{text, marks: ("strong"|"em"|"sub"|…)[], href?}`
    /// (`apply-edit-schema.mjs`'s `runs` field, consumed by `text-run-edit.mjs`'s
    /// `serializeRuns`) — NOT `RichTextRun`'s own Codable shape (`{kind, text, href, children}`).
    /// That own-Codable encoding doesn't exist on the wire at all: Zod silently strips the
    /// unrecognized `kind` key, so every `editText` op used to lose its formatting.
    public static func editText(
        id: String,
        path: String,
        baseVersion: String,
        textNodeId: String,
        runs: [RichTextRun]
    ) -> EditMessage {
        EditMessage(
            id: id,
            path: path,
            selector: nil,
            op: EditMessage.Op.editText,
            component: .object([
                "path": .string(path),
                "baseVersion": .string(baseVersion),
                "textNodeId": .string(textNodeId),
                "runs": .array(runs.flatMap { wireRuns($0) }),
            ]),
            value: nil
        )
    }

    /// Flattens one `RichTextRun` into the sidecar's flat `{text, marks, href?, time?, ruby?, rubyStart?, rp?, br?, wbr?, math?}` wire runs.
    /// `.link` carries no mark of its own on the wire — the sidecar's `serializeRuns` wraps in
    /// `<a href="...">` from `href` alone. A run with `children` (formatting inside formatting,
    /// e.g. italic inside bold) becomes one wire run per innermost child, each with every mark
    /// and link around it. Dropping the children instead, as this did before #2393, saved the
    /// text with only the outer format and lost the inner one.
    static func wireRuns(_ run: RichTextRun, marks: [String] = [], values: [String: JSONValue] = [:]) -> [JSONValue] {
        var marks = marks
        var values = values
        switch run.kind {
        case .text, .lineBreak, .wordBreak, .math: break
        case .link:
            if let href = run.href { values["href"] = .string(href) }
        case .time, .ruby:
            values[run.kind.rawValue] = .string(run.value ?? "")
            if let start = run.start { values["rubyStart"] = .string(start.rawValue) }
            if let brackets = run.brackets { values["rp"] = .array(brackets.map(JSONValue.string)) }
        default:
            marks.append(run.kind.rawValue)
        }
        if let children = run.children, !children.isEmpty {
            return children.flatMap { child in
                defer { values["rubyStart"] = nil } // only the first one starts there
                return wireRuns(child, marks: marks, values: values)
            }
        }
        let canonical = RichTextRun.Kind.marks.map(\.rawValue).filter(marks.contains)
        var obj = values.merging(["text": .string(run.text), "marks": .array(canonical.map(JSONValue.string))]) { $1 }
        // A sidecar that doesn't know `br` writes the run's newline, which shows as a space.
        if run.kind == .lineBreak { obj["br"] = .bool(true) }
        if run.kind == .wordBreak { obj["wbr"] = .bool(true) }
        if run.kind == .math, let formula = run.value {
            obj["math"] = .string(formula)
            // For a sidecar that doesn't know `math`, which writes only the text.
            obj["text"] = .string(run.formulaInText ?? run.text)
        }
        return [.object(obj)]
    }

    /// A node that `replaceBlocks` writes (#2831) — mirrors the sidecar's `component.nodes` entry
    /// (`server/block-replace-edit.mjs`).
    public enum ReplacementNode: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case element(tag: String)
            case component(tag: String, componentPath: String)
            /// A block from `blocks.manifest.json`; the sidecar finds its tag and its file.
            case manifestBlock(String)
        }
        /// One of the replaced blocks, or a node inside one, as it is in the source.
        case existing(nodeId: String)
        /// `attrsFrom` copies the attributes of a replaced node, and `attrs` go on top of them.
        indirect case new(
            Kind, attrs: [String: String] = [:], attrsFrom: String? = nil, runs: [RichTextRun]? = nil,
            children: [ReplacementNode] = [])
        /// Source text of one whole block, such as a formula.
        case raw(markup: String)

        var jsonValue: JSONValue {
            switch self {
            case .existing(let nodeId):
                return .object(["kind": .string("existing"), "nodeId": .string(nodeId)])
            case .raw(let markup):
                return .object(["kind": .string("raw"), "markup": .string(markup)])
            case .new(let kind, let attrs, let attrsFrom, let runs, let children):
                var obj: [String: JSONValue] = switch kind {
                case .element(let tag): ["kind": .string("element"), "tag": .string(tag)]
                case .component(let tag, let path): ["kind": .string("component"), "tag": .string(tag), "componentPath": .string(path)]
                case .manifestBlock(let name): ["kind": .string("component"), "manifestBlock": .string(name)]
                }
                if !attrs.isEmpty { obj["attrs"] = .object(attrs.mapValues(JSONValue.string)) }
                if let attrsFrom { obj["attrsFrom"] = .string(attrsFrom) }
                if let runs { obj["runs"] = .array(runs.flatMap { wireRuns($0) }) }
                if !children.isEmpty { obj["children"] = .array(children.map(\.jsonValue)) }
                return .object(obj)
            }
        }
    }

    /// Builds the `replaceBlocks` message: `nodes` go in the place of `nodeIds`, which are siblings
    /// that follow each other. The reply's inverse is another `replaceBlocks`.
    public static func replaceBlocks(
        id: String,
        path: String,
        baseVersion: String,
        nodeIds: [String],
        nodes: [ReplacementNode]
    ) -> EditMessage {
        EditMessage(
            id: id,
            path: path,
            selector: nil,
            op: EditMessage.Op.replaceBlocks,
            component: .object([
                "path": .string(path),
                "baseVersion": .string(baseVersion),
                "nodeIds": .array(nodeIds.map(JSONValue.string)),
                "nodes": .array(nodes.map(\.jsonValue)),
            ]),
            value: nil
        )
    }

    /// Builds the `setDesignToken` message: patch `token`'s value in `global.css`'s light
    /// `:root` block. `path` must be `"src/styles/global.css"` — the sidecar hardcodes and
    /// validates this exact target, so callers always pass that literal, not the edited page's
    /// path.
    public static func setDesignToken(
        id: String,
        path: String,
        baseVersion: String,
        token: String,
        tokenValue: String
    ) -> EditMessage {
        EditMessage(
            id: id,
            path: path,
            selector: nil,
            op: EditMessage.Op.setDesignToken,
            component: .object([
                "path": .string(path),
                "baseVersion": .string(baseVersion),
                "token": .string(token),
                "tokenValue": .string(tokenValue),
            ]),
            value: nil
        )
    }

    /// Builds an `insertBlock` message from an explicit `NodeSpec` rather than a manifest name —
    /// the sibling of `insertBlock(id:path:baseVersion:parentId:index:manifestBlock:)` above, for
    /// callers that already have concrete node content (e.g. reinstating raw markup on undo, or
    /// inserting a plain element/slot the manifest doesn't know about).
    public static func insertBlockNode(
        id: String,
        path: String,
        baseVersion: String,
        parentId: String,
        index: Int,
        node: NodeSpec
    ) -> EditMessage {
        EditMessage(
            id: id,
            path: path,
            selector: nil,
            op: EditMessage.Op.insertBlock,
            component: .object([
                "path": .string(path),
                "baseVersion": .string(baseVersion),
                "parentId": .string(parentId),
                "index": .int(index),
                "node": node.jsonValue,
            ]),
            value: nil
        )
    }
}
