import Foundation

/// The elements that the drawing tools make.
public enum DrawingShape {
    /// How a new part looks.
    public struct Style: Sendable, Equatable {
        public var fill: DrawingColor
        public var stroke: DrawingColor
        public var lineWidth: Double

        /// Makes a style.
        ///
        /// - Parameters:
        ///   - fill: The color inside.
        ///   - stroke: The color of the line.
        ///   - lineWidth: How wide the line is.
        public init(fill: DrawingColor = .theme(.surface), stroke: DrawingColor = .theme(.text), lineWidth: Double = 4) {
            (self.fill, self.stroke, self.lineWidth) = (fill, stroke, lineWidth)
        }

        /// The same style for a part that is only a line. One with no color would be invisible.
        fileprivate var line: Style { Style(fill: .none, stroke: stroke == .none ? .theme(.text) : stroke, lineWidth: lineWidth) }
    }

    /// A rectangle with corners that are a little round.
    ///
    /// - Parameters:
    ///   - box: Its place and size.
    ///   - style: Its colors and the width of its line.
    ///   - theme: The site's colors.
    /// - Returns: The element, for ``SVGDrawing/add(_:)``.
    public static func rectangle(_ box: CGRect, style: Style, theme: DrawingTheme) -> SVGElement {
        painted(SVGElement("rect", ["x": text(box.minX), "y": text(box.minY), "width": text(box.width), "height": text(box.height), "rx": "6"]), style, theme)
    }

    /// An ellipse, or a circle in a square box.
    ///
    /// - Parameters:
    ///   - box: Its place and size.
    ///   - style: Its colors and the width of its line.
    ///   - theme: The site's colors.
    /// - Returns: The element, for ``SVGDrawing/add(_:)``.
    public static func ellipse(_ box: CGRect, style: Style, theme: DrawingTheme) -> SVGElement {
        painted(SVGElement("ellipse", ["cx": text(box.midX), "cy": text(box.midY), "rx": text(box.width / 2), "ry": text(box.height / 2)]), style, theme)
    }

    /// A straight line.
    ///
    /// - Parameters:
    ///   - start: Where it starts.
    ///   - end: Where it ends.
    ///   - style: Its colors and the width of its line.
    ///   - theme: The site's colors.
    /// - Returns: The element, for ``SVGDrawing/add(_:)``.
    public static func line(from start: CGPoint, to end: CGPoint, style: Style, theme: DrawingTheme) -> SVGElement {
        painted(SVGElement("line", ["x1": text(start.x), "y1": text(start.y), "x2": text(end.x), "y2": text(end.y), "stroke-linecap": "round"]), style.line, theme)
    }

    /// An arrow. It is one path with no name in it: a `<marker>` needs a name, and two drawings in one page
    /// could have the same one.
    ///
    /// - Parameters:
    ///   - start: Where it starts.
    ///   - end: Where it ends.
    ///   - style: Its colors and the width of its line.
    ///   - theme: The site's colors.
    /// - Returns: The element, for ``SVGDrawing/add(_:)``.
    public static func arrow(from start: CGPoint, to end: CGPoint, style: Style, theme: DrawingTheme) -> SVGElement {
        painted(SVGElement("path", ["d": arrowPath(from: start, to: end, lineWidth: style.lineWidth), "stroke-linecap": "round", "stroke-linejoin": "round"]), style.line, theme)
    }

    /// A line that was drawn by hand.
    ///
    /// - Parameters:
    ///   - points: Where the pointer was. Points that are close together are left out, and the line is round
    ///     between the others.
    ///   - style: Its colors and the width of its line.
    ///   - theme: The site's colors.
    /// - Returns: The element, for ``SVGDrawing/add(_:)``.
    public static func freehand(_ points: [CGPoint], style: Style, theme: DrawingTheme) -> SVGElement {
        painted(SVGElement("path", ["d": smoothPath(points), "stroke-linecap": "round", "stroke-linejoin": "round"]), style.line, theme)
    }

    /// A line of text.
    ///
    /// - Parameters:
    ///   - words: The words.
    ///   - start: The left end of the line that the letters stand on.
    ///   - size: How large the letters are.
    ///   - theme: The site's colors.
    /// - Returns: The element, for ``SVGDrawing/add(_:)``.
    public static func words(_ words: String, at start: CGPoint, size: Double = 28, theme: DrawingTheme) -> SVGElement {
        var element = SVGElement("text", ["x": text(start.x), "y": text(start.y), "font-size": text(size), "font-family": "system-ui, sans-serif"], children: [.text(SVGText.escaped(words))])
        theme.set(.theme(.text), for: .fill, of: &element)
        return element
    }

