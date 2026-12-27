// Sources/AnglesiteMobile/SiteSplitScreen.swift
import SwiftUI
import AnglesiteIOS
import AnglesiteCore
import AnglesiteMobileCore

/// The app's shell (#869, design §3): one `NavigationSplitView`, adaptive — three columns on
/// iPad (sites/content-types sidebar, post list, composer), collapsing to a single
/// `NavigationStack` on iPhone. Single scene, no multi-window for v1.
///
/// Sessions come from the shell's ``MicropubSessionProviding`` — in production
/// ``StoredMicropubSessions``, which assembles a session from the credential the IndieAuth
/// onboarding flow (#868) stored plus a fresh endpoint discovery. A site with no stored
/// credential shows `SiteSignInScreen` in the content pane; there is no unauthenticated browse
/// path (design §6).
///
/// Every decision — what a site switch resets, how a session resolves, position persistence,
/// the per-site Edit Site models, the App Intent hand-off — lives in `SiteShellModel`
/// (`AnglesiteMobileCore`, tested under `swift test`, #1968). This view owns discovery
/// (`SitePickerModel`), forwards the lifecycle triggers, and renders.
struct SiteSplitScreen: View {
    @State private var sitePicker = SitePickerModel()
    /// The app's shell model, which the menu bar's commands act on too.
    let shell: SiteShellModel

    var body: some View {
        @Bindable var shell = shell
        NavigationSplitView {
            sidebar
                .navigationTitle(Text("Anglesite"))
        } content: {
            contentPane
                .navigationTitle(contentTitle)
        } detail: {
            detailPane
        }
        .task { await sitePicker.refresh() }
        .task(id: shell.selectedSite?.id) { await shell.resolveSession() }
        .onChange(of: sitePicker.state) { _, newState in shell.discoverySettled(newState) }
        .onChange(of: shell.selectedTypeID) { _, _ in shell.persistPosition() }
        .onChange(of: shell.selection) { _, _ in shell.persistPosition() }
        .onChange(of: shell.postList?.state) { _, newState in shell.postListStateChanged(newState) }
        .fullScreenCover(item: $shell.editingSite) { site in
            if let model = shell.editSession(for: site) {
                EditSiteScreen(model: model)
            }
        }
        // The Edit Site App Intent's hand-off (the iOS twin of WindowRouter): the shell
        // consumes the request and walks into that site's session.
        .onChange(of: shell.editSessionRouter.requestedSiteID) { _, _ in shell.handleEditSessionRequest() }
        .safeAreaInset(edge: .top) { continueEditingBanner }
    }

    // MARK: - Sidebar (sites + content types)

