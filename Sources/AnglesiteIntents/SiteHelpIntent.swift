#if os(macOS)
import AppIntents
import AnglesiteCore
import Foundation

/// Siri/Shortcuts front-door for the help book: the steps for one task, with an example for the
/// site's kind. It needs no Apple Intelligence, because it reads the text that ships in the app.
///
/// Not registered in `AnglesiteShortcuts`, for the reason that `ReviewCopyIntent` gives: the phrases
/// are all in use. It is in the Shortcuts app, on the Mac only: the app for iPhone and iPad has no
/// help book.
public struct SiteHelpIntent: AppIntent {
    /// Action name in the Shortcuts library.
    public static let title: LocalizedStringResource = "Get Help with a Site"
    /// Shortcuts-editor blurb.
    public static let description = IntentDescription(
        "Get the steps for a task in Anglesite, with an example for the site's kind of website.")

    /// The site that the example is for, resolved by ``SiteEntity``'s `defaultQuery`.
    @Parameter(title: "Site", description: "The site that you need help with.") public var site: SiteEntity
    /// What the owner wants to do, in their own words.
    @Parameter(title: "Question", description: "What you want to do, for example “show my prices”.")
    public var question: String

    /// Required by the AppIntents runtime; parameters are populated after init.
    public init() {}

    /// One-line Shortcuts-editor rendering.
    public static var parameterSummary: some ParameterSummary {
        Summary("Get help with \(\.$question) on \(\.$site)")
    }

    /// Returns the steps as text for the next action of a Shortcut, and as the dialog.
    public func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let answer = await answer(book: SiteHelpTopics.book())
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }

    /// The answer from this book. Tests pass a book of their own.
    func answer(book: URL?) async -> String {
        // `SiteEntity.directory` is the package, not its `Source/` folder. See `ReviewCopyIntent`.
        guard let package = site.directory else {
            return ContentHelpDialogs.siteFolderUnavailable(siteName: site.displayName)
        }
        do {
            guard let book else { throw CocoaError(.fileNoSuchFile) }
            return try SiteHelpTopics.load(forSiteAt: AnglesitePackage(url: package).sourceURL, book: book).answer(to: question)
        } catch {
            await LogCenter.shared.append(source: "help", stream: .stderr, text: "couldn't read the help topics: \(error)")
            return ContentHelpDialogs.helpUnavailable
        }
    }
}
#endif
