import Foundation

/// Where a drawing is in a view: as large as the view lets it be, and in the middle.
public struct DrawingPlacement: Sendable, Equatable {
    /// Where the drawing is in the view.
    public let frame: CGRect
    /// How large one unit of the drawing is in the view.
    public let scale: Double
    private let viewBox: CGRect

    /// Places a drawing.
    ///
    /// - Parameters:
    ///   - viewBox: The drawing's ``SVGDrawing/viewBox``.
    ///   - size: The size of the view.
    ///   - margin: The space that stays free at each side, for example for the handles of a part at the edge.
    public init(_ viewBox: CGRect, in size: CGSize, margin: Double) {
        self.viewBox = viewBox
        // A window that opens has no size at first, and everything divides by the scale.
        scale = max(min((size.width - 2 * margin) / viewBox.width, (size.height - 2 * margin) / viewBox.height), 0.000_1)
        let width = viewBox.width * scale, height = viewBox.height * scale
        frame = CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    /// A place of the view in the drawing.
    ///
    /// - Parameter point: The place in the view.
    public func toDrawing(_ point: CGPoint) -> CGPoint {
        CGPoint(x: viewBox.minX + (point.x - frame.minX) / scale, y: viewBox.minY + (point.y - frame.minY) / scale)
    }

    /// A place of the drawing in the view.
    ///
    /// - Parameter point: The place in the drawing.
    public func toView(_ point: CGPoint) -> CGPoint {
        CGPoint(x: frame.minX + (point.x - viewBox.minX) * scale, y: frame.minY + (point.y - viewBox.minY) * scale)
    }

    /// A box of the drawing in the view.
    ///
    /// - Parameter box: The box in the drawing.
    public func toView(_ box: CGRect) -> CGRect {
        CGRect(origin: toView(box.origin), size: CGSize(width: box.width * scale, height: box.height * scale))
    }
}
