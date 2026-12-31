import Foundation
import Observation
import AnglesiteCore
import AnglesiteIntents
import AnglesiteSiteModel

/// The sheets that help the owner with the open site: Style Guide, Review Copy, Social Media Plan,
/// Repurpose Post, Design Interview, Design Settings, Apply a Theme, Add Integration, Experiment
/// Results and Siri AI Readiness.
///
/// `SiteWindowModel` owns one for as long as its window is open. Each sheet has its own model, made
/// fresh from the site when the sheet opens; this type decides when each may open and makes it. A
/// model that isn't `nil` is a sheet that shows (`.sheet(item:)`), so the view closes a sheet by
/// setting its model to `nil`. ``styleGuide`` is the exception: see its own comment.
@MainActor
@Observable
final class SiteAssistants {
    /// The site the window shows now. Set by the window as soon as both exist.
    @ObservationIgnored var openSite: () -> SiteStore.Site? = { nil }
    /// The path of the page in the preview, for the page that an experiment starts with.
    @ObservationIgnored var activeRoute: () -> String? = { nil }
    /// Makes a change that Review Copy wrote one ⌘Z step in the window.
    @ObservationIgnored var registerUndo: (ContentUndoCoordinator.Mutation) -> Void = { _ in }

    /// The integrations that Add Integration and the chat set up, over one service.
    let integrationService: any IntegrationOperationsService

    private let contentGraph: SiteContentGraph
    private let conventionsEngine: ProjectConventionsEngine
    private let contentIndexerStore: ContentIndexerStore

    /// Made when the site opens (``start(for:)``), not when its sheet does, because it also seeds the
    /// shared conventions. Its own `sheetPresented` shows the sheet, following `AuditModel`'s pattern.
    private(set) var styleGuide: ProjectConventionsModel?
    /// Review Copy (#465).
    var copyEditModel: CopyEditReportModel?
    /// Social Media Plan (#465).
    var socialPlanModel: SocialPlanModel?
    /// Repurpose Post (#465).
    var repurposeModel: RepurposeModel?
    /// Design Interview (#631).
    var designInterviewModel: DesignInterviewModel?
    /// Website ▸ Design Settings… (#2555): the form over the site's `DESIGN.md`.
    var designSettingsModel: DesignSettingsModel?
    /// Apply a Theme (#1181), with the bundled `ThemeCatalog` that `AssistantSessionAssembler` also
    /// resolves for `SetupThemeTool`.
    var themeApplyWizardModel: ThemeApplyWizardModel?
    /// Add Integration.
    var integrationWizardModel: IntegrationWizardModel?
    /// Experiment Results (#769).
    var experimentStatsModel: ExperimentStatsModel?
    /// Siri AI Readiness.
    var siriReadinessModel: SiriReadinessModel?

    init(
        contentGraph: SiteContentGraph,
        conventionsEngine: ProjectConventionsEngine,
        contentIndexerStore: ContentIndexerStore,
        integrationService: any IntegrationOperationsService = IntegrationOperations.live()
    ) {
        self.contentGraph = contentGraph
        self.conventionsEngine = conventionsEngine
        self.contentIndexerStore = contentIndexerStore
        self.integrationService = integrationService
    }

    // MARK: - With the site

    /// Makes the Style Guide for `site` and seeds the shared conventions engine from the site's saved
    /// override.
    ///
    /// Call this before the preview opens. The runtime rebuilds the conventions when it starts, and
    /// `engine.seed(...)` does nothing once a value is present, so a restored override that comes
    /// second is silently lost (#313).
    func start(for site: CurrentSite) async {
        let guide = ProjectConventionsModel(
            engine: conventionsEngine,
            siteID: site.id,
            siteDirectory: site.sourceDirectory,
            configDirectory: site.configDirectory
        )
        styleGuide = guide
        await guide.seedFromDisk()
    }

    /// The window shows another site: closes Siri AI Readiness, whose checks belong to the old one.
    ///
    /// Every other sheet that is open stays open, on the site it was opened for. This also runs when
    /// a window gets its first site, after ``start(for:)`` may have made the Style Guide.
    func siteDidChange() {
        siriReadinessModel = nil
    }

    /// The window closes: lets go of the Style Guide, Review Copy, Social Media Plan, Repurpose Post
    /// and Experiment Results. The other sheets go with the window itself.
    func windowIsClosing() {
        styleGuide = nil
        copyEditModel = nil
        socialPlanModel = nil
        repurposeModel = nil
        experimentStatsModel = nil
    }

    // MARK: - What can open

    /// Whether the sheets that need only a site can open: Review Copy, Social Media Plan, Design
    /// Interview, Design Settings, Experiment Results and Add Integration.
    var hasSite: Bool { openSite() != nil }

    /// The readiness checks also need the Siri indexer, which exists once the app has started it.
    var canOpenSiriReadiness: Bool { contentIndexerStore.indexer != nil && hasSite }

    /// Reuses the exact catalog resolution that ``openThemeApplyWizard(settings:bundle:)`` guards on,
    /// so the menu item can never be enabled for a click that silently does nothing (#1181 review).
    var canOpenThemeApplyWizard: Bool { hasSite && resolvedThemeCatalog() != nil }

    // MARK: - Opening the sheets

    func openStyleGuide() {
        guard let styleGuide else { return }
        Task { await styleGuide.presentSheet() }
    }

