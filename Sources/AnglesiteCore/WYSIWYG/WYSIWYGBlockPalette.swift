import Foundation

/// One block that the owner can add to a page (#2831). The `/` menu, the Insert menu, the **+** button
/// and the block palette all show the same list of these, and VoiceOver uses their names.
public struct WYSIWYGBlockPaletteEntry: Identifiable, Equatable, Sendable {
    /// The parts of the list, in the order that the menus show them.
    public enum Group: CaseIterable, Sendable {
        case text, block, effect
    }

    public var item: WYSIWYGSlashMenuItem
    public var group: Group
    /// One sentence on what the block is, for the palette.
    public var details: String
    /// The fields that the inspector shows for it.
    public var props: [WYSIWYGPropDescriptor]

    public init(item: WYSIWYGSlashMenuItem, group: Group, details: String = "", props: [WYSIWYGPropDescriptor] = []) {
        self.item = item
        self.group = group
        self.details = details
        self.props = props
    }

    public var id: String { item.id }
    public var displayName: String { item.title }
    public var componentName: String { item.block.componentName }
}

/// Makes the list: the text blocks, a picture, then the blocks of the site's own manifest. An owner's
/// note is on the template's pages only, so it isn't in the list.
public enum WYSIWYGBlockPalette {
    /// The block that shows one of the owner's forms (#2946).
    public static let formComponent = "SiteForm"

    /// - Parameters:
    ///   - text: The text blocks.
    ///   - image: The picture.
    ///   - manifest: The site's own list of blocks.
    ///   - forms: The site's forms. There is one block for each, because a form block with no form shows
    ///     nothing.
    public static func entries(
        text: [WYSIWYGSlashMenuItem], image: WYSIWYGSlashMenuItem, manifest: BlockManifest, forms: [SiteForm] = []
    ) -> [WYSIWYGBlockPaletteEntry] {
        let components = manifest.blocks
            .filter { !inlineComponents.contains($0.componentName) && $0.componentName != "OwnerNote" }
            .flatMap { block in
                block.componentName == formComponent
                    ? forms.filter(\.isComplete).map { entry(for: block, form: $0, of: forms) } : [entry(for: block, in: manifest)]
            }
        return text.map { .init(item: $0, group: .text) }
            + [.init(item: image, group: .block, props: imageProps)]
            + components.filter { $0.group == .block } + components.filter { $0.group == .effect }
    }

    /// The fields of a block that is on the page. A site with an old manifest, or none, can have a block
    /// that isn't in the list.
    public static func props(of componentName: String, in entries: [WYSIWYGBlockPaletteEntry]) -> [WYSIWYGPropDescriptor] {
        entries.first { $0.componentName == componentName }?.props ?? knownProps[componentName] ?? []
    }

    /// The player for a sound or video file that was dropped on the page (#2366). With no such block in
    /// the site, the sidecar refuses it, and the owner sees why.
    public static func mediaPlayer(for kind: WYSIWYGMediaFileKind) -> WYSIWYGBlockPaletteEntry? {
        let (component, name): (String, String)
        switch kind {
        case .audio: (component, name) = ("AudioPlayer", "Audio Player")
        case .video: (component, name) = ("VideoPlayer", "Video Player")
        case .captions, .image: return nil
        }
        return entry(for: .init(path: "src/components/\(component).astro", componentName: component, name: name), in: .init(blocks: []))
    }

    /// The page model calls each block of the manifest `.astro`, and the engine pairs a new block with the
    /// one in the answer by its kind, so a custom element is `.astro` here too.
    private static func entry(for block: BlockManifest.Block, in manifest: BlockManifest) -> WYSIWYGBlockPaletteEntry {
        let isEffect = block.path.hasPrefix("src/components/effects/")
        return .init(
            item: .init(
                id: block.name, title: block.name,
                symbolName: isEffect ? "sparkles" : block.kind == .customElement ? "puzzlepiece" : "square.on.square",
                block: .init(
                    kind: .astro, componentName: block.componentName, manifestName: block.name,
                    children: startingContent(of: block, in: manifest))),
            group: isEffect ? .effect : .block, details: block.details, props: props(of: block))
    }

