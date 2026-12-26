import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Backfills a site's existing content into its ActivityPub actor's outbox at deploy time
/// (#926) — reads `OutboxBackfillPlan`, skips anything already in `ActivityPubOutboxLedger`,
/// and POSTs the rest, oldest-`publishedAt`-first, to the outbox of the deployed site's
/// own actor. Shaped like `WebSubPublishPing`: `Sendable`, injectable transport, best-effort — never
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
    /// - Parameters:
    ///   - siteID: The site, for its publish token and the log.
    ///   - siteDirectory: The site's `Source/`.
    ///   - configDirectory: The site's `Config/`, which holds the ledger.
    ///   - siteBase: The site's address, which the actor and each entry are on.
    ///   - secretStore: Holds the publish token.
    ///   - referenceDate: The time of this run. Entries dated after it are left out.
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
        confirmAddress: @Sendable () async -> Bool = { true }
    ) async -> [Outcome] {
        let plan = OutboxBackfillPlan.build(projectRoot: siteDirectory, siteBase: siteBase, referenceDate: referenceDate)
        for file in plan.filesWithUnreadableDate {
            await LogCenter.shared.append(
                source: "activitypub-backfill:\(siteID)", stream: .stderr,
                text: "\(file) isn't in the outbox, because its date can't be read. Write the date like 2026-07-08"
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

        let actorSlug = ActivityPubActor.slug(siteDirectory: siteDirectory)
        var ledger = ActivityPubOutboxLedger.load(from: configDirectory) ?? ActivityPubOutboxLedger(actorSlug: actorSlug)
        // The site's actor has a new address (#2684), so its outbox is empty.
        if ledger.actorSlug != actorSlug { ledger = ActivityPubOutboxLedger(actorSlug: actorSlug) }
        var pending = plan.entries
            .filter { !ledger.contains(canonicalURL: $0.canonicalURL.absoluteString) }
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
        // to today's followers.
        guard
            var outboxComponents = URLComponents(
                url: ActivityPubActor.actorURL(siteURL: siteBase, slug: actorSlug).appendingPathComponent("outbox"),
                resolvingAgainstBaseURL: false
            )
        else { return [] }
        outboxComponents.queryItems = [URLQueryItem(name: "skipDelivery", value: "1")]
        guard let outboxURL = outboxComponents.url else { return [] }
        var outcomes: [Outcome] = []

        // The Worker itself puts a post made through Micropub in the outbox, at the time it is made
        // (`fanOutMicropubCreateToActivityPub` in `worker.ts`), and the ledger doesn't know of it.
        // It does so only in the outbox of the address that the client used, so ask this one (#2680).
        let micropubPages = MicropubContentCommitter.readSyncState(from: configDirectory)
            .reduce(into: [String: String]()) { pages, post in
                pages[post.value] = URL(string: post.key).map(Self.pageKey)
            }
        if pending.contains(where: { micropubPages[$0.sourceFile] != nil }) {
            do {
                let stored = try await storedPages(in: outboxURL)
                for entry in pending {
                    guard let micropubPage = micropubPages[entry.sourceFile],
                          let activityID = stored[micropubPage] ?? stored[Self.pageKey(entry.canonicalURL)]
                    else { continue }
                    ledger.record(.init(
                        canonicalURL: entry.canonicalURL.absoluteString, activityID: activityID, syncedAt: referenceDate))
                }
                pending.removeAll { ledger.contains(canonicalURL: $0.canonicalURL.absoluteString) }
                try ledger.save(to: configDirectory)
            } catch {
                pending.removeAll { micropubPages[$0.sourceFile] != nil }
                await LogCenter.shared.append(
                    source: "activitypub-backfill:\(siteID)", stream: .stderr,
                    text: "couldn't check which Micropub posts the outbox already has: \(error) — the next publish tries again"
                )
            }
        }

        for entry in pending {
            var request = URLRequest(url: outboxURL)
            request.httpMethod = "POST"
            request.setValue("application/activity+json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.httpBody = try? JSONSerialization.data(withJSONObject: Self.activityBody(for: entry))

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
                    ? "backfilled outbox entry: \(canonical)"
                    : "outbox backfill failed for \(canonical): \(outcome.detail ?? "unknown error")"
            )
        }

        return outcomes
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
    private static func pageKey(_ page: URL) -> String {
        let path = SiteAddress.pagePath(page)
        return path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    static func activityBody(for entry: OutboxBackfillPlan.Entry) -> [String: Any] {
        var object: [String: Any] = [
            "@context": "https://www.w3.org/ns/activitystreams",
            "type": entry.kind.rawValue,
            "content": entry.content,
            "mediaType": "text/plain",
            "url": entry.canonicalURL.absoluteString,
            "published": ISO8601DateFormatter().string(from: entry.publishedAt),
            "to": ["https://www.w3.org/ns/activitystreams#Public"],
        ]
        if let name = entry.name { object["name"] = name }
        if let inReplyTo = entry.inReplyTo { object["inReplyTo"] = inReplyTo }
        if !entry.attachments.isEmpty {
            object["attachment"] = entry.attachments.map { attachment -> [String: Any] in
                var dict: [String: Any] = ["type": "Image", "url": attachment.url]
                if let mediaType = attachment.mediaType { dict["mediaType"] = mediaType }
                return dict
            }
        }
        return object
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
