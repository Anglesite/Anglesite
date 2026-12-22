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

    private enum FixState: Equatable { case idle, working, done, failed, unreadable }
    @State private var state: FixState = .idle

    var body: some View {
        if state == .done {
            Label(Self.fixedText, systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        } else {
            // The button stays after a failure, with the reason beside it, so the owner can try
            // again at once (after saving the file in another editor, say).
            HStack(spacing: 8) {
                Button("Fix Punctuation") {
                    state = .working
                    Task {
                        let outcome = await onFix(path)
                        switch outcome {
                        case .repaired, .alreadyRepaired: state = .done
                        case .notUTF8: state = .unreadable
                        case .refused, .failed: state = .failed
                        }
                        AccessibilityNotification.Announcement(Self.announcement(for: state)).post()
                    }
                }
                .disabled(state == .working)
                .accessibilityHint(Text("Changes the punctuation in this file to match what visitors see."))
                switch state {
                case .working:
                    ProgressView().controlSize(.small)
                case .failed:
                    Label(Self.failedText, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .unreadable:
                    Label(Self.unreadableText, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .idle, .done:
                    EmptyView()
                }
            }
        }
    }

    private static func announcement(for state: FixState) -> String {
        switch state {
        case .done: return fixedText
        case .unreadable: return unreadableText
        case .idle, .working, .failed: return failedText
        }
    }

    static var fixedText: String {
        String(localized: "Fixed. Your file now has the same punctuation visitors see.")
    }

    static var failedText: String {
        String(localized: "Anglesite couldn't fix it. Try again, or change the quotes in the file yourself.")
    }

    /// The file isn't UTF-8 text (``TypesetSourceRepair/Outcome/notUTF8``): trying again won't help
    /// until the file is saved differently.
    static var unreadableText: String {
        String(localized: "This file has characters Anglesite can't read, so it wasn't changed. Change the quotes in the file yourself.")
    }
}
