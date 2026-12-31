import Foundation
import Testing
@testable import AnglesiteCore

/// A theme can bring fonts. A site has neither the files nor the rules that load them until it takes
/// the theme, so an apply adds both.
@Suite("Theme fonts")
struct ThemeFontTests {
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)

    private static func neon() throws -> Theme {
        try #require(ThemeCatalog.load(templateURL: template).theme(id: "neon"))
    }

    private static func apply(_ theme: Theme, to site: URL) throws -> AppliedDesign {
        try DesignApplyService.apply(DesignApplyInput(
            cssVars: theme.cssVars, rationaleMarkdown: nil, brandSummary: "x", sourceLabel: "x",
            recordsBrandEntry: false, theme: theme), to: site).get()
    }

    private static func fontRules(in css: String) -> Int { css.components(separatedBy: "@font-face").count - 1 }

    @Test("a site without the font gets the files and the rule, one time",
          arguments: ["astropaper", "astroplate", "astrowind", "cactus", "starfolio"])
    func addsTheFont(pack: String) throws {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("theme-font-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: site) }
        let css = site.appendingPathComponent("src/styles/global.css")
        try FileManager.default.createDirectory(at: css.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: Self.template.appendingPathComponent("packs/\(pack)/src/styles/global.css"), to: css)
        let rules = Self.fontRules(in: try String(contentsOf: css, encoding: .utf8))
        let neon = try Self.neon()
        let font = try #require(neon.fonts.first)

        let first = try Self.apply(neon, to: site)
        #expect(Set([font.file, font.license]).isSubset(of: first.writtenFiles), "so they are in the same commit")
        for path in [font.file, font.license] {
            #expect(FileManager.default.contentsEqual(
                atPath: site.appendingPathComponent(path).path,
                andPath: Self.template.appendingPathComponent(path).path))
        }
        #expect(Self.fontRules(in: try String(contentsOf: css, encoding: .utf8)) == rules + 1)

        let second = try Self.apply(neon, to: site)
        #expect(!second.writtenFiles.contains(font.file))
        #expect(Self.fontRules(in: try String(contentsOf: css, encoding: .utf8)) == rules + 1)
    }

    @Test("a family with two weights gets a rule for each, one time")
    func addsEachWeight() throws {
        let formal = try #require(ThemeCatalog.load(templateURL: Self.template).theme(id: "formal"))
        #expect(Set(formal.fonts.map(\.family)).count < formal.fonts.count, "the fixture needs a family with two weights")
        let once = formal.fonts.reduce(":root {}\n") { ThemeFiles.addingFontFace($1, to: $0) }
        #expect(Self.fontRules(in: once) == formal.fonts.count)
        #expect(formal.fonts.reduce(once) { ThemeFiles.addingFontFace($1, to: $0) } == once)
    }

    @Test("each font of the catalog is in the template, and its theme uses it")
    func filesExist() throws {
        for theme in try ThemeCatalog.load(templateURL: Self.template).themes {
            let look = try theme.look.map {
                try String(contentsOf: Self.template.appendingPathComponent($0), encoding: .utf8)
            } ?? ""
            for font in theme.fonts {
                #expect(look.contains("\"\(font.family)\"")
                    || theme.cssVars.contains { $0.key.hasPrefix("font-") && $0.value.contains(font.family) })
                for path in [font.file, font.license] {
                    #expect(FileManager.default.fileExists(atPath: Self.template.appendingPathComponent(path).path), "\(path)")
                }
            }
        }
    }
}
