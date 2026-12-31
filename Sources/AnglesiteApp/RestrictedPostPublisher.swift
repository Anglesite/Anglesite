// Sources/AnglesiteApp/RestrictedPostPublisher.swift
import Foundation
import AnglesiteCore
import AnglesiteIOS

/// The composer-facing outcome of a create attempt — deliberately smaller than
/// `ContentCreateResult`: the sheet only needs to know whether to dismiss or show an error,
/// never a created file's path/identifier (that bookkeeping is `SiteContentActions`'s own concern,
/// already handled before this value is returned). See design doc §5.4 for why this isn't a new
/// `ContentCreateResult` case.
enum ComposerCreateOutcome: Equatable {
    case success
    case siteNotFound
    /// An owner sentence with nothing behind it (the restricted-post path's own messages).
    case failed(reason: String)
    /// A failure as owner copy, with the technical reason under Show Details (#2292): a public
    /// post's `ContentCreateResult` failure, or a restricted post's Micropub failure.
    case contentFailed(OwnerFacingCopy.Failure)
}

/// Publishes a new restricted (`visibility: contacts`) post straight to the site's Micropub
/// endpoint — the Mac composer's only Micropub-write path today (#1566); everything else on Mac
/// still writes through `NativeContentOperations`. Uses ``MicropubSessionResolver`` (the same
/// resolution `TypedEntryEditorModel`'s CMS-mode save path uses) so both stay unit-testable
/// without a real Keychain/network.
struct RestrictedPostPublisher {
    private let makeMicropubClient: MicropubSessionResolver.Factory

    init(makeMicropubClient: @escaping MicropubSessionResolver.Factory = MicropubSessionResolver.defaultFactory()) {
        self.makeMicropubClient = makeMicropubClient
    }

    /// Whether this site has a resolvable Micropub session right now — gates the composer's
    /// "Restricted" visibility option (design §5.1).
    func isAvailable(siteID: String, sourceDirectory: URL) async -> Bool {
        await makeMicropubClient(siteID, sourceDirectory) != nil
    }

    /// Creates a restricted post directly via Micropub — never touches `Source/` or git.
    func createPost(title: String, body: String, siteID: String, sourceDirectory: URL) async -> ComposerCreateOutcome {
        guard let client = await makeMicropubClient(siteID, sourceDirectory) else {
            return .failed(reason: String(localized: "This site isn't connected for restricted posts. Connect it from Website ▸ Connect Site first."))
        }
        let post = MicropubPost.entry(title: title, content: body, status: .published, visibility: .contacts)
        do {
            _ = try await client.create(post)
            return .success
        } catch let error as MicropubError where error.requiresReauthorization {
            return .failed(reason: String(localized: "Sign in again to publish restricted posts on this site."))
        } catch let error as MicropubError {
            return .contentFailed(Self.failure(for: error))
        } catch {
            return .contentFailed(OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't publish this post."),
                safe: String(localized: "Your post is still in this window."),
                next: String(localized: "Try again."),
                error: error))
        }
    }

    /// The owner copy for each `MicropubFailureKind` (#2292): what happened, what is safe, the
    /// next step — with the HTTP status and the site's answer only in `detail`. The iPhone
    /// composer words the same kinds for its own screen; the classification is shared in
    /// `AnglesiteCore` so the two can't disagree about what an error means.
    static func failure(for error: MicropubError) -> OwnerFacingCopy.Failure {
        let safe = String(localized: "Your post is still in this window.")
        let summary: String
        switch error.failureKind {
        case .declined:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Your site didn't accept this post."),
                safe: safe,
                next: String(localized: "Check the post, then try again."))
        case .unconfirmed:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't confirm that your site published this post."),
                safe: safe,
                next: String(localized: "Check your site's posts before you publish it again."))
        case .serverTrouble:
            // A 5xx can come after the site stored the post, so don't promise it didn't.
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Your site's server had a problem."),
                safe: safe,
                next: String(localized: "In a few minutes, check your site's posts before you publish it again."))
        case .unreachable:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't reach your site."),
                safe: safe,
                next: String(localized: "Check your connection, then try again."))
        case .signingUnavailable:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "This Mac couldn't sign the request, so nothing was sent to your site."),
                safe: safe,
                // A retry with the same key fails the same way; connecting again makes a new key.
                next: String(localized: "Connect this site again from Website ▸ Connect Site, then try again."))
        case .noMediaEndpoint:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Your site can't take photos yet."),
                safe: safe)
        case .signInRequired:
            summary = String(localized: "Sign in again to publish restricted posts on this site.")
        }
        return OwnerFacingCopy.Failure(summary: summary, detail: error.technicalDetail)
    }
}
