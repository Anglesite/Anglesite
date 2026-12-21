import Foundation

/// The square grid of dark and light modules that makes up one QR code symbol, without its quiet
/// zone (#2556).
///
/// The encoder (``QRCodeEncoding``) produces this grid, and everything after it — the branded
/// layout, the SVG, the PDF and PNG exports — only reads it. Keeping the grid a plain value means
/// the styling code is pure and testable on every platform, while the one platform-specific step
/// (asking Core Image to encode the text) stays behind the encoder seam.
public struct QRCodeMatrix: Sendable, Equatable {
    /// The number of modules on each side (21 for a version 1 symbol, plus 4 for each version).
    public let size: Int
    private let modules: [Bool]

    /// Makes a matrix from rows of modules, `true` for dark.
    ///
    /// - Parameter rows: The rows from top to bottom, each listing its modules from left to
    ///   right. Every row must have as many modules as there are rows.
    /// - Returns: `nil` when `rows` is empty or not square.
    public init?(rows: [[Bool]]) {
        let size = rows.count
        guard size > 0, rows.allSatisfy({ $0.count == size }) else { return nil }
        self.size = size
        self.modules = rows.flatMap { $0 }
    }

    /// Whether the module at column `x`, row `y` is dark. Modules outside the grid read as light,
    /// which is what the quiet zone around a symbol is.
    public subscript(x: Int, y: Int) -> Bool {
        guard x >= 0, y >= 0, x < size, y < size else { return false }
        return modules[y * size + x]
    }

    /// The top-left corners of the three 7×7 finder patterns, in module coordinates: top left,
    /// top right, bottom left.
    public var finderOrigins: [(x: Int, y: Int)] {
        [(0, 0), (size - 7, 0), (0, size - 7)]
    }

    /// Whether the module at column `x`, row `y` belongs to one of the three finder patterns.
    /// The branded layout draws finders as whole shapes, so it skips these modules.
    public func isFinderModule(x: Int, y: Int) -> Bool {
        finderOrigins.contains { x >= $0.x && x < $0.x + 7 && y >= $0.y && y < $0.y + 7 }
    }

    /// Whether a complete finder pattern (a dark 7×7 ring, a light 5×5 ring, a dark 3×3 center)
    /// starts at the given top-left module.
    public func hasFinderPattern(atX originX: Int, y originY: Int) -> Bool {
        for dy in 0..<7 {
            for dx in 0..<7 {
                let ring = min(dx, dy, 6 - dx, 6 - dy)
                let expectedDark = ring != 1
                if self[originX + dx, originY + dy] != expectedDark { return false }
            }
        }
        return true
    }

    /// Whether the finder patterns sit in the three corners a reader expects (top left, top
    /// right, bottom left). A grid read upside down from a bitmap fails this check.
    public var hasStandardOrientation: Bool {
        size >= 21 && finderOrigins.allSatisfy { hasFinderPattern(atX: $0.x, y: $0.y) }
    }

    /// The same symbol turned upside down (rows in reverse order).
    public func flippedVertically() -> QRCodeMatrix {
        let rows = (0..<size).reversed().map { y in (0..<size).map { x in self[x, y] } }
        // A flipped square grid is still square, so the failable init cannot fail here.
        return QRCodeMatrix(rows: rows)!
    }

    /// Makes a matrix from a bitmap's rows, after removing any light rows and columns around the
    /// edge. Core Image's `CIQRCodeGenerator` adds a light border to its output; the finder
    /// patterns guarantee that the real symbol's outer rows and columns each hold a dark module,
    /// so trimming light edges always recovers the exact symbol.
    ///
    /// - Parameter rows: The bitmap's rows from top to bottom, `true` for dark.
    /// - Returns: `nil` when the bitmap has no dark module, or when the trimmed area is not
    ///   square.
    public static func trimmingLightBorder(_ rows: [[Bool]]) -> QRCodeMatrix? {
        guard let firstRow = rows.firstIndex(where: { $0.contains(true) }),
              let lastRow = rows.lastIndex(where: { $0.contains(true) })
        else { return nil }
        let width = rows.map(\.count).max() ?? 0
        func columnHasDark(_ x: Int) -> Bool { rows.contains { x < $0.count && $0[x] } }
        guard let firstColumn = (0..<width).first(where: columnHasDark),
              let lastColumn = (0..<width).last(where: columnHasDark)
        else { return nil }
        let trimmed = rows[firstRow...lastRow].map { row in
            (firstColumn...lastColumn).map { $0 < row.count && row[$0] }
        }
        return QRCodeMatrix(rows: trimmed)
    }
}
