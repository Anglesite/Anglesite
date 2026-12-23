import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The production HTTP transports of the atproto OAuth sign-in (#1485).
///
/// Every host in this flow except the DID directory and the DNS resolver comes from what the
/// owner typed or from a document that another server returned, and some requests carry the
/// authorization code or the refresh token. So these sessions keep no cookies or cache, stop a
/// slow response, limit its size, and (``standard``) never follow a redirect.
enum ATProtoOAuthTransport {
    private static let requestTimeout: TimeInterval = 15
    private static let resourceTimeout: TimeInterval = 30
    private static let maximumResponseBytes = 256 * 1024

    /// For metadata, DID documents, and every request that carries a credential. A redirect comes
    /// back as its own 3xx response, which every caller rejects: the
    /// [atproto OAuth spec](https://atproto.com/specs/oauth) wants a plain 200 for both metadata
    /// documents, and a followed `307` would send the refresh token to another host.
    static let standard: ATProtoOAuthClient.Transport = { request in
        let (data, http) = try await fetch(request, session: noRedirectSession)
        // In case the session followed one after all: that answer is another address's.
        guard http.url?.host == request.url?.host, http.url?.path == request.url?.path else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }

    /// For the handle's own `/.well-known/atproto-did` only, where the
    /// [handle spec](https://atproto.com/specs/handle) allows a redirect (`example.com` to
    /// `www.example.com`). It carries no credential, and the DID document must name the handle
    /// before the answer counts.
    static let followingRedirects: ATProtoOAuthClient.Transport = { request in
        try await fetch(request, session: redirectingSession)
    }

    private static let redirectingSession = CappedHTTPTransport.session(
        requestTimeout: requestTimeout, resourceTimeout: resourceTimeout)

    private static let noRedirectSession = URLSession(
        configuration: CappedHTTPTransport.configuration(
            requestTimeout: requestTimeout, resourceTimeout: resourceTimeout),
        delegate: RefuseRedirects(), delegateQueue: nil)

    private static func fetch(_ request: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        try await CappedHTTPTransport.fetch(
            request, session: session, cap: maximumResponseBytes,
            tooLarge: { _ in URLError(.dataLengthExceedsMaximum) })
    }

    /// Hands every 3xx response itself to the caller. The two signatures are per platform, for the
    /// reason given on `MTAStsPolicyHostCommand.RefuseRedirects`.
    private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        #if canImport(FoundationNetworking)
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
        #else
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            nil
        }
        #endif
    }
}
