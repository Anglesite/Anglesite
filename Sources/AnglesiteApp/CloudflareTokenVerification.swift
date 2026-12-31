import SwiftUI
import AnglesiteCore

/// Shared, localized copy for the "no Cloudflare API token" failure path, so the dozen call sites
/// across the domain/deploy/harden task models say exactly the same thing in every locale rather
/// than each carrying its own copy of the sentence. A natural seed for a shared Cloudflare
/// task-model base later (#1800), but that consolidation is out of scope here — this is just the
/// message text.
enum CloudflareTokenMessage {
    /// No further context available (e.g. the caller doesn't know if Settings can help right now).
    static let notFound = String(localized: "You aren't signed in to Cloudflare.")
    /// Points the user at where to fix it.
    static let notFoundWithHint = String(localized: "You aren't signed in to Cloudflare. Open Settings ▸ Hosting to sign in.")
    /// The sign-in is there, but Cloudflare doesn't let it keep a form's messages.
    static let messageStorageNotAllowed = String(localized: "Your Cloudflare sign-in doesn't allow Anglesite to store messages. Sign in again in Settings ▸ Hosting, then try again.")
}

/// Progress of a Cloudflare sign-in, consumed by `CloudflareOAuthSignInView`'s status line and
/// button-enabled logic. A credential is only persisted once sign-in succeeds; a `.failed` state
/// keeps the sheet open and leaves storage untouched. Shared by `DeployModel` and `BuyDomainModel`.
/// (The pasted-token prompt this type was first written for was removed in #2290.)
enum CloudflareTokenVerification: Equatable {
    case idle
    case checking
    case connected(accountName: String?)
    /// `detail` is the technical text for Show Details (#2292), `nil` when `message` says
    /// everything.
    case failed(message: String, detail: String? = nil)
}
