import Foundation
import AnglesiteCore

/// Owner-facing sentences for the failure kinds `OwnerPhrasing` (AnglesiteCore) classifies —
/// the app-side half of #1963 (decision D1): the primary surface talks about what happened to
/// the owner's *site*, and the raw git/npm/cf reason stays available as a technical
/// `detail` for a "Show Details" disclosure or the Debug pane. Kept here (not in AnglesiteCore) so
/// every sentence goes through `String(localized:)` and lands in the String Catalog.
///
/// Each entry point returns the owner sentence plus the technical detail together so a view
/// can't accidentally render one without having the other to hand.
///
/// A summary follows the three-part shape from Meridian's "When something goes wrong" (#2292):
/// what happened, what is safe, and the one next step — "Anglesite couldn't publish your
/// changes. Your edits are saved. Try again in a few minutes." It never holds codes, file paths,
/// or tool names; those go in `detail`, which `FailureDetailsView` shows under Show Details.
enum OwnerFacingCopy {
    /// A failure as the owner should see it: `summary` on the primary surface, `detail` behind
    /// the Show Details disclosure. `detail` is `nil` when the summary already says everything
    /// (e.g. a cancellation).
    struct Failure: Equatable {
        let summary: String
        let detail: String?
    }

    // MARK: Any thrown error (#2292)

    /// The general entry point for a `catch` block: the three owner sentences, already
    /// localized by the caller, plus the thrown `error` as the technical detail. Use this
    /// instead of quoting the error's own description in owner-facing text — that text can
    /// hold file paths, codes, and tool names.
    ///
    /// - Parameters:
    ///   - happened: What went wrong, in the owner's terms ("Anglesite couldn't rename this site.").
    ///   - safe: What is not affected, when the app knows it ("Your site is unchanged."). Leave
    ///     it out rather than guess.
    ///   - next: The one next step ("Try again."), when there is one.
    ///   - error: The thrown error. It goes only in `detail`.
    static func failure(_ happened: String, safe: String? = nil, next: String? = nil, error: (any Error)? = nil) -> Failure {
        Failure(
            summary: OwnerPhrasing.compose(happened: happened, safe: safe, next: next),
            detail: error.map(OwnerPhrasing.technicalDetail(for:)))
    }

    // MARK: Page inspector save

    /// A page inspector's save failed (#2292). The three inspector models (page metadata, typed
    /// entry, generic page) share this one message, so their words can't drift apart. The edits
    /// stay in the form for a retry (#2317); `error` goes only in `detail`.
    static func pageSaveFailure(_ error: any Error) -> Failure {
        failure(
            String(localized: "Anglesite couldn't save your changes to this page."),
            safe: String(localized: "Your published site is unchanged."),
            error: error)
    }

    // MARK: iCloud sync

    /// The sync badge/popover line for a `SyncScheduler.Status.failed(reason:)`.
    static func sync(reason: String) -> Failure {
        let summary: String
        switch OwnerPhrasing.syncKind(for: reason) {
        case .waitingForICloud:
            summary = String(localized: "Waiting for iCloud to finish copying this site's history.")
        case .nothingToSync:
            summary = String(localized: "Nothing to sync yet — this site has no saved changes.")
        case .unsavedEdits:
            summary = String(localized: "Sync will resume once this site's latest edits are saved into its history.")
        case .historyInUnexpectedState:
            summary = String(localized: "This site's history is in an unexpected state, so iCloud sync is paused. Your site on this Mac is unchanged.")
        case .couldNotCombineChanges:
            summary = String(localized: "Changes made on another Mac couldn't be combined with this one automatically. Your edits on this Mac are unchanged.")
        case .cloudCopyUnreadable:
            summary = String(localized: "The copy of this site's history in iCloud couldn't be read. Your site on this Mac is unchanged.")
        case .cloudWriteFailed:
            summary = String(localized: "Anglesite couldn't save this site's history to iCloud Drive. Your site on this Mac is unchanged, and sync tries again on its own.")
        case .cloudReadFailed:
            summary = String(localized: "Anglesite couldn't read this site's history from iCloud Drive. Your site on this Mac is unchanged, and sync tries again on its own.")
        case .unknown:
            summary = String(localized: "iCloud sync didn't finish. Your site on this Mac is unchanged.")
        }
        return Failure(summary: summary, detail: OwnerPhrasing.detail(reason: reason, exitCode: nil))
    }

