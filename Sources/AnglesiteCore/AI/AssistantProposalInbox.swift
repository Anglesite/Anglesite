import Foundation
import Observation

/// One change the assistant wants to make, waiting for the owner's decision (#2318). Rendered by
/// the app as a `SuggestionCard`: Use Suggestion (or the owner's edit) runs the change, Dismiss
/// drops it. Nothing in here writes anything.
///
/// Copy-free, like `OwnerPhrasing` (#2330): `AnglesiteCore` isn't localized, so the proposal says
/// *what kind* of change it is and the app words the card (`AssistantProposalCopy`).
public struct AssistantProposal: Identifiable, Equatable, Sendable {
    public let id: UUID
    /// What the change is; the app turns it into the card's label and detail.
    public let kind: Kind
    /// The proposed text, or for a change the owner can't edit as text (a theme, a plan), a
    /// summary of it. Empty means "make it empty" (e.g. a decorative image's description).
    public let text: String
    /// The site files the change writes, relative to `Source/`, when known before it runs. The
    /// app snapshots them around the change so the accept is one ⌘Z step. Empty when the change
    /// writes no site file, or files it can't name up front.
    public let filePaths: [String]
    /// The chat turn whose tool made this proposal (#2344), set by the assistant from
    /// ``AssistantContext/chatTurn``. `nil` means "the turn running when it arrives".
    public let chatTurn: UUID?
    /// True when a check before the card showed says the change may fail as written (#2407): the
    /// site gave a reason that doesn't rule the change out, but doesn't clear it either. The card
    /// says so; the owner can still edit the text or try it.
    public let mayNotApply: Bool

    public init(
        id: UUID = UUID(), kind: Kind, text: String, filePaths: [String] = [], chatTurn: UUID? = nil,
        mayNotApply: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.filePaths = filePaths
        self.chatTurn = chatTurn
        self.mayNotApply = mayNotApply
    }

    /// The same proposal, tagged with the chat turn that made it.
    public func tagged(chatTurn: UUID?) -> AssistantProposal {
        AssistantProposal(
            id: id, kind: kind, text: text, filePaths: filePaths, chatTurn: chatTurn, mayNotApply: mayNotApply)
    }

    /// The kinds of change the assistant proposes.
    public enum Kind: Equatable, Sendable {
        /// A chat edit to an element of the page.
        case pageEdit(PageChange)
        /// A chat rewrite of a block's text; `original` is the text it replaces.
        case blockRewrite(original: String)
        /// A description for an image the owner just placed on the live page.
        case imageDescription
        /// A built-in theme, by display name.
        case theme(name: String)
        /// Other colors for the look that the site has.
        case siteColors
        /// A social media plan saved as the site's social calendar: how many weeks, and its
        /// content topics. ``AssistantProposal/text`` lists the platforms.
        case socialCalendar(weeks: Int, pillars: [String])
        /// Links to published social posts, recorded on a blog post.
        case syndication(postTitle: String)
        /// A website integration (booking, contact form, …), by display name.
        case integration(name: String)
        /// The owner's brand-voice answers, saved for future suggestions.
        case brandVoice(BrandVoiceAnswers)

        /// What a ``pageEdit(_:)`` changes.
        public enum PageChange: Equatable, Sendable {
            case text, setting, image, instruction, style
        }

        /// Whether the owner can rewrite ``AssistantProposal/text`` before accepting. False for
        /// a change the text only summarizes.
        public var isEditable: Bool {
            switch self {
            case .pageEdit, .blockRewrite, .imageDescription, .syndication: return true
            case .theme, .siteColors, .socialCalendar, .integration, .brandVoice: return false
            }
        }

        /// True for a proposal a chat tool makes during a chat turn; stopping that turn withdraws
        /// it (``AssistantProposalInbox/stopChatTurn()``).
        public var comesFromChat: Bool { self != .imageDescription }
    }
}

/// What a chat tool tells the model when the owner dismisses its proposal (#2318, #2330). Model-
/// facing, so English; each also asks the model not to try again unasked.
public enum AssistantProposalReply {
    public static let themeDismissed =
        "You dismissed the theme, so the site's look is unchanged. Don't apply it again unless you're asked to."
    public static let socialCalendarDismissed =
        "You dismissed the social media plan, so nothing was saved. Don't save it again unless you're asked to."
    public static let syndicationDismissed =
        "You dismissed recording these links, so the post is unchanged. Don't record them again unless you're asked to."
    public static let integrationDismissed =
        "You dismissed this setup, so the site is unchanged. Don't set it up again unless you're asked to."
    public static let brandVoiceDismissed =
        "You dismissed saving the brand voice, so nothing was saved. Ask what to change before trying again."
}

