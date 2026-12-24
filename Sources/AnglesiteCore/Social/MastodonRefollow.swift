import Foundation

/// Follows the old account's accounts again from the site (#2671). A move brings followers, but not
/// the accounts that the owner follows.
///
/// Each follow can notify a person, so sending one twice is worse than sending it late. The list is
/// saved with the follow marked as sent *before* it is sent. A quit in between leaves a follow that
/// may not have arrived, and the second round a day later covers it.
struct MastodonRefollow: Sendable {
    /// Why a run stopped before the end of the list. What was not sent is still waiting.
    enum Stop: Error, Equatable, Sendable {
        /// The live site refuses the app's key.
        case keyRefused
        case siteUnreachable(String)
    }

    /// The time between two follows, so that the site's Worker isn't flooded with deliveries.
    static let pause: Duration = .seconds(1)
    /// How long an account has to accept before the follow is sent a second time.
    static let patience: TimeInterval = 24 * 60 * 60
    /// The runs in which an account's server may fail to answer before the account counts as not
    /// found. Without an end, one dead server would hold the move open for ever.
    static let maximumLookups = 20

    let siteActor: URL
    let publishToken: String
    /// The site's actor and the owner's old accounts, none of which the site should follow.
    let ownActors: Set<String>
    /// Accounts the site asked to follow by some other way, such as a joined community.
    let alreadyAsked: Set<String>
    let oldServer: MastodonAccountClient
    let transport: MastodonAccountClient.Transport
    let sleep: @Sendable (Duration) async throws -> Void
    let now: @Sendable () -> Date

    /// Sends every follow that is due, and marks the ones that were accepted.
    ///
    /// - Parameters:
    ///   - follows: The list as last saved.
    ///   - save: Stores the list. If it fails, the run stops before the follow is sent.
    func run(_ follows: [MastodonFollow], save: @Sendable ([MastodonFollow]) async throws -> Void) async throws {
        var follows = follows
        // Also the check that the site answers at all: without it, a run with no network would mark
        // a follow as sent before finding out.
        let accepted: Set<String>
        do {
            accepted = try await ActivityPubFollowersClient.following(actorURL: siteActor, transport: transport)
                .allMembers()
        } catch {
            try Task.checkCancellation()
            throw Stop.siteUnreachable("\(error)")
        }
        let known = accepted.union(alreadyAsked)
        for index in follows.indices where follows[index].actor.map(known.contains) == true {
            follows[index].state = .accepted
        }
        try await save(follows)

        let membership = CommunityMembershipClient(
            ownActorURL: siteActor, publishToken: publishToken, transport: transport)
        for handle in follows.filter(isDue).map(\.handle) {
            guard let index = follows.firstIndex(where: { $0.handle == handle }) else { continue }
            try Task.checkCancellation()
            let target: URL
            switch await lookUp(follows[index]) {
            case .found(let actor):
                // The old server's list already has the new address of an account that moved. A file
                // doesn't, and an account that hasn't accepted in a day may have moved since.
                let mayHaveMoved = follows[index].actor == nil || follows[index].state == .sent
                target = mayHaveMoved ? await newAddress(of: actor, handle: handle) ?? actor : actor
                try Task.checkCancellation()
            case .notFound:
                follows[index].state = .notFound
                try await save(follows)
                continue
            case .noAnswer:
                try Task.checkCancellation()
                let failed = (follows[index].failedLookups ?? 0) + 1
                follows[index].failedLookups = failed
                if failed >= Self.maximumLookups { follows[index].state = .notFound }
                try await save(follows)
                continue
            }
            // The owner followed the old and the new address. One follow is enough.
            guard !follows.contains(where: { $0.handle != handle && $0.actor == target.absoluteString }) else {
                follows.remove(at: index)
                try await save(follows)
                continue
            }
            follows[index].failedLookups = nil
            follows[index].actor = target.absoluteString
            // An account from a file has no address until now, so it wasn't checked above.
            guard !known.contains(target.absoluteString), !ownActors.contains(target.absoluteString) else {
                follows[index].state = .accepted
                try await save(follows)
                continue
            }

            let before = follows[index]
            follows[index].state = before.state == .sent ? .sentAgain : .sent
            follows[index].sentAt = now()
            try await save(follows)
            do {
                try await membership.follow(target: target, isListed: false)
            } catch CommunityMembershipError.requestFailed(let status, let body) {
                // The site refuses this one account. Stopping here would block all that come after it.
                if (400..<500).contains(status), ![401, 403, 404, 408, 429].contains(status) {
                    follows[index].state = .notFound
                    follows[index].sentAt = before.sentAt
                    try await save(follows)
                    continue
                }
                // Only a clear refusal puts it back. After no answer, or an error on the server, the
                // follow may have gone out, so it stays marked as sent.
                if (400..<500).contains(status) {
                    follows[index] = before
                    try await save(follows)
                }
                try Task.checkCancellation()
                throw [401, 403, 404].contains(status)
                    ? Stop.keyRefused : Stop.siteUnreachable("HTTP \(status): \(body)")
            }
            try await sleep(Self.pause)
        }
    }

