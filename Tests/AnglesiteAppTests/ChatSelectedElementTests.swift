import AnglesiteCore
import AnglesiteTestSupport
import Foundation
import FoundationModels
import Testing
@testable import AnglesiteAppCore

/// Each chat message goes with the page and the element that the owner had selected when they sent it.
@Suite("Chat and the selected element")
@MainActor
struct ChatSelectedElementTests {
    private static let heading = SelectedElement(id: "n1", file: "src/pages/about.astro", tag: "h1", text: "Fresh bread")
    private static let image = SelectedElement(
        id: "n2", file: "src/pages/about.astro", tag: "img", attributes: [.init(name: "alt", value: "A loaf")])

    private func makeChat(_ assistant: RecordingAssistant, situation: ChatSituation) -> ChatModel {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-selection-\(UUID().uuidString)", isDirectory: true)
        let chat = ChatModel(siteID: "test", siteDirectory: dir, configDirectory: dir, assistant: assistant)
        chat.isAssistantOn = { true }
        chat.situation = { situation }
        return chat
    }

    /// Sends a message, changes the selection at once, and returns what the assistant got.
    private func send(
        _ prompt: String, in chat: ChatModel, to assistant: RecordingAssistant, includesSelection: Bool = true,
        thenSelect next: SelectedElement? = nil
    ) async throws -> AssistantContext {
        let before = await assistant.contexts.count
        chat.send(prompt, includesSelection: includesSelection)
        if let next { chat.situation = { ChatSituation(pageRoute: "/other", element: next) } }
        try await waitUntil { await assistant.contexts.count > before }
        try await waitUntil { !chat.isStreaming }
        return try #require(await assistant.contexts.last)
    }

    @Test("a message goes with the element selected when it was sent, not with a later one")
    func keepsTheSelectionOfTheMoment() async throws {
        let assistant = RecordingAssistant()
        let chat = makeChat(assistant, situation: ChatSituation(pageRoute: "/about", element: Self.heading))
        let context = try await send("Make this shorter", in: chat, to: assistant, thenSelect: Self.image)
        #expect(context.currentPageRoute == "/about")
        #expect(context.selectedElement == Self.heading)
    }

    @Test("Leave Out holds for one message, and only for that element")
    func leaveOut() async throws {
        let assistant = RecordingAssistant()
        let chat = makeChat(assistant, situation: ChatSituation(pageRoute: "/about", element: Self.heading))

        chat.setSelectionLeftOut(true)
        #expect(chat.isSelectionLeftOut)
        let first = try await send("What are my hours?", in: chat, to: assistant)
        #expect(first.selectedElement == nil)
        #expect(first.currentPageRoute == "/about")
        #expect(!chat.isSelectionLeftOut)
        #expect(try await send("Make this shorter", in: chat, to: assistant).selectedElement == Self.heading)

        chat.setSelectionLeftOut(true)
        chat.situation = { ChatSituation(pageRoute: "/about", element: Self.image) }
        #expect(!chat.isSelectionLeftOut)
        #expect(try await send("What is this?", in: chat, to: assistant).selectedElement == Self.image)
    }

    @Test("a message that a button writes about the whole site takes no selection")
    func withoutSelection() async throws {
        let assistant = RecordingAssistant()
        let chat = makeChat(assistant, situation: ChatSituation(pageRoute: "/about", element: Self.heading))
        let context = try await send("Check my site", in: chat, to: assistant, includesSelection: false)
        #expect(context.selectedElement == nil)
        #expect(context.currentPageRoute == nil)
    }

    @Test("a pane that shows no page gives the assistant no page and no element")
    func otherPane() {
        let model = SiteWindowModel(
            contentGraph: SiteContentGraph(), knowledgeIndex: SiteKnowledgeIndex(), semanticRanker: nil,
            conventionsEngine: ProjectConventionsEngine(), runtimeFactory: NeverStartedSiteRuntimeFactory(),
            contentIndexerStore: ContentIndexerStore())
        #expect(model.chatSituation == ChatSituation(pageRoute: "/", element: nil))
        model.mainPaneMode = .graph
        #expect(model.chatSituation == ChatSituation())
    }

    @Test("the sign names the element in the owner's words")
    func sign() {
        #expect(SelectedElementCopy.title(of: Self.heading) == "Heading 1: Fresh bread")
        #expect(SelectedElementCopy.title(of: Self.image) == "Image: A loaf")
        let block = SelectedElement(id: "n3", file: "a.astro", tag: "Callout", blockName: "Callout")
        #expect(SelectedElementCopy.title(of: block) == "Callout")
        let long = SelectedElement(id: "n4", file: "a.astro", tag: "p", text: String(repeating: "word ", count: 40) + "\nend")
        #expect(SelectedElementCopy.title(of: long).count <= "Paragraph: ".count + 60)
        #expect(SelectedElementCopy.kind(of: .init(id: "n5", file: "a.astro", tag: "blockquote")) == "Blockquote")
        #expect(SelectedElementCopy.kind(of: .init(id: "n6", file: "a.astro", tag: "text")) == "Text")
    }
}

/// Keeps each turn's context and answers nothing.
private actor RecordingAssistant: ConversationalAssistant {
    private(set) var contexts: [AssistantContext] = []

    nonisolated var capabilities: AssistantCapabilities {
        AssistantCapabilities(
            supportsStreaming: true, supportsStructuredOutput: false, supportsVision: false,
            supportsTools: false, maxContextTokens: nil, providerName: "Stub")
    }

    func converse(prompt: String, context: AssistantContext) async throws -> AsyncStream<AssistantEvent> {
        contexts.append(context)
        return AsyncStream {
            $0.yield(.turnComplete(nil))
            $0.finish()
        }
    }

    func generate(prompt: String, context: AssistantContext) async throws -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func generateStructured<T: Generable & Sendable>(prompt: String, context: AssistantContext, resultType: T.Type) async throws -> T {
        throw AssistantError.unsupported("stub")
    }

    func cancel() async {}
    func resetSession() async {}
}
