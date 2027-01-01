import AnglesiteBridgeCore
import SwiftUI

/// The Format menu (menu-bar spec §2.6): the order and the shortcuts of Apple's own text apps, with the
/// names of the HTML elements. The items act on the editor that has the keyboard, the page or a post,
/// via `EditorFocusRegistry` — a focused-value can't disambiguate two editors in one window (main pane +
/// inspector body), so the registry is the deliberate departure from the PlannedItem→focused-value
/// convention. Format doesn't apply to the registry's other case (`.plainText`, which covers both the
/// plain-text file editor and the Component Editor's Source-mode `TextEditor`). An item is gray where
/// that editor can't do it, and a check mark shows what the selected text is now.
struct FormatCommands: Commands {
    private let registry = EditorFocusRegistry.shared

    private var markdownController: MarkdownEditorController? {
        if case .markdown(let box) = registry.active { return box.value }
        return nil
    }

    /// The WYSIWYG canvas's controller, when it holds registry focus (#1225 Task 10) — the items below
    /// check this alongside `markdownController` so the same shortcuts work against whichever editor
    /// currently has focus.
    private var wysiwygController: WYSIWYGCanvasController? {
        if case .wysiwygCanvas(let box) = registry.active { return box.value }
        return nil
    }

    // MARK: - Text types

    /// What the selected text is now, such as `h2` or `ul`.
    private var currentType: String? {
        if let wysiwygController { return wysiwygController.selectedBlockId.flatMap(wysiwygController.textType(of:)) }
        return markdownController?.textType
    }

    private func canChoose(_ tag: String) -> Bool {
        if let wysiwygController {
            guard let block = wysiwygController.selectedBlockId else { return false }
            return wysiwygController.canTurn(block, into: tag)
        }
        // Lines of code stay code: Markdown has no mark that would take them out of it.
        guard let markdownController, markdownController.textType != "pre" || tag == "pre" else { return false }
        return tag.hasPrefix("h") || WYSIWYGSlashMenuItems.textItems.contains { $0.id == tag }
    }

    private func choose(_ tag: String) {
        if let wysiwygController {
            guard let block = wysiwygController.selectedBlockId else { return }
            wysiwygController.turnBlock(block, into: tag)
        } else if let markdownController {
            if tag.hasPrefix("h"), let level = Int(tag.dropFirst()) {
                markdownController.perform(.heading(level))
            } else {
                markdownController.turnSelection?(tag)
            }
        }
    }

    /// One text type, such as Blockquote, with a check mark when the selected text is that.
    private func textType(_ tag: String, _ shortcut: KeyEquivalent? = nil, modifiers: EventModifiers = .command) -> some View {
        Toggle(WYSIWYGSlashMenuItems.title(of: tag), isOn: Binding(get: { currentType == tag }, set: { _ in choose(tag) }))
            .keyboardShortcut(shortcut.map { KeyboardShortcut($0, modifiers: modifiers) })
            .disabled(!canChoose(tag))
    }

    // MARK: - Formats

    /// One format of the selected text. `command` is the page editor's name for it, and `markdown` the
    /// Markdown editor's. `nil` where that editor doesn't have it.
    private func format(
        _ title: LocalizedStringKey, _ shortcut: KeyEquivalent? = nil, modifiers: EventModifiers = .command,
        page command: WYSIWYGTextBar.Format?, markdown: MarkdownEditorController.FormatCommand? = nil
    ) -> some View {
        Toggle(title, isOn: Binding(
            get: { command.map { wysiwygController?.selectionFormats.contains($0) ?? false } ?? false },
            set: { _ in
                if let wysiwygController {
                    if let command { wysiwygController.applyFormat(command.rawValue) }
                } else if let markdown {
                    markdownController?.perform(markdown)
                }
            }))
            .keyboardShortcut(shortcut.map { KeyboardShortcut($0, modifiers: modifiers) })
            .disabled(wysiwygController == nil ? markdownController == nil || markdown == nil : command == nil)
    }

    /// A format with a value, such as a date, that a small window over the text asks for. `markdown` opens
    /// it in a post, and is `nil` where that has no place for the value.
    private func valueFormat(
        _ title: LocalizedStringKey, _ kind: WYSIWYGValueEdit.Kind, _ format: WYSIWYGTextBar.Format, markdown: (() -> Void)? = nil
    ) -> some View {
        Toggle(title, isOn: Binding(
            get: { wysiwygController?.selectionFormats.contains(format) ?? false },
            set: { _ in
                if let wysiwygController { wysiwygController.presentValueEditor(kind) } else { markdown?() }
            }))
            .disabled(wysiwygController == nil && markdown == nil)
    }

    // MARK: - Style

    private var canStyle: Bool {
        if let wysiwygController { return wysiwygController.canStyleSelection }
        return markdownController?.textType.map { $0 != "pre" } ?? false
    }

