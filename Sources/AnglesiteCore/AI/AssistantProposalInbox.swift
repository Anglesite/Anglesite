import Foundation
import Observation

/// One change the assistant wants to make, waiting for the owner's decision (#2318). Rendered by
/// the app as a `SuggestionCard`: Use Suggestion (or the owner's edit) runs the change, Dismiss
/// drops it. Nothing in here writes anything.
public struct AssistantProposal: Identifiable, Equatable, Sendable {
    public let id: UUID
    /// What the change is, e.g. "Suggested edit" or "Suggested image description".
    public let label: String
    /// Optional context: why, and what it replaces.
    public let detail: String?
    /// The proposed text. Empty means "make it empty" (e.g. a decorative image's description).
    public let text: String
    /// The editor's placeholder while the owner edits `text`.
    public let fieldLabel: String
    /// Shown instead of `text` when it is empty.
    public let emptyExplanation: String
    /// The site file the change lands in, relative to `Source/`, when known before it runs. The
    /// app snapshots it around the change so the accept is one ⌘Z step.
    public let filePath: String?

    public init(
        id: UUID = UUID(), label: String, detail: String? = nil, text: String, fieldLabel: String,
        emptyExplanation: String = "", filePath: String? = nil
    ) {
        self.id = id
        self.label = label
        self.detail = detail
        self.text = text
        self.fieldLabel = fieldLabel
        self.emptyExplanation = emptyExplanation
        self.filePath = filePath
    }
}

/// How a proposal ended.
public enum AssistantProposalOutcome: Equatable, Sendable {
    /// The owner accepted; the change ran and landed with this text (the proposal's, or the
    /// owner's edit of it).
    case applied(String)
    /// The owner accepted, but the change did not land.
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
@MainActor
@Observable
public final class AssistantProposalInbox {
    public private(set) var pending: [AssistantProposal] = []
    /// Proposals whose accept is running; the card disables its buttons meanwhile.
    public private(set) var applying: Set<UUID> = []

    @ObservationIgnored
    private var entries: [UUID: Entry] = [:]

    private struct Entry {
        let apply: @Sendable (String) async -> Bool
        let resume: (AssistantProposalOutcome) -> Void
    }

    public init() {}

    /// Shows `proposal` and waits for the owner. If the calling task is cancelled first, the
    /// proposal is withdrawn and this returns `.dismissed`.
    public func review(
        _ proposal: AssistantProposal, apply: @escaping @Sendable (String) async -> Bool
    ) async -> AssistantProposalOutcome {
        let id = proposal.id
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<AssistantProposalOutcome, Never>) in
                guard !Task.isCancelled else {
                    continuation.resume(returning: .dismissed)
                    return
                }
                entries[id] = Entry(apply: apply, resume: { continuation.resume(returning: $0) })
                pending.append(proposal)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.withdraw(id) }
        }
    }

    /// Runs the proposal's change with `text` and resumes the caller with the result. Ignored
    /// for an unknown id, or one already being applied.
    public func accept(_ id: UUID, text: String) async {
        guard let entry = entries[id], !applying.contains(id) else { return }
        applying.insert(id)
        let landed = await entry.apply(text)
        applying.remove(id)
        finish(id, with: landed ? .applied(text) : .failed)
    }

    /// Drops the proposal without running anything.
    public func dismiss(_ id: UUID) {
        guard !applying.contains(id) else { return }
        finish(id, with: .dismissed)
    }

    /// Drops every proposal not already being applied — e.g. when the window's site closes.
    public func dismissAll() {
        for id in entries.keys where !applying.contains(id) {
            finish(id, with: .dismissed)
        }
    }

    private func withdraw(_ id: UUID) {
        guard !applying.contains(id) else { return }
        finish(id, with: .dismissed)
    }

    private func finish(_ id: UUID, with outcome: AssistantProposalOutcome) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        pending.removeAll { $0.id == id }
        entry.resume(outcome)
    }
}
