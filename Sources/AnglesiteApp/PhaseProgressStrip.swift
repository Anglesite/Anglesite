import SwiftUI
import AppKit

/// Three-panel cumulative-fill progress indicator inspired by AOL's classic sign-on animation
/// (see docs/superpowers/specs/2026-07-28-phase-progress-panels-design.md): three fixed cells
/// that light up left-to-right as named phases complete and *stay* lit — never a single badge
/// that swaps in place. The third cell shows people in front of the app's own mark, echoing the
/// reference animation's people-gathered-at-the-logo composition.
///
/// The full size is three painted panels (``PhasePanel``), for the loading screen's dark wall. The
/// compact size sits in a system-colored drawer at 18 points, where paint would only be noise, so
/// it keeps the symbols.
struct PhaseProgressStrip: View {
    /// 0...3. Cells at index `< filledCount` render filled/tinted; the rest render dimmed.
    let filledCount: Int
    var size: Size = .full

    enum Size {
        case full, compact

        var cellDimension: CGFloat {
            switch self {
            case .full: return 112
            case .compact: return 18
            }
        }

        var spacing: CGFloat {
            switch self {
            case .full: return 12
            case .compact: return 3
            }
        }
    }

    var body: some View {
        HStack(spacing: size.spacing) {
            switch size {
            case .full:
                ForEach(PhasePanel.allCases, id: \.self) { panel in
                    PaintedPanel(
                        panel: panel,
                        isLit: panel.isLit(filledCount: filledCount),
                        sheetName: panel.sheetName(filledCount: filledCount),
                        maxDimension: size.cellDimension)
                }
            case .compact:
                cell(symbol: "figure.walk", filled: filledCount >= 1)
                cell(symbol: "figure.run", filled: filledCount >= 2)
                iconCell(filled: filledCount >= 3)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progress: \(filledCount) of 3 steps complete")
    }

    private static let glyphFontSize: CGFloat = 10
    private static let cornerRadius: CGFloat = 4

    // SF Symbols, not emoji (#2296). The cells are a fixed size, so the symbols are too; the
    // strip is decorative — its accessibility label above carries the progress.
    private func cell(symbol: String, filled: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: Self.glyphFontSize))
            .foregroundStyle(filled ? Color.accentColor : Color.secondary)
            .opacity(filled ? 1 : 0.35)
            .frame(width: size.cellDimension, height: size.cellDimension)
            .background(cellBackground(filled: filled))
            .overlay(cellBorder(filled: filled))
            .animation(.easeInOut(duration: 0.2), value: filled)
    }

    /// The app's own icon, with no people on it: at this size they would hide the mark.
    private func iconCell(filled: Bool) -> some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: size.cellDimension * 0.9, height: size.cellDimension * 0.9)
            .opacity(filled ? 1 : 0.35)
            .frame(width: size.cellDimension, height: size.cellDimension)
            .background(cellBackground(filled: filled))
            .overlay(cellBorder(filled: filled))
            .animation(.easeInOut(duration: 0.2), value: filled)
    }

    private func cellBackground(filled: Bool) -> some View {
        RoundedRectangle(cornerRadius: Self.cornerRadius)
            .fill(filled ? Color.accentColor.opacity(0.18) : Color(nsColor: .quaternaryLabelColor).opacity(0.12))
    }

    private func cellBorder(filled: Bool) -> some View {
        RoundedRectangle(cornerRadius: Self.cornerRadius)
            .strokeBorder(filled ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.25))
    }
}

/// The three panels of the loading screen, first to last. Each has two pictures in
/// `Resources/Assets.xcassets`, drawn by `scripts/generate-app-art.py`: a chalk outline, and the
/// same picture in glowing paint. Lit panels also have a ``NeonSheet``: the scene in motion while its
/// phase runs, and after that the still scene with gas that moves in the strokes.
enum PhasePanel: Int, CaseIterable {
    case walk, run, sign

    private var imageName: String {
        switch self {
        case .walk: return "PhaseWalk"
        case .run: return "PhaseRun"
        case .sign: return "PhaseSign"
        }
    }

    var litImageName: String { imageName + "Lit" }
    var dimImageName: String { imageName + "Dim" }

    func isLit(filledCount: Int) -> Bool { rawValue < filledCount }

    /// The sheet that a lit panel plays, or `nil` for a panel that isn't lit. The last panel has only
    /// the moving scene, because no phase follows it.
    func sheetName(filledCount: Int) -> String? {
        guard isLit(filledCount: filledCount) else { return nil }
        let isActive = rawValue == filledCount - 1
        return imageName + (isActive ? "Loop" : "Gas")
    }
}

/// One panel: the outline, with the paint fading in over it when its phase starts.
private struct PaintedPanel: View {
    let panel: PhasePanel
    let isLit: Bool
    let sheetName: String?
    let maxDimension: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = CutCornerRectangle(cut: 13)
        let unlitBorder = Color.white.opacity(contrast == .increased ? 0.8 : 0.35)
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: maxDimension)
            .overlay {
                ZStack {
                    Image(decorative: panel.dimImageName).resizable()
                    Image(decorative: panel.litImageName).resizable().opacity(isLit ? 1 : 0)
                    if let sheetName, !reduceMotion {
                        NeonLoop(sheetName: sheetName)
                            .id(sheetName)
                            .transition(.opacity)
                    }
                }
            }
            .clipShape(shape)
            .overlay(shape.stroke(isLit ? SprayPaint.litBlue : unlitBorder, lineWidth: isLit ? 1.5 : 1))
            // On a shape of its own, so that the light isn't drawn again for each moving picture.
            .background {
                shape.fill(SprayPaint.wall)
                    .shadow(color: isLit ? SprayPaint.electricBlue.opacity(0.8) : .clear, radius: 9)
            }
            .animation(reduceMotion ? nil : SprayPaint.lightUp, value: sheetName)
            .allowsHitTesting(false)
    }
}
