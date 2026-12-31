import SwiftUI
import AnglesiteCore

/// Xcode-Project-Navigator-style sidebar. Selection is bound to the model; `SiteWindow` reacts to
/// changes and either navigates the preview or opens the editor.
struct SiteNavigatorView: View {
    @Bindable var model: SiteNavigatorModel
    /// True while the live preview's `WKWebView` holds real keyboard focus elsewhere in the window
    /// (#1423, widened #1715) — while true, this view's `.onDeleteCommand` has no action AND its
    /// `.background`-attached ⌘⌫ Button is withheld, so nothing here competes with the
    /// preview's own delete/text-editing handling for the keystroke. Covers the `wysiwygCanvas`
    /// block editor's text editing AND plain focus on a link or video while the canvas is off or
    /// being replaced on a navigation (#1957) — see `PreviewModel.hasKeyboardFocus`'s doc
    /// comment for why that needs one pane-level flag rather than a canvas-only check. See
    /// `SiteWindow.previewPane(for:)`'s matching canvas-side gate and
    /// `onDeleteCommand(active:perform:)`'s doc comment (`PreviewView.swift`) for why two
    /// handlers with an action at once made AppKit's Edit ▸ Delete menu unreliable.
    var previewHasKeyboardFocus: Bool = false
    var onDeleteRequested: (NavigatorItem) -> Void
    var onDuplicateRequested: (NavigatorItem) -> Void
    var onRepurposeRequested: (NavigatorItem) -> Void
    var onPublishRequested: (NavigatorItem) -> Void
    var onUnpublishRequested: (NavigatorItem) -> Void
    @FocusState private var editingFocused: Bool
    /// True while the navigator `List` itself (or the inline-rename field inside it) holds
    /// keyboard focus. Gates BOTH hidden view-level key equivalents below — Return-to-rename
    /// (#1732) and ⌘⌫-to-delete (#1747, ANDed there with `previewHasKeyboardFocus`): a SwiftUI
    /// `.keyboardShortcut` is window-scoped, so without this gate Return/⌘⌫ pressed with focus in
    /// any other view that doesn't consume it — the Site Graph takeover's Explorer outline, the
    /// Related Pages panel, inspector controls — acted on whatever THIS list happened to have
    /// selected instead of the actually-focused view. `previewHasKeyboardFocus` above only covers
    /// the preview/canvas (#1423, #1715); this is the general, list-focus case. Xcode/Finder
    /// semantics: Return/⌘⌫ (or Delete) act on a list only while that list has focus.
    ///
    /// Also the target of the general takeover-dismissal focus restore (#1748): `SiteWindow`
    /// bumps `model.focusRequestToken` whenever `mainPaneMode` leaves a takeover (Site Graph,
    /// Cleanup, a file editor, …) for something else, and the `.onChange` below claims this same
    /// focus flag in response — reusing this gate rather than adding a second, parallel one, since
    /// both are really the same underlying need: something in the window must hold real AppKit
    /// keyboard focus, and the navigator is the reliable fallback.
    @FocusState private var listHasKeyboardFocus: Bool

    var body: some View {
        ScrollViewReader { proxy in
            list
                .onChange(of: model.revealToken) { _, _ in
                    guard let id = model.openPageID else { return }
                    // On the next turn, when the folders that open with it have their rows.
                    DispatchQueue.main.async { proxy.scrollTo(id) }
                }
        }
    }

