import Foundation

/// The public part of the archive that Mastodon makes of an account (Preferences ▸ Import and export
/// ▸ Request your archive), for a copy of the old posts on the owner's site (#2693).
///
/// The file also holds followers-only and direct posts, bookmarks, and who the owner likes. None of
/// that is ever a value here: ``init(files:)`` counts the posts it leaves out and drops them.
struct MastodonArchive: Sendable {
    /// Why a file isn't an archive that this reads.
    enum Failure: Error, Equatable {
        case notAnArchive
        /// The archive has no post that everyone could see.
        case noPublicPosts
    }

    /// The account, as its own server described it.
    struct Account: Sendable, Equatable {
        /// The name on the server, without `@`.
        let username: String
        /// The host of the posts' addresses.
        let host: String
        let displayName: String
        let picture: String?
    }

    struct Post: Sendable, Equatable {
        /// The number at the end of the post's address. Digits only, so it is safe as a file name.
        let id: String
        let published: Date
        let updated: Date?
        /// The path of the address that servers use, without the number:
        /// `/users/name/statuses/`.
        let serverPath: String
        let html: String
        let language: String?
        let warning: String?
        let isSensitive: Bool
        let inReplyTo: URL?
        let choices: [Choice]
        let media: [Media]
    }

    /// One answer of a poll.
    struct Choice: Sendable, Equatable {
        let text: String
        let votes: Int
    }

    struct Media: Sendable, Equatable {
        enum Kind: String, Sendable { case image, video, audio }
        let kind: Kind
        /// Its path in the archive, or `nil` when the archive doesn't hold it.
        let path: String?
        let description: String?
        let width: Int?
        let height: Int?
    }

    let account: Account
    /// Newest first.
    let posts: [Post]
    /// How many posts are left out because not everyone could see them.
    let privatePosts: Int
    /// How many public posts couldn't be read.
    let unreadablePosts: Int
    let files: ArchiveFiles

    init(files: ArchiveFiles) throws {
        guard let actor = try Self.json("actor.json", in: files), let outbox = try Self.json("outbox.json", in: files),
              let items = outbox["orderedItems"] as? [Any],
              let username = actor["preferredUsername"] as? String, username.wholeMatch(of: #/[A-Za-z0-9_][A-Za-z0-9_.-]*/#) != nil,
              let address = (actor["url"] as? String ?? actor["id"] as? String).flatMap(URL.init(string:)),
              let host = address.host?.lowercased(), host.wholeMatch(of: #/[a-z0-9-]+(\.[a-z0-9-]+)+/#) != nil
        else { throw Failure.notAnArchive }

        let name = DisplayString.safe(actor["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let picture = (actor["icon"] as? [String: Any])?["url"] as? String
        account = Account(
            username: username, host: host, displayName: name.isEmpty ? username : name,
            picture: picture.flatMap { Self.mediaPath($0, in: files) })
        self.files = files

        var posts: [String: Post] = [:]
        var privatePosts = 0, unreadablePosts = 0
        for case let item as [String: Any] in items {
            // A boost (`Announce`) is someone else's post.
            guard item["type"] as? String == "Create", let object = item["object"] as? [String: Any] else { continue }
            guard Self.isPublic(item, object) else {
                privatePosts += 1
                continue
            }
            if let post = Self.post(object, files: files) {
                posts[post.id] = post
            } else {
                unreadablePosts += 1
            }
        }
        guard !posts.isEmpty else { throw Failure.noPublicPosts }
        self.posts = posts.values.sorted { ($0.published, $0.id) > ($1.published, $1.id) }
        self.privatePosts = privatePosts
        self.unreadablePosts = unreadablePosts
    }

    private static func json(_ path: String, in files: ArchiveFiles) throws -> [String: Any]? {
        guard let data = try files.contents(of: path) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    // MARK: Who could see a post

    private static let everyone: Set<String> = ["https://www.w3.org/ns/activitystreams#Public", "as:Public", "Public"]

    /// Whether everyone could open the post at its address. Mastodon names everyone in `to` for a
    /// public post and in `cc` for one that it keeps out of its public timelines ("quiet public").
    /// A followers-only or direct post names everyone nowhere.
    ///
    /// The post and the activity around it both say who it is for. When they disagree, the narrower
    /// one counts, and a post that says nothing is private.
    private static func isPublic(_ activity: [String: Any], _ object: [String: Any]) -> Bool {
        let audiences = [activity, object].compactMap { item -> [String]? in
            guard item["to"] != nil || item["cc"] != nil else { return nil }
            return ["to", "cc"].flatMap { key -> [String] in
                (item[key] as? [Any])?.compactMap { $0 as? String } ?? (item[key] as? String).map { [$0] } ?? []
            }
        }
        return !audiences.isEmpty && audiences.allSatisfy { !everyone.isDisjoint(with: $0) }
    }

    // MARK: One post

    private static func post(_ object: [String: Any], files: ArchiveFiles) -> Post? {
        guard let identifier = (object["id"] as? String).flatMap(URL.init(string:)),
              let published = (object["published"] as? String).flatMap(ISO8601Timestamp.date(from:))
        else { return nil }
        let id = identifier.lastPathComponent
        guard id.wholeMatch(of: #/[0-9]{1,20}/#) != nil else { return nil }

        let contents = object["contentMap"] as? [String: String] ?? [:]
        let html = object["content"] as? String ?? contents.values.first ?? ""
        let language = contents.first { $0.value == html }?.key
        let warning = DisplayString.safe(object["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let choices = (object["oneOf"] ?? object["anyOf"]) as? [[String: Any]] ?? []
        return Post(
            id: id, published: published,
            updated: (object["updated"] as? String).flatMap(ISO8601Timestamp.date(from:)),
            serverPath: String(identifier.path.dropLast(id.count)),
            html: html,
            language: language.flatMap { $0.wholeMatch(of: #/[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*/#) == nil ? nil : $0 },
            warning: warning.isEmpty ? nil : warning,
            isSensitive: object["sensitive"] as? Bool ?? false,
            inReplyTo: (object["inReplyTo"] as? String).flatMap(webAddress),
            choices: choices.compactMap { choice in
                (choice["name"] as? String).map {
                    Choice(text: $0, votes: (choice["replies"] as? [String: Any])?["totalItems"] as? Int ?? 0)
                }
            },
            media: (object["attachment"] as? [[String: Any]] ?? []).compactMap { media($0, files: files) })
    }

    private static func media(_ attachment: [String: Any], files: ArchiveFiles) -> Media? {
        guard let type = attachment["mediaType"] as? String,
              let kind = Media.Kind(rawValue: String(type.prefix { $0 != "/" })) else { return nil }
        let description = (attachment["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Media(
            kind: kind, path: (attachment["url"] as? String).flatMap { mediaPath($0, in: files) },
            description: description.isEmpty ? nil : description,
            width: attachment["width"] as? Int, height: attachment["height"] as? Int)
    }

    /// The path in the archive for the address of a file. A server that keeps its files elsewhere
    /// can write a longer address than the archive's own path, which then is the end of it.
    private static func mediaPath(_ address: String, in files: ArchiveFiles) -> String? {
        let path = address.removingPercentEncoding ?? address
        var candidates = [String(path.drop { $0 == "/" })]
        for folder in ["media_attachments/", "accounts/"] {
            if let start = path.range(of: folder)?.lowerBound { candidates.append(String(path[start...])) }
        }
        return candidates.first { files.size(of: $0) != nil }
    }

    static func webAddress(_ text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.host?.isEmpty == false else { return nil }
        return url
    }
}
