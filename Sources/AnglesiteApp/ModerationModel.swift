import Foundation
import Observation
import AnglesiteCore

/// Backs the Moderation section (V-5.1b/V-5.3, #907/#370, design doc §5): moderator-list
/// display, ban/remove actions over this site's own `CommunityMember`/`AnnouncedPost` snapshot
/// files, the approval queue (design doc D4, unblocked by `davidwkeith/workers` PR #488), and
/// report review (design doc D5, unblocked by `davidwkeith/workers` PR #500 — #1438). App glue
/// only, mirroring `CommunitiesModel`'s shape — protocol logic (`Remove`/`Accept`/`Ignore`/the
/// `follow_requests`/`reports` listings) lives in `AnglesiteCore`'s `CommunityMembershipClient`.
@MainActor
@Observable
final class ModerationModel {
    private(set) var members: [CommunityMember] = []
    /// Members banned this session (#1742), kept so the Moderation UI has something to show an
    /// "Unban" action against. Not persisted: a banned member's snapshot file is deleted from
    /// `Source/` on the next `CommunityMembersSync` reconcile (see the type-level doc), so there
    /// is nothing on disk to reload this from after the window closes — same as `members`/`posts`,
    /// this is only ever populated by ``ban(_:)`` running in the current session, and
    /// ``reload()`` reconciles it against whatever the snapshot scan just found.
    private(set) var bannedMembers: [CommunityMember] = []
    private(set) var posts: [AnnouncedPost] = []
    private(set) var moderators: [String] = []
    private(set) var pendingFollowers: [PendingFollower] = []
    private(set) var reports: [FlagReport] = []
    /// Comments the spam screen held for the owner (#2066): the ledger's unresolved holds joined
    /// with the live inbox record. Loaded by ``reloadHeldComments()``, separately from
    /// ``reload()`` — see that method's doc comment for why the inbox fetch never rides along
    /// with the local-disk community loads.
    private(set) var heldInteractions: [HeldInteraction] = []
    /// Whether the held-comments queue applies to this site (#2066): a Kev decision model is
    /// installed on this Mac (`KevModelLocator.installedAssets()`) *and* the site has a
    /// provisioned inbox (`SiteSettings.provisionedWorkerResources.d1DatabaseID`) — without the
    /// first nothing is ever held, without the second there is no inbox to hold from. The single
    /// source for both the section in `ModerationView` and `SiteWindowModel.canOpenModeration`.
    /// Refreshed by ``refreshCanReviewComments()``: at ``configure(site:)`` and after every
    /// successful deploy (the one that provisions the inbox), alongside `isHostedCommunity`.
    private(set) var canReviewComments = false
    /// Whether the last ``reloadHeldComments()`` could consult the Worker's inbox. `false` is
    /// distinct from an empty inbox: every hold then has no record to show, and the pane must not
    /// let the owner rule on comments they can't see (a ruling is permanent) — it offers a retry
    /// instead. Starts `true` so the section doesn't flash the failure state before the first load.
    private(set) var inboxReachable = true
    /// Ids whose ruling (``showComment(_:)``/``keepHidden(_:)``) is still running. The row's
    /// buttons are disabled meanwhile, so a double-click can't run the approve sync — a git
    /// commit — twice concurrently.
    private(set) var rulingsInFlight: Set<String> = []
    /// The failure the alert shows (#2292): an owner-phrased three-part `summary` (what
    /// happened, what is safe, the next step) and the thrown error as `detail`, which the alert's
    /// Show Details button opens. Set through ``showError(_:_:)``; cleared by ``dismissError()``.
    private(set) var errorFailure: OwnerFacingCopy.Failure?
    /// The alert title: what couldn't be done, in the owner's terms, not a generic "Error".
    private(set) var errorTitle = String(localized: "Couldn't Finish That")
    /// The owner summary of `errorFailure`; `errorMessageDetail` holds its Show Details text.
    var errorMessage: String? { errorFailure?.summary }
    var errorMessageDetail: String? { errorFailure?.detail }

    func dismissError() { errorFailure = nil }

    private func showError(_ title: String, _ failure: OwnerFacingCopy.Failure) {
        errorTitle = title
        errorFailure = failure
    }

