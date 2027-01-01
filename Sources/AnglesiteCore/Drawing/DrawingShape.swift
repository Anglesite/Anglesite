import Foundation

/// What a drawing tool makes, for ``SVGDrawing/add(_:style:theme:)``.
public enum DrawingShape: Sendable, Equatable {
    /// A rectangle with corners that are a little round.
    case rectangle(CGRect)
    /// An ellipse, or a circle in a square box.
    case ellipse(CGRect)
    case line(from: CGPoint, to: CGPoint)
    /// An arrow. Its head is at `to`.
    case arrow(from: CGPoint, to: CGPoint)
    /// A line that was drawn by hand: where the pointer was. Points that are close together are left out,
    /// and the line is round between the others.
    case freehand([CGPoint])
    /// A line of text. `at` is the left end of the line that the letters stand on.
    case words(String, at: CGPoint, size: Double)

    /// How a new part looks. A text has the theme's color for text, and no line.
    public struct Style: Sendable, Equatable {
        public var fill: DrawingColor
        public var stroke: DrawingColor
        public var lineWidth: Double

        /// Makes a style.
        ///
        /// - Parameters:
        ///   - fill: The color inside. A line and an arrow have none.
        ///   - stroke: The color of the line.
        ///   - lineWidth: How wide the line is.
        public init(fill: DrawingColor = .theme(.surface), stroke: DrawingColor = .theme(.text), lineWidth: Double = 4) {
            (self.fill, self.stroke, self.lineWidth) = (fill, stroke, lineWidth)
        }

        /// The same style for a part that is only a line. One with no color would be invisible.
        fileprivate var line: Style { Style(fill: .none, stroke: stroke == .none ? .theme(.text) : stroke, lineWidth: lineWidth) }
    }

    /// The element for the file.
    ///
    /// - Parameter unit: One pixel of a drawing that is 800 wide, in the drawing's own measure.
    func element(style: Style, theme: DrawingTheme, numbers: DrawingNumbers, unit: Double) -> SVGElement {
        func text(_ number: Double) -> String { numbers.text(number) }
        var element: SVGElement
        var style = style
        switch self {
        case .rectangle(let box):
            element = SVGElement("rect", ["x": text(box.minX), "y": text(box.minY), "width": text(box.width), "height": text(box.height), "rx": text(6 * unit)])
        case .ellipse(let box):
            element = SVGElement("ellipse", ["cx": text(box.midX), "cy": text(box.midY), "rx": text(box.width / 2), "ry": text(box.height / 2)])
        case .line(let start, let end):
            element = SVGElement("line", ["x1": text(start.x), "y1": text(start.y), "x2": text(end.x), "y2": text(end.y), "stroke-linecap": "round"])
            style = style.line
        // An arrow is one path with no name in it: a `<marker>` needs a name, and two drawings in one page
        // could have the same one.
        case .arrow(let start, let end):
            let path = Self.arrowPath(from: start, to: end, lineWidth: style.lineWidth, numbers)
            element = SVGElement("path", ["d": path, "stroke-linecap": "round", "stroke-linejoin": "round"])
            style = style.line
        case .freehand(let points):
            element = SVGElement("path", ["d": Self.smoothPath(points, distance: 5 * unit, numbers), "stroke-linecap": "round", "stroke-linejoin": "round"])
            style = style.line
        case .words(let words, let start, let size):
            element = SVGElement(
                "text", ["x": text(start.x), "y": text(start.y), "font-size": text(size), "font-family": "system-ui, sans-serif"],
                children: [.text(SVGText.escaped(words))])
            theme.set(.theme(.text), for: .fill, of: &element)
            return element
        }
        theme.set(style.fill, for: .fill, of: &element)
        theme.set(style.stroke, for: .stroke, of: &element)
        element["stroke-width"] = text(style.lineWidth)
        return element
    }
}

/// How a drawing writes its numbers.
struct DrawingNumbers: Sendable, Equatable {
    /// How many digits come after the point. A screen shows nothing smaller, also when a small icon is as
    /// wide as the page.
    let decimals: Int

    init(for viewBox: CGRect) {
        let size = max(viewBox.width, viewBox.height)
        decimals = min(max(Int(log10(8000 / size).rounded(.up)), 1), 6)
    }

    /// The smallest step that it writes.
    var step: Double { pow(10, -Double(decimals)) }

    func text(_ number: Double) -> String {
        let factor = pow(10, Double(decimals)), rounded = (number * factor).rounded() / factor
        guard rounded.isFinite, abs(rounded) < 1e9 else { return "0" }
        if rounded == rounded.rounded() { return String(Int(rounded)) }
        // `String` would write a very small number as "1e-05".
        var text = String(format: "%.\(decimals)f", locale: Locale(identifier: "en_US_POSIX"), rounded)
        while text.hasSuffix("0") { text.removeLast() }
        return text
    }

    /// An attribute as a plain number, `missing` when it isn't there, and `nil` for one with a unit or a percentage.
    static func read(_ element: SVGElement, _ name: String, else missing: Double = 0) -> Double? {
        guard let value = element[name] else { return missing }
        return Double(value.trimmingCharacters(in: .whitespaces)).flatMap { $0.isFinite ? $0 : nil }
    }
}

// MARK: - Lines and arrows

