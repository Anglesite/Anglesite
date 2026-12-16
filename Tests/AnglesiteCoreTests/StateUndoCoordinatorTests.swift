import Foundation
import Testing
@testable import AnglesiteCore

/// #2358: ``StateUndoCoordinator`` makes an app-state change (an accepted brand voice) one Edit ▸
/// Undo step that ⇧⌘Z replays. Drives a real `UndoManager` with `groupsByEvent` off, as
/// `ContentUndoCoordinatorTests` does, and awaits `pendingApply` for the settled state.
@MainActor
struct StateUndoCoordinatorTests {
    private final class State: @unchecked Sendable {
        var value = "after"
    }

    private func makeUndoManager() -> UndoManager {
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        return undoManager
    }

    private func step(_ state: State) -> StateUndoCoordinator.Step {
        StateUndoCoordinator.Step(
            actionName: "Assistant Suggestion",
            undo: { state.value = "before"; return true },
            redo: { state.value = "after"; return true })
    }

    @Test func undoThenRedoRestoresEachSide() async {
        let undoManager = makeUndoManager()
        let coordinator = StateUndoCoordinator()
        coordinator.undoManager = undoManager
        let state = State()
        coordinator.register(step(state))
        #expect(undoManager.undoActionName == "Assistant Suggestion")

        undoManager.undo()
        await coordinator.pendingApply?.value
        #expect(state.value == "before")
        #expect(undoManager.canRedo)

        undoManager.redo()
        await coordinator.pendingApply?.value
        #expect(state.value == "after")
        #expect(undoManager.canUndo)
    }

    @Test func invalidateAllDropsPendingRecords() {
        let undoManager = makeUndoManager()
        let coordinator = StateUndoCoordinator()
        coordinator.undoManager = undoManager
        coordinator.register(step(State()))
        #expect(undoManager.canUndo)

        coordinator.invalidateAll()
        #expect(!undoManager.canUndo)
    }
}
