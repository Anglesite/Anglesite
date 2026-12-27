import Foundation
import Observation
import AnglesiteCore

/// Drives the Contacts pane (Website ▸ Contacts…, #966): a per-site, private list of known
/// people, plus an opt-in Contacts.framework matching scan. App glue only — persistence and
/// matching logic live in `AnglesiteCore`.
@MainActor
@Observable
final class ContactsModel {
    enum LoadState: Equatable {
        case idle
        case loaded
        /// `ContactStore.load()` threw — the file exists but didn't decode. Surfaced rather than
        /// silently showing an empty list (see `ContactStore`'s doc comment for why).
        case corruptFile
    }

    enum ScanFailure: Equatable {
        case permissionDenied
        /// Owner copy, with the thrown error under Show Details (#2292).
        case other(OwnerFacingCopy.Failure)
    }

    private(set) var contacts: [Contact] = []
    private(set) var loadState: LoadState = .idle
    private(set) var suggestions: [MatchSuggestion] = []
    private(set) var isScanning = false
    private(set) var scanFailure: ScanFailure?
    /// Set when `add`/`update`/`remove`'s underlying `ContactStore` write throws (disk-full,
    /// `Config/` permission errors) — design doc §3 calls these out as direct user actions that
    /// expect feedback, unlike a background scan failure. Cleared on the next successful write.
    /// Owner copy, with the thrown error under Show Details (#2292).
    private(set) var writeFailure: OwnerFacingCopy.Failure?
    /// The address a contact follows to read this site's restricted posts (#2733). `nil` until the
    /// published site has answered that a contact can sign in there: see
    /// ``loadPrivateFeedAddress()``.
    private(set) var privateFeedAddress: URL?

    private var store: ContactStore?
    /// Session-scoped, like `FollowersModel.unreachableActors`: a dismissed suggestion can
    /// resurface on a later scan, which is fine since scans are always owner-initiated.
    private var dismissedSuggestionKeys: Set<String> = []
    private let contactsProvider: ContactsProviding
    /// Contacts allowlist push (#1567): fire-and-forget after each successful mutation, never
    /// awaited inline — `add`/`update`/`remove` must return as soon as the local `ContactStore`
    /// write completes, not wait on a network round trip. Injectable so tests can observe calls
    /// without touching the network (mirrors `contactsProvider`'s DI seam); production default
    /// is the real Cloudflare push.
    private let pushAllowlist: @Sendable (URL) async -> Void
    private let isPrivateFeedOffered: @Sendable (URL) async -> Bool
    private let resolveAccount: @Sendable (String) async throws -> ContactAccount
    private var configDirectory: URL?
    private var sourceDirectory: URL?
    /// Chains each fired push behind the previous one so pushes execute in the order they were
    /// fired (FIFO) even though each does a real network round trip — see `firePushAllowlist()`.
    private var pushTask: Task<Void, Never>?

    init(
        contactsProvider: ContactsProviding = SystemContactsProvider(),
        pushAllowlist: @escaping @Sendable (URL) async -> Void = { dir in
            await ContactsAllowlistSync.pushIfConfigured(configDirectory: dir)
        },
        isPrivateFeedOffered: (@Sendable (URL) async -> Bool)? = nil,
        resolveAccount: (@Sendable (String) async throws -> ContactAccount)? = nil
    ) {
        self.contactsProvider = contactsProvider
        self.pushAllowlist = pushAllowlist
        // Resolved here, not as the parameters' defaults: see check-async-closure-default-args.sh.
        self.isPrivateFeedOffered = isPrivateFeedOffered ?? { await PrivateFeedSignIn.isOffered(at: $0) }
        self.resolveAccount = resolveAccount ?? {
            let identity = try await ATProtoIdentityResolver().resolve($0)
            return ContactAccount(did: identity.did, handle: identity.handle)
        }
    }

    /// Records which site this pane reads. Called once per site open, like
    /// `FollowersModel.configure(site:)`. Does not load — `ContactsView`'s `.task` triggers
    /// `reload()` the same way `FollowersView`'s `.task` triggers `FollowersModel.load()`.
    ///
    /// Also resets every piece of per-site state: `ContactsModel` instances are reused across a
    /// site-window replay (`SiteWindowModel`'s cold-open path calls `contacts.configure(site:)`
    /// unconditionally), and without this reset the previous site's contacts/suggestions would
    /// stay visible — briefly showing one site's private contact list under another site's
    /// window — until `reload()` completed. Resetting `loadState` to `.idle` is sufficient to
    /// trigger a fresh load: `ContactsView`'s `.task` only calls `reload()` when idle.
    func configure(site: CurrentSite) {
        store = ContactStore(configDirectory: site.configDirectory)
        configDirectory = site.configDirectory
        sourceDirectory = site.sourceDirectory
        privateFeedAddress = nil
        contacts = []
        loadState = .idle
        suggestions = []
        scanFailure = nil
        writeFailure = nil
        dismissedSuggestionKeys = []
    }

    func reload() async {
        guard let store else { return }
        do {
            contacts = try await store.load()
            loadState = .loaded
        } catch {
            contacts = []
            loadState = .corruptFile
        }
    }