    private static func painted(_ element: SVGElement, _ style: Style, _ theme: DrawingTheme) -> SVGElement {
        var element = element
        theme.set(style.fill, for: .fill, of: &element)
        theme.set(style.stroke, for: .stroke, of: &element)
        element["stroke-width"] = text(style.lineWidth)
        return element
    }

    private static func text(_ number: Double) -> String { SVGDrawing.format(number) }

    // MARK: - Lines and arrows

    /// Both ends of a line, or of a path that ``arrow(from:to:style:theme:)`` made.
    static func ends(of element: SVGElement) -> [CGPoint]? {
        if element.name == "line" {
            let values = ["x1", "y1", "x2", "y2"].compactMap { SVGDrawing.number(element, $0) }
            return values.count == 4 ? [CGPoint(x: values[0], y: values[1]), CGPoint(x: values[2], y: values[3])] : nil
        }
        // From the start to the tip, then over the tip from one wing to the other.
        guard element.name == "path", element["transform"] == nil, let commands = commands(element["d"] ?? ""), commands.map(\.letter) == ["M", "L", "M", "L", "L"],
              commands.allSatisfy({ $0.numbers.count == 2 }), commands[1].numbers == commands[3].numbers else { return nil }
        return commands[..<2].map { CGPoint(x: $0.numbers[0], y: $0.numbers[1]) }
    }

    static func setEnds(of element: inout SVGElement, start: CGPoint, end: CGPoint) {
        guard ends(of: element) != nil, [start.x, start.y, end.x, end.y].allSatisfy(\.isFinite) else { return }
        if element.name == "path" {
            element["d"] = arrowPath(from: start, to: end, lineWidth: SVGDrawing.number(element, "stroke-width", else: 1) ?? 1)
        } else {
            for (name, value) in [("x1", start.x), ("y1", start.y), ("x2", end.x), ("y2", end.y)] { element[name] = text(value) }
        }
    }

    private static func arrowPath(from start: CGPoint, to end: CGPoint, lineWidth: Double) -> String {
        let angle = atan2(end.y - start.y, end.x - start.x), size = 8 + lineWidth * 2.5
        func point(_ point: CGPoint) -> String { "\(text(point.x)) \(text(point.y))" }
        func wing(_ turn: Double) -> String { point(CGPoint(x: end.x - size * cos(angle + turn), y: end.y - size * sin(angle + turn))) }
        return "M\(point(start))L\(point(end))M\(wing(0.55))L\(point(end))L\(wing(-0.55))"
    }

    // MARK: - Paths

    static func smoothPath(_ points: [CGPoint]) -> String {
        guard let first = points.first, let last = points.last else { return "" }
        var kept = [first]
        for point in points where hypot(point.x - kept[kept.count - 1].x, point.y - kept[kept.count - 1].y) > 5 { kept.append(point) }
        func pair(_ x: Double, _ y: Double) -> String { "\(text(x)) \(text(y))" }
        var path = "M\(pair(first.x, first.y))"
        for (point, next) in zip(kept.dropFirst(), kept.dropFirst(2)) {
            path += "Q\(pair(point.x, point.y)) \(pair((point.x + next.x) / 2, (point.y + next.y) / 2))"
        }
        // A press without a move is a dot: a round end needs a line, also one with no length.
        return path + "L\(pair(last.x, last.y))"
    }

    /// A path, or a list of points, with each number changed.
    ///
    /// - Returns: `nil` when it has a command whose numbers aren't all places, such as a relative one or an arc.
    static func changedPath(_ path: String, _ x: (Double) -> Double, _ y: (Double) -> Double) -> String? {
        guard let commands = commands(path), !commands.isEmpty else { return nil }
        return commands.map { command in
            command.letter + command.numbers.enumerated().map { text($0.offset.isMultiple(of: 2) ? x($0.element) : y($0.element)) }.joined(separator: " ")
        }.joined()
    }

    /// The commands of a path whose numbers are all pairs of places. A list of points is one with no letter.
    private static func commands(_ path: String) -> [(letter: String, numbers: [Double])]? {
        guard path.wholeMatch(of: #/[\sMLQCTSZz\d.,+\-]*/#) != nil else { return nil }
        var commands: [(letter: String, numbers: [Double])] = []
        for match in path.matches(of: #/(?<letter>[MLQCTSZz])|(?<number>[+\-]?(?:\d+\.?\d*|\.\d+))/#) {
            if let letter = match.output.letter { commands.append((String(letter), [])); continue }
            guard let number = match.output.number.flatMap({ Double($0) }) else { return nil }
            if commands.isEmpty { commands.append(("", [])) }
            commands[commands.count - 1].numbers.append(number)
        }
        return commands.allSatisfy { $0.numbers.count.isMultiple(of: 2) } ? commands : nil
    }
}
