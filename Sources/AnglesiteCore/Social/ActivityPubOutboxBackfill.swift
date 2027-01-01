import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Brings the outbox of a site's ActivityPub actor up to date with the site's content at deploy time
/// (#926) — reads `OutboxBackfillPlan`, skips anything already in `ActivityPubOutboxLedger`,
/// and POSTs the rest, oldest-`publishedAt`-first, to the outbox of the deployed site's
/// own actor. Followers get only the posts that are new (#2810); the others are only listed there.
/// Shaped like `WebSubPublishPing`: `Sendable`, injectable transport, best-effort — never
/// throws out of `backfill(...)`, one failed entry never blocks the rest.
///
/// **Wire format:** confirmed against the merged `davidwkeith/workers#451`/`#452` implementation
/// (published as `@dwk/activitypub` 1.0.0-beta.2) — quiet-insert is a `?skipDelivery=1` query
/// parameter on the outbox URL (translated by the worker's front door into an internal header),
/// not a body field, and the preserved `published` timestamp is a plain field on the posted AS2
/// object.
public struct ActivityPubOutboxBackfill: Sendable {
    /// Injectable network seam: takes the fully-formed request, returns body + response. Tests
    /// substitute a canned closure; production uses ``defaultTransport``.
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    /// One entry's result, returned (not just logged) so callers and tests can assert what
    /// happened without parsing `LogCenter` output.
    public struct Outcome: Equatable, Sendable {
        /// The entry's canonical page URL — also its identity in `ActivityPubOutboxLedger`.
        public let canonicalURL: String
        /// True when the outbox returned 2xx — even if the local ledger write then failed
        /// (see `detail`); acceptance is the server's fact, ledger state is ours.
        public let accepted: Bool
        /// The failure description, or the ledger-write warning on an otherwise-accepted entry;
        /// `nil` on full success.
        public let detail: String?
    }

    private let transport: Transport

    /// Creates the runner. Everything site-specific arrives per-call in `backfill(...)`, so one
    /// instance serves any site; `transport` is the only injectable.
    public init(transport: @escaping Transport = ActivityPubOutboxBackfill.defaultTransport) {
        self.transport = transport
    }

