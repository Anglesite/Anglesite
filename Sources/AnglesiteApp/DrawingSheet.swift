import AnglesiteCore
import AppKit
import SwiftUI

/// Insert ▸ Drawing…: the owner makes a drawing of shapes, lines and words, and the site gets an SVG file.
@MainActor @Observable
final class DrawingSheetModel {
    /// What the sheet gives at its end.
    struct Result: Equatable {
        let drawing: SVGDrawing
        /// What the drawing shows, and empty for a decoration.
        var description: String { drawing.description }
        let isDecorative: Bool
    }

    /// The sheet that has the keyboard, for the Arrange menu: a menu can't look into an AppKit sheet.
    @MainActor @Observable
    final class Front {
        static let shared = Front()
        fileprivate(set) var model: DrawingSheetModel?
    }

    private(set) var editor: DrawingEditor
    /// Whether the sheet adds a drawing, and doesn't change one.
    let isNew: Bool
    /// Whether the sheet shows the drawing as it is in dark mode.
    var isDark = false
    /// Goes up each time that the words of a text are the next thing to type.
    private(set) var wordsRequest = 0
    /// Whether the sheet asks if the changes may go away.
    var isAskingToDiscard = false
    /// Called once, with `nil` for Cancel and when nothing changed.
    @ObservationIgnored private var onFinish: ((Result?) -> Void)?

    /// - Parameters:
    ///   - drawing: The drawing to change, or `nil` for a new one.
    ///   - isDecorative: Whether the page says that it is only decoration.
    ///   - theme: The site's colors.
    ///   - onFinish: Gets the drawing, or `nil` when the page stays as it is.
    init(_ drawing: SVGDrawing?, isDecorative: Bool = false, theme: DrawingTheme, onFinish: @escaping (Result?) -> Void) {
        editor = DrawingEditor(
            drawing ?? SVGDrawing(size: CGSize(width: 800, height: 450)), isDecorative: isDecorative, theme: theme,
            newWords: String(localized: "Text"))
        isNew = drawing == nil
        self.onFinish = onFinish
    }

    /// Makes a change. VoiceOver says `words`, or what is selected when that changed.
    func edit(saying words: String? = nil, _ change: (inout DrawingEditor) -> Void) {
        let before = editor.selection
        change(&editor)
        if let words = words ?? (editor.selection == before ? nil : selectionText) { Self.announce(words) }
    }

    /// Takes the places of the parts, as the browser measured them: for each part, the left, the top, the width
    /// and the height.
    func measured(_ boxes: [String: [Double]]) {
        let new = Dictionary(uniqueKeysWithValues: boxes.compactMap { id, box in
            box.count == 4 ? Int(id).map { ($0, CGRect(x: box[0], y: box[1], width: box[2], height: box[3])) } : nil
        })
        if new != editor.boxes { editor.boxes = new }
    }

    /// Adds what the tool makes, with a key or VoiceOver. Drawing by hand needs the pointer.
    func insert(_ tool: DrawingEditor.Tool) {
        edit { editor in
            editor.tool = tool
            if editor.insert() != nil { wordsRequest += 1 }
        }
    }

    /// The pointer went up. A new text asks for its words.
    func release(_ keys: DrawingEditor.Keys) {
        edit { if $0.release(keys: keys) != nil { wordsRequest += 1 } }
    }

    /// Puts the keyboard in the field for the words, when a text is selected.
    func editWords() -> Bool {
        guard let part = editor.onlyPart, part.canChangeWords, !part.isLocked else { return false }
        wordsRequest += 1
        return true
    }

    func reorder(_ step: SVGDrawing.Step) {
        var place: Int?
        edit { place = $0.reorder(step) }
        let isToFront = switch step {
        case .forward, .toFront: true
        case .backward, .toBack: false
        }
        Self.announce(place.map { Self.placeText($0, of: editor.drawing.parts.count) }
            ?? (isToFront ? String(localized: "It is at the front.") : String(localized: "It is at the back.")))
    }