    private var list: some View {
        List(selection: $model.selection) {
            NavigatorRows(nodes: model.nodes, expanded: $model.expandedFolders) { node in
                row(for: node)
            }
        }
        .listStyle(.sidebar)
        .accessibilityIdentifier(AXID.navigatorList)
        .focused($listHasKeyboardFocus)
        .onChange(of: model.focusRequestToken) { _, _ in listHasKeyboardFocus = true }
        // A click on a row must also give the list keyboard focus (Finder semantics) so the
        // ordinary click-then-Return-rename and click-then-⌘⌫-delete gestures both satisfy the
        // gate below. Verified on-device: once SwiftUI's focus goes nil (e.g. the focused Site
        // Graph explorer is torn down when a navigator click closes the takeover), a plain click
        // selects a row WITHOUT moving focus to the list — ↓, Return, and ⌘⌫ then go nowhere until
        // the user Tabs. `simultaneousGesture` so selection, drag-out (`.draggable`) and the
        // context menu keep working.
        //
        // Primary click only, deliberately: `TapGesture` ignores secondary clicks, which matches
        // AppKit — only a left mouse-down moves first responder; a right-click is routed to
        // `rightMouseDown`/`menu(for:)` and leaves the responder chain alone. It also keeps
        // Return/⌘⌫ honest: a right-click doesn't change `selection`, so focusing the list on one
        // would let Return/⌘⌫ act on a row other than the one the context menu targeted. The
        // menu's own Rename/Delete act on `node.id` directly and need no focus.
        //
        // No automated coverage for this wiring or the gates below: `@FocusState` only reflects
        // focus for a key window in an active app, and a hosted `swift test` process is not
        // reliably either (a synthesized `sendEvent` click doesn't even select a row there), so
        // a hosted test would flake. Re-verify by hand — see docs/testing-macos-app.md ▸
        // "Re-verifying navigator keyboard-focus gating".
        .simultaneousGesture(TapGesture().onEnded {
            if !listHasKeyboardFocus { listHasKeyboardFocus = true }
        })
        // Bare Delete key deletes the selection, matching Xcode/Mail/Notes sidebar convention
        // (#674). `deletableSelection()` is nil during inline-rename, so Delete edits the text
        // field there instead — same guard the Return-to-rename affordance above uses. This is
        // also the ONLY Commands-level wiring for content delete (#989): `.onDeleteCommand` is
        // what AppKit's standard Edit ▸ Delete menu item invokes too, so it doubles as that item's
        // handler — a separate Commands `Button("Delete")` alongside it just renders as a second,
        // indistinguishable "Delete" row. The `active:` gate (#1423) takes the action away while the
        // preview has focus — see `previewHasKeyboardFocus`'s doc comment above. The action is also
        // `nil` while the selection isn't deletable (#1714) — a folder row, the home row, nothing
        // selected, or inline-rename in progress — so AppKit validates Edit ▸ Delete as disabled,
        // rather than enabling it for whatever row this list happens to hold focus on and leaving
        // the item live as a silent no-op.
        .onDeleteCommand(
            active: !previewHasKeyboardFocus,
            perform: model.deletableSelection() == nil ? nil : {
                if let item = model.deletableSelection() {
                    onDeleteRequested(item)
                }
            })
        .overlay {
            if model.nodes.isEmpty {
                ContentUnavailableView("No content yet", systemImage: "sidebar.left")
            }
        }
        .background {
            // Return-to-rename (Finder semantics) as a view-level key equivalent. Attached only
            // while `listHasKeyboardFocus` (#1732) — see its doc comment: the shortcut is
            // window-scoped, so mounting the Button unconditionally let Return leak in from any
            // other focused view (e.g. the Site Graph explorer) and rename the navigator's
            // selection. Detaching rather than `.disabled`-ing is what frees the keystroke for
            // the focused view. A Button in a `.background` can come and go, because no other view
            // is lost with it.
            //
            // `listHasKeyboardFocus` stays true during inline rename: `.focused` on a container
            // reflects focus anywhere in its subtree, so while the rename `TextField` (a
            // descendant, focused via `$editingFocused`) is the window's first responder this
            // block stays mounted. Verified with an in-process `NSHostingView` probe of the same
            // List › DisclosureGroup › TextField nesting: first responder = the field editor, the
            // binding still true, the block never unmounted, and focus back on the list once the
            // field went away. That is why the `.disabled` below is needed at all — it is the
            // in-rename guard, not the focus gate.
            if listHasKeyboardFocus {
                Button("") {
                    if let id = model.renameableSelection() {
                        model.beginEditing(id)
                    }
                }
                .keyboardShortcut(.return, modifiers: [])
                .hidden()
                // `.hidden()` still exposes the empty-label button to VoiceOver; keep it out of
                // the accessibility tree (it's a keyboard-shortcut affordance, not a real control).
                .accessibilityHidden(true)
                // Disabled while editing: otherwise this default-button shortcut swallows Return
                // before the focused TextField's onSubmit, so commits never fire (#299 review).
                .disabled(model.editingItemID != nil)
            }
        }
        .background {
            // ⌘⌫ as a second key equivalent for the same delete action (#989) — a view-level key
            // command, not a Commands-scene item, so it doesn't add another Edit-menu row.
            // Attached only while `listHasKeyboardFocus` (#1747) AND `!previewHasKeyboardFocus`
            // (#1715/#1730) both hold. In principle a single AppKit window has one first responder,
            // so `listHasKeyboardFocus` alone already implies `!previewHasKeyboardFocus` — but the
            // two are tracked by independent mechanisms (SwiftUI `@FocusState` here vs. the
            // `PreviewFocusSentinel`'s KVO-driven geometry check in `PreviewView.swift`), so ANDing
            // both is the conservative choice for a destructive shortcut rather than trusting either
            // one alone to never momentarily disagree with AppKit truth. Without `listHasKeyboardFocus`,
            // ⌘⌫ leaked in from any focused view the preview gate doesn't cover — the Site Graph
            // takeover's Explorer outline, the Related Pages panel, inspector controls — and deleted
            // whatever the Navigator happened to have selected. Without `previewHasKeyboardFocus`,
            // ⌘⌫ typed into the live preview (e.g. mid-edit in a contentEditable title) hijacked the
            // keystroke instead of letting it edit text. Not attaching the modifier at all (rather
            // than `.disabled`, which would still claim the shortcut and no-op) is what frees the
            // keystroke for whichever view should actually receive it.
            if listHasKeyboardFocus && !previewHasKeyboardFocus {
                Button("") {
                    if let item = model.deletableSelection() {
                        onDeleteRequested(item)
                    }
                }
                .keyboardShortcut(.delete, modifiers: [.command])
                .hidden()
                .accessibilityHidden(true)
            }
        }
        .alert(
            "Rename failed",
            isPresented: Binding(
                get: { model.renameError != nil },
                set: { if !$0 { model.renameError = nil } }),
            presenting: model.renameError
        ) { _ in
            Button("OK", role: .cancel) { model.renameError = nil }
        } message: { msg in
            Text(msg)
        }
    }