    // MARK: Backup

    /// The backup drawer / notification line for a `BackupModel.Phase.failed`.
    static func backup(reason: String, exitCode: Int32?) -> Failure {
        let summary: String
        switch OwnerPhrasing.backupKind(for: reason) {
        case .notConnected:
            summary = String(localized: "This site isn't connected to an online backup yet. Set one up in the Website menu.")
        case .canceled:
            return Failure(summary: String(localized: "Backup canceled."), detail: nil)
        case .uploadFailed:
            summary = String(localized: "Anglesite couldn't send this site's changes to its online backup. Your site on this Mac is unchanged. Check your connection and your GitHub or Cloudflare sign-in, then try again.")
        case .recordFailed:
            summary = String(localized: "Anglesite couldn't save this site's changes into its history. Your edits are still on this Mac.")
        case .historyUnreadable:
            summary = String(localized: "Anglesite couldn't read this site's history. Your site on this Mac is unchanged.")
        case .unknown:
            summary = String(localized: "Backup didn't finish. Your site on this Mac is unchanged.")
        }
        return Failure(summary: summary, detail: OwnerPhrasing.detail(reason: reason, exitCode: exitCode))
    }

    // MARK: Publish / audit

    /// The deploy drawer / audit sheet / notification line for a failed publish or audit run.
    /// An unrecognized reason is shown as-is (most `DeployModel` reasons are already
    /// owner-phrased), with only the exit code moved out of the primary line.
    static func operation(reason: String, exitCode: Int32?) -> Failure {
        let detail = OwnerPhrasing.detail(reason: reason, exitCode: exitCode)
        switch OwnerPhrasing.operationKind(for: reason) {
        case .buildFailed:
            return Failure(summary: String(localized: "Anglesite couldn't build this site. Nothing was published, and your edits are saved. Check what you changed last, then try again."), detail: detail)
        case .buildInterrupted:
            return Failure(summary: String(localized: "Building this site was interrupted. Nothing was published, and your edits are saved. Try again."), detail: detail)
        case .publishRejected:
            return Failure(summary: String(localized: "Cloudflare didn't accept this publish. Your site online is unchanged, and your edits are saved. Try again in a few minutes. If that doesn't help, sign in again in Settings ▸ Hosting."), detail: detail)
        case .publishUnconfirmed:
            return Failure(
                summary: String(localized: "Anglesite couldn't confirm this publish went through — it may have already succeeded. Check again in a few minutes before trying once more."),
                detail: detail)
        case .publishInterrupted:
            return Failure(summary: String(localized: "Publishing was interrupted. Your edits are saved. Try again in a few minutes."), detail: detail)
        case .nameCheckUnavailable:
            return Failure(summary: String(localized: "Anglesite couldn't check if another site on your Cloudflare account has this site's name. Nothing was published, and your edits are saved. Check your internet connection and your Cloudflare sign-in, then publish again."), detail: detail)
        case .safetyCheckUnavailable:
            return Failure(summary: String(localized: "Anglesite's safety check couldn't run, so nothing was published. Your edits are saved. Try again. If that doesn't help, close the site and open it again."), detail: detail)
        case .siteCopyUnavailable:
            return Failure(summary: String(localized: "Anglesite couldn't get this site ready to build on this Mac. Nothing was published, and your edits are saved. Close the site and open it again. When its preview shows, try again."), detail: detail)
        case .cloudflareSetupFailed:
            return Failure(summary: String(localized: "Anglesite couldn't set up what this site needs on Cloudflare. Nothing was published, and your edits are saved. Try again in a few minutes. If that doesn't help, sign in again in Settings ▸ Hosting."), detail: detail)
        case .keysUnavailable:
            return Failure(summary: String(localized: "Anglesite couldn't get this site's keys from the Keychain on this Mac. Nothing was published, and your edits are saved. Publish again. If macOS asks to use your keychain, click Allow."), detail: detail)
        case .settingsUnavailable:
            return Failure(summary: String(localized: "Anglesite couldn't read or save this site's settings on this Mac. Nothing was published, and your edits are saved. Make sure that this Mac has free storage, then publish again."), detail: detail)
        case .siteNameUnusable:
            return Failure(summary: String(localized: "Cloudflare can't use the name that this site has there. Nothing was published, and your edits are saved."), detail: detail)
        case .featuresConflict:
            return Failure(summary: String(localized: "Anglesite can't publish this site's features together. Nothing was published, and your edits are saved. Turn off the feature that you turned on last, then publish again."), detail: detail)
        case .cloudflareSignInUnreadable:
            return Failure(summary: String(localized: "Anglesite couldn't read your Cloudflare sign-in. Your edits are saved. Sign in again in Settings ▸ Hosting."), detail: detail)
        case .cloudflareSignInNeeded:
            return Failure(summary: String(localized: "Anglesite needs you to sign in to Cloudflare. Nothing was published, and your edits are saved. Publish again to sign in."), detail: detail)
        case .cloudflareUnreachable:
            return Failure(summary: String(localized: "Anglesite couldn't reach Cloudflare. Nothing was published, and your edits are saved. Check your internet connection, then try again."), detail: detail)
        case .canceled:
            return Failure(summary: String(localized: "Canceled."), detail: nil)
        case .unknown:
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            // Only the exit code was hidden — surface it as the detail so it isn't lost.
            return Failure(summary: trimmed, detail: detail == trimmed ? nil : detail)
        }
    }

