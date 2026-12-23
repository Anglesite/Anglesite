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
        // A rationale from before #2555 at the old path, which the apply removes.
        let docs = root.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try "# Your Design System\n".write(to: docs.appendingPathComponent("DESIGN.md"), atomically: true, encoding: .utf8)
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
        #expect(DesignApplyService.relativePaths(writtenBy: input) == ["docs/brand.md", "AGENTS.md"])
    }

    @Test("writes the AGENTS.md pointer, but never over the owner's own AGENTS.md (#2555)")
    func agentPointer() throws {
        let root = try makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let input = DesignApplyInput(cssVars: [:], rationaleMarkdown: nil, brandSummary: "Warm", sourceLabel: "test")
        let agentsURL = root.appendingPathComponent("AGENTS.md")

        guard case .success(let first) = DesignApplyService.apply(input, to: root) else {
            Issue.record("apply failed")
            return
        }
        #expect(first.writtenFiles.contains("AGENTS.md"))
        let generated = try String(contentsOf: agentsURL, encoding: .utf8)
        #expect(generated == AgentContextDocument.render())
        #expect(generated.contains("`DESIGN.md`"))

        #expect(!GeneratedDesignDocument.isOwned(generated))

        // An agent adds a note: the next apply leaves the file as it is.
        let noted = generated + "- Run `npm run check` before you commit.\n"
        try noted.write(to: agentsURL, atomically: true, encoding: .utf8)
        guard case .success(let again) = DesignApplyService.apply(input, to: root) else {
            Issue.record("apply failed")
            return
        }
        #expect(!again.writtenFiles.contains("AGENTS.md"))
        #expect(try String(contentsOf: agentsURL, encoding: .utf8) == noted)

        try "# Our own agent rules\n".write(to: agentsURL, atomically: true, encoding: .utf8)
        guard case .success(let second) = DesignApplyService.apply(input, to: root) else {
            Issue.record("apply failed")
            return
        }
        #expect(!second.writtenFiles.contains("AGENTS.md"))
        #expect(second.skippedNotices.isEmpty)
        #expect(try String(contentsOf: agentsURL, encoding: .utf8) == "# Our own agent rules\n")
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
