import SwiftUI
import AnglesiteCore

/// The site window's save status (#2289, `SiteToolbarItemID.saveStatus`): a quiet answer to "is
/// my work saved?", beside `PublishStatusView`'s "what do visitors see?".
///
/// A word plus a status dot, never color alone; with Differentiate Without Color on, the dot
/// becomes a symbol. Only "Couldn't save" uses the danger color, and its popover offers Try Again.
/// "Saved on this Mac" (iCloud waits) reassures in the calm secondary color.
///
/// `SaveStatusPresenter` keeps it quiet: a save under about a second never shows "Saving…", and
/// once "Saving…" shows it holds long enough to read. VoiceOver hears changes by
/// `SaveStatus.shouldAnnounce(from:to:)`, without moving focus.
struct SaveStatusView: View {
    let status: SaveStatus
    let onTryAgain: () -> Void

    @State private var presenter = SaveStatusPresenter()
    @State private var popoverPresented = false
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @ScaledMetric(relativeTo: .body) private var glyphSize = 11

    private var shown: SaveStatus { presenter.displayed }

    var body: some View {
        Button {
            popoverPresented.toggle()
        } label: {
            HStack(spacing: 5) {
                indicator
                Text(shown.title)
                    .font(.callout)
                    .foregroundStyle(shown.isProblem ? Color.red : Color.secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(shown.explanation)
        .accessibilityLabel(Text("Save status"))
        .accessibilityValue(Text(shown.title))
        .accessibilityHint(shown.offersRetry
            ? Text("Shows what went wrong and Try Again")
            : Text("Shows whether your changes are saved"))
        .popover(isPresented: $popoverPresented, arrowEdge: .top) {
            details
                .padding(14)
                .frame(width: 300)
        }
        .onAppear { presenter = SaveStatusPresenter(status) }
        .onChange(of: status) { _, newStatus in
            let before = presenter.displayed
            presenter.receive(newStatus, at: .now)
            announceIfNeeded(from: before)
        }
        // Wakes at the presenter's next deadline (show "Saving…" after a second, or end its hold).
        .task(id: presenter.nextDeadline) {
            guard let deadline = presenter.nextDeadline else { return }
            let delay = deadline.timeIntervalSinceNow
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
            }
            let before = presenter.displayed
            presenter.advance(to: .now)
            announceIfNeeded(from: before)
        }
    }

    private func announceIfNeeded(from before: SaveStatus) {
        let after = presenter.displayed
        guard after != before, SaveStatus.shouldAnnounce(from: before, to: after) else { return }
        AccessibilityNotification.Announcement(after.title).post()
    }

    @ViewBuilder
    private var indicator: some View {
        if differentiateWithoutColor {
            Image(systemName: shown.symbolName)
                .font(.system(size: glyphSize, weight: .semibold))
                .foregroundStyle(color)
                .accessibilityHidden(true)
        } else {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
        }
    }

    private var color: Color { shown.isProblem ? .red : .secondary }

    @ViewBuilder
    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(shown.title).font(.headline)
            Text(shown.explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if case .failed(let reason) = shown {
                FailureDetailsView(detail: reason)
                Button("Try Again") {
                    popoverPresented = false
                    onTryAgain()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}

extension SaveStatus {
    /// The status word in the toolbar. Localized here, not in `AnglesiteCore` (see `SaveStatus`).
    var title: String {
        switch self {
        case .saved: String(localized: "Saved")
        case .edited: String(localized: "Edited")
        case .saving: String(localized: "Saving…")
        case .savedOffline: String(localized: "Saved on this Mac")
        case .failed: String(localized: "Couldn't save")
        }
    }

    /// One sentence on what the status means for the owner's work.
    var explanation: String {
        switch self {
        case .saved:
            String(localized: "All your changes are saved.")
        case .edited:
            String(localized: "Your changes save when you leave this page, choose Save, or close the window.")
        case .saving:
            String(localized: "Your changes are being saved.")
        case .savedOffline:
            String(localized: "Your changes are safe on this Mac. They go to iCloud when it's available.")
        case .failed:
            String(localized: "Your latest changes aren't saved yet. They stay here while you try again.")
        }
    }
}
