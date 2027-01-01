import AnglesiteBridgeCore
import SwiftUI

/// Edit-menu skeleton items (menu-bar spec §2.3): selection walkers and annotations after
/// the pasteboard block, Find ▸ in the text-editing block. The Find items dispatch through
/// `EditorFocusRegistry` (#797/#517) to whichever editor surface currently has focus — Markdown,
/// or plain text (which also covers the Component Editor's Source-mode `TextEditor`, #517
/// follow-up) — and Search Site… against the focused window's toolbar search field (#520); the
/// rest are editor/subsystem-gated PlannedItems. NavigatorEditCommands owns the live
/// Delete/Duplicate next to them. The WYSIWYG canvas (`.wysiwygCanvas`) now has its own native
/// find UI too (#1588 Task 19: `WYSIWYGFindBar` over `WKWebView.find`), without a replace.
struct EditMenuSkeletonCommands: Commands {
    private let registry = EditorFocusRegistry.shared
    @FocusedValue(\.siteSearchActions) private var searchActions

    private var wysiwygCanvas: WYSIWYGCanvasController? {
        if case .wysiwygCanvas(let box) = registry.active { return box.value }
        return nil
    }

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            PlannedItem("Deselect All", shortcut: "a", modifiers: [.command, .shift])
            // ⌥⌘↑ is Edit ▸ Move Up (#2293).
            Button("Select Parent") { wysiwygCanvas?.selectParent() }
                .keyboardShortcut(.upArrow, modifiers: [.command, .control])
                .disabled(wysiwygCanvas?.selectedBlockId == nil)

            // Where Apple's own apps have Writing Tools.
            Menu("Rewrite") {
                ForEach(WYSIWYGTextBarView.rewrites, id: \.action) { rewrite in
                    Button(rewrite.title) { wysiwygCanvas?.rewrite(rewrite.action) }
                        .disabled(wysiwygCanvas?.rewriteStage != .ready)
                }

                Divider()

                Button("Accept Suggestion") { wysiwygCanvas?.rewrite(.accept) }
                    .keyboardShortcut(.return)
                    .disabled(wysiwygCanvas?.rewriteStage != .suggested)
                Button("Discard Suggestion") { wysiwygCanvas?.rewrite(.discard) }
                    .disabled(wysiwygCanvas?.rewriteStage != .suggested)
            }

            Divider()

            // Clears draft annotations in the current page (spec §4.4).
            PlannedItem("Remove Highlights and Comments")
        }

        CommandGroup(before: .textEditing) {
            Menu("Find") {
                Button("Find…") { performFind() }
                    .keyboardShortcut("f")
                    .disabled(!supportsFind)
                Button("Find Next") { performFindNext() }
                    .keyboardShortcut("g")
                    .disabled(!supportsNextPrevious)
                Button("Find Previous") { performFindPrevious() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                    .disabled(!supportsNextPrevious)
                Button("Find & Replace…") { performFindReplace() }
                    .keyboardShortcut("f", modifiers: [.command, .option])
                    .disabled(!supportsReplace)
                PlannedItem("Use Selection for Find", shortcut: "e")

                Divider()

                // ⇧⌘F, not one of the standard find keys: ⌘F/⌘G/⇧⌘G/⌥⌘F all belong to the
                // in-editor find UI above (#797/#517). ⇧⌘F is Xcode's Find-in-Project key, and
                // this is the same relationship — document find vs. whole-project find.
                Button("Search Site…") { searchActions?.focusSearchField() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(searchActions == nil)
            }
        }
    }

    /// `Find Next`/`Find Previous` need imperative navigation, which `.plainText` doesn't have:
    /// its `.findNavigator` (covering both the plain-text file
    /// editor and the Component Editor's Source-mode `TextEditor`, #517) exposes no such hook;
    /// once shown, its own UI (arrow buttons, ⌘G inside its field) drives navigation outside this
    /// menu's control.
    private var supportsNextPrevious: Bool {
        switch registry.active {
        case .markdown, .wysiwygCanvas: true
        case .plainText, nil: false
        }
    }

    private var supportsReplace: Bool {
        if case .markdown = registry.active { true } else { false }
    }

    /// Whether the currently-focused editor has any Find UI at all — `.wysiwygCanvas` now does too
    /// (#1588 Task 19: `WYSIWYGFindBar` over `WKWebView.find`), alongside `.markdown`/`.plainText`.
    private var supportsFind: Bool {
        switch registry.active {
        case .markdown, .plainText, .wysiwygCanvas: true
        case nil: false
        }
    }

    private func performFind() {
        switch registry.active {
        case .markdown(let box): box.value?.showFind()
        case .plainText(let isPresented): isPresented.wrappedValue = true
        case .wysiwygCanvas(let box): box.value?.isFindBarPresented = true
        case nil: break
        }
    }

    private func performFindNext() {
        switch registry.active {
        case .markdown(let box): box.value?.findNext()
        case .wysiwygCanvas(let box): box.value?.find()
        case .plainText, nil: break
        }
    }

    private func performFindPrevious() {
        switch registry.active {
        case .markdown(let box): box.value?.findPrevious()
        case .wysiwygCanvas(let box): box.value?.find(backwards: true)
        case .plainText, nil: break
        }
    }

    private func performFindReplace() {
        switch registry.active {
        case .markdown(let box): box.value?.showFind(withReplace: true)
        case .plainText, .wysiwygCanvas, nil: break
        }
    }
}
