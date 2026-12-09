import Foundation
// URLError lives in FoundationNetworking on non-Darwin platforms; a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// How a failed Cloudflare call failed, for the owner copy's "what is safe" (#2454 review).
///
/// The DNS and Registrar services used to fold every non-`CloudflareError` into
/// `CloudflareError.malformedResponse`. Then the app could not tell "you're offline" from "Cloudflare
/// sent an unreadable reply", or "nothing was changed" from "the change may have gone through".
public enum CloudflareCallFailure: Equatable, Sendable {
    /// Cloudflare answered, and refused or failed in a way that changed nothing. For a write this
    /// is only an error that comes before the write is sent, or a refusal (401/403, an API error,
    /// a 4xx, a 429).
    case cloudflare(CloudflareError)
    /// The connection failed before any request reached Cloudflare: offline, host not found,
    /// connection refused. Nothing changed. `detail` is for Show Details.
    case connection(detail: String)
    /// A write was sent and no clear answer came back: a 5xx, an unreadable reply, or a
    /// connection lost or timed out after sending. The change may or may not have happened.
    case writeUnconfirmed(detail: String)

    /// Classifies `error` from a Cloudflare call. `isWrite` is `true` only for the call that
    /// changes something (the POST or DELETE), not for a lookup that comes before it.
    public static func classify(_ error: any Error, isWrite: Bool) -> CloudflareCallFailure {
        if let notSent = error as? CloudflareRequestNotSent {
            return classify(notSent.underlying, isWrite: false)
        }
        if let accepted = error as? CloudflareWriteUnconfirmed {
            return .writeUnconfirmed(detail: "After Cloudflare accepted the request: \(accepted.underlying)")
        }
        if let urlError = error as? URLError {
            let detail = "URLError \(urlError.code.rawValue): \(urlError.localizedDescription)"
            if isWrite && !neverSent(urlError.code) { return .writeUnconfirmed(detail: detail) }
            return .connection(detail: detail)
        }
        let cause = (error as? CloudflareError) ?? .malformedResponse
        if isWrite {
            switch cause {
            case .http(let status) where status >= 500:
                return .writeUnconfirmed(detail: "HTTP \(status)")
            case .malformedResponse:
                return .writeUnconfirmed(detail: (error as? CloudflareError) == nil
                    ? "\(type(of: error)): \(error.localizedDescription)"
                    : "Unreadable reply from Cloudflare")
            default:
                break
            }
        }
        return .cloudflare(cause)
    }

    /// URL error codes that mean the request never left the Mac (or never reached Cloudflare).
    static func neverSent(_ code: URLError.Code) -> Bool {
        switch code {
        case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .internationalRoamingOff, .dataNotAllowed, .secureConnectionFailed,
             .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
             .serverCertificateHasUnknownRoot, .clientCertificateRejected, .badURL, .unsupportedURL:
            return true
        default:
            return false
        }
    }
}

/// Thrown by a write call when a lookup it needs first (the account ID before a registration)
/// failed, so the write itself was never sent (#2454 review).
public struct CloudflareRequestNotSent: Error {
    public let underlying: any Error
    public init(underlying: any Error) { self.underlying = underlying }
}

/// Thrown by a write call when Cloudflare accepted the request (2xx) and a later step failed,
/// such as reading the reply or polling for the result. The change may have happened
/// (#2454 review).
public struct CloudflareWriteUnconfirmed: Error {
    public let underlying: any Error
    public init(underlying: any Error) { self.underlying = underlying }
}