extension DrawingShape {
    /// Both ends of a line, or of an arrow that this editor made. `nil` for one with a `transform`, which is
    /// drawn in another place than its numbers say.
    static func ends(of element: SVGElement, _ numbers: DrawingNumbers) -> [CGPoint]? {
        guard element["transform"] == nil else { return nil }
        if element.name == "line" {
            let values = ["x1", "y1", "x2", "y2"].compactMap { DrawingNumbers.read(element, $0) }
            return values.count == 4 ? [CGPoint(x: values[0], y: values[1]), CGPoint(x: values[2], y: values[3])] : nil
        }
        // From the start to the tip, then over the tip from one wing to the other. Another program's arrow
        // can have the same commands and a different head, and that one stays as it is.
        guard element.name == "path", let commands = commands(element["d"] ?? ""), isArrow(commands), let width = lineWidth(of: element) else { return nil }
        let ends = commands[..<2].map { CGPoint(x: $0.numbers[0].value, y: $0.numbers[1].value) }
        let own = Self.commands(arrowPath(from: ends[0], to: ends[1], lineWidth: width, numbers)) ?? []
        // A move rounds each number once more.
        let isOwn = zip(commands, own).allSatisfy { zip($0.numbers, $1.numbers).allSatisfy { abs($0.value - $1.value) < numbers.step * 2.5 } }
        return isOwn ? ends : nil
    }

    private static func isArrow(_ commands: [Command]) -> Bool {
        commands.map(\.letter) == ["M", "L", "M", "L", "L"] && commands.allSatisfy { $0.numbers.count == 2 }
            && commands[1].numbers.map(\.value) == commands[3].numbers.map(\.value)
    }

    private static func lineWidth(of element: SVGElement) -> Double? { DrawingNumbers.read(element, "stroke-width", else: 1) }

    /// Writes new ends into an element that has them. An arrow gets a new head, for its line width now.
    static func write(_ ends: [CGPoint], to element: inout SVGElement, _ numbers: DrawingNumbers) {
        guard ends.count == 2, ends.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return }
        if element.name == "path" {
            element["d"] = arrowPath(from: ends[0], to: ends[1], lineWidth: lineWidth(of: element) ?? 1, numbers)
        } else {
            for (name, value) in [("x1", ends[0].x), ("y1", ends[0].y), ("x2", ends[1].x), ("y2", ends[1].y)] { element[name] = numbers.text(value) }
        }
    }

    private static func arrowPath(from start: CGPoint, to end: CGPoint, lineWidth: Double, _ numbers: DrawingNumbers) -> String {
        // The head is as large as the line is wide, so it is right in a drawing of each size.
        let angle = atan2(end.y - start.y, end.x - start.x), size = lineWidth * 4.5
        func point(_ point: CGPoint) -> String { "\(numbers.text(point.x)) \(numbers.text(point.y))" }
        func wing(_ turn: Double) -> String { point(CGPoint(x: end.x - size * cos(angle + turn), y: end.y - size * sin(angle + turn))) }
        return "M\(point(start))L\(point(end))M\(wing(0.55))L\(point(end))L\(wing(-0.55))"
    }
}

// MARK: - Paths

extension DrawingShape {
    static func smoothPath(_ points: [CGPoint], distance: Double, _ numbers: DrawingNumbers) -> String {
        guard let first = points.first, let last = points.last else { return "" }
        var kept = [first]
        for point in points where hypot(point.x - kept[kept.count - 1].x, point.y - kept[kept.count - 1].y) > distance { kept.append(point) }
        func pair(_ x: Double, _ y: Double) -> String { "\(numbers.text(x)) \(numbers.text(y))" }
        var path = "M\(pair(first.x, first.y))"
        for (point, next) in zip(kept.dropFirst(), kept.dropFirst(2)) {
            path += "Q\(pair(point.x, point.y)) \(pair((point.x + next.x) / 2, (point.y + next.y) / 2))"
        }
        // A press without a move is a dot: a round end needs a line, also one with no length.
        return path + "L\(pair(last.x, last.y))"
    }

    /// A path, or a list of points, with each number changed. A number that stays the same keeps its digits.
    ///
    /// - Returns: `nil` when it has a command whose numbers aren't all places, such as a relative one or an arc.
    static func changedPath(_ path: String, _ x: (Double) -> Double, _ y: (Double) -> Double, _ numbers: DrawingNumbers) -> String? {
        guard let commands = commands(path), !commands.isEmpty else { return nil }
        return commands.map { command in
            command.letter + command.numbers.enumerated().map { index, number in
                let new = index.isMultiple(of: 2) ? x(number.value) : y(number.value)
                return new == number.value ? number.text : numbers.text(new)
            }.joined(separator: " ")
        }.joined()
    }

    private struct Command {
        /// Empty for a list of points.
        var letter: String
        var numbers: [(value: Double, text: String)] = []
    }

    /// The commands of a path whose numbers are all pairs of places.
    private static func commands(_ path: String) -> [Command]? {
        guard path.wholeMatch(of: #/[\sMLQCTSZz\d.,+\-]*/#) != nil else { return nil }
        var commands: [Command] = []
        for match in path.matches(of: #/(?<letter>[MLQCTSZz])|(?<number>[+\-]?(?:\d+\.?\d*|\.\d+))/#) {
            if let letter = match.output.letter { commands.append(Command(letter: String(letter))); continue }
            guard let text = match.output.number, let number = Double(text) else { return nil }
            if commands.isEmpty { commands.append(Command(letter: "")) }
            commands[commands.count - 1].numbers.append((number, String(text)))
        }
        return commands.allSatisfy { $0.numbers.count.isMultiple(of: 2) } ? commands : nil
    }
}
