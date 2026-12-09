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

    // MARK: - Turn tags (#2344)

    @Test("a stopped turn's card that arrives during the next turn is refused")
    func lateCardFromStoppedTurnRefused() async {
        let inbox = AssistantProposalInbox()
        let recorder = Recorder()
        let stopped = inbox.beginChatTurn()
        inbox.stopChatTurn()
        let current = inbox.beginChatTurn()

        let late = await inbox.review(proposal("late").tagged(chatTurn: stopped)) { _ in true }
        #expect(late == .dismissed)
        #expect(inbox.pending.isEmpty)

        let next = proposal("next").tagged(chatTurn: current)
        let task = await startReview(inbox, next, recorder: recorder)
        #expect(inbox.pending.map(\.id) == [next.id])
        await inbox.accept(next.id, text: next.text)
        #expect(await task.value == .applied("next"))
    }

    @Test("a finished turn's late card is refused too")
    func lateCardFromFinishedTurnRefused() async {
        let inbox = AssistantProposalInbox()
        let earlier = inbox.beginChatTurn()
        inbox.beginChatTurn()

        let late = await inbox.review(proposal("late").tagged(chatTurn: earlier)) { _ in true }
        #expect(late == .dismissed)
        #expect(inbox.pending.isEmpty)
    }

    // MARK: - One card per change (#2358)

    @Test("a repeat of a waiting change shows no second card and gets the same outcome")
    func repeatJoinsWaitingCard() async {
        let inbox = AssistantProposalInbox()
        let recorder = Recorder()
        let turn = inbox.beginChatTurn()
        let first = proposal("Hello").tagged(chatTurn: turn)
        let firstTask = await startReview(inbox, first, recorder: recorder)
        let repeatTask = Task { @MainActor in
            await inbox.review(proposal("Hello").tagged(chatTurn: turn)) { text in
                await recorder.record("repeat:" + text)
                return true
            }
        }
        for _ in 0..<20 { await Task.yield() }
        #expect(inbox.pending.map(\.id) == [first.id])

        await inbox.accept(first.id, text: "Hello")

        #expect(await firstTask.value == .applied("Hello"))
        #expect(await repeatTask.value == .applied("Hello"))
        #expect(await recorder.applied == ["Hello"])
    }

    @Test("a repeat of a change applied in this turn gets its result without a card")
    func repeatAfterApplyReturnsResult() async {
        let inbox = AssistantProposalInbox()
        let recorder = Recorder()
        let turn = inbox.beginChatTurn()
        let first = proposal("Hello").tagged(chatTurn: turn)
        let task = await startReview(inbox, first, recorder: recorder)
        await inbox.accept(first.id, text: "Hi")
        #expect(await task.value == .applied("Hi"))

        let again = await inbox.review(proposal("Hello").tagged(chatTurn: turn)) { _ in true }
        #expect(again == .applied("Hi"))
        #expect(inbox.pending.isEmpty)

        // A new turn may ask for the same change again: it gets a card.
        let next = inbox.beginChatTurn()
        let fresh = proposal("Hello").tagged(chatTurn: next)
        let freshTask = await startReview(inbox, fresh, recorder: recorder)
        #expect(inbox.pending.map(\.id) == [fresh.id])
        inbox.dismiss(fresh.id)
        #expect(await freshTask.value == .dismissed)
    }

    @Test("a cancelled repeat leaves the card; the first caller still decides (#2398)")
    func cancelledRepeatLeaves() async {
        let inbox = AssistantProposalInbox()
        let recorder = Recorder()
        let turn = inbox.beginChatTurn()
        let first = proposal("Hello").tagged(chatTurn: turn)
        let firstTask = await startReview(inbox, first, recorder: recorder)
        let repeatTask = Task { @MainActor in
            await inbox.review(proposal("Hello").tagged(chatTurn: turn)) { _ in true }
        }
        // Cancel only once the repeat has joined, so this tests `leave`, not the early return.
        while inbox.waiterCount(first.id) < 2 { await Task.yield() }

        repeatTask.cancel()
        #expect(await repeatTask.value == .dismissed)
        #expect(inbox.waiterCount(first.id) == 1)
        #expect(inbox.pending.map(\.id) == [first.id])

        await inbox.accept(first.id, text: "Hello")
        #expect(await firstTask.value == .applied("Hello"))
        #expect(await recorder.applied == ["Hello"])
    }

    @Test("a repeat cancelled after the owner accepts keeps the result (#2403 review)")
    func repeatCancelledAfterAccept() async {
        let inbox = AssistantProposalInbox()
        let recorder = Recorder()
        let turn = inbox.beginChatTurn()
        let first = proposal("Hello").tagged(chatTurn: turn)
        let firstTask = await startReview(inbox, first, recorder: recorder)
        let repeatTask = Task { @MainActor in
            await inbox.review(proposal("Hello").tagged(chatTurn: turn)) { _ in true }
        }
        while inbox.waiterCount(first.id) < 2 { await Task.yield() }

        await inbox.accept(first.id, text: "Hello")
        repeatTask.cancel()
        #expect(await repeatTask.value == .applied("Hello"))
        #expect(await firstTask.value == .applied("Hello"))
        #expect(await recorder.applied == ["Hello"])
    }

    @Test("a different change in the same turn gets its own card")
    func differentChangeGetsCard() async {
        let inbox = AssistantProposalInbox()
        let recorder = Recorder()
        let turn = inbox.beginChatTurn()
        let a = proposal("One").tagged(chatTurn: turn)
        let b = proposal("Two").tagged(chatTurn: turn)
        let ta = await startReview(inbox, a, recorder: recorder)
        let tb = await startReview(inbox, b, recorder: recorder)
        #expect(inbox.pending.map(\.id) == [a.id, b.id])
        inbox.dismissAll()
        #expect(await ta.value == .dismissed)
        #expect(await tb.value == .dismissed)
    }

    @Test("the turn stamp tags each card with the turn it holds when the tool asks")
    func stampTagsProposals() async {
        let stamp = AssistantChatTurnStamp()
        let seen = SeenTurns()
        let tagging = stamp.tagging { proposal, _ in
            await seen.add(proposal.chatTurn)
            return .dismissed
        }
        let first = UUID(), second = UUID()
        stamp.set(first)
        _ = await tagging?(proposal("a")) { _ in true }
        stamp.set(second)
        _ = await tagging?(proposal("b")) { _ in true }

        #expect(await seen.turns == [first, second])
        #expect(stamp.tagging(nil) == nil)
    }
}

private actor SeenTurns {
    private(set) var turns: [UUID?] = []
    func add(_ turn: UUID?) { turns.append(turn) }
}
