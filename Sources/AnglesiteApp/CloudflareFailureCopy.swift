import Foundation
import AnglesiteCore

/// The shared "next step" for a thrown failure from a Cloudflare call (#2292), so the sheets
/// that talk to Cloudflare (Onion Routing, Domain Config Audit, Harden) can't drift apart. The
/// error itself goes only in a failure's `detail`, behind Show Details.
enum CloudflareFailureCopy {
    /// - `.unauthorized`: the token is fixed in Settings; `tokenStep` says which permission the
    ///   calling sheet needs.
    /// - `.api`, or a 4xx other than 429: Cloudflare refused the request, and a retry fails the
    ///   same way, so point at its reason.
    /// - 429, 5xx, or an unreadable reply: worth another try.
    /// - anything else (no `CloudflareError`): a connection problem.
    static func nextStep(for error: any Error, tokenStep: String) -> String {
        switch error as? CloudflareError {
        case .unauthorized:
            return tokenStep
        case .http(let status) where status == 429 || status >= 500:
            return String(localized: "Try again in a few minutes.")
        case .malformedResponse:
            return String(localized: "Try again in a few minutes.")
        case .api, .http:
            return String(localized: "Cloudflare refused the request. Show Details has Cloudflare's reason.")
        case nil:
            return String(localized: "Check your internet connection, then try again.")
        }
    }
}
