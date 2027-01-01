import Foundation

/// What the drawing sheet does: its tools, what is selected, and Undo.
///
/// The view sends the pointer and the commands here, and draws ``canvas(isDark:)``. Only the view can measure
/// the parts, because only a browser knows how large a text is. So it writes the boxes into ``boxes`` each time
/// that the drawing changes. All places are in the drawing's own measure, which is ``SVGDrawing/viewBox``.
public struct DrawingEditor: Sendable {
    /// The tools, in their order in the sheet.
    public enum Tool: String, CaseIterable, Sendable {
        case select, rectangle, ellipse, line, arrow, freehand, words
    }

    /// A point of the selected part that the pointer can take.
    public enum Handle: Hashable, Sendable {
        case topLeft, topRight, bottomLeft, bottomRight
        /// The ends of a line or an arrow.
        case start, end
    }

    /// What is under the pointer when it goes down.
    public enum Target: Equatable, Sendable {
        case nothing
        case part(Int)
        case handle(Handle)
    }

    /// A direction in the drawing.
    public enum Axis: Sendable {
        case horizontal, vertical
    }

    /// Where parts are in a row: at its start, its middle or its end.
    public enum Edge: Sendable {
        /// The left or the top.
        case start
        case middle
        /// The right or the bottom.
        case end
    }

