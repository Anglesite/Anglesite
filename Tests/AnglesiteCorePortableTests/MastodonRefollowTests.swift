import Foundation
import Testing
@testable import AnglesiteCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite("Mastodon move checks (#2671)")
struct MastodonMoveCheckerTests {
    private let world = MastodonMoveWorld()

    private var checker: MastodonMoveChecker {
        MastodonMoveChecker(
            siteHandle: MastodonMoveWorld.siteHandle, siteActor: URL(string: MastodonMoveWorld.siteActor)!,
            oldActor: MastodonMoveWorld.oldActor, username: "amy", publishToken: MastodonMoveWorld.publishToken,
            client: MastodonAccountClient(
                server: URL(string: "https://mastodon.example")!, transport: world.transport),
            transport: world.transport)
    }

    @Test("passes only when the live site lists the old account exactly")
    func passes() async {
        world.state.alsoKnownAs = ["https://mastodon.example/users/Amy"]
        #expect(await checker.problem() == .oldAccountNotListed)
        world.state.alsoKnownAs = [MastodonMoveWorld.oldActor]
        #expect(await checker.problem() == nil)
        #expect(world.follows.isEmpty)
    }

    @Test("names the first thing that is wrong")
    func namesProblems() async {
        world.state.alsoKnownAs = [MastodonMoveWorld.oldActor]
        world.state.acceptsPublishToken = false
        #expect(await checker.problem() == .keyRefused)

        world.state.acceptsPublishToken = true
        world.state.movedTo = "https://elsewhere.example/users/amy"
        #expect(await checker.problem() == .movedElsewhere("https://elsewhere.example/users/amy"))

        world.state.siteAnswers = false
        #expect(await checker.problem() == .handleNotFound)
    }

    @Test("sees the move in the account lookup, and in the actor when the lookup needs a sign-in")
    func moveState() async throws {
        #expect(try await checker.moveState() == .notMoved)
        world.state.movedTo = MastodonMoveWorld.siteActor
        #expect(try await checker.moveState() == .movedHere)

        world.state.allowsLookup = false
        #expect(try await checker.moveState() == .movedHere)
        world.state.movedTo = nil
        #expect(try await checker.moveState() == .notMoved)

        // Nothing here can say where the account is, which is no reason to keep the owner from moving.
        world.state.allowsActorFetch = false
        await #expect(throws: MastodonMoveChecker.PrivateServer.self) { try await checker.moveState() }
        world.state.alsoKnownAs = [MastodonMoveWorld.oldActor]
        #expect(await checker.problem() == nil)
    }
}

@Suite("Following again after a move from Mastodon (#2671)")
struct MastodonRefollowTests {
    /// The list as it is on disk.
    private actor Saved {
        var follows: [MastodonFollow]
        var saves = 0
        init(_ follows: [MastodonFollow]) { self.follows = follows }
        func save(_ follows: [MastodonFollow]) { self.follows = follows; saves += 1 }
    }
    private struct Quit: Error {}
    /// When the app quits: just before or just after a save (one at the start, one with each
    /// follow), or in the pause after a follow.
    enum Moment: Sendable, Equatable {
        case beforeSave(Int), afterSave(Int), inPause(Int)

        static let all: [Moment] = (1...4).flatMap { [.beforeSave($0), .afterSave($0)] } + (1...3).map { .inPause($0) }
    }

    private let world = MastodonMoveWorld()
    private let clock = MastodonMoveClock()
    private static let bo = "https://social.example/users/bo"
    private static let cy = "https://mastodon.example/users/cy"
    private static let di = "https://other.example/u/di"

    private var list: [MastodonFollow] {
        [MastodonFollow(handle: "bo@social.example", actor: Self.bo),
         MastodonFollow(handle: "cy@mastodon.example", actor: Self.cy),
         MastodonFollow(handle: "di@other.example", actor: Self.di)]
    }

