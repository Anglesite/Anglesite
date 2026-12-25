import Foundation

/// One account that the owner's old account follows, and how far the site is in following it too
/// (#2671).
public struct MastodonFollow: Codable, Sendable, Equatable, Identifiable {
    /// Where the site is with one account.
    public enum State: String, Codable, Sendable {
        /// Not sent yet.
        case waiting
        /// Sent one time. Also the state of a follow whose answer never came back, because it may
        /// have arrived.
        case sent
        /// Sent a second time, a day later. There is no third.
        case sentAgain
        /// The other side accepted, or the site already followed the account.
        case accepted
        /// The account couldn't be found.
        case notFound
    }

    /// `name@host`, as the old server writes it.
    public let handle: String
    /// The actor IRI. `nil` for an account from an exported file, until its handle is looked up.
    public internal(set) var actor: String?
    public internal(set) var state: State
    /// When the last follow was sent.
    public internal(set) var sentAt: Date?
    /// How many times in a row the account's address couldn't be asked for.
    var failedLookups: Int?

    /// The handle, which is unique in one server's list.
    public var id: String { handle }

    init(handle: String, actor: String?, state: State = .waiting, sentAt: Date? = nil) {
        self.handle = handle
        self.actor = actor
        self.state = state
        self.sentAt = sentAt
    }
}

/// The parts of the old profile that the owner can copy to the site (#2671), kept until they are
/// copied.
public struct MastodonProfile: Codable, Sendable, Equatable {
    public let bio: String?
    public let links: [DomainConfig.Fediverse.Link]
    public let picture: URL?
    public let banner: URL?

    /// Whether there is nothing to copy.
    public var isEmpty: Bool { bio == nil && links.isEmpty && picture == nil && banner == nil }

    init(bio: String?, links: [DomainConfig.Fediverse.Link], picture: URL?, banner: URL?) {
        self.bio = bio
        self.links = links
        self.picture = picture
        self.banner = banner
    }

    /// Reads the owner's own text where the server sends it (`source`). The rendered text next to
    /// it is HTML.
    init(_ account: MastodonAccount) {
        let note = account.source?.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        bio = note.isEmpty ? nil : note
        links = (account.source?.fields ?? []).compactMap { field in
            let name = field.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = field.value.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty || value.isEmpty ? nil : .init(name: name, value: value)
        }
        picture = Self.image(account.avatarStatic)
        banner = Self.image(account.headerStatic)
    }

    /// An image the owner chose, or `nil` for Mastodon's placeholder (`…/missing.png`).
    private static func image(_ address: String?) -> URL? {
        guard let address, let url = URL(string: address), url.scheme?.lowercased() == "https",
              url.lastPathComponent != "missing.png"
        else { return nil }
        return url
    }
}

/// Where one move from Mastodon stands (#2671): `Config/mastodon-move.json`, app-owned and never in
/// git.
///
/// It is written before each step that another server can see, so that a quit at any moment loses
/// nothing and repeats nothing. It never holds a password or a sign-in.
public struct MastodonMoveRecord: Codable, Sendable, Equatable {
    /// The steps that outlive the app.
    public enum Stage: String, Codable, Sendable {
        /// The old account is read. The owner hasn't confirmed anything yet.
        case review
        /// The site is ready. The owner can press the move button on the old server.
        case ready
        /// The old account has moved, and the site follows the same accounts again.
        case following
        /// Nothing is left to send.
        case finished
    }

    static let filename = "mastodon-move.json"

    public internal(set) var stage: Stage
    /// `@name@host`, as the owner knows the old account.
    public let oldHandle: String
    /// The old account's actor IRI, exactly as its server writes it.
    public let oldActor: String
    /// The old account's name on its own server.
    let username: String
    public internal(set) var profile: MastodonProfile?
    /// The owner's two choices at the review step. Until ``stage`` is past ``Stage/review`` they are
    /// what the step shows, and nobody has said yes to them.
    public internal(set) var copiesProfile: Bool
    public internal(set) var followsAgain: Bool
    public internal(set) var follows: [MastodonFollow]
    /// When the app saw that the account had moved, which can be later than the move. `nil` before
    /// that, and in a record from before #2696.
    var movedAt: Date?
    /// The site's followers just before the move, to count the ones it brought.
    var followersBefore: Int?
    /// The app couldn't end its sign-in on the old server, so the owner should.
    public internal(set) var signOutFailed: Bool

