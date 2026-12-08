import Foundation
import Testing
@testable import AnglesiteCore

/// #2330: an accepted assistant theme is one ⌘Z step only if the snapshot covers every file the
/// theme writes. These pin `relativePaths(writtenBy:)` to what `apply` actually writes.
@Suite("DesignApplyService.relativePaths")
struct DesignApplyPathsTests {
    private func makeSite() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let styles = root.appendingPathComponent("src/styles")
        try FileManager.default.createDirectory(at: styles, withIntermediateDirectories: true)
        try ":root {\n  --a: 1;\n}\n".write(to: styles.appendingPathComponent("global.css"), atomically: true, encoding: .utf8)
        return root
    }

    @Test("lists every file apply writes, for a full input")
    func fullInput() throws {
        let root = try makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let input = DesignApplyInput(
            cssVars: ["--a": "2"], rationaleMarkdown: "# Why", brandSummary: "Warm", sourceLabel: "test",
            designContextMarkdown: "design", productContextMarkdown: "product")

        let paths = DesignApplyService.relativePaths(writtenBy: input)
        guard case .success(let applied) = DesignApplyService.apply(input, to: root) else {
            Issue.record("apply failed")
            return
        }
        #expect(Set(applied.writtenFiles).isSubset(of: Set(paths)))
        #expect(Set(paths) == Set(applied.writtenFiles))
    }

    @Test("skips the stylesheet and documents the input leaves out")
    func minimalInput() {
        let input = DesignApplyInput(cssVars: [:], rationaleMarkdown: nil, brandSummary: "Warm", sourceLabel: "test")
        #expect(DesignApplyService.relativePaths(writtenBy: input) == ["docs/brand.md"])
    }

    @Test("applying the same design again doesn't repeat its brand entry")
    func brandEntryNotRepeated() throws {
        let root = try makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let input = DesignApplyInput(cssVars: ["--a": "2"], rationaleMarkdown: nil, brandSummary: "Warm and plain.", sourceLabel: "Built-in theme: Warm")

        _ = DesignApplyService.apply(input, to: root)
        _ = DesignApplyService.apply(input, to: root)

        let brand = try String(contentsOf: root.appendingPathComponent("docs/brand.md"), encoding: .utf8)
        #expect(brand.components(separatedBy: "Warm and plain.").count == 2)
    }
}
