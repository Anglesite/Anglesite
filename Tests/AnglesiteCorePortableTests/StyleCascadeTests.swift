import Foundation
import Testing
@testable import AnglesiteCore

/// Builds the message body of `anglesite:matched-styles`, as JavaScript gives it.
private func body(rules: [[String: Any]], elements: [[String: Any]]) -> [String: Any] {
    [
        "type": "anglesite:matched-styles",
        "rules": rules.map {
            let more = ["atRules": [], "file": NSNull(), "index": 0, "of": 1, "layer": NSNull(), "layerName": NSNull()] as [String: Any]
            return $0.merging(more) { given, _ in given }
        },
        "elements": elements.map {
            let more = [
                "tag": "p", "id": NSNull(), "classes": [], "file": NSNull(), "line": NSNull(), "column": NSNull(), "inline": [],
            ] as [String: Any]
            return $0.merging(more) { given, _ in given }
        },
    ]
}

private func rule(_ selector: String, _ declarations: [String: String], _ more: [String: Any] = [:]) -> [String: Any] {
    let list: [[String: Any]] = declarations.sorted { $0.key < $1.key }.map { property, value in
        value.hasSuffix("!important")
            ? ["property": property, "value": String(value.dropLast("!important".count)), "important": true]
            : ["property": property, "value": value]
    }
    return ["selector": selector, "declarations": list].merging(more) { _, given in given }
}

private func match(_ rule: Int, _ specificity: [Int] = [0, 1, 0], _ more: [String: Any] = [:]) -> [String: Any] {
    ["rule": rule, "specificity": specificity].merging(more) { _, given in given }
}

@Suite("Where a style value comes from")
struct StyleCascadeTests {
    private let catalog: CSSPropertyCatalog

    init() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/CSSProperties/properties.json")
        catalog = try CSSPropertyCatalog(data: Data(contentsOf: file))
    }

    private func cascade(_ rules: [[String: Any]], _ elements: [[String: Any]]) throws -> StyleCascade {
        StyleCascade(report: try MatchedStylesReport.decode(from: body(rules: rules, elements: elements)).get(), catalog: catalog)
    }

    private func summary(_ entries: [StyleCascade.Entry]) -> [String] {
        entries.map { "\($0.value) \($0.beatenBy.map { "\($0)" } ?? "wins")" }
    }

    @Test("layers, then specificity, then the order decide")
    func order() throws {
        let cascade = try cascade(
            [
                rule(".a.b", ["top": "1px"], ["layer": 0, "layerName": "base"]),
                rule("p", ["top": "2px"], ["layer": 1, "layerName": "theme"]),
                rule(".a", ["top": "3px"]),
                rule("p", ["top": "4px"]),
                rule(".b", ["top": "5px"]),
            ],
            [["matches": [match(0, [0, 2, 0]), match(1, [0, 0, 1]), match(2), match(3, [0, 0, 1]), match(4)]]])
        #expect(summary(cascade.entries(for: "top")) == ["5px wins", "3px order", "4px specificity", "2px layer", "1px layer"])
        #expect(cascade.entries(for: "left").isEmpty)
    }

    @Test("the style attribute wins over rules, and !important over both, with the layers turned around")
    func important() throws {
        let rules = [
            rule(".a", ["top": "1px!important"], ["layer": 0, "layerName": "base"]),
            rule(".a", ["top": "2px!important"], ["layer": 1, "layerName": "theme"]),
            rule(".a", ["top": "3px!important"]),
            rule(".a", ["top": "4px"]),
        ]
        let matches = (0..<4).map { match($0) }
        let cascade = try cascade(rules, [["matches": matches, "inline": [["property": "top", "value": "5px"]]]])
        #expect(summary(cascade.entries(for: "top")) == ["1px wins", "2px layer", "3px layer", "5px importance", "4px importance"])
        #expect(cascade.entries(for: "top")[3].rule == nil)
    }

    @Test("only a property that inherits has values from the ancestors, and the nearest one wins")
    func inheritance() throws {
        let cascade = try cascade(
            [rule("body", ["color": "red", "top": "0", "--space": "1rem"]), rule("main", ["color": "blue"])],
            [["matches": []], ["tag": "main", "matches": [match(1, [0, 0, 1])]], ["tag": "body", "matches": [match(0, [0, 0, 1])]]])
        #expect(summary(cascade.entries(for: "color")) == ["blue wins", "red inheritance"])
        #expect(cascade.entries(for: "color").map(\.distance) == [1, 2])
        #expect(cascade.entries(for: "top").isEmpty)
        #expect(summary(cascade.entries(for: "--space")) == ["1rem wins"])
    }

    @Test("a shorthand with a variable sets its longhands")
    func shorthand() throws {
        let cascade = try cascade(
            [rule(".a", ["border": "var(--line)"]), rule(".b", ["border-top-color": "red"])], [["matches": [match(0), match(1)]]])
        let entries = cascade.entries(for: "border-top-color")
        #expect(summary(entries) == ["red wins", "var(--line) order"])
        #expect(entries.map(\.property) == ["border-top-color", "border"])
        #expect(summary(cascade.entries(for: "border-left-width")) == ["var(--line) wins"])
    }

    @Test("a rule for a state, or in a condition that is false, does not compete")
    func conditions() throws {
        func media(_ applies: Any) -> [String: Any] { ["atRules": [["name": "media", "prelude": "print", "applies": applies]]] }
        let container: [String: Any] = ["atRules": [["name": "container", "prelude": "(width > 1px)", "applies": NSNull()]]]
        let cascade = try cascade(
            [
                rule(".a", ["top": "1px"], media(true)), rule(".a", ["top": "2px"], media(false)), rule(".a:hover", ["top": "3px"]),
                rule(".a", ["top": "4px"], container), rule(".a", ["top": "5px"], container), rule(".a", ["top": "6px"], media(NSNull())),
            ],
            [["matches": [
                match(0), match(1), match(2, [0, 2, 0], ["states": ["hover"]]), match(3), match(4, [0, 1, 0], ["container": "false"]), match(5),
            ]]])
        #expect(summary(cascade.entries(for: "top")) == ["4px wins", "1px order"])
        let conditional = cascade.conditionalEntries(for: "top")
        #expect(conditional.map(\.value) == ["2px", "3px", "5px", "6px"])
        #expect(conditional[1].states == ["hover"])
    }

    @Test("a part of an element has its own rules, and inherits from the element")
    func pseudoElement() throws {
        let cascade = try cascade(
            [rule(".a", ["color": "red", "top": "1px"]), rule(".a::before", ["top": "2px"])],
            [["matches": [match(0), match(1, [0, 1, 1], ["pseudoElement": "::before"])]]])
        #expect(summary(cascade.entries(for: "top")) == ["1px wins"])
        #expect(summary(cascade.entries(for: "top", pseudoElement: "::before")) == ["2px wins"])
        #expect(summary(cascade.entries(for: "color", pseudoElement: "::before")) == ["red wins"])
    }

    @Test("a message with a part missing is malformed")
    func malformed() {
        #expect(MatchedStylesReport.decode(from: ["type": "other"]) == .failure(.wrongType))
        #expect(MatchedStylesReport.decode(from: ["type": "anglesite:matched-styles"]) == .failure(.malformed))
        // A match that points to no rule would stop the app later.
        #expect(MatchedStylesReport.decode(from: body(rules: [], elements: [["matches": [match(0)]]])) == .failure(.malformed))
    }
}

