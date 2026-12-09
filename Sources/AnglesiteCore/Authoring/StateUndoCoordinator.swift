// UndoManager is a Darwin-only Foundation type, so this bridge compiles out elsewhere, exactly
// like `ContentUndoCoordinator` and `UndoBridge`.
#if canImport(Darwin)
import Foundation

/// Bridges changes to **app state** — not site files — into a window's `UndoManager`, so
/// Edit ▸ Undo (⌘Z) and Edit ▸ Redo (⇧⌘Z) reverse and replay them (#2358). First user: an
/// accepted assistant brand-voice save, which lives in the conventions engine and
/// `Config/conventions.json` (see `BrandVoiceUndo`).
///
/// Sibling of ``ContentUndoCoordinator``, with the same policy over the shared `UndoBridge`:
/// redo works (each registration also registers ``Step/reversed``), a failed undo re-arms ⌘Z
/// (`.retry`), and groups open only outside undo/redo processing. The difference is the record:
/// a ``Step`` carries its own effect as two closures, because app state has no single shape
/// (a path plus contents) that one applier could realize.
@MainActor
public final class StateUndoCoordinator {
    /// One reversible change: what ⌘Z runs, and what ⇧⌘Z runs after it.
    public struct Step: Sendable, Identifiable {
        /// Record identity, so ``invalidateAll()`` can drop each live record.
        public let id: UUID
        /// Menu action name, e.g. "Assistant Suggestion" → Edit ▸ Undo reads "Undo Assistant
        /// Suggestion".
        public let actionName: String
        /// Puts back the state before the change. Returns `false` when it could not.
        public let undo: @Sendable () async -> Bool
        /// Puts back the state after the change. Returns `false` when it could not.
        public let redo: @Sendable () async -> Bool

        public init(
            id: UUID = UUID(), actionName: String,
            undo: @escaping @Sendable () async -> Bool, redo: @escaping @Sendable () async -> Bool
        ) {
            self.id = id
            self.actionName = actionName
            self.undo = undo
            self.redo = redo
        }

        /// The same change read backwards — a fresh record whose undo is this one's redo.
        public var reversed: Step { Step(actionName: actionName, undo: redo, redo: undo) }
    }

    /// The focused window's undo manager. Weak: the window owns it. `nil` makes
    /// ``register(_:)`` a no-op.
    public weak var undoManager: UndoManager? {
        didSet { bridge.undoManager = undoManager }
    }

    private let bridge: UndoBridge<Step>
    /// Live registrations by record id, on either stack, kept current through the bridge's
    /// `onRegister`/`onFire` hooks, as in ``ContentUndoCoordinator``.
    private var tokens: [UUID: UndoBridge<Step>.Token] = [:]

    /// The in-flight effect of the most recent ⌘Z/⇧⌘Z. Exposed for tests.
    var pendingApply: Task<Void, Never>? { bridge.pendingPerform }

    public init() {
        bridge = UndoBridge(
            perform: { step in await step.undo() ? .succeeded : .retry },
            shouldOpenGroup: { undoManager in !undoManager.isUndoing && !undoManager.isRedoing }
        )
    }

    /// Registers a completed change. Call right after it lands.
    public func register(_ step: Step) {
        bridge.register(
            step, redo: step.reversed, actionName: step.actionName,
            onRegister: { [weak self] op, token in self?.tokens[op.id] = token },
            onFire: { [weak self] fired in self?.tokens[fired.id] = nil }
        )
    }

    /// Drops every pending record — call when the window's site changes, since each record
    /// restores the state of the site it was captured from.
    public func invalidateAll() {
        for token in tokens.values {
            bridge.remove(token)
        }
        tokens.removeAll()
    }
}
#endif
