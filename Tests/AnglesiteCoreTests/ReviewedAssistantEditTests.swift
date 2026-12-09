import Testing
import Foundation
@testable import AnglesiteCore

/// #2318: with a reviewer, the chat's edit tools and the live-page image description wait for the
/// owner. Nothing runs on Dismiss; Use Suggestion runs the change once, with the owner's text.

@Suite("RewriteBlockReply.dismissed")
struct RewriteBlockReplyDismissedTests {
    @Test("dismissed says the block is unchanged")
    func dismissedExplains() {
        #expect(RewriteBlockReply.confirmation(for: .dismissed).contains("unchanged"))
    }
}

#if compiler(>=6.4) && canImport(FoundationModels)
import FoundationModels

private actor RecordingRouter: EditRouter {
    private(set) var received: [EditMessage] = []
    func apply(_ message: EditMessage) async -> EditReply {
        received.append(message)
        return EditReply(id: message.id, status: .applied, message: "ok")
    }
}

/// A reviewer that answers every proposal the same way and records what it was shown.
private actor ScriptedReviewer {
    enum Answer { case accept(String?), dismiss }
    private let answer: Answer
    private(set) var shown: [AssistantProposal] = []
    init(_ answer: Answer) { self.answer = answer }

    func review(_ proposal: AssistantProposal, _ apply: @Sendable (String) async -> Bool) async -> AssistantProposalOutcome {
        shown.append(proposal)
        switch answer {
        case .dismiss:
            return .dismissed
        case .accept(let edited):
            let text = edited ?? proposal.text
            return await apply(text) ? .applied(text) : .failed
        }
    }

    nonisolated var reviewer: AssistantProposalReviewer {
        { proposal, apply in await self.review(proposal, apply) }
    }
}

@Suite("ApplyEditTool with a reviewer")
struct ApplyEditToolReviewTests {
    private let element: JSONValue = .object(["tag": .string("h1"), "classes": .array([]), "nthChild": .int(1)])
    private let command = GeneratedEditCommand(
        filePath: "src/pages/about.md", selector: "h1", operation: .replaceText,
        value: "About Us", explanation: "rename heading")

    @Test("Dismiss sends nothing to the site and tells the model the page is unchanged")
    func dismissSendsNothing() async throws {
        let router = RecordingRouter()
        let reviewer = ScriptedReviewer(.dismiss)
        let tool = ApplyEditTool(
            bridge: IntentEditBridge(routerProvider: { _ in router }, makeID: { "id" }),
            siteID: "site1", contextSelector: element, reviewer: reviewer.reviewer)

        let out = try await tool.call(arguments: command)

        #expect(await router.received.isEmpty)
        #expect(out.contains("unchanged"))
        let shown = await reviewer.shown
        #expect(shown.count == 1)
        #expect(shown.first?.text == "About Us")
        #expect(shown.first?.filePath == "src/pages/about.md")
    }

    @Test("Use Suggestion with an edit sends the owner's text, once")
    func acceptSendsEditedText() async throws {
        let router = RecordingRouter()
        let reviewer = ScriptedReviewer(.accept("About Our Bakery"))
        let tool = ApplyEditTool(
            bridge: IntentEditBridge(routerProvider: { _ in router }, makeID: { "id" }),
            siteID: "site1", contextSelector: element, reviewer: reviewer.reviewer)

        let out = try await tool.call(arguments: command)

        let received = await router.received
        #expect(received.count == 1)
        #expect(received.first?.value == .string("About Our Bakery"))
        #expect(out.contains("Applied"))
    }
}

@Suite("RewriteBlockTool with a reviewer")
struct RewriteBlockToolReviewTests {
    private actor Access: WYSIWYGBlockTextAccess {
        private(set) var submitted: [String] = []
        func blockText(_ id: String) async -> String? { "Original paragraph." }
        func submitRewrite(blockId: String, newText: String) async -> Bool {
            submitted.append(newText)
            return true
        }
        func selectedBlockId() async -> String? { nil }
    }

    private struct WritingHelp: WritingHelpAssisting {
        func rewrite(text: String, instruction: String, preamble: String?, siteID: String, siteDirectory: URL) async -> WritingHelpOutcome {
            .rewritten("Punchier paragraph.")
        }
    }

    @Test("Dismiss leaves the block unchanged")
    func dismissLeavesBlock() async throws {
        let access = Access()
        let tool = RewriteBlockTool(
            accessProvider: { access }, writingHelp: WritingHelp(),
            siteID: "s", siteDirectory: URL(fileURLWithPath: "/tmp/site"),
            reviewer: ScriptedReviewer(.dismiss).reviewer)

        let reply = try await tool.call(arguments: .init(blockId: "b1", instruction: "punchier"))

        #expect(await access.submitted.isEmpty)
        #expect(reply == RewriteBlockReply.confirmation(for: .dismissed))
    }

    @Test("Use Suggestion submits the rewrite once")
    func acceptSubmits() async throws {
        let access = Access()
        let tool = RewriteBlockTool(
            accessProvider: { access }, writingHelp: WritingHelp(),
            siteID: "s", siteDirectory: URL(fileURLWithPath: "/tmp/site"),
            reviewer: ScriptedReviewer(.accept(nil)).reviewer)

        let reply = try await tool.call(arguments: .init(blockId: "b1", instruction: "punchier"))

        #expect(await access.submitted == ["Punchier paragraph."])
        #expect(reply == RewriteBlockReply.confirmation(for: .success))
    }
}
#endif
