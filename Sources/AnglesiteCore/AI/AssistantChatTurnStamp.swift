import Foundation
import Synchronization

/// The chat turn a conversation session is running now (#2344), and the element that turn is about,
/// shared by that session's tools.
///
/// Tools are built once per model session and live across turns, so they can't take a turn id
/// at construction. The assistant gives each session's tool set one stamp and sets it when a
/// turn starts on that session. A session runs one turn at a time, and a new turn that starts
/// while a stopped turn still drains gets a fresh session (and a fresh stamp). So a tool's card
/// is tagged with the turn that made it, even when it arrives after the owner started another.
public final class AssistantChatTurnStamp: Sendable {
    private let turn = Mutex<UUID?>(nil)

    /// The element that the owner selected for the turn now running.
    public let selection = AssistantTurnSelection()

    public init() {}

    /// The turn now running on this stamp's session, or `nil` outside chat.
    public var current: UUID? { turn.withLock { $0 } }

    /// Call when a turn starts on this stamp's session.
    public func set(_ chatTurn: UUID?, selectedElement: SelectedElement? = nil) {
        turn.withLock { $0 = chatTurn }
        selection.set(selectedElement)
    }

    /// Wraps `reviewer` so each proposal carries this stamp's turn at the moment the tool asks.
    public func tagging(_ reviewer: AssistantProposalReviewer?) -> AssistantProposalReviewer? {
        guard let reviewer else { return nil }
        return { [self] proposal, apply in
            await reviewer(proposal.tagged(chatTurn: current), apply)
        }
    }
}
