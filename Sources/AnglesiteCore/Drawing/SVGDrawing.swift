import Foundation

/// A drawing that is open in the editor: an SVG file as a list of parts, the one at the back first.
///
/// A part is an element directly in `<svg>` that a visitor sees. Each change edits only the elements of the
/// parts that it is for. A part that the editor doesn't know stays as it is in the file, and can be moved,
/// deleted and given another place in the order.
public struct SVGDrawing: Sendable, Equatable {
    /// What a part is.
    public enum Kind: Sendable, Equatable {
        case rectangle, ellipse, circle, line, arrow, text, group
        /// A line or a shape with points: drawn by hand here, or a path from another program.
        case shape
        /// An element that the editor doesn't know.
        case sealed
    }

    /// One part.
    public struct Part: Identifiable, Sendable, Equatable {
        /// Identifies the part while the drawing is open. Undo and a new order don't change it.
        public let id: Int
        public let kind: Kind
        /// The words in it.
        public let words: String
        /// Whether ``SVGDrawing/setWords(_:of:)`` can change the words: a text with no formats in it.
        public let canChangeWords: Bool
        /// Whether ``SVGDrawing/setColor(_:for:of:theme:)`` has an effect. A style of the file's own can decide the color.
        public let canChangeColors: Bool
        /// Its color inside, and `nil` when the file says it in a way that the editor doesn't know.
        public let fill: DrawingColor?
        /// The color of its line, and `nil` as for ``fill``.
        public let stroke: DrawingColor?
        /// How wide its line is, and `nil` as for ``fill``.
        public let lineWidth: Double?
        /// Both ends of a line, or of an arrow that this editor made.
        public let ends: [CGPoint]?
        /// Whether the owner locked it, so that no change is an accident.
        public let isLocked: Bool
    }

    private(set) var document: SVGDocument
    private var nextID = 1

    /// The elements that the editor can change, and with them all that a visitor sees.
    private static let known: Set<String> = ["rect", "ellipse", "circle", "line", "path", "polygon", "polyline", "text", "g"]
    /// Elements that draw nothing where they are.
    private static let hidden: Set<String> = [
        "defs", "style", "title", "desc", "metadata", "linearGradient", "radialGradient", "clipPath", "mask", "filter", "pattern", "marker", "symbol", "view",
    ]

    /// Opens a file. Make a file from outside the site safe first, with ``SVGCleaner``.
    ///
    /// - Parameter document: The file.
    public init(_ document: SVGDocument) {
        self.document = document
        for index in document.root.children.indices { number(at: index) }
    }

    /// Makes an empty drawing.
    ///
    /// - Parameter size: Its size. The page shows it as wide as its column.
    public init(size: CGSize) {
        let numbers = DrawingNumbers(for: CGRect(origin: .zero, size: size))
        let root = SVGElement("svg", ["xmlns": SVGCleaner.svgNamespace, "viewBox": "0 0 \(numbers.text(size.width)) \(numbers.text(size.height))"], children: [.text("\n")])
        self.init(SVGDocument(root: root))
    }

    /// The file's text.
    public var svg: String { document.source }

    /// The area that the page shows.
    public var viewBox: CGRect {
        let box = (document.root["viewBox"] ?? "").split(whereSeparator: { $0.isWhitespace || $0 == "," }).compactMap { Double($0) }
        if box.count == 4, box.allSatisfy(\.isFinite), box[2] > 0, box[3] > 0 { return CGRect(x: box[0], y: box[1], width: box[2], height: box[3]) }
        // A browser's own size for a picture that says none.
        func side(_ name: String, _ standard: Double) -> Double {
            document.root[name].flatMap { Double($0.hasSuffix("px") ? String($0.dropLast(2)) : $0) }.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? standard
        }
        return CGRect(x: 0, y: 0, width: side("width", 300), height: side("height", 150))
    }

