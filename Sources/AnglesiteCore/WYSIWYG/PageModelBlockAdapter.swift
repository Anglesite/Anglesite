import Foundation

/// Adapts the sidecar's `get_page_model` tree (`PageModel.Node`) into this feature's flat,
/// ID-indexed `BlockModel` (`WYSIWYGOps.swift`). See
/// `docs/superpowers/plans/2026-08-19-wysiwyg-sidecar-backed-transport.md`'s "Design decisions"
/// section for why every node (not just manifest-registered blocks) becomes a `BlockNode`, and
/// why all children collapse into a single `"default"` slot key.
public enum PageModelBlockAdapter {
    public static func adapt(_ pageModel: PageModel) -> BlockModel {
        var blocks: [BlockId: BlockNode] = [:]
        walk(pageModel.tree, into: &blocks)
        return BlockModel(
            path: pageModel.path,
            version: pageModel.version,
            rootIds: pageModel.tree.children.map(\.id),
            blocks: blocks)
    }

    private static func walk(_ node: PageModel.Node, into blocks: inout [BlockId: BlockNode]) {
        var props: [String: PropValue] = [:]
        for attr in node.attrs {
            props[attr.name] = attr.value.map(PropValue.string) ?? .null
        }
        // An element whose whole content `editText` can rewrite (#2393) is one text block: its
        // own tag (so the canvas can find it on the page), its full runs, and no child blocks —
        // its bold/italic/link children are part of its text, not blocks of their own. Only a
        // plain HTML element: a component (`<Button>Buy</Button>`) renders markup of its own that
        // stamping can't match by tag, and a manifest block keeps its own kind and inspector.
        if let runs = node.runs, node.kind == .element, node.block == nil {
            blocks[node.id] = BlockNode(
                id: node.id,
                kind: .text,
                componentName: node.tag ?? "",
                props: props,
                slots: [:],
                sourceSpan: [node.span.start ?? 0, node.span.end ?? 0],
                richText: runs.map(richTextRun),
                sourceLoc: node.loc,
                commentBefore: node.commentBefore)
            return
        }
        // A list item with lists in it is a text block too, and the lists are its children (#2831).
        if let runs = node.ownRuns, node.kind == .element {
            let lists = node.children.filter { $0.tag == "ul" || $0.tag == "ol" }
            blocks[node.id] = BlockNode(
                id: node.id,
                kind: .text,
                componentName: node.tag ?? "",
                props: props,
                slots: ["default": lists.map(\.id)],
                sourceSpan: [node.span.start ?? 0, node.span.end ?? 0],
                richText: runs.map(richTextRun),
                sourceLoc: node.loc,
                commentBefore: node.commentBefore)
            for list in lists { walk(list, into: &blocks) }
            return
        }
        blocks[node.id] = BlockNode(
            id: node.id,
            kind: blockKind(for: node),
            componentName: node.tag ?? "",
            props: props,
            slots: node.children.isEmpty ? [:] : ["default": node.children.map(\.id)],
            sourceSpan: [node.span.start ?? 0, node.span.end ?? 0],
            // A bare text node: the page model carries only a trimmed, cut-short snapshot, so a
            // single `.text` run is the most this can be. It still beats the old hardcoded `nil`,
            // which left `RichTextEditor`'s undo baseline (`rich-text.ts`) empty (#1602 item 1).
            richText: node.text.map { [RichTextRun(kind: .text, text: $0)] },
            manifestName: node.block?.name,
            sourceLoc: node.loc,
            componentPath: node.block?.manifestPath,
            textLocked: node.textEditable == false ? true : nil,
            commentBefore: node.commentBefore,
            commentInside: node.commentInside,
            math: node.math)
        for child in node.children {
            walk(child, into: &blocks)
        }
    }

    /// Nests one flat sidecar run the way the engine reads formatting back from the page
    /// (`runsFromElement` in `rich-text.ts`): the link outermost, then a ruby and a date, then the marks in
    /// their order, each formatted run wrapping the next. `ComponentStructureEditBuilder.wireRuns`
    /// flattens it back to the same marks, values and link.
    static func richTextRun(_ run: PageModel.TextRun) -> RichTextRun {
        var kinds = RichTextRun.Kind.marks.filter { run.marks.contains($0.rawValue) }
        if run.time != nil { kinds.insert(.time, at: 0) }
        if run.ruby != nil { kinds.insert(.ruby, at: 0) }
        if run.href != nil { kinds.insert(.link, at: 0) }
        if run.br { kinds.append(.lineBreak) }
        if run.wbr { kinds.append(.wordBreak) }
        if run.math != nil { kinds.append(.math) }
        func nest(_ kind: RichTextRun.Kind, around children: [RichTextRun]?) -> RichTextRun {
            RichTextRun(
                kind: kind, text: run.text, href: kind == .link ? run.href : nil,
                value: kind == .time ? run.time : kind == .ruby ? run.ruby : kind == .math ? run.math : nil,
                start: kind == .ruby ? run.rubyStart : nil, brackets: kind == .ruby ? run.rp : nil, children: children)
        }
        guard let innermost = kinds.popLast() else { return RichTextRun(kind: .text, text: run.text) }
        var nested = nest(innermost, around: nil)
        while let outer = kinds.popLast() { nested = nest(outer, around: [nested]) }
        return nested
    }

    private static func blockKind(for node: PageModel.Node) -> BlockKind {
        if node.block != nil { return .astro } // manifest-registered — the only case where "astro"/"custom-element" actually matters downstream; refine to .customElement if `node.block` ever carries a kind flag
        switch node.kind {
        case .fragment: return .fragment
        case .text: return .text
        case .element, .component, .slot, .expression: return .element
        }
    }
}
