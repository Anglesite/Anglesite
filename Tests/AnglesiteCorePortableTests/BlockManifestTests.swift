import AnglesiteCore
import Foundation
import Testing

/// #2831: the site's own blocks, for the `/` menu, the Insert menu and the block palette.
struct BlockManifestTests {
    private func manifest(_ modules: String) throws -> BlockManifest {
        try BlockManifest(data: Data(#"{"schemaVersion":"anglesite-block-manifest/1","modules":[\#(modules)]}"#.utf8))
    }

    @Test("reads a block with its name, its description and its fields")
    func reads() throws {
        let manifest = try manifest(#"""
        {"path":"src/components/Card.astro","export":"Card","kind":"astro","name":"Card","description":"A box.","icon":null,
         "propEditors":[{"prop":"imageAlt","editor":"text"},{"prop":"image","editor":"image"},{"prop":"tone","editor":"select","options":["a","b"]},
                        {"prop":"open","editor":"boolean"},{"prop":"items","editor":"array"}],
         "slots":["default"],"placement":{"allowedParents":null}},
        {"path":"src/x.js","export":"x-star","kind":"custom-element","name":"Star"}
        """#)
        #expect(manifest.blocks == [
            .init(
                path: "src/components/Card.astro", componentName: "Card", name: "Card", details: "A box.",
                props: [
                    .init(name: "imageAlt", label: "Image Alt", kind: .text),
                    .file(name: "image", label: "Image", fileKind: .image),
                    .init(name: "tone", label: "Tone", kind: .enumeration, enumOptions: ["a", "b"]),
                    .init(name: "open", label: "Open", kind: .boolean),
                ],
                holdsBlocks: true),
            .init(path: "src/x.js", componentName: "x-star", kind: .customElement, name: "Star"),
        ])
    }

    @Test("a bad entry, or a second one with the same name, doesn't lose the others")
    func skipsBadEntries() throws {
        let manifest = try manifest(#"""
        {"name":"No path"}, 7, {"path":"a.astro","export":"A","name":"A"}, {"path":"b.astro","export":"B","name":"A"},
        {"path":"c.astro","export":"C","name":"C","slots":"default"}, {"path":"d.astro","export":"D","name":"D"}
        """#)
        #expect(manifest.blocks.map(\.componentName) == ["A", "D"])
    }

    @Test("a site with no manifest has no blocks of its own, and a broken file is an error")
    func missingAndBroken() throws {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: site) }
        #expect(try BlockManifest.load(siteDirectory: site).blocks.isEmpty)
        try Data("{".utf8).write(to: site.appendingPathComponent(BlockManifest.fileName))
        #expect(throws: (any Error).self) { try BlockManifest.load(siteDirectory: site) }
    }
}
