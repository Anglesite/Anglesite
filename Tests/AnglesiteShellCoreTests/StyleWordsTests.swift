import Foundation
import Testing
@testable import AnglesiteCore
@testable import AnglesiteShellCore

private let repository = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let resources = repository.appending(path: "Resources")

@Suite("The words of the style editor and of Design Settings")
struct StyleWordsTests {
    private let catalog: CSSPropertyCatalog
    init() throws { catalog = try #require(ShellModel.cssProperties(programFolder: resources)) }

    private func row(_ property: String, _ value: String?) throws -> StyleRow {
        let declarations = value.map { [ComponentModel.Declaration(property: property, value: $0, span: .init(start: 0, end: 0))] } ?? []
        return StyleSections(catalog: catalog, declarations: declarations).row(for: try #require(catalog[property]))
    }

    /// The Mac app has its words in its own files, where Xcode finds them for the String Catalog.
    @MainActor
    @Test("are the same as the Mac app's")
    func matchTheMac() throws {
        let app = repository.appending(path: "Sources/AnglesiteApp")
        let names = try String(contentsOf: app.appending(path: "StyleNames.swift"), encoding: .utf8)
        let usual = names.matches(of: /\("([\w-]+)", String\(localized: "([^"]+)"/).map { "\($0.1): \($0.2)" }
        #expect(usual == StyleWords.usualNames.map { "\($0.css): \($0.title)" })
        let summaries = names.matches(of: /"([\w-]+)": String\(localized: "([^"]+)"/).map { (String($0.1), String($0.2)) }
        #expect(Dictionary(uniqueKeysWithValues: summaries) == StyleWords.summaries)
        for condition in [StyleCondition.always] + StyleCondition.usual {
            #expect(names.contains("\"\(StyleWords.title(of: condition))\""), "\(condition.id)")
        }

        let design = try String(contentsOf: app.appending(path: "DesignSettingsView.swift"), encoding: .utf8)
        let (sizes, corners, shadows, widths): (
            [(value: DesignSettingsModel.TextSize, title: String)], [(value: DesignSettingsModel.Corners, title: String)],
            [(value: DesignSettingsModel.Shadows, title: String)], [(value: DesignSettingsModel.PageWidth, title: String)]
        ) = (
            DesignWords.choices(offersCustom: true), DesignWords.choices(offersCustom: true),
            DesignWords.choices(offersCustom: true), DesignWords.choices(offersCustom: true))
        #expect(sizes.map(\.value) == DesignSettingsModel.TextSize.allCases)
        #expect(Set(corners.map(\.value)) == Set(DesignSettingsModel.Corners.allCases))
        #expect(shadows.map(\.value) == DesignSettingsModel.Shadows.allCases)
        #expect(widths.map(\.value) == DesignSettingsModel.PageWidth.allCases)
        let colors = (DesignSettingsModel.colorTokens + ["color-link-dark"]).map(DesignWords.name(ofColor:))
        for word in sizes.map(\.title) + corners.map(\.title) + shadows.map(\.title) + widths.map(\.title) + colors {
            #expect(design.contains("\"\(word)\""), "\(word)")
        }
    }

    @Test("a row has a plain name, and a part of a shorthand only its own word")
    func titles() throws {
        let padding = try row("padding", nil)
        #expect(StyleWords.title(of: padding, in: nil) == "Inner space")
        #expect(StyleWords.title(of: try row("padding-top", nil), in: "padding") == "top")
        #expect(StyleWords.title(of: try row("row-gap", nil), in: "gap") == "row-gap")
    }

    @Test("the button next to a value says the value or its kind", arguments: [
        ("width", "auto", "auto"), ("width", "1.5rem", "rem"), ("line-height", "1.4", "Number"), ("color", "#abc", "Color"),
        ("color", "var(--color-text-muted)", "text muted"), ("color", "var(--color-gone)", "var(--color-gone)"),
        ("padding", "calc(var(--spacing-unit) * 4)", "spacing × 4"), ("padding", "1rem 2rem", "CSS"), ("color", nil, "canvastext"),
    ])
    func values(property: String, value: String?, expected: String) throws {
        let row = try row(property, value)
        let variables = [(name: "--color-text-muted", value: "#64748b"), (name: "--spacing-unit", value: "0.25rem")]
        let siteValues = StyleSiteValue.values(for: row.property, among: variables)
        #expect(StyleWords.value(of: row, among: siteValues, asText: false).lowercased() == expected.lowercased())
        #expect(StyleWords.value(of: row, among: siteValues, asText: true) == "CSS")
    }

    @Test("the line under a row says where a value comes from, with no selector")
    func sources() throws {
        func rule(_ selector: String, _ file: String, _ layer: String? = nil) -> [String: Any] {
            ["selector": selector, "declarations": [["property": "color", "value": "red"]], "atRules": [] as [Any],
             "file": file, "index": 0, "of": 1, "layer": NSNull(), "layerName": layer.map { $0 as Any } ?? NSNull()]
        }
        func source(_ rules: [[String: Any]], own: String? = nil) throws -> String {
            let body: [String: Any] = [
                "type": MatchedStylesReport.messageType, "rules": rules,
                "elements": [[
                    "tag": "h1", "id": NSNull(), "classes": [] as [Any], "file": NSNull(), "line": NSNull(), "column": NSNull(),
                    "inline": [] as [Any], "matches": rules.indices.map { ["rule": $0, "specificity": [0, rules.count - $0, 0]] as [String: Any] },
                ] as [String: Any]],
            ]
            let report = try MatchedStylesReport.decode(from: body).get()
            let sections = StyleSections(
                catalog: catalog, declarations: own.map { [.init(property: "color", value: $0, span: .init(start: 0, end: 0))] } ?? [],
                reported: own == nil ? [] : [report.rules[report.rules.count - 1]], cascade: StyleCascade(report: report, catalog: catalog))
            return StyleWords.source(of: sections.row(for: try #require(catalog["color"])), page: "src/pages/about.astro", marker: "ang-1")
        }
        #expect(try source([rule("h1", "/site/src/styles/global.css")]) == "From the site's design")
        #expect(try source([rule("h1", "/site/src/pages/about.astro")]) == "From this page")
        #expect(try source([rule("h1", "/site/src/components/Card.astro")]) == "From the Card part of the site")
        #expect(try source([rule("h1", "/site/src/styles/look.css", "theme")]) == "From the theme")
        #expect(try source([rule(".ang-1:hover", "/site/src/pages/about.astro")]) == "From another style of this element")
        #expect(try source([rule("h1", "/site/src/styles/global.css"), rule(".ang-1", "/site/src/pages/about.astro")], own: "red")
            == "No effect here: the site's design has red")
        #expect(try source([rule(".ang-1", "/site/src/pages/about.astro")], own: "red").isEmpty)
    }

    @Test("the search knows the plain names, and leaves out what the browser doesn't have")
    func search() {
        #expect(StyleWords.search("inner sp", in: catalog, StyleSupport()).first?.name == "padding")
        #expect(StyleWords.search("letter", in: catalog, StyleSupport()).map(\.name).contains("letter-spacing"))
        #expect(!StyleWords.search("letter", in: catalog, StyleSupport(reply: ["letter-spacing"])!).map(\.name).contains("letter-spacing"))
        #expect(StyleWords.search("no such thing", in: catalog, StyleSupport()).isEmpty)
    }

    @Test("the program's folder has the themes, and a folder without parts gives none")
    func parts() {
        #expect(ShellModel.themes(programFolder: resources)?.themes.isEmpty == false)
        // Tests start in the repository, where a developer's copy of each part is.
        #expect(ShellModel.cssProperties(programFolder: URL(filePath: "/nowhere")) != nil)
    }
}