    @ViewBuilder
    private var sidebar: some View {
        switch sitePicker.state {
        case .loading:
            ProgressView("Finding your sites…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .iCloudUnavailable:
            ContentUnavailableView {
                Label("iCloud Unavailable", systemImage: "icloud.slash")
            } description: {
                Text("Sign in to iCloud and turn on iCloud Drive to see your Anglesite sites.")
            } actions: {
                Button("Try Again") { Task { await sitePicker.refresh() } }
                    .buttonStyle(.borderedProminent)
            }
        case .empty:
            ContentUnavailableView {
                Label("No Sites Found", systemImage: "globe")
            } description: {
                Text("No sites found — create a site in Anglesite on your Mac first.")
            } actions: {
                Button("Refresh") { Task { await sitePicker.refresh() } }
                    .buttonStyle(.borderedProminent)
            }
        case .sites(let sites):
            List(selection: sidebarSelection) {
                Section("Sites") {
                    ForEach(sites) { site in
                        Label {
                            Text(verbatim: site.displayName)
                        } icon: {
                            Image(systemName: "globe")
                        }
                        .tag(SiteShellModel.SidebarSelection.site(site.id))
                        .contextMenu {
                            Button {
                                shell.resumeEditing(site)
                            } label: {
                                Label("Edit Site", systemImage: "paintbrush.pointed")
                            }
                        }
                    }
                }
                if shell.selectedSite != nil {
                    Section("Content") {
                        Label {
                            Text("All Posts")
                        } icon: {
                            Image(systemName: "tray.full")
                        }
                        .tag(SiteShellModel.SidebarSelection.allPosts)
                        ForEach(shell.postTypes) { descriptor in
                            Label {
                                Text(verbatim: descriptor.displayName)
                            } icon: {
                                Image(systemName: "square.and.pencil")
                            }
                            .tag(SiteShellModel.SidebarSelection.type(descriptor.id))
                        }
                    }
                }
            }
            .refreshable { await sitePicker.refresh() }
        }
    }

    @ToolbarContentBuilder
    private func siteSwitcherToolbarItem(site: SitePickerModel.DiscoveredSite) -> some ToolbarContent {
        // Hidden entirely below 2 sites.
        if shell.discoveredSites.count >= 2 {
            ToolbarItem(placement: .navigation) {
                SiteSwitcherMenu(sites: shell.discoveredSites, selected: site, onSelect: shell.selectSite)
            }
        }
    }

    /// One `List` selection over both sections, routed through the shell.
    private var sidebarSelection: Binding<SiteShellModel.SidebarSelection?> {
        Binding(
            get: { shell.sidebarSelection },
            set: { shell.select(sidebar: $0) }
        )
    }

    // MARK: - Content (post list)

    private var contentTitle: Text {
        if let descriptor = shell.contentTitleDescriptor {
            return Text(verbatim: descriptor.displayName)
        }
        return Text("All Posts")
    }

    @ViewBuilder
    private var contentPane: some View {
        @Bindable var shell = shell
        if let site = shell.selectedSite {
            Group {
                switch shell.sessionState {
                case .none, .checking:
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .signedOut:
                    // #868's onboarding flow, embedded: when it lands signed-in, re-resolve so
                    // the freshly stored credential becomes this shell's session.
                    SiteSignInScreen(site: site) {
                        Task { await shell.resolveSession() }
                    }
                case .ready:
                    if let postList = shell.postList {
                        PostListScreen(
                            model: postList,
                            collection: shell.selectedCollection,
                            selection: $shell.selection
                        )
                        .toolbar {
                            ToolbarItem(placement: .primaryAction) {
                                newPostButton
                            }
                        }
                    }
                }
            }
            .toolbar {
                siteSwitcherToolbarItem(site: site)
                // Available regardless of Micropub sign-in state: editing rides the P2P
                // session's pairing, not the posting shell's IndieAuth credential (#1431).
                ToolbarItem(placement: .secondaryAction) {
                    Button {
                        shell.presentEditSession(for: site)
                    } label: {
                        Label("Edit Site", systemImage: "paintbrush.pointed")
                    }
                }
            }
        } else {
            ContentUnavailableView {
                Label("Pick a Site", systemImage: "globe")
            } description: {
                Text("Choose one of your sites to see its posts.")
            }
        }
    }

    /// Starts a new composition — of the sidebar-selected type, or `note` (the quickest
    /// capture) when browsing all posts.
    private var newPostButton: some View {
        Button {
            shell.startNewPost()
        } label: {
            Label("New Post", systemImage: "square.and.pencil")
        }
    }

    // MARK: - Detail (composer)

    @ViewBuilder
    private var detailPane: some View {
        if shell.session != nil, let site = shell.selectedSite, shell.selection != nil {
            ComposerPane(shell: shell)
            // A fresh pane per composer: its state must never leak across posts.
            .id(shell.composerGeneration)
            .toolbar {
                siteSwitcherToolbarItem(site: site)
            }
        } else {
            ContentUnavailableView {
                Label("Nothing Selected", systemImage: "square.and.pencil")
            } description: {
                Text("Pick a post to edit, or start a new one.")
            }
        }
    }

    /// A dismissible, non-modal "Continue editing…" offer (#1436, design §8.6 / platform spec
    /// §4: re-offer a warm session after relaunch rather than silently dropping it — never a
    /// sheet or alert for this, per §4's "don't use an alert for routine information").
    @ViewBuilder
    private var continueEditingBanner: some View {
        let warmSites = shell.warmSites
        if !warmSites.isEmpty {
            VStack(spacing: 8) {
                ForEach(warmSites) { site in
                    // One row while it fits; in a narrow window or at a large text size the buttons
                    // go under the question rather than squeeze it (#1435).
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            continueEditingQuestion(for: site)
                            Spacer()
                            continueEditingAnswers(for: site)
                        }
                        VStack(alignment: .leading) {
                            continueEditingQuestion(for: site)
                            HStack { continueEditingAnswers(for: site) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(12)
            .background(.thinMaterial)
        }
    }

    private func continueEditingQuestion(for site: SitePickerModel.DiscoveredSite) -> some View {
        Label {
            Text("Continue editing \(site.displayName)?")
        } icon: {
            Image(systemName: "paintbrush.pointed")
        }
    }

    @ViewBuilder
    private func continueEditingAnswers(for site: SitePickerModel.DiscoveredSite) -> some View {
        Button("Continue") {
            shell.resumeEditing(site)
        }
        .buttonStyle(.borderedProminent)
        Button("Not Now") {
            shell.declineWarmSession(for: site)
        }
        .buttonStyle(.bordered)
    }
}

/// Shows the shell's composer for the current selection: a fresh model for a new post (restoring any
/// interrupted draft of the same site + type), or an async `q=source` load for an existing one. The
/// model lives in `SiteShellModel`, so what the owner typed is still there when a resized window
/// rebuilds this pane (#1435). Only the failure copy lives here.
private struct ComposerPane: View {
    let shell: SiteShellModel

    var body: some View {
        // A real container, so that `.task` runs once for the pane and not again for each state.
        ZStack {
            switch shell.composerState {
            case .ready(let model):
                ComposeScreen(model: model, onSent: { Task { await shell.postList?.refresh() } })
            case .failed(let failure):
                ContentUnavailableView {
                    Label("Couldn't Open Post", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: Self.describe(failure))
                } actions: {
                    Button("Try Again") { Task { await shell.loadComposer() } }
                        .buttonStyle(.borderedProminent)
                }
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { await shell.loadComposer() }
    }

    private static func describe(_ failure: ComposerLoadFailure) -> String {
        switch failure {
        case .unavailableContentType:
            return String(localized: "That content type isn't available.")
        case .uneditablePostType:
            return String(localized: "This post's type isn't one this app can edit.")
        case .postFetchFailed:
            return String(localized: "The post couldn't be loaded from your site.")
        }
    }
}