    func openSiriReadiness() {
        guard siriReadinessModel == nil, let indexer = contentIndexerStore.indexer, let site = openSite() else { return }
        siriReadinessModel = SiriReadinessModel(
            probes: SiriReadinessProbes.site(siteID: site.id, graph: contentGraph, indexer: indexer)
        )
    }

    func openIntegrationWizard() {
        guard integrationWizardModel == nil, let site = openSite() else { return }
        integrationWizardModel = IntegrationWizardModel(service: integrationService, siteID: site.id)
    }

    /// Website ▸ Apply a Theme… (#1181). `settings` and `bundle` are the test seam of
    /// `TemplateRuntime.resolve(settings:bundle:)`.
    func openThemeApplyWizard(settings: AppSettings = .shared, bundle: Bundle = .main) {
        guard themeApplyWizardModel == nil, let site = openSite(),
              let catalog = resolvedThemeCatalog(settings: settings, bundle: bundle) else { return }
        let themeSearch = ThemeSearch.onThisMac(
            catalog: catalog, siteID: site.id, siteDirectory: site.sourceDirectory,
            copyLogo: ThemeLogoFile.copy(of:),
            log: { await LogCenter.shared.append(source: "themes", stream: .stderr, text: $0) })
        themeApplyWizardModel = ThemeApplyWizardModel(
            catalog: catalog,
            businessType: SiteBusinessType.read(sourceDirectory: site.sourceDirectory) ?? "",
            package: AnglesitePackage(url: site.packageURL),
            themeSearch: themeSearch
        )
    }

    /// Best-effort load of the bundled `ThemeCatalog` — same tolerance `AssistantSessionAssembler`
    /// uses for `SetupThemeTool`, so a missing/unreadable template resolves to `nil` rather than
    /// crashing.
    private func resolvedThemeCatalog(settings: AppSettings = .shared, bundle: Bundle = .main) -> ThemeCatalog? {
        guard let templateURL = TemplateRuntime.resolve(settings: settings, bundle: bundle).url else { return nil }
        return try? ThemeCatalog.load(templateURL: templateURL)
    }

    /// Makes its own `ProjectConventionsStore` from the site's `configDirectory` rather than reaching
    /// into ``styleGuide``'s: the store is a stateless, file-backed actor keyed off the directory.
    /// ``presentSocialPlan()`` and ``presentRepurpose(slug:)`` do the same.
    func presentCopyEdit() {
        guard copyEditModel == nil, let site = openSite() else { return }
        copyEditModel = CopyEditReportModel(
            siteID: site.id,
            sourceDirectory: site.sourceDirectory,
            conventionsStore: ProjectConventionsStore(configDirectory: site.configDirectory),
            registerUndo: { [weak self] mutation in self?.registerUndo(mutation) }
        )
    }

    func presentSocialPlan() {
        guard socialPlanModel == nil, let site = openSite() else { return }
        socialPlanModel = SocialPlanModel(
            siteID: site.id,
            sourceDirectory: site.sourceDirectory,
            conventionsStore: ProjectConventionsStore(configDirectory: site.configDirectory)
        )
    }

    func presentRepurpose(slug: String) {
        guard repurposeModel == nil, let site = openSite() else { return }
        repurposeModel = RepurposeModel(
            siteID: site.id, sourceDirectory: site.sourceDirectory, slug: slug,
            conventionsStore: ProjectConventionsStore(configDirectory: site.configDirectory)
        )
    }

    /// Finds the post behind a Navigator row, then opens the sheet: the Navigator's context menu
    /// carries only a `NavigatorItem.id`, and `SiteContentGraph` is an actor.
    func presentRepurpose(postRowID id: String) async {
        guard let post = await contentGraph.post(id: id) else { return }
        presentRepurpose(slug: post.slug)
    }

    /// Makes its own `FoundationModelAssistant` rather than using the site's chat: the interview is an
    /// independent conversation, not a turn added to the chat's transcript.
    func presentDesignInterview() {
        guard designInterviewModel == nil, let site = openSite() else { return }
        designInterviewModel = DesignInterviewModel(
            businessType: SiteBusinessType.read(sourceDirectory: site.sourceDirectory) ?? "",
            assistant: FoundationModelAssistant(tier: .onDevice),
            package: AnglesitePackage(url: site.packageURL),
            siteID: site.id
        )
    }

    /// The form reads the site's own `DESIGN.md` and `global.css`.
    func presentDesignSettings() {
        guard designSettingsModel == nil, let site = openSite() else { return }
        designSettingsModel = DesignSettingsModel(
            package: AnglesitePackage(url: site.packageURL), themes: resolvedThemeCatalog())
    }

    /// Starts to fetch the live counts (#1270 §4/§10 slice 4) right after the sheet opens, and doesn't
    /// wait: a fetch that finds nothing or fails leaves the fields for the owner to fill in.
    func presentExperimentStats() {
        guard experimentStatsModel == nil, let site = openSite() else { return }
        let model = ExperimentStatsModel(
            siteID: site.id, sourceDirectory: site.sourceDirectory, configDirectory: site.configDirectory,
            currentRoute: activeRoute() ?? "/")
        experimentStatsModel = model
        Task { await model.loadLivePrefillIfAvailable() }
    }
}
