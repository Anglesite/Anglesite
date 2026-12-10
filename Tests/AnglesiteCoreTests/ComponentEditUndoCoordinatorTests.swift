#if canImport(Darwin)
import Foundation
import Testing
@testable import AnglesiteCore

/// `ComponentEditUndoCoordinator` (#2316): the Component Editor outline's undo, which replays the
/// sidecar's own reversal of each structure write.
@MainActor
struct ComponentEditUndoCoordinatorTests {
    /// Records each replayed step and answers with a scripted outcome.
    private final class ReplaySpy {
        var replayed: [WireInverse] = []
        var outcome: ComponentEditReplayOutcome = .applied(freshInverse: nil)
        func replay(_ step: WireInverse) -> ComponentEditReplayOutcome {
            replayed.append(step)
            return outcome
        }
    }

    /// No run loop in a test, so close each registration's group ourselves (see
    /// `ContentUndoCoordinatorTests.makeUndoManager`).
    private func makeUndoManager() -> UndoManager {
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        return undoManager
    }

    private func makeCoordinator(_ undoManager: UndoManager) -> (ComponentEditUndoCoordinator, ReplaySpy) {
        let spy = ReplaySpy()
        let coordinator = ComponentEditUndoCoordinator { spy.replay($0) }
        coordinator.undoManager = undoManager
        return (coordinator, spy)
    }

    private func step(_ op: String, version: String) -> WireInverse {
        WireInverse(op: op, component: .object(["path": .string("src/components/Card.astro"), "baseVersion": .string(version)]))
    }

    @Test("undo replays the inverse, under the given name, and redo replays the undo's fresh reversal")
    func undoThenRedo() async {
        let undoManager = makeUndoManager()
        let (coordinator, spy) = makeCoordinator(undoManager)
        let inverse = step("insertBlock", version: "v2")
        let redo = step("deleteBlock", version: "v3")

        coordinator.registerApplied(forward: step("remove-node", version: "v1"), inverse: inverse, actionName: "Cut")
        #expect(undoManager.undoActionName == "Cut")

        spy.outcome = .applied(freshInverse: redo)
        undoManager.undo()
        await coordinator.pendingPerform?.value
        #expect(spy.replayed == [inverse])
        #expect(undoManager.canRedo)
        #expect(undoManager.redoActionName == "Cut")

        undoManager.redo()
        await coordinator.pendingPerform?.value
        #expect(spy.replayed == [inverse, redo])
    }

    @Test("an undo whose reply has no fresh reversal drops the guessed redo, which carries an old hash")
    func undoWithoutFreshInverseDropsRedo() async {
        let undoManager = makeUndoManager()
        let (coordinator, spy) = makeCoordinator(undoManager)
        coordinator.registerApplied(forward: step("remove-node", version: "v1"), inverse: step("insertBlock", version: "v2"), actionName: "Cut")

        spy.outcome = .applied(freshInverse: nil)
        undoManager.undo()
        await coordinator.pendingPerform?.value

        #expect(spy.replayed.count == 1)
        #expect(!undoManager.canRedo)
    }

    @Test("a fresh inverse from the undo reply replaces the stale redo step")
    func correctedRedo() async {
        let undoManager = makeUndoManager()
        let (coordinator, spy) = makeCoordinator(undoManager)
        let fresh = step("deleteBlock", version: "v3")
        coordinator.registerApplied(forward: step("insert-node", version: "v1"), inverse: step("deleteBlock", version: "v2"), actionName: "Paste")

        spy.outcome = .applied(freshInverse: fresh)
        undoManager.undo()
        await coordinator.pendingPerform?.value
        undoManager.redo()
        await coordinator.pendingPerform?.value

        #expect(spy.replayed.last == fresh)
    }

    @Test("a refused undo leaves nothing to redo")
    func rejectedUndo() async {
        let undoManager = makeUndoManager()
        let (coordinator, spy) = makeCoordinator(undoManager)
        coordinator.registerApplied(forward: step("move-node", version: "v1"), inverse: step("moveBlock", version: "v2"), actionName: "Move")

        spy.outcome = .rejected
        undoManager.undo()
        await coordinator.pendingPerform?.value

        #expect(!undoManager.canRedo)
    }

    @Test("invalidateAll drops every step, so a stale content hash never replays")
    func invalidateAll() {
        let undoManager = makeUndoManager()
        let (coordinator, _) = makeCoordinator(undoManager)
        coordinator.registerApplied(forward: step("remove-node", version: "v1"), inverse: step("insertBlock", version: "v2"), actionName: "Delete")
        #expect(undoManager.canUndo)

        coordinator.invalidateAll()

        #expect(!undoManager.canUndo)
    }
}
#endif
