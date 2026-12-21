import Foundation
import AnglesiteCore

/// Owner copy for a failed design apply (#2292): the Apply a Theme wizard and the design
/// interview both write through `DesignApplyService`, which returns a `DesignApplyError`. Before
/// this, both views printed `String(describing: error)` — a raw Swift enum dump with file paths.
/// Each case gets the three-part shape (what happened, what is safe, the next step); the paths
/// and the underlying reason go in `detail`, under Show Details.
enum DesignApplyFailure {
    /// Which surface applied the design: it sets the noun ("theme" or "design") and the next step,
    /// because the two surfaces have different ways to try again.
    enum Surface {
        /// Website ▸ Apply a Theme… — after a failed apply the wizard shows only Cancel.
        case themeWizard
        /// The design interview — Apply This Design stays on screen after a failure.
        case designInterview
        /// Website ▸ Design Settings… (#2555) — the form and its Save button stay on screen.
        case designSettings
    }

    static func failure(_ error: DesignApplyError, surface: Surface) -> OwnerFacingCopy.Failure {
        switch error {
        case .missingGlobalCSS, .missingRootBlock:
            let detail: String
            if case .missingGlobalCSS = error {
                detail = "src/styles/global.css could not be read. (DesignApplyError.missingGlobalCSS)"
            } else {
                detail = "src/styles/global.css has no top-level :root { } block. (DesignApplyError.missingRootBlock)"
            }
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: surface == .themeWizard
                        ? String(localized: "Anglesite couldn't find where your site keeps its colors and fonts, so it didn't apply the theme.")
                        : String(localized: "Anglesite couldn't find where your site keeps its colors and fonts, so it didn't apply the design."),
                    safe: String(localized: "Your site is unchanged."),
                    next: undoThenTryAgain(surface)),
                detail: detail)

        case .writeFailed(let message, let partiallyWritten) where partiallyWritten.isEmpty:
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: surface == .themeWizard
                        ? String(localized: "Anglesite couldn't save the theme.")
                        : String(localized: "Anglesite couldn't save the design."),
                    safe: String(localized: "Your site is unchanged."),
                    next: tryAgain(surface)),
                detail: message)

        case .writeFailed(let message, let partiallyWritten):
            // The CSS is written first, so some of the site *has* changed: no safe clause.
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: surface == .themeWizard
                        ? String(localized: "Anglesite applied only part of the theme, then stopped.")
                        : String(localized: "Anglesite applied only part of the design, then stopped."),
                    next: finish(surface)),
                detail: message + "\nAlready written: " + partiallyWritten.joined(separator: ", "))
        }
    }

    /// The freedesignmd.com catalog couldn't be loaded. Nothing was written yet, and Back then
    /// Continue loads it again (the model clears the old failure first).
    static func fetchFailure(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't load the designs from freedesignmd.com."),
            safe: String(localized: "Your site is unchanged."),
            next: String(localized: "Check that your Mac is online, then click Back and Continue to try again. You can also pick a built-in theme instead."),
            error: error)
    }

    private static func tryAgain(_ surface: Surface) -> String {
        switch surface {
        case .themeWizard:
            return String(localized: "Click Cancel, then choose Website ▸ Apply a Theme… to try again.")
        case .designInterview:
            return String(localized: "Click Apply This Design to try again.")
        case .designSettings:
            return String(localized: "Your changes are still in the form. Click Save to try again.")
        }
    }

    private static func undoThenTryAgain(_ surface: Surface) -> String {
        switch surface {
        case .themeWizard:
            return String(localized: "If your site was edited outside Anglesite, undo that change. Then click Cancel and choose Website ▸ Apply a Theme… to try again.")
        case .designInterview:
            return String(localized: "If your site was edited outside Anglesite, undo that change. Then click Apply This Design to try again.")
        case .designSettings:
            return String(localized: "If your site was edited outside Anglesite, undo that change. Then click Save to try again.")
        }
    }

    private static func finish(_ surface: Surface) -> String {
        switch surface {
        case .themeWizard:
            return String(localized: "Apply the theme again to finish: click Cancel, then choose Website ▸ Apply a Theme….")
        case .designInterview:
            return String(localized: "Click Apply This Design again to finish.")
        case .designSettings:
            return String(localized: "Click Save again to finish.")
        }
    }
}
