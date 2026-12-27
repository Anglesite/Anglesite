import Foundation
import Testing
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore

/// When `SiteAssistants` opens each of its sheets, with no window behind it. What a sheet does is
/// covered by the tests of its own model.
@Suite("The sheets that help with an open site")
@MainActor
struct SiteAssistantsTests {
    /// A site whose files don't exist: opening a sheet reads what it can and doesn't fail.
    private let site = SiteStore.Site(
        id: "site-a", name: "Test",
        packageURL: URL(fileURLWithPath: "/tmp/site-assistants-\(UUID().uuidString).anglesite"),
        isValid: true, missingSentinels: [], lastSeen: Date(), bookmarkData: nil
    )

    private func makeAssistants(
        contentGraph: SiteContentGraph = SiteContentGraph(),
        conventionsEngine: ProjectConventionsEngine = ProjectConventionsEngine()
    ) -> SiteAssistants {
        SiteAssistants(
            contentGraph: contentGraph, conventionsEngine: conventionsEngine,
            contentIndexerStore: ContentIndexerStore())
    }

    private func openEverySheet(of assistants: SiteAssistants) {
        assistants.presentCopyEdit()
        assistants.presentSocialPlan()
        assistants.presentRepurpose(slug: "hello")
        assistants.presentDesignSettings()
        assistants.presentExperimentStats()
        assistants.openIntegrationWizard()
        assistants.openSiriReadiness()
    }

    @Test("no sheet opens before the window has a site")
    func withoutSite() {
        let assistants = makeAssistants()
        #expect(!assistants.hasSite)

        openEverySheet(of: assistants)

        #expect(assistants.copyEditModel == nil)
        #expect(assistants.socialPlanModel == nil)
        #expect(assistants.repurposeModel == nil)
        #expect(assistants.designSettingsModel == nil)
        #expect(assistants.experimentStatsModel == nil)
        #expect(assistants.integrationWizardModel == nil)
    }

    @Test("each sheet opens for the site, and a second click keeps the one that is open")
    func withSite() throws {
        let assistants = makeAssistants()
        assistants.openSite = { site }
        #expect(assistants.hasSite)

        openEverySheet(of: assistants)
        let copyEdit = try #require(assistants.copyEditModel)
        let socialPlan = try #require(assistants.socialPlanModel)
        let repurpose = try #require(assistants.repurposeModel)
        let designSettings = try #require(assistants.designSettingsModel)
        let experiment = try #require(assistants.experimentStatsModel)
        let integration = try #require(assistants.integrationWizardModel)
        openEverySheet(of: assistants)

        #expect(assistants.copyEditModel === copyEdit)
        #expect(assistants.socialPlanModel === socialPlan)
        #expect(assistants.repurposeModel === repurpose)
        #expect(assistants.designSettingsModel === designSettings)
        #expect(assistants.experimentStatsModel === experiment)
        #expect(assistants.integrationWizardModel === integration)
    }

    @Test("Siri AI Readiness waits for the indexer that its checks need")
    func siriReadinessWithoutIndexer() {
        let assistants = makeAssistants()
        assistants.openSite = { site }

        assistants.openSiriReadiness()

        #expect(!assistants.canOpenSiriReadiness)
        #expect(assistants.siriReadinessModel == nil)
    }

    @Test("an experiment starts with the page in the preview, or with the home page")
    func experimentPage() {
        let assistants = makeAssistants()
        assistants.openSite = { site }
        assistants.presentExperimentStats()
        #expect(assistants.experimentStatsModel?.currentRoute == "/")
        assistants.experimentStatsModel = nil

        assistants.activeRoute = { "/about/" }
        assistants.presentExperimentStats()

        #expect(assistants.experimentStatsModel?.currentRoute == "/about/")
    }

    @Test("Repurpose Post opens for the post behind a Navigator row, and not for an unknown row")
    func repurposeFromNavigator() async {
        let graph = SiteContentGraph()
        let post = SiteContentGraph.Post(
            id: "site-a:post:hello", siteID: "site-a", collection: "blog", slug: "hello", title: "Hello",
            draft: false, publishDate: nil, tags: [], filePath: "src/content/blog/hello.md", lastModified: Date())
        await graph.load(siteID: "site-a", pages: [], posts: [post], images: [])
        let assistants = makeAssistants(contentGraph: graph)
        assistants.openSite = { site }

        await assistants.presentRepurpose(postRowID: "site-a:post:gone")
        #expect(assistants.repurposeModel == nil)
        await assistants.presentRepurpose(postRowID: post.id)

        #expect(assistants.repurposeModel != nil)
    }

    @Test("the Style Guide is there while the site is open, and closing the window lets go of the sheets")
    func siteOpensAndWindowCloses() async {
        let assistants = makeAssistants()
        assistants.openSite = { site }
        #expect(assistants.styleGuide == nil)

        await assistants.start(for: CurrentSite(site))
        #expect(assistants.styleGuide != nil)
        openEverySheet(of: assistants)
        assistants.windowIsClosing()

        #expect(assistants.styleGuide == nil)
        #expect(assistants.copyEditModel == nil)
        #expect(assistants.socialPlanModel == nil)
        #expect(assistants.repurposeModel == nil)
        #expect(assistants.experimentStatsModel == nil)
    }

