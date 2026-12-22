import Foundation

/// The private pasteboard data for a cut block (#2316): what block Paste needs to put the block
/// back, children and text included. Cut also writes HTML and plain text (see
/// `WYSIWYGBlockClipboardWriter`), so other apps get a readable copy; only Anglesite reads this
/// type.
///
/// The markup comes from the sidecar's own reversal of the delete (`WireInverse`): its
/// `component.node` is `{kind: "raw", markup, imports?}`, the block's exact source text and the
/// component imports it needs (`anglesite-skills#475`). Paste sends both back as a raw insert, so
/// the sidecar adds any import the destination page lacks.
public struct WYSIWYGBlockClipboardPayload: Codable, Equatable, Sendable {
    /// The pasteboard type identifier. Plain string so `AnglesiteCore` needs no AppKit.
    public static let pasteboardType = "io.dwk.anglesite.wysiwyg-block"
    /// Bumped when the shape changes; `decode(_:)` refuses any other value.
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    /// The site the block was cut from. Paste refuses a block from another site: its markup can
    /// name components that site does not have, which would break the build.
    public var siteID: String?
    /// The block as Paste inserts it. `slots` is always empty (child ids from the old page mean
    /// nothing after a reparse); `markup`/`imports` carry the children instead.
    public var content: BlockNodeContent

    public init(siteID: String?, content: BlockNodeContent) {
        self.formatVersion = Self.currentFormatVersion
        self.siteID = siteID
        self.content = content
    }

    /// Builds the payload for a block that was just deleted by Cut. `deleteInverse` is the
    /// sidecar's reversal of that delete; when it carries raw markup, the payload uses it. When it
    /// does not (a transport with no server inverse, such as the stub), the payload keeps only
    /// the block's own fields, and Paste rebuilds the block the way Duplicate does.
    public static func cut(_ node: BlockNode, deleteInverse: WireInverse?, siteID: String?) -> Self {
        let raw = deleteInverse.flatMap(rawNode(in:))
        let content = BlockNodeContent(
            kind: node.kind, componentName: node.componentName, props: node.props,
            slots: [:], sourceSpan: node.sourceSpan, richText: node.richText,
            manifestName: node.manifestName, markup: raw?.markup, imports: raw?.imports)
        return Self(siteID: siteID, content: content)
    }

    /// Builds the payload for a node cut from the Component Editor outline (#2316). Unlike a
    /// canvas block, an outline node has no app-side fields to rebuild it from, so this needs the
    /// sidecar's raw delete reversal; `nil` without one.
    public static func cutNode(
        kind: BlockKind, componentName: String, deleteInverse: WireInverse, siteID: String?
    ) -> Self? {
        guard let raw = rawNode(in: deleteInverse) else { return nil }
        let content = BlockNodeContent(
            kind: kind, componentName: componentName, props: [:], slots: [:], sourceSpan: [0, 0],
            markup: raw.markup, imports: raw.imports)
        return Self(siteID: siteID, content: content)
    }

    /// Builds the payload for a node or block copied with Copy (#2316): the markup and imports the
    /// sidecar's `get_node_source` read, which have the same shape as a Cut's.
    public static func copied(
        kind: BlockKind, componentName: String, source: ComponentModelClient.NodeSource, siteID: String?
    ) -> Self {
        let imports = source.imports.flatMap { $0.isEmpty ? nil : $0 }
        let content = BlockNodeContent(
            kind: kind, componentName: componentName, props: [:], slots: [:], sourceSpan: [0, 0],
            markup: source.markup, imports: imports)
        return Self(siteID: siteID, content: content)
    }

    /// True when pasting this into the component at `componentPath` (project-relative) would put
    /// that component inside itself, which never ends when the page renders. Checks the imports
    /// by path only: an alias `specifier` can't be resolved here, and the sidecar doesn't follow
    /// one either.
    /// Direct self-use only, so Paste can be turned off up front. A pasted `<B />` whose `B.astro`
    /// already uses this component also loops: the sidecar refuses that insert with
    /// `nests-itself` (#2625), because only it can read the other components' imports.
    public func wouldNest(intoComponentAt componentPath: String) -> Bool {
        let target = Self.normalizedPath(componentPath)
        return content.imports?.contains { $0.componentPath.map(Self.normalizedPath) == target } ?? false
    }

    /// A project-relative path without a leading `./` or `/`, so two spellings compare equal.
    private static func normalizedPath(_ path: String) -> String {
        var path = Substring(path)
        while path.hasPrefix("./") { path = path.dropFirst(2) }
        while path.hasPrefix("/") { path = path.dropFirst() }
        return String(path)
    }

    /// The content to paste into `siteID`'s page, or `nil` when the block came from another site.
    public func content(forPasteInto siteID: String?) -> BlockNodeContent? {
        guard self.siteID == siteID else { return nil }
        return content
    }

    public func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    /// Reads pasteboard data. `nil` for data that does not decode or has another format version.
    public static func decode(_ data: Data) -> Self? {
        guard let payload = try? JSONDecoder().decode(Self.self, from: data),
              payload.formatVersion == currentFormatVersion else { return nil }
        return payload
    }

    /// The raw node of a delete's reversal (`insertBlock` with `node.kind == "raw"`), or `nil`.
    /// An `imports` entry that does not parse is dropped; the sidecar refuses a bad one anyway.
    static func rawNode(in inverse: WireInverse) -> (markup: String, imports: [ComponentStructureEditBuilder.RawImport]?)? {
        guard inverse.op == "insertBlock",
              case .object(let component) = inverse.component,
              case .object(let node)? = component["node"],
              case .string("raw")? = node["kind"],
              case .string(let markup)? = node["markup"] else { return nil }
        var imports: [ComponentStructureEditBuilder.RawImport]?
        if case .array(let entries)? = node["imports"] {
            let parsed = entries.compactMap(ComponentStructureEditBuilder.RawImport.init(json:))
            imports = parsed.isEmpty ? nil : parsed
        }
        return (markup, imports)
    }
}
