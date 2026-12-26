import SwiftUI

/// Determinate dev-server startup indicator: a title line, the phase progress strip, a linear
/// progress bar driven by `StartupProgressModel.fraction`, and the current curated phase message
/// beneath it, then a rotating tips & tricks card (`StartupTipCard`). Replaces the indeterminate
/// spinner the preview pane used to show while `astro dev` booted.
///
/// It fills its pane with the painted wall of the app's identity, which is dark in both
/// appearances, so everything on it takes the dark color scheme.
struct StartupProgressView: View {
    let title: String
    let model: StartupProgressModel
    /// When set, a "Show Logs" button appears beneath the status message so the curious can
    /// watch the raw subprocess output while they wait (#560).
    var onShowLogs: (() -> Void)?

    var body: some View {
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
            // Fixed height so the layout doesn't jump as messages change; empty between phases.
            Text(model.message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(height: 18)
                .animation(.easeInOut(duration: 0.2), value: model.message)
            StartupTipCard()
                .padding(.top, 8)
            if let onShowLogs {
                Button("Show Logs", action: onShowLogs)
                    .buttonStyle(.link)
                    .font(.callout)
                    .accessibilityHint("Opens the live log of the preview starting up.")
            }
        }
        .frame(maxWidth: 360)
        .animation(.easeInOut(duration: 0.2), value: model.fraction)
        .padding(20)
        // Sets what `.secondary` means for everything on the wall, the tip card included.
        .foregroundStyle(.white, SprayPaint.quietText)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SprayWallBackground(glow: Double(model.phase.panelFillCount) / 3))
        .environment(\.colorScheme, .dark)
    }
}
