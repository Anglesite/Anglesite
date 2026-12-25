import SwiftUI
import AnglesiteCore

/// Website ▸ Earlier Versions… (#2213, design doc §2): the site's publishes, newest first, and
/// going back to one. No confirmation step: going back is itself reversible from here (Edit ▸ Undo
/// Go Back, or going back to the row that was live), so SC 3.3.4 is met without one.
///
/// Keyboard: the list takes arrow keys, and Return goes back to the selected version.
struct EarlierVersionsSheetView: View {
    @Bindable var model: EarlierVersionsModel
    /// The live address, for "This changes …".
    let siteURL: URL?
    /// Whether the site's articles live in EmDash, so going back changes design and pages only, and
    /// which pages a publish changed isn't known (#2484).
    let isEmDashSite: Bool
    let onSignIn: () -> Void
    /// The sheet's own undo manager: the one Edit ▸ Undo uses while the sheet is key.
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                title: String(localized: "Earlier Versions"),
                subtitle: String(localized: "Go back to a version you published before.")
            ) {
                Image(systemName: "clock.arrow.circlepath").font(.title3)
            }
            Divider()
            if model.rows.isEmpty {
                ContentUnavailableView(
                    String(localized: "No earlier versions yet"),
                    systemImage: "clock",
                    description: Text("Versions appear here each time your site is published."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    list.frame(minWidth: 260, idealWidth: 300)
                    Divider()
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(16)
                }
            }
            Divider()
            footer
        }
        .frame(minWidth: 640, idealWidth: 720, minHeight: 400, idealHeight: 480)
        .onChange(of: model.selection) { _, _ in
            Task { await model.loadSelectionDetail() }
        }
        .onChange(of: model.rebuildingID) { _, rebuildingID in
            guard rebuildingID != nil else { return }
            AccessibilityNotification.Announcement(String(localized: "Building this version again")).post()
        }
        .onChange(of: undoManager, initial: true) { _, manager in
            model.undoManager = manager
        }
    }

    // MARK: List

    private var list: some View {
        List(model.rows, selection: $model.selection) { row in
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(row.entry.publishedAt, format: .relative(presentation: .named))
                    if row.isLive {
                        Text("Live now")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                }
                if let changes = changesSummary(row) {
                    Text(changes)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 2)
            // Shown relatively, spoken absolutely (design doc §6).
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(rowLabel(row))
            .tag(row.id)
        }
        .listStyle(.inset)
        .accessibilityLabel(Text("Earlier versions"))
    }

    private func rowLabel(_ row: EarlierVersion) -> String {
        let date = row.entry.publishedAt.formatted(.dateTime.weekday(.wide).month(.wide).day().hour().minute())
        var parts = [date]
        if row.isLive { parts.append(String(localized: "Live now")) }
        if let changes = changesSummary(row) { parts.append(changes) }
        return parts.joined(separator: ", ")
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        if let row = model.selectedRow {
            VStack(alignment: .leading, spacing: 12) {
                Text("Published \(row.entry.publishedAt, format: .dateTime.weekday(.wide).month(.wide).day().hour().minute())")
                    .font(.headline)
                if row.isLive {
                    Text("Visitors see this version now.")
                        .foregroundStyle(.secondary)
                    if row.isRebuilt {
                        Text("Cloudflare no longer had this version, so Anglesite built it again. Its pages can look a little different from before.")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    // An EmDash site's pages aren't files, so a comparison of files would say they
                    // stay the same. The line about articles below says what changes instead.
                    if !isEmDashSite, let pages = model.pagesChanged(goingBackTo: row) {
                        Text(pages.isEmpty
                             ? String(localized: "Your pages will look the same; only design or code will change.")
                             : String(localized: "These pages will go back to how they were: \(pageList(pages))"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let siteURL {
                        Text("This changes \(siteURL.host() ?? siteURL.absoluteString). Your site's files stay as they are.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if isEmDashSite {
                        Text("Your articles stay as they are; this changes the design and pages only.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Automatic publishing pauses afterwards, so your newer changes don't replace it.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if model.rebuildingID == row.id {
                    Text("Cloudflare no longer has this version, so Anglesite is building it again. This can take a few minutes, and the pages can look a little different from before.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let failure = model.failure, model.failedID == row.id {
                    Label(failure.ownerMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.primary)
                        .symbolRenderingMode(.multicolor)
                        .fixedSize(horizontal: false, vertical: true)
                    if failure == .signInNeeded {
                        Button("Sign In to Cloudflare…", action: onSignIn)
                    }
                }
            }
            .font(.callout)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Text("You can go back to your last 100 publishes.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if model.isGoingBack {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(Text("Going back"))
            }
            Button("Done") { model.close() }
                .keyboardShortcut(.cancelAction)
            Button("Go Back to This Version") {
                Task {
                    await model.goBackToSelection()
                    if let failure = model.failure {
                        AccessibilityNotification.Announcement(failure.ownerMessage).post()
                    } else if let live = model.liveRow {
                        let date = live.entry.publishedAt.formatted(.dateTime.weekday(.wide).month(.wide).day().hour().minute())
                        var announcement = String(localized: "Went back to the version from \(date)")
                        if live.isRebuilt {
                            announcement += ". " + String(localized: "Cloudflare no longer had this version, so Anglesite built it again. Its pages can look a little different from before.")
                        }
                        AccessibilityNotification.Announcement(announcement).post()
                    }
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(model.selectedRow == nil || model.selectedRow?.isLive == true || model.isGoingBack)
        }
        .padding(12)
    }

    // MARK: Copy

    private func changesSummary(_ row: EarlierVersion) -> String? {
        switch EarlierVersions.changes(in: row, serverRendered: isEmDashSite) {
        case .pages(let routes) where routes.isEmpty: String(localized: "No page changes")
        case .pages(let routes): String(localized: "Changed \(pageList(routes))")
        case .designOrCode: String(localized: "Design or code changed")
        case nil: nil
        }
    }

    private func pageList(_ routes: [String]) -> String {
        let names = routes.map { EarlierVersions.pageName(forRoute: $0) ?? String(localized: "Home") }
        return names.formatted(.list(type: .and))
    }
}
