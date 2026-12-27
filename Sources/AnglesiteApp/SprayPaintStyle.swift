import SwiftUI

/// The colors of the spray-paint identity (docs/specs/2026-12-26-spray-paint-identity-decision.md).
///
/// Only the About window and the loading screen use them. The rest of the app keeps the system
/// colors, so that the owner's own accent color still applies there.
enum SprayPaint {
    /// The glow round the painted marks.
    static let electricBlue = Color(red: 0.04, green: 0.23, blue: 1)
    /// The lit core of the paint: light enough for thin lines and small shapes on the wall.
    static let litBlue = Color(red: 0.47, green: 0.78, blue: 1)
    /// Text in the one-line terminal, 8.8:1 on ``terminal``.
    static let terminalBlue = Color(red: 0.35, green: 0.70, blue: 1)
    /// The nearly black ground of the terminal and the log reader.
    static let terminal = Color(red: 0.02, green: 0.03, blue: 0.08)
    /// How paint and its light come on. One curve, so that a panel and the wall round it light up together.
    static let lightUp = Animation.easeInOut(duration: 0.35)
    /// Text on the wall that ranks below the main text. The system's secondary color has too little
    /// contrast left where the light is brightest.
    static let quietText = Color.white.opacity(0.8)
    /// The wall with no texture and no light. Every text on the wall is white or a white opacity.
    static let wall = Color(red: 0.11, green: 0.13, blue: 0.17)
}

/// The painted-concrete wall behind the loading screen, with the light of the panels on it.
///
/// With Increase Contrast on, only the flat wall color stays: the texture and the light carry no
/// information, and text is easier to read without them.
struct SprayWallBackground: View {
    /// How much light falls on the wall, from 0 to 1.
    var glow: Double
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SprayPaint.wall
            .overlay {
                if contrast != .increased {
                    Image(decorative: "SprayWall")
                        .resizable()
                        .scaledToFill()
                    RadialGradient(
                        colors: [SprayPaint.electricBlue.opacity(0.32), .clear],
                        center: .center, startRadius: 0, endRadius: 520)
                        .opacity(glow)
                        .animation(reduceMotion ? nil : SprayPaint.lightUp, value: glow)
                }
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A square with two cut corners, like the edge of a cut stone.
struct CutCornerRectangle: Shape {
    var cut: CGFloat

    func path(in rect: CGRect) -> Path {
        let cut = min(cut, min(rect.width, rect.height) / 2)
        return Path { path in
            path.move(to: CGPoint(x: rect.minX + cut, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - cut))
            path.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + cut))
            path.closeSubpath()
        }
    }
}