/// Carries a tool's result out of a reviewer's apply closure.
actor AssistantResultBox<Value: Sendable> {
    private(set) var value: Value?
    func set(_ value: Value) { self.value = value }
}

/// How a proposal ended.
public enum AssistantProposalOutcome: Equatable, Sendable {
    /// The owner accepted; the change ran and landed with this text (the proposal's, or the
    /// owner's edit of it).
    case applied(String)
    /// The owner accepted, but the change did not land, and the owner then dismissed the card
    /// (or it was withdrawn) instead of trying again.
    case failed
    /// The owner dismissed it (or it was withdrawn: the asking task was cancelled, or the inbox
    /// was cleared). Nothing ran.
    case dismissed
}

/// Hands a proposal and the function that would carry it out to the owner, and returns once they
/// decide. Chat edit tools and the live-page image description take one of these instead of
/// writing directly. Production binds it to ``AssistantProposalInbox/review(_:apply:)``.
public typealias AssistantProposalReviewer =
    @Sendable (_ proposal: AssistantProposal, _ apply: @escaping @Sendable (String) async -> Bool) async -> AssistantProposalOutcome

/// The proposals waiting for the owner, oldest first (#2318). A caller awaits
/// ``review(_:apply:)``; the UI calls ``accept(_:text:)`` or ``dismiss(_:)``. `apply` runs only on
/// accept, at most once, and the caller resumes with its result.
///
/// Chat turns (#2330): stopping a turn can't cancel the tool that waits here — the assistant
/// drains the model's stream on a task it never cancels, because cancelling it traps the process.
/// So the chat tells the inbox when a turn begins and stops: ``stopChatTurn()`` withdraws that
/// turn's cards, and a card the stopped turn proposes later is refused at once. A card tagged
/// with an earlier turn (``AssistantProposal/chatTurn``, #2344) is refused too: that turn was
/// stopped or has ended, even when its late card arrives while a new turn runs.
///
/// One card per change (#2358): the model can call a tool twice for the same change in one
/// turn. A second proposal equal to one still waiting (same turn, kind, text and files) shows no
/// second card; it waits for the owner's decision on the first and gets the same outcome. One
/// equal to a change the owner already applied in this turn gets that result at once.
/// "Equal" means the exact text, on purpose (#2398): two wordings are two choices the owner may
/// want to compare, and a looser match could hide the one they'd pick.
@MainActor
@Observable
public final class AssistantProposalInbox {
    public private(set) var pending: [AssistantProposal] = []
    /// Proposals whose accept is running; the card disables its buttons meanwhile.
    public private(set) var applying: Set<UUID> = []
    /// Proposals the owner accepted but whose change did not land (#2330). They stay waiting, so
    /// the card can say so and the owner can try again or dismiss.
    public private(set) var failed: Set<UUID> = []

    @ObservationIgnored
    private var entries: [UUID: Entry] = [:]

    /// The chat turn now running (or last stopped); `nil` before the first turn.
    @ObservationIgnored
    private var chatTurn: UUID?
    /// Whether ``chatTurn`` was stopped. Only the current turn needs this flag: a card from any
    /// earlier turn is refused by its tag.
    @ObservationIgnored
    private var chatTurnStopped = false

    /// Changes applied in the current chat turn, so a repeat of one gets its result (#2358).
    @ObservationIgnored
    private var appliedThisTurn: [(proposal: AssistantProposal, outcome: AssistantProposalOutcome)] = []

    private struct Entry {
        let turn: UUID?
        let proposal: AssistantProposal
        let apply: @Sendable (String) async -> Bool
        /// The first caller's continuation (keyed by the proposal id), then any repeat's that
        /// joined it (#2358), each keyed by its own id so it can leave on cancel (#2398).
        var waiters: [(id: UUID, resume: (AssistantProposalOutcome) -> Void)]
    }

    /// Whether `a` and `b` ask for the same change: same kind, text and files.
    private static func sameChange(_ a: AssistantProposal, _ b: AssistantProposal) -> Bool {
        a.kind == b.kind && a.text == b.text && a.filePaths == b.filePaths
    }

    public init() {}

    /// Call when the chat sends a new prompt: chat proposals from now on belong to this turn.
    /// Returns the turn's id, for the chat to pass on in ``AssistantContext/chatTurn``.
    @discardableResult
    public func beginChatTurn() -> UUID {
        let turn = UUID()
        chatTurn = turn
        chatTurnStopped = false
        appliedThisTurn = []
        return turn
    }

