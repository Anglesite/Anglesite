import Foundation
import AnglesiteCore

/// Owner copy for an integration setup that stopped (#2292). The localized twin of
/// `SetupIntegrationArguments.failureReply(for:)`, which the chat tool and Siri use in English.
/// The step's technical `detail` goes under Show Details, never in this text.
enum IntegrationProblemCopy {
    static func text(for problem: IntegrationScaffolder.SetupProblem) -> String {
        switch problem {
        case .couldNotWriteFiles:
            return String(localized: "Anglesite couldn't save the files for this integration. Setting it up again is safe. Check that your Mac has free space, then try again.")
        case .placeNotFound:
            // See `SetupIntegrationArguments.failureReply(for:)`: nothing changed, and a plain
            // retry fails the same way.
            return String(localized: "Anglesite couldn't find the place for this integration in your site, so it didn't change anything. This can happen after a page was edited by hand. Undo that edit, then try again.")
        case .pageNotFound:
            return String(localized: "Anglesite couldn't add this to your home page, because your site doesn't have Anglesite's own home page. It didn't change anything. Choose another style, if there is one, then try again.")
        case .couldNotSaveSettings:
            return String(localized: "Anglesite added the integration but couldn't save your site's settings. Setting it up again is safe. Try again.")
        case .siteNotFound:
            return String(localized: "Anglesite couldn't find this site, so it didn't change anything. Open the site in Anglesite, then try again.")
        case .noResult:
            return String(localized: "Anglesite couldn't confirm that setup finished. Setting it up again is safe. Try again.")
        }
    }
}
