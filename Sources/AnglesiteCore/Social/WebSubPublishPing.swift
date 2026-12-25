import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Pings the site's own WebSub hub after a successful deploy so subscribers get pushed the
/// updated feeds (V-3.3, #361).
///
/// The hub (`@dwk/websub`, composed into the per-site Worker at `/websub`) treats a
/// `hub.mode=publish` POST for one of the site's feed topics as "this topic changed": it fetches
/// the feed once and delivers the snapshot to every verified subscriber, HMAC-signing the body
/// (`X-Hub-Signature`) for subscribers that registered a secret. A deploy regenerates every
/// feed, so the app pings all of them: the feeds that the home page links to, and the template's
/// own (#2774). WebSub publish pings are deliberately unauthenticated (a spoofed ping only makes
/// the hub re-fetch content it already serves).
///
/// Best-effort by contract: a failed ping must never turn an already-successful deploy into a
/// failure, so `notify` reports outcomes (and logs them) instead of throwing — the same posture
/// as the webmention-send and POSSE passes it runs alongside in
/// `DeployCoordinator.runPostDeploySequencing`.
public struct WebSubPublishPing: Sendable {
    /// Injectable HTTP seam so tests can stub hub responses without a network. Returning
    /// `HTTPURLResponse` (not `URLResponse`) keeps the "was this even HTTP?" check inside the
    /// transport, so `notify` only reasons about status codes.
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    /// The template's own feed paths, which the hub always serves as topics. Must mirror the
    /// template's `worker/worker.ts` `WEBSUB_TOPIC_PATHS`. The hub also serves the feeds that the
    /// home page links to; a ping for any other address is a 400.
    public static let topicPaths = ["/rss.xml", "/atom.xml", "/feed.json"]

    /// The types a page gives the links to its feeds. Must mirror `FEED_TYPES` in `worker.ts`.
    private static let feedTypes: Set<String> = [
        "application/rss+xml", "application/atom+xml", "application/feed+json",
    ]

    /// The result of pinging the hub for one feed topic. Reported instead of thrown so a partial
    /// failure (one feed rejected, two accepted) stays visible per-topic rather than collapsing
    /// into a single error for the whole pass.
    public struct Outcome: Equatable, Sendable {
        /// The full topic URL that was pinged (`<origin><feed path>`).
        public let topic: String
        /// Whether the hub answered with a 2xx.
        public let accepted: Bool
        /// Failure detail (HTTP status + body, or the transport error) — `nil` on success.
        public let detail: String?

        /// Creates an outcome; `detail` defaults to `nil` for the accepted case.
        public init(topic: String, accepted: Bool, detail: String? = nil) {
            self.topic = topic
            self.accepted = accepted
            self.detail = detail
        }
    }

    private let transport: Transport

    /// Creates a pinger; pass a custom `transport` in tests to stub the hub without a network.
    public init(transport: @escaping Transport = WebSubPublishPing.defaultTransport) {
        self.transport = transport
    }

    /// Reads the home page for the site's feeds, then POSTs one `hub.mode=publish` ping per feed
    /// topic to `<origin>/websub` and returns the per-topic outcomes. `siteURL` is the site's canonical URL
    /// (`DeployCoordinator.resolveSiteURL`); an unparseable value yields no pings. Outcomes are
    /// also appended to the debug log under `source`.
    public func notify(siteURL: String, source: String = "websub-ping") async -> [Outcome] {
        guard let origin = Self.origin(from: siteURL) else {
            await LogCenter.shared.append(
                source: source, stream: .stderr,
                text: "skipping WebSub publish pings — no canonical site URL"
            )
            return []
        }
        guard let hubURL = URL(string: "\(origin)/websub") else { return [] }

        var outcomes: [Outcome] = []
        for topic in await topics(origin: origin) {
            var request = URLRequest(url: hubURL)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formEncode([("hub.mode", "publish"), ("hub.url", topic)])

            let outcome: Outcome
            do {
                let (data, http) = try await transport(request)
                if (200..<300).contains(http.statusCode) {
                    outcome = Outcome(topic: topic, accepted: true)
                } else {
                    let body = String(data: data, encoding: .utf8) ?? ""
                    outcome = Outcome(
                        topic: topic, accepted: false,
                        detail: "HTTP \(http.statusCode)\(body.isEmpty ? "" : ": \(body)")"
                    )
                }
            } catch {
                outcome = Outcome(topic: topic, accepted: false, detail: "\(error)")
            }
            outcomes.append(outcome)
            await LogCenter.shared.append(
                source: source,
                stream: outcome.accepted ? .stdout : .stderr,
                text: outcome.accepted
                    ? "notified hub: \(topic)"
                    : "hub ping failed for \(topic): \(outcome.detail ?? "unknown error")"
            )
        }
        return outcomes
    }

