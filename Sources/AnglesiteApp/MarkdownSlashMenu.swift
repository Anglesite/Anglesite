import AnglesiteCore
import AppKit

/// The `/` menu in the Markdown editor (#2831), with the same list and the same keys as on a page: the
/// arrow keys move in it, Return or Tab chooses, and Escape closes it and leaves the text as it is.
///
/// The editor's text view belongs to the Markdown engine, so this only watches the text view that has
/// the keyboard, and changes its text as typing does. The rules for the text are in
/// `MarkdownSlashCommand`.
@MainActor
final class MarkdownSlashMenu: NSObject {
    private struct State {
        var command: MarkdownSlashCommand
        var items: [WYSIWYGSlashMenuItem]
        var selected = 0
    }

    /// Whether the text is a file with its frontmatter, and not only the body of one.
    var isWholeFile = true
    /// Whether the format of the file keeps HTML tags, which an equation needs.
    var allowsHTML = true
    private var isAskingForEquation = false
    private let allItems: [WYSIWYGSlashMenuItem]
    private let list = SlashMenuList()
    private weak var textView: NSTextView?
    private var state: State?
    /// Where the `/` is that Escape was pressed on: the menu stays closed there.
    private var dismissedAt: Int?
    private var keyMonitor: Any?
    /// Gets what the text at the caret is, for the Format menu.
    var onTextType: ((String?) -> Void)?
    private var typeCheck: Task<Void, Never>?

    init(items: [WYSIWYGSlashMenuItem] = WYSIWYGSlashMenuItems.textItems) {
        allItems = items
        super.init()
        list.onChoose = { [weak self] id in self?.choose(id) }
    }

    var isOpen: Bool { state != nil }
    var selectedID: String? { state.map { $0.items[$0.selected].id } }

