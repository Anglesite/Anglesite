import AnglesiteCore
import SwiftUI

/// "Allow This Number…" on a phone number that stopped a publish or a backup. The check doesn't tell
/// the app the number, so the button first finds it in the site's files and shows it whole: the owner
/// sees which number everyone will be able to read before they allow it.
///
/// Like the other repairs, it doesn't publish. The owner does that when ready.
struct AllowPhoneNumberButton: View {
    /// What the button asks of the site's window.
    struct Actions {
        /// The numbers that fit the check's excerpt, the best match first.
        let find: @MainActor (_ excerpt: String?) async -> [PublicPhoneNumbers.Candidate]
        /// Allows one number; whether that worked.
        let allow: @MainActor (PublicPhoneNumbers.Candidate) async -> Bool
    }

    let excerpt: String?
    let actions: Actions

    private enum Step: Equatable { case idle, working, done, notFound, failed }
    @State private var step: Step = .idle
    @State private var candidates: [PublicPhoneNumbers.Candidate] = []
    @State private var isChoosing = false

    /// A longer list scrolls, so that the popover fits on the screen. An imported site can have many
    /// numbers, and the check masks every digit when an allowed number ends the same way.
    private static let countBeforeScrolling = 6

    var body: some View {
        if step == .done {
            Label(Self.allowedText, systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        } else {
            HStack(spacing: 8) {
                Button("Allow This Number…") {
                    step = .working
                    Task {
                        candidates = await actions.find(excerpt)
                        step = candidates.isEmpty ? .notFound : .idle
                        isChoosing = !candidates.isEmpty
                        if candidates.isEmpty { AccessibilityNotification.Announcement(Self.notFoundText).post() }
                    }
                }
                .disabled(step == .working)
                .accessibilityHint(Text("Shows the phone number, and lets you make it public."))
                .popover(isPresented: $isChoosing) { choices }
                switch step {
                case .working:
                    ProgressView().controlSize(.small)
                case .notFound:
                    problem(Self.notFoundText)
                case .failed:
                    problem(Self.failedText)
                case .idle, .done:
                    EmptyView()
                }
            }
        }
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Everyone can read a number that you allow, on every page of your site.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if candidates.count > Self.countBeforeScrolling {
                ScrollView { rows.padding(.trailing, 12) }
                    .frame(height: 300)
            } else {
                rows
            }
        }
        .padding(16)
        .frame(width: 340)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(candidates) { candidate in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: candidate.written)
                            .font(.body.monospacedDigit())
                            .textSelection(.enabled)
                        Text("In \(candidate.file)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    Button("Allow") { allow(candidate) }
                        .accessibilityLabel(Text("Allow \(candidate.written)"))
                }
            }
        }
    }

    private func allow(_ candidate: PublicPhoneNumbers.Candidate) {
        isChoosing = false
        step = .working
        Task {
            step = await actions.allow(candidate) ? .done : .failed
            AccessibilityNotification.Announcement(step == .done ? Self.allowedText : Self.failedText).post()
        }
    }

    private func problem(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.circle")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    static var allowedText: String {
        String(localized: "Allowed. This number no longer stops a publish.")
    }

    static var notFoundText: String {
        String(localized: "Anglesite couldn't find this number in your site's files. Choose Show the Page, then type the number there yourself or delete it.")
    }

    static var failedText: String {
        String(localized: "Anglesite couldn't allow this number. Try again.")
    }
}
