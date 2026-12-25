import Foundation

/// The URL scheme of a preview that comes from the owner's Mac (#1208 P4). The app serves it itself.
public let remotePreviewScheme = "anglesite-p2p"

/// One answer of the Mac to a request from the preview.
public struct RemotePreviewResponse: Sendable {
    /// The HTTP status.
    public let status: Int
    /// The HTTP headers.
    public let headers: [String: String]
    /// The body, in pieces as they arrive.
    public let body: AsyncThrowingStream<Data, any Error>

    /// Creates a response.
    public init(status: Int, headers: [String: String], body: AsyncThrowingStream<Data, any Error>) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// Loads what a preview asks for from the site that runs on the owner's Mac.
public protocol RemotePreviewLoading: Sendable {
    /// Sends one request to the site.
    ///
    /// - Parameters:
    ///   - method: The HTTP method.
    ///   - path: The path with its query, still percent-encoded.
    ///   - headers: The request's headers.
    ///   - body: The request's body.
    func load(method: String, path: String, headers: [String: String], body: Data?) async throws -> RemotePreviewResponse
}

/// A ``SiteRuntime`` whose preview comes from the owner's Mac.
public protocol RemotePreviewingSiteRuntime: SiteRuntime {
    /// Loads over the current connection, or `nil` when there is none.
    var remotePreview: (any RemotePreviewLoading)? { get async }
}