    /// The block that shows `form`. The inspector offers the others.
    private static func entry(for block: BlockManifest.Block, form: SiteForm, of forms: [SiteForm]) -> WYSIWYGBlockPaletteEntry {
        .init(
            item: .init(
                id: "\(block.name) \(form.id)", title: form.name, keywords: [block.name], symbolName: "list.bullet.rectangle",
                block: .init(
                    kind: .astro, componentName: block.componentName, manifestName: block.name,
                    props: ["form": .string(form.id)])),
            group: .block, details: block.details,
            props: [.init(name: "form", label: "Form", kind: .enumeration, enumOptions: forms.filter(\.isComplete).map(\.id))])
    }

    // MARK: - What a new block has in it

    /// A new block that holds others starts with one, so that there is a place to type.
    private static func startingContent(
        of block: BlockManifest.Block, in manifest: BlockManifest
    ) -> [WYSIWYGSlashMenuItem.Block] {
        /// A block of a set, such as a tab, when the site has it.
        func part(_ componentName: String) -> [WYSIWYGSlashMenuItem.Block] {
            guard let part = manifest.blocks.first(where: { $0.componentName == componentName }) else { return [] }
            return [.init(
                kind: .astro, componentName: componentName, manifestName: part.name,
                children: part.holdsBlocks ? [.init(kind: .text, componentName: "p")] : [])]
        }
        guard block.holdsBlocks else { return [] }
        switch block.componentName {
        case "Tabs": return part("Tab") + part("Tab")
        case "CardGrid": return part("Card") + part("Card")
        case "Gallery": return part("GalleryImage")
        case "Steps": return [.init(kind: .text, componentName: "li")]
        case "AudioPlayer", "VideoPlayer": return [] // The place in them is for a transcript.
        default: return [.init(kind: .text, componentName: "p")]
        }
    }

    /// Blocks that go in a line of text, so they can't stand by themselves on a page.
    private static let inlineComponents: Set = ["Badge"]

    // MARK: - Fields

    private static let imageProps: [WYSIWYGPropDescriptor] = [
        .init(name: "src", label: "Source", kind: .text),
        .init(name: "alt", label: "Alt Text", kind: .imageDescription),
    ]

    /// The manifest's fields, or better ones for the template's own blocks: the manifest has no default
    /// values, no theme colors and only the names from the code as labels.
    private static func props(of block: BlockManifest.Block) -> [WYSIWYGPropDescriptor] {
        // Not a field that this site's version of the block doesn't have.
        let known = (knownProps[block.componentName] ?? []).filter { prop in
            block.props.isEmpty || block.props.contains { $0.name == prop.name }
        }
        return known.isEmpty ? block.props : known
    }

    private static let knownProps: [String: [WYSIWYGPropDescriptor]] = [
        "img": imageProps,
        // A screen reader says it, so that a visitor can tell this navigation from the site's menu.
        "nav": [.init(name: "aria-label", label: "Name", kind: .text)],
        // The defaults are those of the HTML standard.
        "progress": [
            .init(name: "value", label: "Value", kind: .number, defaultValue: "0"),
            .init(name: "max", label: "Maximum", kind: .number, defaultValue: "1"),
        ],
        "meter": [
            .init(name: "value", label: "Value", kind: .number, defaultValue: "0"),
            .init(name: "min", label: "Minimum", kind: .number, defaultValue: "0"),
            .init(name: "max", label: "Maximum", kind: .number, defaultValue: "1"),
        ],
        "Callout": [
            .init(
                name: "variant", label: "Kind", kind: .enumeration, enumOptions: ["note", "tip", "warning", "danger"],
                defaultValue: "note"),
            .init(name: "title", label: "Title", kind: .text),
        ],
        // #2366: the files are chosen, not typed. The app copies each into the site and sets the prop.
        "AudioPlayer": [
            .file(name: "src", label: "Sound File", fileKind: .audio),
            .init(name: "title", label: "Title", kind: .text),
            .init(name: "download", label: "Show Download Link", kind: .boolean),
        ],
        "VideoPlayer": [
            .file(name: "src", label: "Video File", fileKind: .video),
            .init(name: "title", label: "Title", kind: .text),
            .file(name: "poster", label: "Poster Picture", fileKind: .image),
            .file(name: "captions", label: "Captions File", fileKind: .captions),
            .init(name: "captionsLanguage", label: "Captions Language", kind: .language),
        ],
        "Drawing": [
            .file(name: "src", label: "Drawing File", fileKind: .image),
            .init(name: "description", label: "Description", kind: .text),
            .init(name: "decorative", label: "Only Decoration", kind: .boolean),
            .init(name: "caption", label: "Caption", kind: .text),
        ],
        // #2944. The defaults are the ones of `Embed.astro` and `embed-frame.ts`.
        "Embed": [
            .init(name: "src", label: "Address or Embed Code", kind: .embedAddress),
            .init(name: "title", label: "Title", kind: .text),
            .init(name: "height", label: "Height", kind: .number, defaultValue: "480", step: 20),
            .init(name: "load", label: "Load It", kind: .embedLoading, enumOptions: ["scroll", "button", "link"], defaultValue: "scroll"),
        ],
        // The first 3D scene (docs/superpowers/specs/2026-12-24-3d-scenes-design.md). The defaults are
        // `RaisedSign.astro`'s own. With no words set, the sign shows the site's name.
        "RaisedSign": [
            .init(name: "text", label: "Words", kind: .text),
            .init(name: "wall", label: "Wall Color", kind: .themeColor, defaultValue: "primary"),
            .init(name: "letters", label: "Letter Color", kind: .themeColor, defaultValue: "background", readableOn: "wall"),
            .init(
                name: "depth", label: "Letter Height", kind: .enumeration, enumOptions: ["low", "medium", "high"],
                defaultValue: "medium"),
        ],
    ]
}

