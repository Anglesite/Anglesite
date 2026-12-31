import Testing
import Foundation
import AnglesiteCore
@testable import AnglesiteAppCore

@Suite("ContactsModel")
@MainActor
struct ContactsModelTests {
    private static func makeSite() throws -> CurrentSite {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ContactsModelTests-\(UUID().uuidString)")
        let config = root.appendingPathComponent("Config")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        return CurrentSite(
            id: "site-1", packageURL: root, sourceDirectory: root, configDirectory: config)
    }

    private struct FakeContactsProvider: ContactsProviding {
        var result: Result<[MatchableContact], Error>
        func matchableContacts() async throws -> [MatchableContact] {
            try result.get()
        }
    }

    @Test("loads an empty list for a fresh site")
    func loadsEmptyForFreshSite() async throws {
        let model = ContactsModel(contactsProvider: FakeContactsProvider(result: .success([])))
        model.configure(site: try Self.makeSite())
        await model.reload()

        #expect(model.loadState == .loaded)
        #expect(model.contacts.isEmpty)
    }

    @Test("reload surfaces corruptFile when contacts.json fails to decode")
    func reloadSurfacesCorruptFile() async throws {
        let site = try Self.makeSite()
        try Data("{ not json".utf8).write(
            to: site.configDirectory.appendingPathComponent(ContactStore.filename))

        let model = ContactsModel(contactsProvider: FakeContactsProvider(result: .success([])))
        model.configure(site: site)
        await model.reload()

        #expect(model.loadState == .corruptFile)
        #expect(model.contacts.isEmpty)
    }

    @Test("add then remove round-trips through the store")
    func addAndRemove() async throws {
        let model = ContactsModel(contactsProvider: FakeContactsProvider(result: .success([])))
        model.configure(site: try Self.makeSite())
        await model.reload()

        await model.add(me: URL(string: "https://alice.example")!, displayName: "Alice")
        #expect(model.contacts.count == 1)

        let added = try #require(model.contacts.first)
        await model.remove(added)
        #expect(model.contacts.isEmpty)
    }

    @Test("scanForMatches surfaces a promotion suggestion")
    func scanSurfacesPromotion() async throws {
        let bob = URL(string: "https://mastodon.social/users/bob")!
        let provider = FakeContactsProvider(
            result: .success([
                MatchableContact(
                    displayName: "Bob Jones", urlAddresses: [], socialProfileURLs: [bob])
            ]))
        let model = ContactsModel(contactsProvider: provider)
        model.configure(site: try Self.makeSite())
        await model.reload()

        await model.scanForMatches(candidateFollowerURLs: [bob])

        #expect(model.suggestions.count == 1)
        #expect(model.scanFailure == nil)
    }

    @Test("scanForMatches surfaces permission denial without crashing")
    func scanSurfacesDenial() async throws {
        let provider = FakeContactsProvider(result: .failure(ContactsAccessError.denied))
        let model = ContactsModel(contactsProvider: provider)
        model.configure(site: try Self.makeSite())
        await model.reload()

        await model.scanForMatches(candidateFollowerURLs: [])

        #expect(model.scanFailure == .permissionDenied)
        #expect(model.suggestions.isEmpty)
    }

    @Test("accepting a promotion suggestion adds it as a contact and clears the suggestion")
    func acceptPromotion() async throws {
        let bob = URL(string: "https://mastodon.social/users/bob")!
        let provider = FakeContactsProvider(
            result: .success([
                MatchableContact(
                    displayName: "Bob Jones", urlAddresses: [], socialProfileURLs: [bob])
            ]))
        let model = ContactsModel(contactsProvider: provider)
        model.configure(site: try Self.makeSite())
        await model.reload()
        await model.scanForMatches(candidateFollowerURLs: [bob])
        let suggestion = try #require(model.suggestions.first)

        await model.accept(suggestion)

        #expect(model.contacts.contains { $0.me == bob && $0.displayName == "Bob Jones" })
        #expect(model.suggestions.isEmpty)
    }