    /// The description for people who can't see the drawing, which the file keeps for the next page that
    /// shows it. An empty one removes it.
    public var description: String {
        get { document.root.elements.first { $0.name == "desc" }?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        set {
            guard newValue != description else { return }
            guard !newValue.isEmpty else { return removeChildren { $0.name == "desc" } }
            let words: [SVGNode] = [.text(SVGText.escaped(newValue))]
            if let old = document.root.elements.first(where: { $0.name == "desc" }) { change(old.id) { $0.children = words } }
            else { insertFirst(SVGElement("desc", children: words)) }
        }
    }

    /// The parts, the one at the back first.
    public var parts: [Part] { document.root.elements.filter(Self.isPart).map(part) }

    /// Whether the drawing has a style or a name of its own. In a page, those could change the page or get
    /// mixed up with another drawing's, so the page shows such a file as a picture.
    public var hasItsOwnStyles: Bool {
        func has(_ element: SVGElement) -> Bool {
            element["id"] != nil || (element.name == "style" && !DrawingTheme.isOurs(element)) || element.elements.contains(where: has)
        }
        return has(document.root)
    }

    // MARK: - Changes

    /// Adds a part at the front.
    ///
    /// - Parameters:
    ///   - shape: What the tool made.
    ///   - style: Its colors and the width of its line.
    ///   - theme: The site's colors.
    /// - Returns: The new part's identifier.
    @discardableResult
    public mutating func add(_ shape: DrawingShape, style: DrawingShape.Style = .init(), theme: DrawingTheme) -> Int {
        insert([.element(shape.element(style: style, theme: theme, numbers: numbers, unit: unit))], at: frontIndex)[0]
    }

    /// Deletes parts.
    ///
    /// - Parameter ids: The parts.
    public mutating func delete(_ ids: Set<Int>) { removeChildren { ids.contains($0.id) } }

    /// Puts a copy of each part at the front, a little to the right and below.
    ///
    /// - Parameter ids: The parts.
    /// - Returns: The copies, in the order of the parts.
    public mutating func duplicate(_ ids: Set<Int>) -> [Int] {
        let numbers = numbers, distance = 20 * unit
        return insert(document.root.elements.filter { ids.contains($0.id) }.map { element in
            var copy = element
            Self.move(&copy, x: distance, y: distance, numbers)
            // A name is for one part only, and nothing in the file points to the copy.
            copy["id"] = nil
            copy.classes.removeAll { $0 == Self.lockedClass }
            return .element(copy)
        }, at: frontIndex)
    }

    /// Moves parts.
    ///
    /// - Parameters:
    ///   - ids: The parts.
    ///   - x: How far to the right.
    ///   - y: How far down.
    public mutating func move(_ ids: Set<Int>, x: Double, y: Double) {
        guard x.isFinite, y.isFinite, x != 0 || y != 0 else { return }
        let numbers = numbers
        for id in ids { change(id) { Self.move(&$0, x: x, y: y, numbers) } }
    }

    /// Gives a part another size and place.
    ///
    /// - Parameters:
    ///   - id: The part.
    ///   - old: Its box now, as the browser measures it.
    ///   - new: The box that it gets. A text keeps its proportions.
    public mutating func resize(_ id: Int, from old: CGRect, to new: CGRect) {
        guard [new.minX, new.minY, new.width, new.height].allSatisfy(\.isFinite), new.width > 0, new.height > 0 else { return }
        let numbers = numbers
        change(id) { Self.resize(&$0, from: old, to: new, numbers) }
    }

    /// Moves the ends of a line or an arrow.
    ///
    /// - Parameters:
    ///   - id: The part.
    ///   - start: Where it starts.
    ///   - end: Where it ends. An arrow's head is here.
    public mutating func setEnds(of id: Int, start: CGPoint, end: CGPoint) {
        let numbers = numbers
        change(id) { element in
            guard DrawingShape.ends(of: element, numbers) != nil else { return }
            DrawingShape.write([start, end], to: &element, numbers)
        }
    }

    /// Changes the words of a text.
    ///
    /// - Parameters:
    ///   - words: The new words.
    ///   - id: The part.
    public mutating func setWords(_ words: String, of id: Int) {
        change(id) { element in
            guard Self.isPlainText(element) else { return }
            element.children = [.text(SVGText.escaped(words))]
        }
    }

    /// Changes how wide the line of a part is.
    ///
    /// - Parameters:
    ///   - width: The width.
    ///   - id: The part.
    public mutating func setLineWidth(_ width: Double, of id: Int) {
        guard width.isFinite, width > 0 else { return }
        let numbers = numbers
        change(id) { element in
            let arrow = element.name == "path" ? DrawingShape.ends(of: element, numbers) : nil
            element["stroke-width"] = numbers.text(width)
            if let arrow { DrawingShape.write(arrow, to: &element, numbers) }
        }
    }

    /// Changes a color of a part.
    ///
    /// - Parameters:
    ///   - color: The color.
    ///   - use: Inside, or the line.
    ///   - id: The part.
    ///   - theme: The site's colors, for the copy that other programs show.
    public mutating func setColor(_ color: DrawingColor, for use: DrawingColor.Use, of id: Int, theme: DrawingTheme) {
        let root = document.root
        change(id) { element in
            guard Self.canChangeColors(element, in: root) else { return }
            theme.set(color, for: use, of: &element)
        }
        useTheme(theme)
    }

    /// Writes the site's colors into the parts that have a color of the theme, for programs that don't know
    /// the site. Does nothing when they are there already.
    ///
    /// - Parameter theme: The site's colors.
    public mutating func useTheme(_ theme: DrawingTheme) {
        var used = Set<String>()
        theme.update(&document.root, used: &used)
        let style = theme.darkStyle(for: used)
        let old = document.root.elements.first(where: DrawingTheme.isOurs)
        guard style != old?.text else { return }
        removeChildren(where: DrawingTheme.isOurs)
        if let style { insertFirst(SVGElement("style", children: [.text(style)])) }
    }

    // MARK: - Order and groups

    /// How far a part goes in the order.
    public enum Step: Sendable {
        case forward, toFront, backward, toBack
    }

    /// Gives parts another place in the order. Their order between them stays.
    ///
    /// - Parameters:
    ///   - ids: The parts.
    ///   - step: How far they go.
    /// - Returns: Whether the order changed.
    @discardableResult
    public mutating func reorder(_ ids: Set<Int>, _ step: Step) -> Bool {
        let old = parts.map(\.id)
        var order = old
        switch step {
        case .toFront: order = old.filter { !ids.contains($0) } + old.filter(ids.contains)
        case .toBack: order = old.filter(ids.contains) + old.filter { !ids.contains($0) }
        // The first one goes first, and each waits behind one that can't go on.
        case .forward:
            for place in order.indices.dropLast().reversed() where ids.contains(order[place]) && !ids.contains(order[place + 1]) { order.swapAt(place, place + 1) }
        case .backward:
            for place in order.indices.dropFirst() where ids.contains(order[place]) && !ids.contains(order[place - 1]) { order.swapAt(place, place - 1) }
        }
        guard order != old else { return false }
        // The parts change places, and the space between them stays: only the moved lines change in Git.
        let places = old.compactMap(index), elements = order.compactMap(index).map { document.root.children[$0] }
        for (place, element) in zip(places, elements) { document.root.children[place] = element }
        return true
    }

    /// Locks parts, or unlocks them. The file keeps this as a class, which changes nothing that a visitor sees.
    ///
    /// - Parameters:
    ///   - isLocked: Whether they get locked.
    ///   - ids: The parts.
    public mutating func setLocked(_ isLocked: Bool, _ ids: Set<Int>) {
        for id in ids {
            change(id) { element in
                element.classes = element.classes.filter { $0 != Self.lockedClass } + (isLocked ? [Self.lockedClass] : [])
            }
        }
    }

    private static let lockedClass = "is-locked"

    /// Turns a part over, as in a mirror that stands in its middle.
    ///
    /// - Parameters:
    ///   - id: The part.
    ///   - axis: The direction in which left and right, or top and bottom, change places.
    ///   - box: Its box now, as the browser measures it.
    public mutating func flip(_ id: Int, _ axis: DrawingEditor.Axis, in box: CGRect) {
        guard [box.minX, box.minY, box.width, box.height].allSatisfy(\.isFinite) else { return }
        let numbers = numbers
        change(id) { Self.flip(&$0, axis, in: box, numbers) }
    }

    /// Puts parts in one group, at the place of the one that is most to the front.
    ///
    /// - Parameter ids: At least two parts.
    /// - Returns: The group, or `nil` for fewer parts.
    public mutating func group(_ ids: Set<Int>) -> Int? {
        let members = document.root.elements.filter { ids.contains($0.id) && Self.isPart($0) }
        guard members.count > 1, let last = index(of: members[members.count - 1].id) else { return nil }
        let group = SVGElement("g", children: members.flatMap { [.text("\n    "), .element($0)] } + [.text("\n  ")])
        let id = insert([.element(group)], at: last + 1)[0]
        removeChildren { ids.contains($0.id) }
        return id
    }

    /// Takes a group apart.
    ///
    /// - Parameter id: The group.
    /// - Returns: The parts that were in it, or `nil` when the group says more than where they are, for example
    ///   an opacity for all of them together, or what they show. It stays a group then.
    public mutating func ungroup(_ id: Int) -> [Int]? {
        guard let index = index(of: id), case .element(let group) = document.root.children[index], group.name == "g",
              group.attributes.allSatisfy({ $0.name == "transform" }),
              !group.elements.contains(where: { $0.name == "title" || $0.name == "desc" }) else { return nil }
        let numbers = numbers
        let members = group.children.filter { !$0.isSpace }.map { node in
            // What isn't drawn where it is, such as a clip, moves with the part that uses it.
            guard case .element(var member) = node, Self.isPart(member), let transform = group["transform"] else { return node }
            if let (x, y, rest) = Self.leadingMove(transform), rest.isEmpty { Self.move(&member, x: x, y: y, numbers) }
            else { member["transform"] = [transform, member["transform"] ?? ""].filter { !$0.isEmpty }.joined(separator: " ") }
            return .element(member)
        }
        let new = insert(members, at: index + 1)
        removeChildren { $0.id == id }
        return parts.map(\.id).filter(new.contains)
    }

    // MARK: - Elements

    private func part(_ element: SVGElement) -> Part {
        let canChangeColors = Self.canChangeColors(element, in: document.root)
        let words = element.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return Part(
            id: element.id, kind: kind(of: element), words: words, canChangeWords: Self.isPlainText(element), canChangeColors: canChangeColors,
            fill: canChangeColors ? DrawingColor(element, for: .fill, in: document.root) : nil,
            stroke: canChangeColors ? DrawingColor(element, for: .stroke, in: document.root) : nil,
            lineWidth: lineWidth(of: element), ends: DrawingShape.ends(of: element, numbers), isLocked: element.classes.contains(Self.lockedClass))
    }

    private var numbers: DrawingNumbers { DrawingNumbers(for: viewBox) }

    /// The size of the tools' own measures in this drawing: 1 in one that is 800 wide.
    public var unit: Double { max(viewBox.width, viewBox.height) / 800 }

    private func lineWidth(of element: SVGElement) -> Double? {
        if element["stroke-width"] == nil, document.root["style"]?.contains("stroke-width") == true { return nil }
        return DrawingNumbers.read(element["stroke-width"] == nil ? document.root : element, "stroke-width", else: 1)
    }

    private static func isPart(_ element: SVGElement) -> Bool { !hidden.contains(element.name) && !element.name.contains(":") }

    private func kind(of element: SVGElement) -> Kind {
        switch element.name {
        case "rect": .rectangle
        case "ellipse": .ellipse
        case "circle": .circle
        case "line": .line
        case "text": .text
        case "g": .group
        case "path": DrawingShape.ends(of: element, numbers) == nil ? .shape : .arrow
        case "polygon", "polyline": .shape
        default: .sealed
        }
    }

    private static func isPlainText(_ element: SVGElement) -> Bool {
        element.name == "text" && element.children.allSatisfy { if case .text = $0 { true } else { false } }
    }

    private static func canChangeColors(_ element: SVGElement, in root: SVGElement) -> Bool {
        guard known.contains(element.name), element.name != "g", element["style"]?.contains(#/(?i:fill|stroke)/#) != true else { return false }
        // A style sheet wins over an attribute, and its rules can name elements or classes.
        return !root.elements.contains { $0.name == "style" && !DrawingTheme.isOurs($0) || $0.name == "defs" && $0.elements.contains { $0.name == "style" } }
    }

    private mutating func change(_ id: Int, _ edit: (inout SVGElement) -> Void) {
        guard let index = index(of: id), case .element(var element) = document.root.children[index] else { return }
        edit(&element)
        document.root.children[index] = .element(element)
    }

    private func index(of id: Int) -> Int? {
        document.root.children.firstIndex { if case .element(let element) = $0 { element.id == id } else { false } }
    }

    private mutating func number(at index: Int) {
        guard case .element(var element) = document.root.children[index] else { return }
        element.id = nextID
        nextID += 1
        document.root.children[index] = .element(element)
    }

    /// Where a new part goes: after all others, and before the space in front of `</svg>`.
    private var frontIndex: Int {
        let children = document.root.children
        return children.last?.isSpace == true ? children.count - 1 : children.count
    }

    /// Puts each node on a line of its own.
    ///
    /// - Returns: The numbers of the elements.
    private mutating func insert(_ nodes: [SVGNode], at index: Int) -> [Int] {
        var index = index, ids: [Int] = []
        for node in nodes {
            document.root.children.insert(contentsOf: [.text("\n  "), node], at: index)
            if case .element = node {
                number(at: index + 1)
                ids.append(nextID - 1)
            }
            index += 2
        }
        return ids
    }

    private mutating func insertFirst(_ element: SVGElement) {
        // The description comes first, then the style.
        let first = element.name == "desc" ? 0 : (document.root.children.firstIndex { if case .element(let e) = $0 { e.name == "desc" } else { false } }.map { $0 + 1 } ?? 0)
        _ = insert([.element(element)], at: first)
    }

    /// Removes elements with the space before them.
    private mutating func removeChildren(where isRemoved: (SVGElement) -> Bool) {
        var kept: [SVGNode] = []
        for child in document.root.children {
            if case .element(let element) = child, isRemoved(element) {
                if kept.last?.isSpace == true { kept.removeLast() }
            } else {
                kept.append(child)
            }
        }
        document.root.children = kept
    }
}

// MARK: - Geometry

extension SVGDrawing {
    fileprivate static func move(_ element: inout SVGElement, x: Double, y: Double, _ numbers: DrawingNumbers) {
        if change(&element, { $0 + x }, { $0 + y }, scaleX: 1, scaleY: 1, numbers) { return }
        let (oldX, oldY, rest) = leadingMove(element["transform"] ?? "") ?? (0, 0, element["transform"] ?? "")
        element["transform"] = ["translate(\(numbers.text(oldX + x)) \(numbers.text(oldY + y)))", rest].filter { !$0.isEmpty }.joined(separator: " ")
    }

    fileprivate static func resize(_ element: inout SVGElement, from old: CGRect, to new: CGRect, _ numbers: DrawingNumbers) {
        // A level line has no height, and there is nothing to make larger.
        var scaleX = old.width > numbers.step ? new.width / old.width : 1, scaleY = old.height > numbers.step ? new.height / old.height : 1
        if element.name == "text" {
            // The side that changed more decides.
            let scale = abs(new.height - old.height) * old.width > abs(new.width - old.width) * old.height ? scaleY : scaleX
            (scaleX, scaleY) = (scale, scale)
        }
        let x = { (old.minX, new.minX, scaleX) }(), y = { (old.minY, new.minY, scaleY) }()
        if change(&element, { x.1 + ($0 - x.0) * x.2 }, { y.1 + ($0 - y.0) * y.2 }, scaleX: scaleX, scaleY: scaleY, numbers) { return }
        func scale(_ scale: Double) -> String { String((scale * 10_000).rounded() / 10_000) }
        element["transform"] = [
            "translate(\(numbers.text(new.minX - old.minX * scaleX)) \(numbers.text(new.minY - old.minY * scaleY)))",
            "scale(\(scale(scaleX)) \(scale(scaleY)))", element["transform"] ?? "",
        ].filter { !$0.isEmpty }.joined(separator: " ")
    }

    fileprivate static func flip(_ element: inout SVGElement, _ axis: DrawingEditor.Axis, in box: CGRect, _ numbers: DrawingNumbers) {
        let isLevel = axis == .horizontal, sum: Double = isLevel ? box.minX + box.maxX : box.minY + box.maxY
        let x = { (x: Double) in isLevel ? sum - x : x }, y = { (y: Double) in isLevel ? y : sum - y }
        // These have a side and not only places, and no side looks different in a mirror.
        let isEven = ["rect", "ellipse", "circle"].contains(element.name)
        if isEven ? element["transform"] == nil && !usesAnotherPart(element) : change(&element, x, y, scaleX: 1, scaleY: 1, numbers) { return }
        let scale = isLevel ? "scale(-1 1)" : "scale(1 -1)", old = element["transform"] ?? ""
        // A second flip takes the first one away.
        if let (oldX, oldY, rest) = leadingMove(old), rest.hasPrefix(scale) {
            let rest = rest.dropFirst(scale.count).trimmingCharacters(in: .whitespaces)
            let (moveX, moveY) = (isLevel ? sum - oldX : oldX, isLevel ? oldY : sum - oldY)
            let move = "translate(\(numbers.text(moveX)) \(numbers.text(moveY)))", isMove = abs(moveX) >= numbers.step || abs(moveY) >= numbers.step
            let new = [isMove ? move : "", rest].filter { !$0.isEmpty }.joined(separator: " ")
            element["transform"] = new.isEmpty ? nil : new
        } else {
            element["transform"] = ["translate(\(numbers.text(isLevel ? sum : 0)) \(numbers.text(isLevel ? 0 : sum)))", scale, old]
                .filter { !$0.isEmpty }.joined(separator: " ")
        }
    }

    /// Changes the numbers of an element, so that the file stays as a person would write it.
    ///
    /// - Returns: `false`, and no change, when only a `transform` is right: with percentages, relative path
    ///   commands, letters that have their own places, or a clip or a gradient, which has its own place too.
    private static func change(
        _ element: inout SVGElement, _ x: (Double) -> Double, _ y: (Double) -> Double, scaleX: Double, scaleY: Double, _ numbers: DrawingNumbers
    ) -> Bool {
        guard element["transform"] == nil, !usesAnotherPart(element) else { return false }
        var new: [(String, String)] = []
        func set(_ name: String, _ change: (Double) -> Double) -> Bool {
            guard let value = DrawingNumbers.read(element, name) else { return false }
            let changed = change(value)
            if changed != value { new.append((name, numbers.text(changed))) }
            return true
        }
        let isSameSize = scaleX == 1 && scaleY == 1
        func size(_ name: String, _ scale: Double) -> Bool { isSameSize || set(name) { $0 * scale } }
        var isDone = false
        switch element.name {
        case "rect":
            isDone = set("x", x) && set("y", y) && size("width", scaleX) && size("height", scaleY)
        case "ellipse":
            isDone = set("cx", x) && set("cy", y) && size("rx", scaleX) && size("ry", scaleY)
        case "circle":
            guard abs(scaleX - scaleY) < 0.001 else {
                guard let radius = DrawingNumbers.read(element, "r") else { return false }
                var ellipse = element.renamed("ellipse")
                ellipse["r"] = nil
                ellipse["rx"] = numbers.text(radius)
                ellipse["ry"] = numbers.text(radius)
                guard change(&ellipse, x, y, scaleX: scaleX, scaleY: scaleY, numbers) else { return false }
                element = ellipse
                return true
            }
            isDone = set("cx", x) && set("cy", y) && size("r", scaleX)
        case "line":
            isDone = set("x1", x) && set("y1", y) && set("x2", x) && set("y2", y)
        case "text":
            let hasPlacedLetters = element.elements.contains { child in ["x", "y"].contains { child[$0] != nil } }
            guard !hasPlacedLetters, isSameSize || element["font-size"] != nil, element["textLength"] == nil else { return false }
            isDone = set("x", x) && set("y", y) && (isSameSize || set("font-size") { max($0 * scaleX, numbers.step) })
        case "path":
            // The head of an arrow keeps its form when the arrow gets longer.
            if !isSameSize, let ends = DrawingShape.ends(of: element, numbers) {
                DrawingShape.write(ends.map { CGPoint(x: x($0.x), y: y($0.y)) }, to: &element, numbers)
                return true
            }
            guard let path = DrawingShape.changedPath(element["d"] ?? "", x, y, numbers) else { return false }
            new.append(("d", path))
            isDone = true
        case "polygon", "polyline":
            guard let points = DrawingShape.changedPath(element["points"] ?? "", x, y, numbers) else { return false }
            new.append(("points", points))
            isDone = true
        default: break
        }
        guard isDone else { return false }
        for (name, value) in new { element[name] = value }
        return true
    }

    /// Whether the element, or one in it, has a gradient, a clip or something else from `<defs>`.
    private static func usesAnotherPart(_ element: SVGElement) -> Bool {
        element.attributes.contains { $0.value.contains(#/(?i)url\(/#) } || element.elements.contains(where: usesAnotherPart)
    }

    /// The `translate()` that a transform starts with, and what is after it.
    fileprivate static func leadingMove(_ transform: String) -> (x: Double, y: Double, rest: String)? {
        guard let match = transform.firstMatch(of: #/^\s*translate\(\s*(?<x>[-\d.]+)(?:[\s,]+(?<y>[-\d.]+))?\s*\)\s*(?<rest>[\s\S]*)$/#),
              let x = Double(match.output.x), let y = match.output.y.map({ Double($0) }) ?? 0 else { return nil }
        return (x, y, String(match.output.rest))
    }
}
