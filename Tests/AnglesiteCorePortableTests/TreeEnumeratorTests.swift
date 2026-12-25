import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Tree enumerator")
struct TreeEnumeratorTests {
    @Test("a skipped folder hides its own files only, and hidden names are left out")
    func skipsOneFolder() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tree-enumerator-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["a/one.md", "node_modules/x/two.js", "b/node_modules/three.js", "z/deep/four.md", ".astro/five.json", "z/.six"] {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }

        let enumerator = try #require(FileManager.default.treeEnumerator(at: root, includingPropertiesForKeys: nil))
        var seen: [String: Int] = [:]
        for case let url as URL in enumerator {
            seen[url.lastPathComponent] = enumerator.level
            if url.lastPathComponent == "node_modules" { enumerator.skipDescendants() }
        }
        #expect(seen.filter { $0.key != "node_modules" } == ["a": 1, "one.md": 2, "b": 1, "z": 1, "deep": 2, "four.md": 3])
    }

    @Test("a folder that isn't there has nothing in it")
    func missingFolder() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("no-\(UUID().uuidString)")
        let found = FileManager.default.treeEnumerator(at: missing, includingPropertiesForKeys: nil)?.allObjects ?? []
        #expect(found.isEmpty)
    }
}
