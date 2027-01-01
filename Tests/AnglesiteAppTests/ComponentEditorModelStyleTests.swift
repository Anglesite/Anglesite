import Testing
import Foundation
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore

/// The rule that the Style tab shows and changes.
@Suite("ComponentEditorModel style sections")
@MainActor
struct ComponentEditorModelStyleTests {
    private typealias Fixture = ComponentEditorModelDraftStateTests

    private func makeModel(router: Fixture.ScriptedRouter, json: String = Fixture.fixtureJSON) async throws -> ComponentEditorModel {
        let model = ComponentEditorModel(
            file: FileRef(url: URL(fileURLWithPath: "/tmp/site/src/components/Card.astro"), group: .components, name: "Card.astro"),
            context: ComponentEditorContext(
                baseURL: nil,
                modelClient: ComponentModelClient(toolCaller: { _, _ in
                    MCPClient.ToolCallResult(content: [.init(type: "text", text: json)], isError: false)
                }),
                sourceRoot: URL(fileURLWithPath: "/tmp/site"), editRouter: router))
        await model.load()
        let list = """
            {"modules": {"css-box": "Box Model", "css-text": "Text"}, "properties": [
              {"name": "padding", "module": "css-box", "href": "https://example.com/padding", "level": "standard", "kinds": ["length"]},
              {"name": "overflow-wrap", "module": "css-text", "href": "https://example.com/wrap", "level": "standard", "keywords": ["normal"]},
              {"name": "word-wrap", "module": "css-text", "href": "https://example.com/wrap", "aliasOf": "overflow-wrap"}
            ]}
            """
        model.cssProperties = try CSSPropertyCatalog(data: Data(list.utf8))
        return model
    }

    private func field(_ name: String, of message: EditMessage?) -> JSONValue? {
        guard case .object(let fields)? = message?.component else { return nil }
        return fields[name]
    }

    /// A click on an element with these classes. The browser has the component's one rule for `.wrap`.
    private func click(classes: [String], in model: ComponentEditorModel) throws {
        let rule: [String: Any] = [
            "selector": ".wrap[data-astro-cid-x]", "atRules": [] as [Any], "file": "/src/components/Card.astro", "index": 0, "of": 1,
            "declarations": [] as [Any],
        ]
        let matches: [[String: Any]] = classes.contains("wrap") ? [["rule": 0, "specificity": [0, 2, 0]]] : []
        let element: [String: Any] = ["tag": "p", "classes": classes, "inline": [] as [Any], "matches": matches]
        let body: [String: Any] = ["type": MatchedStylesReport.messageType, "rules": [rule], "elements": [element]]
        model.matchedStyles = try MatchedStylesReport.decode(from: body).get()
    }

    @Test("a change goes to the rule of the selected element")
    func changesRule() async throws {
        let router = Fixture.ScriptedRouter(replies: [EditReply(id: "1", status: .applied, message: nil)])
        let model = try await makeModel(router: router)
        #expect(model.styleSections == nil)
        try click(classes: ["wrap"], in: model)
        #expect(model.styleTarget?.browserSelector == ".wrap[data-astro-cid-x]")
        #expect(model.styleSections?.sections(usual: []).map(\.id) == ["css-box"])

        #expect(await model.setStyle("padding", to: "2rem"))
        let sent = try #require(router.messages.last)
        #expect(sent.op == EditMessage.Op.setStyleProperty)
        #expect(field("ruleSpan", of: sent) == .array([.int(150), .int(175)]))
        #expect(field("value", of: sent) == .string("2rem"))
    }

    @Test("a class with no rule gets one with the first change")
    func makesRule() async throws {
        let router = Fixture.ScriptedRouter(replies: [EditReply(id: "1", status: .applied, message: nil)])
        let model = try await makeModel(router: router)
        try click(classes: ["wrap", "wide"], in: model)
        model.styleTargetID = ".wide"
        #expect(await model.removeStyle("padding") == false)
        #expect(await model.setStyle("padding", to: "0"))
        #expect(router.messages.map(\.op) == [EditMessage.Op.addStyleRule])
        #expect(field("selector", of: router.messages.last) == .string(".wide"))
    }

    @Test("a condition gets a rule of its own, and a new selection starts without one")
    func condition() async throws {
        let router = Fixture.ScriptedRouter(replies: [EditReply(id: "1", status: .applied, message: nil)])
        let model = try await makeModel(router: router)
        try click(classes: ["wrap"], in: model)
        model.styleCondition = .dark
        #expect(model.styleTarget?.ruleIndex == nil)
        #expect(await model.setStyle("padding", to: "0"))
        #expect(field("selector", of: router.messages.last) == .string(".wrap"))
        // One media query goes in the field that each edit server knows.
        #expect(field("media", of: router.messages.last) == .string("(prefers-color-scheme: dark)"))
        #expect(field("atRules", of: router.messages.last) == nil)

        model.styleCondition = StyleCondition.states[0]
        #expect(model.styleTarget?.selector == ".wrap:hover")
        model.canvasSelected(CanvasSelectionMessage(file: nil, line: nil, column: nil))
        #expect(model.styleCondition == .always)
    }

    @Test("a property with its old name in the file keeps that name")
    func oldName() async throws {
        let router = Fixture.ScriptedRouter(replies: [EditReply(id: "1", status: .applied, message: nil)])
        let json = Fixture.fixtureJSON.replacingOccurrences(of: #""property": "padding""#, with: #""property": "word-wrap""#)
        let model = try await makeModel(router: router, json: json)
        model.pickedRuleIndex = 0
        #expect(await model.setStyle("overflow-wrap", to: "normal"))
        #expect(await model.removeStyle("overflow-wrap"))
        #expect(router.messages.map { field("property", of: $0) } == [.string("word-wrap"), .string("word-wrap")])
    }

    @Test("another selection in the canvas shows its own rule again")
    func selectionClearsPick() async throws {
        let model = try await makeModel(router: Fixture.ScriptedRouter(replies: []))
        model.pickedRuleIndex = 0
        model.styleTargetID = ".wide"
        model.canvasSelected(CanvasSelectionMessage(file: "/src/components/Card.astro", line: 5, column: 20))
        #expect(model.pickedRuleIndex == nil)
        #expect(model.styleTargetID == nil)
    }
}
