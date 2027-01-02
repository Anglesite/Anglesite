import Foundation
import Testing
@testable import AnglesiteCore

private func declaration(_ property: String, _ value: String, important: Bool? = nil) -> ComponentModel.Declaration {
    ComponentModel.Declaration(property: property, value: value, span: .init(start: 0, end: 0), important: important)
}

@Suite("The control for a style value")
struct StyleControlTests {
    private let catalog: CSSPropertyCatalog
    init() throws { catalog = try .template() }

    @Test("the value decides the control, and text keeps what no control can show", arguments: [
        ("width", "auto", StyleControl.keyword("auto")), ("width", "INHERIT", .keyword("inherit")), ("width", "", .keyword(nil)),
        ("width", "1.5rem", .measure(number: 1.5, unit: "rem")), ("width", "-.5em", .measure(number: -0.5, unit: "em")),
        ("width", "100%", .measure(number: 100, unit: "%")), ("width", "10svw", .text("10svw")), ("width", "12", .text("12")),
        ("width", "calc(100% - 1rem)", .text("calc(100% - 1rem)")), ("line-height", "1.4", .measure(number: 1.4, unit: "")),
        ("color", "#ABC", .color("#ABC")), ("color", "rgb(1 2 3 / 50%)", .color("rgb(1 2 3 / 50%)")), ("color", "tomato", .text("tomato")),
        ("color", "color-mix(in oklab, var(--a), red)", .color("color-mix(in oklab, var(--a), red)")),
        ("color", "var(--color-text)", .siteValue("var(--color-text)")), ("color", "var(--a, red)", .text("var(--a, red)")),
        ("padding", "calc(var(--spacing-unit) * 4)", .siteValue("calc(var(--spacing-unit) * 4)")), ("padding", "1rem 2rem", .text("1rem 2rem")),
        ("rotate", "15deg", .measure(number: 15, unit: "deg")), ("box-shadow", "none", .keyword("none")),
    ])
    func control(property: String, value: String, expected: StyleControl) throws {
        let control = StyleControl(value: value, for: try #require(catalog[property]))
        #expect(control == expected)
        if !value.isEmpty { #expect(control.css?.lowercased() == value.lowercased().replacing("-.5", with: "-0.5")) }
    }

    @Test("a menu offers pixels only for lines, and a value in pixels keeps its number")
    func pixels() throws {
        func offered(_ name: String) throws -> [String] { try #require(catalog[name]).offeredUnits }
        for name in ["border-top-width", "border-radius", "outline-width", "outline-offset", "column-rule-width"] {
            #expect(try offered(name).first == "px", "\(name)")
        }
        for name in ["font-size", "padding-top", "width", "gap", "letter-spacing"] {
            #expect(try offered(name).first == "rem", "\(name)")
            #expect(try !offered(name).contains("px"), "\(name)")
        }
        #expect(StyleControl(value: "16px", for: try #require(catalog["font-size"])) == .measure(number: 16, unit: "px"))
        #expect(catalog.properties.allSatisfy { Set($0.offeredUnits).isDisjoint(with: ["pt", "pc", "in", "cm", "mm", "q"]) })
    }

    @Test("a number has no more decimals than it needs")
    func format() {
        #expect([1.0, 0.1 + 0.2, -0.25, 1e-9].map(StyleControl.format) == ["1", "0.3", "-0.25", "0"])
    }

    @Test("a step, a typed number and another unit give a value that CSS takes")
    func changes() throws {
        func row(_ property: String, _ value: String) throws -> StyleRow {
            StyleSections(catalog: catalog, declarations: [declaration(property, value)]).row(for: try #require(catalog[property]))
        }
        #expect(try row("width", "1.5rem").stepped(by: 1) == "1.75rem")
        #expect(try row("width", "0.1rem").stepped(by: -1) == "0rem")
        #expect(try row("margin-top", "0rem").stepped(by: -1) == "-0.25rem")
        #expect(try row("width", "auto").stepped(by: 1) == nil)
        #expect(try ["2", " 2px", "auto"].map(row("width", "1.5rem").value(typed:)) == ["2rem", "2px", "auto"])
        #expect(try row("width", "1.5rem").value(in: "%") == "100%")
        #expect(try row("width", "0rem").value(in: "%") == "0%")
        #expect(try row("width", "1.5rem").value(in: "rem") == "1.5rem")
        #expect(try ["border-top-left-radius", "border-top-width"].map { try row($0, "none").value(in: "px") } == ["16px", "1px"])
    }

    @Test("the site's own values fit the property")
    func siteValues() throws {
        let variables = [
            ("--color-text", "#1e293b"), ("--font-body", "system-ui, sans-serif"), ("--font-size-h1", "2em"), ("--spacing-unit", "0.25rem"),
            ("--radius-md", "0.5rem"), ("--shadow-sm", "none"), ("--content-width", "72rem"), ("--line-height-body", "1.6"),
        ].map { (name: $0.0, value: $0.1) }
        func values(_ name: String) throws -> [String] {
            StyleSiteValue.values(for: try #require(catalog[name]), among: variables).map(\.css)
        }
        #expect(try values("color") == ["var(--color-text)"])
        #expect(try values("font-family") == ["var(--font-body)"])
        #expect(try values("font-size") == ["var(--font-size-h1)"])
        #expect(try values("border-radius") == ["var(--radius-md)"])
        #expect(try values("max-width") == ["var(--content-width)"])
        #expect(try values("padding-top").prefix(2) == ["calc(var(--spacing-unit) * 1)", "calc(var(--spacing-unit) * 2)"])
        #expect(try values("display").isEmpty)
        let titles = ["--color-text-muted", "--font-size-h1", "--font-body", "--content-width", "--color"]
        #expect(titles.map { StyleSiteValue(variable: $0, current: "", step: nil).title } == ["text muted", "h1", "body", "content width", "color"])
    }
}

@Suite("What the preview's browser has of CSS")
struct StyleSupportTests {
    @Test("a property or a word that the browser does not have is not offered")
    func support() throws {
        let catalog = try CSSPropertyCatalog.template()
        let style = try #require(catalog["border-width"]), display = try #require(catalog["display"])
        #expect(StyleSupport().keywords(of: style).contains("hairline"))
        let support = try #require(StyleSupport(reply: ["border-width hairline", "display"]))
        #expect(support.keywords(of: style) == ["thin", "medium", "thick"])
        #expect(support.has(style))
        #expect(!support.has(display))
        #expect(StyleSupport(reply: nil) == nil)
        #expect(StyleSupport.script(for: catalog).contains(#""border-width":["hairline","thin","medium","thick"]"#))
    }
}

@Suite("The sections of the Style tab")
struct StyleSectionsTests {
    private let catalog: CSSPropertyCatalog
    init() throws { catalog = try .template() }

    private func report(_ rules: [[String: Any]], _ elements: [[String: Any]]) throws -> MatchedStylesReport {
        try MatchedStylesReport.decode(from: matchedStylesBody(rules: rules, elements: elements)).get()
    }

    @Test("a property shows in the section of its module, once, with the usual ones first")
    func sections() {
        let sections = StyleSections(catalog: catalog, declarations: [
            declaration("padding-top", "1px"), declaration("margin-inline", "auto"), declaration("word-wrap", "normal"),
            declaration("--space", "1rem"), declaration("zoomy", "1"),
        ])
        let found = sections.sections(usual: ["display", "padding", "not-css"])
        #expect(found.map(\.id) == ["css-display", "css-box", "css-text"])
        #expect(found.map(\.title) == ["Display", "Box Model", "Text"])
        #expect(found[1].rows.map(\.id) == ["padding", "margin-inline"])
        #expect(found.map(\.isSet) == [false, true, true])
        #expect(found[2].rows.map(\.id) == ["overflow-wrap"])
        #expect(sections.others.map(\.property) == ["--space", "zoomy"])
    }

    @Test("a shorthand shows its parts, as the browser splits it")
    func shorthand() throws {
        let rule = reportedRule(".a", ["padding-top": "1px", "padding-right": "2px", "padding-bottom": "1px", "padding-left": "9px!important"])
        let sections = StyleSections(
            catalog: catalog, declarations: [declaration("padding", "1px 2px"), declaration("padding-left", "9px", important: true)],
            reported: try report([rule], []).rules)
        let row = sections.row(for: try #require(catalog["padding"]))
        #expect(row.value == "1px 2px")
        #expect(row.parts.map(\.value) == ["1px", "2px", "1px", "9px"])
        #expect(row.parts.map(\.shorthand) == ["padding", "padding", "padding", nil])
        #expect(row.parts.map(\.isDeclared) == [false, false, false, true])
        #expect(row.parts.map(\.isImportant) == [false, false, false, true])
    }

    @Test("the last of two declarations counts, or the last one with !important")
    func duplicates() throws {
        let color = try #require(catalog["color"])
        let red = declaration("color", "red"), blue = declaration("color", "blue"), pink = declaration("color", "pink", important: true)
        #expect(StyleSections(catalog: catalog, declarations: [red, blue]).row(for: color).value == "blue")
        #expect(StyleSections(catalog: catalog, declarations: [pink, blue]).row(for: color).value == "pink")
    }

    @Test("a property that the rule does not set shows what the element has")
    func effective() throws {
        let cascade = StyleCascade(
            report: try report([reportedRule("body", ["color": "red"])], [["matches": []], ["matches": [reportedMatch(0)]]]), catalog: catalog)
        let sections = StyleSections(catalog: catalog, declarations: [], cascade: cascade)
        #expect(sections.row(for: try #require(catalog["color"])).effective == "red")
        #expect(sections.row(for: try #require(catalog["width"])).effective == "auto")
        #expect(sections.row(for: try #require(catalog["padding"])).effective == nil)
    }

    @Test("a value of the shown rule that another rule beats says so, with what competes")
    func beaten() throws {
        let report = try report(
            [reportedRule(".a", ["color": "red", "top": "1px"], ["index": 4, "file": "/a"]), reportedRule("#b", ["color": "blue"], ["index": 5, "file": "/a"])],
            [["matches": [reportedMatch(0), reportedMatch(1, [1, 0, 0])]]])
        let sections = StyleSections(
            catalog: catalog, declarations: [declaration("color", "red"), declaration("top", "1px")], reported: [report.rules[0]],
            cascade: StyleCascade(report: report, catalog: catalog))
        let color = sections.row(for: try #require(catalog["color"]))
        #expect(color.isBeaten)
        #expect(color.value == "red")
        #expect(color.effective == "blue")
        #expect(color.competitors.map(\.beatenBy) == [nil, .specificity])
        #expect(!sections.row(for: try #require(catalog["top"])).isBeaten)
        #expect(!sections.row(for: try #require(catalog["left"])).isBeaten)
    }

    @Test("flexbox and grid show only where they have an effect, or where the rule has them")
    func layout() throws {
        func ids(_ display: String, _ declarations: [ComponentModel.Declaration] = []) throws -> [String] {
            let cascade = StyleCascade(
                report: try report([reportedRule("p", ["display": display])], [["matches": [reportedMatch(0)]]]), catalog: catalog)
            return StyleSections(catalog: catalog, declarations: declarations, cascade: cascade)
                .sections(usual: ["flex-direction", "grid-template-columns", "gap"]).map(\.id)
        }
        #expect(try ids("block").isEmpty)
        #expect(try ids("inline-flex") == ["css-flexbox", "css-gaps"])
        #expect(try ids("grid") == ["css-grid", "css-gaps"])
        #expect(try ids("block", [declaration("gap", "1px")]) == ["css-gaps"])
        #expect(StyleSections(catalog: catalog, declarations: []).sections(usual: ["gap"]).count == 1)
    }

    @Test("the rules to change are the ones of the component that apply now, the strongest first")
    func targets() throws {
        let styles: [[String: Any]] = [".card", ".card:hover", "p", ".card"].map {
            ["selector": $0, "media": NSNull(), "span": [0, 1], "declarations": []]
        }
        let model = try JSONDecoder().decode(ComponentModel.self, from: JSONSerialization.data(withJSONObject: [
            "version": "1", "path": "src/components/Card.astro", "template": ["id": "0", "kind": "fragment"], "styles": styles,
        ] as [String: Any]))
        let file = ["file": "/src/components/Card.astro", "of": 4] as [String: Any]
        func rule(_ selector: String, _ index: Int) -> [String: Any] { reportedRule(selector, [:], file.merging(["index": index]) { $1 }) }
        let report = try report(
            [rule(".card[data-astro-cid-x]", 0), rule(".card[data-astro-cid-x]:hover", 1), rule("p[data-astro-cid-x]", 2),
             rule(".card[data-astro-cid-x]", 3), reportedRule(".card", [:], ["file": "/src/styles/global.css"])],
            [["classes": ["card", "astro-x", "wide"], "matches": [
                reportedMatch(0, [0, 2, 0]), reportedMatch(1, [0, 3, 0], ["states": ["hover"]]), reportedMatch(2, [0, 1, 1]),
                reportedMatch(3, [0, 2, 0]), reportedMatch(4),
            ]]])
        let targets = StyleTarget.targets(in: model, for: report)
        #expect(targets.map(\.id) == [".card", ".card 2", "p", ".wide"])
        #expect(targets.map(\.ruleIndex) == [3, 0, 2, nil])
        #expect(targets[0].browserSelector == ".card[data-astro-cid-x]")
        #expect(StyleTarget.targets(in: model, for: try self.report([], [["tag": "h2", "matches": []]])).map(\.selector) == ["h2"])
        // The source has the rule, and the browser not yet.
        let old = StyleTarget.targets(in: model, for: try self.report([], [["classes": ["card"], "matches": []]]))
        #expect(old.map(\.ruleIndex) == [3])
        #expect(StyleTarget.rule(at: 1, in: model)?.selector == ".card:hover")
        #expect(StyleTarget.rule(at: 4, in: model) == nil)
    }

    private func model(_ rules: [(String, [(String, String)])]) throws -> ComponentModel {
        let styles: [[String: Any]] = rules.map { selector, atRules in
            ["selector": selector, "span": [0, 1], "declarations": [], "atRules": atRules.map { ["name": $0.0, "prelude": $0.1] }]
        }
        return try JSONDecoder().decode(ComponentModel.self, from: JSONSerialization.data(withJSONObject: [
            "version": "1", "path": "src/components/Card.astro", "template": ["id": "0", "kind": "fragment"], "styles": styles,
        ] as [String: Any]))
    }

    @Test("a condition has its own rule, in the layer of the others")
    func conditions() throws {
        let block = ("layer", "block"), dark = ("media", "(prefers-color-scheme:  dark)")
        let model = try model([(".a, .b", [block]), (".a", [block]), (".a", [block, dark]), (".a:hover", [block])])
        let base = try #require(StyleTarget.rule(at: 1, in: model))
        #expect(base.target(when: .always, in: model) == base)
        #expect(base.target(when: .dark, in: model).ruleIndex == 2)
        #expect(base.target(when: StyleCondition.states[0], in: model).ruleIndex == 3)

        let wide = base.target(when: .wide, in: model)
        #expect(wide.ruleIndex == nil)
        #expect(wide.selector == ".a")
        #expect(wide.atRules.map(\.prelude) == ["block", "(min-width: 48rem)"])
        let list = try #require(StyleTarget.rule(at: 0, in: model)).target(when: StyleCondition.states[1], in: model)
        #expect(list.selector == ".a:focus-visible, .b:focus-visible")
        #expect(list.ruleIndex == nil)
    }

    @Test("the menu has the conditions of the component first, each one once")
    func conditionList() throws {
        let conditions = StyleCondition.conditions(in: try model([
            (".a", []), (".b", [("container", "(width > 20rem)")]), (".a:hover", []), (".b:hover", []), (".c", [("container", "(width  > 20rem)")]),
        ]))
        #expect(conditions.used.map(\.id) == ["@container (width > 20rem)", ":hover"])
        #expect(conditions.other.map(\.id) == [
            ":focus-visible", ":active", "@media (prefers-color-scheme: dark)", "@media (min-width: 48rem)"])
        #expect(StyleCondition.always.id.isEmpty)
    }

    @Test("custom properties come with the value that the element has")
    func customProperties() throws {
        let cascade = StyleCascade(
            report: try report(
                [reportedRule(":root", ["--a": "1", "--b": "2"]), reportedRule(".x", ["--b": "3", "top": "0"])],
                [["matches": [reportedMatch(1)]], ["matches": [reportedMatch(0)]]]), catalog: catalog)
        #expect(cascade.customProperties.map { "\($0.name) \($0.value)" } == ["--a 1", "--b 3"])
    }
}