    // MARK: Preview (#2292)

    /// The preview pane's line for a `SiteRuntimeState.failed` message. The message is technical
    /// (a container error, a Cloudflare reply, a developer hint), so it goes only in `detail`;
    /// an unrecognized message is shown as-is, like `operation(reason:exitCode:)`'s `.unknown`.
    static func preview(message: String) -> Failure {
        let safe = String(localized: "Your site is unchanged.")
        let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary: String
        switch OwnerPhrasing.previewKind(for: message) {
        case .unknown:
            return Failure(summary: detail, detail: nil)
        case .notConnected:
            return Failure(summary: String(localized: "Connect a Cloudflare account to preview this site."), detail: nil)
        case .virtualizationUnavailable:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "This Mac can't run a local preview."),
                safe: safe)
        case .runtimeUnavailable, .blockedByOrganization:
            // Nothing on the Mac gives the second kind.
            summary = OwnerPhrasing.compose(
                happened: String(localized: "This Mac can't run the preview."),
                safe: safe)
        case .imageMissing:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't start the preview, because part of Anglesite is missing."),
                safe: safe,
                next: String(localized: "Reinstall Anglesite, then try again."))
        case .couldNotLoadSite:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't load this site into the preview."),
                safe: safe,
                next: String(localized: "Try again."))
        case .previewOutOfDate:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't connect to the preview."),
                safe: safe,
                next: String(localized: "Update Anglesite, then try again."))
        case .networkingStuck:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't start the preview, because this Mac's preview networking is stuck."),
                safe: safe,
                next: String(localized: "Choose Restart Networking & Retry. If that doesn't help, quit other apps that run virtual machines, or restart your Mac."))
        case .partsDontFit:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "The preview can't start, because parts of this site need different versions of the same add-on."),
                safe: safe)
        case .signInRejected:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Cloudflare didn't accept your sign-in, so the preview can't start."),
                safe: safe,
                next: String(localized: "Sign in again in Settings."))
        case .cloudflareUnreachable:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't reach Cloudflare to start the preview."),
                safe: safe,
                next: String(localized: "Check your connection, then try again."))
        case .couldNotStart, .imageDownloadFailed:
            // The Mac app never downloads its image (it ships in the bundle), so the second kind
            // is here only to keep the switch exhaustive.
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't start the preview."),
                safe: safe,
                next: String(localized: "Try again."))
        }
        return Failure(summary: summary, detail: detail)
    }

    // MARK: Safety check (pre-deploy gate)

    /// One safety-check finding as the blocked-publish sheet shows it (#2211). `title` names what
    /// was found and `consequence` says what publishing it would do, both in the owner's terms;
    /// `page` is the visitor-facing address it's on, when it's on a page. The scan's own wording
    /// (message, suggested fix, file path) is technical — it names `dist/`, `_headers`,
    /// `.gitignore` — so it goes in `detail`, behind the sheet's Show Details disclosure (D1).
    struct GateFinding: Equatable {
        let title: String
        let consequence: String
        let page: String?
        let detail: String?
        /// What "Show the Page" marks on the page, for a finding that is page text (#2306).
        var reveal: FindingReveal? = nil
        /// The repair the sheet offers, when the scan says the app may make one (#2306).
        var repair: FindingRepair? = nil
    }

    /// The owner-facing reading of a blocker the pre-deploy scan reported.
    static func gate(_ failure: PreDeployCheck.ScanFailure) -> GateFinding {
        let title: String
        let consequence: String
        switch failure.category {
        case .piiEmail:
            title = String(localized: "A personal email address")
            consequence = String(localized: "Anyone visiting your site could read it, and spammers collect addresses like this.")
        case .piiPhone:
            title = String(localized: "A phone number")
            consequence = String(localized: "Anyone visiting your site could read it.")
        case .piiSSN:
            title = String(localized: "A Social Security number")
            consequence = String(localized: "Anyone visiting your site could read it and use it to steal an identity.")
        case .exposedToken:
            title = String(localized: "A password or access key")
            consequence = String(localized: "Anyone who found it could use it to get into your accounts.")
        case .thirdPartyScript:
            title = String(localized: "Tracking code from another company")
            consequence = String(localized: "It would share what your visitors do on your site with that company.")
        case .keystaticRoute:
            title = String(localized: "Your editing pages")
            consequence = String(localized: "The pages you use to edit your site would be open to everyone.")
        case .cspMisconfigured:
            title = String(localized: "Missing protection against harmful code")
            consequence = String(localized: "Your site would lose the protection that stops other sites' code from running on your pages.")
        case .embedMediaHotlink:
            title = String(localized: "Media loaded from another service")
            consequence = String(localized: "Embedded media would load straight from that service, which can track your visitors and may stop working if it's removed there.")
        case .wellKnownCollision:
            title = String(localized: "Two files for the same special address")
            consequence = String(localized: "Apps and other sites look for this address, and with two files there, neither can be relied on.")
        case .anglesiteConfigInvalid:
            title = String(localized: "Your site's settings can't be read")
            consequence = String(localized: "Anglesite can't check your site safely until its settings can be read.")
        case .restrictedContentInSource, .restrictedContentInDist:
            title = String(localized: "Content you limited to certain people")
            consequence = String(localized: "It would be visible to everyone, not just the people you chose.")
        case .envFileInHistory:
            // #2350: the file isn't in the current files any more, but earlier saved versions
            // that a normal backup or publish would send still hold it.
            title = String(localized: "Passwords or keys in earlier versions")
            consequence = String(localized: "Earlier saved versions of your site hold a settings file that can contain passwords or keys. Sending your site the usual way would send those versions too.")
        case .sharedFile:
            title = String(localized: "A file that your team can't get")
            consequence = String(localized: "Its name or its size doesn't work on every computer of your team, so their copies would stop getting changes.")
        case .appOwnedScriptRestored:
            // #1958: the scan's own message is already owner-phrased ("your safety check had been
            // changed; it's been restored"), so it leads; only the file paths stay in detail.
            title = String(localized: "Safety check restored")
            consequence = failure.message
        case .other:
            title = String(localized: "Something that shouldn't go public")
            consequence = String(localized: "The safety check found a problem it can't describe more simply. Show Details says what it found.")
        }
        let detail = failure.category == .appOwnedScriptRestored
            ? gateDetail(message: nil, detail: failure.detail, remediation: failure.remediation, file: nil)
            : gateDetail(message: failure.message, detail: failure.detail, remediation: failure.remediation, file: failure.file, location: failure.location)
        let page = failure.file.flatMap(PreDeployCheck.pageAddress(forPublishedFile:))
        let reveal = FindingReveal(category: failure.category, location: failure.location)
        return GateFinding(
            title: title,
            consequence: consequence,
            page: page,
            detail: detail,
            reveal: reveal,
            repair: FindingRepair(fix: failure.fix, file: failure.file, page: page, reveal: reveal)
        )
    }

    /// The owner-facing reading of an advisory the pre-deploy scan reported. Warnings never block,
    /// so `consequence` says what the visitor or owner would notice, not why publishing stopped.
    static func gate(_ warning: PreDeployCheck.ScanWarning) -> GateFinding {
        let title: String
        let consequence: String
        switch warning.category {
        case .missingOgImage:
            title = String(localized: "No picture for link previews")
            consequence = String(localized: "When someone shares a page, it will appear without a picture.")
        case .maintenanceOverdue:
            title = String(localized: "Routine upkeep is overdue")
            consequence = String(localized: "Some of your site's regular checkups haven't run for a while.")
        case .seoCritical:
            title = String(localized: "Hard for search engines to list")
            consequence = String(localized: "A page is missing something search engines need in order to show it.")
        case .seoWarning:
            title = String(localized: "Could be easier to find in search")
            consequence = String(localized: "A page is missing something that helps search engines describe it.")
        case .orphanedRoute:
            title = String(localized: "A page nothing links to")
            consequence = String(localized: "Visitors can only reach it if they already know its address.")
        case .mixedContent:
            title = String(localized: "Something loads without protection")
            consequence = String(localized: "Part of a page loads over an unprotected connection, so browsers may block it or warn visitors.")
        case .sriMissing:
            title = String(localized: "Unchecked code from another service")
            consequence = String(localized: "A file loaded from another service isn't checked for tampering before it runs.")
        case .externalLinkRel:
            title = String(localized: "Links to other sites need a safety setting")
            consequence = String(localized: "A link that opens in a new tab could let the other site change your page.")
        case .missingSecurityArtifact, .securityTxtIssue:
            title = String(localized: "Security contact details need attention")
            consequence = String(localized: "People who find a security problem on your site may not know how to tell you.")
        case .mtaStsIssue:
            title = String(localized: "Email protection needs attention")
            consequence = String(localized: "A setting that protects email sent to your address isn't working.")
        case .thirdPartyScript:
            title = String(localized: "Tracking code from another company")
            consequence = String(localized: "It shares what your visitors do on your site with that company.")
        case .wellKnownArtifact:
            title = String(localized: "A special file was left out")
            consequence = String(localized: "A file that apps and other sites look for won't be published.")
        case .typographySource:
            // #2557: only when the owner turned the check on. Nothing is wrong on the site, so
            // the copy says what visitors already see and what the button changes.
            title = String(localized: "Plain quotes in your writing")
            consequence = String(localized: "Visitors already see curly quotes and proper dashes, because your site fixes punctuation when it's published. Fix Punctuation changes your file too, so it matches what visitors see.")
        case .other:
            title = String(localized: "Worth a look")
            consequence = String(localized: "The safety check noticed something that may need attention. Show Details says what it found.")
        }
        let page = warning.file.flatMap(PreDeployCheck.pageAddress(forPublishedFile:))
        return GateFinding(
            title: title,
            consequence: consequence,
            page: page,
            detail: gateDetail(message: warning.message, detail: warning.detail, remediation: warning.remediation, file: warning.file, location: warning.location),
            // An advisory's repair (#2557): today only Fix Punctuation, built only from what the
            // scan said it may repair, like a blocker's.
            repair: FindingRepair(fix: warning.fix, file: warning.file, page: page, reveal: nil)
        )
    }

    /// The scan's technical wording, one line per field, for the Show Details disclosure. `nil` when
    /// the scan gave nothing beyond the category.
    /// With a `location` (#2306), the file line also says where in the file, with the scan's
    /// masked excerpt.
    private static func gateDetail(
        message: String?, detail: String?, remediation: String?, file: String?,
        location: PreDeployCheck.Location? = nil
    ) -> String? {
        let place = location.map { $0.detailLine(file: file) } ?? file
        let lines = [message, detail, remediation, place]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var seen = Set<String>()
        let unique = lines.filter { seen.insert($0).inserted }
        return unique.isEmpty ? nil : unique.joined(separator: "\n")
    }

    // MARK: Site not yet published

    /// The guard line for anything that needs the site's public address before the first
    /// publish (moderation, communities, the reader). One sentence, so the sites can't drift.
    static var noPublicAddressYet: String {
        String(localized: "This site has no public address yet. Publish it once first.")
    }

    // MARK: Cloudflare account (domain tools)

    /// "This address isn't on the owner's Cloudflare account" (#2291) — shared by every domain
    /// tool (Domain, Harden, AI Search, Onion Routing, Domain Config Audit, email security) so
    /// they no longer each carry their own "Zone not found… Zone Read permission" copy. The
    /// technical reading goes in `detail`, for the sheet's Details disclosure (D1, #1963).
    ///
    /// A step that can say what is safe (Harden, Domain Config Audit, Onion Routing) passes it
    /// as `safe`, and it goes between what happened and the next step. All callers share this
    /// one source, so their words and detail can't drift apart.
    static func addressNotOnAccount(_ domain: String, safe: String? = nil) -> Failure {
        Failure(
            summary: OwnerPhrasing.compose(
                happened: String(localized: "Anglesite can't find \(domain) in your Cloudflare account."),
                safe: safe,
                next: String(localized: "Check the spelling. If the address is new, add it to Cloudflare first. If it's in another Cloudflare account, sign in to that account in Settings ▸ Hosting.")),
            detail: "No Cloudflare zone named \"\(domain)\" is visible to the stored API token (zone lookup returned nothing). The token needs Zone:Read on that zone.")
    }

    /// A `CloudflareError` from a domain or account tool (#2291), as the owner should see it.
    /// The owner can't change token permissions by name, so an unauthorized reply asks for a
    /// fresh sign-in, which requests the permissions Anglesite needs. Cloudflare's own wording
    /// and the HTTP status stay in `detail`.
    static func cloudflare(_ error: CloudflareError) -> Failure {
        switch error {
        case .unauthorized:
            return Failure(
                summary: CloudflareFailureCopy.signInAgainStep,
                detail: "Cloudflare API: 401/403 — the API token is invalid, expired, or missing a permission this action needs.")
        case .http(let status):
            return Failure(
                summary: String(localized: "Cloudflare didn't answer as expected. Try again in a few minutes."),
                detail: "Cloudflare API: HTTP \(status).")
        case .api(let message):
            return Failure(
                summary: String(localized: "Cloudflare refused the request. Try again in a few minutes."),
                detail: "Cloudflare API error: \(message)")
        case .malformedResponse:
            return Failure(
                summary: String(localized: "Cloudflare sent a reply Anglesite couldn't read. Try again in a few minutes."),
                detail: "Cloudflare API: the response couldn't be decoded.")
        }
    }

    /// A summary with no technical detail — for a failure Anglesite already describes fully.
    static func plain(_ summary: String) -> Failure {
        Failure(summary: summary, detail: nil)
    }

    // MARK: Backup success

    /// "Backed up to GitHub" — the destination as the owner knows it, never the remote URL or
    /// the branch name.
    static func backupDestination(remote: String) -> String {
        OwnerPhrasing.backupDestinationLabel(remote: remote)
    }
}