    func setLocked(_ isLocked: Bool) {
        edit { $0.setLocked(isLocked) }
        Self.announce(selectionText)
    }

    func ungroup() {
        var isApart = false
        edit { isApart = $0.ungroup() }
        if !isApart { NSSound.beep() }
    }

    func delete() {
        guard editor.canChange else { return NSSound.beep() }
        edit(saying: String(localized: "Deleted")) { $0.delete() }
    }

    /// Selects the next part, for Tab. `false` after the last one.
    func selectNext(_ step: Int) -> Bool {
        let ids = editor.drawing.parts.map(\.id)
        let now = editor.selection.last.flatMap(ids.firstIndex)
        let next = now.map { $0 + step } ?? (step > 0 ? 0 : ids.count - 1)
        guard ids.indices.contains(next) else { return false }
        edit { $0.select(ids[next]) }
        return true
    }

    // MARK: - The end

    /// Done. Does nothing while the description is missing.
    func finish() {
        guard editor.canFinish else { return }
        end(with: editor.hasChanges || isNew ? Result(drawing: editor.finished, isDecorative: editor.isDecorative) : nil)
    }

    /// Cancel. Asks first when there is work to lose.
    func cancel() {
        if editor.hasChanges { isAskingToDiscard = true } else { discard() }
    }

    func discard() { end(with: nil) }

    private func end(with result: Result?) {
        let onFinish = onFinish
        self.onFinish = nil
        if Front.shared.model === self { Front.shared.model = nil }
        onFinish?(result)
    }

    // MARK: - Words

    /// What is selected.
    var selectionText: String {
        switch editor.selection.count {
        case 0: String(localized: "Nothing is selected.")
        case 1: editor.onlyPart.map(text(for:)) ?? ""
        default: String(localized: "Selected parts: \(editor.selection.count)", comment: "Drawing sheet: how many parts of the drawing are selected.")
        }
    }

    /// A part, with its words and its place in the order.
    func text(for part: SVGDrawing.Part) -> String {
        let parts = editor.drawing.parts
        let name = part.words.isEmpty ? Self.name(of: part.kind) : "\(Self.name(of: part.kind)), \(part.words)"
        let place = Self.placeText((parts.firstIndex { $0.id == part.id } ?? 0) + 1, of: parts.count)
        return part.isLocked ? "\(name), \(place), \(String(localized: "Locked"))" : "\(name), \(place)"
    }

    private static func placeText(_ place: Int, of count: Int) -> String {
        String(localized: "\(place) of \(count)", comment: "Drawing sheet: the place of a part from the back to the front, such as “2 of 5”.")
    }

    static func name(of kind: SVGDrawing.Kind) -> String {
        switch kind {
        case .rectangle: String(localized: "Rectangle")
        case .ellipse, .circle: String(localized: "Ellipse")
        case .line: String(localized: "drawing.line", defaultValue: "Line", comment: "Drawing sheet: a straight line, as a tool and as a part of a drawing.")
        case .arrow: String(localized: "Arrow")
        case .text: String(localized: "Text")
        case .group: String(localized: "drawing.group", defaultValue: "Group", comment: "Drawing sheet: parts of a drawing that are one part together.")
        case .shape: String(localized: "Shape")
        case .sealed: String(localized: "A part that can’t be changed here")
        }
    }

    static func name(of tool: DrawingEditor.Tool) -> String {
        switch tool {
        case .select: String(localized: "drawing.select", defaultValue: "Select", comment: "Drawing sheet: the tool that selects and moves parts.")
        case .rectangle: name(of: SVGDrawing.Kind.rectangle)
        case .ellipse: name(of: SVGDrawing.Kind.ellipse)
        case .line: name(of: SVGDrawing.Kind.line)
        case .arrow: name(of: SVGDrawing.Kind.arrow)
        case .freehand: String(localized: "Draw", comment: "Drawing sheet: the tool for lines drawn by hand.")
        case .words: name(of: SVGDrawing.Kind.text)
        }
    }

