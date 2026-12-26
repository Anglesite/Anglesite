import Foundation
import AnglesiteCore

/// The shared "next step" for a thrown failure from a Cloudflare call (#2292), so the sheets
/// that talk to Cloudflare (Onion Routing, Domain Config Audit, Harden) can't drift apart. The
/// error itself goes only in a failure's `detail`, behind Show Details.
enum CloudflareFailureCopy {
    /// The next step when Cloudflare refuses the stored credential (401/403). A fresh sign-in
    /// asks for every permission Anglesite needs, so the step names the sign-in, never a token
    /// or a permission the owner can't pick by name (#2291). Cloudflare's reply stays in
    /// `detail`, behind Show Details.
    static var signInAgainStep: String {
        String(localized: "Your Cloudflare sign-in doesn't allow this. Sign out of Cloudflare in Settings, sign in again at the next Publish Site, then try again.")
    }

    /// - `.unauthorized`: `tokenStep`, which is ``signInAgainStep`` except where a flow has a
    ///   better way out (Buy a Domain's `DomainFailureCopy.registrarTokenStep`).
    /// - `.api`, or a 4xx other than 429: Cloudflare refused the request, and a retry fails the
    ///   same way, so point at its reason.
    /// - 429, 5xx, or an unreadable reply: worth another try.
    /// - anything else (no `CloudflareError`): a connection problem.
    static func nextStep(for error: any Error, tokenStep: String) -> String {
        nextStep(forCloudflare: error as? CloudflareError, tokenStep: tokenStep)
    }

    /// The same choice from an error already classified by the caller: `nil` means the error was
    /// not a `CloudflareError` (`HardenExecutor.ItemFailure.cloudflareError` and friends).
    static func nextStep(forCloudflare cause: CloudflareError?, tokenStep: String) -> String {
        switch cause {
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

/// Owner copy for what can fail *after* Apply in the Harden and Domain Config Audit sheets
/// (#2292): one plan item that Cloudflare didn't take, and the re-check that follows. The
/// executors keep the raw error as a string (`detail`) and its `CloudflareError`, if any, for
/// the next step.
enum CloudflareApplyFailure {
    /// Applying and re-checking both send the owner to sign in again (#2291).
    static var applyTokenStep: String { CloudflareFailureCopy.signInAgainStep }

    static var readTokenStep: String { CloudflareFailureCopy.signInAgainStep }

    /// One item that didn't apply. The row already names the change, so the copy doesn't repeat it.
    /// `oldRecordRemoved`: a DNS record replacement whose delete went through and whose add
    /// failed, so "didn't make this change" would be false (#2447 review). Check Again finds the
    /// record missing and offers to add it.
    static func item(error: String, cause: CloudflareError?, oldRecordRemoved: Bool = false) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.Failure(
            summary: OwnerPhrasing.compose(
                happened: oldRecordRemoved
                    ? String(localized: "Cloudflare removed the old record but didn't add the new one.")
                    : String(localized: "Cloudflare didn't make this change."),
                next: CloudflareFailureCopy.nextStep(forCloudflare: cause, tokenStep: applyTokenStep)),
            detail: error)
    }

    /// The re-read after Apply failed, so the sheet can't say what is left to fix. The changes
    /// listed as applied did apply; the copy says only that when there are some.
    static func recheck(error: String, cause: CloudflareError?, appliedCount: Int) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.Failure(
            summary: OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't check your domain again after the changes."),
                safe: appliedCount > 0 ? String(localized: "The changes listed as applied are in place.") : nil,
                next: CloudflareFailureCopy.nextStep(forCloudflare: cause, tokenStep: readTokenStep)),
            detail: error)
    }
}
