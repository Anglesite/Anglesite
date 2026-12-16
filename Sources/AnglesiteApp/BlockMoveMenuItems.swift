import SwiftUI
import AnglesiteCore

/// Move Up / Move Down for whichever structure owns keyboard focus (#2293): a page-canvas block
/// (`WYSIWYGCanvasController.moveSelectedBlock(_:)`) or a Component Editor outline node
/// (`ComponentEditorModel.moveSelectedNode(_:)`). Each action is `nil` when there is no
/// selection or it is already first/last, which disables the menu item — the same optional-closure
/// shape as `NavigatorSelectionActions`.
struct BlockMoveActions {
    let moveUp: (@MainActor () -> Void)?
    let moveDown: (@MainActor () -> Void)?
}

private struct FocusedCanvasBlockMoveActionsKey: FocusedValueKey { typealias Value = BlockMoveActions }
private struct FocusedOutlineMoveActionsKey: FocusedValueKey { typealias Value = BlockMoveActions }

extension FocusedValues {
    /// Published scene-wide by `SiteWindow` while the canvas holds AppKit keyboard focus —
    /// `focusedSceneValue`, because SwiftUI focus can't see into the raw `WKWebView` (see
    /// `WYSIWYGCanvasController.hasKeyboardFocus`).
    var canvasBlockMoveActions: BlockMoveActions? {
        get { self[FocusedCanvasBlockMoveActionsKey.self] }
        set { self[FocusedCanvasBlockMoveActionsKey.self] = newValue }
    }

    /// Published by the Component Editor's outline `List` with a plain `focusedValue`, so it is
    /// live only while that list has SwiftUI focus.
    var outlineMoveActions: BlockMoveActions? {
        get { self[FocusedOutlineMoveActionsKey.self] }
        set { self[FocusedOutlineMoveActionsKey.self] = newValue }
    }
}

/// Edit ▸ Move Up (⌥⌘↑) / Move Down (⌥⌘↓) — the non-drag alternative to reordering by drag
/// (WCAG 2.2 SC 2.5.7, #2293). A `View`, not its own `Commands` group: `NavigatorEditCommands`
/// places it right after Duplicate, so the order doesn't hang on how SwiftUI stacks two groups
/// that share the `.pasteboard` anchor. The outline wins when both are published: it only
/// publishes while its list has focus, and the canvas only while the web view does, so in
/// practice at most one is live.
struct BlockMoveMenuItems: View {
    @FocusedValue(\.canvasBlockMoveActions) private var canvasActions
    @FocusedValue(\.outlineMoveActions) private var outlineActions

    private var actions: BlockMoveActions? { outlineActions ?? canvasActions }

    var body: some View {
        Button("Move Up") { actions?.moveUp?() }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            .disabled(actions?.moveUp == nil)
        Button("Move Down") { actions?.moveDown?() }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(actions?.moveDown == nil)
    }
}

/// Tells VoiceOver where a moved block or outline node landed (#2293): direction plus its new
/// place, counted from 1. Posted after every applied Move Up / Move Down — a direct answer to the
/// owner's own command, so it doesn't wait on `AppSettings.announcesLiveUpdates` (that setting
/// covers unprompted streaming updates).
enum BlockMoveAnnouncement {
    static func text(direction: SiblingMove.Direction, newIndex: Int, siblingCount: Int) -> String {
        let position = newIndex + 1
        switch direction {
        case .up:
            return String(localized: "Moved up. Position \(position) of \(siblingCount).")
        case .down:
            return String(localized: "Moved down. Position \(position) of \(siblingCount).")
        }
    }

    @MainActor
    static func post(direction: SiblingMove.Direction, newIndex: Int, siblingCount: Int) {
        AccessibilityNotification.Announcement(
            text(direction: direction, newIndex: newIndex, siblingCount: siblingCount)).post()
    }

    /// Block Paste's announcement (#2316) — same position wording as a move.
    static func pastedText(newIndex: Int, siblingCount: Int) -> String {
        String(localized: "Pasted. Position \(newIndex + 1) of \(siblingCount).")
    }

    @MainActor
    static func postPasted(newIndex: Int, siblingCount: Int) {
        AccessibilityNotification.Announcement(pastedText(newIndex: newIndex, siblingCount: siblingCount)).post()
    }

    /// Reads out a problem with the owner's own outline command (#2316), e.g. a Copy that failed.
    @MainActor
    static func postProblem(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}
