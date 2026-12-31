import AppKit
import Foundation
import Observation
import AnglesiteCore
import AnglesiteIOS

/// The open site's social side: who follows it and whom it follows, its communities, what others
/// write to it, and the move from an old Mastodon account.
///
/// `SiteWindowModel` owns one for as long as its window is open. Each surface keeps its own model;
/// this type starts and stops them with the site, and decides which ones the site has. The window
/// shows them, because a surface takes the place of the open editor.
@MainActor
@Observable
final class SiteSocial {
    /// The site the window shows now. Set by the window as soon as both exist.
    @ObservationIgnored var openSite: () -> SiteStore.Site? = { nil }
    /// Publishes the open site as Publish Site does, for the move from Mastodon. `nil` when the
    /// window doesn't show the site with this id any more.
    @ObservationIgnored var publishSite: @MainActor (_ siteID: String) async -> DeployCommand.Result? = { _ in nil }

    /// Drives the main-pane Reader view (Website ▸ Reader…, V-4.3 #365): Microsub sign-in, follow,
    /// and timeline.
    var reader = MicrosubReaderModel()
    /// Drives the main-pane Followers view (Website ▸ Followers…, V-4.2 #364): the site's public
    /// ActivityPub followers collection, with lazily-enriched display identities.
    var followers = FollowersModel()
    /// Drives the main-pane Communities view (Website ▸ Communities…, V-5.1a #368): join/leave
    /// fediverse Group actors and read a per-group timeline.
    var communities = CommunitiesModel()
    /// Drives the main-pane Moderation view (Website ▸ Moderation…, V-5.1b/V-5.3 #907/#370):
    /// moderator display, and ban/remove actions over this site's members and posts.
    var moderation = ModerationModel()
    /// Drives the main-pane Contacts view (Website ▸ Contacts…, #966): the site's private list
    /// of known people, plus an opt-in Contacts.framework matching scan.
    var contacts = ContactsModel()
    /// Drives the main-pane Form Messages view (Website ▸ Form Messages…): what visitors sent with
    /// the site's form.
    var formMessages = FormMessagesModel()
    /// Drives the main-pane Forms view (Website ▸ Forms…, #2946): the forms that the owner makes.
    var forms = SiteFormsModel()
    /// Drives the Move from Mastodon assistant (Website ▸ Move from Mastodon…, #2671), and goes on
    /// with a move that has begun while the site is open.
    var mastodonMove = MastodonMoveModel()
    /// Drives Website ▸ Keep Old Mastodon Posts… (#2693).
    var oldPosts = OldPostsModel()

    /// Cached `SiteSettings.communityActorURL != nil`, refreshed once per site open and after every
    /// successful deploy (``refresh(settings:)``) — the gate for Website ▸ Moderation… (#907/#370).
    /// A cached `Bool` rather than a live synchronous read: `SiteConfigStore.read(from:fileManager:)`
    /// is documented as unsafe to call from `@MainActor` (it blocks on disk I/O), and
    /// ``canOpenModeration`` must be synchronous for `.disabled(...)` to read.
    private(set) var isHostedCommunity = false

    // MARK: - With the site

    /// Points every surface at `site` and starts what runs while it is open.
    ///
    /// - Parameter windowIsOpen: Whether the window still shows the site. Asked again after each wait,
    ///   because the window can close at any time while the site loads, and then nothing is left to
    ///   stop what starts here.
    func start(for site: CurrentSite, windowIsOpen: () -> Bool) async {
        // Before the network waits below.
        if windowIsOpen() { configureMastodonMove(for: site) }
        oldPosts.configure(sourceDirectory: site.sourceDirectory, configDirectory: site.configDirectory)
        formMessages.configure(configDirectory: site.configDirectory)
        forms.configure(sourceDirectory: site.sourceDirectory, configDirectory: site.configDirectory)
        // Form Messages… is there as soon as the site can have some.
        forms.onStartReceiving = { [weak self] in await self?.refresh(settings: $0) }
        reader.configure(site: site)
        followers.configure(site: site)
        await followers.loadPending()
        if windowIsOpen() { followers.startPendingPollingIfNeeded() }
        communities.configure(site: site)
        await moderation.configure(site: site)
        contacts.configure(site: site)
    }

