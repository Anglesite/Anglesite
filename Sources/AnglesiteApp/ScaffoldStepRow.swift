import SwiftUI
import AnglesiteCore

/// One line of the new-website / new-community progress list (#2296). The status is an SF Symbol
/// beside the text, not an emoji inside it (Meridian: no emoji in interface text), so VoiceOver
/// reads the step's own words — prefixed with "Warning" or "Failed" where the symbol carries that
/// meaning — instead of "check mark" or "hourglass".
struct ScaffoldStepRow: View {
    let step: SiteScaffolder.ScaffoldStep
    /// The step's text, without any status prefix. Already localized by the wizard (or a message
    /// from the scaffolder), so the row shows it verbatim.
    let text: String
    /// True for the newest row. A step that is still going on ("Installing…") shows a clock only
    /// while it is the newest; once a later step arrives, it shows as finished.
    let isLatest: Bool

    var body: some View {
        Label {
            Text(verbatim: text)
        } icon: {
            Image(systemName: symbolName)
                .foregroundStyle(symbolColor)
                .accessibilityHidden(true)
        }
        .font(.callout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityText))
    }

    private var symbolName: String {
        switch step {
        case .warning: return "exclamationmark.triangle.fill"
        case .failed: return "xmark.octagon.fill"
        case .installing, .registering: return isLatest ? "clock" : "checkmark.circle.fill"
        case .creatingFolder, .copyingTemplate, .applyingTheme, .writingContent, .done:
            return "checkmark.circle.fill"
        }
    }

    private var symbolColor: Color {
        switch step {
        case .warning: return .orange
        case .failed: return .red
        case .installing, .registering: return isLatest ? .secondary : .green
        case .creatingFolder, .copyingTemplate, .applyingTheme, .writingContent, .done: return .green
        }
    }

    private var accessibilityText: String {
        switch step {
        case .warning: return String(localized: "Warning: \(text)")
        case .failed: return String(localized: "Failed: \(text)")
        default: return text
        }
    }
}