    @ViewBuilder
    private func row(for node: URLTreeNode) -> some View {
        if model.editingItemID == node.id {
            TextField("Title", text: $model.draftTitle)
                .textFieldStyle(.plain)
                .accessibilityIdentifier(AXID.navigatorRenameField)
                .focused($editingFocused)
                .onSubmit { Task { await model.commitEditing() } }
                .onExitCommand { model.cancelEditing() }   // Esc
                .onChange(of: editingFocused) { _, focused in
                    // TextField.onSubmit does not fire reliably inside a sidebar List on macOS — Return is
                    // consumed by the list and only surfaces as focus loss. So commit on focus loss
                    // (Return / Tab / click-away, Finder-style). Esc cancels first via onExitCommand,
                    // which clears editingItemID, so this guard then skips the commit.
                    if !focused && model.editingItemID == node.id {
                        Task { await model.commitEditing() }
                    }
                }
                .task { editingFocused = true }
                .tag(node.id)
        } else if let url = model.fileURL(for: node.id) {
            // Draggable out to Finder/another app (#676) — only rows backed by a single source
            // file (today: page/post `.route` rows) qualify; see `fileURL(for:)`.
            rowLabel(for: node).draggable(url)
        } else {
            rowLabel(for: node)
        }
    }

    private func rowLabel(for node: URLTreeNode) -> some View {
        Label { Text(node.title) } icon: { icon(for: node) }
            .tag(node.id)
            .lineLimit(1)
            .truncationMode(.middle)
            .contextMenu {
                if model.canRename(node.id) {
                    Button("Rename") { model.beginEditing(node.id) }
                }
                if model.canDuplicate(node.id), let item = model.item(for: node.id) {
                    Button("Duplicate") { onDuplicateRequested(item) }
                }
                if model.canRepurpose(node.id), let item = model.item(for: node.id) {
                    Button("Repurpose Post…") { onRepurposeRequested(item) }
                }
                if model.canPublish(node.id), let item = model.item(for: node.id) {
                    Button("Publish Post") { onPublishRequested(item) }
                }
                if model.canUnpublish(node.id), let item = model.item(for: node.id) {
                    Button("Move to Drafts") { onUnpublishRequested(item) }
                }
                if model.canDelete(node.id), let item = model.item(for: node.id) {
                    Button("Delete", role: .destructive) { onDeleteRequested(item) }
                }
            }
    }

    /// #714 icon table: house (home) / doc.richtext (pages, entries) / folder (directory) —
    /// with a radio-waves badge composed on feed-bearing directories until the custom symbol
    /// from docs/art-briefs/2026-07-13-folder-rss-symbol.md ships.
    @ViewBuilder
    private func icon(for node: URLTreeNode) -> some View {
        switch node.kind {
        case .home:
            Image(systemName: "house")
        case .page:
            Image(systemName: "doc.richtext")
        case .directory(_, hasFeed: false):
            Image(systemName: "folder")
        case .directory(_, hasFeed: true):
            Image(systemName: "folder")
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "dot.radiowaves.up.forward")
                        // A text style, not a fixed 7pt, so the badge follows text size (#2296).
                        .font(.caption2.weight(.bold))
                        .imageScale(.small)
                        .symbolRenderingMode(.monochrome)
                        .padding(1)
                        .background(.background, in: .circle)
                        .accessibilityLabel("Has RSS feed")
                }
        }
    }
}

/// The rows of one level of the tree, with the folders in it. `OutlineGroup` draws the same, but it
/// keeps to itself which folders are open.
private struct NavigatorRows<Row: View>: View {
    let nodes: [URLTreeNode]
    @Binding var expanded: Set<String>
    @ViewBuilder let row: (URLTreeNode) -> Row

    var body: some View {
        ForEach(nodes) { node in
            if let children = node.children {
                DisclosureGroup(isExpanded: isExpanded(node.id)) {
                    NavigatorRows(nodes: children, expanded: $expanded, row: row)
                } label: {
                    row(node)
                }
            } else {
                row(node)
            }
        }
    }

    private func isExpanded(_ id: String) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(id) },
            set: { isOpen in
                if isOpen { expanded.insert(id) } else { expanded.remove(id) }
            })
    }
}
