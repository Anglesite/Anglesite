import Foundation
import Testing
@testable import AnglesiteCore

@Suite("The rules for text alignment in a site's global.css")
struct TextAlignmentRulesTests {
    @Test("an older site gets the rules at the end, one time, and keeps every other byte")
    func addsOnce() throws {
        for css in ["", ":root { --a: 1 }", "@import \"./look.css\";\n/* .text-center { } */\n.text-center-wide {}\n"] {
            let changed = try #require(TextAlignmentRules.adding(to: css))
            #expect(changed.hasPrefix(css))
            #expect(changed.hasSuffix("\n" + TextAlignmentRules.css))
            #expect(TextAlignmentRules.adding(to: changed) == nil)
        }
    }

    @Test("only an element with one of the four classes needs them")
    func needs() {
        #expect(TextAlignmentRules.isNeeded(by: "lead\n text-end"))
        #expect(!TextAlignmentRules.isNeeded(by: "text-centered md:text-center text-end-2"))
    }

    @Test("the template has the same rules")
    func templateHasThem() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let css = try String(contentsOf: root.appending(path: "Resources/Template/src/styles/global.css"), encoding: .utf8)
        #expect(css.contains(TextAlignmentRules.css))
        #expect(TextAlignmentRules.adding(to: css) == nil)
    }

    @Test("install writes the file of the site, and says so only the first time")
    func installs() throws {
        let site = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: site) }
        #expect(throws: (any Error).self) { try TextAlignmentRules.install(in: site) }
        let file = site.appending(path: DesignApplyService.globalCSSRelativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "body { margin: 0 }\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(try TextAlignmentRules.install(in: site) == DesignApplyService.globalCSSRelativePath)
        #expect(try String(contentsOf: file, encoding: .utf8).hasPrefix("body { margin: 0 }\n"))
        #expect(try TextAlignmentRules.install(in: site) == nil)
    }
}
