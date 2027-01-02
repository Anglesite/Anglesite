// Dark mode colours in the design settings pane. Portable target.
import Testing
import Foundation
@testable import AnglesiteCore

@Suite("Dark colors in Design Settings") @MainActor
struct DesignSettingsDarkColorsTests {
    private static let templateURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template")

    private static func catalog() throws -> ThemeCatalog { try ThemeCatalog.load(templateURL: templateURL) }

    /// A new site with the theme, as the New Site window makes it.
    private static func site(_ themeID: String) throws -> (package: AnglesitePackage, catalog: ThemeCatalog) {
        let catalog = try catalog()
        let package = try DesignDarkPaletteTests.package(css: try DesignSizeTokensTests.templateCSS())
        try ThemeApplier.apply(try #require(catalog.theme(id: themeID)), siteDirectory: package.sourceURL)
        return (package, catalog)
    }

    private static func css(_ package: AnglesitePackage) throws -> String {
        try String(contentsOf: package.sourceURL.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
    }

    private static func value(_ token: String, in model: DesignSettingsModel) -> String? {
        (model.colors + model.darkColors).first { $0.token == token }?.value
    }

    private static func set(_ token: String, _ value: String, in model: DesignSettingsModel) {
        if let index = model.colors.firstIndex(where: { $0.token == token }) { model.colors[index].value = value }
        if let index = model.darkColors.firstIndex(where: { $0.token == token }) { model.darkColors[index].value = value }
    }

    // MARK: - Every theme

    @Test("each theme opens with its own colors in both modes, no warning and nothing to save")
    func eachThemeOpens() throws {
        for theme in try Self.catalog().offeredForExistingSite {
            let (package, catalog) = try Self.site(theme.id)
            let model = DesignSettingsModel(package: package, themes: catalog)
            #expect(model.themeName == theme.name)
            #expect(model.offersDarkColors)
            #expect(model.hasThemeColors(dark: false), "\(theme.id)")
            #expect(model.hasThemeColors(dark: true), "\(theme.id)")
            #expect(model.colorWarnings.isEmpty, "\(theme.id): \(model.colorWarnings)")
            #expect(!model.hasChanges, "\(theme.id)")
            #expect(model.darkColors.allSatisfy { !$0.value.isEmpty }, "\(theme.id)")
        }
    }

    @Test("each theme takes a new color in each mode, and its own colors come back")
    func eachThemeRoundTrip() throws {
        for theme in try Self.catalog().offeredForExistingSite {
            let (package, catalog) = try Self.site(theme.id)
            let before = try Self.css(package)
            var model = DesignSettingsModel(package: package, themes: catalog)
            Self.set("color-primary", "#14693b", in: model)
            model.useDarkVersion(for: "color-primary")
            Self.set("dark-color-background", "#101010", in: model)
            #expect(model.colorWarnings.filter(\.isDark).isEmpty, "\(theme.id): \(model.colorWarnings)")
            model.save()
            #expect((try? model.saveResult?.get()) != nil)
            let dark = DesignApplyService.darkRootVars(in: try Self.css(package))
            #expect(DesignApplyService.rootVars(in: try Self.css(package))["color-primary"] == "#14693b")
            #expect(dark["color-background"] == "#101010")
            #expect(dark["color-primary"] == dark["color-link-dark"])
            #expect(dark["color-link"] == "var(--color-link-dark)")

            model = DesignSettingsModel(package: package, themes: catalog)
            #expect(!model.hasThemeColors(dark: false))
            #expect(!model.hasThemeColors(dark: true))
            model.useThemeColors(dark: false)
            model.useThemeColors(dark: true)
            #expect(model.hasThemeColors(dark: false) && model.hasThemeColors(dark: true))
            model.save()
            #expect(try Self.css(package) == before, "\(theme.id)")
        }
    }

    @Test("each theme's style file starts with the theme's name, which is how a site's theme is found")
    func styleFilesHaveTheName() throws {
        let themes = try Self.catalog().themes.filter { $0.look != nil }
        for theme in themes {
            let look = try String(contentsOf: Self.templateURL.appendingPathComponent(try #require(theme.look)), encoding: .utf8)
            #expect(themes.filter { look.hasPrefix("/* \($0.name):") }.map(\.id) == [theme.id])
        }
    }

    @Test("an unlisted theme and a theme pack open with no false warning in dark mode")
    func unlistedThemeAndPacks() throws {
        let catalog = try Self.catalog()
        for theme in catalog.themes where theme.isUnlisted {
            let model = DesignSettingsModel(package: try Self.site(theme.id).package, themes: catalog)
            // Only the link color was chosen for a dark page, so links have a field of their own.
            #expect(model.darkColors.map(\.token).contains("color-link-dark"), "\(theme.id)")
            #expect(model.themeName == nil)
            #expect(model.colorWarnings.filter(\.isDark).isEmpty, "\(theme.id): \(model.colorWarnings)")
        }
        for theme in catalog.themes {
            guard let pack = theme.pack else { continue }
            let css = try String(contentsOf: Self.templateURL.appendingPathComponent("packs/\(pack)/src/styles/global.css"), encoding: .utf8)
            let package = try DesignDarkPaletteTests.package(css: css)
            let model = DesignSettingsModel(package: package, themes: catalog)
            #expect(model.offersDarkColors, "\(pack)")
            #expect(model.themeName == nil)
            #expect(!model.hasChanges, "\(pack)")
            #expect(model.colorWarnings.filter(\.isDark).isEmpty, "\(pack): \(model.colorWarnings)")
            // The pack's dark block has no main color, so dark mode uses the light one.
            #expect(Self.value("dark-color-primary", in: model) == "")
            Self.set("color-primary", "#14693b", in: model)
            #expect(model.darkVersion(for: "color-primary") == nil)
            // Links and buttons don't follow a dark main color here, so nothing is said of them.
            Self.set("dark-color-primary", "#14693b", in: model)
            #expect(model.colorWarnings.filter(\.isDark).isEmpty, "\(pack): \(model.colorWarnings)")
            #expect(model.sampleColors(dark: true).link == nil)
            #expect(model.siteValue(of: "dark-color-primary") == nil)
            Self.set("dark-color-text", "#fefefe", in: model)
            model.save()
            let again = DesignSettingsModel(package: package, themes: catalog)
            #expect(Self.value("dark-color-primary", in: again) == "#14693b")
            #expect(again.colorWarnings.filter(\.isDark).isEmpty, "\(pack): \(again.colorWarnings)")
            #expect(DesignApplyService.darkRootVars(in: try Self.css(package))["color-text"] == "#fefefe", "\(pack)")
            #expect(try !Self.css(package).contains("color-link-dark"))
        }
    }

    // MARK: - Dark fields

    @Test("a dark color goes to the dark block and to colors.dark, and the light one stays")
    func savesADarkColor() throws {
        let (package, catalog) = try Self.site("neon")
        let model = DesignSettingsModel(package: package, themes: catalog)
        let light = DesignApplyService.rootVars(in: try Self.css(package))
        Self.set("dark-color-primary", "#ff9ecb", in: model)
        #expect(model.hasChanges)
        model.save()
        #expect((try? model.saveResult?.get()) != nil)
        let css = try Self.css(package)
        #expect(DesignApplyService.rootVars(in: css) == light)
        let dark = DesignApplyService.darkRootVars(in: css)
        #expect(dark["color-primary"] == "#ff9ecb")
        // Links and buttons have one color in this theme, so the links follow.
        #expect(dark["color-link-dark"] == "#ff9ecb")
        let design = DesignDocumentParser.parse(
            try String(contentsOf: package.sourceURL.appendingPathComponent("DESIGN.md"), encoding: .utf8))
        #expect(design.tokens["colors.dark.primary"] == "#ff9ecb")
        #expect(design.tokens["colors.dark.link"] == "#ff9ecb")
        #expect(design.tokens["colors.primary"] == light["color-primary"])
    }

    @Test("a theme with a link color of its own has a field for it, and the main color leaves it alone")
    func ownLinkColor() throws {
        let (package, catalog) = try Self.site("memphis")
        let model = DesignSettingsModel(package: package, themes: catalog)
        #expect(model.darkColors.map(\.token).prefix(2) == ["dark-color-primary", "color-link-dark"])
        let link = Self.value("color-link-dark", in: model)
        Self.set("dark-color-primary", "#ff9ecb", in: model)
        model.save()
        #expect(DesignApplyService.darkRootVars(in: try Self.css(package))["color-link-dark"] == link)
    }

    @Test("a site with no dark block has no dark fields and saves as before")
    func noDarkBlock() throws {
        let package = try DesignSettingsModelTests.package(designMD: nil)
        let model = DesignSettingsModel(package: package)
        #expect(!model.offersDarkColors)
        #expect(model.darkColors.isEmpty)
        #expect(model.hasThemeColors(dark: true))
        Self.set("color-primary", "#14532d", in: model)
        #expect(model.darkVersion(for: "color-primary") == nil)
        model.save()
        #expect(try !Self.css(package).contains("prefers-color-scheme"))
    }

    @Test("a dark value that is not a color is flagged and not written; an empty one leaves the color")
    func invalidDarkColor() throws {
        let (package, catalog) = try Self.site("neon")
        let model = DesignSettingsModel(package: package, themes: catalog)
        Self.set("dark-color-text", "red; }", in: model)
        #expect(model.invalidColorTokens == ["dark-color-text"])
        #expect(!model.hasChanges)
        Self.set("dark-color-text", "", in: model)
        #expect(model.invalidColorTokens.isEmpty)
        #expect(!model.hasChanges)
        // The pane shows this value in the empty field, and the sample keeps it.
        #expect(model.siteValue(of: "dark-color-text") == "#eaf0fa")
        #expect(model.sampleColors(dark: true).text == "#eaf0fa")
    }

    // MARK: - The dark version

    @Test("a new light color leaves the dark one, and the pane offers a readable dark version")
    func offersADarkVersion() throws {
        let (package, catalog) = try Self.site("neon")
        let model = DesignSettingsModel(package: package, themes: catalog)
        let before = DesignApplyService.darkRootVars(in: try Self.css(package))
        #expect(model.darkVersion(for: "color-primary") == nil)
        Self.set("color-primary", "#14693b", in: model)
        #expect(Self.value("dark-color-primary", in: model) == before["color-primary"])
        let version = try #require(model.darkVersion(for: "color-primary"))
        #expect(version == "#85b199")
        // Declined: a save changes the light color only.
        model.save()
        #expect(DesignApplyService.darkRootVars(in: try Self.css(package)) == before)
    }

    @Test("the offer comes back for the next light color, but not over a dark color the owner chose")
    func offersAgain() throws {
        let (package, catalog) = try Self.site("neon")
        let model = DesignSettingsModel(package: package, themes: catalog)
        Self.set("color-accent", "#14693b", in: model)
        model.useDarkVersion(for: "color-accent")
        #expect(Self.value("dark-color-accent", in: model) == "#85b199")
        #expect(model.darkVersion(for: "color-accent") == nil)
        Self.set("color-accent", "#7a1fa2", in: model)
        #expect(model.darkVersion(for: "color-accent") != nil)
        Self.set("dark-color-accent", "#ffffff", in: model)
        #expect(model.darkVersion(for: "color-accent") == nil)
        // A background has no offer.
        Self.set("color-background", "#fff8e7", in: model)
        #expect(model.darkVersion(for: "color-background") == nil)
    }

    @Test("the dark version of the main color goes to the links field too, until the owner sets it")
    func darkVersionOfLinks() throws {
        let (package, catalog) = try Self.site("memphis")
        let model = DesignSettingsModel(package: package, themes: catalog)
        Self.set("color-primary", "#14693b", in: model)
        model.useDarkVersion(for: "color-primary")
        #expect(Self.value("color-link-dark", in: model) == Self.value("dark-color-primary", in: model))
        Self.set("color-link-dark", "#ffffff", in: model)
        Self.set("color-primary", "#7a1fa2", in: model)
        model.useDarkVersion(for: "color-primary")
        #expect(Self.value("color-link-dark", in: model) == "#ffffff")
    }

    // MARK: - Warnings

    @Test("a warning names the mode, the text and where it is, and its fix changes that color only")
    func warnsAndFixes() throws {
        let (package, catalog) = try Self.site("neon")
        let model = DesignSettingsModel(package: package, themes: catalog)
        let before = model.darkColors
        Self.set("dark-color-text-muted", "#545c6d", in: model)
        let warning = try #require(model.colorWarnings.first)
        #expect(model.colorWarnings.count == 1)
        #expect(warning.token == "dark-color-text-muted")
        #expect(warning.isDark)
        #expect(warning.subject == .secondaryText)
        #expect(warning.ground == .pageAndCards)
        model.fix(warning)
        #expect(model.colorWarnings.isEmpty)
        #expect(model.darkColors.filter { $0.token != warning.token } == before.filter { $0.token != warning.token })
    }

    @Test("Fix All fixes the two modes")
    func fixesBothModes() throws {
        let (package, catalog) = try Self.site("neon")
        let model = DesignSettingsModel(package: package, themes: catalog)
        Self.set("color-text", "#dddddd", in: model)
        Self.set("dark-color-primary", "#0a1a3a", in: model)
        #expect(model.colorWarnings.map(\.token) == ["color-text", "dark-color-primary"])
        #expect(model.colorWarnings.map(\.subject) == [.text, .links])
        model.fixAllContrast()
        #expect(model.colorWarnings.isEmpty)
    }

    @Test("a background that no text can be read on beside the cards has a warning with no fix")
    func warningWithNoFix() throws {
        let (package, catalog) = try Self.site("neon")
        let model = DesignSettingsModel(package: package, themes: catalog)
        // White cards on a black page: no one color of text is readable enough on both.
        Self.set("dark-color-background", "#000000", in: model)
        Self.set("dark-color-surface", "#ffffff", in: model)
        let text = try #require(model.colorWarnings.first { $0.isDark && $0.subject == .text })
        #expect(text.ground == .cards)
        #expect(text.suggestedValue == nil || WCAGContrast.meetsAA(fg: text.suggestedValue!, bg: "#000000"))
        model.fixAllContrast()
        for warning in model.colorWarnings { #expect(warning.suggestedValue == nil) }
    }

    @Test("the samples show the form's colors in each mode")
    func samples() throws {
        let (package, catalog) = try Self.site("neon")
        let model = DesignSettingsModel(package: package, themes: catalog)
        Self.set("color-primary", "#ffee00", in: model)
        Self.set("dark-color-background", "#101010", in: model)
        let light = model.sampleColors(dark: false), dark = model.sampleColors(dark: true)
        #expect(light.button == "#ffee00" && light.buttonLabel == "#000000" && light.link == "#ffee00")
        #expect(dark.page == "#101010" && dark.button == "#78c7ff" && dark.link == "#78c7ff")
        #expect(light.page == "#ffffff")
    }
}
