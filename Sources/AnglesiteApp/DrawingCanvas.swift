import AnglesiteCore
import AppKit
import SwiftUI
import WebKit

/// The drawing in the Drawing sheet. WebKit draws it, as it does on the page. The pointer and the keys go to
/// the model (`DrawingEditor`), which has all the rules.
struct DrawingCanvas: NSViewRepresentable {
    let model: DrawingSheetModel

    func makeNSView(context: Context) -> DrawingCanvasView { DrawingCanvasView(model: model) }

    func updateNSView(_ view: DrawingCanvasView, context: Context) { view.update(model.editor, isDark: model.isDark) }
}

/// Takes the pointer and the keyboard for the web view in it, which only draws and measures.
final class DrawingCanvasView: NSView, WKNavigationDelegate {
    private struct Shown: Equatable {
        var svg: String
        var background: String
        var frame: CGRect
    }

    private let model: DrawingSheetModel
    private let webView: WKWebView
    private let marks = DrawingMarksView()
    /// What the page shows, and what it has to show next. It gets a new drawing when it is done with the last
    /// one, so that a quick hand doesn't make a queue.
    private var shown: Shown?, next: Shown?
    private var isDrawing = false
    private var isLoaded = false {
        didSet { if !oldValue { window?.makeFirstResponder(self) } }
    }
    /// What the pointer did while the page looks for the part under it.
    private var waiting: [() -> Void]?
    private var partViews: [Int: DrawingPartView] = [:]

    private static let margin = 24.0
    /// How far from a handle the pointer still takes it.
    private static let reach = 9.0

