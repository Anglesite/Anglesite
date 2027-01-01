// Foundation has `UndoManager` only on Darwin. This is the part of it that `UndoBridge` and a shell's Edit
// menu use, with the same names, so the code that registers a step is the same on each system.
#if !canImport(Darwin)

/// A window's undo and redo steps, in memory.
///
/// What is the same as in Foundation: a step that is registered while `undo()` runs goes on the redo stack,
/// one that is registered while `redo()` runs goes on the undo stack, and one that is registered at any
/// other time removes the redo steps. What is registered between `beginUndoGrouping()` and the
/// `endUndoGrouping()` that belongs to it is one step.
@MainActor
public final class UndoManager {
    private struct Action {
        /// Not retained, as in Foundation: the handler keeps what it needs.
        let target: ObjectIdentifier
        let perform: @MainActor () -> Void
    }

    private struct Group {
        var actions: [Action] = []
        var name = ""
    }

    private enum Pass { case none, undo, redo }

    private var undoStack: [Group] = []
    private var redoStack: [Group] = []
    /// The group that takes what is registered now, and how many `beginUndoGrouping()` calls are open.
    private var open: Group?
    private var depth = 0
    private var pass = Pass.none

    public init() {}

    /// Foundation can make one group of all that one pass of the run loop registers. There is no such run
    /// loop here, so this has no effect.
    public var groupsByEvent = false

    public var isUndoing: Bool { pass == .undo }
    public var isRedoing: Bool { pass == .redo }
    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoActionName: String { undoStack.last?.name ?? "" }
    public var redoActionName: String { redoStack.last?.name ?? "" }
    /// In English, as the other words of the Linux and Windows shells are.
    public var undoMenuItemTitle: String { undoActionName.isEmpty ? "Undo" : "Undo \(undoActionName)" }
    public var redoMenuItemTitle: String { redoActionName.isEmpty ? "Redo" : "Redo \(redoActionName)" }

    public func beginUndoGrouping() {
        depth += 1
        if open == nil { open = Group() }
    }

    public func endUndoGrouping() {
        guard depth > 0 else { return }
        depth -= 1
        guard depth == 0, let group = open else { return }
        open = nil
        push(group)
    }

    public func registerUndo<Target: AnyObject>(
        withTarget target: Target, handler: @escaping @MainActor (Target) -> Void
    ) {
        if pass == .none { redoStack = [] }
        let action = Action(target: ObjectIdentifier(target)) { [unowned target] in handler(target) }
        if open == nil { push(Group(actions: [action])) } else { open?.actions.append(action) }
    }

    /// Names the open group, or the last step when no group is open.
    public func setActionName(_ name: String) {
        if open != nil {
            open?.name = name
        } else if pass == .undo, !redoStack.isEmpty {
            redoStack[redoStack.count - 1].name = name
        } else if !undoStack.isEmpty {
            undoStack[undoStack.count - 1].name = name
        }
    }

    public func undo() {
        guard pass == .none, depth == 0, let group = undoStack.popLast() else { return }
        run(group, as: .undo)
    }

    public func redo() {
        guard pass == .none, depth == 0, let group = redoStack.popLast() else { return }
        run(group, as: .redo)
    }

    /// A step with nothing left in it goes too, so the menu doesn't offer one that does nothing.
    public func removeAllActions(withTarget target: AnyObject) {
        let id = ObjectIdentifier(target)
        func without(_ stack: [Group]) -> [Group] {
            stack.compactMap { group in
                var group = group
                group.actions.removeAll { $0.target == id }
                return group.actions.isEmpty ? nil : group
            }
        }
        undoStack = without(undoStack)
        redoStack = without(redoStack)
        open?.actions.removeAll { $0.target == id }
    }

    public func removeAllActions() {
        undoStack = []
        redoStack = []
        open?.actions = []
    }

    private func run(_ group: Group, as pass: Pass) {
        self.pass = pass
        // All that the handlers register is one step in the opposite direction.
        beginUndoGrouping()
        open?.name = group.name
        for action in group.actions.reversed() { action.perform() }
        endUndoGrouping()
        self.pass = .none
    }

    private func push(_ group: Group) {
        guard !group.actions.isEmpty else { return }
        if pass == .undo { redoStack.append(group) } else { undoStack.append(group) }
    }
}
#endif
