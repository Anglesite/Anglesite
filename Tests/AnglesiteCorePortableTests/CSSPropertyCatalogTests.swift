import Foundation
import Testing
@testable import AnglesiteCore

@Suite("The list of CSS properties")
struct CSSPropertyCatalogTests {
    /// The file that ships in the app.
    private static let file = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/CSSProperties/properties.json")
    private let catalog: CSSPropertyCatalog

    init() throws {
        catalog = try CSSPropertyCatalog(data: Data(contentsOf: Self.file))
    }

    @Test("a property has its module, grammar and values")
    func property() throws {
        let width = try #require(catalog["width"])
        #expect(catalog.title(ofModule: width.module) == "Box Sizing")
        #expect(width.level == .standard)
        #expect(width.initialValue == "auto")
        #expect(!width.isInherited)
        #expect(width.keywords.contains("min-content"))
        #expect(width.kinds == [.length, .percentage])
        #expect(width.minimum == 0)
        #expect(width.specification.absoluteString.contains("#propdef-width"))
    }

    @Test("a shorthand has its longhands")
    func shorthand() throws {
        let padding = try #require(catalog["padding"])
        #expect(padding.longhands == ["padding-top", "padding-right", "padding-bottom", "padding-left"])
        #expect(padding.longhands.allSatisfy { catalog[$0]?.isShorthand == false })
    }

    @Test("an old name gives the property of today")
    func alias() {
        #expect(catalog["word-wrap"]?.name == "overflow-wrap")
        #expect(catalog["PADDING"]?.name == "padding")
        #expect(catalog["--color-text"] == nil)
        #expect(catalog["new-property"] == nil)
    }

    @Test("the colors, the inherited properties and the new ones are marked")
    func marks() {
        for name in ["color", "background-color", "border-top-color", "outline-color", "fill"] {
            #expect(catalog[name]?.kinds.contains(.color) == true, "\(name)")
        }
        #expect(catalog["color"]?.isInherited == true)
        #expect(catalog["gap"]?.level == .standard, "in all browsers, though its draft is not in the Snapshot")
        #expect(catalog["voice-family"]?.level == .draft, "in the Snapshot, but in no browser")
        #expect(catalog["white-space"]?.isInherited == true)
        #expect(catalog["transition-duration"]?.minimum == 0)
    }

    @Test("a search finds the exact name first, then a module, and no draft")
    func search() {
        #expect(catalog.search("  Color ").first?.name == "color")
        #expect(catalog.search("word-wrap").map(\.name) == ["overflow-wrap"])
        #expect(catalog.search("box model").contains { $0.name == "margin-top" })
        #expect(catalog.search("").isEmpty)
        #expect(catalog.properties.filter { $0.level == .draft }.allSatisfy { !catalog.search($0.name).contains($0) })
    }

    @Test("all but a few properties that an owner can add have a control")
    func controls() {
        let offered = catalog.properties.filter { $0.level != .draft }
        #expect(offered.count > 400)
        #expect(offered.filter { $0.keywords.isEmpty && $0.kinds.isEmpty }.map(\.name) == ["all"], "it has only the values that each property has")
    }
}