    /// A failure with nothing technical to hide: the message is the whole story.
    private func showError(_ title: String, message: String) {
        showError(title, OwnerFacingCopy.Failure(summary: message, detail: nil))
    }
    /// Cleared by whichever confirmation-dialog button runs — same no-op-setter/
    /// clear-in-button-action contract `SiteWindow.swift:898-916`'s delete confirmation uses
    /// (#968/#969), and `CommunitiesModel.leaveConfirmation`'s sibling pattern.
    var banConfirmation: CommunityMember?
    var removeConfirmation: AnnouncedPost?
    /// Same pattern as ``removeConfirmation``, for acting on a report's reported target
    /// (``removeReportTarget(_:)``) rather than dismissing the report itself
    /// (``dismissReport(_:)``, which has no confirmation — see that method's doc comment).
    var removeReportTargetConfirmation: FlagReport?

    private var siteID: String?
    private var sourceDirectory: URL?
    private var configDirectory: URL?
    private var ownActorURL: URL?
    private let secretStore: any SecretStore
    private let membershipTransport: CommunityMembershipClient.Transport

    init(
        secretStore: any SecretStore = PlatformSecretStore.make(),
        membershipTransport: @escaping CommunityMembershipClient.Transport
            = CommunityMembershipClient.defaultTransport
    ) {
        self.secretStore = secretStore
        self.membershipTransport = membershipTransport
    }

    /// Records which site this pane talks to, resolves `ownActorURL`, and loads the moderator
    /// list plus every member/post snapshot once, at site open — plus one best-effort network
    /// fetch of pending follow requests (see ``loadPendingFollowers()``, which never blocks this
    /// on failure). Unlike `CommunitiesModel.configure(site:)` this is called unconditionally
    /// for *every* site
    /// (including a plain personal one, not just once `canOpenModeration` is already true) —
    /// Moderation has no `.noSiteURL`-retry surface of its own, so there's nothing here to gate.
    /// This only loads once: the member/post snapshot files are written later, by
    /// `CommunityMembersSync`/`AnnouncedPostSync` running from `PreviewModel` after the dev
    /// server starts, so this alone would show a stale (often empty) list for the rest of the
    /// window session — ``reload()`` is what `SiteWindowModel.presentModeration()` calls on every
    /// presentation to pick up whatever's landed since.
    func configure(site: CurrentSite) async {
        siteID = site.id
        sourceDirectory = site.sourceDirectory
        configDirectory = site.configDirectory
        if let siteURLString = DeployCoordinator.resolveSiteURL(siteDirectory: site.sourceDirectory),
           let siteURL = URL(string: siteURLString) {
            ownActorURL = ActivityPubActor.actorURL(siteURL: siteURL, siteDirectory: site.sourceDirectory)
        }
        await refreshCanReviewComments()
        await reload()
        await reloadHeldComments()
    }

    /// Re-reads the moderator list plus every member/post snapshot from disk, and re-fetches the
    /// pending-follow-request list from this site's own Worker (``loadPendingFollowers()``).
    /// No-ops until ``configure(site:)`` has run at least once (no `sourceDirectory`/
    /// `configDirectory` to read yet). Split out of ``configure(site:)`` so
    /// `SiteWindowModel.presentModeration()` can call it on every presentation, not just once at
    /// site open — see that method's doc comment for why a single load isn't enough.
    ///
    /// The settings load and both directory scans all run off the main actor: `Config/` and
    /// `Source/` live inside the `.anglesite` package, whose default home is the iCloud Drive
    /// ubiquity container, so a not-yet-materialized file can block on an iCloud download.
    /// `SiteConfigStore`'s async `load()` is itself an actor method (hops off `@MainActor` on its
    /// own); ``decodeAll(_:from:)`` is `nonisolated` for the same reason — its doc comment has the
    /// detail.
    ///
    /// Deliberately does *not* load the held-comments queue: that is a Cloudflare round-trip
    /// (inbox fetch), and awaiting it here would hold every member/post/moderator list behind a
    /// slow API call on each presentation. ``reloadHeldComments()`` is its own entry point, run
    /// alongside (not ahead of) this by `SiteWindowModel.presentModeration()`.
    func reload() async {
        guard let sourceDirectory, let configDirectory else { return }
        let settings = (try? await SiteConfigStore(configDirectory: configDirectory).load()) ?? SiteSettings()
        async let loadedMembers = Self.decodeAll(
            CommunityMember.self, from: sourceDirectory.appendingPathComponent("data/community-members"))
        async let loadedPosts = Self.decodeAll(
            AnnouncedPost.self, from: sourceDirectory.appendingPathComponent("data/community-posts"))
        async let loadedPending = loadPendingFollowers()
        async let loadedReports = loadReports()
        moderators = settings.moderators ?? []
        members = await loadedMembers
        posts = await loadedPosts
        let (pending, pendingError) = await loadedPending
        let (openReports, reportsError) = await loadedReports
        pendingFollowers = pending
        reports = openReports
        // The two loads run concurrently, so they report together here rather than each raising
        // its own alert: with a revoked token both fail, and the second alert would replace the
        // first at random (#2324 review).
        showLoadFailure(pendingError: pendingError, reportsError: reportsError)
        // A member banned in-app and then restored some other way (direct Worker/git access,
        // another Anglesite session) would otherwise show up in both lists at once.
        let currentMemberIDs = Set(members.map(\.id))
        bannedMembers.removeAll { currentMemberIDs.contains($0.id) }
    }

