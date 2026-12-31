import Foundation

/// Read/write seam from a chat `Tool` (which lives in `AnglesiteCore`) into the live WYSIWYG
/// canvas (which lives in `AnglesiteApp` — the wrong dependency direction for a direct reference,
/// confirmed by inspection: `AnglesiteCore` cannot import `AnglesiteApp`). `WYSIWYGCanvasController`
/// conforms to this in `AnglesiteApp` (Task 8); `AnglesiteCore` only ever sees it as `any
/// WYSIWYGBlockTextAccess`, exactly the pattern `IntentEditBridge` already uses for the legacy
/// overlay editor's own cross-module seam.
public protocol WYSIWYGBlockTextAccess: Sendable {
    /// The block's current plain text, or `nil` when no block with this id exists (e.g. it was
    /// deleted, or the canvas isn't mounted at all).
    func blockText(_ id: String) async -> String?
    /// Submits `newText` as a full plain-text replacement for the block's rich text (an `editText`
    /// op — see plan Global Constraints on formatting loss). Returns whether the op applied.
    func submitRewrite(blockId: String, newText: String) async -> Bool
    /// The id of the block currently selected in the canvas, or `nil` when nothing is selected
    /// (or no canvas is mounted). Lets a chat tool target "whatever's selected" when the model has
    /// no other way to learn a block id (#1227 PR 2 final review, Finding 3).
    func selectedBlockId() async -> String?
    /// The block as it is on the page now, or `nil` when there is none with this id. A chat tool
    /// compares it with the element the owner selected when they sent the message, because an edit
    /// elsewhere can give the id to another block.
    func element(_ id: String) async -> SelectedElement?
    /// Whether an edit can set the attribute and lose none of the owner's code, such as
    /// `class={name}`. The block's model doesn't say, because it gives each value as text.
    func canSetAttribute(blockId: String, name: String) async -> Bool
    /// Sets an attribute of the block, as one undo step. Returns whether it landed.
    func submitAttribute(blockId: String, name: String, value: String) async -> Bool
    /// Gives the block, and no other element, one CSS declaration in the page's own stylesheet. The
    /// caller makes it one undo step: it is two edits of the page's file. Returns whether it landed.
    func submitStyle(blockId: String, property: String, value: String) async -> Bool
}

/// For an access that only rewrites text, such as a test's.
extension WYSIWYGBlockTextAccess {
    public func element(_ id: String) async -> SelectedElement? { nil }
    public func canSetAttribute(blockId: String, name: String) async -> Bool { false }
    public func submitAttribute(blockId: String, name: String, value: String) async -> Bool { false }
    public func submitStyle(blockId: String, property: String, value: String) async -> Bool { false }
}