    /// Watches the text view that has the keyboard now, or none.
    func attach(to newTextView: NSTextView?) {
        guard newTextView !== textView else { return }
        close()
        dismissedAt = nil
        let center = NotificationCenter.default
        center.removeObserver(self)
        textView = newTextView
        typeCheck?.cancel()
        guard let newTextView else { return }
        checkTextType()
        center.addObserver(self, selector: #selector(textDidChange), name: NSText.didChangeNotification, object: newTextView)
        center.addObserver(
            self, selector: #selector(placeDidChange), name: NSTextView.didChangeSelectionNotification, object: newTextView)
        // The editor scrolls, or the form around it does.
        center.addObserver(self, selector: #selector(viewDidScroll), name: NSView.boundsDidChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(placeDidChange), name: NSView.frameDidChangeNotification, object: newTextView)
    }

    func close() {
        guard state != nil else { return }
        state = nil
        list.close()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    // MARK: - What changes it

    @objc private func textDidChange() {
        update()
        checkTextType()
    }

    /// The menu goes with the caret's `/`, or closes. It doesn't open for a caret that only moves there.
    @objc private func placeDidChange() {
        if isOpen { update() }
        checkTextType()
    }

    /// A moment later, because it reads all of the text before the caret, and typing must stay fast.
    private func checkTextType() {
        guard onTextType != nil else { return }
        typeCheck?.cancel()
        typeCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            onTextType?(textType)
        }
    }

    /// What the text at the caret is, such as `h2` or `ul`.
    var textType: String? {
        guard let textView, let text = textView.textStorage?.mutableString else { return nil }
        return MarkdownSlashCommand.textType(at: textView.selectedRange().location, in: text, isWholeFile: isWholeFile)
    }

    @objc private func viewDidScroll(_ notification: Notification) {
        guard isOpen, let clip = notification.object as? NSView, textView?.isDescendant(of: clip) == true else { return }
        update()
    }

    private func update() {
        guard let textView, let command = command(in: textView) else {
            dismissedAt = nil
            close()
            return
        }
        if command.range.location != dismissedAt { dismissedAt = nil }
        let items = dismissedAt == nil
            ? allItems.filter { allowsHTML || $0.id != WYSIWYGSlashMenuItems.equationID }.matching(command.query) : []
        guard !items.isEmpty else {
            close()
            return
        }
        if state?.command != command { state = State(command: command, items: items) }
        watchKeys()
        show()
    }

    private func command(in textView: NSTextView) -> MarkdownSlashCommand? {
        let selection = textView.selectedRange()
        // The storage's own string: `NSTextView.string` copies all of the text at each key.
        guard textView.isEditable, selection.length == 0, !textView.hasMarkedText(),
              let text = textView.textStorage?.mutableString else { return nil }
        return MarkdownSlashCommand(in: text, caret: selection.location, isWholeFile: isWholeFile)
    }

    private func show() {
        guard let state, let textView, let window = textView.window else { return }
        let onScreen = textView.firstRect(
            forCharacterRange: NSRange(location: state.command.range.location, length: 1), actualRange: nil)
        let slash = textView.convert(window.convertFromScreen(onScreen), from: nil)
        list.show(state.items, selectedID: state.items[state.selected].id) { panel, size in
            // Scrolled out of view, the panel hides, but the menu stays open and comes back.
            if textView.visibleRect.intersects(slash) {
                panel.show(size: size, .below, slash, in: textView)
            } else {
                panel.hide()
            }
        }
    }

    // MARK: - Keys

    /// The text view would move the caret and add a line, so the menu gets its keys first, and only
    /// while it is open.
    private func watchKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.takes(event) == true ? nil : event
        }
    }

    private func takes(_ event: NSEvent) -> Bool {
        guard let textView, event.window === textView.window, textView.window?.firstResponder === textView,
              !textView.hasMarkedText(), event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
        else { return false }
        return press(keyCode: event.keyCode)
    }

    /// Returns `true` for a key that is the menu's.
    func press(keyCode: UInt16) -> Bool {
        guard let state else { return false }
        switch keyCode {
        case 125, 126: // down, up
            let step = keyCode == 125 ? 1 : -1
            self.state?.selected = (state.selected + step + state.items.count) % state.items.count
            show()
        case 36, 76, 48: // Return, Enter, Tab
            choose(state.items[state.selected].id)
        case 53: // Escape
            dismissedAt = state.command.range.location
            close()
        default:
            return false
        }
        return true
    }

    // MARK: - The choice

    func choose(_ id: String) {
        if id == WYSIWYGSlashMenuItems.equationID, let command = state?.command {
            // The equation takes the place of what was typed.
            textView?.setSelectedRange(command.range)
            return editEquation(inPlaceOfCommand: true)
        }
        guard let textView, let command = state?.command, let text = textView.textStorage?.mutableString,
              let edit = command.edit(choosing: id, in: text) else { return }
        close()
        Self.apply(edit, in: textView)
    }

    /// The text types of the Format menu: the lines of the selection become the block `id`, or
    /// paragraphs if they all are that list or quote already.
    func turnSelection(into id: String) {
        guard let textView, textView.isEditable, let text = textView.textStorage?.mutableString else { return }
        let selection = textView.selectedRange()
        guard let edit = MarkdownSlashCommand.turn(selection, into: id, in: text, isWholeFile: isWholeFile) else {
            NSSound.beep() // code, or the frontmatter
            return
        }
        close()
        // A paragraph that stays one is no change, and no Undo step.
        guard text.substring(with: edit.range) != edit.replacement else { return }
        Self.apply(edit, in: textView)
        if selection.length > 0 {
            textView.setSelectedRange(NSRange(location: edit.range.location, length: edit.replacement.utf16.count))
        }
    }

    /// Insert menu: the new block `id` at the caret, by the rules of `MarkdownSlashCommand.insert`.
    func insert(_ id: String) {
        guard let textView, textView.isEditable, let text = textView.textStorage?.mutableString else { return }
        guard let edit = MarkdownSlashCommand.insert(
            id, at: NSMaxRange(textView.selectedRange()), in: text, isWholeFile: isWholeFile)
        else {
            NSSound.beep() // code, or the frontmatter
            return
        }
        close()
        Self.apply(edit, in: textView)
    }

    static func apply(_ edit: MarkdownSlashCommand.Edit, in textView: NSTextView) {
        replace(edit.range, with: edit.replacement, thenSelect: NSRange(location: edit.caret, length: 0), in: textView)
    }

    static func replace(_ range: NSRange, with replacement: String, thenSelect selection: NSRange, in textView: NSTextView) {
        // One Undo step of its own, that gives back what was typed.
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(in: range, replacementString: replacement) else { return }
        textView.textStorage?.replaceCharacters(in: range, with: replacement)
        textView.didChangeText()
        textView.breakUndoCoalescing()
        textView.setSelectedRange(selection)
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    // MARK: - Equations

    /// Opens the Equation sheet for the formula at the caret, or for a new one. Beeps where none can go, such
    /// as in code.
    /// - Parameter inPlaceOfCommand: Whether the selection is a `/` command, which goes also after Cancel.
    func editEquation(inPlaceOfCommand: Bool = false) {
        guard let textView, let window = textView.window, !isAskingForEquation else { return }
        close()
        guard let formula = formula(in: textView) else { return NSSound.beep() }
        textView.setSelectedRange(formula.range)
        textView.scrollRangeToVisible(formula.range)
        isAskingForEquation = true
        Task {
            let new = await EquationSheetPresenter.ask(formula.source, isBlock: formula.isAlone, over: window)
            isAskingForEquation = false
            window.makeFirstResponder(textView)
            if let new {
                if !putEquation(new, inPlaceOf: formula, in: textView) { NSSound.beep() }
            } else if inPlaceOfCommand, self.formula(in: textView) == formula {
                Self.replace(formula.range, with: "", thenSelect: NSRange(location: formula.range.location, length: 0), in: textView)
            }
        }
    }

    private func formula(in textView: NSTextView) -> MarkdownFormula? {
        guard textView.isEditable, !textView.hasMarkedText(), let text = textView.textStorage?.mutableString else { return nil }
        return MarkdownFormula(in: text, selection: textView.selectedRange(), isWholeFile: isWholeFile)
    }

    /// Returns `false`, and changes nothing, when the text has another formula at the selection now, such as
    /// after another app saved the file.
    func putEquation(_ mathML: String, inPlaceOf old: MarkdownFormula, in textView: NSTextView) -> Bool {
        guard let formula = formula(in: textView), formula.source == old.source else { return false }
        Self.apply(formula.edit(mathML), in: textView)
        return true
    }

    // MARK: - Style

    /// Format ▸ Font ▸ Copy Style. Beeps in code, in a table and in the frontmatter.
    func copyStyle(to clipboard: TextStyleClipboard = .shared) {
        guard let textView, let text = textView.textStorage?.mutableString,
              let formats = MarkdownTextStyle.formats(at: textView.selectedRange(), in: text, isWholeFile: isWholeFile)
        else { return NSSound.beep() }
        clipboard.style = CopiedTextStyle(formats: formats.sorted())
    }

    /// Format ▸ Font ▸ Paste Style: the formats of `style` that Markdown has. Beeps where they can't be
    /// written, and where the text has them already.
    func pasteStyle(_ style: CopiedTextStyle) {
        guard let textView, textView.isEditable, let text = textView.textStorage?.mutableString,
              let edit = MarkdownTextStyle.apply(
                Set(style.formats), to: textView.selectedRange(), in: text, isWholeFile: isWholeFile)
        else { return NSSound.beep() }
        close()
        Self.replace(edit.range, with: edit.replacement, thenSelect: edit.selection, in: textView)
    }
}
