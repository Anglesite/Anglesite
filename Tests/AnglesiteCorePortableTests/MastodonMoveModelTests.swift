import Foundation
import Testing
import AnglesiteTestSupport
@testable import AnglesiteCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite("Move from Mastodon assistant (#2671)")
@MainActor
final class MastodonMoveModelTests {
    /// What the assistant asked of the app around it.
    private final class Around {
        var openedPages: [URL] = []
        var copied: [String] = []
        var signInPages: [URL] = []
        var publishes = 0
        var closesSignIn = false
        var publishOutcome = MastodonMoveModel.PublishOutcome.published
        /// Whether a publish reaches the live site, with the Moved From list in it.
        var publishReachesSite = true
    }

    private final class Commits: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [[String]] = []
        private var outcome: (succeed: Bool, uncommitted: [String]?) = (true, [])
        var succeed: Bool { lock.withLock { outcome.succeed } }
        var uncommitted: [String]? { lock.withLock { outcome.uncommitted } }
        func fail(leaving paths: [String]?) { lock.withLock { outcome = (false, paths) } }
        var paths: [[String]] { lock.withLock { recorded } }
        func add(_ paths: [String]) { lock.withLock { recorded.append(paths) } }
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private let world = MastodonMoveWorld()
    private let clock = MastodonMoveClock()
    private let around = Around()
    private let commits = Commits()
    private let secrets = InMemorySecretStore(
        token: MastodonMoveWorld.publishToken, account: SecretAccounts.activityPubPublishToken(siteID: "site"))
    private let root: URL
    private let site: MastodonMoveModel.Site

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mastodon-move-\(UUID().uuidString)", isDirectory: true)
        site = MastodonMoveModel.Site(
            id: "site", sourceDirectory: root.appendingPathComponent("Source", isDirectory: true),
            configDirectory: root.appendingPathComponent("Config", isDirectory: true))
        for directory in [site.sourceDirectory, site.configDirectory] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try "SITE_DOMAIN=site.example\n".write(to: siteConfig, atomically: true, encoding: .utf8)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    private var siteConfig: URL { site.sourceDirectory.appendingPathComponent(".site-config") }
    private var recordFile: URL { site.configDirectory.appendingPathComponent("mastodon-move.json") }