    /// Asks the published site whether a contact can follow its private feed, and shows the address
    /// only if so (#2733). A site that isn't published, can't be reached or has a Worker from before
    /// the feed's sign-in shows nothing, because its address would not work for a contact.
    ///
    /// Takes the address from ``SiteAddress/homePage(in:)``, not `DeployCoordinator.resolveSiteURL`,
    /// which also returns a domain that isn't attached yet. That domain can still be someone else's
    /// site, with a private feed of its own.
    ///
    /// Runs each time the pane opens and after a publish while it is open, because a publish or a new
    /// domain can change the answer.
    func loadPrivateFeedAddress() async {
        guard let sourceDirectory,
            let siteURL = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: sourceDirectory))
                .flatMap(SiteAddress.homePage(in:))
                .flatMap({ URL(string: $0) })
        else {
            privateFeedAddress = nil
            return
        }
        let feedURL = PrivateFeedSignIn.feedURL(ofSite: siteURL)
        let isOffered = await isPrivateFeedOffered(feedURL)
        // The window may show another site by now, or the pane may have closed during the request.
        guard !Task.isCancelled, sourceDirectory == self.sourceDirectory else { return }
        privateFeedAddress = isOffered ? feedURL : nil
    }

    /// The account of a contact whose handle or DID the owner typed: `identifier`, cleaned up by
    /// `ATProtoIdentityResolver.normalizedIdentifier(_:)`. `current` is the account that the contact
    /// has already. It is kept when it is the one that was typed, so an edit of the name needs no
    /// connection, and a handle that has moved to another person since doesn't move the access.
    func account(for identifier: String, current: ContactAccount?) async throws -> ContactAccount {
        if let current, identifier == current.handle || identifier == current.did { return current }
        return try await resolveAccount(identifier)
    }

    /// `linkedActor` records the ActivityPub actor IRI when `me` came from a follower promotion
    /// (see `accept(_:)`'s `.promoteToContact` case) — `nil` for a manually-added contact, which
    /// is why the "Add Contact…" sheet's call site relies on this parameter's default.
    func add(me: URL?, account: ContactAccount? = nil, displayName: String, linkedActor: URL? = nil) async {
        guard let store else { return }
        let contact = Contact(me: me, account: account, displayName: displayName, linkedActor: linkedActor)
        do {
            try await store.add(contact)
            writeFailure = nil
        } catch {
            writeFailure = ContactsFailure.add(ContactsFailure.label(contact), error)
        }
        await reload()
        firePushAllowlist()
    }

    func update(_ contact: Contact) async {
        guard let store else { return }
        do {
            try await store.update(contact)
            writeFailure = nil
        } catch {
            // Name it as the list still shows it, not by the unsaved new name (#2443 review).
            let current = contacts.first { $0.id == contact.id } ?? contact
            writeFailure = ContactsFailure.update(ContactsFailure.label(current), error)
        }
        await reload()
        firePushAllowlist()
    }

    func remove(_ contact: Contact) async {
        guard let store else { return }
        do {
            try await store.remove(id: contact.id)
            writeFailure = nil
        } catch {
            writeFailure = ContactsFailure.remove(ContactsFailure.label(contact), error)
        }
        await reload()
        firePushAllowlist()
    }

    /// Runs one on-demand Contacts.framework scan (Website ▸ Contacts… ▸ "Find in Contacts…").
    /// `candidateFollowerURLs` are the not-yet-added follower actor IRIs to check for the
    /// promote-to-contact direction — the caller (`SiteWindowModel`) is responsible for making
    /// sure Followers has loaded before supplying them.
    func scanForMatches(candidateFollowerURLs: [URL]) async {
        isScanning = true
        scanFailure = nil
        defer { isScanning = false }
        do {
            let matchable = try await contactsProvider.matchableContacts()
            let fresh = ContactsMatcher.suggestions(
                matchableContacts: matchable,
                existingContacts: contacts,
                candidateFollowerURLs: candidateFollowerURLs)
            suggestions = fresh.filter { !dismissedSuggestionKeys.contains(suggestionKey($0)) }
        } catch ContactsAccessError.denied {
            scanFailure = .permissionDenied
        } catch {
            scanFailure = .other(ContactsFailure.scan(error))
        }
    }

    func dismiss(_ suggestion: MatchSuggestion) {
        dismissedSuggestionKeys.insert(suggestionKey(suggestion))
        suggestions.removeAll { suggestionKey($0) == suggestionKey(suggestion) }
    }

    func accept(_ suggestion: MatchSuggestion) async {
        switch suggestion.kind {
        case .enrichExisting(let contact):
            var updated = contact
            updated.displayName = suggestion.systemContactName
            await update(updated)
        case .promoteToContact:
            // The candidate URL IS the follower's actor IRI on this path (promotion candidates
            // come from `SiteWindowModel.candidateFollowerURLsForContactsMatching()`, which maps
            // `FollowersModel.rows.map(\.actor)`), so it doubles as both the best-available `me`
            // identity and the recorded `linkedActor`.
            await add(
                me: suggestion.candidateURL, displayName: suggestion.systemContactName,
                linkedActor: suggestion.candidateURL)
        }
        dismiss(suggestion)
    }

    private func suggestionKey(_ suggestion: MatchSuggestion) -> String {
        "\(suggestion.candidateURL.absoluteString)|\(suggestion.systemContactName)"
    }

    /// Fires the allowlist push as an unstructured `Task` so `add`/`update`/`remove` return as
    /// soon as the local write (and reload) finish — the push is best-effort and must never block
    /// a UI action on a network round trip (#1567 design §3/§4). A failed local write still fires
    /// this: `ContactStore.allowlist()` is re-read fresh inside the push, so it always reflects whatever's
    /// actually on disk regardless of whether this particular call succeeded.
    ///
    /// Chained behind any push already in flight so pushes execute in the order they were fired
    /// (FIFO): each push is a real network round trip, so two pushes fired close together (e.g.
    /// add a contact then immediately delete it) could otherwise complete out of order and leave
    /// the wrong final state in KV until the next mutation or deploy. The chain is never awaited
    /// by the caller — only by the next fired push.
    private func firePushAllowlist() {
        guard let configDirectory else { return }
        let previous = pushTask
        pushTask = Task { [pushAllowlist] in
            await previous?.value
            await pushAllowlist(configDirectory)
        }
    }
}