@Suite("The source of a rule that the browser reports")
struct ReportedRuleSourceTests {
    private func model(_ rules: [(selector: String, media: String?, atRules: [String])]) throws -> ComponentModel {
        let styles: [[String: Any]] = rules.map {
            var rule: [String: Any] = ["selector": $0.selector, "media": $0.media ?? NSNull(), "span": [0, 1], "declarations": []]
            if !$0.atRules.isEmpty { rule["atRules"] = $0.atRules.map { ["name": $0, "prelude": ""] } }
            return rule
        }
        let root: [String: Any] = ["id": "0", "kind": "fragment"]
        return try JSONDecoder().decode(ComponentModel.self, from: JSONSerialization.data(withJSONObject: [
            "version": "1", "path": "src/components/Card.astro", "template": root, "styles": styles,
        ] as [String: Any]))
    }

    private func reported(
        _ selector: String, index: Int, of: Int, atRules: [String] = [], file: String = "/site/src/components/Card.astro"
    ) throws -> MatchedStylesReport.Rule {
        let conditions = atRules.map { ["name": $0, "prelude": "", "applies": true] as [String: Any] }
        let rule = rule(selector, [:], ["index": index, "of": of, "file": file, "atRules": conditions])
        return try #require(try MatchedStylesReport.decode(from: body(rules: [rule], elements: [])).get().rules.first)
    }

    @Test("the number of the rule finds it, and the selector proves it")
    func byNumber() throws {
        let model = try model([(".a", nil, []), (".a", nil, []), (".a", "print", ["layer", "media"])])
        #expect(model.styleIndex(of: try reported(".a[data-astro-cid-x1]", index: 1, of: 3)) == 1)
        #expect(model.styleIndex(of: try reported(".a[data-astro-cid-x1]", index: 2, of: 3, atRules: ["layer", "media"])) == 2)
        #expect(model.styleIndex(of: try reported(".a[data-astro-cid-x1]", index: 2, of: 3)) == nil)
        #expect(model.styleIndex(of: try reported(".b", index: 1, of: 3)) == nil)
        #expect(model.styleIndex(of: try reported(".a", index: 1, of: 3, file: "/site/src/styles/global.css")) == nil)
    }

    @Test("with another number of rules, only a selector that is there once finds the rule")
    func bySelector() throws {
        let model = try model([(".a", nil, []), (".b", nil, []), (".a", nil, [])])
        #expect(model.styleIndex(of: try reported(".b[data-astro-cid-x1]", index: 0, of: 2)) == 1)
        #expect(model.styleIndex(of: try reported(".a[data-astro-cid-x1]", index: 0, of: 2)) == nil)
    }

    @Test("selectors are compared, not the way they are written", arguments: [
        ("a[href='x'] .e::before", #"a[data-astro-cid-x1][href="x"] .e[data-astro-cid-x1]:before"#),
        (":global(body.dark) .a , .b>p:first-child", "body.dark .a[data-astro-cid-x1], .b[data-astro-cid-x1] > p[data-astro-cid-x1]:first-child"),
        ("* + *", "[data-astro-cid-x1] + [data-astro-cid-x1]"),
        ("*:focus-visible", "[data-astro-cid-x1]:focus-visible"),
        (".s, > i, .r &", "& .s, & > i[data-astro-cid-x1], .r[data-astro-cid-x1] &"),
        ("&:hover, &.on", "&:hover, &.on"),
    ])
    func comparable(source: String, browser: String) {
        #expect(ComponentModel.comparableSelector(source) == ComponentModel.comparableSelector(browser))
    }
}
