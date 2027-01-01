import SwiftUI
import AppKit
import AnglesiteBridgeCore
import AnglesiteCore

/// Edit ▸ Paste and Match Style for the WYSIWYG canvas (#1588 Task 15, design doc §8.4). Follows
/// `FormatCommands`'s `EditorFocusRegistry`-based dispatch (plain `let`, not `@FocusedValue` or
/// `@ObservedObject` — `EditorFocusRegistry` is `@MainActor @Observable` via the Observation
/// framework, not Combine's `ObservableObject`, so `@ObservedObject` wouldn't even compile against
/// it) since both need the same "which editor currently owns keyboard focus" answer.
///
/// The plain ⌘V "Paste" (not Match Style) is deliberately **not** added here — the standard system
/// Edit ▸ Paste item already exists and routes into the page, where the engine's `PasteHandler` makes
/// blocks of it (#2831); this only adds the new ⇧⌥⌘V command, which has no system
/// default to conflict with. This is genuinely "paste onto the canvas, inserting new blocks," not
/// paste-into-an-actively-edited-text-run.
///
/// ⌘C "Copy" is deliberately **not** here either (#1588 Task 16, reviewed): unlike ⇧⌥⌘V, plain ⌘C
/// collides with the standard system Edit ▸ Copy item AppKit already ships, the same problem
/// `NavigatorSelectionActions`'s doc comment (`FocusedSite.swift`) and `onDeleteCommand(active:)`
/// (`PreviewView.swift`) already solved for Delete under #989/#1423 — two coexisting handlers for
/// the same system menu item make AppKit's menu-bridging non-deterministic. `copySelectedBlock()`
/// (`WYSIWYGCanvasController.swift`) is instead wired via `.onCopyCommand(active:perform:)` on
/// `previewPane(for:)` (`SiteWindow.swift`), gated on `hasKeyboardFocus` exactly like the canvas's
/// `.onDeleteCommand` — not a second `Commands`-level button here.
struct WYSIWYGPasteCommands: Commands {
    private let registry = EditorFocusRegistry.shared

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Button("Paste and Match Style") {
                pasteMatchingStyle()
            }
            .keyboardShortcut("v", modifiers: [.command, .option, .shift])
            .disabled(wysiwygController == nil)
        }
    }

    private var wysiwygController: WYSIWYGCanvasController? {
        if case .wysiwygCanvas(let box) = registry.active { return box.value }
        return nil
    }

    private func pasteMatchingStyle() {
        guard let controller = wysiwygController else { return }
        let pasteboard = NSPasteboard.general
        // With the caret in a text, it goes there (#2831). Else it goes at the end of the page.
        if controller.isEditingText, let text = pasteboard.string(forType: .string) {
            controller.pasteText(text)
            return
        }
        let attributed: NSAttributedString?
        if let rtfData = pasteboard.data(forType: .rtf) {
            attributed = try? NSAttributedString(data: rtfData, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        } else if let htmlData = pasteboard.data(forType: .html) {
            attributed = try? NSAttributedString(data: htmlData, options: [.documentType: NSAttributedString.DocumentType.html], documentAttributes: nil)
        } else if let plain = pasteboard.string(forType: .string) {
            attributed = NSAttributedString(string: plain)
        } else {
            attributed = nil
        }
        guard let attributed else { return }
        let paragraphs = WYSIWYGRichTextPasteMapper.map(attributed, plainTextOnly: true)
        Task {
            for runs in paragraphs where !runs.isEmpty {
                let newId = UUID().uuidString
                let content = BlockNodeContent(kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0], richText: runs)
                await controller.submit(.insertBlock(parentId: rootParentID, slot: "main", index: controller.model.rootIds.count, newId: newId, block: content))
            }
        }
    }
}