    /// Fetches pending join requests from this site's own Worker
    /// (`CommunityMembershipClient.listFollowRequests()`). A 404 fails silently to an empty list
    /// — same "a bad read must never make the pane unusable" philosophy ``decodeAll(_:from:)``
    /// follows for member/post snapshots — because the underlying `GET <actor>/follow_requests`
    /// route (`davidwkeith/workers` PR #488) postdates the latest tagged `@dwk/workers` release
    /// as of this writing: a deployed community's Worker will 404 until it redeploys against a
    /// newer one, and that expected 404 must never pop a blocking alert on every pane open. Any
    /// other failure (an expired/revoked `publishToken`, a genuinely broken deploy) surfaces via
    /// `errorMessage`, same as ``ban(_:)``/``removePost(_:)`` — swallowing *every* failure would
    /// make a real regression on this endpoint invisible to the owner indefinitely. No-ops
    /// (returns `[]`) until `ownActorURL`/`publishToken` are both available, same guard
    /// ``ban(_:)``/``removePost(_:)`` use.
    private func loadPendingFollowers() async -> (items: [PendingFollower], error: (any Error)?) {
        guard let ownActorURL, let publishToken else { return ([], nil) }
        let client = CommunityMembershipClient(ownActorURL: ownActorURL, publishToken: publishToken, transport: membershipTransport)
        do {
            return (try await client.listFollowRequests(), nil)
        } catch CommunityMembershipError.requestFailed(status: 404, body: _) {
            return ([], nil)
        } catch {
            return ([], error)
        }
    }

    /// Fetches open abuse reports from this site's own Worker
    /// (`CommunityMembershipClient.listReports()`). Same "a 404 means the route isn't on this
    /// deploy's Worker version yet, not a real error" degrade ``loadPendingFollowers()`` uses,
    /// for the same reason: `GET <actor>/reports` (`davidwkeith/workers` PR #500) postdates the
    /// latest tagged `@dwk/workers` release as of this writing. Any other failure surfaces via
    /// `errorMessage`, same as ``loadPendingFollowers()``.
    private func loadReports() async -> (items: [FlagReport], error: (any Error)?) {
        guard let ownActorURL, let publishToken else { return ([], nil) }
        let client = CommunityMembershipClient(ownActorURL: ownActorURL, publishToken: publishToken, transport: membershipTransport)
        do {
            return (try await client.listReports(), nil)
        } catch CommunityMembershipError.requestFailed(status: 404, body: _) {
            return ([], nil)
        } catch {
            return ([], error)
        }
    }

