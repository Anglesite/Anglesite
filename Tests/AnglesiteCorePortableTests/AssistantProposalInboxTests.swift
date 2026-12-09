import Foundation
import Testing
@testable import AnglesiteCore

@Suite("AssistantProposalInbox")
@MainActor
struct AssistantProposalInboxTests {
    private actor Recorder {
        private(set) var applied: [String] = []
        func record(_ text: String) { applied.append(text) }
    }

    private func proposal(_ text: String = "We're open every day.") -> AssistantProposal {
        AssistantProposal(label: "Suggested edit", text: text, fieldLabel: "Text", filePath: "src/pages/index.astro")
    }

    /// Starts a review and waits until the inbox shows it.
    private func startReview(
        _ inbox: AssistantProposalInbox, _ proposal: AssistantProposal,
        landed: Bool = true, recorder: Recorder
    ) async -> Task<AssistantProposalOutcome, Never> {
        let task = Task { @MainActor in
            await inbox.review(proposal) { text in
                await recorder.record(text)
                return landed
            }
        }
        while !inbox.pending.contains(where: { $0.id == proposal.id }) { await Task.yield() }
        return task
    }

    @Test("a proposal waits, and nothing runs until the owner decides")
    func waitsForOwner() async {
        let inbox = AssistantProposalInbox()
        let recorder = Recorder()
        let p = proposal()
        let task = await startReview(inbox, p, recorder: recorder)

        #expect(inbox.pending == [p])
        #expect(await recorder.applied.isEmpty)

        inbox.dismiss(p.id)
        #expect(await task.value == .dismissed)
        #expect(await recorder.applied.isEmpty)
        #expect(inbox.pending.isEmpty)
    }

    @Test("accepting runs the change once, with the owner's text")
    func acceptRunsOnce() async {
        let inbox = AssistantProposalInbox()
        let recorder = Recorder()
        let p = proposal()
        let task = await startReview(inbox, p, recorder: recorder)

        await inbox.accept(p.id, text: "Open seven days a week.")
        await inbox.accept(p.id, text: "Again")

        #expect(await task.value == .applied("Open seven days a week."))
        #expect(await recorder.applied == ["Open seven days a week."])
        #expect(inbox.pending.isEmpty)
        #expect(inbox.applying.isEmpty)
    }

    @Test("a change that does not land reports failed")
    func failedApply() async {
        let inbox = AssistantProposalInbox()
        let recorder = Recorder()
        let p = proposal()
        let task = await startReview(inbox, p, landed: false, recorder: recorder)

        await inbox.accept(p.id, text: p.text)

        #expect(await task.value == .failed)
    }

    @Test("cancelling the asking task withdraws the proposal")
    func cancelWithdraws() async {
        let inbox = AssistantProposalInbox()
        let recorder = Recorder()
        let p = proposal()
        let task = await startReview(inbox, p, recorder: recorder)

        task.cancel()

        #expect(await task.value == .dismissed)
        while !inbox.pending.isEmpty { await Task.yield() }
        #expect(await recorder.applied.isEmpty)
    }

    @Test("dismissAll drops every waiting proposal")
    func dismissAll() async {
        let inbox = AssistantProposalInbox()
        let recorder = Recorder()
        let first = await startReview(inbox, proposal("a"), recorder: recorder)
        let second = await startReview(inbox, proposal("b"), recorder: recorder)

        inbox.dismissAll()

        #expect(await first.value == .dismissed)
        #expect(await second.value == .dismissed)
        #expect(inbox.pending.isEmpty)
    }
}
