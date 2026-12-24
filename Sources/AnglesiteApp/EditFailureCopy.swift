import Foundation
import AnglesiteCore

/// Owner copy for an edit the router didn't apply (#2292). `EditReply.message` can be a raw Swift
/// error or the preview server's English prose, so this switches on `EditReply.failureKind` and
/// keeps the message only as `detail`, for Show Details or the Debug pane.
enum EditFailureCopy {
    /// What the edit was changing, for the "what is safe" sentence.
    enum Subject {
        /// A component in the Component Editor.
        case component
        /// A page in the preview (an image drop, for example).
        case page
    }

    static func failure(_ reply: EditReply, subject: Subject) -> OwnerFacingCopy.Failure {
        let detail = reply.technicalDetail
        let unchanged = switch subject {
        case .component: String(localized: "Your component is unchanged.")
        case .page: String(localized: "Your page is unchanged.")
        }
        let summary: String
        switch reply.failureKind ?? .refused {
        case .setAside:
            // The router wrote this message for the owner (#2251): not saved, a copy kept, the
            // page put back. Its technical side is already in the Debug pane.
            return OwnerFacingCopy.Failure(
                summary: reply.message ?? String(localized: "Anglesite couldn't make this change. Try again."),
                detail: nil)
        case .canceled:
            // The router can be cancelled during the call, so make no "unchanged" claim.
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite stopped before it finished this change."),
                next: String(localized: "Try again."))
        case .stale:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "This changed in another app, so Anglesite didn't make the change."),
                next: String(localized: "Make the change again."))
        case .notSaved:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite made the change in the preview but couldn't save it."),
                safe: String(localized: "Your saved site is unchanged."),
                next: String(localized: "Try the change again."))
        case .previewOutOfDate:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't make this change because this site's preview needs an update."),
                safe: unchanged,
                next: String(localized: "Update Anglesite, then try again."))
        case .previewNotRunning:
            // Nothing was sent, so the page is unchanged (#2464 review).
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Your site's preview isn't running yet, so Anglesite didn't make the change."),
                safe: unchanged,
                next: String(localized: "Wait until the preview shows your site, then try again."))
        case .previewUnreachable:
            // The call threw, so the router can't tell whether the edit landed.
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite lost its connection to your site's preview, so it can't tell whether the change was made."),
                next: String(localized: "Wait until the preview shows your site. Then check the change, and try again if it isn't there."))
        case .nameTaken:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "A component with that name already exists, so Anglesite didn't make the change."),
                safe: unchanged,
                next: String(localized: "Choose another name."))
        case .usesOuterValues:
            // The same part fails every time, so there is no next step to offer.
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite can't move this part into its own component because it uses values from the rest of the component."),
                safe: unchanged)
        case .nestsItself:
            // The same insert fails every time in this place, so the next step names another one.
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite didn't add this here, because it already uses this component, and a component can't contain itself."),
                safe: unchanged,
                next: String(localized: "Add it to a different component or page."))
        case .invalidValue:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't use that value."),
                safe: unchanged,
                next: String(localized: "Check the value, then try again."))
        case .ambiguous:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't tell which part to change."),
                safe: unchanged,
                next: String(localized: "Select a smaller part, then try again."))
        case .refused:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't make this change."),
                safe: unchanged,
                next: String(localized: "Try again."))
        }
        return OwnerFacingCopy.Failure(summary: summary, detail: detail)
    }
}
