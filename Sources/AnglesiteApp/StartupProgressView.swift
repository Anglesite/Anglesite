import SwiftUI

/// Determinate dev-server startup indicator: a title line, the phase progress strip, a linear
/// progress bar driven by `StartupProgressModel.fraction`, a one-line terminal
/// (`StartupTerminalLine`), a rotating tips & tricks card (`StartupTipCard`) and a log reader that
/// opens (`StartupLogReader`). Replaces the indeterminate spinner the preview pane used to show while
/// `astro dev` booted.
///
/// It fills its pane with the painted wall of the app's identity, which is dark in both
/// appearances, so everything on it takes the dark color scheme.
struct StartupProgressView: View {
    let title: String
    let model: StartupProgressModel
    /// When set, the log reader has a button that opens the Debug pane (#560).
    var onOpenDebugger: (() -> Void)?

    var body: some View {
        GeometryReader { pane in
            // Scrolls only in a pane that is too low for the open log reader.
            ScrollView {
                content
                    .frame(maxWidth: .infinity, minHeight: pane.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(SprayWallBackground(glow: Double(model.phase.panelFillCount) / 3))
        .environment(\.colorScheme, .dark)
    }

    private var content: some View {
        VStack(spacing: 12) {
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            PhaseProgressStrip(filledCount: model.phase.panelFillCount)
                // Square panels: only the width sets their size, however tall the pane is.
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
            ProgressView(value: model.fraction)
                .progressViewStyle(.linear)
                .tint(SprayPaint.litBlue)
                .frame(maxWidth: 320)
            StartupTerminalLine(model: model)
            StartupTipCard()
                .padding(.top, 4)
            StartupLogReader(model: model, onOpenDebugger: onOpenDebugger)
        }
        .frame(maxWidth: 360)
        .animation(.easeInOut(duration: 0.2), value: model.fraction)
        .padding(20)
        // Sets what `.secondary` means for everything on the wall, the tip card included.
        .foregroundStyle(.white, SprayPaint.quietText)
    }
}
