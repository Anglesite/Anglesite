import Testing
import AnglesiteCore

/// #2831: a new block with no manifest name must not add an import of a file that isn't there.
struct InsertedBlockNodeTests {
    private func node(kind: BlockKind, _ name: String) -> JSONValue? {
        let content = BlockNodeContent(kind: kind, componentName: name, props: [:], slots: [:], sourceSpan: [0, 0])
        let op = Op.insertBlock(parentId: rootParentID, slot: "main", index: 0, newId: "new", block: content)
        let message = WYSIWYGOpTranslator.translate(op, requestId: "r", path: "src/pages/index.astro", baseVersion: "v", rootId: "n0")
        guard case .object(let component)? = message.component else { return nil }
        return component["node"]
    }

    @Test("a picture is one <img /> tag, with no import and no end tag", arguments: [BlockKind.astro, .element])
    func pictureIsMarkup(kind: BlockKind) {
        #expect(node(kind: kind, "img") == .object(["kind": .string("raw"), "markup": .string("<img />")]))
    }

    @Test("a lower-case name is an HTML tag, never an import", arguments: ["p", "section", "my-widget"])
    func lowercaseNameIsATag(name: String) {
        #expect(node(kind: .customElement, name) == .object(["kind": .string("element"), "tag": .string(name)]))
        #expect(node(kind: .astro, name) == .object(["kind": .string("element"), "tag": .string(name)]))
    }

    @Test("a component is imported from the site's components folder")
    func componentPathIsFromTheProjectRoot() {
        #expect(node(kind: .astro, "Hero") == .object([
            "kind": .string("component"), "tag": .string("Hero"), "componentPath": .string("src/components/Hero.astro"),
        ]))
    }
}
