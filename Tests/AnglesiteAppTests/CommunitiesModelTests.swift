// Tests/AnglesiteAppTests/CommunitiesModelTests.swift
import Testing
import Foundation
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A `final class` so `deinit` drops the throwaway `UserDefaults` suite behind
/// `scratchAppSettings()` (#1727).
@Suite("CommunitiesModel")
@MainActor
final class CommunitiesModelTests {
    private let scratch = TemporaryUserDefaults()

    deinit { scratch.cleanup() }

    /// In-memory `SecretStore` so `configure(site:)` can read a publish token without touching
    /// the Keychain — mirrors how `MicrosubReaderModel`'s own tests stub credential storage.
    final class InMemorySecretStore: SecretStore, @unchecked Sendable {
        var values: [String: String] = [:]
        func read(account: String) throws -> String? { values[account] }
        func write(_ value: String, account: String) throws { values[account] = value }
        func delete(account: String) throws { values.removeValue(forKey: account) }
    }

    private static func site(configDirectory: URL, sourceDirectory: URL) -> CurrentSite {
        CurrentSite(
            id: "site-1", name: "Test Site",
            packageURL: sourceDirectory.deletingLastPathComponent(),
            sourceDirectory: sourceDirectory, configDirectory: configDirectory)
    }

    /// A fixture site directory with a `.site-config` declaring a public URL, so
    /// `DeployCoordinator.resolveSiteURL` resolves without a real deploy.
    private static func makeSiteDirectories() throws -> (config: URL, source: URL) {
        try makeSiteDirectories(domain: "example.com")
    }

    /// `domain: nil` models a site that has never been published (no `.site-config` at all) — the
    /// `.noSiteURL` state.
    private static func makeSiteDirectories(domain: String?) throws -> (config: URL, source: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("communities-model-test-\(UUID().uuidString)")
        let config = root.appendingPathComponent("Config")
        let source = root.appendingPathComponent("Source")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        if let domain {
            try "DOMAIN=\(domain)\n".write(
                to: source.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        }
        return (config, source)
    }

    private static func model(
        secretStore: InMemorySecretStore, fake: FakeTransport, appSettings: AppSettings = .shared
    ) -> CommunitiesModel {
        CommunitiesModel(
            secretStore: secretStore,
            appSettings: appSettings,
            resolverTransport: fake.transport,
            membershipTransport: fake.transport,
            timelineTransport: fake.transport,
            searchTransport: fake.transport)
    }

    /// A scratch `UserDefaults` suite, not `.standard` — discovery tests need to control
    /// `communitySearchInstance` without leaking state into, or racing, every other test in the
    /// process (Swift Testing runs `@Suite`s concurrently by default).
    private func scratchAppSettings() -> AppSettings {
        AppSettings(defaults: scratch.defaults)
    }

    @Test("join resolves the handle, follows it, and records it in the ledger")
    func joinRecordsCommunity() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        secretStore.values[SecretAccounts.activityPubPublishToken(siteID: "site-1")] = "token"
        let fake = FakeTransport([
            "https://lemmy.ml/c/birding": (200, """
                {"id":"https://lemmy.ml/c/birding","type":"Group","preferredUsername":"birding",
                 "name":"Birding","outbox":"https://lemmy.ml/c/birding/outbox"}
                """),
            "https://example.com/users/site/outbox":
                (202, #"{"id":"https://example.com/users/site/outbox/1"}"#),
        ])

        let model = Self.model(secretStore: secretStore, fake: fake)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))
        model.joinHandleText = "https://lemmy.ml/c/birding"

        await model.join()

        #expect(model.joined.count == 1)
        #expect(model.joined.first?.actorID.absoluteString == "https://lemmy.ml/c/birding")
        #expect(model.joined.first?.followActivityID == "https://example.com/users/site/outbox/1")
        #expect(model.joinHandleText.isEmpty)
        #expect(model.errorMessage == nil)