    private func refollow(
        alreadyAsked: Set<String> = [], sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in }
    ) -> MastodonRefollow {
        MastodonRefollow(
            siteActor: URL(string: MastodonMoveWorld.siteActor)!, publishToken: MastodonMoveWorld.publishToken,
            ownActors: [MastodonMoveWorld.oldActor, MastodonMoveWorld.siteActor], alreadyAsked: alreadyAsked,
            oldServer: MastodonAccountClient(
                server: URL(string: "https://mastodon.example")!, transport: world.transport),
            transport: world.transport, sleep: sleep, now: { clock.now })
    }

    @Test("follows each account one time, and leaves out the ones the site already follows")
    func followsEachOnce() async throws {
        world.state.siteFollowing = [Self.cy]
        let saved = Saved(list)
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(world.follows == [Self.bo, Self.di])
        #expect(await saved.follows.map(\.state) == [.sent, .accepted, .sent])

        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(world.follows == [Self.bo, Self.di])
    }

    @Test("an account the site already asked some other way isn't asked again")
    func leavesOutAlreadyAsked() async throws {
        let saved = Saved(list)
        try await refollow(alreadyAsked: [Self.bo]).run(saved.follows) { await saved.save($0) }
        #expect(world.follows == [Self.cy, Self.di])
    }

    @Test("a quit at any moment loses no account and sends no follow twice", arguments: Moment.all)
    func survivesQuit(at moment: Moment) async throws {
        let saved = Saved(list)
        await #expect(throws: Quit.self) {
            try await refollow(sleep: { _ in if moment == .inPause(await saved.saves - 1) { throw Quit() } })
                .run(saved.follows) { follows in
                    if moment == .beforeSave(await saved.saves + 1) { throw Quit() }
                    await saved.save(follows)
                    if moment == .afterSave(await saved.saves) { throw Quit() }
                }
        }
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(Set(world.follows).count == world.follows.count)
        #expect(await saved.follows.allSatisfy { $0.state == .sent })

        // What the quit kept from being sent goes out in the second round.
        clock.advance(by: MastodonRefollow.patience)
        world.state.siteFollowing = world.follows
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(Set(world.follows) == [Self.bo, Self.cy, Self.di])
        #expect(world.follows.count == 3)
    }

    @Test("a follow that nobody accepted goes out one more time after a day, and never a third time")
    func secondRound() async throws {
        let saved = Saved(list)
        try await refollow().run(saved.follows) { await saved.save($0) }
        world.state.siteFollowing = [Self.bo, Self.di]

        clock.advance(by: MastodonRefollow.patience - 1)
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(world.follows.count == 3)

        clock.advance(by: 1)
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(world.follows == [Self.bo, Self.cy, Self.di, Self.cy])
        #expect(await saved.follows.map(\.state) == [.accepted, .sentAgain, .accepted])

        clock.advance(by: MastodonRefollow.patience * 10)
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(world.follows.count == 4)
    }

    @Test("the follows stay out of the site's public list of posts")
    func followsAreUnlisted() async throws {
        let saved = Saved(list)
        try await refollow().run(saved.follows) { await saved.save($0) }
        let bodies = try world.requests(to: "/users/site/outbox").map {
            try #require(try JSONSerialization.jsonObject(with: $0.httpBody ?? Data()) as? [String: Any])
        }
        #expect(bodies.compactMap { $0["bto"] as? [String] } == [[Self.bo], [Self.cy], [Self.di]])
    }

    @Test("a follow with no clear answer may have arrived, so it counts as sent; a refused one waits")
    func failures() async throws {
        let saved = Saved(list)
        world.state.followStatus = [Self.cy: 0]
        await #expect(throws: MastodonRefollow.Stop.self) {
            try await refollow().run(saved.follows) { await saved.save($0) }
        }
        #expect(await saved.follows.map(\.state) == [.sent, .sent, .waiting])

        world.state.followStatus = [Self.di: 429]
        await #expect(throws: MastodonRefollow.Stop.self) {
            try await refollow().run(saved.follows) { await saved.save($0) }
        }
        #expect(await saved.follows.map(\.state) == [.sent, .sent, .waiting])

        world.state.acceptsPublishToken = false
        await #expect(throws: MastodonRefollow.Stop.keyRefused) {
            try await refollow().run(saved.follows) { await saved.save($0) }
        }
        #expect(await saved.follows.map(\.state) == [.sent, .sent, .waiting])

        world.state.acceptsPublishToken = true
        world.state.followStatus = [Self.di: 502]
        await #expect(throws: MastodonRefollow.Stop.self) {
            try await refollow().run(saved.follows) { await saved.save($0) }
        }
        #expect(await saved.follows.map(\.state) == [.sent, .sent, .sent])
    }

    @Test("one account that the site refuses doesn't stop the ones after it")
    func refusedAccountIsSkipped() async throws {
        let saved = Saved(list)
        world.state.followStatus = [Self.bo: 422]
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(await saved.follows.map(\.state) == [.notFound, .sent, .sent])
    }

    @Test("with no connection, nothing is marked as sent")
    func offline() async throws {
        world.state.siteAnswers = false
        let saved = Saved(list)
        await #expect(throws: MastodonRefollow.Stop.self) {
            try await refollow().run(saved.follows) { await saved.save($0) }
        }
        #expect(await saved.saves == 0)
        #expect(world.follows.isEmpty)
    }

    @Test("accounts that couldn't be looked up in a dropped connection wait for the next run")
    func droppedConnectionDuringLookups() async throws {
        world.state.webfinger = ["acct:bo@social.example": Self.bo, "acct:di@other.example": Self.di]
        world.state.lookupsBeforeDrop = 1
        let saved = Saved(["bo@social.example", "di@other.example", "gone@closed.example"].map {
            MastodonFollow(handle: $0, actor: nil)
        })
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(world.follows == [Self.bo])
        #expect(await saved.follows.map(\.state) == [.sent, .waiting, .waiting])

        world.state.lookupsBeforeDrop = nil
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(world.follows == [Self.bo, Self.di])
        #expect(await saved.follows.map(\.state) == [.sent, .sent, .notFound])
    }

    @Test("a server that never answers doesn't hold the move open for ever")
    func deadServerEnds() async throws {
        world.state.lookupsBeforeDrop = 0
        let saved = Saved([MastodonFollow(handle: "ed@dead.example", actor: nil)])
        for _ in 1..<MastodonRefollow.maximumLookups {
            try await refollow().run(saved.follows) { await saved.save($0) }
        }
        #expect(await saved.follows.map(\.state) == [.waiting])
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(await saved.follows.map(\.state) == [.notFound])
    }

    @Test("a list from a file is looked up one account at a time, and own accounts are left out")
    func looksUpHandles() async throws {
        world.state.webfinger = [
            "acct:bo@social.example": Self.bo,
            "acct:me@other.example": MastodonMoveWorld.oldActor,
        ]
        let saved = Saved([
            MastodonFollow(handle: "bo@social.example", actor: nil),
            MastodonFollow(handle: "me@other.example", actor: nil),
            MastodonFollow(handle: "gone@closed.example", actor: nil),
        ])
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(world.follows == [Self.bo])
        #expect(await saved.follows.map(\.state) == [.sent, .accepted, .notFound])
        #expect(await saved.follows.first?.actor == Self.bo)
    }

    // MARK: - Accounts that moved (#2694)

    private static let newBo = "https://new.example/users/bo"

    @Test("an account from a file that moved is followed at its new address")
    func followsMovedAccountFromFile() async throws {
        world.state.webfinger = ["acct:bo@social.example": Self.bo]
        world.state.moves = [Self.bo: ("bo@new.example", Self.newBo)]
        let saved = Saved([MastodonFollow(handle: "bo@social.example", actor: nil)])
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(world.follows == [Self.newBo])
        #expect(await saved.follows.map(\.actor) == [Self.newBo])
    }

    @Test("a new address that doesn't list the old one isn't followed")
    func refusesUnprovenMove() async throws {
        world.state.webfinger = ["acct:bo@social.example": Self.bo]
        world.state.moves = [Self.bo: ("victim@new.example", Self.newBo)]
        world.state.listsOldAddress = false
        let saved = Saved([MastodonFollow(handle: "bo@social.example", actor: nil)])
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(world.follows == [Self.bo])
    }

    @Test("the old and the new address in one file are one follow", arguments: [true, false])
    func followsOldAndNewAddressOnce(oldComesFirst: Bool) async throws {
        world.state.webfinger = ["acct:bo@social.example": Self.bo, "acct:bo@new.example": Self.newBo]
        world.state.moves = [Self.bo: ("bo@new.example", Self.newBo)]
        let handles = ["bo@social.example", "bo@new.example"]
        let saved = Saved((oldComesFirst ? handles : handles.reversed()).map { MastodonFollow(handle: $0, actor: nil) })
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(world.follows == [Self.newBo])
        #expect(await saved.follows.map(\.state) == [.sent])
    }

    @Test("an account that moved after the first round is asked at its new address in the second")
    func secondRoundTakesNewAddress() async throws {
        let saved = Saved([MastodonFollow(handle: "bo@social.example", actor: Self.bo)])
        try await refollow().run(saved.follows) { await saved.save($0) }
        world.state.moves = [Self.bo: ("bo@new.example", Self.newBo)]
        clock.advance(by: MastodonRefollow.patience)
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(world.follows == [Self.bo, Self.newBo])
        #expect(await saved.follows.map(\.state) == [.sentAgain])
    }

    @Test("a new address that the site's Worker already followed isn't asked a second time")
    func leavesWorkersFollowAlone() async throws {
        let saved = Saved([MastodonFollow(handle: "bo@social.example", actor: Self.bo)])
        try await refollow().run(saved.follows) { await saved.save($0) }
        world.state.moves = [Self.bo: ("bo@new.example", Self.newBo)]
        world.state.siteFollowing = [Self.newBo]
        clock.advance(by: MastodonRefollow.patience)
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(world.follows == [Self.bo])
        #expect(await saved.follows.map(\.state) == [.accepted])
    }

    @Test("a server that is gone: the old server's record gives the new address", arguments: [true, false])
    func followsMovedAccountOfDeadServer(recordsHaveActors: Bool) async throws {
        world.state.records = ["bo@social.example": Self.bo]
        world.state.recordsHaveActors = recordsHaveActors
        world.state.moves = [Self.bo: ("bo@new.example", Self.newBo)]
        world.state.webfinger = ["acct:bo@new.example": Self.newBo]
        world.state.unreadable = [Self.bo]
        let saved = Saved([MastodonFollow(handle: "bo@social.example", actor: nil)])
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(world.follows == [Self.newBo])
    }

    @Test("a server that answers only signed requests: the Worker's follow of the new address counts")
    func countsWorkersFollowOfUnreadableAccount() async throws {
        world.state.records = ["bo@social.example": Self.bo]
        world.state.unreadable = [Self.bo]
        let saved = Saved([MastodonFollow(handle: "bo@social.example", actor: Self.bo)])
        try await refollow().run(saved.follows) { await saved.save($0) }
        world.state.moves = [Self.bo: ("bo@new.example", Self.newBo)]
        world.state.siteFollowing = [Self.newBo]
        clock.advance(by: MastodonRefollow.patience)
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(world.follows == [Self.bo])
        #expect(await saved.follows.map(\.state) == [.accepted])
    }

    @Test("an account that can't be read, and that didn't move, keeps its address")
    func keepsUnreadableAddress() async throws {
        world.state.webfinger = ["acct:bo@social.example": Self.bo]
        world.state.records = ["bo@social.example": Self.bo]
        world.state.unreadable = [Self.bo]
        let saved = Saved([MastodonFollow(handle: "bo@social.example", actor: nil)])
        try await refollow().run(saved.follows) { await saved.save($0) }
        #expect(world.follows == [Self.bo])
    }
}
