import Foundation
import AnglesiteCore

/// The New Site and New Community wizards' owner copy for each `SiteScaffolder.ScaffoldProblem`
/// (#2292). A warning row says what is missing from the new site and, where it matters, what
/// that means; a failure says what happened, what is safe, and the next step. The step's own
/// `detail` (a file path, a script's stderr, an error type) goes under Show Details.
enum ScaffoldProblemCopy {
    static func text(for problem: SiteScaffolder.ScaffoldProblem) -> String {
        switch problem {
        case .updateTrackingOff:
            return String(localized: "Anglesite can't keep this site's add-ons up to date automatically.")
        case .historyNotStarted:
            return String(localized: "Anglesite couldn't start this site's change history, so the preview might not start.")
        case .firstSaveSkipped:
            return String(localized: "Anglesite couldn't save the first version of this site, so the preview might not start.")
        case .creditsNotWritten:
            return String(localized: "The list of open-source credits wasn't added to this site.")
        case .themeNotApplied:
            return String(localized: "Your theme wasn't fully applied, so parts of the site use the default look.")
        case .noThemes:
            return String(localized: "No themes were available, so the site uses the default look.")
        case .homepageNotWritten:
            return String(localized: "Your homepage text wasn't added. You can add it after the site opens.")
        case .starterNotAdded:
            return String(localized: "The first pages for your kind of site weren't added, so the site starts with a blank page.")
        case .logoNotAdded:
            return String(localized: "Your logo wasn't added. You can add it after the site opens.")
        case .publishSettingsNotWritten:
            return String(localized: "This site's publishing settings weren't saved, so publishing might not work.")
        case .siteSettingsNotWritten:
            return String(localized: "This site's name and description weren't saved.")
        case .heroImageNotAdded:
            return String(localized: "Your homepage image wasn't added.")
        case .couldNotCreateFile:
            return String(localized: "Anglesite couldn't start creating the site. Nothing was added to your list of sites. Try again.")
        case .couldNotCopyTemplate:
            return String(localized: "Anglesite couldn't copy the starter files into the site. Nothing was added to your list of sites. Try again.")
        case .couldNotSetUpEmDash:
            return String(localized: "Anglesite couldn't set up the site for EmDash. Nothing was added to your list of sites. Try again.")
        case .couldNotConnectEmDash:
            return String(localized: "Anglesite couldn't connect the site to your EmDash install. Nothing was added to your list of sites. Try again.")
        case .couldNotAddToList:
            // The package exists on disk; only the registry write failed.
            return String(localized: "The site was created, but Anglesite couldn't add it to your list of sites. Open it with File ▸ Open Site.")
        }
    }

    /// The progress rows to show: every step, except a warning whose problem an earlier row
    /// already shows. Two theme steps that both fail, for example, give one "theme" row. Every
    /// detail stays under Show Details (`details(of:)` reads the full progress).
    static func visibleRows(_ progress: [SiteScaffolder.ScaffoldStep]) -> [SiteScaffolder.ScaffoldStep] {
        var seen: Set<SiteScaffolder.ScaffoldProblem> = []
        return progress.filter { step in
            guard case .warning(_, let problem, _) = step else { return true }
            return seen.insert(problem).inserted
        }
    }

    /// The technical text of every warning and failure so far, for one Show Details disclosure
    /// under the progress list. `nil` when there is nothing to show.
    static func details(of progress: [SiteScaffolder.ScaffoldStep]) -> String? {
        let lines: [String] = progress.compactMap {
            switch $0 {
            case .warning(_, _, let detail), .failed(_, _, let detail): return detail
            default: return nil
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n\n")
    }
}
