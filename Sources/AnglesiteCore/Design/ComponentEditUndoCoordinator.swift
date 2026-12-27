// UndoManager is a Darwin-only Foundation type — see UndoBridge.swift's header for the same
// rationale; this coordinator compiles out on non-Darwin for the identical reason.
#if canImport(Darwin)
import Foundation

/// What a `ComponentEditUndoCoordinator.Performer` reports after replaying one reversal.
public enum ComponentEditReplayOutcome: Sendable {
    /// The sidecar refused the replay (for example, the file changed since) — nothing changed.
    case rejected
    /// The replay landed. `freshInverse` is the sidecar's own reversal of what was just done,
    /// computed against the new tree; it replaces the guessed next step. With `nil` the guessed
    /// step is dropped: it carries the content hash from before two writes, so the sidecar
    /// would refuse it as stale and the owner would see a false conflict.
    case applied(freshInverse: WireInverse?)
}

/// Undo and redo for the Component Editor's outline writes (#2316: Cut, Paste, Move Up/Down) —
/// the Component Editor had no undo before. Every step is a `WireInverse` the sidecar computed:
/// replayed verbatim through the edit router, never rebuilt on the app side, because node ids
/// are positional and the sidecar renumbers them on every parse. Sibling of
/// ``WYSIWYGUndoCoordinator``; the stack mechanics live in the shared `UndoBridge`.
@MainActor
public final class ComponentEditUndoCoordinator {
    /// Replays one reversal against the component file and reports the outcome. Typically
    /// `ComponentEditorModel`'s replay, which also adopts the fresh model.
    public typealias Performer = @MainActor @Sendable (WireInverse) async -> ComponentEditReplayOutcome

    /// The focused window's undo manager. Weak: the window owns it.
    public weak var undoManager: UndoManager? {
        didSet { bridge.undoManager = undoManager }
    }

    private let bridge: UndoBridge<WireInverse>

    /// Every token the bridge made for this coordinator, on either stack, so ``invalidateAll()``
    /// can reach them. Fired tokens stay here until then; removing one is a harmless no-op.
    private var tokens: [UndoBridge<WireInverse>.Token] = []

    public init(perform: @escaping Performer) {
        bridge = UndoBridge { inverse in
            switch await perform(inverse) {
            case .rejected:
                return .rejected
            case .applied(let freshInverse):
                // `.rejected` here only removes the guessed opposite step; the replay did land.
                guard let freshInverse else { return .rejected }
                return .corrected(freshInverse)
            }
        }
    }

    /// Registers one applied write. `inverse` is the sidecar's reversal from the write's reply;
    /// `forward` is the write itself, kept as the redo step until the undo's own reply supplies
    /// an accurate one (or dropped, when that reply has none). `actionName` is the Edit-menu name ("Undo Cut").
    public func registerApplied(forward: WireInverse, inverse: WireInverse, actionName: String) {
        bridge.register(
            inverse, redo: forward, actionName: actionName,
            onRegister: { [weak self] _, token in self?.tokens.append(token) })
    }

    /// Drops every pending undo and redo step. Call after any write to the component that is not
    /// itself undoable (a style or prop edit, Extract into Component): each step carries the
    /// file's content hash from when it was recorded, so the sidecar would refuse it as stale and
    /// the owner would see a "changed outside Anglesite" notice for their own edit.
    public func invalidateAll() {
        for token in tokens { bridge.remove(token) }
        tokens = []
    }

    /// The in-flight replay from the most recent undo/redo, for tests to await.
    var pendingPerform: Task<Void, Never>? { bridge.pendingPerform }
}
#endif