    /// The keys that are down while the pointer moves.
    public struct Keys: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        /// Shift: a second part in the selection, a square, a level line, or a move in one direction.
        public static let shift = Keys(rawValue: 1)
        /// Command: places between the steps of the grid.
        public static let command = Keys(rawValue: 2)
    }

    /// What Undo brings back.
    private struct Step: Sendable {
        var drawing: SVGDrawing
        var isDecorative: Bool
        var selection: [Int]
    }

    /// The pointer, from when it goes down until it goes up.
    private struct Drag: Sendable {
        enum Action: Sendable {
            case make
            case move
            case resize(Handle, CGRect)
        }
        var action: Action
        var start: CGPoint
        var before: SVGDrawing
        var points: [CGPoint]
        var hasMoved = false
    }

    /// The drawing now.
    public private(set) var drawing: SVGDrawing
    /// Whether the drawing says nothing that a person who can't see it would miss.
    public private(set) var isDecorative: Bool
    /// The site's colors.
    public let theme: DrawingTheme
    /// The selected parts, the last one that was selected at the end.
    public private(set) var selection: [Int] = []
    /// The tool. After it made a part, ``Tool/select`` is the tool again, apart from ``Tool/freehand``.
    public var tool = Tool.select
    /// How the next part looks. A change of the look of a selected part changes this too.
    public private(set) var style = DrawingShape.Style()
    /// Where each part is, as the view measured it.
    public var boxes: [Int: CGRect] = [:]
    /// What the tool makes when the pointer goes up now.
    public private(set) var sketch: DrawingShape?
    /// The words of a new text, in the language of the app.
    private let newWords: String

    private let original: Step
    private var past: [Step] = [], future: [Step] = []
    private var lastChange: String?
    private var drag: Drag?
    private static let maximumSteps = 200

    /// Opens a drawing.
    ///
    /// - Parameters:
    ///   - drawing: The drawing.
    ///   - isDecorative: Whether the page says that it is only decoration.
    ///   - theme: The site's colors.
    ///   - newWords: The words that a new text has until the owner types others.
    public init(_ drawing: SVGDrawing, isDecorative: Bool = false, theme: DrawingTheme, newWords: String) {
        (self.drawing, self.isDecorative, self.theme, self.newWords) = (drawing, isDecorative, theme, newWords)
        original = Step(drawing: drawing, isDecorative: isDecorative, selection: [])
        style.lineWidth *= drawing.unit
    }

    // MARK: - What the sheet shows

    /// The selected parts, the one at the back first.
    public var selectedParts: [SVGDrawing.Part] {
        let selected = Set(selection)
        return drawing.parts.filter { selected.contains($0.id) }
    }

    /// The part that is selected, when it is only one.
    public var onlyPart: SVGDrawing.Part? { selection.count == 1 ? selectedParts.first : nil }

    /// The points that the pointer can take: the ends of a line, and the corners of each other part.
    public var handles: [Handle: CGPoint] {
        guard let part = onlyPart, !part.isLocked else { return [:] }
        if let ends = part.ends { return [.start: ends[0], .end: ends[1]] }
        guard let box = boxes[part.id] else { return [:] }
        return [
            .topLeft: CGPoint(x: box.minX, y: box.minY), .topRight: CGPoint(x: box.maxX, y: box.minY),
            .bottomLeft: CGPoint(x: box.minX, y: box.maxY), .bottomRight: CGPoint(x: box.maxX, y: box.maxY),
        ]
    }

    /// Whether the drawing isn't the one that was opened.
    public var hasChanges: Bool { drawing != original.drawing || isDecorative != original.isDecorative }

    /// Whether the drawing can go into the page: it says what it shows, or that it is only decoration.
    public var canFinish: Bool { isDecorative || !drawing.description.isEmpty }

    /// A finished drawing, as the page gets it.
    public struct Result: Equatable, Sendable {
        public let drawing: SVGDrawing
        /// Whether it is only decoration.
        public let isDecorative: Bool
        /// What the drawing shows, and empty for a decoration.
        public var description: String { drawing.description }

        public init(drawing: SVGDrawing, isDecorative: Bool) {
            self.drawing = drawing
            self.isDecorative = isDecorative
        }
    }

    /// What the page gets at the end of the work.
    public var result: Result { Result(drawing: finished, isDecorative: isDecorative) }

    /// The drawing for the file, with the site's colors now. A decoration has no description.
    public var finished: SVGDrawing {
        var drawing = drawing
        if isDecorative { drawing.description = "" }
        drawing.useTheme(theme)
        return drawing
    }

    /// Whether a part is hard to see on the page's own background: a text with less contrast than 4.5 to 1, and
    /// another part with less than 3 to 1. Another part behind it can make it clear.
    ///
    /// - Parameters:
    ///   - part: The part.
    ///   - isDark: Whether the page is in dark mode.
    /// - Returns: `false` also for a part whose colors the editor doesn't know.
    public func isHardToSee(_ part: SVGDrawing.Part, isDark: Bool) -> Bool {
        // The line decides, because it is the edge of a part.
        let color = part.kind == .text || part.stroke == DrawingColor.none ? part.fill : part.stroke
        guard part.canChangeColors, let color, let hex = theme.hex(color, isDark: isDark), let page = theme.hex(.theme(.background), isDark: isDark) else { return false }
        return WCAGContrast.contrastRatio(hex, page) < (part.kind == .text ? 4.5 : 3)
    }

    /// The drawing for the view: an `<svg>` in which each part is in a `<g data-part="…">` with its number, and
    /// has the theme's colors. What the tool makes now is the last one.
    ///
    /// - Parameter isDark: Whether the sheet shows the drawing in dark mode.
    public func canvas(isDark: Bool) -> String {
        var shown = drawing
        if let sketch { shown.add(sketch, style: style, theme: theme) }
        return shown.canvas(theme: theme, isDark: isDark)
    }

    // MARK: - Selection

    /// Selects a part.
    ///
    /// - Parameters:
    ///   - id: The part, and `nil` for none.
    ///   - isMore: Whether the other parts stay selected. A part that is selected already isn't any more then.
    public mutating func select(_ id: Int?, isMore: Bool = false) {
        lastChange = nil
        guard let id else { return selection = [] }
        guard drawing.parts.contains(where: { $0.id == id }) else { return }
        if !isMore { selection = [id] }
        else if let index = selection.firstIndex(of: id) { selection.remove(at: index) }
        else { selection.append(id) }
    }

    /// Selects all parts.
    public mutating func selectAll() {
        lastChange = nil
        selection = drawing.parts.map(\.id)
    }

    // MARK: - Pointer

    /// The pointer goes down.
    ///
    /// - Parameters:
    ///   - point: Where.
    ///   - target: What is there.
    ///   - keys: The keys that are down.
    public mutating func press(at point: CGPoint, on target: Target, keys: Keys = []) {
        cancel()
        lastChange = nil
        func begin(_ action: Drag.Action) -> Drag { Drag(action: action, start: point, before: drawing, points: [point]) }
        if tool != .select {
            drag = begin(.make)
            return
        }
        switch target {
        case .nothing:
            if !keys.contains(.shift) { select(nil) }
        case .part(let id):
            if keys.contains(.shift) { return select(id, isMore: true) }
            if !selection.contains(id) { select(id) }
            if free.contains(id) { drag = begin(.move) }
        case .handle(let handle):
            guard let part = onlyPart, !part.isLocked, let box = part.ends == nil ? boxes[part.id] : CGRect.zero else { return }
            drag = begin(.resize(handle, box))
        }
    }

    /// The pointer moves while it is down.
    ///
    /// - Parameters:
    ///   - point: Where it is now.
    ///   - keys: The keys that are down.
    public mutating func move(to point: CGPoint, keys: Keys = []) {
        guard var drag, point.x.isFinite, point.y.isFinite else { return }
        // A hand that only presses moves a little too.
        guard drag.hasMoved || distance(drag.start, point) >= 3 * drawing.unit else { return }
        let isFirst = !drag.hasMoved
        drag.hasMoved = true
        drag.points.append(point)
        self.drag = drag
        if case .make = drag.action {
            sketch = shape(from: drag, keys)
            return
        }
        if isFirst { keep() }
        drawing = drag.before
        switch drag.action {
        case .make: break
        case .move:
            var x = point.x - drag.start.x, y = point.y - drag.start.y
            if keys.contains(.shift) { if abs(x) > abs(y) { y = 0 } else { x = 0 } }
            if !keys.contains(.command) { (x, y) = (onGrid(x), onGrid(y)) }
            drawing.move(Set(free), x: x, y: y)
        case .resize(let handle, let box):
            resize(handle, from: box, to: keys.contains(.command) ? point : onGrid(point), keys)
        }
    }

    /// The pointer goes up.
    ///
    /// - Parameter keys: The keys that are down.
    /// - Returns: A new text, whose words the owner types next.
    @discardableResult
    public mutating func release(keys: Keys = []) -> Int? {
        guard let drag else { return nil }
        self.drag = nil
        sketch = nil
        guard case .make = drag.action else { return nil }
        let end = drag.points[drag.points.count - 1]
        if tool == .freehand { return add(.freehand(drag.points)) }
        // A press, or so small a part that nobody wants it, makes one of the usual size.
        if tool == .words || distance(drag.start, end) < 8 * drawing.unit { return insert(at: drag.start) }
        return shape(from: drag, keys).flatMap { add($0) }
    }

    /// Takes back what the pointer does now, for example when the owner presses Escape.
    public mutating func cancel() {
        guard let drag else { return }
        self.drag = nil
        sketch = nil
        if case .make = drag.action { return }
        if drag.hasMoved, let step = past.popLast() { restore(step) }
    }

    /// Adds a part of the tool's usual size, without the pointer.
    ///
    /// - Parameter point: Its middle, and for a text the left end of its line. `nil` is the middle of the drawing.
    /// - Returns: A new text, whose words the owner types next. Nothing for ``Tool/select``, and for
    ///   ``Tool/freehand``, which needs a pointer.
    @discardableResult
    public mutating func insert(at point: CGPoint? = nil) -> Int? {
        let page = drawing.viewBox, unit = drawing.unit
        let half = CGSize(width: page.width / 8, height: page.height / 8)
        // All of the part is in the drawing, also after a press at the edge.
        let middle = CGPoint(
            x: min(max(point?.x ?? page.midX, page.minX + half.width), page.maxX - half.width),
            y: min(max(point?.y ?? page.midY, page.minY + half.height), page.maxY - half.height))
        let box = CGRect(x: middle.x - half.width, y: middle.y - half.height, width: half.width * 2, height: half.height * 2)
        let start = CGPoint(x: box.minX, y: middle.y), end = CGPoint(x: box.maxX, y: middle.y)
        switch tool {
        case .select, .freehand: return nil
        case .rectangle: return add(.rectangle(box))
        case .ellipse: return add(.ellipse(box))
        case .line: return add(.line(from: start, to: end))
        case .arrow: return add(.arrow(from: start, to: end))
        case .words: return add(.words(newWords, at: point ?? CGPoint(x: page.midX - 40 * unit, y: page.midY), size: 28 * unit))
        }
    }

    // MARK: - Commands

    /// Deletes the selected parts.
    public mutating func delete() {
        change { $0.delete(Set($1)) }
        selection = selectedParts.map(\.id)
    }

    /// Puts a copy of each selected part at the front, and selects the copies.
    public mutating func duplicate() {
        let ids = Set(selection)
        var copies: [Int] = []
        change(needsPart: false) { drawing, _ in if !ids.isEmpty { copies = drawing.duplicate(ids) } }
        if !copies.isEmpty { selection = copies }
    }

    /// Moves the selected parts with the arrow keys. Presses one after the other are one step for Undo.
    ///
    /// - Parameters:
    ///   - x: Steps to the right.
    ///   - y: Steps down.
    public mutating func nudge(x: Int, y: Int) {
        let unit = drawing.unit
        change(as: "nudge") { $0.move(Set($1), x: Double(x) * unit, y: Double(y) * unit) }
    }

    /// Gives the selected part another place and size.
    ///
    /// - Parameter box: The box that it gets.
    public mutating func place(in box: CGRect) {
        guard let part = onlyPart, !part.isLocked, let old = boxes[part.id] else { return }
        change { drawing, _ in
            if box.size == old.size { drawing.move([part.id], x: box.minX - old.minX, y: box.minY - old.minY) }
            else { drawing.resize(part.id, from: old, to: box) }
        }
    }

    /// Gives the selected parts another place in the order.
    ///
    /// - Parameter step: How far they go.
    /// - Returns: The place from the back of the one most to the front, where 1 is the first, or `nil` when they
    ///   can't go further.
    @discardableResult
    public mutating func reorder(_ step: SVGDrawing.Step) -> Int? {
        let ids = Set(free)
        var hasMoved = false
        change { drawing, _ in hasMoved = drawing.reorder(ids, step) }
        return hasMoved ? drawing.parts.lastIndex { ids.contains($0.id) }.map { $0 + 1 } : nil
    }

    /// Puts the selected parts in a row: at an edge or the middle of all of them, and one part alone at an edge
    /// or the middle of the drawing.
    ///
    /// - Parameters:
    ///   - edge: Where.
    ///   - axis: The direction in which the parts move.
    public mutating func align(_ edge: Edge, _ axis: Axis) {
        let boxes = boxes, known = selection.compactMap { boxes[$0] }
        let all = Self.span(selection.count == 1 ? drawing.viewBox : known.reduce(.null) { $0.union($1) }, axis)
        change { drawing, ids in
            for id in ids {
                guard let box = boxes[id] else { continue }
                let span = Self.span(box, axis)
                let way = switch edge {
                case .start: all.start - span.start
                case .middle: (all.start + all.end - span.start - span.end) / 2
                case .end: all.end - span.end
                }
                drawing.move([id], x: axis == .horizontal ? way : 0, y: axis == .vertical ? way : 0)
            }
        }
    }

    /// Makes the spaces between the selected parts equal. The first and the last one stay where they are.
    ///
    /// - Parameter axis: The direction in which the parts move.
    public mutating func distribute(_ axis: Axis) {
        guard canDistribute else { return }
        let row = selection.compactMap { id in boxes[id].map { (id: id, span: Self.span($0, axis)) } }
            .sorted { $0.span.start + $0.span.end < $1.span.start + $1.span.end }
        guard let first = row.first, let last = row.last, row.count > 2 else { return }
        let space = (last.span.end - first.span.start - row.reduce(0) { $0 + $1.span.end - $1.span.start }) / Double(row.count - 1)
        change { drawing, _ in
            var place = first.span.start
            for (id, span) in row.dropLast() {
                drawing.move([id], x: axis == .horizontal ? place - span.start : 0, y: axis == .vertical ? place - span.start : 0)
                place += span.end - span.start + space
            }
        }
    }

    private static func span(_ box: CGRect, _ axis: Axis) -> (start: Double, end: Double) {
        axis == .horizontal ? (box.minX, box.maxX) : (box.minY, box.maxY)
    }

    /// Turns each selected part over in its place. Words can't be read in a mirror, so they stay as they are.
    ///
    /// - Parameter axis: The direction in which left and right, or top and bottom, change places.
    public mutating func flip(_ axis: Axis) {
        let boxes = boxes, parts = selectedParts.filter(Self.canFlip)
        change { drawing, _ in for part in parts { if let box = boxes[part.id] { drawing.flip(part.id, axis, in: box) } } }
    }

    private static func canFlip(_ part: SVGDrawing.Part) -> Bool {
        !part.isLocked && part.words.isEmpty && ![.rectangle, .ellipse, .circle].contains(part.kind)
    }

    /// Locks the selected parts, or unlocks them. A locked part can be selected, and no other command changes it.
    ///
    /// - Parameter isLocked: Whether they get locked.
    public mutating func setLocked(_ isLocked: Bool) {
        let ids = Set(selection)
        change(needsPart: false) { drawing, _ in drawing.setLocked(isLocked, ids) }
    }

    /// The selected parts that aren't locked.
    private var free: [Int] {
        let locked = Set(selectedParts.filter(\.isLocked).map(\.id))
        return selection.filter { !locked.contains($0) }
    }

    /// Whether a command that moves or changes the selected parts has something to do.
    public var canChange: Bool { !free.isEmpty }
    /// Whether ``distribute(_:)`` has something to do: a part between two others.
    public var canDistribute: Bool { selection.count > 2 && free.count == selection.count }
    /// Whether ``flip(_:)`` has something to do: a part that looks different in a mirror, and has no words.
    public var canFlip: Bool { selectedParts.contains(where: Self.canFlip) }
    /// Whether ``setLocked(_:)`` can lock a part.
    public var canLock: Bool { canChange }
    /// Whether ``setLocked(_:)`` can unlock a part.
    public var canUnlock: Bool { selectedParts.contains(where: \.isLocked) }
    /// Whether ``group()`` has something to do.
    public var canGroup: Bool { free.count > 1 }
    /// Whether the selected part is a group that isn't locked.
    public var canUngroup: Bool { onlyPart.map { $0.kind == .group && !$0.isLocked } ?? false }

    /// Puts the selected parts in one group, and selects it.
    public mutating func group() {
        var group: Int?
        change { group = $0.group(Set($1)) }
        if let group { selection = [group] }
    }

    /// Takes the selected group apart, and selects its parts.
    ///
    /// - Returns: `false` when it stays a group, because it has a look of its own.
    @discardableResult
    public mutating func ungroup() -> Bool {
        guard canUngroup, let id = onlyPart?.id else { return false }
        var members: [Int]?
        change { drawing, _ in members = drawing.ungroup(id) }
        if let members { selection = members }
        return members != nil
    }

    /// The selected parts whose colors a command can change.
    public var changeable: [SVGDrawing.Part] { selectedParts.filter { $0.canChangeColors && !$0.isLocked } }

    /// Changes the color inside the selected parts, and of the next one. A line has no inside.
    ///
    /// - Parameter color: The color.
    public mutating func setFill(_ color: DrawingColor) {
        style.fill = color
        let parts = changeable.filter { $0.ends == nil }, theme = theme
        change(as: "fill") { drawing, _ in for part in parts { drawing.setColor(color, for: .fill, of: part.id, theme: theme) } }
    }

    /// Changes the color of the line of the selected parts, and of the next one.
    ///
    /// - Parameter color: The color. ``DrawingColor/none`` changes no part that is only a line, because nobody
    ///   could find it again.
    public mutating func setStroke(_ color: DrawingColor) {
        style.stroke = color
        let parts = changeable.filter { !(color == .none && ($0.ends != nil || $0.fill == DrawingColor.none)) }, theme = theme
        change(as: "stroke") { drawing, _ in for part in parts { drawing.setColor(color, for: .stroke, of: part.id, theme: theme) } }
    }

    /// Changes how wide the line of the selected parts is, and of the next one.
    ///
    /// - Parameter width: The width.
    public mutating func setLineWidth(_ width: Double) {
        guard width.isFinite, width > 0 else { return }
        style.lineWidth = width
        let parts = selectedParts.filter { !$0.isLocked && $0.lineWidth != nil && $0.kind != .sealed && $0.kind != .group }
        change(as: "width") { drawing, _ in for part in parts { drawing.setLineWidth(width, of: part.id) } }
    }

    /// Changes the words of the selected text. What the owner types is one step for Undo.
    ///
    /// - Parameter words: The words.
    public mutating func setWords(_ words: String) {
        guard let part = onlyPart, part.canChangeWords, !part.isLocked else { return }
        change(as: "words") { drawing, _ in drawing.setWords(words, of: part.id) }
    }

    /// Changes the description for people who can't see the drawing. What the owner types is one step for Undo.
    ///
    /// - Parameter description: The description.
    public mutating func setDescription(_ description: String) {
        change(as: "description", needsPart: false) { drawing, _ in drawing.description = description }
    }

    /// Says whether the drawing is only decoration.
    ///
    /// - Parameter isDecorative: Whether it is. The description stays until ``finished``, for a second thought.
    public mutating func setDecorative(_ isDecorative: Bool) {
        guard isDecorative != self.isDecorative else { return }
        cancel()
        keep()
        lastChange = nil
        self.isDecorative = isDecorative
    }

    // MARK: - Undo

    /// Whether there is a change to take back.
    public var canUndo: Bool { !past.isEmpty }
    /// Whether there is a change to make again.
    public var canRedo: Bool { !future.isEmpty }

    /// Takes the last change back.
    public mutating func undo() {
        cancel()
        guard let step = past.popLast() else { return }
        future.append(now)
        restore(step)
    }

    /// Makes the change again that Undo took back.
    public mutating func redo() {
        cancel()
        guard let step = future.popLast() else { return }
        past.append(now)
        restore(step)
    }

    private var now: Step { Step(drawing: drawing, isDecorative: isDecorative, selection: selection) }

    private mutating func restore(_ step: Step) {
        (drawing, isDecorative, selection, lastChange) = (step.drawing, step.isDecorative, step.selection, nil)
    }

    private mutating func keep() {
        past.append(now)
        if past.count > Self.maximumSteps { past.removeFirst() }
        future = []
    }

    /// Changes the drawing, as one step for Undo. Nothing is kept when the drawing stays the same.
    ///
    /// - Parameters:
    ///   - name: The next change with the same name joins this step.
    ///   - needsPart: Whether there is nothing to do without a selected part that isn't locked.
    ///   - edit: The change. It gets the selected parts that aren't locked.
    private mutating func change(as name: String? = nil, needsPart: Bool = true, _ edit: (inout SVGDrawing, [Int]) -> Void) {
        cancel()
        let free = free
        guard !needsPart || !free.isEmpty else { return }
        var new = drawing
        edit(&new, free)
        guard new != drawing else { return }
        if name == nil || name != lastChange { keep() }
        lastChange = name
        drawing = new
    }

    // MARK: - Shapes

    /// Adds a part and selects it.
    ///
    /// - Returns: The part when it is a text.
    private mutating func add(_ shape: DrawingShape) -> Int? {
        keep()
        lastChange = nil
        let id = drawing.add(shape, style: style, theme: theme)
        drawing.useTheme(theme)
        selection = [id]
        // A sketch has many lines, and each one is a part.
        if tool != .freehand { tool = .select }
        if case .words = shape { return id }
        return nil
    }

    private func shape(from drag: Drag, _ keys: Keys) -> DrawingShape? {
        let point = drag.points[drag.points.count - 1]
        let isFree = keys.contains(.command), start = isFree ? drag.start : onGrid(drag.start)
        var end = isFree ? point : onGrid(point)
        func box() -> CGRect {
            if keys.contains(.shift) {
                let side = max(abs(end.x - start.x), abs(end.y - start.y))
                end = CGPoint(x: start.x + (end.x < start.x ? -side : side), y: start.y + (end.y < start.y ? -side : side))
            }
            return CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: max(abs(end.x - start.x), smallest), height: max(abs(end.y - start.y), smallest))
        }
        if keys.contains(.shift), tool == .line || tool == .arrow { end = level(end, from: start) }
        switch tool {
        case .select, .words: return nil
        case .rectangle: return .rectangle(box())
        case .ellipse: return .ellipse(box())
        case .line: return .line(from: start, to: end)
        case .arrow: return .arrow(from: start, to: end)
        case .freehand: return .freehand(drag.points)
        }
    }

    private mutating func resize(_ handle: Handle, from box: CGRect, to point: CGPoint, _ keys: Keys) {
        guard let part = onlyPart else { return }
        if let ends = part.ends {
            let isStart = handle == .start, other = isStart ? ends[1] : ends[0]
            let point = keys.contains(.shift) ? level(point, from: other) : point
            return drawing.setEnds(of: part.id, start: isStart ? point : other, end: isStart ? other : point)
        }
        // The corner on the other side stays where it is.
        let isLeft = handle == .topLeft || handle == .bottomLeft, isTop = handle == .topLeft || handle == .topRight
        let fixed = CGPoint(x: isLeft ? box.maxX : box.minX, y: isTop ? box.maxY : box.minY)
        var width = max(isLeft ? fixed.x - point.x : point.x - fixed.x, smallest), height = max(isTop ? fixed.y - point.y : point.y - fixed.y, smallest)
        if (keys.contains(.shift) || part.kind == .text), box.width > 0, box.height > 0 {
            let scale = max(width / box.width, height / box.height)
            (width, height) = (box.width * scale, box.height * scale)
        }
        drawing.resize(part.id, from: box, to: CGRect(x: isLeft ? fixed.x - width : fixed.x, y: isTop ? fixed.y - height : fixed.y, width: width, height: height))
    }

    /// The smallest side that the pointer can make, so that it can take the part again.
    private var smallest: Double { 6 * drawing.unit }

    private func onGrid(_ number: Double) -> Double {
        let step = 5 * drawing.unit
        return (number / step).rounded() * step
    }

    private func onGrid(_ point: CGPoint) -> CGPoint { CGPoint(x: onGrid(point.x), y: onGrid(point.y)) }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }

    /// The point turned around `start`, to the next eighth of a circle.
    private func level(_ point: CGPoint, from start: CGPoint) -> CGPoint {
        let eighth = Double.pi / 4, angle = (atan2(point.y - start.y, point.x - start.x) / eighth).rounded() * eighth, length = distance(start, point)
        return CGPoint(x: start.x + length * cos(angle), y: start.y + length * sin(angle))
    }
}

extension SVGDrawing {
    /// As ``DrawingEditor/canvas(isDark:)``.
    func canvas(theme: DrawingTheme, isDark: Bool) -> String {
        func color(_ element: inout SVGElement) {
            for use in DrawingColor.Use.allCases {
                if let role = DrawingColor.role(of: element, for: use) { element[use.rawValue] = theme.hex(.theme(role), isDark: isDark) }
            }
            for index in element.children.indices {
                guard case .element(var child) = element.children[index] else { continue }
                color(&child)
                element.children[index] = .element(child)
            }
        }
        let ids = Set(parts.map(\.id))
        var root = document.root
        color(&root)
        // The view gives the drawing another size, and without an area its parts would keep theirs.
        if root["viewBox"] == nil { root["viewBox"] = "0 0 \(viewBox.width) \(viewBox.height)" }
        root.children = root.children.compactMap { node in
            guard case .element(let element) = node else { return node }
            // The style follows the Mac's own dark mode, and the sheet has a switch.
            if DrawingTheme.isOurs(element) { return nil }
            return ids.contains(element.id) ? .element(SVGElement("g", ["data-part": String(element.id)], children: [node])) : node
        }
        return SVGDocument(root: root).source
    }
}
