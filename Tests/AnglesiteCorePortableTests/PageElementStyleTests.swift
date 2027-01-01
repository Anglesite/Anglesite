import Foundation
import Testing
@testable import AnglesiteCore

@Suite("The style of one element on a page")
struct PageElementStyleTests {
    private static let strong = ":root:root:root body .ang-1"

    private func page(_ rules: [(selector: String, media: String?, property: String)]) throws -> ComponentModel {
        let styles: [[String: Any]] = rules.map {
            ["selector": $0.selector, "media": $0.media ?? NSNull(), "span": [0, 1],
             "declarations": [["property": $0.property, "value": "1px", "span": [0, 1]]]]
        }
        return try JSONDecoder().decode(ComponentModel.self, from: JSONSerialization.data(withJSONObject: [
            "version": "1", "path": "src/pages/index.astro", "template": ["id": "0", "kind": "fragment"], "styles": styles,
        ] as [String: Any]))
    }

    private func cascade(_ selector: String, _ specificity: [Int], _ more: [String: Any] = [:], value: String = "red") throws -> StyleCascade {
        let body = matchedStylesBody(
            rules: [reportedRule(selector, ["color": value, "padding-top": value], more)], elements: [["matches": [reportedMatch(0, specificity)]]])
        return StyleCascade(report: try MatchedStylesReport.decode(from: body).get(), catalog: try .template())
    }

    @Test("a change goes to the class, and to a stronger selector only when a theme would win")
    func strength() throws {
        let style = PageElementStyle(marker: nil, page: try page([]))
        func selector(_ cascade: StyleCascade?, _ property: String = "color") -> String {
            style.target(for: property, marker: "ang-1", cascade: cascade).selector
        }
        #expect(selector(nil) == ".ang-1")
        #expect(try selector(cascade(".card h2", [0, 1, 1])) == ".ang-1")
        #expect(try selector(cascade(":root:root body h2", [0, 2, 2])) == Self.strong)
        #expect(try selector(cascade(":root:root body h2", [0, 2, 2]), "padding") == Self.strong)
        #expect(try selector(cascade(":root:root body h2", [0, 2, 2]), "margin") == ".ang-1")
        // A rule in a layer is weaker than each rule in none.
        #expect(try selector(cascade(":root:root body h2", [0, 2, 2], ["layer": 5, "layerName": "theme"])) == ".ang-1")
        // No selector beats !important, and the element's own rule is not another one.
        #expect(try selector(cascade(":root:root body h2", [0, 2, 2], value: "red!important")) == ".ang-1")
        #expect(try selector(cascade(".ang-1[data-astro-cid-x]", [0, 2, 0])) == ".ang-1")
    }

    @Test("the element's rules are the two for its class, in the chosen condition")
    func rules() throws {
        let page = try page([
            (".ang-1", nil, "top"), (Self.strong, nil, "color"), (".ang-1", "(prefers-color-scheme: dark)", "left"), (".ang-2", nil, "right"),
        ])
        let style = PageElementStyle(marker: "ang-1", page: page)
        #expect(style.declarations.map(\.property) == ["top", "color"])
        #expect(style.target(setting: { $0 == "color" })?.target.ruleIndex == 1)
        #expect(style.target(setting: { $0 == "top" })?.target.ruleIndex == 0)
        #expect(style.target(setting: { $0 == "right" }) == nil)
        // The stronger rule has it, so a new value in the other one would do nothing.
        #expect(style.target(for: "color", marker: "ang-1", cascade: nil).ruleIndex == 1)

        let dark = PageElementStyle(marker: "ang-1", page: page, condition: .dark)
        #expect(dark.declarations.map(\.property) == ["left"])
        #expect(dark.target(for: "left", marker: "ang-1", cascade: nil).ruleIndex == 2)
        let hover = PageElementStyle(marker: "ang-1", page: page, condition: StyleCondition.states[0])
        #expect(hover.target(for: "left", marker: "ang-1", cascade: nil).selector == ".ang-1:hover")
        #expect(PageElementStyle(marker: nil, page: page).declarations.isEmpty)
    }

    @Test("a rule that the browser reports is the element's own when the page has it")
    func owns() throws {
        let style = PageElementStyle(marker: "ang-1", page: try page([(".ang-1", nil, "top"), (".ang-2", nil, "top")]))
        func rule(_ selector: String, _ index: Int) throws -> MatchedStylesReport.Rule {
            let body = matchedStylesBody(
                rules: [reportedRule(selector, [:], ["index": index, "of": 2, "file": "/site/src/pages/index.astro"])], elements: [])
            return try MatchedStylesReport.decode(from: body).get().rules[0]
        }
        #expect(style.owns(try rule(".ang-1[data-astro-cid-x]", 0)))
        #expect(!style.owns(try rule(".ang-2[data-astro-cid-x]", 1)))
    }
}
