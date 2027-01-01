#if os(macOS)
import AppIntents

/// Opens the New Site window with the owner's own words in its search field, such as "I tune pianos".
/// The window then chooses the starter that fits (`NewSiteWizardModel.query`).
///
/// It makes no site: the owner looks at the choice and presses Create, so the intent needs no question
/// of its own. Not registered in `AnglesiteShortcuts`, for the reason that `ReviewCopyIntent` gives: the
/// phrases are all in use. Mac only: the app for iPhone and iPad has no New Site window.
public struct NewSiteIntent: AppIntent {
    /// Action name in the Shortcuts library.
    public static let title: LocalizedStringResource = "Start a New Site"
    /// Shortcuts-editor blurb.
    public static let description = IntentDescription(
        "Open the New Site window with a starter that fits what the website is for.")
    /// The window is the whole point, so the app must come forward.
    public static let openAppWhenRun = true

    /// What the website is for, in the owner's own words.
    @Parameter(title: "Purpose", description: "What your website is for, for example “I tune pianos”.")
    public var purpose: String

    /// Required by the AppIntents runtime; parameters are populated after init.
    public init() {}

    /// One-line Shortcuts-editor rendering.
    public static var parameterSummary: some ParameterSummary {
        Summary("Start a new site for \(\.$purpose)")
    }

    /// Routes the request through ``WindowRouter``, in the two steps that File ▸ New Site uses.
    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        WindowRouter.shared.openSitesWindow?()
        WindowRouter.shared.requestNewSite(purpose: purpose)
        return .result(dialog: "Opening New Site. Nothing is made until you press Create.")
    }
}
#endif
