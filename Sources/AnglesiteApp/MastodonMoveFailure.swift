import AnglesiteCore

/// Owner-facing words for everything that can go wrong in the Move from Mastodon assistant
/// (Website ▸ Move from Mastodon…, #2671; #2292): what happened, what is safe, and the one next
/// step. A server's own words go only in `detail` (Show Details).
enum MastodonMoveFailure {
    /// - Parameters:
    ///   - failure: What the assistant reported.
    ///   - oldHandle: The old account as `@name@host`, once it is known.
    ///   - siteHandle: The site's own handle, once the site has an address.
    static func copy(
        for failure: MastodonMoveModel.Failure, oldHandle: String?, siteHandle: String?
    ) -> OwnerFacingCopy.Failure {
        let old = oldHandle ?? String(localized: "your old account")
        let site = siteHandle ?? String(localized: "your site")
        let nothingChanged = String(localized: "Nothing has changed on your site or your old account.")
        let notMoved = String(localized: "Your old account hasn't moved, and your followers are safe.")
        return switch failure {
        case .accountNotFound(let handle, let detail):
            words(
                String(localized: "Anglesite couldn't find “\(handle)”."),
                next: String(localized: "Check the handle. It has two parts, like @you@mastodon.social."), detail: detail)
        case .signInNotOffered(let server):
            words(
                String(localized: "\(server) doesn't let Anglesite sign in."), safe: nothingChanged,
                next: String(localized: "Use the exported file below instead."))
        case .wrongAccount(let signedInAs):
            words(
                String(localized: "You signed in as \(signedInAs), not as the account you entered."), safe: nothingChanged,
                next: String(localized: "On your old server, sign in to the right account. Then try again."))
        case .oldAccountUnreadable(let detail):
            words(
                String(localized: "Anglesite couldn't read your old account."), safe: nothingChanged,
                next: String(localized: "Try again in a few minutes."), detail: detail)
        case .noAccountsInFile:
            words(
                String(localized: "Anglesite found no accounts in that file."),
                next: String(localized: "On your old server's Data export page, download the file next to Follows."))
        case .siteNotPublished:
            words(
                String(localized: "Your site isn't online yet, so there is no place to move to."),
                next: String(localized: "Publish your site, then come back here."))
        case .hostNotSupported:
            words(
                String(localized: "This site's host can't receive followers."),
                next: String(localized: "To move from Mastodon, publish this site on Cloudflare."))
        case .notSaved(let detail):
            words(
                String(localized: "Anglesite couldn't save the move on this Mac."), safe: notMoved,
                next: String(localized: "Try again."), detail: detail)
        case .pictureUnavailable(let detail):
            words(
                String(localized: "Anglesite couldn't copy the pictures from your old profile."), safe: notMoved,
                next: String(localized: "Try again, or turn off Copy my profile."), detail: detail)
        case .publishFailed(let summary, let detail):
            .init(summary: summary, detail: detail)
        case .handleNotFound:
            words(
                String(localized: "Other servers can't find \(site) yet."), safe: notMoved,
                next: String(localized: "A new handle can take a few minutes. Wait, then publish again."))
        case .siteCannotAcceptFollows(let detail):
            words(
                String(localized: "Your site can't accept followers yet."), safe: notMoved,
                next: String(localized: "Publish again."), detail: detail)
        case .oldAccountNotListed:
            words(
                String(localized: "Your live site doesn't list \(old) as your old account yet."), safe: notMoved,
                next: String(localized: "Publish again. If you see this message again, your site is from an older version of Anglesite and can't take the move yet."))
        case .keyRefused:
            words(
                String(localized: "Your live site doesn't recognize this Mac."),
                next: String(localized: "Publish your site from this Mac, then try again."))
        case .movedElsewhere(let other):
            words(
                String(localized: "\(old) already moved to another account."),
                next: String(localized: "On your old server, cancel that move first. Mastodon can make you wait 30 days before you move again."),
                detail: other)
        case .oldServerUnreachable(let detail):
            words(
                String(localized: "Your old server doesn't answer."), safe: notMoved,
                next: String(localized: "Try again in a few minutes."), detail: detail)
        case .followsStopped(let detail):
            words(
                String(localized: "Anglesite stopped following your accounts for now."),
                safe: String(localized: "Your place in the list is saved."),
                next: String(localized: "Anglesite tries again by itself. You can also try now."), detail: detail)
        }
    }

    /// A publish's result in the assistant's terms. The assistant has no sheets of its own for a
    /// publish that needs an answer, so it sends the owner to Publish Site, which has.
    ///
    /// - Parameter result: `nil` when the window no longer shows the site.
    static func outcome(of result: DeployCommand.Result?) -> MastodonMoveModel.PublishOutcome {
        switch result {
        case .succeeded:
            return .published
        case .failed(let reason, let exitCode):
            let failure = OwnerFacingCopy.operation(reason: reason, exitCode: exitCode)
            return .failed(summary: failure.summary, detail: failure.detail)
        case .blocked, .workerNameConflict, .domainConfigDrift, nil:
            let failure = words(
                String(localized: "Your site has a question for you before it can publish."),
                safe: String(localized: "Your old account hasn't moved, and your followers are safe."),
                next: String(localized: "Close this window, choose Publish Site, then come back here."))
            return .failed(summary: failure.summary, detail: nil)
        }
    }

    private static func words(
        _ happened: String, safe: String? = nil, next: String, detail: String? = nil
    ) -> OwnerFacingCopy.Failure {
        .init(summary: OwnerFacingCopy.failure(happened, safe: safe, next: next).summary, detail: detail)
    }
}
