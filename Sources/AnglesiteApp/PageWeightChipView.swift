import SwiftUI
import AnglesiteCore

/// The site window's page-weight chip (#2170, `SiteToolbarItemID.pageWeight`): what a first visit
/// to the page in the preview downloads, and whether it runs any JavaScript.
///
/// An `EmptyView` when the page hasn't been measured, like `SyncStatusView`, so a site that has
/// never been published or audited doesn't get a wider toolbar.
///
/// Quiet while the page is within the audit's budget. Past it, the symbol changes shape as well as
/// color (#2294), and the popover gives the audit's own finding with a way to the full audit.
struct PageWeightChipView: View {
    let page: PageWeights.Page?
    let measurement: PageWeightModel.Measurement?
    /// Whether the last audit's results include this page's finding, so they can be shown as is.
    let auditHasFinding: Bool
    let canRunAudit: Bool
    let onShowAudit: () -> Void
    let onRunAudit: () -> Void

    @State private var popoverPresented = false
    @ScaledMetric(relativeTo: .body) private var glyphSize = 11

    var body: some View {
        if let page, let measurement {
            Button {
                popoverPresented.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: page.level.symbolName)
                        .font(.system(size: glyphSize, weight: .semibold))
                        .foregroundStyle(page.level.color)
                        .accessibilityHidden(true)
                    Text(page.chipTitle)
                        .font(.callout)
                        // Only the symbol takes a warning color, never the words (#2294).
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(page.finding?.title ?? page.summary)
            .accessibilityLabel(Text("Page weight"))
            .accessibilityValue(Text([page.finding?.title, page.spokenWeight].compactMap { $0 }.joined(separator: ". ")))
            .accessibilityHint(Text("Shows what this page downloads and when it was measured"))
            .popover(isPresented: $popoverPresented, arrowEdge: .top) {
                details(page, measurement)
                    .padding(14)
                    .frame(width: 300)
            }
        }
    }

    @ViewBuilder
    private func details(_ page: PageWeights.Page, _ measurement: PageWeightModel.Measurement) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let finding = page.finding {
                Text(finding.title).font(.headline)
                explanation(finding.detail)
                if let remediation = finding.remediation {
                    explanation(remediation)
                }
            } else {
                Text("Page weight").font(.headline)
                explanation(page.summary)
            }
            explanation(page.scriptExplanation)
            if page.finding != nil {
                if auditHasFinding {
                    Button("Show Audit Results") {
                        popoverPresented = false
                        onShowAudit()
                    }
                } else {
                    Button("Audit Site") {
                        popoverPresented = false
                        onRunAudit()
                    }
                    .disabled(!canRunAudit)
                    .help("Build this site and check every page for problems")
                }
            }
            Divider()
            Group {
                // Not "last published": when a later measurement fails, these numbers stay.
                switch measurement.origin {
                case .publish:
                    Text("Measured after a publish \(measurement.date, format: .relative(presentation: .named)). Changes since then aren't counted yet.")
                case .audit:
                    Text("Measured after an audit \(measurement.date, format: .relative(presentation: .named)). Changes since then aren't counted yet.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func explanation(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension PageWeights.Page {
    /// The words in the toolbar.
    var chipTitle: String {
        shipsScript
            ? String(localized: "\(formattedSize) · JS")
            : String(localized: "\(formattedSize) · no JS")
    }

    /// The chip for VoiceOver, with nothing abbreviated away.
    var spokenWeight: String {
        shipsScript
            ? String(localized: "At least \(formattedSize), with JavaScript")
            : String(localized: "At least \(formattedSize), no JavaScript")
    }

    /// One sentence on what the size means for a visitor.
    var summary: String {
        String(localized: "A first visit to this page downloads at least \(formattedSize).")
    }

    /// One sentence on what the page's scripts, or having none, mean for a visitor.
    var scriptExplanation: String {
        shipsScript
            ? String(localized: "It also runs JavaScript in the visitor's browser, which can take longer on an older phone.")
            : String(localized: "It runs no JavaScript, so visitors can read it as soon as it arrives.")
    }
}

extension PageWeights.Page.Level {
    /// The audit sheet's severity symbols, so the same problem looks the same in both places.
    var symbolName: String {
        switch self {
        case .ok: "scalemass"
        case .heavy: "exclamationmark.triangle.fill"
        case .veryHeavy: "exclamationmark.octagon.fill"
        }
    }

    var color: Color {
        switch self {
        case .ok: .secondary
        case .heavy: StatusTone.warning.color
        case .veryHeavy: StatusTone.danger.color
        }
    }
}