    /// One alert for ``reload()``'s two Worker loads (#2292): the specific copy when one failed,
    /// a combined one — with both thrown errors under Show Details — when both did.
    private func showLoadFailure(pendingError: (any Error)?, reportsError: (any Error)?) {
        let retry = String(localized: "Choose Website ▸ Moderation… again to retry.")
        switch (pendingError, reportsError) {
        case (nil, nil):
            return
        case let (pendingError?, nil):
            showError(String(localized: "Couldn't Load Join Requests"), OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't load your pending join requests."),
                safe: String(localized: "No request was approved or turned away."),
                next: retry,
                error: pendingError))
        case let (nil, reportsError?):
            showError(String(localized: "Couldn't Load Reports"), OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't load your community's reports."),
                safe: String(localized: "No report was changed."),
                next: retry,
                error: reportsError))
        case let (pendingError?, reportsError?):
            let combined = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't load your join requests or reports."),
                safe: String(localized: "No request or report was changed."),
                next: retry)
            showError(String(localized: "Couldn't Load Moderation"), OwnerFacingCopy.Failure(
                summary: combined.summary,
                detail: [pendingError, reportsError].map(OwnerPhrasing.technicalDetail(for:)).joined(separator: "\n\n")))
        }
    }

    /// The guard every Worker action shares: with no public URL (no actor to act as) or no
    /// publish token (minted by the first publish's Worker provisioning), Anglesite didn't try. One place, so the six callers can't drift apart again (#2324 review).
    private func showNotPublishedYet() {
        showError(
            String(localized: "Publish Your Site First"),
            message: String(localized: "Moderation works on your published site, and Anglesite hasn't set it up there yet. Publish your site, then try again."))
    }

    /// Re-evaluates ``canReviewComments`` from disk. No-ops until ``configure(site:)`` has run.
    /// Called by `SiteWindowModel.refreshIsHostedCommunity()` after every successful deploy, so
    /// the deploy that provisions the inbox enables the queue live.
    func refreshCanReviewComments() async {
        guard let configDirectory else { return }
        canReviewComments = await Self.evaluateCanReviewComments(configDirectory: configDirectory)
    }

    /// Off the main actor: five `fileExists` probes under Application Support plus the
    /// synchronous `SiteConfigStore.read` inside the `.anglesite` package.
    nonisolated private static func evaluateCanReviewComments(configDirectory: URL) async -> Bool {
        guard KevModelLocator.installedAssets() != nil,
              let settings = try? SiteConfigStore.read(from: configDirectory),
              let databaseID = settings.provisionedWorkerResources?.d1DatabaseID, !databaseID.isEmpty
        else { return false }
        return true
    }

    /// Loads the held-comments queue (#2066): the ledger's unresolved holds joined with the
    /// current inbox, via `HeldInteractionQueue.build`. Skips the network entirely when nothing
    /// is held or ``canReviewComments`` is off. A failed inbox fetch still lists the holds (so
    /// they never silently vanish) but records ``inboxReachable`` `false`, which the pane shows
    /// as "couldn't reach your inbox" with a retry — never as "this comment is gone", and never
    /// with the verdict buttons enabled.
    func reloadHeldComments() async {
        guard canReviewComments, let configDirectory else {
            heldInteractions = []
            return
        }
        let load = await Self.loadHeld(configDirectory: configDirectory, secretStore: secretStore)
        heldInteractions = load.items
        inboxReachable = load.inboxReachable
    }

    /// Off the main actor for the same reason as ``decodeAll(_:from:)``: the ledger read and
    /// `SiteConfigStore.read` are synchronous disk I/O inside the `.anglesite` package.
    nonisolated private static func loadHeld(configDirectory: URL, secretStore: any SecretStore) async -> HeldInteractionLoad {
        let held = InteractionScreeningLedger(configDirectory: configDirectory).held()
        guard !held.isEmpty else { return HeldInteractionLoad(items: [], inboxReachable: true) }
        let interactions = await ReceivedInteractionSync.fetchInteractionsIfConfigured(
            configDirectory: configDirectory, secretStore: secretStore)
        return HeldInteractionQueue.build(held: held, interactions: interactions)
    }

    /// The owner's "show this comment": records an approving ruling in the ledger and re-runs the
    /// inbox sync so the comment is snapshotted into git on this click, not at the next site
    /// open. If that sync can't confirm the snapshot (offline, no token, git failure) the ruling
    /// still stands — the next sync publishes it — and the owner is told so via `errorMessage`
    /// rather than watching the row vanish silently. No confirmation dialog — publishing a
    /// comment is reversible by deleting its snapshot file, the same rationale ``approve(_:)``
    /// uses.
    func showComment(_ item: HeldInteraction) async {
        await rule(item, approved: true)
    }

    /// The owner's "keep it hidden": records a rejecting ruling. The comment stays in the
    /// Worker's inbox and out of git; nothing is deleted, per the screening design's "the gate
    /// never loses an interaction" rule.
    func keepHidden(_ item: HeldInteraction) async {
        await rule(item, approved: false)
    }

    /// Applies a verdict through `HeldInteractionQueue.rule` (ledger first, publish only on
    /// approve — the ordering that suite pins). Re-entrant clicks on the same row are dropped via
    /// ``rulingsInFlight`` (the view also disables the buttons), and an unreachable inbox is
    /// refused outright: the owner would be ruling on a comment they can't see.
    private func rule(_ item: HeldInteraction, approved: Bool) async {
        guard let sourceDirectory, let configDirectory, inboxReachable,
              !rulingsInFlight.contains(item.id) else { return }
        rulingsInFlight.insert(item.id)
        defer { rulingsInFlight.remove(item.id) }
        let outcome = await Self.record(id: item.id, approved: approved, sourceDirectory: sourceDirectory,
                                        configDirectory: configDirectory, secretStore: secretStore)
        heldInteractions.removeAll { $0.id == item.id }
        if outcome == .publishFailed {
            showError(String(localized: "Comment Not Published Yet"), message: String(localized: "Couldn't publish this comment right now. It will be published the next time this site syncs."))
        }
    }

    /// Off the main actor: the ledger write, the inbox sync and the snapshot probe are all disk
    /// (and network) I/O. `pullAndCommitIfConfigured`'s count can't tell "nothing new" from
    /// "couldn't run", so success is the snapshot file existing afterwards. Building the screener
    /// after the ruling is written is also what refits the site's temperature calibration
    /// (#2067) — the ruling just recorded is in the labelled set the factory fits on.
    nonisolated private static func record(
        id: String, approved: Bool, sourceDirectory: URL, configDirectory: URL, secretStore: any SecretStore
    ) async -> HeldInteractionRulingOutcome {
        await HeldInteractionQueue.rule(id, approved: approved, ledger: InteractionScreeningLedger(configDirectory: configDirectory)) {
            _ = await ReceivedInteractionSync.pullAndCommitIfConfigured(
                siteDirectory: sourceDirectory, configDirectory: configDirectory, secretStore: secretStore,
                screener: InteractionScreenerFactory.makeDefault(configDirectory: configDirectory))
            return FileManager.default.fileExists(atPath: sourceDirectory.appendingPathComponent("data/interactions/\(id).json").path)
        }
    }

    /// Reads every `.json` file in `directory` and decodes it as `T`, skipping (not throwing on)
    /// any file that fails to decode — a malformed or in-progress-write snapshot must never make
    /// the whole Moderation pane unusable, matching `SiteConfigStore.load()`'s "a bad file falls
    /// back to a safe default" philosophy rather than propagating the failure.
    ///
    /// `nonisolated` — and `async` — so this runs on the global concurrent executor instead of
    /// `ModerationModel`'s `@MainActor` one: a member/post directory can hold many files (each a
    /// synchronous `Data(contentsOf:)` read), and doing that scan-and-decode pass on the main
    /// thread would block the UI for however long disk (or, for an un-materialized iCloud file,
    /// a download) takes. `reload()` awaits this and assigns the result back on the actor.
    nonisolated private static func decodeAll<T: Decodable>(_ type: T.Type, from directory: URL) async -> [T] {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        return entries.filter { $0.pathExtension == "json" }.compactMap { url in
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
        }
    }

    private var publishToken: String? {
        guard let siteID else { return nil }
        return try? secretStore.read(account: SecretAccounts.activityPubPublishToken(siteID: siteID))
    }

    func ban(_ member: CommunityMember) async throws {
        guard let ownActorURL, let publishToken else {
            showNotPublishedYet()
            return
        }
        let client = CommunityMembershipClient(ownActorURL: ownActorURL, publishToken: publishToken, transport: membershipTransport)
        try await client.remove(target: member.actorURL)
        members.removeAll { $0.id == member.id }
        bannedMembers.append(member)
    }

    func confirmBan() async {
        guard let member = banConfirmation else { return }
        banConfirmation = nil
        do {
            try await ban(member)
        } catch {
            showError(String(localized: "Couldn't Ban the Member"), OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't ban \(member.name ?? member.actorURL.absoluteString)."),
                safe: String(localized: "They are still a member of your community."),
                next: String(localized: "Try again."),
                error: error))
        }
    }

    /// Reverses a ban (#1742) — posts `Add` (``CommunityMembershipClient/add(target:)``, the AS2
    /// inverse of the `Remove` ``ban(_:)`` sends) and moves the member back from
    /// ``bannedMembers`` to ``members``. No confirmation dialog: same "not destructive, and a bad
    /// call is reversible via the existing ban action" rationale ``approve(_:)`` and
    /// ``addModerator(_:)`` already use.
    func unban(_ member: CommunityMember) async {
        guard let ownActorURL, let publishToken else {
            showNotPublishedYet()
            return
        }
        let client = CommunityMembershipClient(ownActorURL: ownActorURL, publishToken: publishToken, transport: membershipTransport)
        do {
            try await client.add(target: member.actorURL)
            bannedMembers.removeAll { $0.id == member.id }
            members.append(member)
        } catch {
            showError(String(localized: "Couldn't Unban the Member"), OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't unban \(member.name ?? member.actorURL.absoluteString)."),
                safe: String(localized: "They are still banned."),
                next: String(localized: "Try again."),
                error: error))
        }
    }

    /// Confirms a pending join request. No confirmation dialog (unlike ``ban(_:)``/
    /// ``removePost(_:)``) — admitting a member isn't destructive; a bad admit is reversible via
    /// the existing ``ban(_:)`` action, so this mirrors ``addModerator(_:)``'s no-confirmation
    /// precedent.
    func approve(_ follower: PendingFollower) async {
        guard let ownActorURL, let publishToken else {
            showNotPublishedYet()
            return
        }
        let client = CommunityMembershipClient(ownActorURL: ownActorURL, publishToken: publishToken, transport: membershipTransport)
        do {
            try await client.acceptFollow(target: follower.actor)
            pendingFollowers.removeAll { $0.id == follower.id }
        } catch {
            showError(String(localized: "Couldn't Approve the Request"), OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't approve the join request from \(follower.actor.absoluteString)."),
                safe: String(localized: "The request is still waiting for you."),
                next: String(localized: "Try again."),
                error: error))
        }
    }

    func removePost(_ post: AnnouncedPost) async throws {
        guard let ownActorURL, let publishToken else {
            showNotPublishedYet()
            return
        }
        let client = CommunityMembershipClient(ownActorURL: ownActorURL, publishToken: publishToken, transport: membershipTransport)
        try await client.remove(target: post.sourceURL)
        posts.removeAll { $0.id == post.id }
        // Deletes the local snapshot file too, mirroring the C.3 deletion flow
        // (docs/specs/2026-06-29-c3-received-interaction-canonicality.md's "owner deletes the
        // JSON file from their repo" convention) — the Worker's `Remove` above handles the
        // federation side (un-announce), this handles the git side, so the post disappears from
        // the rebuilt timeline on the next deploy without waiting for a full-set reconcile.
        if let sourceDirectory {
            try? FileManager.default.removeItem(at: sourceDirectory.appendingPathComponent(post.gitPath))
        }
    }

    func confirmRemove() async {
        guard let post = removeConfirmation else { return }
        removeConfirmation = nil
        do {
            try await removePost(post)
        } catch {
            showError(String(localized: "Couldn't Remove the Post"), OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't remove this post."),
                safe: String(localized: "The post is still in your community."),
                next: String(localized: "Try again."),
                error: error))
        }
    }

    /// Validates and appends an actor IRI to `SiteSettings.moderators`, persisting via
    /// `SiteConfigStore` (design doc §5 — "Moderators — list of actor IRIs from
    /// `SiteSettings.moderators`, add/remove"; #1263 final review finding 5: this list was
    /// previously read-only, so it could never actually be populated in production). Same
    /// well-formed-URL check `CommunityActorResolver.resolve` uses for a pasted actor IRI: must
    /// parse as a URL with an `http`/`https` scheme and a host — a low-stakes, owner-only, local
    /// config list, so no confirmation dialog (unlike ban/remove, which reach the network).
    /// Returns whether the IRI was accepted (valid and, after any dedup, actually persisted) —
    /// the view uses this to decide whether to clear the text field, so a rejected/invalid entry
    /// stays put for the owner to fix instead of silently vanishing.
    @discardableResult
    func addModerator(_ iri: String) async -> Bool {
        let trimmed = iri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme, url.host != nil,
            ["http", "https"].contains(scheme.lowercased())
        else {
            showError(String(localized: "Couldn't Add the Moderator"), message: String(localized: "Enter a valid actor URL, e.g. https://example.social/users/alice."))
            return false
        }
        guard let configDirectory else { return false }
        let store = SiteConfigStore(configDirectory: configDirectory)
        var settings = (try? await store.load()) ?? SiteSettings()
        var updated = settings.moderators ?? []
        guard !updated.contains(trimmed) else { return true }
        updated.append(trimmed)
        settings.moderators = updated
        do {
            try await store.save(settings)
            moderators = updated
            return true
        } catch {
            showError(String(localized: "Couldn't Add the Moderator"), OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't add the moderator."),
                safe: String(localized: "Your list of moderators is unchanged."),
                next: String(localized: "Try again."),
                error: error))
            return false
        }
    }

    /// Removes an actor IRI from `SiteSettings.moderators`. Counterpart to ``addModerator(_:)`` —
    /// same no-confirmation-dialog rationale.
    func removeModerator(_ iri: String) async {
        guard let configDirectory else { return }
        let store = SiteConfigStore(configDirectory: configDirectory)
        var settings = (try? await store.load()) ?? SiteSettings()
        var updated = settings.moderators ?? []
        updated.removeAll { $0 == iri }
        settings.moderators = updated
        do {
            try await store.save(settings)
            moderators = updated
        } catch {
            showError(String(localized: "Couldn't Remove the Moderator"), OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't remove the moderator."),
                safe: String(localized: "Your list of moderators is unchanged."),
                next: String(localized: "Try again."),
                error: error))
        }
    }

    /// Dismisses a report — posts `Ignore` (``CommunityMembershipClient/resolveReport(activityID:)``)
    /// and drops it from ``reports``. No confirmation dialog, unlike ``removeReportTarget(_:)``:
    /// dismissing only marks the *report* resolved, it never touches the reported content/actor,
    /// so a mistaken dismiss has no destructive effect beyond needing the peer to re-report (or
    /// the owner to act on the target directly, which is still possible after dismissal since
    /// ``target`` isn't cleared by this).
    func dismissReport(_ report: FlagReport) async {
        guard let ownActorURL, let publishToken else {
            showNotPublishedYet()
            return
        }
        let client = CommunityMembershipClient(ownActorURL: ownActorURL, publishToken: publishToken, transport: membershipTransport)
        do {
            try await client.resolveReport(activityID: report.activityID)
            reports.removeAll { $0.id == report.id }
        } catch {
            showError(String(localized: "Couldn't Dismiss the Report"), OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't dismiss this report."),
                safe: String(localized: "The report is still open."),
                next: String(localized: "Try again."),
                error: error))
        }
    }

    /// Acts on a report's reported target — the same ``remove(target:)``-backed `Remove` primitive
    /// ``ban(_:)``/``removePost(_:)`` already use, since the Worker itself dispatches on what
    /// ``FlagReport/target`` resolves to (a member actor or an announced post) rather than this
    /// client declaring which. Deliberately doesn't also dismiss the report (design doc's
    /// resolve/act split, workers#489 §"Non-goals") — the owner dismisses separately via
    /// ``dismissReport(_:)`` once satisfied, so a report naming a target that's already been
    /// removed some other way still shows up for review rather than vanishing silently.
    func removeReportTarget(_ report: FlagReport) async throws {
        guard let target = report.target else {
            showError(String(localized: "Couldn't Remove the Reported Content"), message: String(localized: "This report doesn't name a specific member or post to remove."))
            return
        }
        guard let ownActorURL, let publishToken else {
            showNotPublishedYet()
            return
        }
        let client = CommunityMembershipClient(ownActorURL: ownActorURL, publishToken: publishToken, transport: membershipTransport)
        try await client.remove(target: target)
    }

    func confirmRemoveReportTarget() async {
        guard let report = removeReportTargetConfirmation else { return }
        removeReportTargetConfirmation = nil
        do {
            try await removeReportTarget(report)
        } catch {
            showError(String(localized: "Couldn't Remove the Reported Content"), OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't remove the reported content."),
                safe: String(localized: "The content is still there, and the report is still open."),
                next: String(localized: "Try again."),
                error: error))
        }
    }
}
