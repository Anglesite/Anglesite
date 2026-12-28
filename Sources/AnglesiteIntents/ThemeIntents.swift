// Sources/AnglesiteIntents/ThemeIntents.swift
import AppIntents
import AnglesiteCore
import Foundation

/// Siri/Shortcuts front door for applying a built-in visual theme to a site.
///
/// `SiteEntity.directory` (set from `SiteStore.Site.packageURL` — see `SiteEntity.swift`) is the
/// `.anglesite` package root, not the `Source/` git directory. So this intent builds a real
/// `AnglesitePackage(url:)` from it and uses the package-based `DesignApplyService.apply`
/// overload, which re-derives `Source/` internally. (Contrast `SetupThemeTool` in
/// `AnglesiteCore`, which is handed an already-resolved `Source/` directory by the conversation
/// context and calls the `URL` overload directly — there is no phantom
/// `AnglesitePackage(sourceDirectory:)` initializer; it does not exist.)
public struct ApplyThemeIntent: AppIntent {
    /// The verb Siri/Shortcuts display and match against.
    public static let title: LocalizedStringResource = "Apply Theme"
    /// One-line explanation shown in the Shortcuts action gallery.
    public static let description = IntentDescription("Apply a built-in visual theme to a site.")
    /// Runs only for someone who can unlock the device, because the change can reach visitors
    /// (#2755). The system's default also runs an intent on a locked device.
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    /// The site whose design tokens the theme rewrites, resolved through ``SiteEntity``'s `defaultQuery`.
    @Parameter(title: "Site", description: "The site to change.") public var site: SiteEntity
    /// The name or the catalog id of the theme. A plain string (not an `AppEnum`) so the catalog can grow
    /// without a schema change; an unrecognized id gets a dialog listing what's available
    /// rather than an error.
    @Parameter(title: "Theme", description: "e.g. Cyberpunk, Glassmorphism, Friendly, Blank CSS.") public var themeID: String
    @Dependency private var catalog: ThemeCatalog

    /// Required by `AppIntent` — the runtime constructs the intent, then fills `@Parameter`s.
    public init() {}

    /// Shortcuts editor sentence: "Apply *theme* theme to *site*".
    public static var parameterSummary: some ParameterSummary {
        Summary("Apply \(\.$themeID) theme to \(\.$site)")
    }

    /// Looks up the theme, confirms (a theme rewrites the site's visual identity in place),
    /// and applies it through `DesignApplyService` — all dialog wording lives in `run()`.
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: try await run()))
    }

    private func run() async throws -> String {
        // Tests bind ThemeCatalogOverride.scoped; production goes through @Dependency.
        let themeCatalog = ThemeCatalogOverride.scoped ?? catalog
        guard let theme = themeCatalog.themeForExistingSite(named: themeID) else {
            let names = themeCatalog.offeredForExistingSite.map(\.name).joined(separator: ", ")
            return "I don't recognize that theme. Available: \(names)."
        }
        guard let packageURL = site.directory else {
            return "I couldn't find \(site.displayName)'s location."
        }
        // A bound override means we're under test — skip the real Siri confirmation UI, which
        // isn't introspectable under `swift test` (mirrors AddDNSRecordIntent/DeleteDNSRecordIntent).
        if ThemeCatalogOverride.scoped == nil {
            try await requestConfirmation(dialog: IntentDialog(stringLiteral: PublicChangeDialogs.ask(
                "Apply the \(theme.name) theme to \(site.displayName)?")))
        }
        let package = AnglesitePackage(url: packageURL)
        let businessType = SiteBusinessType.read(sourceDirectory: package.sourceURL)
        // A whole design: the dark palette goes back to the template's (#2555).
        let cssVars = DesignApplyService.wholeDesignVars(
            DesignTokenWriter.templateCSSVars(for: theme), sourceDirectory: package.sourceURL, theme: theme)
        let input = DesignApplyInput(
            cssVars: cssVars,
            rationaleMarkdown: nil,
            brandSummary: theme.blurb,
            sourceLabel: "Built-in theme: \(theme.name)",
            designContextMarkdown: DesignContextDocument.render(
                axes: nil, cssVars: DesignApplyService.designContextVars(cssVars, sourceDirectory: package.sourceURL),
                brandVoicePreamble: BrandVoiceGuidance.preamble(conventions: nil, businessType: businessType),
                freedesignmdSystem: nil, appliedThemeOrPackID: theme.id
            ),
            productContextMarkdown: ProductContextDocument.render(
                displayName: SiteConfigValues.siteName(sourceDirectory: package.sourceURL),
                businessType: businessType,
                siteType: SiteConfigValues.siteType(sourceDirectory: package.sourceURL),
                audienceAndIntentNotes: []
            ),
            theme: theme
        )
        let result = DesignApplyService.apply(input, to: package)
        // A publish leaves out what isn't committed (#2679).
        await SettingsCommitter.commitDesign(result, in: package.sourceURL).value
        return SetupThemeArguments.reply(for: result, themeName: theme.name)
    }
}

// MARK: - Test-only helpers

extension ApplyThemeIntent {
    /// Drives `perform`'s dialog logic directly, bypassing the AppIntents `@Dependency` gate and
    /// (since a bound override also skips `requestConfirmation`) the confirmation gate too.
    /// Only callable when `ThemeCatalogOverride.scoped` is bound.
    func performForTesting() async throws -> String {
        guard ThemeCatalogOverride.scoped != nil else {
            fatalError("performForTesting requires a bound ThemeCatalogOverride.scoped")
        }
        return try await run()
    }
}