    /// A model on the open site, as after a start of the app. Its long waits end at once, so
    /// `settled()` returns after one round.
    private func openSite() -> MastodonMoveModel {
        var environment = MastodonMoveModel.Environment()
        environment.accountTransport = world.transport
        environment.actorTransport = world.transport
        environment.pictureTransport = world.transport
        environment.commit = { [commits] _, paths, _ in
            commits.add(paths)
            return commits.succeed ? "abc123" : nil
        }
        environment.uncommitted = { [commits] _ in commits.uncommitted }
        environment.sleep = { if $0 >= MastodonMoveModel.watchPause { throw CancellationError() } }
        environment.now = { [clock] in clock.now }
        environment.calendar = Self.calendar
        let model = MastodonMoveModel(secretStore: secrets, environment: environment)
        model.configure(site: site, actions: .init(
            signIn: { [around] page in
                around.signInPages.append(page)
                if around.closesSignIn { return nil }
                let state = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name == "state" }?.value ?? ""
                return URL(string: "\(MastodonAccountClient.redirectURI)?code=abc&state=\(state)")
            },
            publish: { [around, world, site] in
                around.publishes += 1
                if around.publishReachesSite, around.publishOutcome == .published {
                    world.state.alsoKnownAs = MovedFromAccounts.load(siteDirectory: site.sourceDirectory)
                }
                return around.publishOutcome
            },
            openPage: { [around] in around.openedPages.append($0) },
            copy: { [around] in around.copied.append($0) }))
        return model
    }

    private func connected(_ handle: String = "@amy@mastodon.example") async -> MastodonMoveModel {
        let model = openSite()
        model.open()
        model.oldHandle = handle
        model.connect()
        await model.settled()
        return model
    }

    private func ready() async -> MastodonMoveModel {
        let model = await connected()
        model.confirm()
        await model.settled()
        return model
    }

    @Test("the whole move: read, confirm, publish, check, open the move page, follow again, finish")
    func wholeMove() async throws {
        let model = await connected(" https://mastodon.example/@amy ")
        #expect(model.step == .review)
        #expect(model.failure == nil)
        #expect(model.record?.oldHandle == "@amy@mastodon.example")
        #expect(model.record?.follows.count == 3)
        #expect(model.copiesProfile && model.followsAgain)
        // Nothing has changed anywhere until the owner says yes, and the app is signed out.
        #expect(around.publishes == 0)
        #expect(commits.paths.isEmpty)
        #expect(world.requests(to: "/oauth/revoke").count == 1)
        #expect(model.record?.signOutFailed == false)

        model.confirm()
        await model.settled()
        #expect(model.step == .ready)
        #expect(model.failure == nil)
        #expect(around.publishes == 1)
        #expect(commits.paths == [[".site-config", "anglesite.json", "public/fediverse-picture.png"]])
        #expect(MovedFromAccounts.load(siteDirectory: site.sourceDirectory) == [MastodonMoveWorld.oldActor])
        let config = try String(contentsOf: siteConfig, encoding: .utf8)
        #expect(config.contains("AP_ICON=/fediverse-picture.png"))
        let declared = try DomainConfigStore(sourceDirectory: site.sourceDirectory).load()
        #expect(declared.fediverse == .init(
            bio: "Bikes & bread", links: [.init(name: "Website", value: "https://amy.example")]))
        let active = declared.workers?.active ?? []
        #expect(active.contains("activitypub") && active.contains("webfinger"))
        #expect(world.follows.isEmpty)

        model.openMovePage()
        await model.settled()
        #expect(around.openedPages == [URL(string: "https://mastodon.example/settings/migration")!])
        #expect(around.copied == [MastodonMoveWorld.siteHandle])
        #expect(world.follows.isEmpty)

        // The owner pressed the button. The next start of the app sees it.
        world.state.movedTo = MastodonMoveWorld.siteActor
        world.state.siteFollowers = 45
        let later = openSite()
        await later.settled()
        #expect(later.step == .following)
        #expect(later.followersArrived == 42)
        #expect(world.follows.count == 3)

        world.state.siteFollowing = Array(world.follows.prefix(2))
        clock.advance(by: MastodonRefollow.patience)
        let nextDay = openSite()
        await nextDay.settled()
        #expect(nextDay.step == .finished)
        #expect(world.follows.count == 4)
        #expect(nextDay.record?.unanswered.map(\.handle) == ["di@other.example"])

        let afterwards = openSite()
        await afterwards.settled()
        #expect(afterwards.step == .finished)
        #expect(world.follows.count == 4)
    }

    @Test("neither the sign-in nor any other secret is ever written to the site's files")
    func nothingSecretOnDisk() async throws {
        _ = await ready()
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var checked = 0
        while let file = files.nextObject() as? URL {
            guard let data = try? Data(contentsOf: file) else { continue }
            checked += 1
            for secret in [MastodonMoveWorld.accessToken, MastodonMoveWorld.publishToken] {
                #expect(data.range(of: Data(secret.utf8)) == nil, "\(file.lastPathComponent)")
            }
        }
        #expect(checked >= 4)
    }

    @Test("the move page never opens while a check fails, and publishing again can put it right")
    func movePageNeedsChecks() async {
        around.publishReachesSite = false
        let model = await ready()
        #expect(model.step == .ready)
        #expect(model.failure == .oldAccountNotListed)
        #expect(model.canPublishAgain)
        model.openMovePage()
        await model.settled()
        #expect(around.openedPages.isEmpty)
        #expect(around.copied.isEmpty)
        #expect(!model.isChecking)

        around.publishReachesSite = true
        model.publishAgain()
        await model.settled()
        #expect(model.failure == nil)

        // It was right a moment ago, and is checked again right before the page opens.
        world.state.acceptsPublishToken = false
        model.openMovePage()
        await model.settled()
        #expect(model.failure == .keyRefused)
        #expect(around.openedPages.isEmpty)
    }

    @Test("a failed publish keeps the owner at the confirmation, with the publisher's own words")
    func publishFails() async {
        around.publishOutcome = .failed(summary: "Sign in to Cloudflare.", detail: "10000")
        let model = await ready()
        #expect(model.step == .review)
        #expect(model.failure == .publishFailed(summary: "Sign in to Cloudflare.", detail: "10000"))
        around.publishOutcome = .published
        model.confirm()
        await model.settled()
        #expect(model.step == .ready)
    }

    @Test("files that didn't get into the site's history stop the move before the publish", arguments: [
        ["public/"], ["public/fediverse-picture.png", "src/other.md"], nil,
    ])
    func commitFails(leaving uncommitted: [String]?) async {
        commits.fail(leaving: uncommitted)
        let model = await ready()
        #expect(model.step == .review)
        guard case .notSaved = model.failure else {
            Issue.record("unexpected failure: \(String(describing: model.failure))")
            return
        }
        #expect(around.publishes == 0)
    }

    @Test("no commit is fine when there was nothing to commit")
    func nothingToCommit() async {
        commits.fail(leaving: ["src/other.md"])
        let model = await ready()
        #expect(model.step == .ready)
        #expect(around.publishes == 1)
    }

    @Test("on a Mac without the site's key, the move is still seen, and the move page stays closed")
    func noPublishKey() async throws {
        _ = await ready()
        try secrets.delete(account: SecretAccounts.activityPubPublishToken(siteID: "site"))
        let elsewhere = openSite()
        await elsewhere.settled()
        elsewhere.openMovePage()
        await elsewhere.settled()
        #expect(elsewhere.failure == .keyRefused)
        #expect(elsewhere.canPublishAgain)
        #expect(around.openedPages.isEmpty)

        world.state.movedTo = MastodonMoveWorld.siteActor
        let afterMove = openSite()
        await afterMove.settled()
        #expect(afterMove.step == .following)
        #expect(afterMove.failure == .keyRefused)
        #expect(world.follows.isEmpty)
    }

    @Test("the owner's choices at the review step survive a failed publish and a quit")
    func choicesSurviveQuit() async {
        around.publishOutcome = .failed(summary: "Offline.", detail: nil)
        let model = await connected()
        model.followsAgain = false
        model.copiesProfile = false
        model.confirm()
        await model.settled()
        let later = openSite()
        #expect(later.step == .review)
        #expect(!later.followsAgain)
        #expect(!later.copiesProfile)
    }

    @Test("someone else's account is refused before its list is read, and the app signs out")
    func wrongAccount() async {
        world.state.signedInAs = "bo"
        let model = await connected()
        #expect(model.step == .start)
        #expect(model.failure == .wrongAccount(signedInAs: "@bo@mastodon.example"))
        #expect(world.requests(to: "/api/v1/accounts/1/following").isEmpty)
        #expect(world.requests(to: "/oauth/revoke").count == 1)
        #expect(!model.signOutFailed)
        #expect(!FileManager.default.fileExists(atPath: recordFile.path))
    }

    @Test("closing the sign-in page is not a failure")
    func signInClosed() async {
        around.closesSignIn = true
        let model = await connected()
        #expect(model.step == .start)
        #expect(model.failure == nil)
    }

    @Test("an account that already moved to some other place can't be moved here")
    func alreadyMoved() async {
        world.state.movedTo = "https://elsewhere.example/users/amy"
        let model = await connected()
        #expect(model.failure == .movedElsewhere("https://elsewhere.example/users/amy"))
        #expect(model.step == .start)
    }

    @Test("says so when the app can't end its sign-in on the old server")
    func signOutFails() async {
        world.state.revokeStatus = 503
        let model = await connected()
        #expect(model.step == .review)
        #expect(model.record?.signOutFailed == true)
        #expect(model.signOutFailed)

        // Also when the sign-in led nowhere.
        model.startOver()
        world.state.signedInAs = "bo"
        let other = await connected()
        #expect(other.failure == .wrongAccount(signedInAs: "@bo@mastodon.example"))
        #expect(other.signOutFailed)
    }

    @Test("a server without app sign-in is named, and the exported file works in its place")
    func exportedFile() async {
        world.state.allowsApps = false
        let model = await connected()
        #expect(model.failure == .signInNotOffered(server: "mastodon.example"))

        model.useExportedFile("Name\nCoffee\n")
        #expect(model.failure == .noAccountsInFile)

        model.useExportedFile("Account address,Show boosts\nbo@social.example,true\n")
        await model.settled()
        #expect(model.step == .review)
        #expect(model.record?.follows.map(\.handle) == ["bo@social.example"])
        #expect(!model.copiesProfile)
        #expect(around.signInPages.isEmpty)
    }

    @Test("without a yes to the follows, the move finishes and nobody is followed")
    func followsOnlyOnYes() async {
        let model = await connected()
        model.followsAgain = false
        model.copiesProfile = false
        world.state.movedTo = MastodonMoveWorld.siteActor
        model.confirm()
        await model.settled()
        #expect(model.step == .finished)
        #expect(world.follows.isEmpty)
        #expect(commits.paths == [[".site-config", "anglesite.json"]])
    }

    @Test("an unknown handle, and a site that was never published, are told apart")
    func startFailures() async throws {
        let model = await connected("@nobody@mastodon.example")
        guard case .accountNotFound("@nobody@mastodon.example", _) = model.failure else {
            Issue.record("unexpected failure: \(String(describing: model.failure))")
            return
        }
        try "".write(to: siteConfig, atomically: true, encoding: .utf8)
        let unpublished = openSite()
        unpublished.open()
        #expect(unpublished.failure == .siteNotPublished)
    }

    @Test("a site on a host that can't run a Fediverse account says so, and asks the old server nothing")
    func hostNotSupported() async throws {
        #expect(DomainConfigStore(sourceDirectory: site.sourceDirectory).updateIfReadable {
            $0.deployTarget = GitHubPagesDeployTarget.id
        } == .saved)
        let model = await connected()
        #expect(model.step == .start)
        #expect(model.failure == .hostNotSupported)
        #expect(world.requests.isEmpty)
    }

    @Test("starting over forgets the move, but not once the account has moved")
    func startOver() async {
        let model = await ready()
        model.startOver()
        #expect(model.step == .start)
        #expect(!FileManager.default.fileExists(atPath: recordFile.path))

        let moved = await connected()
        world.state.movedTo = MastodonMoveWorld.siteActor
        moved.confirm()
        await moved.settled()
        #expect(moved.step == .following)
        #expect(!moved.canStartOver)
        moved.startOver()
        #expect(moved.step == .following)
        #expect(FileManager.default.fileExists(atPath: recordFile.path))
    }

    @Test("an account that moved is followed at its new address, and counted one time (#2694)")
    func followsMovedAccount() async {
        let (old, new) = ("https://social.example/users/bo", "https://new.example/users/bo")
        world.state.following[1].append(("bo@new.example", new))
        world.state.moves = [old: ("bo@new.example", new)]
        let model = await connected()
        #expect(model.record?.follows.count == 3)
        world.state.movedTo = MastodonMoveWorld.siteActor
        model.confirm()
        await model.settled()
        #expect(world.follows == [new, "https://mastodon.example/users/cy", "https://other.example/u/di"])
    }

    @Test("follows that stopped go on from the same place when the owner asks")
    func followAgainNow() async {
        world.state.followStatus = ["https://mastodon.example/users/cy": 429]
        let model = await connected()
        world.state.movedTo = MastodonMoveWorld.siteActor
        model.confirm()
        await model.settled()
        #expect(model.step == .following)
        guard case .followsStopped = model.failure else {
            Issue.record("unexpected failure: \(String(describing: model.failure))")
            return
        }
        #expect(model.canFollowAgain)
        world.state.followStatus = [:]
        model.followAgainNow()
        await model.settled()
        #expect(model.failure == nil)
        // One more request for the account that the site refused, and none for the first.
        #expect(world.follows.filter { $0 == "https://social.example/users/bo" }.count == 1)
        #expect(model.record?.follows.allSatisfy { $0.state == .sent } == true)
    }

    @Test("trying a finished move again survives a quit")
    func followAgainAfterFinish() async {
        world.state.followStatus = ["https://mastodon.example/users/cy": 422]
        let model = await connected()
        world.state.movedTo = MastodonMoveWorld.siteActor
        world.state.siteFollowing = ["https://social.example/users/bo", "https://other.example/u/di"]
        model.confirm()
        await model.settled()
        #expect(model.step == .finished)
        #expect(model.canFollowAgain)

        world.state.followStatus = [:]
        model.followAgainNow()
        await model.settled()
        #expect(model.step == .following)
        clock.advance(by: MastodonRefollow.patience)
        let later = openSite()
        await later.settled()
        #expect(later.step == .finished)
        // Refused, sent, and sent one more time after a day.
        #expect(world.follows == Array(repeating: "https://mastodon.example/users/cy", count: 3))
    }

    // MARK: - The old server (#2696)

    @Test("the old server gets an end date only when the second round of follows is complete")
    func oldServerDate() async throws {
        let model = await connected()
        world.state.movedTo = MastodonMoveWorld.siteActor
        model.confirm()
        await model.settled()
        #expect(model.step == .following)
        #expect(model.oldServer == .needed)
        #expect(model.oldAccountLinks == nil)
        let movedAt = clock.now

        clock.advance(by: MastodonRefollow.patience)
        let later = openSite()
        await later.settled()
        #expect(later.step == .finished)
        // Long enough for the last delivery, and then the start of the next day.
        let end = movedAt.addingTimeInterval(MastodonMoveModel.deliveryTime)
        guard case .neededUntil(let day) = later.oldServer else {
            Issue.record("unexpected: \(later.oldServer)")
            return
        }
        #expect(day > end && day <= end.addingTimeInterval(24 * 60 * 60))
        #expect(Self.calendar.startOfDay(for: day) == day)

        clock.advance(by: day.timeIntervalSince(clock.now))
        #expect(later.oldServer == .notNeeded(since: day))

        #expect(try MastodonMoveRecord.store(in: site.configDirectory).load()?.movedAt == movedAt)
    }

    @Test("the time for deliveries covers every one of Mastodon's tries")
    func deliveryTime() {
        // `delivery_worker.rb`: up to 1.5 × n⁴ + 15 seconds. Sidekiq adds up to 10 × (n + 1).
        var longest: TimeInterval = 0
        for count in 0..<16 {
            let power = Double(count * count * count * count)
            longest += 1.5 * power + 15 + Double(10 * (count + 1))
        }
        #expect(MastodonMoveModel.deliveryTime >= longest)
    }

    @Test("a move from before there was a date gets one from its first follow")
    func addsMissingDate() async throws {
        let store = MastodonMoveRecord.store(in: site.configDirectory)
        let sentAt = clock.now
        var record = MastodonMoveRecord(
            stage: .finished, oldHandle: "@amy@mastodon.example", oldActor: MastodonMoveWorld.oldActor, username: "amy",
            follows: [
                MastodonFollow(handle: "bo@social.example", actor: nil, state: .sentAgain, sentAt: sentAt + 9),
                MastodonFollow(handle: "di@other.example", actor: nil, state: .accepted, sentAt: sentAt),
            ])
        try store.save(record)
        clock.advance(by: 90 * 24 * 60 * 60)
        guard case .notNeeded = openSite().oldServer else {
            Issue.record("the date must come from the follow")
            return
        }
        #expect(try store.load()?.movedAt == sentAt)

        record.follows = []
        try store.save(record)
        guard case .neededUntil = openSite().oldServer else {
            Issue.record("with no follow to go by, the wait starts now")
            return
        }
    }

    @Test("a finished move lists the places that still name the old account, and changes none")
    func listsOldAccountLinks() async throws {
        let model = await connected()
        world.state.movedTo = MastodonMoveWorld.siteActor
        model.followsAgain = false
        let about = site.sourceDirectory.appendingPathComponent("src/pages/about.md")
        try FileManager.default.createDirectory(
            at: about.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = "Follow me at https://mastodon.example/@amy.\n"
        try text.write(to: about, atomically: true, encoding: .utf8)
        model.confirm()
        await model.settled()
        #expect(model.step == .finished)
        #expect(model.oldAccountLinks == [.page(address: "/about")])
        #expect(!model.articlesAreInEmDash)
        #expect(try String(contentsOf: about, encoding: .utf8) == text)

        try "Moved.\n".write(to: about, atomically: true, encoding: .utf8)
        model.open()
        await model.settled()
        #expect(model.oldAccountLinks == [])
    }

    @Test("an account that has moved can't sign in, so the owner is sent to the exported file")
    func movedAccountUsesFile() async {
        world.state.webfinger = ["acct:bo@social.example": "https://social.example/users/bo"]
        world.state.movedTo = MastodonMoveWorld.siteActor
        let model = await connected()
        #expect(model.failure == .signInNotOffered(server: "mastodon.example"))
        model.useExportedFile("Account address\nbo@social.example\n")
        await model.settled()
        model.confirm()
        await model.settled()
        #expect(model.step == .following)
    }

    @Test("where the old server doesn't show the move, the owner says that it is done")
    func ownerConfirmsMove() async {
        world.state.allowsLookup = false
        world.state.allowsActorFetch = false
        let model = await ready()
        #expect(model.failure == nil)
        #expect(model.needsWordOfMove)
        model.openMovePage()
        await model.settled()
        #expect(around.openedPages.count == 1)
        #expect(world.follows.isEmpty)
        model.accountHasMoved()
        await model.settled()
        #expect(model.step == .following)
        #expect(world.follows.count == 3)
    }

    @Test("handles in the forms that owners type", arguments: [
        ("@amy@mastodon.example", "@amy@mastodon.example"),
        (" amy@mastodon.example\n", "amy@mastodon.example"),
        ("https://mastodon.example/@amy", "@amy@mastodon.example"),
        ("mastodon.example/@amy", "@amy@mastodon.example"),
        ("https://mastodon.example/@amy/123", "https://mastodon.example/@amy/123"),
    ])
    func normalizedHandle(typed: String, handle: String) {
        #expect(MastodonMoveModel.normalizedHandle(typed) == handle)
    }
}