    /// Call when the owner stops the chat turn: withdraws its waiting cards (each returns
    /// `.dismissed` to its tool) and refuses any it proposes later. A card already being applied
    /// finishes.
    public func stopChatTurn() {
        guard let turn = chatTurn else { return }
        chatTurnStopped = true
        let ids = entries.filter { $0.value.turn == turn && !applying.contains($0.key) }.map(\.key)
        for id in ids { finish(id, with: failed.contains(id) ? .failed : .dismissed) }
    }

    /// Shows `proposal` and waits for the owner. If the calling task is cancelled first, the
    /// proposal is withdrawn and this returns `.dismissed`.
    public func review(
        _ proposal: AssistantProposal, apply: @escaping @Sendable (String) async -> Bool
    ) async -> AssistantProposalOutcome {
        let id = proposal.id
        let turn = proposal.kind.comesFromChat ? (proposal.chatTurn ?? chatTurn) : nil
        if let turn, turn != chatTurn || chatTurnStopped { return .dismissed }
        if turn != nil {
            if let done = appliedThisTurn.first(where: { Self.sameChange($0.proposal, proposal) }) {
                return done.outcome
            }
            if let waiting = entries.first(where: {
                $0.value.turn == turn && Self.sameChange($0.value.proposal, proposal)
            }) {
                let waitingID = waiting.key
                // Join the waiting card. The first caller's task owns the card; this one only
                // waits on it, and on its own cancellation it leaves, with `.dismissed` (#2398).
                let joinID = UUID()
                return await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        // The card can't be gone here (no suspension since the lookup), but a
                        // dropped continuation would hang the caller, so don't rely on it.
                        guard !Task.isCancelled, entries[waitingID] != nil else {
                            continuation.resume(returning: .dismissed)
                            return
                        }
                        entries[waitingID]!.waiters.append((joinID, { continuation.resume(returning: $0) }))
                    }
                } onCancel: {
                    Task { @MainActor [weak self] in self?.leave(waitingID, waiter: joinID) }
                }
            }
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<AssistantProposalOutcome, Never>) in
                guard !Task.isCancelled else {
                    continuation.resume(returning: .dismissed)
                    return
                }
                entries[id] = Entry(
                    turn: turn, proposal: proposal, apply: apply,
                    waiters: [(id, { continuation.resume(returning: $0) })])
                pending.append(proposal)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.withdraw(id) }
        }
    }

    /// Runs the proposal's change with `text`. When it lands, the caller resumes with
    /// `.applied`. When it doesn't, the proposal stays waiting and is marked ``failed`` so the
    /// owner can try again or dismiss it. Ignored for an unknown id, or one already being applied.
    public func accept(_ id: UUID, text: String) async {
        guard let entry = entries[id], !applying.contains(id) else { return }
        applying.insert(id)
        let landed = await entry.apply(text)
        applying.remove(id)
        if landed {
            finish(id, with: .applied(text))
        } else if entries[id] != nil {
            failed.insert(id)
        }
    }

    /// Drops the proposal. Nothing more runs; the caller resumes with `.dismissed`, or with
    /// `.failed` when the owner's accept had already failed.
    public func dismiss(_ id: UUID) {
        guard !applying.contains(id) else { return }
        finish(id, with: failed.contains(id) ? .failed : .dismissed)
    }

    /// Drops every proposal not already being applied — e.g. when the window's site closes.
    public func dismissAll() {
        for id in entries.keys where !applying.contains(id) {
            finish(id, with: failed.contains(id) ? .failed : .dismissed)
        }
    }

    /// How many callers wait on the card `id` (the first caller and any repeat). For tests.
    func waiterCount(_ id: UUID) -> Int { entries[id]?.waiters.count ?? 0 }

    /// Removes a repeat caller that joined card `id` and resumes it with `.dismissed`; the card
    /// and its other callers stay. Ignored for the card's own (first) caller.

    private func leave(_ id: UUID, waiter: UUID) {
        guard waiter != id, let index = entries[id]?.waiters.firstIndex(where: { $0.id == waiter }) else { return }
        let left = entries[id]?.waiters.remove(at: index)
        left?.resume(.dismissed)
    }

    private func withdraw(_ id: UUID) {
        guard !applying.contains(id) else { return }
        finish(id, with: failed.contains(id) ? .failed : .dismissed)
    }

    private func finish(_ id: UUID, with outcome: AssistantProposalOutcome) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        pending.removeAll { $0.id == id }
        failed.remove(id)
        if case .applied = outcome, entry.turn != nil, entry.turn == chatTurn {
            appliedThisTurn.append((entry.proposal, outcome))
        }
        for waiter in entry.waiters { waiter.resume(outcome) }
    }
}
