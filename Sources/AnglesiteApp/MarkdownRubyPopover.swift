import AnglesiteBridgeCore
import AnglesiteCore
import AppKit
import SwiftUI

/// Format ▸ Phrase ▸ Ruby Annotation… in the Markdown editor: the window of the page editor, over the
/// selected text of a post. The rules for the text are in `MarkdownRuby`.
@MainActor
final class MarkdownRubyPopover: NSObject, NSPopoverDelegate {
    private var popover: NSPopover?
    private weak var textView: NSTextView?
    /// Set when it closes from its own buttons or keys. After a click elsewhere, the keyboard belongs there.
    private var closedFromPopover = false

    /// Beeps where no reading can go, such as with no text selected.
    func present(in textView: NSTextView, isWholeFile: Bool) {
        guard popover == nil else { return }
        guard textView.isEditable, !textView.hasMarkedText(), let window = textView.window,
              let text = textView.textStorage?.mutableString,
              let ruby = MarkdownRuby(in: text, selection: textView.selectedRange(), isWholeFile: isWholeFile)
        else {
            NSSound.beep()
            return
        }
        let written = text.substring(with: ruby.range)
        textView.setSelectedRange(ruby.range)
        textView.scrollRangeToVisible(ruby.range)

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.contentViewController = NSHostingController(rootView: WYSIWYGRubyPopoverView(
            context: .init(ruby),
            onCommit: { [weak self, weak textView] value in
                if let textView, !Self.apply(value, to: ruby, written: written, in: textView) { NSSound.beep() }
                self?.close()
            },
            onCancel: { [weak self] in self?.close() }))
        popover.delegate = self
        self.popover = popover
        self.textView = textView
        closedFromPopover = false
        let onScreen = textView.firstRect(forCharacterRange: ruby.range, actualRange: nil)
        // Below the text, so that it stays visible.
        popover.show(
            relativeTo: textView.convert(window.convertFromScreen(onScreen), from: nil), of: textView,
            preferredEdge: textView.isFlipped ? .maxY : .minY)
    }

    /// Changes the text as one Undo step. Returns `false`, and changes nothing, when the text isn't
    /// `written` any more.
    static func apply(_ value: WYSIWYGValueEdit.Value?, to ruby: MarkdownRuby, written: String, in textView: NSTextView) -> Bool {
        let readings: [RubyReading]? = switch value {
        case .text(let reading): [RubyReading(text: ruby.text, value: reading)]
        case .readings(let readings): readings
        case nil: nil
        }
        guard let text = textView.textStorage?.mutableString, NSMaxRange(ruby.range) <= text.length,
              text.substring(with: ruby.range) == written else { return false }
        // With no reading to put on and none to take off, there is no change.
        guard let edit = ruby.edit(readings) else { return readings == nil }
        MarkdownSlashMenu.apply(edit, in: textView)
        return true
    }

    private func close() {
        closedFromPopover = true
        popover?.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        if closedFromPopover { textView?.window?.makeFirstResponder(textView) }
        popover = nil
        textView = nil
    }
}

private extension WYSIWYGValueEdit.Context {
    init(_ ruby: MarkdownRuby) {
        self.init(
            value: ruby.readings.isEmpty ? nil : ruby.readings.map(\.value).joined(), text: ruby.text,
            rect: .init(x: 0, y: 0, width: 0, height: 0), // the text view has the place
            readings: ruby.readings.count > 1 ? ruby.readings : [], characters: ruby.characters)
    }
}
