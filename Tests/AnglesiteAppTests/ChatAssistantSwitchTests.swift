import Testing
import Foundation
import AnglesiteCore
@testable import AnglesiteAppCore

/// "Use the assistant" off (#2318) must stop chat for every backend, not only the on-device one:
/// an external LLM endpoint or ACP agent never reaches `FoundationModelAssistant.makeSession`, so
/// `ChatModel.send` checks the switch itself.
@Suite("Chat and the assistant switch")
@MainActor
struct ChatAssistantSwitchTests {
    private func makeChat() -> ChatModel {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-switch-\(UUID().uuidString)", isDirectory: true)
        return ChatModel(siteID: "test", siteDirectory: dir, configDirectory: dir, assistant: StubConversationalAssistant())
    }

    @Test("with the assistant off, send starts no turn and explains why")
    func offSendsNothing() {
        let chat = makeChat()
        chat.isAssistantOn = { false }
        let before = chat.messages.count

        chat.send("Make the heading bigger")

        #expect(chat.messages.count == before)
        #expect(!chat.isStreaming)
        #expect(chat.lastError == AssistantSwitch.turnedOffMessage)
    }

    @Test("with the assistant on, send starts a turn")
    func onSends() {
        let chat = makeChat()
        chat.isAssistantOn = { true }

        chat.send("Hello")

        #expect(chat.isStreaming)
        #expect(chat.lastError == nil)
        chat.cancel()
    }
}
