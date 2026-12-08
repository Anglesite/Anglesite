import SwiftUI

/// The smallest hit region an icon-only control may have on macOS: 28×28pt, the Meridian
/// `target-macos` minimum (#2295).
enum MinimumHitRegion {
    static let side: CGFloat = 28
}

extension View {
    /// Grows the clickable area of an icon-only control to at least
    /// ``MinimumHitRegion/side`` square, without changing how the glyph looks.
    ///
    /// Apply it to the button's label (not the `Button`), so `.plain` and `.borderless`
    /// buttons hit-test the whole padded frame and not only the glyph's opaque pixels.
    func minimumHitRegion() -> some View {
        frame(minWidth: MinimumHitRegion.side, minHeight: MinimumHitRegion.side)
            .contentShape(Rectangle())
    }
}
