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

    private func proposal(
        _ text: String = "We're open every day.", kind: AssistantProposal.Kind = .pageEdit(.text)
    ) -> AssistantProposal {
        AssistantProposal(kind: kind, text: text, filePaths: ["src/pages/index.astro"])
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

    @Test("a change that does not land keeps the card, marked failed, until the owner retries or dismisses")
    func failedApplyStaysForRetry() async {
        let inbox = AssistantProposalInbox()
        let recorder = Recorder()
        let p = proposal()
        let task = await startReview(inbox, p, landed: false, recorder: recorder)

        await inbox.accept(p.id, text: p.text)

        #expect(inbox.pending == [p])
        #expect(inbox.failed == [p.id])

        inbox.dismiss(p.id)
        #expect(await task.value == .failed)
        #expect(inbox.failed.isEmpty)
        #expect(await recorder.applied == [p.text])
    }

    @Test("trying again after a failure can still succeed")
    func retryAfterFailure() async {
        let inbox = AssistantProposalInbox()
        let attempts = Recorder()
        let p = proposal()
        let task = Task { @MainActor in
            await inbox.review(p) { text in
                await attempts.record(text)
                return await attempts.applied.count > 1
            }
        }
        while inbox.pending.isEmpty { await Task.yield() }

        await inbox.accept(p.id, text: "first")
        #expect(inbox.failed == [p.id])
        await inbox.accept(p.id, text: "second")

        #expect(await task.value == .applied("second"))
        #expect(inbox.failed.isEmpty)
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

    // MARK: - Chat turns (#2330)

    @Test("stopping a chat turn withdraws its cards but not an image description")
    func stopWithdrawsTurnCards() async {
        let inbox = AssistantProposalInbox()
        let recorder = Recorder()
        inbox.beginChatTurn()
        let edit = proposal("edit")
        let image = proposal("A red door", kind: .imageDescription)
        let editTask = await startReview(inbox, edit, recorder: recorder)
        let imageTask = await startReview(inbox, image, recorder: recorder)

        inbox.stopChatTurn()

        #expect(await editTask.value == .dismissed)
        #expect(inbox.pending == [image])
        inbox.dismiss(image.id)
        #expect(await imageTask.value == .dismissed)
        #expect(await recorder.applied.isEmpty)
    }

    @Test("a stopped turn's later proposals are refused, and the next turn's are shown")
    func stoppedTurnRefusesLaterProposals() async {
        let inbox = AssistantProposalInbox()
        let recorder = Recorder()
        inbox.beginChatTurn()
        inbox.stopChatTurn()

        let late = await inbox.review(proposal("late")) { _ in true }
        #expect(late == .dismissed)
        #expect(inbox.pending.isEmpty)

        inbox.beginChatTurn()
        let next = proposal("next")
        let task = await startReview(inbox, next, recorder: recorder)
        #expect(inbox.pending == [next])
        await inbox.accept(next.id, text: next.text)
        #expect(await task.value == .applied("next"))
    }
}
