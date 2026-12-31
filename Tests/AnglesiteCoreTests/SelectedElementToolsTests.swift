import Foundation
import Testing
@testable import AnglesiteCore

// Gated like the types under test. No live model: the tools' `call(...)` is plain logic.
#if canImport(FoundationModels)
import FoundationModels

/// The chat's edit tools on the element that the owner selected when they sent the message.
@Suite("Chat tools and the selected element")
struct SelectedElementToolsTests {
    /// A page with one heading, that a test can change behind the tool's back.
    private actor FakePage: WYSIWYGBlockTextAccess {
        private var element: SelectedElement?
        private let canSetAttributes: Bool
        private(set) var changes: [String] = []

        init(_ element: SelectedElement?, canSetAttributes: Bool = true) {
            self.element = element
            self.canSetAttributes = canSetAttributes
        }

        func set(_ element: SelectedElement?) { self.element = element }
        private func replaceText(_ text: String) {
            guard let old = element else { return }
            element = SelectedElement(id: old.id, file: old.file, tag: old.tag, text: text, attributes: old.attributes)
        }

        func blockText(_ id: String) async -> String? { id == element?.id ? element?.text : nil }
        func selectedBlockId() async -> String? { "a later click" }
        func element(_ id: String) async -> SelectedElement? { id == element?.id ? element : nil }
        func canSetAttribute(blockId: String, name: String) async -> Bool { canSetAttributes }
        func submitRewrite(blockId: String, newText: String) async -> Bool {
            changes.append("text \(blockId) \(newText)")
            replaceText(newText)
            return true
        }
        func submitAttribute(blockId: String, name: String, value: String) async -> Bool {
            changes.append("attribute \(blockId) \(name)=\(value)")
            return true
        }
        func submitStyle(blockId: String, property: String, value: String) async -> Bool {
            changes.append("style \(blockId) \(property): \(value)")
            return true
        }
    }

    private actor FakeRouter: EditRouter {
        private(set) var received: EditMessage?
        func apply(_ message: EditMessage) async -> EditReply {
            received = message
            return EditReply(id: message.id, status: .applied, message: nil)
        }
    }

    private struct FakeWritingHelp: WritingHelpAssisting {
        func rewrite(text: String, instruction: String, preamble: String?, siteID: String, siteDirectory: URL) async -> WritingHelpOutcome {
            .rewritten("Short")
        }
    }

    private static let heading = SelectedElement(id: "n1", file: "src/pages/index.astro", tag: "h1", text: "A long heading")

    private static func editTool(
        _ page: FakePage?, router: FakeRouter = FakeRouter(), selected: SelectedElement?,
        site: URL = URL(fileURLWithPath: "/tmp/s"), reviewer: AssistantProposalReviewer? = nil
    ) -> ApplyEditTool {
        ApplyEditTool(
            bridge: IntentEditBridge(routerProvider: { _ in router }, makeID: { "id" }), siteID: "s", contextSelector: nil,
            selection: .init(turn: AssistantTurnSelection(selected), siteDirectory: site, access: { page }),
            reviewer: reviewer)
    }

    private static func command(
        _ operation: EditOperation, _ value: String, selector: String = "selected", file: String = ""
    ) -> GeneratedEditCommand {
        GeneratedEditCommand(filePath: file, selector: selector, operation: operation, value: value, explanation: "")
    }

    private static func rewriteTool(_ page: FakePage, turn: AssistantTurnSelection, reviewer: AssistantProposalReviewer? = nil) -> RewriteBlockTool {
        RewriteBlockTool(
            accessProvider: { page }, writingHelp: FakeWritingHelp(), siteID: "s",
            siteDirectory: URL(fileURLWithPath: "/tmp/s"), reviewer: reviewer, turnSelection: turn)
    }

    // MARK: - applyEdit