    /// The policy lets nothing in a drawing load or run.
    private static let page = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">
        <style>
        html, body { margin: 0; height: 100%; overflow: hidden; user-select: none; }
        body > svg { position: absolute; }
        </style>
        """

    private static let drawScript = """
        document.body.style.background = background;
        const file = new DOMParser().parseFromString(svg, "image/svg+xml").documentElement;
        const drawing = document.importNode(file, true);
        Object.assign(drawing.style, { left: `${x}px`, top: `${y}px`, width: `${width}px`, height: `${height}px`, overflow: "visible" });
        document.body.replaceChildren(drawing);
        const boxes = {};
        for (const part of drawing.querySelectorAll(":scope > [data-part]")) {
          const box = part.getBBox();
          boxes[part.dataset.part] = [box.x, box.y, box.width, box.height];
        }
        return boxes;
        """

    /// The part under the pointer, or one that is so near that a hand means it: a line is thin.
    private static let hitScript = """
        for (const [dx, dy] of [[0, 0], [4, 0], [-4, 0], [0, 4], [0, -4]]) {
          const part = document.elementFromPoint(x + dx, y + dy)?.closest("[data-part]")?.dataset.part;
          if (part) return Number(part);
        }
        return null;
        """

    init(model: DrawingSheetModel) {
        self.model = model
        webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        super.init(frame: .zero)
        webView.navigationDelegate = self
        webView.setAccessibilityHidden(true)
        for view in [webView, marks] {
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        webView.loadHTMLString(Self.page, baseURL: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) isn't used") }

    // MARK: - Drawing

    private var placement: DrawingPlacement { DrawingPlacement(model.editor.drawing.viewBox, in: bounds.size, margin: Self.margin) }

    func update(_ editor: DrawingEditor, isDark: Bool) {
        let placement = placement
        let new = Shown(
            svg: editor.canvas(isDark: isDark), background: editor.theme.hex(.theme(.background), isDark: isDark) ?? "#ffffff", frame: placement.frame)
        marks.show(editor, placement)
        placeParts(editor, placement)
        window?.invalidateCursorRects(for: self)
        if new != (next ?? shown) {
            next = new
            drawNext()
        }
    }

    private func drawNext() {
        guard isLoaded, !isDrawing, let now = next else { return }
        (next, shown, isDrawing) = (nil, now, true)
        let arguments: [String: Any] = [
            "svg": now.svg, "background": now.background, "x": now.frame.minX, "y": now.frame.minY, "width": now.frame.width, "height": now.frame.height,
        ]
        Task {
            let reply = try? await webView.callAsyncJavaScript(Self.drawScript, arguments: arguments, in: nil, contentWorld: .defaultClient)
            isDrawing = false
            if let boxes = reply as? [String: [Double]] { model.measured(boxes) }
            drawNext()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
        drawNext()
    }

    override func layout() {
        super.layout()
        for view in [webView, marks] { view.frame = bounds }
        update(model.editor, isDark: model.isDark)
    }

    // MARK: - The pointer

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: model.editor.tool == .select ? .arrow : .crosshair) }

    private func place(of event: NSEvent) -> CGPoint { placement.toDrawing(convert(event.locationInWindow, from: nil)) }

    private func keys(of event: NSEvent) -> DrawingEditor.Keys {
        var keys: DrawingEditor.Keys = []
        if event.modifierFlags.contains(.shift) { keys.insert(.shift) }
        if event.modifierFlags.contains(.command) { keys.insert(.command) }
        return keys
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil), place = place(of: event), keys = keys(of: event), isDouble = event.clickCount == 2
        let handle = model.editor.tool != .select ? nil : model.editor.handles.first { _, corner in
            let corner = placement.toView(corner)
            return hypot(corner.x - point.x, corner.y - point.y) <= Self.reach
        }
        if let handle { return model.edit { $0.press(at: place, on: .handle(handle.key), keys: keys) } }
        guard model.editor.tool == .select else { return model.edit { $0.press(at: place, on: .nothing, keys: keys) } }
        waiting = []
        Task {
            let reply = try? await webView.callAsyncJavaScript(
                Self.hitScript, arguments: ["x": point.x, "y": point.y], in: nil, contentWorld: .defaultClient)
            let target: DrawingEditor.Target = if let part = reply as? Int { .part(part) } else { .nothing }
            model.edit { $0.press(at: place, on: target, keys: keys) }
            let steps = waiting ?? []
            waiting = nil
            for step in steps { step() }
            if isDouble { _ = model.editWords() }
        }
    }

    /// Does `step` now, or after the press that it belongs to.
    private func follow(_ step: @escaping () -> Void) {
        if waiting == nil { step() } else { waiting?.append(step) }
    }

    override func mouseDragged(with event: NSEvent) {
        let place = place(of: event), keys = keys(of: event)
        follow { [model] in model.edit { $0.move(to: place, keys: keys) } }
    }

    override func mouseUp(with event: NSEvent) {
        let keys = keys(of: event)
        follow { [model] in model.release(keys) }
    }

    // MARK: - The keyboard

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.initialFirstResponder = self
    }

    override func drawFocusRingMask() { bounds.fill() }
    override var focusRingMaskBounds: NSRect { bounds }

    /// The Edit menu's keys are for the page, and a drawing has an Undo of its own.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, let key = event.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: event) }
        // Before the Cancel button gets it.
        if event.specialKey == nil, key == "\u{1b}" {
            cancelOperation(nil)
            return true
        }
        // Before the Done button gets it: Return on a text is for its words.
        if key == "\r", model.editWords() { return true }
        switch (key, event.modifierFlags.intersection([.command, .shift, .option, .control])) {
        case ("z", .command): model.edit { $0.undo() }
        case ("z", [.command, .shift]): model.edit { $0.redo() }
        case ("a", .command): model.edit { $0.selectAll() }
        case ("d", .command): model.edit { $0.duplicate() }
        case ("g", [.command, .option]): model.edit { $0.group() }
        case ("g", [.command, .option, .shift]): model.ungroup()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        let isFar = event.modifierFlags.contains(.shift), step = isFar ? 10 : 1
        switch event.specialKey {
        case .leftArrow?: nudge(x: -step, y: 0)
        case .rightArrow?: nudge(x: step, y: 0)
        case .upArrow?: nudge(x: 0, y: -step)
        case .downArrow?: nudge(x: 0, y: step)
        case .delete?, .deleteForward?, .backspace?: model.delete()
        // After the last part, Tab goes to the next control, as it does everywhere.
        case .tab?: if !model.selectNext(1) { window?.selectNextKeyView(self) }
        case .backTab?: if !model.selectNext(-1) { window?.selectPreviousKeyView(self) }
        case .carriageReturn?, .enter?: if !model.editWords() { super.keyDown(with: event) }
        default: if event.charactersIgnoringModifiers == "\u{1b}" { cancelOperation(nil) } else { super.keyDown(with: event) }
        }
    }

    private func nudge(x: Int, y: Int) {
        if model.editor.selection.isEmpty { return NSSound.beep() }
        model.edit { $0.nudge(x: x, y: y) }
    }

    /// Escape ends what the pointer does, then the tool and the selection, and then the sheet.
    override func cancelOperation(_ sender: Any?) {
        if model.editor.sketch != nil { return model.edit { $0.cancel() } }
        if model.editor.tool == .select, model.editor.selection.isEmpty { return model.cancel() }
        model.edit { editor in
            editor.cancel()
            editor.tool = .select
            editor.select(nil)
        }
    }

    // MARK: - VoiceOver

    // Each part is an element of its own, at its place. What a command did is an announcement of the model.
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .layoutArea }
    override func accessibilityLabel() -> String? { String(localized: "Drawing") }
    override func accessibilityHelp() -> String? { model.selectionText }
    override func accessibilityChildren() -> [Any]? { model.editor.drawing.parts.compactMap { partViews[$0.id] } }
    override func accessibilitySelectedChildren() -> [Any]? { model.editor.selection.compactMap { partViews[$0] } }

    private func placeParts(_ editor: DrawingEditor, _ placement: DrawingPlacement) {
        let parts = editor.drawing.parts
        for (id, view) in partViews where !parts.contains(where: { $0.id == id }) {
            view.removeFromSuperview()
            partViews[id] = nil
        }
        for part in parts {
            let view = partViews[part.id] ?? DrawingPartView { [model] in model.edit { $0.select(part.id) } }
            if view.superview == nil { addSubview(view) }
            partViews[part.id] = view
            view.frame = placement.toView(editor.boxes[part.id] ?? .zero)
            view.label = model.text(for: part)
            view.isSelected = editor.selection.contains(part.id)
        }
    }

    override func isAccessibilityFocused() -> Bool { window?.firstResponder === self }
    override func setAccessibilityFocused(_ isFocused: Bool) {
        if isFocused { window?.makeFirstResponder(self) }
    }
}

/// A part of the drawing for VoiceOver. A press selects it. The pointer goes through it.
private final class DrawingPartView: NSView {
    var label = ""
    var isSelected = false
    private let onPress: () -> Void

    init(onPress: @escaping () -> Void) {
        self.onPress = onPress
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) isn't used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .layoutItem }
    override func accessibilityLabel() -> String? { label }
    override func isAccessibilitySelected() -> Bool { isSelected }
    override func accessibilityPerformPress() -> Bool {
        onPress()
        return true
    }
}

/// The frame around each selected part, and the points that the pointer can take.
private final class DrawingMarksView: NSView {
    private var boxes: [CGRect] = []
    private var handles: [CGPoint] = []

    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { false }

    func show(_ editor: DrawingEditor, _ placement: DrawingPlacement) {
        let only = editor.onlyPart
        boxes = editor.selectedParts.filter { only == nil || $0.ends == nil }.compactMap { editor.boxes[$0.id] }.map { placement.toView($0).insetBy(dx: -3, dy: -3) }
        handles = editor.handles.values.map { placement.toView($0) }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.setStroke()
        for box in boxes {
            let frame = NSBezierPath(rect: box)
            frame.lineWidth = 1.5
            frame.stroke()
        }
        // White with an edge, so that a handle can be seen on each color.
        for handle in handles {
            let dot = NSBezierPath(ovalIn: CGRect(x: handle.x - 5, y: handle.y - 5, width: 10, height: 10))
            dot.lineWidth = 2
            NSColor.white.setFill()
            dot.fill()
            dot.stroke()
        }
    }
}