    private static func announce(_ text: String) { AccessibilityNotification.Announcement(text).post() }
}

struct DrawingSheet: View {
    @Bindable var model: DrawingSheetModel
    @FocusState private var isInWords: Bool
    @Environment(\.controlActiveState) private var controlActiveState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            tools
            HStack(alignment: .top, spacing: 16) {
                DrawingCanvas(model: model)
                    .frame(minWidth: 480, maxWidth: .infinity, minHeight: 300, maxHeight: .infinity)
                    .clipShape(.rect(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
                fields.frame(width: 230)
            }
            description
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: model.cancel)
                    .keyboardShortcut(.cancelAction)
                Button(model.isNew ? LocalizedStringKey("Insert") : LocalizedStringKey("Update"), action: model.finish)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.editor.canFinish)
            }
        }
        .padding(20)
        .frame(minWidth: 800, idealWidth: 920, minHeight: 560, idealHeight: 620)
        .onChange(of: controlActiveState, initial: true) { _, state in
            let front = DrawingSheetModel.Front.shared
            if state == .key { front.model = model } else if front.model === model { front.model = nil }
        }
        // The field is there only after the text is selected.
        .onChange(of: model.wordsRequest) { Task { isInWords = true } }
        .confirmationDialog("Discard the changes to this drawing?", isPresented: $model.isAskingToDiscard) {
            Button("Discard", role: .destructive, action: model.discard)
        } message: {
            Text("Your site doesn't change.")
        }
    }

    // MARK: - Tools

    private var tools: some View {
        HStack(spacing: 4) {
            ForEach(DrawingEditor.Tool.allCases, id: \.self) { tool in
                Toggle(isOn: Binding(get: { model.editor.tool == tool }, set: { _ in model.edit { $0.tool = tool } })) {
                    Label { Text(verbatim: DrawingSheetModel.name(of: tool)) } icon: { Image(systemName: Self.symbol(of: tool)) }
                }
                .toggleStyle(.button)
                .help(Text(verbatim: DrawingSheetModel.name(of: tool)))
                .modifier(AddsPart(model: model, tool: tool))
            }
            Spacer()
            Button("Undo", systemImage: "arrow.uturn.backward") { model.edit(saying: String(localized: "Undone")) { $0.undo() } }
                .disabled(!model.editor.canUndo)
            Button("Redo", systemImage: "arrow.uturn.forward") { model.edit(saying: String(localized: "Done again")) { $0.redo() } }
                .disabled(!model.editor.canRedo)
            Picker("Show the drawing in", selection: $model.isDark) {
                Label("Light", systemImage: "sun.max").tag(false)
                Label("Dark", systemImage: "moon").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            .help("How the drawing looks in light and dark mode")
        }
        .labelStyle(.iconOnly)
    }

    /// VoiceOver can't drag, so each tool that can also adds its part by itself.
    private struct AddsPart: ViewModifier {
        let model: DrawingSheetModel
        let tool: DrawingEditor.Tool

        func body(content: Content) -> some View {
            if tool == .select || tool == .freehand { content }
            else { content.accessibilityAction(named: Text("Add to the Middle")) { model.insert(tool) } }
        }
    }

    private static func symbol(of tool: DrawingEditor.Tool) -> String {
        switch tool {
        case .select: "cursorarrow"
        case .rectangle: "rectangle"
        case .ellipse: "oval"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .freehand: "scribble"
        case .words: "textformat"
        }
    }

    // MARK: - The selected part

    private var fields: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.selectionText)
                .font(.headline)
                .accessibilityHidden(true) // the drawing says it
            if let part = model.editor.onlyPart, part.canChangeWords {
                TextField("Words", text: Binding(get: { model.editor.onlyPart?.words ?? "" }, set: { words in model.edit { $0.setWords(words) } }))
                    .focused($isInWords)
                    .disabled(part.isLocked)
            }
            Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 8) {
                DrawingColorRow(title: "Fill", color: look(\.fill, \.fill), pick: { color in model.edit { $0.setFill(color) } })
                DrawingColorRow(title: "Outline", color: look(\.stroke, \.stroke), pick: { color in model.edit { $0.setStroke(color) } })
                GridRow {
                    Text("Line Width")
                    number("Line Width", look(\.lineWidth, \.lineWidth)) { width, _ in model.edit { $0.setLineWidth(width) } }
                }
            }
            .disabled(!model.editor.selection.isEmpty && model.editor.changeable.isEmpty)
            if let warning { Text(warning).font(.callout).foregroundStyle(.secondary) }
            if let part = model.editor.onlyPart, let box = model.editor.boxes[part.id] {
                Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 8) {
                    GridRow {
                        Text("Position")
                        number("From the Left", Double(box.minX)) { $1.origin.x = $0 }
                        number("From the Top", Double(box.minY)) { $1.origin.y = $0 }
                    }
                    GridRow {
                        Text("Size")
                        number("Width", Double(box.width)) { $1.size.width = max($0, 1) }
                        number("Height", Double(box.height)) { $1.size.height = max($0, 1) }
                    }
                }
                .disabled(part.isLocked)
            }
            HStack {
                Button("Bring Forward", systemImage: "square.2.layers.3d.top.filled") { model.reorder(.forward) }
                Button("Send Backward", systemImage: "square.2.layers.3d.bottom.filled") { model.reorder(.backward) }
            }
            .labelStyle(.iconOnly)
            .disabled(!model.editor.canChange)
            HStack {
                Button("Duplicate") { model.edit { $0.duplicate() } }
                Button("Delete", action: model.delete)
                    .disabled(!model.editor.canChange)
                if model.editor.onlyPart?.kind == .group {
                    Button("Ungroup", action: model.ungroup).disabled(!model.editor.canUngroup)
                } else {
                    Button("Group") { model.edit { $0.group() } }.disabled(!model.editor.canGroup)
                }
            }
            .disabled(model.editor.selection.isEmpty)
            Spacer()
        }
        .controlSize(.small)
    }

    /// A part of the look: the selected part's, or the next part's when nothing is selected.
    private func look<Value>(_ part: KeyPath<SVGDrawing.Part, Value?>, _ style: KeyPath<DrawingShape.Style, Value>) -> Value? {
        guard !model.editor.selection.isEmpty else { return model.editor.style[keyPath: style] }
        return model.editor.selectedParts.first(where: \.canChangeColors)?[keyPath: part]
    }

    private var warning: String? {
        guard let part = model.editor.onlyPart else { return nil }
        switch (model.editor.isHardToSee(part, isDark: false), model.editor.isHardToSee(part, isDark: true)) {
        case (false, false): return nil
        case (true, true): return String(localized: "This color is hard to see on the page.")
        case (true, false): return String(localized: "This color is hard to see in light mode, unless another part is behind it.")
        case (false, true): return String(localized: "This color is hard to see in dark mode, unless another part is behind it.")
        }
    }

    /// A number of the selected part's box, or its line width.
    private func number(_ title: LocalizedStringKey, _ value: Double?, set: @escaping (Double, inout CGRect) -> Void) -> some View {
        TextField(title, value: Binding(
            get: { value },
            set: { new in
                // The field shows one decimal place, so a smaller difference isn't the owner's.
                guard let new, new.isFinite, value.map({ abs($0 - new) >= 0.05 }) ?? true else { return }
                let old = model.editor.onlyPart.flatMap { model.editor.boxes[$0.id] } ?? .zero
                var box = old
                set(new, &box)
                if box != old { model.edit { $0.place(in: box) } }
            }), format: .number.grouping(.never).precision(.fractionLength(0...1)))
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .frame(width: 58)
            .help(title)
    }

    // MARK: - The description

    private var description: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField(
                    "Description", text: Binding(get: { model.editor.drawing.description }, set: { text in model.edit { $0.setDescription(text) } }),
                    prompt: Text("What the drawing shows"))
                    .disabled(model.editor.isDecorative)
                Toggle("Only decoration", isOn: Binding(get: { model.editor.isDecorative }, set: { isOn in model.edit { $0.setDecorative(isOn) } }))
                    .help("Screen readers skip a decoration. Use this only for a drawing that says nothing.")
            }
            Text("People who can’t see the drawing hear the description, and the site’s search finds it.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

/// A row for a color: one of the theme, one that is always the same, or none.
private struct DrawingColorRow: View {
    let title: LocalizedStringKey
    /// The color now, and `nil` when the file says it in a way that the editor doesn't know.
    let color: DrawingColor?
    let pick: (DrawingColor) -> Void

    private enum Choice: Hashable {
        case none, theme(DrawingColor.Role), own, unknown
    }

    private var choice: Choice {
        switch color {
        case nil: .unknown
        case DrawingColor.none?: .none
        case .theme(let role)?: .theme(role)
        case .fixed?: .own
        }
    }

    var body: some View {
        GridRow {
            Text(title)
            HStack(spacing: 4) {
                Picker(title, selection: Binding(get: { choice }, set: choose)) {
                    Text("None").tag(Choice.none)
                    Section("From the theme") {
                        Text("Text").tag(Choice.theme(.text))
                        Text("Main color").tag(Choice.theme(.primary))
                        Text("Accent color").tag(Choice.theme(.accent))
                        Text("Card background").tag(Choice.theme(.surface))
                        Text("Page background").tag(Choice.theme(.background))
                    }
                    Section("The same in light and dark") {
                        Text("Own color").tag(Choice.own)
                    }
                    if choice == .unknown { Text("From the file").tag(Choice.unknown) }
                }
                .labelsHidden()
                if case .fixed(let hex)? = color, let own = CSSColor.parse(hex) {
                    ColorPicker(title, selection: Binding(get: { own }, set: { pick(.fixed(Self.hex($0))) }), supportsOpacity: false)
                        .labelsHidden()
                }
            }
        }
    }

    private func choose(_ choice: Choice) {
        switch choice {
        case .none: pick(.none)
        case .theme(let role): pick(.theme(role))
        case .own: pick(.fixed("#2a7de1"))
        case .unknown: break
        }
    }

    /// A drawing has colors as `#rrggbb` only.
    private static func hex(_ color: Color) -> String {
        guard let color = NSColor(color).usingColorSpace(.sRGB) else { return "#000000" }
        let parts = [color.redComponent, color.greenComponent, color.blueComponent].map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", parts[0], parts[1], parts[2])
    }
}

/// Shows the sheet on the page's window.
@MainActor
enum DrawingSheetPresenter {
    /// Asks for a drawing.
    ///
    /// - Parameters:
    ///   - drawing: The drawing to change, or `nil` for a new one.
    ///   - isDecorative: Whether the page says that it is only decoration.
    ///   - theme: The site's colors.
    ///   - window: The window that the sheet is for.
    /// - Returns: The drawing, or `nil` when the owner cancels or changes nothing.
    static func ask(_ drawing: SVGDrawing?, isDecorative: Bool, theme: DrawingTheme, over window: NSWindow) async -> DrawingSheetModel.Result? {
        var sheet: NSWindow?
        let result = await withCheckedContinuation { continuation in
            let model = DrawingSheetModel(drawing, isDecorative: isDecorative, theme: theme) { continuation.resume(returning: $0) }
            let new = NSWindow(contentViewController: NSHostingController(rootView: DrawingSheet(model: model)))
            new.styleMask.insert(.resizable)
            new.title = String(localized: "Drawing")
            sheet = new
            window.beginSheet(new)
        }
        if let sheet { window.endSheet(sheet) }
        return result
    }

    /// Says that a drawing can't be opened. The page still shows the file.
    static func sayCannotOpen(over window: NSWindow) async {
        let alert = NSAlert()
        alert.messageText = String(localized: "This drawing can’t be changed here")
        alert.informativeText = String(localized: "Anglesite can change only an SVG file that is on your site. Choose another file, or add a new drawing.")
        _ = await alert.beginSheetModal(for: window)
    }
}