    private func isDue(_ follow: MastodonFollow) -> Bool {
        switch follow.state {
        case .waiting: true
        case .sent: Self.isSecondRoundDue(follow, now: now())
        case .sentAgain, .accepted, .notFound: false
        }
    }

    static func isSecondRoundDue(_ follow: MastodonFollow, now: Date) -> Bool {
        now.timeIntervalSince(follow.sentAt ?? .distantPast) >= patience
    }

    private enum Lookup {
        case found(URL), notFound
        /// Nobody could be asked. The connection may be down.
        case noAnswer
    }

    /// The account's address: as the old server gave it, else from its own server, else from the
    /// old server's record of it.
    private func lookUp(_ follow: MastodonFollow) async -> Lookup {
        if let actor = follow.actor { return Self.usable(actor) }
        var isDefinite = true
        do {
            return Self.usable(try await CommunityActorResolver(transport: transport)
                .resolveActorID("@\(follow.handle)"))
        } catch {
            isDefinite = Self.isDefinite(error)
        }
        do {
            if let known = try await oldServerRecord(of: follow.handle) { return Self.usable(known.actor) }
        } catch {
            isDefinite = isDefinite && Self.isDefinite(error)
        }
        return isDefinite ? .notFound : .noAnswer
    }

    /// The new address of an account that moved, or `nil` when it didn't, or when that isn't certain.
    ///
    /// Anyone can write another person's address in `movedTo`. So the new account must list the old
    /// one, which is the check that Mastodon makes too. When a server is gone, or refuses a request
    /// that isn't signed, the old server's record says whether the account moved.
    private func newAddress(of actor: URL, handle: String) async -> URL? {
        do {
            let old = try await FediverseActorDocument.fetch(actor, transport: transport)
            guard let id = old.id, URL(string: id) == actor,
                  let movedTo = old.movedTo, case .found(let target) = Self.usable(movedTo)
            else { return nil }
            let new = try await FediverseActorDocument.fetch(target, transport: transport)
            return new.id == movedTo && new.alsoKnownAs.contains(id) ? target : nil
        } catch {
            guard let known = try? await oldServerRecord(of: handle), known.hasMoved,
                  case .found(let target) = Self.usable(known.actor)
            else { return nil }
            return target
        }
    }

    /// The account's address now, as the old server knows it. `nil` when it gives none.
    private func oldServerRecord(of handle: String) async throws -> (actor: String, hasMoved: Bool)? {
        let target = try await oldServer.followTarget(ofAccount: handle)
        if let actor = target.actor { return (actor, target.hasMoved) }
        // A server older than Mastodon 4.2 gives only the handle, which is news only after a move.
        guard target.hasMoved else { return nil }
        return (try await CommunityActorResolver(transport: transport).resolveActorID("@\(target.handle)"), true)
    }

    private static func usable(_ actor: String) -> Lookup {
        guard let url = URL(string: actor), url.scheme?.lowercased() == "https", url.host != nil else {
            return .notFound
        }
        return .found(url)
    }

    /// Whether `error` is an answer about the account, and not a failure to get one.
    private static func isDefinite(_ error: any Error) -> Bool {
        switch error {
        case CommunityActorResolverError.webfingerFailed(let status, _),
            CommunityActorResolverError.requestFailed(let status, _),
            MastodonAccountError.requestFailed(let status, _):
            (400..<500).contains(status) && status != 408 && status != 429
        default:
            true
        }
    }
}