    init(
        stage: Stage = .review, oldHandle: String, oldActor: String, username: String,
        profile: MastodonProfile? = nil, follows: [MastodonFollow] = [],
        followersBefore: Int? = nil, signOutFailed: Bool = false
    ) {
        self.stage = stage
        self.oldHandle = oldHandle
        self.oldActor = oldActor
        self.username = username
        self.profile = profile
        copiesProfile = profile != nil
        followsAgain = !follows.isEmpty
        self.follows = follows
        self.followersBefore = followersBefore
        self.signOutFailed = signOutFailed
    }

    /// The follows that nobody has accepted, for the short list at the end.
    public var unanswered: [MastodonFollow] {
        follows.filter { $0.state != .accepted }
    }

    /// Whether the move still needs the old server on `date`: see ``MastodonMoveModel/oldServer``.
    func oldServer(at date: Date, calendar: Calendar) -> MastodonMoveModel.OldServer {
        guard stage == .finished, let movedAt else { return .needed }
        let end = movedAt.addingTimeInterval(MastodonMoveModel.deliveryTime)
        guard let day = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)) else { return .needed }
        return date < day ? .neededUntil(day) : .notNeeded(since: day)
    }

    static func store(in configDirectory: URL) -> CodableFileStore<MastodonMoveRecord> {
        .json(fileURL: configDirectory.appendingPathComponent(filename))
    }

    /// The accounts to follow again: `accounts` without repeats and without the owner's own.
    ///
    /// - Parameters:
    ///   - accounts: The old account's list. An `acct` with no host is on `server`. The same account
    ///     can be there two times, when the owner follows the old and the new address of someone who
    ///     moved.
    ///   - server: The host that handles on the old server end with.
    ///   - ownActors: The site's actor and every old account of the owner's.
    ///   - siteHost: The site's own host. Any account there is the owner's.
    static func follows(
        from accounts: [(acct: String, actor: String?)], server: String, ownActors: Set<String>, siteHost: String?
    ) -> [MastodonFollow] {
        var seen: Set<String> = []
        return accounts.compactMap { account in
            let handle = account.acct.contains("@") ? account.acct : "\(account.acct)@\(server)"
            guard seen.insert(handle.lowercased()).inserted else { return nil }
            if let actor = account.actor {
                guard !ownActors.contains(actor), seen.insert(actor).inserted else { return nil }
            }
            let host = account.actor.flatMap { URL(string: $0)?.host } ?? String(handle.split(separator: "@").last ?? "")
            if let siteHost, host.caseInsensitiveCompare(siteHost) == .orderedSame { return nil }
            return MastodonFollow(handle: handle, actor: account.actor)
        }
    }
}

/// Reads the list of accounts from the "Follows" file that Mastodon exports (#2671), for a server
/// that doesn't let an app sign in.
enum MastodonFollowsFile {
    /// The handles in the file's first column, in order.
    ///
    /// Only that column is read, and a handle can't hold a comma or a quote, so this needs no full
    /// CSV parser. Empty for a file of some other kind.
    static func handles(in contents: String) -> [String] {
        contents.replacingOccurrences(of: "\u{FEFF}", with: "")
            .split(whereSeparator: \.isNewline)
            .compactMap { line -> String? in
                let first = line.split(separator: ",", omittingEmptySubsequences: false).first ?? ""
                var handle = first.trimmingCharacters(in: CharacterSet(charactersIn: "\" \t"))
                if handle.hasPrefix("@") { handle.removeFirst() }
                return handle.wholeMatch(of: #/[^@\s\/]+@[^@\s\/]+\.[^@\s\/]+/#) == nil ? nil : handle
            }
    }
}
