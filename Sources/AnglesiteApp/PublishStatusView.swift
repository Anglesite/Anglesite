import SwiftUI
import AnglesiteCore

/// The site window's publish status (#2212, `SiteToolbarItemID.publishStatus`): an always-visible
/// answer to "what do visitors see right now?" while the site publishes in the background (#357).
///
/// A word plus a status dot, never color alone; with Differentiate Without Color on, the dot
/// becomes a symbol. Clicking shows the public address and when the site last went live, or, for
/// "Not published", opens the blocked-publish sheet that says what the safety check found.
///
/// VoiceOver hears settled outcomes as announcements, without moving focus, by
/// `PublishStatus.shouldAnnounce(from:to:)`: problems when they begin, and Live only when it ends
/// one. A routine edit's Changes waiting → Publishing… → Live stays quiet, so it never talks over
/// the owner's typing.
struct PublishStatusView: View {
    let status: PublishStatus
    let lastPublished: SiteSettings.LastPublished?
    /// Whether the blocked-publish sheet has findings to show. If not (they belong to an earlier
    /// run), "Not published" shows the popover like every other status.
    let canShowBlockedDetails: Bool
    let onShowBlockedDetails: () -> Void
    /// Resumes automatic publishing, from the Publishing paused popover (#2213).
    let onResume: () -> Void
    /// When the version visitors see was published, for the paused copy: after going back, the
    /// version gone back to, not the newest publish (#2213).
    var liveVersionDate: Date? = nil
    /// Opens Earlier Versions, from the popover's "See earlier versions" link; `nil` hides it.
    var onShowEarlierVersions: (() -> Void)? = nil

    @State private var popoverPresented = false
    /// The last status that isn't transient, which `shouldAnnounce` compares against.
    @State private var lastSettled: PublishStatus?
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @ScaledMetric(relativeTo: .body) private var glyphSize = 11

    var body: some View {
        Button {
            if opensBlockedSheet {
                onShowBlockedDetails()
            } else {
                popoverPresented.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                indicator
                Text(status.title)
                    .font(.callout)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(status.explanation)
        .accessibilityLabel(Text("Publish status"))
        .accessibilityValue(Text(status.title))
        .accessibilityHint(opensBlockedSheet
            ? Text("Shows what the safety check found")
            : Text("Shows where your site is live and when it was last published"))
        .popover(isPresented: $popoverPresented, arrowEdge: .top) {
            details
                .padding(14)
                .frame(width: 300)
        }
        .onChange(of: status) { oldStatus, newStatus in
            guard !newStatus.isTransient else { return }
            let previous = lastSettled ?? oldStatus
            lastSettled = newStatus
            guard PublishStatus.shouldAnnounce(from: previous, to: newStatus) else { return }
            AccessibilityNotification.Announcement(newStatus.title).post()
        }
    }

    private var opensBlockedSheet: Bool { status.opensBlockedSheet && canShowBlockedDetails }

    @ViewBuilder
    private var indicator: some View {
        if differentiateWithoutColor {
            Image(systemName: status.symbolName)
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

    private var color: Color {
        switch status.tone {
        case .good: .green
        case .neutral: .secondary
        case .waiting: .yellow
        case .attention: .orange
        case .problem: .red
        }
    }

    @ViewBuilder
    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(status.title).font(.headline)
            if status == .paused, let shownDate = liveVersionDate ?? lastPublished?.date {
                Text("Your site is showing the version from \(shownDate, format: .dateTime.weekday(.wide).month(.wide).day().hour().minute()). New changes won't be published until you resume.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(status.explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if status == .paused {
                Button("Resume Publishing") {
                    popoverPresented = false
                    onResume()
                }
                .keyboardShortcut(.defaultAction)
            }
            if case .failed(let reason) = status, let detail = OwnerFacingCopy.operation(reason: reason, exitCode: nil).detail {
                FailureDetailsView(detail: detail)
            }
            if case .waitingToPublish(let reason) = status {
                FailureDetailsView(detail: reason)
            }
            if let lastPublished {
                Divider()
                Link(destination: lastPublished.url) {
                    Text(lastPublished.url.host() ?? lastPublished.url.absoluteString)
                }
                .font(.callout)
                Text("Last published \(lastPublished.date, format: .relative(presentation: .named))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let onShowEarlierVersions {
                Button("See earlier versions") {
                    popoverPresented = false
                    onShowEarlierVersions()
                }
                .buttonStyle(.link)
                .font(.callout)
            }
        }
    }
}

extension PublishStatus {
    /// The status word in the toolbar. Localized here, not in `AnglesiteCore` (see `PublishStatus`).
    var title: String {
        switch self {
        case .live: String(localized: "Live")
        case .notPublishedYet: String(localized: "Not published yet")
        case .changesWaiting, .waitingToPublish: String(localized: "Changes waiting")
        case .publishing: String(localized: "Publishing…")
        case .waitingForConnection: String(localized: "Waiting for connection")
        case .blocked: String(localized: "Not published")
        case .failed: String(localized: "Couldn't publish")
        case .paused: String(localized: "Publishing paused")
        }
    }

    /// One sentence on what the status means for visitors.
    var explanation: String {
        switch self {
        case .live:
            String(localized: "Visitors see your latest changes.")
        case .notPublishedYet:
            String(localized: "Your site isn't on the web yet. Choose Publish Site to put it there.")
        case .changesWaiting:
            String(localized: "Your latest changes will go live in a moment.")
        case .waitingToPublish:
            String(localized: "Your latest changes will go live once Anglesite can publish them.")
        case .publishing:
            String(localized: "Your latest changes are going live.")
        case .waitingForConnection:
            String(localized: "Your latest changes will go live when your Mac is back online.")
        case .blocked:
            String(localized: "A safety check stopped your latest changes from going live. Visitors still see the version before them.")
        case .failed(let reason):
            OwnerFacingCopy.operation(reason: reason, exitCode: nil).summary
        case .paused:
            String(localized: "Visitors see the last version you published. New changes won't be published until you resume.")
        }
    }
}