    @Test("text, an attribute and a style go to the selected block", arguments: [
        (EditOperation.replaceText, "Short", "text n1 Short"), (EditOperation.replaceAttr, "id=top", "attribute n1 id=top"),
        (EditOperation.setStyle, "color: blue", "style n1 color: blue"),
    ])
    func edits(operation: EditOperation, value: String, change: String) async throws {
        let page = FakePage(Self.heading)
        let router = FakeRouter()
        let reply = try await Self.editTool(page, router: router, selected: Self.heading).call(arguments: Self.command(operation, value))
        #expect(reply == SelectedElementReply.applied)
        #expect(await page.changes == [change])
        #expect(await router.received == nil)
    }

    @Test("a phone number that the model wrote isn't recorded as the owner's", arguments: [
        (EditOperation.replaceText, "Call 209-555-0142 or 209-555-0199"),
        (EditOperation.replaceAttr, "href=tel:209-555-0199"),
    ])
    func madeUpPhoneNumber(operation: EditOperation, value: String) async throws {
        let site = FileManager.default.temporaryDirectory
            .appendingPathComponent("SelectedElementToolsTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: site) }
        let link = SelectedElement(
            id: "n1", file: "src/pages/index.astro", tag: "a", text: "Call 209-555-0142",
            attributes: [.init(name: "href", value: "tel:2095550142")])
        let reply = try await Self.editTool(FakePage(link), selected: link, site: site)
            .call(arguments: Self.command(operation, value))
        #expect(reply == SelectedElementReply.applied)
        let numbers = PublicPhoneNumbers(sourceDirectory: site)
        // The block editor records every number in an edit, the old one and the new one.
        await numbers.recordTyped("209-555-0142 \(value)", before: "") { _, _, _ in "deadbeef" }.value
        #expect(try numbers.load() == ["2095550142"])
    }

    @Test("a style's card names the page's file, so that ⌘Z takes both edits back")
    func styleProposal() async throws {
        let page = FakePage(Self.heading)
        let tool = Self.editTool(page, selected: Self.heading) { proposal, apply in
            guard proposal.kind == .pageEdit(.style), proposal.filePaths == ["src/pages/index.astro"] else { return .failed }
            return await apply("color: green") ? .applied("color: green") : .failed
        }
        #expect(try await tool.call(arguments: Self.command(.setStyle, "color: blue")) == SelectedElementReply.applied)
        #expect(await page.changes == ["style n1 color: green"])
    }

    @Test("nothing changes when the page changed before the owner accepted")
    func changedBeforeAccept() async throws {
        let page = FakePage(Self.heading)
        let tool = Self.editTool(page, selected: Self.heading) { proposal, apply in
            await page.set(SelectedElement(id: "n1", file: "src/pages/index.astro", tag: "p", text: "Another block"))
            return await apply(proposal.text) ? .applied(proposal.text) : .failed
        }
        #expect(try await tool.call(arguments: Self.command(.replaceText, "Short")) == SelectedElementReply.failed)
        #expect(await page.changes.isEmpty)
    }

    @Test("nothing changes when the element is gone, or when the block editor is closed")
    func goneOrClosed() async throws {
        let command = Self.command(.replaceText, "Short")
        #expect(try await Self.editTool(FakePage(nil), selected: Self.heading).call(arguments: command) == SelectedElementReply.changed)
        #expect(try await Self.editTool(nil, selected: Self.heading).call(arguments: command) == SelectedElementReply.canvasNotOpen)
    }

    @Test("an attribute or a class that is the owner's code stays", arguments: [
        (EditOperation.replaceAttr, "href=/new"), (EditOperation.setStyle, "color: blue"),
    ])
    func ownersCode(operation: EditOperation, value: String) async throws {
        let page = FakePage(Self.heading, canSetAttributes: false)
        let reply = try await Self.editTool(page, selected: Self.heading).call(arguments: Self.command(operation, value))
        #expect(reply == SelectedElementReply.dynamicAttribute)
        #expect(await page.changes.isEmpty)
    }

    @Test("the owner can accept two suggestions of one turn for the same element")
    func twoSuggestions() async throws {
        let page = FakePage(Self.heading)
        let turn = AssistantTurnSelection(Self.heading)
        // The style's card waits, and the rewrite is made and accepted meanwhile.
        let tool = ApplyEditTool(
            bridge: IntentEditBridge(routerProvider: { _ in nil }), siteID: "s", contextSelector: nil,
            selection: .init(turn: turn, siteDirectory: URL(fileURLWithPath: "/tmp/s"), access: { page }),
            reviewer: { proposal, apply in
                _ = try? await Self.rewriteTool(page, turn: turn).call(arguments: .init(instruction: "shorter"))
                return await apply(proposal.text) ? .applied(proposal.text) : .failed
            })
        #expect(try await tool.call(arguments: Self.command(.setStyle, "color: blue")) == SelectedElementReply.applied)
        #expect(await page.changes == ["text n1 Short", "style n1 color: blue"])
    }

    @Test("an element in the component editor, and a style that isn't one, are refused with a reason")
    func refusals() async throws {
        let page = FakePage(Self.heading)
        let inComponent = SelectedElement(id: "n1", editor: .component, file: "src/components/Hero.astro", tag: "h1")
        #expect(try await Self.editTool(page, selected: inComponent).call(arguments: Self.command(.replaceText, "x"))
            == SelectedElementReply.inComponentEditor)
        #expect(try await Self.editTool(page, selected: Self.heading).call(arguments: Self.command(.setStyle, "blue"))
            == SelectedElementReply.badStyle)
        #expect(await page.changes.isEmpty)
    }

    @Test("another element still goes to the page's source, not to the selection")
    func anotherElement() async throws {
        let page = FakePage(Self.heading)
        let router = FakeRouter()
        _ = try await Self.editTool(page, router: router, selected: Self.heading)
            .call(arguments: Self.command(.applyInstruction, "shorter", selector: "h1", file: "src/pages/about.astro"))
        #expect(await page.changes.isEmpty)
        #expect(await router.received?.path == "src/pages/about.astro")
    }

    @Test("with nothing sent, the tool doesn't use what is selected now")
    func nothingSelected() async throws {
        let page = FakePage(Self.heading)
        let reply = try await Self.editTool(page, selected: nil).call(arguments: Self.command(.replaceText, "x"))
        #expect(reply == RewriteBlockReply.confirmation(for: .nothingSelected))
        #expect(try await Self.editTool(page, selected: nil).call(arguments: Self.command(.setStyle, "color: blue", selector: "h1"))
            .contains("only on the element"))
        #expect(await page.changes.isEmpty)
    }

    // MARK: - rewriteBlock

    @Test("a rewrite uses the element of the message, not a later click, and then knows the new text")
    func rewrite() async throws {
        let page = FakePage(Self.heading)
        let turn = AssistantTurnSelection(Self.heading)
        // The model makes up an id: none reaches it.
        let reply = try await Self.rewriteTool(page, turn: turn).call(arguments: .init(blockId: "n0", instruction: "shorter"))
        #expect(reply == RewriteBlockReply.confirmation(for: .success))
        #expect(await page.changes == ["text n1 Short"])
        #expect(turn.current?.text == "Short")
    }

    @Test("a rewrite of nothing, or of an element that changed, does nothing and says so")
    func rewriteRefusals() async throws {
        let page = FakePage(Self.heading)
        // An id that names a block is a made-up one too: the owner sent no element.
        let nothing = try await Self.rewriteTool(page, turn: AssistantTurnSelection())
            .call(arguments: .init(blockId: "n1", instruction: "shorter"))
        #expect(nothing == RewriteBlockReply.confirmation(for: .nothingSelected))
        let old = SelectedElement(id: "n1", file: "src/pages/index.astro", tag: "h1", text: "Older words")
        let changed = try await Self.rewriteTool(page, turn: AssistantTurnSelection(old)).call(arguments: .init(instruction: "shorter"))
        #expect(changed == SelectedElementReply.changed)
        #expect(await page.changes.isEmpty)
    }
}
#endif
