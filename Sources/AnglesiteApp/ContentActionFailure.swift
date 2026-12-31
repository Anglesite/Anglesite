import Foundation
import AnglesiteCore

/// Owner-facing copy for a failed content operation (#2292): create a page, post or entry, save a
/// link post, delete, duplicate, publish, unpublish, undo, and the Experiments variant steps.
///
/// The operation's `reason` is the full text the assistant also gets as a tool result. It can
/// hold a file path or a thrown error, so it goes only in `detail` (Show Details). The summary
/// uses the reason's `ContentFailureKind` to keep the one thing the owner can act on.
enum ContentActionFailure {
    enum Action: Equatable {
        case createPage, createPost, createEntry, createComponent, saveLinkPost
        case delete, duplicate, publish, unpublish, undo
        case createVariant, endExperiment
        case translate

        var happened: String {
            switch self {
            case .createPage: String(localized: "Anglesite couldn't create the page.")
            case .createPost: String(localized: "Anglesite couldn't create the post.")
            case .createEntry: String(localized: "Anglesite couldn't create the entry.")
            case .createComponent: String(localized: "Anglesite couldn't create the component.")
            case .saveLinkPost: String(localized: "Anglesite couldn't save the link post.")
            case .delete: String(localized: "Anglesite couldn't delete the item.")
            case .duplicate: String(localized: "Anglesite couldn't duplicate the item.")
            case .publish: String(localized: "Anglesite couldn't publish the post.")
            case .unpublish: String(localized: "Anglesite couldn't unpublish the post.")
            case .undo: String(localized: "Anglesite couldn't undo or redo the change.")
            case .createVariant: String(localized: "Anglesite couldn't create the variant page.")
            case .endExperiment: String(localized: "Anglesite couldn't finish ending the experiment.")
            case .translate: String(localized: "Anglesite couldn't save the translation.")
            }
        }

        /// What a failed attempt leaves alone, when that is known for every `.other` reason.
        /// Undo and ending an experiment can stop part-way, so they make no claim.
        var safe: String? {
            switch self {
            case .createPage, .createPost, .createEntry, .createComponent, .saveLinkPost:
                String(localized: "Your other content is unchanged.")
            case .delete: String(localized: "It is still in your site.")
            case .duplicate: String(localized: "The original is unchanged.")
            case .publish, .unpublish: String(localized: "The post is unchanged.")
            case .createVariant: String(localized: "Your page is unchanged.")
            case .translate: String(localized: "Your pages are unchanged.")
            case .undo, .endExperiment: nil
            }
        }

        /// What a not-found reason means for this action: the item acted on, or for the
        /// experiment steps, the page the step needs.
        var notFound: String {
            switch self {
            case .createVariant: String(localized: "The page to copy is no longer in your site.")
            case .endExperiment: String(localized: "The variant page is no longer in your site.")
            default: String(localized: "It is no longer in your site.")
            }
        }

        /// Whether the owner typed the name, so a name collision has a fix they can make.
        var ownerNamesIt: Bool {
            switch self {
            case .createPage, .createPost, .createEntry, .createComponent, .saveLinkPost: true
            default: false
            }
        }
    }

    static func failure(_ action: Action, reason: String, kind: ContentFailureKind) -> OwnerFacingCopy.Failure {
        let summary: String
        switch kind {
        case .alreadyExists where action.ownerNamesIt:
            summary = OwnerPhrasing.compose(
                happened: action.happened,
                safe: String(localized: "Something with that name already exists."),
                next: String(localized: "Give it a different name, then try again."))
        case .notFound:
            summary = OwnerPhrasing.compose(
                happened: action.happened,
                safe: action.notFound)
        case .savedButNotCommitted:
            // The file changed; only the history commit failed. The reason's own advice was to
            // try again in a moment.
            summary = OwnerPhrasing.compose(
                happened: String(localized: "The change is in your site, but Anglesite couldn't save it in your site's history."),
                next: String(localized: "Try again in a moment."))
        case .alreadyExists:
            // A collision on a name Anglesite chose (in practice the variant page's fixed route,
            // `/x/<experiment>/<variant>/`): a retry hits the same file, so no "Try again"
            // (#2448 review). The scaffold removes its own file when it fails part-way, so this is
            // a page that was there before.
            summary = OwnerPhrasing.compose(
                happened: action.happened,
                safe: String(localized: "A page for this variant is already in your site."))
        case .other:
            summary = OwnerPhrasing.compose(
                happened: action.happened,
                safe: action.safe,
                next: String(localized: "Try again."))
        }
        return OwnerFacingCopy.Failure(summary: summary, detail: reason)
    }

    /// A message with nothing behind it to show (the site or item went away before the call).
    static func plain(_ message: String) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.Failure(summary: message, detail: nil)
    }
}
