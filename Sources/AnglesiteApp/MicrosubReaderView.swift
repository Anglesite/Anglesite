import SwiftUI
import AppKit
import AnglesiteCore

/// Main-pane Reader surface (Website ▸ Reader…, V-4.3 #365): sign in, follow a feed, and read the
/// resulting timeline. Mirrors `ProjectCleanupView`'s wiring shape — a dedicated pane with its own
/// model, no in-content pane picker (#519's toolbar/View-menu switcher stays the only navigation).
struct MicrosubReaderView: View {
    @Bindable var reader: MicrosubReaderModel
    /// The raw error text the alert's Show Details button opened; non-nil shows the sheet.
    @State private var shownErrorDetail: FailureDetailsItem?

    var body: some View {
        Group {
            switch reader.signInState {
            case .signedOut, .awaitingCallback:
                signInContent
            case .signedIn:
                readerContent
            }
        }
        .navigationSubtitle("Reader")
        // An alert can't hold a disclosure, so its Show Details button opens the thrown error's
        // text in a sheet instead (#2292). The summary never quotes that text.
        .alert(
            reader.errorTitle,
            isPresented: Binding(
                get: { reader.errorMessage != nil },
                set: { if !$0 { reader.dismissError() } }),
            presenting: reader.errorFailure
        ) { failure in
            if let detail = failure.detail {
                Button("Show Details") {
                    reader.dismissError()
                    // Present on the next main-actor turn, after the alert has started closing:
                    // some macOS releases drop a sheet presented in the same action (#2324 review).
                    Task { @MainActor in shownErrorDetail = FailureDetailsItem(detail: detail) }
                }
            }
            if reader.errorRetry != nil {
                Button("Try Again") { Task { await reader.retryAfterError() } }
            }
            Button("OK", role: .cancel) { reader.dismissError() }
        } message: { failure in
            Text(failure.summary)
        }
        .sheet(item: $shownErrorDetail) { item in
            FailureDetailsSheet(detail: item.detail)
        }
    }

    @ViewBuilder
    private var signInContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Sign in to read your feeds")
                .font(.title2)
            Text("The Reader follows feeds and stores your timeline on this site's own Microsub endpoint — sign in as this site's owner to use it.")
                .foregroundStyle(.secondary)

            if reader.signInState == .awaitingCallback {
                Text("Approve sign-in in your browser, then copy the final URL from the address bar (it will fail to load — that's expected) and paste it here.")
                TextField("Pasted callback URL", text: $reader.pastedCallbackText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await reader.completeSignIn() } }
                HStack {
                    Button("Complete Sign In") { Task { await reader.completeSignIn() } }
                        .disabled(reader.pastedCallbackText.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Cancel", role: .cancel) { reader.cancelSignIn() }
                }
            } else {
                Button("Sign In…") { Task { await reader.startSignIn() } }
                    .disabled(!reader.canStartSignIn)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var readerContent: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Follow a feed or site URL…", text: $reader.followURLText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await reader.follow() } }
                Button("Follow") { Task { await reader.follow() } }
                    .disabled(reader.followURLText.trimmingCharacters(in: .whitespaces).isEmpty)
                Spacer()
                Button("Sign Out") { reader.signOut() }
            }
            .padding()

            if !reader.channels.isEmpty {
                Picker("Channel", selection: channelSelection) {
                    ForEach(reader.channels) { channel in
                        Text(channel.unread.map { $0 > 0 ? "\(channel.name) (\($0))" : channel.name } ?? channel.name)
                            .tag(channel.id)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal)
            }

            ForEach(reader.privateFeeds) { privateFeedNotice($0) }

            List {
                if reader.timeline.isEmpty && !reader.isLoading {
                    Text("No entries yet — follow a feed above to get started.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(reader.timeline) { entry in
                        timelineRow(entry)
                    }
                }
            }
        }
        .task {
            if reader.channels.isEmpty {
                await reader.loadChannels()
            } else {
                // A sign-in can end while the window stays open for days.
                await reader.loadPrivateFeeds()
            }
        }
    }

    /// One followed feed that shows nothing until the owner signs in at that site (#1571).
    @ViewBuilder
    private func privateFeedNotice(_ feed: MicrosubPrivateFeed) -> some View {
        HStack {
            Image(systemName: "lock")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            if feed.signInEnded {
                Text("Your sign-in to \(feed.siteName) has ended. Sign in again to get its new posts.")
            } else {
                Text("\(feed.siteName) shows this feed only to people who sign in.")
            }
            Spacer()
            if reader.signingInFeed == feed.url {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Signing in…")
            }
            Button("Unfollow") { Task { await reader.unfollow(feed) } }
                .disabled(reader.signingInFeed != nil)
            Button("Sign In…") { Task { await reader.signIn(to: feed) } }
                .disabled(reader.signingInFeed != nil)
        }
        .padding(.horizontal)
        .padding(.top, 8)
        // Each notice has the same two buttons, so VoiceOver has to hear which feed they are for.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(feed.siteName)
    }

    private var channelSelection: Binding<String> {
        Binding(
            get: { reader.selectedChannelID ?? reader.channels.first?.id ?? "" },
            set: { reader.selectChannel($0) }
        )
    }

    @ViewBuilder
    private func timelineRow(_ entry: MicrosubTimelineEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.name ?? entry.summary ?? entry.content?.text ?? entry.url ?? "Untitled entry")
                .font(.headline)
                .lineLimit(2)
            HStack(spacing: 8) {
                if let author = entry.author?.name {
                    Text(author)
                }
                if let published = entry.published {
                    Text(published)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .contextMenu {
            // A feed can name any address, and other kinds open other apps.
            if let address = entry.url.flatMap({ WebAddress($0) }), address.isWeb, let url = address.url {
                Button("Open in Browser") { NSWorkspace.shared.open(url) }
            }
        }
    }
}