    @Test("accepting a promotion suggestion records the follower URL as linkedActor (#966 review)")
    func acceptPromotionSetsLinkedActor() async throws {
        let bob = URL(string: "https://mastodon.social/users/bob")!
        let provider = FakeContactsProvider(
            result: .success([
                MatchableContact(
                    displayName: "Bob Jones", urlAddresses: [], socialProfileURLs: [bob])
            ]))
        let model = ContactsModel(contactsProvider: provider)
        model.configure(site: try Self.makeSite())
        await model.reload()
        await model.scanForMatches(candidateFollowerURLs: [bob])
        let suggestion = try #require(model.suggestions.first)

        await model.accept(suggestion)

        let added = try #require(model.contacts.first)
        #expect(added.linkedActor == bob)
    }

    @Test("a manually-added contact leaves linkedActor nil")
    func manualAddLeavesLinkedActorNil() async throws {
        let model = ContactsModel(contactsProvider: FakeContactsProvider(result: .success([])))
        model.configure(site: try Self.makeSite())
        await model.reload()

        await model.add(me: URL(string: "https://alice.example")!, displayName: "Alice")

        let added = try #require(model.contacts.first)
        #expect(added.linkedActor == nil)
    }

    @Test("add fires a fire-and-forget allowlist push without blocking or throwing")
    func addTriggersAllowlistPush() async throws {
        let recorder = PushRecorder()
        let model = ContactsModel(
            contactsProvider: FakeContactsProvider(result: .success([])),
            pushAllowlist: { url in await recorder.record(url) })
        let site = try Self.makeSite()
        model.configure(site: site)
        await model.reload()

        await model.add(me: URL(string: "https://alice.example")!, displayName: "Alice")
        await recorder.waitForCall()

        #expect(await recorder.calls == [site.configDirectory])
    }

    @Test("update fires a fire-and-forget allowlist push")
    func updateTriggersAllowlistPush() async throws {
        let recorder = PushRecorder()
        let model = ContactsModel(
            contactsProvider: FakeContactsProvider(result: .success([])),
            pushAllowlist: { url in await recorder.record(url) })
        model.configure(site: try Self.makeSite())
        await model.reload()
        await model.add(me: URL(string: "https://alice.example")!, displayName: "Alice")
        await recorder.waitForCall()
        var added = try #require(model.contacts.first)
        added.displayName = "Alice Renamed"

        await model.update(added)
        await recorder.waitForCall(count: 2)

        #expect(await recorder.calls.count == 2)
    }

    @Test("remove fires a fire-and-forget allowlist push")
    func removeTriggersAllowlistPush() async throws {
        let recorder = PushRecorder()
        let model = ContactsModel(
            contactsProvider: FakeContactsProvider(result: .success([])),
            pushAllowlist: { url in await recorder.record(url) })
        model.configure(site: try Self.makeSite())
        await model.reload()
        await model.add(me: URL(string: "https://alice.example")!, displayName: "Alice")
        await recorder.waitForCall()
        let added = try #require(model.contacts.first)

        await model.remove(added)
        await recorder.waitForCall(count: 2)

        #expect(await recorder.calls.count == 2)
    }

    @Test("rapid pushes execute in FIFO order, not completion order (#1567 review)")
    func pushesExecuteInFIFOOrder() async throws {
        // The first push is deliberately slower than the second so that, absent chaining, the
        // second (fast) push would start and finish before the first (slow) one completes —
        // exactly the out-of-order-completion bug this test guards against.
        let recorder = OrderedPushRecorder(delays: [.milliseconds(100), .zero])
        let model = ContactsModel(
            contactsProvider: FakeContactsProvider(result: .success([])),
            pushAllowlist: { url in await recorder.push(url) })
        let site = try Self.makeSite()
        model.configure(site: site)
        await model.reload()

        // add() fires the first (slow) push; remove() fires the second (fast) push immediately
        // after, before the first has had a chance to complete.
        await model.add(me: URL(string: "https://alice.example")!, displayName: "Alice")
        let added = try #require(model.contacts.first)
        await model.remove(added)

        await recorder.waitForEvents(count: 4)

        #expect(await recorder.events == ["start-1", "end-1", "start-2", "end-2"])
    }

