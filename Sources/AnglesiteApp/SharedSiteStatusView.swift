import AnglesiteCore
import SwiftUI

/// The team's part of the toolbar, in the place of the iCloud status: who changed what last, and if
/// this person's copy has it. A site that one person edits shows nothing here.
struct SharedSiteStatusView: View {
    let status: SharedSiteSchedule.Status
    let onCheckNow: () -> Void

    @State private var popoverPresented = false
    @ScaledMetric(relativeTo: .body) private var glyphSize = 11

    var body: some View {
        Button {
            popoverPresented.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: glyphSize, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(explanation)
        .accessibilityLabel(Text("Team status"))
        .accessibilityValue(Text(title))
        .accessibilityHint(Text("Shows what your team changed"))
        .popover(isPresented: $popoverPresented, arrowEdge: .top) {
            details
                .padding(14)
                .frame(width: 300)
        }
    }

    private var symbol: String {
        if status.needsNewerApp { return "arrow.down.app" }
        if status.isWaiting { return "clock" }
        return status.problem == nil ? "person.2" : "person.2.slash"
    }

    private var title: String {
        if status.needsNewerApp { return String(localized: "Update Anglesite") }
        if status.isWaiting { return String(localized: "Changes wait") }
        if status.problem != nil { return String(localized: "Couldn't check for changes") }
        return newest ?? String(localized: "Up to date with your team")
    }

    /// The newest publish of a teammate as one short sentence.
    private var newest: String? {
        guard let publish = status.newest else { return nil }
        let name = publish.author.isEmpty ? String(localized: "A teammate") : publish.author
        let time = publish.date.formatted(.relative(presentation: .named))
        return switch status.subject {
        case .page(let page)?: String(localized: "\(name) changed “\(page)”, \(time)")
        case .pages(let count)?: String(localized: "\(name) changed \(count) pages, \(time)")
        case .site?, nil: String(localized: "\(name) changed the site, \(time)")
        }
    }

    private var explanation: String {
        if status.needsNewerApp {
            return String(localized: "A teammate has a newer version of Anglesite. You can go on with your pages. Update Anglesite to get its new functions for this site.")
        }
        if status.isWaiting { return String(localized: "Your team has changes for this site. They come in when you stop typing.") }
        if status.problem != nil {
            return String(localized: "Your work is saved on this Mac. Anglesite tries again each minute and gets your team's changes when it can.")
        }
        return String(localized: "Your copy has everything that your team published.")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            Text(explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !status.openPaths.isEmpty {
                Text("You and a teammate changed the same text. Yours stays in your copy, and Anglesite asks which one to keep when you publish.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem = status.problem { FailureDetailsView(detail: problem) }
            Divider()
            HStack {
                if let checkedAt = status.checkedAt {
                    Text("Last checked \(checkedAt, format: .relative(presentation: .named))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Check Now", action: onCheckNow)
            }
        }
    }
}