    @Test("presentDesignInterview builds a fresh model from the open site, defaulting business type to empty when the site has no .site-config")
    func designInterviewOpens() {
        let assistants = makeAssistants()
        assistants.openSite = { site }

        assistants.presentDesignInterview()

        #expect(assistants.designInterviewModel != nil)
        #expect(assistants.designInterviewModel?.draft.businessType == "")
    }

    @Test("presentDesignInterview no-ops when there is no open site")
    func designInterviewWithoutSite() {
        let assistants = makeAssistants()

        assistants.presentDesignInterview()

        #expect(assistants.designInterviewModel == nil)
    }

    @Test("presentDesignInterview doesn't replace an already-presented model")
    func designInterviewStaysOpen() {
        let assistants = makeAssistants()
        assistants.openSite = { site }
        assistants.presentDesignInterview()
        let first = assistants.designInterviewModel

        assistants.presentDesignInterview()

        #expect(assistants.designInterviewModel === first)
    }

    @Test("canOpenThemeApplyWizard requires both an open site and a resolvable bundled template")
    func canOpenThemeApplyWizardTracksSite() {
        let assistants = makeAssistants()
        #expect(assistants.canOpenThemeApplyWizard == false)

        assistants.openSite = { site }
        // No bundled/override template resolves in this test process, so a site alone must not
        // enable the menu item — the #1181 review flagged the earlier version of this check
        // (`site != nil` only) for exactly that drift: enabled, but a click silently no-ops.
        #expect(assistants.canOpenThemeApplyWizard == false)
    }

    @Test("openThemeApplyWizard no-ops when there is no open site")
    func openThemeApplyWizardNoSiteIsNoOp() {
        let assistants = makeAssistants()

        assistants.openThemeApplyWizard()

        #expect(assistants.themeApplyWizardModel == nil)
    }

    @Test("openThemeApplyWizard no-ops when the bundled template can't be resolved")
    func openThemeApplyWizardNoTemplateIsNoOp() throws {
        let assistants = makeAssistants()
        assistants.openSite = { site }
        let (settings, cleanup) = makeIsolatedSettings()
        defer { cleanup() }
        let bareDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("theme-apply-wizard-bare-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bareDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bareDir) }
        settings.templatePathOverride = bareDir // exists, but isn't a template directory

        assistants.openThemeApplyWizard(settings: settings)

        #expect(assistants.themeApplyWizardModel == nil)
    }

    @Test("openThemeApplyWizard builds a fresh model from the open site when the template resolves")
    func openThemeApplyWizardBuildsModel() throws {
        let assistants = makeAssistants()
        assistants.openSite = { site }
        let (settings, cleanup) = makeIsolatedSettings()
        defer { cleanup() }
        let template = try makeFixtureThemeTemplate()
        defer { try? FileManager.default.removeItem(at: template) }
        settings.templatePathOverride = template

        assistants.openThemeApplyWizard(settings: settings)

        #expect(assistants.themeApplyWizardModel != nil)
        #expect(assistants.themeApplyWizardModel?.catalog.themes.map(\.id) == ["classic"])
        #expect(assistants.themeApplyWizardModel?.businessType == "")
    }

    /// An isolated `AppSettings` backed by its own `UserDefaults` suite, mirroring
    /// `TemplateRuntimeTests`' setup — never mutate `AppSettings.shared` directly, since that's a
    /// real singleton other tests/suites could observe.
    private func makeIsolatedSettings() -> (AppSettings, cleanup: () -> Void) {
        let scratch = TemporaryUserDefaults()
        return (AppSettings(defaults: scratch.defaults), scratch.cleanup)
    }

    /// A minimal on-disk template — `scripts/themes.ts` (what `TemplateRuntime.isTemplateDirectory`
    /// checks for) plus `scripts/themes.json` (what `ThemeCatalog.load` actually reads) — good
    /// enough for `openThemeApplyWizard` to resolve a real one-theme catalog.
    private func makeFixtureThemeTemplate() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("theme-apply-wizard-\(UUID().uuidString)")
        let scriptsDir = root.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: scriptsDir, withIntermediateDirectories: true)
        try Data("export const THEMES".utf8).write(to: scriptsDir.appendingPathComponent("themes.ts"))
        let themesJSON = """
        [
          {
            "id": "classic",
            "displayName": "Classic",
            "description": "Traditional, trustworthy, professional",
            "bestFor": ["legal"],
            "vars": { "color-primary": "#1e3a5f", "color-accent": "#c8a951" }
          }
        ]
        """
        try Data(themesJSON.utf8).write(to: scriptsDir.appendingPathComponent("themes.json"))
        return root
    }
}