    @Test("configure(site:) resets per-site state so a window replay never leaks another site's contacts (#966 review)")
    func configureResetsStateAcrossSites() async throws {
        let model = ContactsModel(contactsProvider: FakeContactsProvider(result: .success([])))
        let firstSite = try Self.makeSite()
        model.configure(site: firstSite)
        await model.reload()
        await model.add(me: URL(string: "https://alice.example")!, displayName: "Alice")
        #expect(model.contacts.count == 1)
        #expect(model.loadState == .loaded)

        // Simulate the same model instance being reused for a different site window (the
        // pattern `SiteWindowModel`'s cold-open path uses).
        let secondSite = try Self.makeSite()
        model.configure(site: secondSite)

        #expect(model.contacts.isEmpty)
        #expect(model.loadState == .idle)
        #expect(model.suggestions.isEmpty)
        #expect(model.scanFailure == nil)
        #expect(model.writeFailure == nil)
    }

    @Test("a write failure is surfaced via writeFailure rather than silently swallowed (#966 review)")
    func writeFailureIsSurfaced() async throws {
        // A regular file where `configDirectory` is expected forces the underlying
        // `ContactStore.write` to throw when it tries to create/write into it as a directory.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ContactsModelTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let configAsFile = root.appendingPathComponent("Config")
        try Data().write(to: configAsFile)
        let site = CurrentSite(
            id: "site-1", packageURL: root, sourceDirectory: root, configDirectory: configAsFile)

        let model = ContactsModel(contactsProvider: FakeContactsProvider(result: .success([])))
        model.configure(site: site)
        await model.reload()
        #expect(model.writeFailure == nil)

        await model.add(me: URL(string: "https://alice.example")!, displayName: "Alice")

        #expect(model.writeFailure?.summary
            == "Anglesite couldn't add “Alice” to your contacts. Your other contacts are unchanged. Click Add Contact… to try again.")
        #expect(model.writeFailure?.detail != nil)
        #expect(model.contacts.isEmpty)
    }

    @Test("a failed rename names the contact as the list still shows it (#2443 review)")
    func failedRenameUsesStoredName() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ContactsModelTests-\(UUID().uuidString)")
        let config = root.appendingPathComponent("Config")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let site = CurrentSite(
            id: "site-1", packageURL: root, sourceDirectory: root, configDirectory: config)

        let model = ContactsModel(
            contactsProvider: FakeContactsProvider(result: .success([])), pushAllowlist: { _ in })
        model.configure(site: site)
        await model.reload()
        await model.add(me: URL(string: "https://alice.example")!, displayName: "Alice")
        let alice = try #require(model.contacts.first)

        // A regular file where `Config/` was makes the next write throw.
        try FileManager.default.removeItem(at: config)
        try Data().write(to: config)

        var renamed = alice
        renamed.displayName = "Alicia"
        await model.update(renamed)

        #expect(model.writeFailure?.summary
            == "Anglesite couldn't save your changes to “Alice”. The contact is unchanged. Choose Edit… on the contact to try again.")
    }

    @Test("dismissing a suggestion removes it and it does not resurface until the next scan")
    func dismissSuggestion() async throws {
        let bob = URL(string: "https://mastodon.social/users/bob")!
        let provider = FakeContactsProvider(
            result: .success([
                MatchableContact(
                    displayName: "Bob Jones", urlAddresses: [], socialProfileURLs: [bob])
            ]))
        let model = ContactsModel(contactsProvider: provider)
        model.configure(site: try Self.makeSite())
        await model.reload()
        await model.scanForMatches(candidateFollowerURLs: [bob])
        let suggestion = try #require(model.suggestions.first)

        model.dismiss(suggestion)
        #expect(model.suggestions.isEmpty)

        await model.scanForMatches(candidateFollowerURLs: [bob])
        #expect(model.suggestions.isEmpty)
    }

    // MARK: Private feed address (#2733)

    private static func makeSite(config: String) throws -> CurrentSite {
        let site = try makeSite()
        try Data(config.utf8).write(to: site.sourceDirectory.appendingPathComponent(".site-config"))
        return site
    }

    @Test("shows the private feed address of the published site when a contact can sign in there")
    func privateFeedAddressShown() async throws {
        let model = ContactsModel(
            contactsProvider: FakeContactsProvider(result: .success([])),
            isPrivateFeedOffered: { $0.absoluteString == "https://me.example/contacts/feed" })
        model.configure(site: try Self.makeSite(config: "SITE_URL=https://me.example\n"))
        #expect(model.privateFeedAddress == nil)

        await model.loadPrivateFeedAddress()

        #expect(model.privateFeedAddress?.absoluteString == "https://me.example/contacts/feed")
    }

    @Test("uses the site's own domain once it is attached")
    func privateFeedAddressOnOwnDomain() async throws {
        let model = ContactsModel(
            contactsProvider: FakeContactsProvider(result: .success([])),
            isPrivateFeedOffered: { _ in true })
        model.configure(site: try Self.makeSite(
            config: "SITE_URL=https://me.workers.dev\nDOMAIN=me.example\nCF_DOMAIN_ATTACHED=me.example\n"))

        await model.loadPrivateFeedAddress()

        #expect(model.privateFeedAddress?.absoluteString == "https://me.example/contacts/feed")
    }

    @Test("shows no address when the published site doesn't offer the feed, also after it did")
    func privateFeedAddressHidden() async throws {
        let answers = AnswerQueue([true, false])
        let model = ContactsModel(
            contactsProvider: FakeContactsProvider(result: .success([])),
            isPrivateFeedOffered: { _ in await answers.next() })
        model.configure(site: try Self.makeSite(config: "SITE_URL=https://me.example\n"))

        await model.loadPrivateFeedAddress()
        #expect(model.privateFeedAddress != nil)
        await model.loadPrivateFeedAddress()
        #expect(model.privateFeedAddress == nil)
    }

    @Test("a site with no address of its own yet is not asked", arguments: [
        "",
        // The placeholder of a new site.
        "SITE_URL=https://example.com\n",
        // A domain that the owner chose but that isn't attached: it can still be someone else's site.
        "DOMAIN=me.example\n",
    ])
    func privateFeedAddressUnpublished(config: String) async throws {
        let answers = AnswerQueue([true])
        let model = ContactsModel(
            contactsProvider: FakeContactsProvider(result: .success([])),
            isPrivateFeedOffered: { _ in await answers.next() })
        model.configure(site: try Self.makeSite(config: config))

        await model.loadPrivateFeedAddress()

        #expect(model.privateFeedAddress == nil)
        #expect(await answers.remaining == 1)
    }

    @Test("an answer for the previous site never shows on the next one")
    func privateFeedAddressStale() async throws {
        let gate = AsyncStream<Void>.makeStream()
        let asked = AsyncStream<Void>.makeStream()
        let model = ContactsModel(
            contactsProvider: FakeContactsProvider(result: .success([])),
            isPrivateFeedOffered: { _ in
                asked.continuation.yield()
                for await _ in gate.stream { break }
                return true
            })
        model.configure(site: try Self.makeSite(config: "SITE_URL=https://me.example\n"))
        let load = Task { await model.loadPrivateFeedAddress() }
        for await _ in asked.stream { break }

        model.configure(site: try Self.makeSite())
        gate.continuation.yield()
        await load.value

        #expect(model.privateFeedAddress == nil)
    }

    // MARK: - Bluesky accounts (#1237)

    nonisolated private static let alice = ContactAccount(did: "did:plc:ewvi7nxzyoun6zhxrhs64oiz", handle: "alice.example.com")

    @Test("a typed handle becomes the account behind it, and is saved with the contact")
    func addsAccount() async throws {
        let model = ContactsModel(
            contactsProvider: FakeContactsProvider(result: .success([])), pushAllowlist: { _ in },
            resolveAccount: { identifier in
                #expect(identifier == "alice.example.com")
                return Self.alice
            })
        model.configure(site: try Self.makeSite())
        await model.reload()

        let account = try await model.account(for: "alice.example.com", current: nil)
        await model.add(me: nil, account: account, displayName: "Alice")

        #expect(model.contacts.map(\.account) == [Self.alice])
        #expect(model.contacts.first?.me == nil)
    }

    @Test("an edit that leaves the handle alone keeps the account without a lookup")
    func keepsAccount() async throws {
        let model = ContactsModel(
            contactsProvider: FakeContactsProvider(result: .success([])), pushAllowlist: { _ in },
            resolveAccount: { _ in throw ATProtoOAuthError.network("offline") })
        let current = Self.alice

        #expect(try await model.account(for: "alice.example.com", current: current) == current)
        #expect(try await model.account(for: current.did, current: current) == current)
        await #expect(throws: ATProtoOAuthError.self) {
            try await model.account(for: "bob.example.com", current: current)
        }
    }
}