        // Persisted, not just in memory.
        let reloaded = CommunitiesLedger.load(from: config)
        #expect(reloaded?.communities.count == 1)
    }

    @Test("a resolver failure surfaces errorMessage and records nothing")
    func joinResolveFailureSurfacesError() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        secretStore.values[SecretAccounts.activityPubPublishToken(siteID: "site-1")] = "token"
        let fake = FakeTransport(["https://lemmy.ml/c/ghost": (404, "not found")])

        let model = Self.model(secretStore: secretStore, fake: fake)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))
        model.joinHandleText = "https://lemmy.ml/c/ghost"

        await model.join()

        #expect(model.joined.isEmpty)
        #expect(model.errorTitle == "Couldn't Join the Community")
        #expect(model.errorMessage
            == "Anglesite couldn't join https://lemmy.ml/c/ghost. Nothing was joined. Check the community's address, then try again.")
        #expect(model.errorMessage?.contains("not found") == false)
        #expect(model.errorMessageDetail != nil)
    }

    @Test("confirmLeave unfollows and removes the community from the ledger")
    func confirmLeaveRemovesCommunity() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        secretStore.values[SecretAccounts.activityPubPublishToken(siteID: "site-1")] = "token"

        var ledger = CommunitiesLedger()
        let community = JoinedCommunity(
            actorID: URL(string: "https://lemmy.ml/c/birding")!,
            outboxURL: URL(string: "https://lemmy.ml/c/birding/outbox")!,
            handle: "@birding@lemmy.ml", displayName: "Birding", joinedAt: Date(),
            followActivityID: "https://example.com/users/site/outbox/1")
        ledger.record(community)
        try ledger.save(to: config)

        let fake = FakeTransport(["https://example.com/users/site/outbox": (202, "{}")])
        let model = Self.model(secretStore: secretStore, fake: fake)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))
        #expect(model.joined.count == 1)

        model.requestLeave(community)
        #expect(model.leaveConfirmation == community)

        await model.confirmLeave()

        #expect(model.joined.isEmpty)
        #expect(model.leaveConfirmation == nil)
        #expect(CommunitiesLedger.load(from: config)?.communities.isEmpty == true)
    }

    @Test("a ledger-persistence failure after a successful join surfaces errorMessage without losing the join")
    func joinSurfacesErrorWhenLedgerPersistFails() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("communities-model-test-\(UUID().uuidString)")
        let source = root.appendingPathComponent("Source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try "DOMAIN=example.com\n".write(
            to: source.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        // `configDirectory` itself is a plain FILE, not a directory, so `CommunitiesLedger.save`'s
        // `createDirectory(at:)` throws — simulating a local disk-write failure after the remote
        // Follow has already succeeded.
        let config = root.appendingPathComponent("Config")
        try Data().write(to: config)
        defer { try? FileManager.default.removeItem(at: root) }

        let secretStore = InMemorySecretStore()
        secretStore.values[SecretAccounts.activityPubPublishToken(siteID: "site-1")] = "token"
        let fake = FakeTransport([
            "https://lemmy.ml/c/birding": (200, """
                {"id":"https://lemmy.ml/c/birding","type":"Group","preferredUsername":"birding",
                 "name":"Birding","outbox":"https://lemmy.ml/c/birding/outbox"}
                """),
            "https://example.com/users/site/outbox":
                (202, #"{"id":"https://example.com/users/site/outbox/1"}"#),
        ])

        let model = Self.model(secretStore: secretStore, fake: fake)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))
        model.joinHandleText = "https://lemmy.ml/c/birding"

        await model.join()

        // The remote Follow succeeded and in-memory state reflects it...
        #expect(model.joined.count == 1)
        #expect(model.joinHandleText.isEmpty)
        // ...but the local write failed, and that must not be silent.
        #expect(model.errorTitle == "Couldn't Save the Community")
        #expect(model.errorMessage
            == "You joined Birding, but Anglesite couldn't save it in its list on this Mac. Your membership is active. If the community is missing after you restart Anglesite, join it again.")
        #expect(model.errorMessageDetail != nil)
    }

    @Test("a ledger-persistence failure after a successful leave surfaces errorMessage without losing the leave")
    func confirmLeaveSurfacesErrorWhenLedgerPersistFails() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        secretStore.values[SecretAccounts.activityPubPublishToken(siteID: "site-1")] = "token"

        var ledger = CommunitiesLedger()
        let community = JoinedCommunity(
            actorID: URL(string: "https://lemmy.ml/c/birding")!,
            outboxURL: URL(string: "https://lemmy.ml/c/birding/outbox")!,
            handle: "@birding@lemmy.ml", displayName: "Birding", joinedAt: Date(),
            followActivityID: "https://example.com/users/site/outbox/1")
        ledger.record(community)
        try ledger.save(to: config)

        let fake = FakeTransport(["https://example.com/users/site/outbox": (202, "{}")])
        let model = Self.model(secretStore: secretStore, fake: fake)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))
        #expect(model.joined.count == 1)

        // Simulate the local disk becoming unwritable between `configure()` and `confirmLeave()`:
        // replace the config directory with a plain file, so `CommunitiesLedger.save`'s
        // `createDirectory` throws even though the remote Undo will still succeed.
        try FileManager.default.removeItem(at: config)
        try Data().write(to: config)

        model.requestLeave(community)
        await model.confirmLeave()

        // The remote Undo succeeded and in-memory state reflects it...
        #expect(model.joined.isEmpty)
        #expect(model.leaveConfirmation == nil)
        // ...but the local write failed, and that must not be silent.
        #expect(model.errorMessage
            == "You left Birding, but Anglesite couldn't remove it from its list on this Mac. You are no longer a member. If the community still shows after you restart Anglesite, leave it again.")
        #expect(model.errorMessageDetail != nil)
    }

    @Test("confirmLeave clears a stale errorMessage on success")
    func confirmLeaveClearsStaleError() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        secretStore.values[SecretAccounts.activityPubPublishToken(siteID: "site-1")] = "token"

        var ledger = CommunitiesLedger()
        let community = JoinedCommunity(
            actorID: URL(string: "https://lemmy.ml/c/birding")!,
            outboxURL: URL(string: "https://lemmy.ml/c/birding/outbox")!,
            handle: "@birding@lemmy.ml", displayName: "Birding", joinedAt: Date(),
            followActivityID: "https://example.com/users/site/outbox/1")
        ledger.record(community)
        try ledger.save(to: config)

        let fake = FakeTransport(["https://example.com/users/site/outbox": (202, "{}")])
        let model = Self.model(secretStore: secretStore, fake: fake)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))
        model.errorFailure = OwnerFacingCopy.Failure(summary: "stale error from an earlier failure", detail: nil)

        model.requestLeave(community)
        await model.confirmLeave()

        #expect(model.errorMessage == nil)
    }

    @Test("loadTimeline clears a stale errorMessage on success")
    func loadTimelineClearsStaleError() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        secretStore.values[SecretAccounts.activityPubPublishToken(siteID: "site-1")] = "token"

        var ledger = CommunitiesLedger()
        let community = JoinedCommunity(
            actorID: URL(string: "https://lemmy.ml/c/birding")!,
            outboxURL: URL(string: "https://lemmy.ml/c/birding/outbox")!,
            handle: "@birding@lemmy.ml", displayName: "Birding", joinedAt: Date(),
            followActivityID: nil)
        ledger.record(community)
        try ledger.save(to: config)

        let fake = FakeTransport([
            "https://lemmy.ml/c/birding/outbox": (200, """
                {"id":"https://lemmy.ml/c/birding/outbox","type":"OrderedCollection","totalItems":1,
                 "first":"https://lemmy.ml/c/birding/outbox?page=1"}
                """),
            "https://lemmy.ml/c/birding/outbox?page=1": (200, """
                {"id":"https://lemmy.ml/c/birding/outbox?page=1","type":"OrderedCollectionPage",
                 "orderedItems":[]}
                """),
        ])
        let model = Self.model(secretStore: secretStore, fake: fake)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))

        // `selectCommunity` already fires `loadTimeline()` in a fire-and-forget `Task`; the
        // explicit `await` below is what the test actually waits on, so the redundant first load
        // is harmless (same fetch, same result) rather than a race — same pattern as
        // `loadTimelinePopulates` above.
        model.selectCommunity(community.id)
        model.errorFailure = OwnerFacingCopy.Failure(summary: "stale error from an earlier failure", detail: nil)
        await model.loadTimeline()

        #expect(model.errorMessage == nil)
    }

    @Test("loadTimeline populates from the selected community's outbox")
    func loadTimelinePopulates() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        secretStore.values[SecretAccounts.activityPubPublishToken(siteID: "site-1")] = "token"

        var ledger = CommunitiesLedger()
        let community = JoinedCommunity(
            actorID: URL(string: "https://lemmy.ml/c/birding")!,
            outboxURL: URL(string: "https://lemmy.ml/c/birding/outbox")!,
            handle: "@birding@lemmy.ml", displayName: "Birding", joinedAt: Date(),
            followActivityID: nil)
        ledger.record(community)
        try ledger.save(to: config)

        let fake = FakeTransport([
            "https://lemmy.ml/c/birding/outbox": (200, """
                {"id":"https://lemmy.ml/c/birding/outbox","type":"OrderedCollection","totalItems":1,
                 "first":"https://lemmy.ml/c/birding/outbox?page=1"}
                """),
            "https://lemmy.ml/c/birding/outbox?page=1": (200, """
                {"id":"https://lemmy.ml/c/birding/outbox?page=1","type":"OrderedCollectionPage",
                 "orderedItems":[
                   {"id":"https://lemmy.ml/activities/1","type":"Create",
                    "object":{"id":"https://lemmy.ml/post/1","type":"Page","name":"Osprey sighting"}}
                 ]}
                """),
        ])
        let model = Self.model(secretStore: secretStore, fake: fake)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))

        // `selectCommunity` already fires `loadTimeline()` in a fire-and-forget `Task`; the
        // explicit `await` below is what the test actually waits on, so the redundant first load
        // is harmless (same fetch, same result) rather than a race.
        model.selectCommunity(community.id)
        await model.loadTimeline()

        #expect(model.timeline.count == 1)
        #expect(model.timeline.first?.title == "Osprey sighting")
        #expect(model.isLoadingTimeline == false)
    }

    // MARK: - Finding 3: confirmLeave clears leaveConfirmation before the network round-trip

    /// Before the fix, `leaveConfirmation = nil` ran *after* `await membership.unfollow(...)`
    /// completed — so `CommunitiesView`'s alert (whose `isPresented` getter is
    /// `leaveConfirmation != nil`) stayed presentable for the whole in-flight duration, and a
    /// second tap could re-enter `confirmLeave()` and fire a second `unfollow`. Proven here by
    /// holding the unfollow request open and asserting `leaveConfirmation` is already nil while
    /// it's still in flight — mirroring `SiteContentActions.confirmDelete()`'s synchronous clear.
    @Test("confirmLeave clears leaveConfirmation synchronously, before the unfollow completes")
    func confirmLeaveClearsConfirmationBeforeNetworkCompletes() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        secretStore.values[SecretAccounts.activityPubPublishToken(siteID: "site-1")] = "token"

        var ledger = CommunitiesLedger()
        let community = JoinedCommunity(
            actorID: URL(string: "https://lemmy.ml/c/birding")!,
            outboxURL: URL(string: "https://lemmy.ml/c/birding/outbox")!,
            handle: "@birding@lemmy.ml", displayName: "Birding", joinedAt: Date(),
            followActivityID: "https://example.com/users/site/outbox/1")
        ledger.record(community)
        try ledger.save(to: config)

        let unfollowURL = "https://example.com/users/site/outbox"
        let fake = FakeTransport([unfollowURL: (202, "{}")])
        await fake.gate(unfollowURL)

        let model = Self.model(secretStore: secretStore, fake: fake)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))
        model.requestLeave(community)
        #expect(model.leaveConfirmation == community)

        let leaveTask = Task { await model.confirmLeave() }
        // Wait for the unfollow request to actually be in flight (held open by the gate) before
        // asserting — otherwise this races the Task's own scheduling.
        await fake.waitUntilRequested(unfollowURL)

        #expect(model.leaveConfirmation == nil)

        await fake.release(unfollowURL)
        await leaveTask.value

        #expect(model.joined.isEmpty)
    }

    // MARK: - Finding 4: loadTimeline discards a stale, slower-than-newer-selection load

    /// Selects community A (whose outbox fetch is held open), then quickly selects community B
    /// (whose outbox answers immediately). Before the fix, A's slower response — once released —
    /// would land after B's and overwrite `timeline` with A's stale posts. The generation/token
    /// guard should make A's late-arriving load a no-op: B's page is never even fetched... no,
    /// A's page fetch is what should never happen, since `loadTimeline` returns right after the
    /// stale collection-head check.
    @Test("selecting a new community discards a still-in-flight load for the previous one")
    func selectCommunityDiscardsStaleTimeline() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        secretStore.values[SecretAccounts.activityPubPublishToken(siteID: "site-1")] = "token"

        var ledger = CommunitiesLedger()
        let communityA = JoinedCommunity(
            actorID: URL(string: "https://a.example/actor")!,
            outboxURL: URL(string: "https://a.example/outbox")!,
            handle: "@a@a.example", displayName: "A", joinedAt: Date(), followActivityID: nil)
        let communityB = JoinedCommunity(
            actorID: URL(string: "https://b.example/actor")!,
            outboxURL: URL(string: "https://b.example/outbox")!,
            handle: "@b@b.example", displayName: "B", joinedAt: Date(), followActivityID: nil)
        ledger.record(communityA)
        ledger.record(communityB)
        try ledger.save(to: config)

        let aOutbox = "https://a.example/outbox"
        let aPage = "https://a.example/outbox?page=1"
        let bOutbox = "https://b.example/outbox"
        let bPage = "https://b.example/outbox?page=1"
        let fake = FakeTransport([
            aOutbox: (200, """
                {"id":"\(aOutbox)","type":"OrderedCollection","totalItems":1,"first":"\(aPage)"}
                """),
            aPage: (200, """
                {"id":"\(aPage)","type":"OrderedCollectionPage","orderedItems":[
                  {"id":"https://a.example/post/1","type":"Create",
                   "object":{"id":"https://a.example/post/1","type":"Page","name":"A post"}}
                ]}
                """),
            bOutbox: (200, """
                {"id":"\(bOutbox)","type":"OrderedCollection","totalItems":1,"first":"\(bPage)"}
                """),
            bPage: (200, """
                {"id":"\(bPage)","type":"OrderedCollectionPage","orderedItems":[
                  {"id":"https://b.example/post/1","type":"Create",
                   "object":{"id":"https://b.example/post/1","type":"Page","name":"B post"}}
                ]}
                """),
        ])
        await fake.gate(aOutbox)

        let model = Self.model(secretStore: secretStore, fake: fake)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))

        // Select A: fires a fire-and-forget load that immediately blocks on the gated outbox
        // fetch.
        model.selectCommunity(communityA.id)
        await fake.waitUntilRequested(aOutbox)

        // Select B before A's load has finished — bumps the generation counter. Explicitly await
        // the load (redundant with `selectCommunity`'s own fire-and-forget `Task`, but this is
        // what the test actually synchronizes on, same pattern as the other `loadTimeline` tests
        // above).
        model.selectCommunity(communityB.id)
        await model.loadTimeline()

        #expect(model.timeline.count == 1)
        #expect(model.timeline.first?.title == "B post")
        #expect(model.isLoadingTimeline == false)

        // Release A's gate and let its stale load resume. It should discover its token is stale
        // right after the collection-head fetch and return without ever requesting A's page or
        // touching `timeline`/`isLoadingTimeline`.
        await fake.release(aOutbox)
        try await Task.sleep(for: .milliseconds(100))  // sleep-is-subject: negative assertion, no event to wait for

        #expect(model.timeline.first?.title == "B post")
        #expect(model.isLoadingTimeline == false)
        let requested = await fake.requestedURLs.map(\.absoluteString)
        #expect(!requested.contains(aPage))
    }

    @Test("selecting a community with no outbox clears a stuck loading spinner")
    func selectingCommunityWithNoOutboxClearsStuckSpinner() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        secretStore.values[SecretAccounts.activityPubPublishToken(siteID: "site-1")] = "token"

        var ledger = CommunitiesLedger()
        let communityA = JoinedCommunity(
            actorID: URL(string: "https://a.example/actor")!,
            outboxURL: URL(string: "https://a.example/outbox")!,
            handle: "@a@a.example", displayName: "A", joinedAt: Date(), followActivityID: nil)
        // No `outboxURL` — the actor document this was resolved from didn't advertise one.
        let communityB = JoinedCommunity(
            actorID: URL(string: "https://b.example/actor")!,
            outboxURL: nil,
            handle: "@b@b.example", displayName: "B", joinedAt: Date(), followActivityID: nil)
        ledger.record(communityA)
        ledger.record(communityB)
        try ledger.save(to: config)

        let aOutbox = "https://a.example/outbox"
        let fake = FakeTransport([
            aOutbox: (200, """
                {"id":"\(aOutbox)","type":"OrderedCollection","totalItems":0}
                """),
        ])
        await fake.gate(aOutbox)

        let model = Self.model(secretStore: secretStore, fake: fake)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))

        // Select A: its load blocks on the gated outbox fetch, leaving `isLoadingTimeline` true.
        model.selectCommunity(communityA.id)
        await fake.waitUntilRequested(aOutbox)
        #expect(model.isLoadingTimeline == true)

        // Select B before A's load resolves. B has no outbox, so `loadTimeline()` bails at its
        // entry guard — before this fix, that guard didn't touch `isLoadingTimeline`, leaving it
        // stuck at A's `true` with nothing left to ever clear it.
        model.selectCommunity(communityB.id)
        await model.loadTimeline()

        #expect(model.isLoadingTimeline == false)
        #expect(model.timeline.isEmpty)

        await fake.release(aOutbox)
    }

    // MARK: - Finding 7: joining an already-joined community doesn't re-POST a Follow

    @Test("join is a no-op if the resolved actor is already joined")
    func joinSkipsNetworkForAlreadyJoinedCommunity() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        secretStore.values[SecretAccounts.activityPubPublishToken(siteID: "site-1")] = "token"
        let fake = FakeTransport([
            "https://lemmy.ml/c/birding": (200, """
                {"id":"https://lemmy.ml/c/birding","type":"Group","preferredUsername":"birding",
                 "name":"Birding","outbox":"https://lemmy.ml/c/birding/outbox"}
                """),
            "https://example.com/users/site/outbox":
                (202, #"{"id":"https://example.com/users/site/outbox/1"}"#),
        ])

        let model = Self.model(secretStore: secretStore, fake: fake)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))
        model.joinHandleText = "https://lemmy.ml/c/birding"
        await model.join()
        #expect(model.joined.count == 1)
        let followRequestsAfterFirstJoin = await fake.requestedURLs.count

        model.joinHandleText = "https://lemmy.ml/c/birding"
        await model.join()

        #expect(model.joined.count == 1)
        #expect(model.joinHandleText.isEmpty)
        // Re-resolving the actor is fine (needed to know it's the same one), but no new POST to
        // the outbox (the Follow) should have happened.
        let requestedAfterSecondJoin = await fake.requestedURLs
        let followPOSTCount = requestedAfterSecondJoin.filter {
            $0.absoluteString == "https://example.com/users/site/outbox"
        }.count
        #expect(followPOSTCount == 1)
        #expect(followRequestsAfterFirstJoin >= 1)
    }

    /// The already-joined check above only helps once the *first* `join()` has actually landed in
    /// `joined` — it can't stop a second call that starts while the first is still awaiting the
    /// resolve/follow round-trip. `isJoining` closes that gap directly.
    @Test("a second concurrent join() call is a no-op while the first is still in flight")
    func joinIgnoresConcurrentCallWhileInFlight() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        secretStore.values[SecretAccounts.activityPubPublishToken(siteID: "site-1")] = "token"
        let actorURL = "https://lemmy.ml/c/birding"
        let fake = FakeTransport([
            actorURL: (200, """
                {"id":"\(actorURL)","type":"Group","preferredUsername":"birding",
                 "name":"Birding","outbox":"https://lemmy.ml/c/birding/outbox"}
                """),
            "https://example.com/users/site/outbox":
                (202, #"{"id":"https://example.com/users/site/outbox/1"}"#),
        ])
        await fake.gate(actorURL)

        let model = Self.model(secretStore: secretStore, fake: fake)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))
        model.joinHandleText = actorURL

        // Fire the first join and let it block on the gated actor-document fetch — `isJoining`
        // should already be set by the time this call is observably in flight.
        let firstJoin = Task { await model.join() }
        await fake.waitUntilRequested(actorURL)
        #expect(model.isJoining == true)

        // A second call while the first hasn't resolved yet must bail immediately, before ever
        // touching the network.
        await model.join()
        let requestCountAfterSecondCall = await fake.requestedURLs.count

        await fake.release(actorURL)
        await firstJoin.value

        #expect(model.joined.count == 1)
        #expect(model.isJoining == false)
        #expect(requestCountAfterSecondCall == 1)
    }

    // MARK: - Finding 5: .noSiteURL is real and retry() recovers it

    @Test("configure sets state to .noSiteURL when the site has never been published")
    func configureSetsNoSiteURLForUnpublishedSite() async throws {
        let (config, source) = try Self.makeSiteDirectories(domain: nil)
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        let model = Self.model(secretStore: secretStore, fake: FakeTransport())

        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))

        #expect(model.state == .noSiteURL)
    }

    /// Before the fix, `.noSiteURL` was dead code — nothing ever set it, and there was no way to
    /// notice a site had been published after the pane opened short of closing and reopening the
    /// window. `retry()` re-reads the site's `.site-config`, so publishing the site becomes
    /// recoverable from inside the pane, mirroring `FollowersModel.retry()`.
    @Test("retry re-resolves the site URL, so publishing recovers .noSiteURL")
    func retryRecoversNoSiteURL() async throws {
        let (config, source) = try Self.makeSiteDirectories(domain: nil)
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        let model = Self.model(secretStore: secretStore, fake: FakeTransport())

        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))
        #expect(model.state == .noSiteURL)

        // The owner goes and publishes, exactly as the message asks.
        try "DOMAIN=example.com\n".write(
            to: source.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        await model.retry()

        #expect(model.state == .idle)
    }

    // MARK: - Discovery (V-5.4, #371)

    @Test("searchDiscovery populates results from the configured instance")
    func searchDiscoveryPopulatesResults() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        let appSettings = scratchAppSettings()
        appSettings.communitySearchInstance = "lemmy.example"
        let searchURL = "https://lemmy.example/api/v3/search"
            + "?q=birding&type_=Communities&listing_type=All&sort=TopAll&limit=20"
        let fake = FakeTransport([
            searchURL: (200, """
                {"communities":[
                  {"community":{"name":"birding","title":"Birding",
                    "actor_id":"https://lemmy.example/c/birding"},
                   "counts":{"subscribers":42}}
                ]}
                """),
        ])

        let model = Self.model(secretStore: secretStore, fake: fake, appSettings: appSettings)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))
        model.discoveryQuery = "birding"

        await model.searchDiscovery()

        #expect(model.discoveryResults.count == 1)
        #expect(model.discoveryResults.first?.name == "birding")
        #expect(model.discoveryResults.first?.subscriberCount == 42)
        #expect(model.discoveryFailure == nil)
        #expect(model.isSearchingDiscovery == false)
    }

    @Test("searchDiscovery surfaces a discoveryFailure without touching the blocking alert")
    func searchDiscoveryFailureSurfacesInlineError() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        let appSettings = scratchAppSettings()
        appSettings.communitySearchInstance = "lemmy.example"
        let searchURL = "https://lemmy.example/api/v3/search"
            + "?q=birding&type_=Communities&listing_type=All&sort=TopAll&limit=20"
        let fake = FakeTransport([searchURL: (500, "internal error")])

        let model = Self.model(secretStore: secretStore, fake: fake, appSettings: appSettings)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))
        model.discoveryQuery = "birding"

        await model.searchDiscovery()

        #expect(model.discoveryResults.isEmpty)
        #expect(model.discoveryFailure?.summary
            == "Anglesite couldn't search lemmy.example. Check your internet connection or try a different source, then search again.")
        // The server's body stays under Show Details (#2292).
        #expect(model.discoveryFailure?.summary.contains("internal error") == false)
        #expect(model.discoveryFailure?.detail != nil)
        // A search hiccup is recoverable in-panel (try again), not the alert-worthy failure
        // `errorMessage`'s `.alert` binds to.
        #expect(model.errorMessage == nil)
    }

    @Test("searchDiscovery clears results for a blank query without making a request")
    func searchDiscoveryBlankQueryClears() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        let fake = FakeTransport()

        let model = Self.model(secretStore: secretStore, fake: fake)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))
        model.discoveryQuery = "   "

        await model.searchDiscovery()

        #expect(model.discoveryResults.isEmpty)
        #expect(await fake.requestedURLs.isEmpty)
    }

    /// Before the generation guard, a slow response to an earlier, now-stale query could land
    /// after a newer one and silently overwrite its results — mirrors
    /// `selectCommunityDiscardsStaleTimeline`'s proof for `loadTimeline()`'s own guard.
    @Test("a slower response to an earlier search doesn't overwrite a newer search's results")
    func searchDiscoveryDiscardsStaleResponse() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        let appSettings = scratchAppSettings()
        appSettings.communitySearchInstance = "lemmy.example"
        let firstURL = "https://lemmy.example/api/v3/search"
            + "?q=first&type_=Communities&listing_type=All&sort=TopAll&limit=20"
        let secondURL = "https://lemmy.example/api/v3/search"
            + "?q=second&type_=Communities&listing_type=All&sort=TopAll&limit=20"
        let fake = FakeTransport([
            firstURL: (200, """
                {"communities":[
                  {"community":{"name":"first","title":"First",
                    "actor_id":"https://lemmy.example/c/first"}}
                ]}
                """),
            secondURL: (200, """
                {"communities":[
                  {"community":{"name":"second","title":"Second",
                    "actor_id":"https://lemmy.example/c/second"}}
                ]}
                """),
        ])
        await fake.gate(firstURL)

        let model = Self.model(secretStore: secretStore, fake: fake, appSettings: appSettings)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))

        model.discoveryQuery = "first"
        let firstSearch = Task { await model.searchDiscovery() }
        await fake.waitUntilRequested(firstURL)

        // Search "second" before "first"'s gated response resolves — bumps the generation.
        model.discoveryQuery = "second"
        await model.searchDiscovery()

        #expect(model.discoveryResults.map(\.name) == ["second"])
        #expect(model.isSearchingDiscovery == false)

        // Release "first"'s gate and let its stale response resume. It should discover its token
        // is stale and return without touching `discoveryResults`/`isSearchingDiscovery`.
        await fake.release(firstURL)
        await firstSearch.value

        #expect(model.discoveryResults.map(\.name) == ["second"])
        #expect(model.isSearchingDiscovery == false)
    }

    @Test("joinFromDiscovery routes a search result through the same join() path as a typed handle")
    func joinFromDiscoveryUsesJoinPath() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        secretStore.values[SecretAccounts.activityPubPublishToken(siteID: "site-1")] = "token"
        let fake = FakeTransport([
            "https://lemmy.ml/c/birding": (200, """
                {"id":"https://lemmy.ml/c/birding","type":"Group","preferredUsername":"birding",
                 "name":"Birding","outbox":"https://lemmy.ml/c/birding/outbox"}
                """),
            "https://example.com/users/site/outbox":
                (202, #"{"id":"https://example.com/users/site/outbox/1"}"#),
        ])

        let model = Self.model(secretStore: secretStore, fake: fake)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))
        model.discoveryPresented = true
        model.discoveryQuery = "birding"
        let result = CommunitySearchResult(
            actorID: URL(string: "https://lemmy.ml/c/birding")!, name: "birding", title: "Birding",
            instance: "lemmy.ml", subscriberCount: 10)

        await model.joinFromDiscovery(result)

        #expect(model.joined.count == 1)
        #expect(model.joined.first?.actorID.absoluteString == "https://lemmy.ml/c/birding")
        #expect(model.errorMessage == nil)
        // A successful join closes the sheet and resets its search state.
        #expect(model.discoveryPresented == false)
        #expect(model.discoveryQuery.isEmpty)
        #expect(model.discoveryResults.isEmpty)
    }

    @Test("joinFromDiscovery leaves the sheet open when the join fails")
    func joinFromDiscoveryKeepsSheetOpenOnFailure() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        secretStore.values[SecretAccounts.activityPubPublishToken(siteID: "site-1")] = "token"
        let fake = FakeTransport(["https://lemmy.ml/c/ghost": (404, "not found")])

        let model = Self.model(secretStore: secretStore, fake: fake)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))
        model.discoveryPresented = true
        let result = CommunitySearchResult(
            actorID: URL(string: "https://lemmy.ml/c/ghost")!, name: "ghost", title: nil,
            instance: "lemmy.ml", subscriberCount: nil)

        await model.joinFromDiscovery(result)

        #expect(model.joined.isEmpty)
        #expect(model.errorMessage != nil)
        #expect(model.discoveryPresented == true)
    }

    // MARK: - Owner-facing copy (#2292)

    @Test("join without a published Fediverse site says what to turn on, with no detail")
    func joinNotConnectedCopy() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        // No publish token: the site isn't provisioned for the Fediverse.
        let model = Self.model(secretStore: InMemorySecretStore(), fake: FakeTransport([:]))
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))
        model.joinHandleText = "!birding@lemmy.ml"

        await model.join()

        #expect(model.errorTitle == "Couldn't Join the Community")
        #expect(model.errorMessage
            == "This site isn't connected to the Fediverse yet. Nothing was joined. Turn on the Fediverse in Settings ▸ Workers, then publish again.")
        #expect(model.errorMessageDetail == nil)
    }

    @Test("a network failure on join points at the connection")
    func joinNetworkCopy() {
        let failure = CommunitiesFailure.join(
            "!birding@lemmy.ml", CommunityActorResolverError.requestFailed(status: 0, body: "offline"))
        #expect(failure.summary
            == "Anglesite couldn't join !birding@lemmy.ml. Nothing was joined. Check your internet connection, then try again.")
        #expect(failure.detail?.contains("offline") == true)
    }

    @Test("a failed leave says the owner is still a member")
    func leaveCopy() {
        let failure = CommunitiesFailure.leave(
            "Birding", CommunityMembershipError.requestFailed(status: 500, body: "server error"))
        #expect(failure.summary
            == "Anglesite couldn't leave Birding. You are still a member of this community. Check your internet connection, then try again.")
        #expect(failure.detail?.contains("server error") == true)
    }

    @Test("a failed timeline load names how to retry")
    func timelineCopy() {
        let failure = CommunitiesFailure.timeline(
            "Birding", GroupTimelineError.requestFailed(status: 500, body: "server error"))
        #expect(failure.summary
            == "Anglesite couldn't load the posts from Birding. Your membership is unchanged. Click Try Again.")
        #expect(failure.detail?.contains("server error") == true)
    }

    @Test("a bad search source points at the Source field")
    func searchInvalidInstanceCopy() {
        let failure = CommunitiesFailure.search("not a host", CommunitySearchError.invalidInstance)
        #expect(failure.summary
            == "Anglesite couldn't search not a host. Check the server name in Source, then search again.")
    }

    @Test("a rejected publish token on join or leave says to publish again")
    func tokenRejectedCopy() {
        let rejected = CommunityMembershipError.requestFailed(status: 401, body: "unauthorized")
        #expect(CommunitiesFailure.join("!birding@lemmy.ml", rejected).summary
            == "Anglesite couldn't join !birding@lemmy.ml. Nothing was joined. Publish your site again to reconnect Anglesite to it, then try again.")
        #expect(CommunitiesFailure.leave("Birding",
            CommunityMembershipError.requestFailed(status: 403, body: "forbidden")).summary
            == "Anglesite couldn't leave Birding. You are still a member of this community. Publish your site again to reconnect Anglesite to it, then try again.")
    }

    @Test("a failed timeline load offers Try Again, which loads the same community again")
    func timelineFailureOffersRetry() async throws {
        let (config, source) = try Self.makeSiteDirectories()
        defer { try? FileManager.default.removeItem(at: config.deletingLastPathComponent()) }
        let secretStore = InMemorySecretStore()
        secretStore.values[SecretAccounts.activityPubPublishToken(siteID: "site-1")] = "token"

        var ledger = CommunitiesLedger()
        let community = JoinedCommunity(
            actorID: URL(string: "https://lemmy.ml/c/birding")!,
            outboxURL: URL(string: "https://lemmy.ml/c/birding/outbox")!,
            handle: "@birding@lemmy.ml", displayName: "Birding", joinedAt: Date(),
            followActivityID: nil)
        ledger.record(community)
        try ledger.save(to: config)

        let fake = FakeTransport(["https://lemmy.ml/c/birding/outbox": (500, "server error")])
        let model = Self.model(secretStore: secretStore, fake: fake)
        model.configure(site: Self.site(configDirectory: config, sourceDirectory: source))
        model.selectCommunity(community.id)
        await model.loadTimeline()

        #expect(model.errorTitle == "Couldn't Load Posts")
        #expect(model.canRetryError)
        let outbox = URL(string: "https://lemmy.ml/c/birding/outbox")!
        let before = await fake.requestedURLs.filter { $0 == outbox }.count

        await model.retryAfterError()

        // The retry fetched the outbox again and failed again, so the alert is back with its retry.
        // `>=`, not `==`: `selectCommunity` also starts its own load in a `Task`, which may record
        // its request after `before` was read.
        #expect(await fake.requestedURLs.filter { $0 == outbox }.count >= before + 1)
        #expect(model.errorTitle == "Couldn't Load Posts")
        #expect(model.canRetryError)

        model.dismissError()
        #expect(model.errorMessage == nil)
        #expect(!model.canRetryError)
    }

    @Test("an http Source points at the Source field, not the connection")
    func searchInsecureSourceCopy() {
        let failure = CommunitiesFailure.search("http://lemmy.example", CommunitySearchError.insecureURL)
        #expect(failure.summary
            == "Anglesite couldn't search http://lemmy.example. Check the server name in Source, then search again.")
    }
}
