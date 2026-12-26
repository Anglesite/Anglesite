import SwiftUI

/// The Format menu (menu-bar spec §2.6). Font items are semantic elements (strong/em/u/s/code),
/// not visual styling. The Markdown items are live against the focused Markdown editor
/// (#797/#517) via `EditorFocusRegistry` — a focused-value can't disambiguate two editors in one
/// window (main pane + inspector body), so the registry is the deliberate departure from the
/// PlannedItem→focused-value convention. Format doesn't apply to the registry's other case
/// (`.plainText`, which covers both the plain-text file editor and the Component Editor's
/// Source-mode `TextEditor`) — those stay PlannedItems here, same as before. Remaining items
/// stay PlannedItems until their editors land.
struct FormatCommands: Commands {
    private let registry = EditorFocusRegistry.shared

    private var markdownController: MarkdownEditorController? {
        if case .markdown(let box) = registry.active { return box.value }
        return nil
    }

    /// The WYSIWYG canvas's controller, when it holds registry focus (#1225 Task 10) — the
    /// Strong/Emphasis/Add Link buttons below check this alongside `markdownController` so the
    /// same shortcuts work against whichever editor currently has focus.
    private var wysiwygController: WYSIWYGCanvasController? {
        if case .wysiwygCanvas(let box) = registry.active { return box.value }
        return nil
    }

    /// Whether the text selected on the page can become `tag` (#2831).
    private func canTurn(into tag: String) -> Bool {
        guard let wysiwygController, let block = wysiwygController.selectedBlockId else { return false }
        return wysiwygController.canTurn(block, into: tag)
    }

    /// Whether the list item selected on the page can move one level in or out (#2831).
    private func canIndent(outward: Bool) -> Bool {
        guard let wysiwygController, let block = wysiwygController.selectedBlockId else { return false }
        return wysiwygController.canIndent(block, outward: outward)
    }

    private func indent(outward: Bool) {
        guard let wysiwygController, let block = wysiwygController.selectedBlockId else { return }
        wysiwygController.indentBlock(block, outward: outward)
    }

    var body: some Commands {
        CommandMenu("Format") {
            Menu("Font") {
                Button("Strong") {
                    if let wysiwygController {
                        wysiwygController.applyFormat("strong")
                    } else {
                        markdownController?.perform(.bold)
                    }
                }
                .keyboardShortcut("b")
                .disabled(markdownController == nil && wysiwygController == nil)
                Button("Emphasis") {
                    if let wysiwygController {
                        wysiwygController.applyFormat("em")
                    } else {
                        markdownController?.perform(.italic)
                    }
                }
                .keyboardShortcut("i")
                .disabled(markdownController == nil && wysiwygController == nil)
                PlannedItem("Underline", shortcut: "u")
                Button("Strikethrough") { markdownController?.perform(.strikethrough) }
                    .disabled(markdownController == nil)
                Button("Code") {
                    if let wysiwygController {
                        wysiwygController.applyFormat("code")
                    } else {
                        markdownController?.perform(.inlineCode)
                    }
                }
                .disabled(markdownController == nil && wysiwygController == nil)
            }

            Menu("Turn Into") {
                ForEach(WYSIWYGSlashMenuItems.turnIntoItems, id: \.id) { choice in
                    Button(choice.title) {
                        if let wysiwygController, let block = wysiwygController.selectedBlockId {
                            wysiwygController.turnBlock(block, into: choice.id)
                        } else {
                            markdownController?.turnSelection?(choice.id)
                        }
                    }
                    .disabled(markdownController == nil && !canTurn(into: choice.id))
                }
            }

            Menu("Heading") {
                ForEach(1...6, id: \.self) { level in
                    Button("Heading \(level)") {
                        if let wysiwygController, let block = wysiwygController.selectedBlockId {
                            wysiwygController.turnBlock(block, into: "h\(level)")
                        } else {
                            markdownController?.perform(.heading(level))
                        }
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(level)")), modifiers: [.command, .option])
                    .disabled(markdownController == nil && !canTurn(into: "h\(level)"))
                }
            }

            Menu("Text") {
                PlannedItem("Align Left", shortcut: "{")
                PlannedItem("Align Center", shortcut: "|")
                PlannedItem("Align Right", shortcut: "}")
                PlannedItem("Justify")
                PlannedItem("Auto-Align Table Cell")

                Divider()

                // List items on a page (#2831), as with Tab and Shift-Tab.
                Button("Increase Indent Level") { indent(outward: false) }
                    .keyboardShortcut("]")
                    .disabled(!canIndent(outward: false))
                Button("Decrease Indent Level") { indent(outward: true) }
                    .keyboardShortcut("[")
                    .disabled(!canIndent(outward: true))

                Divider()

                PlannedItem("Reverse Text Direction")
            }

            PlannedItem("Table")
            PlannedItem("Image")

            Divider()

            PlannedItem("Copy Style", shortcut: "c", modifiers: [.command, .option])
            PlannedItem("Paste Style", shortcut: "v", modifiers: [.command, .option])
            PlannedItem("Copy Animation")
            PlannedItem("Paste Animation")

            Divider()

            Button("Add Link…") {
                if let wysiwygController {
                    wysiwygController.presentLinkEditor()
                } else {
                    markdownController?.perform(.link)
                }
            }
            .keyboardShortcut("k")
            .disabled(markdownController == nil && wysiwygController == nil)
            // Canvas only: the Markdown editor's links are plain `[text](url)` source to delete.
            Button("Remove Link") { wysiwygController?.removeLink() }
                .disabled(wysiwygController == nil)
        }
    }
}