    /// Best-effort — always returns normally, one entry's failure never blocks the rest or
    /// throws out of this call. Returns `[]` (no requests made) when there's nothing pending or
    /// no publish token is provisioned yet.
    ///
    /// The actor's address contains `siteBase`, and the Worker keeps an outbox for each actor. So a
    /// site that gets its own domain has a new actor with an empty outbox (#2680), and the whole
    /// site goes in it one time. No follower gets those posts: see `skipDelivery` below.
    ///
    /// Followers get a post that is new, as `ActivityPubOutboxLedger.beginPublish` decides. Nobody can
    /// take a sent post back from other servers, so it also has to be missing from the outbox itself,
    /// and its page has to be on the site. When one of these can't be checked, the post waits for the
    /// next publish.
    ///
    /// - Parameters:
    ///   - siteID: The site, for its publish token and the log.
    ///   - siteDirectory: The site's `Source/`.
    ///   - configDirectory: The site's `Config/`, which holds the ledger.
    ///   - siteBase: The site's address, which the actor and each entry are on.
    ///   - secretStore: Holds the publish token.
    ///   - referenceDate: The time of this run. Entries dated after it are left out.
    ///   - timeZone: The owner's time zone, for the day of the last publish.
    ///   - confirmAddress: Asked once, before the first request, when there is something to send.
    ///     Each request carries the publish token, and whoever has that can post as the site. So
    ///     return `false` when `siteBase` can belong to someone else; then nothing is sent.
    /// - Returns: One outcome for each entry that was sent.
    public func backfill(
        siteID: String,
        siteDirectory: URL,
        configDirectory: URL,
        siteBase: URL,
        secretStore: any SecretStore,
        referenceDate: Date = Date(),
        timeZone: TimeZone = .current,
        confirmAddress: @Sendable () async -> Bool = { true }
    ) async -> [Outcome] {
        let plan = OutboxBackfillPlan.build(projectRoot: siteDirectory, siteBase: siteBase, referenceDate: referenceDate)
        for file in plan.filesWithUnreadableDate {
            await LogCenter.shared.append(
                source: "activitypub-backfill:\(siteID)", stream: .stderr,
                text: "\(file) isn't in the outbox, because its date can't be read. Write the date like 2026-07-08"
            )
        }

        let actorSlug = ActivityPubActor.slug(siteDirectory: siteDirectory)
        let actor = ActivityPubActor.actorURL(siteURL: siteBase, slug: actorSlug)
        var ledger = ActivityPubOutboxLedger.load(from: configDirectory) ?? ActivityPubOutboxLedger(actorSlug: actorSlug)
        // The site's actor has a new address (#2684), so its outbox is empty.
        if ledger.actorSlug != actorSlug { ledger = ActivityPubOutboxLedger(actorSlug: actorSlug) }

        // The Worker itself puts a post made through Micropub in the outbox, at the time it is made
        // (`fanOutMicropubCreateToActivityPub` in `worker.ts`), and the ledger doesn't know of it.
        let micropubState = MicropubContentCommitter.readSyncState(from: configDirectory)
        let micropubPages = micropubState.reduce(into: [String: String]()) { pages, post in
            pages[post.value] = URL(string: post.key).map(Self.pageKey)
        }
        // A Micropub post whose file is gone may have a new name, and its followers already have it. The
        // ledger sees this itself for a post that it knows, so this is about the others only.
        let renamedInFolders = Set(micropubPages.filter { file, page in
            !FileManager.default.fileExists(atPath: siteDirectory.appendingPathComponent(file).path)
                && !ledger.knows(path: page)
        }.map { Self.folder(of: $0.key) })
        // Also when nothing is pending or nothing can be sent: the next publish compares with this one.
        let possiblyMoved = ledger.beginPublish(
            of: plan.entries, by: actor, at: referenceDate, timeZone: timeZone,
            staysQuiet: { !$0.isDatedByPublishing || micropubPages[$0.sourceFile] != nil },
            mayBeMoved: { renamedInFolders.contains(Self.folder(of: $0.sourceFile)) })
        for entry in possiblyMoved {
            await LogCenter.shared.append(
                source: "activitypub-backfill:\(siteID)", stream: .stderr,
                text: "\(entry.sourceFile) isn't sent to followers, because it can be an earlier post with a new name: the file of a post from around its date is gone"
            )
        }
        var canSendToFollowers = true
        do {
            try ledger.save(to: configDirectory)
        } catch {
            // Without the record, the next publish could send the same posts again.
            canSendToFollowers = false
            await LogCenter.shared.append(
                source: "activitypub-backfill:\(siteID)", stream: .stderr,
                text: "couldn't save the record of the outbox, so no new post goes to followers now: \(error)"
            )
        }
        guard !plan.entries.isEmpty else { return [] }

        // `try?` on a throwing function that itself returns `String?` auto-flattens to `String?`
        // (SE-0230) — this `guard let` is `nil` both when `read` throws and when it legitimately
        // returns "no token provisioned yet", which is exactly the one "skip silently" case here.
        guard let token = try? secretStore.read(account: SecretAccounts.activityPubPublishToken(siteID: siteID)) else {
            await LogCenter.shared.append(
                source: "activitypub-backfill:\(siteID)", stream: .stderr,
                text: "skipped outbox backfill: no publish token provisioned"
            )
            return []
        }

        let newPosts = ledger.newPosts
        var pending = plan.entries
            .filter { !ledger.contains(canonicalURL: $0.canonicalURL.absoluteString) }
            .filter { canSendToFollowers || !newPosts.contains($0.canonicalURL.absoluteString) }
            .sorted { $0.publishedAt < $1.publishedAt }
        guard !pending.isEmpty else { return [] }
        guard await confirmAddress() else {
            await LogCenter.shared.append(
                source: "activitypub-backfill:\(siteID)", stream: .stderr,
                text: "skipped outbox backfill: couldn't confirm that \(siteBase.absoluteString) still leads to this site — the next publish tries again"
            )
            return []
        }

        // `?skipDelivery=1` (not a body field — see the wire-format note above) is the worker's
        // owner-authorized quiet-insert mode: the entry lands in the outbox without fanning out
        // to today's followers. Without it, the Worker also sends the post to them.
        let deliveringOutboxURL = actor.appendingPathComponent("outbox")
        guard var outboxComponents = URLComponents(url: deliveringOutboxURL, resolvingAgainstBaseURL: false)
        else { return [] }
        outboxComponents.queryItems = [URLQueryItem(name: "skipDelivery", value: "1")]
        guard let outboxURL = outboxComponents.url else { return [] }
        var outcomes: [Outcome] = []

        // The outbox can already have a post that the ledger lacks: the Worker puts a Micropub post only
        // in the outbox of the address that the client used, so ask this one (#2680). A new post can be
        // in it when an answer was lost, or when the ledger is an older copy, such as another Mac's.
        func canBeStored(_ entry: OutboxBackfillPlan.Entry) -> Bool {
            micropubPages[entry.sourceFile] != nil || newPosts.contains(entry.canonicalURL.absoluteString)
        }
        if pending.contains(where: canBeStored) {
            do {
                let stored = try await storedPages(in: outboxURL)
                for entry in pending where canBeStored(entry) {
                    guard let activityID = micropubPages[entry.sourceFile].flatMap({ stored[$0] })
                        ?? stored[Self.pageKey(entry.canonicalURL)]
                    else { continue }
                    ledger.record(.init(
                        canonicalURL: entry.canonicalURL.absoluteString, activityID: activityID, syncedAt: referenceDate))
                }
                pending.removeAll { ledger.contains(canonicalURL: $0.canonicalURL.absoluteString) }
                try ledger.save(to: configDirectory)
            } catch {
                pending.removeAll(where: canBeStored)
                await LogCenter.shared.append(
                    source: "activitypub-backfill:\(siteID)", stream: .stderr,
                    text: "couldn't check which new posts the outbox already has: \(error) — the next publish tries again"
                )
            }
        }

        for entry in pending {
            let isNew = newPosts.contains(entry.canonicalURL.absoluteString)
            if isNew, await !isOnSite(entry.canonicalURL) {
                await LogCenter.shared.append(
                    source: "activitypub-backfill:\(siteID)", stream: .stderr,
                    text: "\(entry.canonicalURL.absoluteString) isn't sent to followers yet, because its page isn't on the site — the next publish tries again"
                )
                continue
            }
            var request = URLRequest(url: isNew ? deliveringOutboxURL : outboxURL)
            request.httpMethod = "POST"
            request.setValue("application/activity+json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.httpBody = try? JSONSerialization.data(withJSONObject: Self.activityBody(for: entry, isNew: isNew))

            let canonical = entry.canonicalURL.absoluteString
            let outcome: Outcome
            do {
                let (data, http) = try await transport(request)
                // A redirect arrives as a GET of the outbox, which answers 200 and stores nothing.
                let wasRedirected = http.url.map { $0.host?.lowercased() != outboxURL.host?.lowercased() } ?? false
                if wasRedirected {
                    outcome = Outcome(
                        canonicalURL: canonical, accepted: false,
                        detail: "\(outboxURL.host ?? "the site") sent the request to \(http.url?.host ?? "another address")")
                } else if (200..<300).contains(http.statusCode) {
                    let activityID = Self.activityID(from: data) ?? canonical
                    ledger.record(.init(canonicalURL: canonical, activityID: activityID, syncedAt: referenceDate))
                    do {
                        try ledger.save(to: configDirectory)
                        outcome = Outcome(canonicalURL: canonical, accepted: true, detail: nil)
                    } catch {
                        await LogCenter.shared.append(
                            source: "activitypub-backfill:\(siteID)", stream: .stderr,
                            text: "outbox accepted \(canonical) but the local ledger write failed: \(error) — this entry may be re-posted on the next run"
                        )
                        outcomes.append(Outcome(canonicalURL: canonical, accepted: true, detail: "ledger write failed: \(error)"))
                        continue
                    }
                } else {
                    let body = String(data: data, encoding: .utf8) ?? ""
                    outcome = Outcome(
                        canonicalURL: canonical, accepted: false,
                        detail: "HTTP \(http.statusCode)\(body.isEmpty ? "" : ": \(body)")"
                    )
                }
            } catch {
                outcome = Outcome(canonicalURL: canonical, accepted: false, detail: "\(error)")
            }

            outcomes.append(outcome)
            await LogCenter.shared.append(
                source: "activitypub-backfill:\(siteID)",
                stream: outcome.accepted ? .stdout : .stderr,
                text: outcome.accepted
                    ? (isNew ? "sent to followers: \(canonical)" : "backfilled outbox entry: \(canonical)")
                    : "outbox backfill failed for \(canonical): \(outcome.detail ?? "unknown error")"
            )
        }

        return outcomes
    }

    /// Whether the site shows `page`. The owner can publish a post while an earlier publish still runs,
    /// and then its page comes with the next one. Only an answer that says so counts as no: a
    /// site can also refuse a request that no browser sent.
    private func isOnSite(_ page: URL) async -> Bool {
        var request = URLRequest(url: page, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = NetworkTimeouts.activityPubFollowersRequest
        guard let (_, http) = try? await transport(request) else { return false }
        return http.statusCode != 404 && http.statusCode != 410
    }

    /// The pages whose posts the outbox at `outboxURL` already has, by ``pageKey(_:)``, with the id
    /// of each one's activity.
    private func storedPages(in outboxURL: URL) async throws -> [String: String] {
        struct Head: Decodable { let first: String? }
        struct Page: Decodable {
            struct Activity: Decodable {
                struct Object: Decodable { let url: String? }
                let id: String?
                let object: Object?

                private enum CodingKeys: CodingKey { case id, object }

                init(from decoder: any Decoder) throws {
                    let container = try decoder.container(keyedBy: CodingKeys.self)
                    id = try? container.decode(String.self, forKey: .id)
                    // A `Like` or an `Announce` names its object by address only, and has no page.
                    object = try? container.decode(Object.self, forKey: .object)
                }
            }
            let orderedItems: [Activity]?
            let next: String?
        }
        func fetch<Response: Decodable>(_ url: URL) async throws -> Response {
            var request = URLRequest(url: url)
            request.setValue(ActivityPubFollowersClient.acceptHeader, forHTTPHeaderField: "Accept")
            request.timeoutInterval = NetworkTimeouts.activityPubFollowersRequest
            let (data, http) = try await transport(request)
            guard (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
            return try JSONDecoder().decode(Response.self, from: data)
        }

        guard var components = URLComponents(url: outboxURL, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        components.query = nil
        guard let collection = components.url else { throw URLError(.badURL) }
        var stored: [String: String] = [:]
        var visited: Set<URL> = []
        let head: Head = try await fetch(collection)
        var next = head.first.flatMap(URL.init(string:))
        // A server that keeps sending the same `next` ends at a page that was already read.
        while let url = next, visited.insert(url).inserted {
            let page: Page = try await fetch(url)
            for activity in page.orderedItems ?? [] {
                guard let id = activity.id, let post = activity.object?.url.flatMap(URL.init(string:)) else { continue }
                stored[Self.pageKey(post)] = id
            }
            next = page.next.flatMap(URL.init(string:))
        }
        return stored
    }

    /// A page's path with no slash at its end: Micropub gives a post an address without one, and the
    /// site's pages have one. The query is left out too, because the Worker adds a campaign's codes.
    static func pageKey(_ page: URL) -> String {
        let path = SiteAddress.pagePath(page)
        return path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// The folder of a file in `Source/`.
    private static func folder(of file: String) -> Substring { file[..<(file.lastIndex(of: "/") ?? file.startIndex)] }

    /// The AS2 object of an entry. A new one, which followers get, is like the Worker's own Micropub
    /// posts: its text is HTML, and the outbox gives it the time of sending. Mastodon puts a post that
    /// is more than six hours old in nobody's timeline, and a date without a time is midnight.
    static func activityBody(for entry: OutboxBackfillPlan.Entry, isNew: Bool = false) -> [String: Any] {
        var object: [String: Any] = [
            "@context": "https://www.w3.org/ns/activitystreams",
            "type": entry.kind.rawValue,
            "content": entry.content,
            "mediaType": "text/plain",
            "url": entry.canonicalURL.absoluteString,
            "published": ISO8601DateFormatter().string(from: entry.publishedAt),
            "to": ["https://www.w3.org/ns/activitystreams#Public"],
        ]
        if isNew {
            object["published"] = nil
            object["mediaType"] = nil
            object["content"] = newContent(of: entry)
        }
        if let name = entry.name { object["name"] = name }
        if let inReplyTo = entry.inReplyTo { object["inReplyTo"] = inReplyTo }
        if !entry.attachments.isEmpty {
            object["attachment"] = entry.attachments.map { attachment -> [String: Any] in
                var dict: [String: Any] = ["type": "Image", "url": attachment.url]
                // Pixelfed refuses a post with a picture that has none.
                let fileType = isNew ? URL(string: attachment.url).flatMap(StandardSiteImageBlob.mimeType) : nil
                if let mediaType = attachment.mediaType ?? fileType { dict["mediaType"] = mediaType }
                if let name = attachment.name { dict["name"] = name }
                return dict
            }
        }
        return object
    }

    /// What followers read. Servers show an article by its name and a link to its page, so the start of
    /// its text is enough. They show a note by its text only, so its name goes there too.
    private static func newContent(of entry: OutboxBackfillPlan.Entry) -> String {
        guard entry.kind == .note else {
            return FediverseText.html(
                fromMarkdown: entry.markdown, page: entry.canonicalURL,
                maxLength: OutboxBackfillPlan.excerptMaxLength)
        }
        let text = FediverseText.html(
            fromMarkdown: [entry.name, entry.markdown].compactMap { $0 }.joined(separator: "\n\n"),
            page: entry.canonicalURL)
        // Such as a note with only a picture in its text.
        guard text.isEmpty, entry.attachments.isEmpty else { return text }
        return FediverseText.html(fromMarkdown: entry.canonicalURL.absoluteString, page: entry.canonicalURL)
    }

    static func activityID(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["id"] as? String
    }

    /// Production transport: a plain `URLSession` request (matching
    /// `ActivityPubFollowersClient.defaultTransport`'s shape).
    public static let defaultTransport: Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}