/// Records `pushAllowlist` invocations from a detached `Task`, and lets a test await the Nth
/// call deterministically instead of racing an unstructured Task with a sleep.
private actor PushRecorder {
    private(set) var calls: [URL] = []
    private var continuations: [(Int, CheckedContinuation<Void, Never>)] = []

    func record(_ url: URL) {
        calls.append(url)
        continuations.removeAll { count, continuation in
            guard calls.count >= count else { return false }
            continuation.resume()
            return true
        }
    }

    func waitForCall(count: Int = 1) async {
        if calls.count >= count { return }
        await withCheckedContinuation { continuation in
            continuations.append((count, continuation))
        }
    }
}

/// Records `pushAllowlist` invocations as `"start-N"`/`"end-N"` markers, where `N` is the order
/// calls arrived in (not the order they finish) — lets a test prove pushes are chained FIFO
/// rather than racing. Each call's simulated work duration is drawn from `delays` by arrival
/// order, so an earlier call can be made deliberately slower than a later one: under FIFO
/// chaining the events still come out strictly `start-1, end-1, start-2, end-2, ...` even though
/// call 2 finishes its own work faster, because call 2 doesn't start until call 1's `Task`
/// completes.
private actor OrderedPushRecorder {
    private(set) var events: [String] = []
    private let delays: [Duration]
    private var arrivalCount = 0
    private var continuations: [(Int, CheckedContinuation<Void, Never>)] = []

    init(delays: [Duration]) {
        self.delays = delays
    }

    func push(_ url: URL) async {
        arrivalCount += 1
        let index = arrivalCount
        record("start-\(index)")
        let delay = index - 1 < delays.count ? delays[index - 1] : .zero
        if delay > .zero {
            try? await Task.sleep(for: delay)  // sleep-is-subject: fake's simulated push latency, not a wait-then-assert
        }
        record("end-\(index)")
    }

    private func record(_ event: String) {
        events.append(event)
        continuations.removeAll { count, continuation in
            guard events.count >= count else { return false }
            continuation.resume()
            return true
        }
    }

    func waitForEvents(count: Int) async {
        if events.count >= count { return }
        await withCheckedContinuation { continuation in
            continuations.append((count, continuation))
        }
    }
}

/// Answers in order, and counts what is left.
private actor AnswerQueue {
    private var answers: [Bool]
    init(_ answers: [Bool]) { self.answers = answers }
    var remaining: Int { answers.count }
    func next() -> Bool { answers.isEmpty ? false : answers.removeFirst() }
}