    /// The feeds to ping: the ones the home page links to, then the template's own. An imported site
    /// can have its only feed at `/feed.xml`, or link to a comments feed that it no longer has, and
    /// the hub would try again and again to fetch a feed that isn't there (#2774). So the app asks
    /// for each one first, except for a template feed that the page links to.
    private func topics(origin: String) async -> [String] {
        let templateTopics = Self.topicPaths.map { "\(origin)\($0)" }
        // Without the home page, nothing says that the site differs from the template.
        guard let linked = await linkedFeeds(origin: origin) else { return templateTopics }
        var topics: [String] = []
        for topic in linked + templateTopics.filter({ !linked.contains($0) }) {
            if linked.contains(topic), templateTopics.contains(topic) {
                topics.append(topic)
            } else if await !isMissing(topic) {
                topics.append(topic)
            }
        }
        return topics
    }

    /// The feeds on `origin` that the published home page links to, or `nil` when the page can't be
    /// read. The hub reads the same links to know its topics (`linkedFeeds` in `worker.ts`), so
    /// both must follow the same rules.
    private func linkedFeeds(origin: String) async -> [String]? {
        guard let home = URL(string: "\(origin)/") else { return nil }
        var request = URLRequest(url: home)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        guard let (data, http) = try? await transport(request), (200..<300).contains(http.statusCode)
        else { return nil }
        // A page in another encoding still has its links in ASCII.
        let html = String(decoding: data, as: UTF8.self)
        var topics: [String] = []
        for feed in FeedEndpointDiscovery.feedURLs(in: html, base: http.url ?? home, types: Self.feedTypes) {
            guard Self.origin(from: feed.absoluteString)?.lowercased() == origin.lowercased(),
                  let parts = URLComponents(url: feed, resolvingAgainstBaseURL: true)
            else { continue }
            let query = parts.percentEncodedQuery.map { "?\($0)" } ?? ""
            let topic = "\(origin)\(parts.percentEncodedPath)\(query)"
            if !topics.contains(topic) { topics.append(topic) }
        }
        return topics
    }

    /// Whether the site says that it has nothing at `address`. Any other answer, or none, leaves the
    /// decision to the hub.
    private func isMissing(_ address: String) async -> Bool {
        guard let url = URL(string: address) else { return true }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        guard let (_, http) = try? await transport(request) else { return false }
        return http.statusCode == 404 || http.statusCode == 410
    }

    /// The canonical origin (`scheme://host[:port]`) of `siteURL`, or `nil` when it has no
    /// usable scheme/host. Topic URLs must match the hub's allowed-topic list exactly, and that
    /// list derives from the same origin (worker.ts `websubConfig`), so both sides agree on it.
    static func origin(from siteURL: String) -> String? {
        guard let url = URL(string: siteURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty
        else { return nil }
        let port = url.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)"
    }

    /// application/x-www-form-urlencoded body. Values here are URLs (no spaces), so plain
    /// percent-encoding of everything outside the unreserved set is sufficient and unambiguous.
    static func formEncode(_ fields: [(String, String)]) -> Data {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encoded = fields.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: unreserved) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
            return "\(k)=\(v)"
        }
        return Data(encoded.joined(separator: "&").utf8)
    }

    /// Bounded well below `URLSession.shared`'s ~60s default: four sequential requests (the
    /// home page and three pings) on `URLSession.shared` could add up to ~4 minutes to a deploy
    /// before this best-effort pass gives up on an unreachable hub. The hub is the site's own just-deployed Worker, so a
    /// healthy response is near-instant — 10s per request is generous headroom, not a tight budget.
    /// Internal (not private) so tests can confirm it's actually wired into `defaultSession`.
    static let requestTimeoutSeconds: TimeInterval = 10

    static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeoutSeconds
        return URLSession(configuration: config)
    }()

    /// Production transport: a dedicated ephemeral `URLSession` with the tight per-request
    /// timeout above (not `URLSession.shared`, whose ~60s default could stall a deploy's
    /// post-processing on an unreachable hub). A non-HTTP response is surfaced as
    /// `URLError.badServerResponse` rather than silently coerced.
    public static let defaultTransport: Transport = { request in
        let (data, response) = try await defaultSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}