    /// Stops the assistants that work on the site the window showed until now.
    func stopAssistants() {
        mastodonMove.stop()
        oldPosts.stop()
    }

    /// The window closes: stops everything that runs while the site is open.
    func stop() {
        stopAssistants()
        followers.stopPendingPolling()
        Task { [forms] in await forms.flush() }
    }

    /// Reads which surfaces the site has now. A publish can add one: creating a community and
    /// publishing it in the same window session enables Website ▸ Moderation… without closing and
    /// reopening the site (#1263 final review finding 4).
    func refresh(settings: SiteSettings?) async {
        isHostedCommunity = settings?.communityActorURL != nil
        // The second Moderation… gate (#2066) lives on the model that owns the queue, so the view
        // and this menu item read one flag; the same deploy that provisions the inbox flips it.
        await moderation.refreshCanReviewComments()
        await formMessages.refresh(settings: settings)
        await forms.refresh(settings: settings)
    }

    // MARK: - What the site has

    /// Website ▸ Moderation… (#907/#370) is only meaningful once this site is a *deployed*
    /// hosted community — `communityActorURL` is set by `DeployCoordinator.persistProvisionedResources`
    /// after a successful deploy with a Group actor (Phase 2), not at creation time. Unlike
    /// Communities/Followers (always enabled once a site is focused), a personal site or an
    /// undeployed community never enables this — there's nothing to moderate yet.
    /// Since #2066 also enabled when the held-comments queue applies
    /// (`ModerationModel.canReviewComments`: a decision model is installed *and* this site has a
    /// provisioned inbox), so the queue is reachable on a personal site with an inbox — and a
    /// site with neither never gets an item that opens an always-empty pane.
    var canOpenModeration: Bool { isHostedCommunity || moderation.canReviewComments }

    private var hasValidSite: Bool { openSite()?.isValid == true }

    /// Website ▸ Move from Mastodon… (#2671). A hosted community's actor is a group, so it has no
    /// owner's account to move to it.
    var canMoveFromMastodon: Bool { hasValidSite && !isHostedCommunity && mastodonMove.isConfigured }
    /// Website Settings' button for the assistant, or `nil` where there is nothing to move.
    var moveFromMastodonAction: (() -> Void)? {
        guard canMoveFromMastodon else { return nil }
        return { [mastodonMove] in mastodonMove.open() }
    }
    /// Website ▸ Keep Old Mastodon Posts… (#2693). The pages are plain files, so every kind of site
    /// can have them, wherever it publishes.
    var canKeepOldPosts: Bool { hasValidSite && oldPosts.isConfigured }

    // MARK: - One surface's data in another

    /// Ensures the Followers collection is loaded before a Contacts.framework matching scan
    /// runs, so a promotion suggestion doesn't come up empty just because the owner never opened
    /// Followers… this session (#966 design doc §5).
    func candidateFollowerURLsForContactsMatching() async -> [URL] {
        if followers.state == .idle {
            await followers.load()
        }
        return followers.rows.map(\.actor)
    }

    // MARK: - Move from Mastodon (#2671)

    private func configureMastodonMove(for site: CurrentSite) {
        let siteID = site.id
        mastodonMove.configure(
            site: .init(id: siteID, sourceDirectory: site.sourceDirectory, configDirectory: site.configDirectory),
            actions: .init(
                signIn: { page in
                    do {
                        return try await SiteMicropubSignIn().authenticate(
                            authorizeURL: page, callbackScheme: MastodonMoveModel.callbackScheme)
                    } catch is SiteWebAuthenticationCancelled {
                        return nil
                    }
                },
                publish: { [publishSite] in
                    // Its own task: closing the window stops the assistant, but a publish that has
                    // begun runs to its end, like any other (#526).
                    let result = await Task { await publishSite(siteID) }.value
                    return MastodonMoveFailure.outcome(of: result)
                },
                openPage: { NSWorkspace.shared.open($0) },
                copy: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString($0, forType: .string)
                }))
    }
}
