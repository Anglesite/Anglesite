import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Finds out whether a service lets other sites show one of its pages in a frame (#2944). Most services
/// refuse their ordinary pages and have a separate address for it, so the owner hears about it when they
/// paste the address, and not from an empty box on the page.
///
/// It reads the two response headers that a browser goes by: `Content-Security-Policy: frame-ancestors`,
/// or `X-Frame-Options` where the first isn't there
/// (https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/X-Frame-Options).
public struct EmbedFrameCheck: Sendable {
    public enum Answer: Equatable, Sendable {
        /// Nothing in the answer stops a frame on this site, or there was no answer to go by. The
        /// address is the one to show: a short link sends the browser on to another host, and the
        /// site's policy must allow that one.
        case notRefused(EmbedAddress)
        /// The service doesn't let this site show the page.
        case refused
    }

    private let transport: CloudflareTransport
    private let timeout: TimeInterval

    /// `transport` is for tests; the app uses the default.
    public init(transport: @escaping CloudflareTransport = HTTPExternalLinkProbe.defaultTransport, timeout: TimeInterval = 8) {
        self.transport = transport
        self.timeout = timeout
    }

    /// Asks the service for the page. Only a clear refusal counts: a timeout, an error or no connection
    /// is `.notRefused`, so the owner isn't kept from an address that works for visitors.
    public func callAsFunction(_ address: EmbedAddress, siteHost: String? = nil) async -> Answer {
        let request = URLRequest(url: address.url, timeoutInterval: timeout)
        // A service can answer an app that it doesn't know with an error page, and such a page often
        // refuses frames. That says nothing about the page that a visitor gets.
        guard let (_, response) = try? await transport(request), (200..<300).contains(response.statusCode) else {
            return .notRefused(address)
        }
        guard !Self.refuses(
            contentSecurityPolicy: response.value(forHTTPHeaderField: "Content-Security-Policy"),
            frameOptions: response.value(forHTTPHeaderField: "X-Frame-Options"), siteHost: siteHost)
        else { return .refused }
        guard let last = response.url, last.host?.lowercased() != address.host,
              let moved = try? EmbedAddress.parse(last.absoluteString, siteHost: siteHost).get() else {
            return .notRefused(address)
        }
        return .notRefused(EmbedAddress(url: moved.url, host: moved.host, title: address.title))
    }

    private static func refuses(contentSecurityPolicy: String?, frameOptions: String?, siteHost: String?) -> Bool {
        // Policies are joined with commas, and each one must allow the frame.
        let policies = (contentSecurityPolicy ?? "").split(separator: ",")
        let ancestors: [[String]] = policies.compactMap { frameAncestors(in: $0) }
        if !ancestors.isEmpty {
            return !ancestors.allSatisfy { allows($0, siteHost: siteHost) }
        }
        let options: [String] = (frameOptions ?? "").lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return options.contains("deny") || options.contains("sameorigin")
    }

    /// The sites that `policy` lets show the page, or `nil` when it doesn't say.
    private static func frameAncestors(in policy: Substring) -> [String]? {
        for directive in policy.split(separator: ";") {
            let words: [String] = directive.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
            if words.first == "frame-ancestors" { return Array(words.dropFirst()) }
        }
        return nil
    }

    private static func allows(_ sources: [String], siteHost: String?) -> Bool {
        sources.contains { source in
            if source == "*" || source == "https:" || source == "http:" { return true }
            // A list of sites: this one may be in it. With no address yet, nobody knows.
            guard !source.hasPrefix("'") else { return false }
            guard let siteHost = siteHost?.lowercased(), !siteHost.isEmpty else { return true }
            var host = source
            if let scheme = host.range(of: "://") { host = String(host[scheme.upperBound...]) }
            host = String(host.prefix { $0 != ":" && $0 != "/" })
            return host.hasPrefix("*.") ? siteHost.hasSuffix(host.dropFirst()) : host == siteHost
        }
    }
}
