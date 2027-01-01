import AnglesiteCore
import AppKit
import SwiftUI
import WebKit

/// The formula in the Equation sheet, with its caret. WebKit draws it, as it does on the page. The keys and
/// the clicks go to the model (`MathEditor`), which has all the rules.
struct EquationCanvas: NSViewRepresentable {
    let model: EquationSheetModel

    func makeNSView(context: Context) -> EquationCanvasView {
        EquationCanvasView(model: model)
    }

    func updateNSView(_ view: EquationCanvasView, context: Context) {
        view.draw(model.editor)
    }
}

/// Takes the keyboard and the pointer for the web view in it, which only draws.
final class EquationCanvasView: NSView, @preconcurrency NSTextInputClient, WKNavigationDelegate {
    private let model: EquationSheetModel
    private let webView: WKWebView
    /// What the page shows. `nil` until it can show something.
    private var drawn: MathEditor?
    private var isLoaded = false {
        didSet { if !oldValue { window?.makeFirstResponder(self) } } // typing can start at once
    }
    /// What an input method has not decided yet, such as an accent that waits for its letter.
    private var markedText = ""

    /// The policy lets nothing in a formula load or run. What this view runs isn't part of the page.
    private static let page = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <style>
        :root { color-scheme: light dark; background: Canvas; color: CanvasText; font-size: 26px; cursor: text; user-select: none; }
        body { margin: 0; min-height: 100vh; display: grid; align-items: center; }
        #formula { width: max-content; margin: auto; padding: 12px 16px; }
        .empty { color: color-mix(in srgb, CanvasText 45%, transparent); }
        .sealed { outline: 1px dashed color-mix(in srgb, CanvasText 35%, transparent); outline-offset: 2px; }
        #caret { position: absolute; width: 2px; background: AccentColor; }
        body:not(.focused) #caret { opacity: 0.35; }
        @media (prefers-reduced-motion: no-preference) {
          body.focused #caret { animation: blink 1.1s steps(1) infinite; }
          @keyframes blink { 50% { opacity: 0; } }
        }
        </style>
        <div id="formula"></div><div id="caret"></div>
        """

    private static let drawScript = """
        const byPath = (path) => document.querySelector(`[data-path="${path}"]`);
        document.body.classList.toggle("focused", isFocused);
        document.getElementById("formula").innerHTML = markup;
        const old = document.getElementById("caret"), caret = old.cloneNode();
        old.replaceWith(caret); // the blink starts again, so the caret shows right after a key
        const part = (index) => byPath(path === "" ? index : `${path}.${index}`)?.getBoundingClientRect();
        const row = byPath(path)?.getBoundingClientRect();
        if (!row) return;
        const beside = offset > 0 ? part(offset - 1) : part(0);
        const x = beside ? (offset > 0 ? beside.right : beside.left) : row.left + row.width / 2;
        const near = beside && beside.height > 4 ? beside : row;
        const height = Math.max(near.height, 22);
        caret.style.left = `${x + scrollX - 1}px`;
        caret.style.top = `${near.top + near.height / 2 - height / 2 + scrollY}px`;
        caret.style.height = `${height}px`;
        caret.scrollIntoView({ block: "nearest", inline: "nearest" });
        """

    private static let hitScript = """
        const formula = document.getElementById("formula");
        const hit = document.elementFromPoint(x, y)?.closest("[data-path]") ?? formula;
        const box = hit.getBoundingClientRect();
        return { path: hit.getAttribute("data-path") ?? "", isAfter: x > box.left + box.width / 2 };
        """

    init(model: EquationSheetModel) {
        self.model = model
        webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        super.init(frame: .zero)
        webView.navigationDelegate = self
        webView.autoresizingMask = [.width, .height]
        webView.setAccessibilityHidden(true)
        addSubview(webView)
        webView.loadHTMLString(Self.page, baseURL: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) isn't used") }

    // MARK: - Drawing

    func draw(_ editor: MathEditor) {
        guard isLoaded, editor != drawn else { return }
        drawn = editor
        let arguments: [String: Any] = [
            "markup": editor.markup, "path": editor.caret.path.map(String.init).joined(separator: "."), "offset": editor.caret.offset,
            "isFocused": window?.firstResponder === self,
        ]
        webView.callAsyncJavaScript(Self.drawScript, arguments: arguments, in: nil, in: .defaultClient)
    }

    private func redraw() {
        drawn = nil
        draw(model.editor)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
        redraw()
    }

    // MARK: - The pointer

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .iBeam)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        Task {
            let reply = try? await webView.callAsyncJavaScript(
                Self.hitScript, arguments: ["x": point.x, "y": point.y], in: nil, contentWorld: .defaultClient)
            guard let hit = reply as? [String: Any], let path = hit["path"] as? String, let isAfter = hit["isAfter"] as? Bool else { return }
            model.click(path: path.split(separator: ".").compactMap { Int($0) }, isAfter: isAfter)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        webView.scrollWheel(with: event)
    }

    // MARK: - The keyboard

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.initialFirstResponder = self
    }

    override func becomeFirstResponder() -> Bool {
        Task { redraw() } // the window says who has the keyboard only after this
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        Task { redraw() }
        return super.resignFirstResponder()
    }

    override func drawFocusRingMask() { bounds.fill() }
    override var focusRingMaskBounds: NSRect { bounds }

    override func keyDown(with event: NSEvent) {
        interpretKeyEvents([event])
    }

    /// The Edit menu's keys are for the page's text, and a formula has an Undo of its own.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, let key = event.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: event) }
        switch (key, event.modifierFlags.intersection([.command, .shift, .option, .control])) {
        case ("z", .command): model.undo()
        case ("z", [.command, .shift]): model.redo()
        case ("v", .command): paste()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    private func paste() {
        let pasteboard = NSPasteboard.general
        guard let text = pasteboard.string(forType: .string) ?? pasteboard.string(forType: .html) else { return NSSound.beep() }
        if !model.paste(html: pasteboard.string(forType: .html), text: text) { NSSound.beep() }
    }

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(moveLeft(_:)), #selector(moveBackward(_:)), #selector(moveWordLeft(_:)): model.move(.left)
        case #selector(moveRight(_:)), #selector(moveForward(_:)), #selector(moveWordRight(_:)): model.move(.right)
        case #selector(moveUp(_:)): model.move(.up)
        case #selector(moveDown(_:)): model.move(.down)
        case #selector(moveToBeginningOfLine(_:)), #selector(moveToLeftEndOfLine(_:)), #selector(moveToBeginningOfParagraph(_:)),
             #selector(moveToBeginningOfDocument(_:)), #selector(scrollToBeginningOfDocument(_:)): model.move(.start)
        case #selector(moveToEndOfLine(_:)), #selector(moveToRightEndOfLine(_:)), #selector(moveToEndOfParagraph(_:)),
             #selector(moveToEndOfDocument(_:)), #selector(scrollToEndOfDocument(_:)): model.move(.end)
        case #selector(deleteBackward(_:)), #selector(deleteWordBackward(_:)): model.delete()
        case #selector(deleteForward(_:)), #selector(deleteWordForward(_:)): model.delete(isForward: true)
        // With no empty place left, Tab goes to the next control, as it does everywhere.
        case #selector(insertTab(_:)): if model.editor.formula.emptyPlaces == 0 || !model.move(.nextEmpty) { window?.selectNextKeyView(self) }
        case #selector(insertBacktab(_:)): if model.editor.formula.emptyPlaces == 0 || !model.move(.previousEmpty) { window?.selectPreviousKeyView(self) }
        case #selector(insertNewline(_:)): if !model.finish() { NSSound.beep() }
        case #selector(cancelOperation(_:)): model.cancel()
        default: NSSound.beep()
        }
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        markedText = ""
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        if !model.type(text) { NSSound.beep() }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        markedText = (string as? NSAttributedString)?.string ?? string as? String ?? ""
    }

    func unmarkText() { markedText = "" }
    func hasMarkedText() -> Bool { !markedText.isEmpty }
    func markedRange() -> NSRange { hasMarkedText() ? NSRange(location: 0, length: (markedText as NSString).length) : NSRange(location: NSNotFound, length: 0) }
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    /// Where an input method shows its list of characters.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        window?.convertToScreen(convert(bounds, to: nil)) ?? .zero
    }

    // MARK: - VoiceOver

    // A text area that the owner writes in, whose text is the formula in LaTeX. What a key did, and where the
    // caret is now, is an announcement of the model.
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    override func accessibilityLabel() -> String? { String(localized: "Equation") }
    override func accessibilityValue() -> Any? { model.latex }
    override func accessibilityHelp() -> String? { model.caretText }
    override func accessibilityChildren() -> [Any]? { [] }
    override func isAccessibilityFocused() -> Bool { window?.firstResponder === self }
    override func setAccessibilityFocused(_ isFocused: Bool) {
        if isFocused { window?.makeFirstResponder(self) }
    }
}