extension WYSIWYGSlashMenuItem.Block {
    /// The block with its new blocks inside it, for `Op.replaceBlocks`, with a new id for each.
    func newBlock(props: [String: PropValue] = [:]) -> NewBlock {
        NewBlock(
            BlockNode(
                id: UUID().uuidString, kind: kind, componentName: componentName, props: self.props.merging(props) { $1 }, slots: [:], sourceSpan: [0, 0],
                richText: kind == .text ? runs : nil, manifestName: manifestName),
            children: children.map { $0.newBlock() })
    }

    /// The block by itself, for `Op.insertBlock`. A plain tag, such as a list or a table, brings what is
    /// in it as markup. A component starts empty.
    ///
    /// - Parameter props: More of its properties. One that the block has already gets the new value.
    /// - Returns: The content of the operation.
    public func content(props: [String: PropValue] = [:]) -> BlockNodeContent {
        BlockNodeContent(
            kind: kind, componentName: componentName, props: self.props.merging(props) { $1 }, slots: [:], sourceSpan: [0, 0],
            manifestName: manifestName, markup: manifestName == nil && (!children.isEmpty || text != nil || math != nil) ? markup(adding: props) : nil)
    }

    private func markup(adding props: [String: PropValue] = [:]) -> String {
        let attributes = self.props.merging(props) { $1 }.sorted { $0.key < $1.key }.compactMap { name, value in
            WYSIWYGOpTranslator.stringValue(value).map { " \(name)=\"\(Self.escaped($0))\"" }
        }
        let start = "<\(componentName)\(attributes.joined())"
        if WYSIWYGOpTranslator.voidTags.contains(componentName) { return "\(start) />" }
        return "\(start)>\(math ?? Self.escaped(text ?? ""))\(children.map { $0.markup() }.joined())</\(componentName)>"
    }

    /// For text and for a value between quotation marks in an Astro file, where `{` starts code.
    private static func escaped(_ text: String) -> String {
        [("&", "&amp;"), ("<", "&lt;"), (">", "&gt;"), ("\"", "&quot;"), ("{", "&#123;"), ("}", "&#125;")]
            .reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}

// MARK: - Where a new block goes

extension BlockModel {
    /// Adds a new block at `place`. With blocks in it, it goes in together with the block next to it,
    /// which stays as it is: that change is the one that can carry more than one new block.
    public func inserting(_ block: WYSIWYGSlashMenuItem.Block, at place: Place) -> Op {
        let siblings = children(of: place.parentId, slot: place.slot)
        let props: [String: PropValue] = place.slotName.map { ["slot": .string($0)] } ?? [:]
        // The sidecar can't keep bare text as a block of its own.
        let neighbors = [place.index - 1, place.index].filter { index in
            guard siblings.indices.contains(index), let block = blocks[siblings[index]] else { return false }
            return !(block.kind == .text && block.componentName.isEmpty)
        }
        guard !block.children.isEmpty, let next = neighbors.first, let neighbor = blocks[siblings[next]] else {
            return .insertBlock(
                parentId: place.parentId, slot: place.slot, index: place.index, newId: UUID().uuidString, block: block.content(props: props))
        }
        let isAfter = next < place.index
        let stays = NewBlock(neighbor, existing: true), new = block.newBlock(props: props)
        return .replaceBlocks(
            parentId: place.parentId, slot: place.slot, removed: [neighbor], inserted: isAfter ? [stays, new] : [new, stays])
    }

