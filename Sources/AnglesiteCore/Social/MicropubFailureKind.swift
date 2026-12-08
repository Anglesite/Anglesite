import Foundation

/// What a ``MicropubError`` means to the site owner, so each surface (the iPhone composer, the
/// Mac's restricted-post path) can say what happened, what is safe, and the next step without
/// showing HTTP codes or server text (#2292). The surfaces own the localized sentences; this type
/// only sorts the error into the cases those sentences need.
public enum MicropubFailureKind: Equatable, Sendable {
    /// The site rejected the sign-in (401/403). The owner signs in again.
    case signInRequired
    /// The site answered and refused the request (a 4xx that isn't a sign-in failure). Nothing
    /// was saved; sending the same post again gets the same answer.
    case declined
    /// The site's answer couldn't be read. The request may have reached the site, so the post may
    /// already exist there.
    case unconfirmed
    /// The site has no media endpoint, so it can't take photos yet.
    case noMediaEndpoint
    /// This device couldn't sign the request. Nothing was sent. Expect it to persist: the same
    /// key fails the same way on the next try, so the next step is a new sign-in (which makes a
    /// new key), not a plain retry.
    case signingUnavailable
    /// The site's server had trouble (5xx). Its effect is unknown, and a retry later can work.
    case serverTrouble
    /// The request never got an answer (offline, DNS, TLS). A retry later can work.
    case unreachable
}

extension MicropubError {
    /// The owner-facing case for this error — see ``MicropubFailureKind``.
    public var failureKind: MicropubFailureKind {
        switch self {
        case .unauthorized: return .signInRequired
        case .requestFailed: return .declined
        case .decodingFailed: return .unconfirmed
        case .mediaEndpointNotConfigured: return .noMediaEndpoint
        case .dpopUnavailable: return .signingUnavailable
        case .serverError: return .serverTrouble
        case .unreachable: return .unreachable
        }
    }

    /// The technical text for a Show Details disclosure or the Debug pane: the HTTP status and
    /// the start of the server's answer. Never for the primary message.
    public var technicalDetail: String {
        switch self {
        case .unauthorized:
            return "Micropub: the endpoint refused the credential (HTTP 401/403)."
        case .serverError(let status, let body):
            return Self.withBody("Micropub: HTTP \(status) from the endpoint.", body)
        case .requestFailed(let status, let body):
            return Self.withBody("Micropub: HTTP \(status) from the endpoint.", body)
        case .unreachable(let reason):
            return "Micropub: no response from the endpoint. \(reason)"
        case .decodingFailed(let reason):
            return "Micropub: unreadable response. \(reason)"
        case .mediaEndpointNotConfigured:
            return "Micropub: the site advertises no media endpoint."
        case .dpopUnavailable:
            return "Micropub: DPoP signing is unavailable on this platform."
        }
    }

    /// The server's answer can be a whole HTML error page; Show Details needs only its start.
    private static let bodyLimit = 500

    private static func withBody(_ head: String, _ body: String) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return head }
        let clipped = trimmed.count > bodyLimit ? String(trimmed.prefix(bodyLimit)) + "…" : trimmed
        return "\(head)\n\(clipped)"
    }
}
