import SwiftUI
import AnglesiteCore

/// "Fix Punctuation" on the opt-in typography advisory (#2557): typesets one Markdown file's
/// source with ``TypesetSourceRepair`` and shows the outcome in place, like "Remove It"
/// (`BlockedDeploySheetView`'s `FindingCard`). Shared by the blocked-publish sheet and the
/// safety-check popover (`HealthBadgeView`), the two places advisories are listed. The state is
/// kept per button: the findings don't change while either is open, and the next check runs again.
struct FixPunctuationButton: View {
    let path: String
    let onFix: (String) async -> TypesetSourceRepair.Outcome

    private enum FixState: Equatable { case idle, working, done, failed }
    @State private var state: FixState = .idle

    var body: some View {
        switch state {
        case .idle, .working:
            HStack(spacing: 8) {
                Button("Fix Punctuation") {
                    state = .working
                    Task {
                        let outcome = await onFix(path)
                        switch outcome {
                        case .repaired, .alreadyRepaired: state = .done
                        case .refused, .failed: state = .failed
                        }
                        AccessibilityNotification.Announcement(state == .done ? Self.fixedText : Self.failedText).post()
                    }
                }
                .disabled(state == .working)
                .accessibilityHint(Text("Changes the punctuation in this file to match what visitors see."))
                if state == .working {
                    ProgressView().controlSize(.small)
                }
            }
        case .done:
            Label(Self.fixedText, systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case .failed:
            Label(Self.failedText, systemImage: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    static var fixedText: String {
        String(localized: "Fixed. Your file now has the same punctuation visitors see.")
    }

    static var failedText: String {
        String(localized: "Anglesite couldn't fix it. Try again, or change the quotes in the file yourself.")
    }
}
