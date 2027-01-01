import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteBridgeCore
@testable import AnglesiteCore

/// The Microdata section of the inspector: what it shows, and what an owner's choice does to the page.
@Suite("Microdata section")
@MainActor
struct MicrodataModelTests {
    private static let business = "https://schema.org/LocalBusiness"

    private static func block(
        _ id: BlockId, _ tag: String, _ props: [String: String] = [:], children: [BlockId] = [], manifestName: String? = nil
    ) -> BlockNode {
        BlockNode(
            id: id, kind: .element, componentName: tag, props: props.mapValues(PropValue.string),
            slots: children.isEmpty ? [:] : ["default": children], sourceSpan: [0, 0], manifestName: manifestName)
    }

    private static func page(section: [String: String] = [:], title: [String: String] = [:]) -> BlockModel {
        let blocks = [
            block("s", "section", section, children: ["h", "b", "w"]), block("h", "h2", title),
            block("b", "Hero", manifestName: "Hero"), block("w", ""),
        ]
        return BlockModel(
            path: "src/pages/index.astro", version: "v0", rootIds: ["s"],
            blocks: Dictionary(uniqueKeysWithValues: blocks.map { ($0.id, $0) }))
    }

    /// Answers each read of the page's source with `markup`.
    private static func controller(
        _ page: BlockModel, markup: String = "<section>", transport: (any WYSIWYGHostTransport)? = nil
    ) -> WYSIWYGCanvasController {
        let controller = WYSIWYGCanvasController(
            initialModel: page, transport: transport ?? StubWYSIWYGHostTransport(model: page))
        controller.nodeSourceClient = ComponentModelClient(toolCaller: { _, _ in
            let reply: [String: Any] = [
                "type": "anglesite:node-source", "path": page.path, "nodeId": "s", "version": "v0", "markup": markup,
                "imports": [String](),
            ]
            let json = try JSONSerialization.data(withJSONObject: reply)
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: String(decoding: json, as: UTF8.self))], isError: false)
        })
        return controller
    }

    @Test("a new type makes the element an item, and one Undo takes all of it back")
    func chooseType() async throws {
        let controller = Self.controller(Self.page())
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        controller.undoCoordinator.undoManager = undoManager
        let model = MicrodataModel(controller: controller, blockId: "s")

        await model.setType(Self.business)
        #expect(model.failure == nil)
        #expect(controller.model.blocks["s"]?.props == ["itemscope": .string(""), "itemtype": .string(Self.business)])
        #expect(undoManager.undoMenuItemTitle.contains("Microdata"))

        undoManager.undo()
        await controller.undoCoordinator.pendingPerform?.value
        #expect(controller.model.blocks["s"]?.props.isEmpty == true)
        #expect(!undoManager.canUndo)

        undoManager.redo()
        await controller.undoCoordinator.pendingPerform?.value
        #expect(controller.model.blocks["s"]?.props == ["itemscope": .string(""), "itemtype": .string(Self.business)])
    }

    @Test("a change that the page refuses half way is taken back")
    func refusedHalfWay() async {
        let page = Self.page()
        let controller = Self.controller(page, transport: RefusingTransport(page, refusing: "itemtype"))
        let model = MicrodataModel(controller: controller, blockId: "s")
        await model.setType(Self.business)
        #expect(model.failure != nil)
        #expect(controller.model.blocks["s"]?.props.isEmpty == true)
    }

    @Test("an attribute that the page's code sets can't be changed, and the others can")
    func codeIsKept() async {
        let page = Self.page(section: ["itemscope": "", "itemtype": "type"])
        let controller = Self.controller(page, markup: "<section itemscope itemtype={type}>")
        let model = MicrodataModel(controller: controller, blockId: "s")
        #expect(!model.canChange([.itemprop]), "nothing can be changed before the source is read")
        await model.readSource()
        #expect(model.canChange([.itemprop]))
        #expect(!model.canChange([.itemscope, .itemtype]))

        await model.setType(Self.business)
        #expect(controller.model == page)
        #expect(model.failure != nil)
    }

    @Test("the properties to choose from fit the item around the element")
    func properties() async {
        let controller = Self.controller(Self.page(section: ["itemscope": "", "itemtype": Self.business]))
        let title = MicrodataModel(controller: controller, blockId: "h")
        #expect(title.items == ["s"])
        #expect(title.suggestedProperties.prefix(2) == ["name", "telephone"])

        await title.setProperty("name", isOn: true)
        await title.setProperty("alternateName", isOn: true)
        #expect(controller.model.blocks["h"]?.props["itemprop"] == .string("name alternateName"))
        #expect(MicrodataModel(controller: controller, blockId: "s").ownProperties == ["name", "alternateName"])

        await title.removeProperties()
        #expect(controller.model.blocks["h"]?.props.isEmpty == true)
    }

    @Test("a block of the site and words with no element can't have microdata")
    func availability() {
        let controller = Self.controller(Self.page())
        func availability(_ id: BlockId) -> MicrodataModel.Availability {
            MicrodataModel(controller: controller, blockId: id).availability
        }
        #expect(availability("s") == .element)
        #expect(availability("b") == .block)
        #expect(availability("w") == .words)
    }

    @Test("the address of an item must be complete")
    func itemAddress() async {
        let controller = Self.controller(Self.page(section: ["itemscope": "", "itemtype": "https://schema.org/Book"]))
        let model = MicrodataModel(controller: controller, blockId: "s")
        await model.setID("978-0")
        #expect(model.failure != nil)
        await model.setID(" urn:isbn:9780000000000 ")
        #expect(model.failure == nil)
        #expect(controller.model.blocks["s"]?.props["itemid"] == .string("urn:isbn:9780000000000"))
    }

    @Test("the inspector shows microdata in its own section, and not two times")
    func otherAttributes() {
        let controller = Self.controller(Self.page(section: ["itemscope": "", "lang": "es"]))
        let inspector = WYSIWYGInspectorModel(controller: controller, blockId: "s")
        #expect(inspector.elementAttributes.map(\.name) == ["id", "class", "lang"])
    }

    @Test("a difference from the page's JSON-LD shows after the page is read")
    func differences() async {
        let controller = Self.controller(Self.page(
            section: ["itemscope": "", "itemtype": Self.business], title: ["itemprop": "name"]))
        let business = #"{"@type":"LocalBusiness","name":"Old Quad Bikes"}"#
        func model(_ block: BlockId, name: String) -> MicrodataModel {
            MicrodataModel(controller: controller, blockId: block) { PageFacts(scripts: [business], values: ["h": name]) }
        }

        let other = model("h", name: "Old Quad Cycles")
        #expect(other.differences == nil)
        await other.readSource()
        #expect(other.value == .text("Old Quad Cycles"))
        #expect(other.differences?.map(MicrodataWords.text(for:)).first?.contains("Old Quad Bikes") == true)

        let same = model("s", name: "Old Quad Bikes")
        await same.readSource()
        #expect(same.differences == [])
    }

    @Test("a note needs the page: the code of a type is not a wrong type")
    func typeFromCode() async {
        let page = Self.page(section: ["itemscope": "", "itemtype": "type"])
        let code = MicrodataModel(controller: Self.controller(page, markup: "<section itemscope itemtype={type}>"), blockId: "s")
        let words = MicrodataModel(controller: Self.controller(page, markup: #"<section itemscope itemtype="type">"#), blockId: "s")
        #expect(words.problems.isEmpty)
        await code.readSource()
        await words.readSource()
        #expect(code.problems.isEmpty)
        #expect(words.problems == [.typeIsNotAnAddress("type")])
    }

    @Test("Undo of a change with two steps doesn't use the server's reversals, which fit the page only one time")
    func undoWithServerInverses() async {
        let page = Self.page(section: ["itemscope": "", "itemtype": Self.business])
        let controller = Self.controller(page, transport: StaleInverseTransport(page))
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        controller.undoCoordinator.undoManager = undoManager

        await MicrodataModel(controller: controller, blockId: "s").setType(nil)
        #expect(controller.model.blocks["s"]?.props.isEmpty == true)
        undoManager.undo()
        await controller.undoCoordinator.pendingPerform?.value
        #expect(controller.model.blocks["s"]?.props == page.blocks["s"]?.props)
    }

    @Test("each property in a menu has a name of its own")
    func propertyNames() {
        for type in SchemaVocabulary.menuTypes {
            let names = SchemaVocabulary.properties(of: [SchemaVocabulary.base + type]).map { MicrodataWords.property($0.name) }
            #expect(names.count == Set(names).count, "\(type)")
        }
    }
}

/// A page that refuses each change of one attribute.
private actor RefusingTransport: WYSIWYGHostTransport {
    private let page: StubWYSIWYGHostTransport
    private let refused: String

    init(_ model: BlockModel, refusing refused: String) {
        page = StubWYSIWYGHostTransport(model: model)
        self.refused = refused
    }

    func sendOp(_ envelope: OpEnvelope) async -> OpResult {
        if case .setProp(_, refused, _, _) = envelope.op {
            return .rejected(reason: .hostError, message: nil, freshModel: nil)
        }
        return await page.sendOp(envelope)
    }

    func onModelUpdate(_ listener: @escaping @Sendable (BlockModel) -> Void) async -> @Sendable () -> Void {
        await page.onModelUpdate(listener)
    }
}

/// A page whose server gives a reversal with each change, and then refuses it because the page is another one.
private actor StaleInverseTransport: WYSIWYGServerInvertibleTransport {
    private let page: StubWYSIWYGHostTransport

    init(_ model: BlockModel) { page = StubWYSIWYGHostTransport(model: model) }

    func sendOp(_ envelope: OpEnvelope) async -> OpResult { await page.sendOp(envelope) }

    func sendOpReportingServerInverse(_ envelope: OpEnvelope) async -> (result: OpResult, serverInverse: WireInverse?) {
        (await page.sendOp(envelope), WireInverse(op: "setProp", component: .object([:])))
    }

    func applyServerInverse(_ inverse: WireInverse, requestId: String) async -> (result: OpResult, serverInverse: WireInverse?) {
        (.rejected(reason: .versionMismatch, message: nil, freshModel: nil), nil)
    }

    func onModelUpdate(_ listener: @escaping @Sendable (BlockModel) -> Void) async -> @Sendable () -> Void {
        await page.onModelUpdate(listener)
    }
}
