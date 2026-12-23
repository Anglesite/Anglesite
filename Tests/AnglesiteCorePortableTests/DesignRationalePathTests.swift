// The design rationale moved from `docs/DESIGN.md` to `docs/design-rationale.md` (#2555), so it is
// no longer confused with the site's `DESIGN.md` token file. Portable target, so these run on the
// Linux CI leg too.
import Testing
import Foundation
@testable import AnglesiteCore

@Suite("Design rationale path (#2555)")
struct DesignRationalePathTests {
    static func site(legacy: String?) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let docs = dir.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        if let legacy {
            try legacy.write(to: docs.appendingPathComponent("DESIGN.md"), atomically: true, encoding: .utf8)
        }
        return dir
    }

    static func apply(to dir: URL) -> AppliedDesign? {
        let input = DesignApplyInput(
            cssVars: [:], rationaleMarkdown: "# Your Design System\n\nNew.\n",
            brandSummary: "A test brand.", sourceLabel: "Test", recordsBrandEntry: false)
        return try? DesignApplyService.apply(input, to: dir).get()
    }

    static func exists(_ dir: URL, _ path: String) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent(path).path)
    }

    @Test("the rationale is written to docs/design-rationale.md")
    func newPath() throws {
        let dir = try Self.site(legacy: nil)
        let applied = try #require(Self.apply(to: dir))
        #expect(applied.writtenFiles.contains("docs/design-rationale.md"))
        #expect(!applied.writtenFiles.contains("docs/DESIGN.md"))
        #expect(Self.exists(dir, "docs/design-rationale.md"))
        #expect(!Self.exists(dir, "docs/DESIGN.md"))
    }

    @Test("Anglesite's own rationale at the old path is removed")
    func removesOwnLegacyFile() throws {
        let dir = try Self.site(legacy: "\r\n# Your Design System\r\n\r\nOld.\r\n")
        let applied = try #require(Self.apply(to: dir))
        #expect(!Self.exists(dir, "docs/DESIGN.md"))
        #expect(applied.writtenFiles.contains("docs/DESIGN.md"))
        let text = try String(contentsOf: dir.appendingPathComponent("docs/design-rationale.md"), encoding: .utf8)
        #expect(text.contains("New."))
    }

    @Test("an owner's own docs/DESIGN.md stays")
    func keepsOwnerFile() throws {
        let dir = try Self.site(legacy: "# Our design notes\n\nKeep me.\n")
        let applied = try #require(Self.apply(to: dir))
        #expect(Self.exists(dir, "docs/DESIGN.md"))
        #expect(!applied.writtenFiles.contains("docs/DESIGN.md"))
    }

    @Test("an apply with no rationale leaves the old file alone")
    func noRationaleNoRemoval() throws {
        let dir = try Self.site(legacy: "# Your Design System\n")
        let input = DesignApplyInput(
            cssVars: [:], rationaleMarkdown: nil, brandSummary: "A test brand.", sourceLabel: "Test", recordsBrandEntry: false)
        _ = try DesignApplyService.apply(input, to: dir).get()
        #expect(Self.exists(dir, "docs/DESIGN.md"))
    }

    @Test("the undo snapshot covers both paths")
    func snapshotPaths() {
        let input = DesignApplyInput(
            cssVars: [:], rationaleMarkdown: "# Your Design System\n", brandSummary: "x", sourceLabel: "Test")
        let paths = DesignApplyService.relativePaths(writtenBy: input)
        #expect(paths.contains("docs/design-rationale.md"))
        #expect(paths.contains("docs/DESIGN.md"))
    }
}