    private func copyStyle() {
        if let wysiwygController { wysiwygController.copyStyle() } else { markdownController?.copyStyle?() }
    }

    private func pasteStyle() {
        guard let style = TextStyleClipboard.shared.style else { return }
        if let wysiwygController { wysiwygController.pasteStyle(style) } else { markdownController?.pasteStyle?(style) }
    }

    // MARK: - Alignment and direction

    /// Gray in a post: Markdown has no mark for the alignment or the direction of a text.
    private func alignment(
        _ title: LocalizedStringKey, _ alignment: WYSIWYGTextLayout.Alignment, _ shortcut: KeyEquivalent? = nil
    ) -> some View {
        Toggle(title, isOn: Binding(
            get: { wysiwygController?.textLayout?.alignment == alignment }, set: { _ in wysiwygController?.align(alignment) }))
            .keyboardShortcut(shortcut.map { KeyboardShortcut($0) })
            .disabled(wysiwygController?.textLayout == nil)
    }

    private func direction(_ title: LocalizedStringKey, _ direction: WYSIWYGTextLayout.Direction) -> some View {
        Toggle(title, isOn: Binding(
            get: { wysiwygController?.textLayout?.direction == direction }, set: { _ in wysiwygController?.setDirection(direction) }))
            .disabled(wysiwygController?.textLayout == nil)
    }

    // MARK: - List levels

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
                format("Strong", "b", page: .strong, markdown: .bold)
                format("Emphasis", "i", page: .em, markdown: .italic)
                format("Underline", "u", page: .u)
                format("Strikethrough", page: .s, markdown: .strikethrough)

                Divider()

                format("Superscript", "+", modifiers: [.command, .control], page: .sup)
                format("Subscript", "-", modifiers: [.command, .control], page: .sub)
                format("Small", page: .small)
                format("Marked Text", "h", modifiers: [.command, .shift], page: .mark)

                Divider()

                Button("Copy Style", action: copyStyle)
                    .keyboardShortcut("c", modifiers: [.command, .option])
                    .disabled(!canStyle)
                Button("Paste Style", action: pasteStyle)
                    .keyboardShortcut("v", modifiers: [.command, .option])
                    .disabled(!canStyle || TextStyleClipboard.shared.style == nil)
            }

            Menu("Phrase") {
                format("Code", page: .code, markdown: .inlineCode)
                format("Keyboard Input", page: .kbd)
                format("Sample Output", page: .samp)
                format("Variable", page: .var)

                Divider()

                format("Citation", page: .cite)
                format("Inline Quotation", page: .q)
                format("Definition", page: .dfn)
                format("Abbreviation", page: .abbr)

                Divider()

                format("Inserted Text", page: .ins)
                format("Deleted Text", page: .del)

                Divider()

                // They look the same as Strong and Emphasis, so each says what it is for.
                format("Keywords", page: .b)
                    .help("Words to notice, such as product names, that aren’t more important than the rest. It looks the same as Strong, which says that the words are important.")
                format("Alternate Voice", page: .i)
                    .help("Words of another kind, such as a term, a thought or another language. It looks the same as Emphasis, which changes how you say the sentence.")

                Divider()

                valueFormat("Date or Time…", .time, .time)
                valueFormat("Ruby Annotation…", .ruby, .ruby, markdown: markdownController?.presentRuby)
            }

            Menu("Text") {
                alignment("Align Left", .left, "{")
                alignment("Align Center", .center, "|")
                alignment("Justify", .justify)
                alignment("Align Right", .right, "}")

                Divider()

                Menu("Writing Direction") {
                    direction("Left to Right", .leftToRight)
                    direction("Right to Left", .rightToLeft)

                    Divider()

                    format("Isolate from the Text Around It", page: .bdi)
                        .help("For a name that can be in Arabic or Hebrew, so that it doesn’t change the order of the words and numbers beside it.")
                    format("Force Left to Right", page: .bdoLeftToRight)
                    format("Force Right to Left", page: .bdoRightToLeft)
                }
            }

            Divider()

            textType("p", "b", modifiers: [.command, .shift])
            Menu("Heading") {
                ForEach(1...6, id: \.self) { level in
                    textType("h\(level)", KeyEquivalent(Character("\(level)")), modifiers: [.command, .option])
                }
            }
            textType("blockquote", "'")
            textType("pre", "m", modifiers: [.command, .shift])
            textType("address")

            Divider()

            textType("ul", "7", modifiers: [.command, .shift])
            textType("ol", "9", modifiers: [.command, .shift])
            textType("dl")
            // List items on a page (#2831), as with Tab and Shift-Tab.
            Button("Increase List Level") { indent(outward: false) }
                .keyboardShortcut("]")
                .disabled(!canIndent(outward: false))
            Button("Decrease List Level") { indent(outward: true) }
                .keyboardShortcut("[")
                .disabled(!canIndent(outward: true))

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