    public struct Place: Equatable, Sendable {
        public var parentId: ParentRef
        public var slot: String
        public var index: Int
        /// The layout's named slot that the block goes in, as its `slot` attribute says.
        public var slotName: String?

        public init(parentId: ParentRef, slot: String, index: Int, slotName: String? = nil) {
            self.parentId = parentId
            self.slot = slot
            self.index = index
            self.slotName = slotName
        }
    }

    public func place(of id: BlockId) -> Place? {
        if let index = rootIds.firstIndex(of: id) { return Place(parentId: rootParentID, slot: "main", index: index) }
        for (parentId, node) in blocks {
            for (slot, children) in node.slots {
                if let index = children.firstIndex(of: id) { return Place(parentId: parentId, slot: slot, index: index) }
            }
        }
        return nil
    }

    /// Where a new block goes: after the selected one, or at the end of the page (#2831).
    ///
    /// A list and a table hold only their own parts, and a paragraph or a label only text, so there it
    /// goes after them. A caption is the last thing in its figure. Nothing can stand beside
    /// a block that the page shows only sometimes or many times (`{open && <p>…</p>}`): such a parent has
    /// no tag of its own, and the new block goes after the whole of it.
    public func placeForNewBlock(after selected: BlockId?) -> Place {
        let body = pageBody
        guard let selected, selected != body?.id, var block = blocks[selected], var place = place(of: selected) else {
            guard let body else { return Place(parentId: rootParentID, slot: "main", index: rootIds.count) }
            let slot = body.slots["default"] == nil ? body.slots.keys.sorted().first ?? "default" : "default"
            return Place(parentId: body.id, slot: slot, index: body.slots[slot]?.count ?? 0)
        }
        while let parent = blocks[place.parentId], parent.componentName.isEmpty || Self.holdsOwnKind.contains(parent.componentName)
                || Self.listParts.contains(block.componentName),
              let outer = self.place(of: parent.id) {
            place = outer
            block = parent
        }
        place.index += 1
        if case .string(let slot)? = block.props["slot"] { place.slotName = slot }
        return place
    }

    /// The layout around the whole page, such as `<BaseLayout>`. What comes after it is outside the
    /// page's `<body>`, or not shown at all. A page can also have its own `<html>`.
    private var pageBody: BlockNode? {
        let roots = rootIds.compactMap { blocks[$0] }.filter { !["", "style", "script"].contains($0.componentName) }
        guard roots.count == 1, let root = roots.first, root.manifestName == nil else { return nil }
        if root.componentName == "html" {
            return root.slots.values.joined().lazy.compactMap { blocks[$0] }.first { $0.componentName == "body" }
        }
        let isEmpty = root.slots.values.allSatisfy(\.isEmpty)
        // With nothing in it, only its name tells a layout from a component such as `<Hero />`.
        return root.componentName.first?.isUppercase == true && (!isEmpty || root.componentName.hasSuffix("Layout")) ? root : nil
    }

    private static let holdsOwnKind: Set = [
        "ul", "ol", "li", "dl", "table", "thead", "tbody", "tfoot", "tr", "menu", "picture", "select", "hgroup",
        "p", "h1", "h2", "h3", "h4", "h5", "h6", "pre", "button", "label", "summary", "legend",
    ]
    /// Also when a component is the list: the template's `Steps` holds `<li>`.
    private static let listParts: Set = ["li", "dt", "dd", "caption", "thead", "tbody", "tfoot", "tr", "th", "td", "figcaption"]
}
