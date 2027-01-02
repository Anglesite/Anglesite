import AnglesiteCore
import Foundation
import Testing
@testable import AnglesiteBridgeCore

@MainActor
@Suite("The style of one element")
struct ElementStyleModelTests {
    @Test("the Style tab shows the element's own style, and a late report about another block changes nothing")
    func elementStyleModel() async throws {
        let heading = BlockNode(
            id: "n1", kind: .text, componentName: "h1", props: ["class": .string("ang-1a2b3c")], slots: [:],
            sourceSpan: [0, 0], richText: [RichTextRun(kind: .text, text: "Hello")])
        let page = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["n1"], blocks: ["n1": heading])
        let controller = WYSIWYGCanvasController(initialModel: page, transport: StubWYSIWYGHostTransport(model: page), shell: FakeWYSIWYGShell())
        let source = """
        {"version":"v0","path":"src/pages/index.astro","template":{"id":"n0","kind":"fragment"},"frontmatter":null,
         "styles":[{"selector":"h1","media":null,"span":[0,9],"declarations":[{"property":"top","value":"1px","span":[0,1]}]},
                   {"selector":".ang-1a2b3c","media":null,"span":[10,19],"declarations":[{"property":"top","value":"1px","span":[0,1]}]}],
         "clientScript":null}
        """
        var change: Op?
        controller.nodeSourceClient = ComponentModelClient(toolCaller: { @MainActor name, _ in
            if let op = change {
                change = nil
                _ = await controller.submit(op)
            }
            let markup = try JSONEncoder().encode(["markup": #"<h1 class="ang-1a2b3c">Hello</h1>"#])
            let text = name == "get_node_source" ? String(decoding: markup, as: UTF8.self) : source
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: text)], isError: false)
        })
        let model = ElementStyleModel(controller: controller, blockId: "n1", sourceDirectory: nil, register: { _ in })
        model.catalog = try CSSPropertyCatalog(data: Data(#"""
            {"modules": {"css-position": "Positioned Layout"}, "properties": [
              {"name": "top", "module": "css-position", "href": "https://example.com/top", "level": "standard", "kinds": ["length"]}
            ]}
            """#.utf8))
        let browser = FakeWYSIWYGPage()
        controller.page = browser
        await model.load()
        #expect(model.canStyle == true)
        #expect(model.sections?.sections(usual: []).flatMap(\.rows).map(\.id) == ["top"])

        // The page changes while the model reads it, and until the next load the tab stays as it is.
        change = .setProp(blockId: "n1", propName: "title", value: .string("Hi"), previousValue: .null)
        await model.load()
        #expect(model.pageVersion != "v0")
        #expect(model.canStyle == true)

        // The page's browser says what CSS it has, and a value that it refuses does not go to the page.
        browser.reply = ["top"]
        await model.loadSupport()
        #expect(model.support == StyleSupport(reply: ["top"]))
        browser.reply = false
        #expect(await !model.set("top", to: "red"))

        func report(_ block: String) throws -> MatchedStylesReport {
            let body: [String: Any] = [
                "type": MatchedStylesReport.messageType, "block": block, "rules": [] as [Any], "elements": [] as [Any],
            ]
            return try MatchedStylesReport.decode(from: body).get()
        }
        controller.receive(try report("n2"))
        #expect(controller.matchedStyles == nil)
        controller.receive(try report("n1"))
        #expect(controller.matchedStyles != nil)
        model.stop()
        #expect(controller.matchedStyles == nil)
    }
}
