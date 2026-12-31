import Foundation
import AnglesiteCore

/// The words on an assistant suggestion card (#2330). `AssistantProposal` (AnglesiteCore) is
/// copy-free and says only what *kind* of change it is; this turns the kind into localized text,
/// like `OwnerFacingCopy` does for `OwnerPhrasing`.
enum AssistantProposalCopy {
    /// Everything a `SuggestionCard` shows for one proposal.
    struct Card: Equatable {
        let label: String
        let detail: String?
        /// The suggestion as the card shows it. For an editable kind, also the text Edit starts
        /// from.
        let text: String
        let fieldLabel: String
        let emptyExplanation: String
    }

    /// Shown on a card whose accepted change did not land.
    static var failedMessage: String {
        String(localized: "Couldn’t make this change. Try again, or dismiss it.")
    }

    /// Added to a page edit's detail when the check before the card failed for a reason that
    /// doesn't rule the change out (#2407).
    static var mayNotApplyMessage: String {
        String(localized: "Anglesite couldn’t check this change, so it may not work. Try it, or ask for a different change.")
    }

    /// The social-calendar card's first sentence: "the next week" for one week, "the next 4
    /// weeks" for more (catalog plural variants, #2344). `bundle` and `locale` are for the
    /// run-time test (#2372), which compiles the catalog into its own bundle and pins the plural
    /// rules; the app reads `.main` in the owner's locale.
    static func calendarSpan(weeks: Int, bundle: Bundle = .main, locale: Locale = .current) -> String {
        String(localized: "A posting calendar for the next \(weeks) weeks.", bundle: bundle, locale: locale)
    }

    static func card(for proposal: AssistantProposal) -> Card {
        switch proposal.kind {
        case .pageEdit(let change):
            let detail: String
            switch change {
            case .text: detail = String(localized: "Changes some text on this page.")
            case .setting: detail = String(localized: "Changes a setting on this page.")
            case .image: detail = String(localized: "Replaces an image on this page.")
            case .instruction: detail = String(localized: "Makes this change to the page.")
            case .style: detail = String(localized: "Changes the look of the element you selected.")
            }
            return Card(
                label: String(localized: "Suggested edit"),
                // One localized format ("%@ %@"), so a locale that joins sentences without a
                // space can rejoin them.
                detail: proposal.mayNotApply ? String(localized: "\(detail) \(mayNotApplyMessage)") : detail,
                text: proposal.text,
                fieldLabel: change == .style ? String(localized: "New style") : String(localized: "New text"),
                emptyExplanation: "")

        case .blockRewrite(let original):
            return Card(
                label: String(localized: "Suggested rewrite"),
                detail: String(localized: "Replaces “\(original)”."),
                text: proposal.text, fieldLabel: String(localized: "New text"), emptyExplanation: "")

        case .imageDescription:
            return Card(
                label: String(localized: "Suggested image description"),
                detail: String(localized: "For the image you just placed on this page."),
                text: proposal.text, fieldLabel: String(localized: "Image description"),
                emptyExplanation: String(localized: "This image looks decorative. Use Suggestion clears its description so screen readers skip it."))

        case .theme(let name):
            return Card(
                label: String(localized: "Suggested theme"),
                detail: String(localized: "Changes your site’s colors and fonts to the \(name) theme."),
                text: proposal.text, fieldLabel: "", emptyExplanation: "")

        case .siteColors:
            return Card(
                label: String(localized: "Suggested colors"),
                detail: String(localized: "Changes only your site’s colors. The fonts and shapes stay."),
                text: proposal.text, fieldLabel: "", emptyExplanation: "")

        case .socialCalendar(let weeks, let pillars):
            // One number per string, so the catalog's plural variants ("next week" / "next 4
            // weeks") apply cleanly.
            let span = calendarSpan(weeks: weeks)
            let topics = String(localized: "Topics: \(pillars.formatted(.list(type: .and))).")
            return Card(
                label: String(localized: "Suggested social media plan"),
                detail: pillars.isEmpty ? span : "\(span) \(topics)",
                text: proposal.text.isEmpty ? "" : String(localized: "Where to post: \(proposal.text)"),
                fieldLabel: "",
                emptyExplanation: String(localized: "Use Suggestion saves the calendar with your site."))

        case .syndication(let postTitle):
            return Card(
                label: String(localized: "Links to your shared posts"),
                detail: String(localized: "Adds these links to “\(postTitle)”, so readers can find where you shared it."),
                text: proposal.text, fieldLabel: String(localized: "Links, one per line"), emptyExplanation: "")

        case .integration(let name):
            return Card(
                label: String(localized: "Suggested setup"),
                detail: String(localized: "Sets up \(name) on your site."),
                text: proposal.text, fieldLabel: "",
                emptyExplanation: String(localized: "Use Suggestion sets it up now."))

        case .brandVoice(let answers):
            var lines: [String] = []
            let audience = answers.audience.trimmingCharacters(in: .whitespacesAndNewlines)
            if !audience.isEmpty { lines.append(String(localized: "Speaks to: \(audience)")) }
            if !answers.toneWords.isEmpty {
                lines.append(String(localized: "Tone: \(answers.toneWords.formatted(.list(type: .and)))"))
            }
            if !answers.brandTerms.isEmpty {
                lines.append(String(localized: "Names to spell exactly: \(answers.brandTerms.formatted(.list(type: .and)))"))
            }
            if !answers.avoidPhrases.isEmpty {
                lines.append(String(localized: "Never use: \(answers.avoidPhrases.formatted(.list(type: .and)))"))
            }
            return Card(
                label: String(localized: "Save your brand voice"),
                detail: String(localized: "Future writing suggestions will follow it."),
                text: lines.joined(separator: "\n"), fieldLabel: "", emptyExplanation: "")
        }
    }
}
