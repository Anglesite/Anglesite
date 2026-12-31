import Foundation

/// The colour fields of the design settings pane, in light mode and in dark mode.
extension DesignSettingsModel {
    /// Text that is hard to read with the colours as they stand (#2021): one for each colour that a
    /// fix would change, whether that text is on the page, on cards or on both.
    public struct ColorWarning: Identifiable, Sendable, Equatable {
        /// What is hard to read.
        public enum Subject: String, Sendable {
            /// Body text.
            case text
            /// Dates, captions and other quiet text.
            case secondaryText
            /// Text links.
            case links
            /// The words on a filled button.
            case buttonLabels
        }

        /// What the text is on.
        public enum Ground: Sendable {
            /// The page background only.
            case page
            /// The card background only.
            case cards
            /// The two of them.
            case pageAndCards
        }

        /// The field that a fix changes, which is also the one that the pane marks.
        public let token: String
        /// Whether this is about dark mode.
        public let isDark: Bool
        /// What is hard to read.
        public let subject: Subject
        /// What it is on.
        public let ground: Ground
        /// The colour of the text, for a sample.
        public let foreground: String
        /// A colour behind it, for a sample.
        public let background: String
        /// A readable value for ``token``; `nil` when only another background helps.
        public let suggestedValue: String?
        /// The field and the text, which no other warning has.
        public var id: String { "\(token)|\(subject.rawValue)" }
    }

    /// The colours of a small page, for a sample of one mode. Each is a CSS colour.
    public struct SampleColors: Sendable, Equatable {
        /// The page background.
        public let page: String
        /// The card background.
        public let card: String
        /// Body text.
        public let text: String
        /// Secondary text.
        public let secondaryText: String
        /// Links; `nil` when the site's own style sheet decides it in a way that Anglesite can't read.
        public let link: String?
        /// A filled button.
        public let button: String
        /// The words on it.
        public let buttonLabel: String
        /// The accent.
        public let accent: String
    }

    /// The light fields that ``darkVersion(for:)`` can offer a match for. A new background says little
    /// about the one for the other mode.
    static let matchableTokens = ["color-primary", "color-accent"]

    /// The tokens of the dark fields, in form order.
    static func darkColorTokens(link: DarkLink) -> [String] {
        var tokens = colorTokens.map { DesignDocumentTokenMapping.darkKeyPrefix + $0 }
        if link == .field { tokens.insert("color-link-dark", at: 1) }
        return tokens
    }

    /// Whether the dark link colour needs a field. With one value for links and buttons, which is how
    /// almost every theme has it, the main colour sets both.
    static func darkLink(css: [String: String], theme: Theme?) -> DarkLink {
        guard let link = css["color-link-dark"] else { return .none }
        let isOwn = asWritten("color-link-dark", link)?.lowercased()
            != asWritten("color-primary", css["color-primary"])?.lowercased()
        let isThemes = theme.map { $0.cssVars["color-link-dark"] != $0.cssVars["dark-color-primary"] } ?? false
        return isOwn || isThemes ? .field : .followsMain
    }

    /// The colour fields whose text is not a colour Anglesite can use, by token — the pane marks
    /// them. An empty field is not listed: it just leaves that colour as it is.
    public var invalidColorTokens: Set<String> {
        Set((colors + darkColors).filter {
            !$0.value.isEmpty && DesignDocumentTokenMapping.checked($0.value, as: .color) == nil
        }.map(\.token))
    }

    /// The colours that a page has in one mode, by their names in the style sheet.
    private func palette(dark: Bool) -> [String: String] {
        let vars = originalVars.merging(cssVars) { _, new in new }
        let light = vars.filter { !DesignApplyService.isDarkPaletteKey($0.key) }
        guard dark else { return light }
        var own = DesignApplyService.darkBlockVars(vars)
        if darkLink == .none { own["color-link-dark"] = nil }
        // Dark mode keeps each light value that its own block doesn't set.
        return light.merging(own) { _, own in own }
    }

    /// The token that text links read in dark mode; `nil` when it isn't one that Anglesite knows. A theme
    /// pack's links have a variable of their own, which the main colour doesn't change in dark mode.
    private var darkLinkToken: String? {
        if darkLink != .none { return "color-link-dark" }
        return originalVars["color-link"]?.filter { $0 != " " } == "var(--color-primary)" ? "color-primary" : nil
    }

    /// The value that an empty field leaves in place, so that the pane can show it.
    ///
    /// - Parameter token: The token of a light or dark field.
    /// - Returns: The site's own value; `nil` for a dark field that uses the light value, and for a
    ///   colour that the site doesn't set.
    public func siteValue(of token: String) -> String? { originalVars[token] }

    // MARK: - Readability

    /// The text that is hard to read, light mode first. Advisory: warnings never block ``save()``.
    public var colorWarnings: [ColorWarning] {
        warnings(dark: false) + (offersDarkColors ? warnings(dark: true) : [])
    }

    private func warnings(dark: Bool) -> [ColorWarning] {
        let palette = palette(dark: dark)
        var pairs = DesignTokenContrastAudit.pairs
        if dark {
            let link = darkLinkToken
            pairs = link == "color-link-dark"
                ? DesignTokenContrastAudit.darkPairs
                : pairs.filter { link != nil || ($0.place != .links && $0.place != .cardLinks) }
        }
        let findings = DesignTokenContrastAudit.findings(for: palette, pairs: pairs)
        let grounds = ["color-background", "color-surface"].compactMap { palette[$0] }
            .filter(DesignDocumentTokenMapping.isCheckableHex)

        func warning(_ subject: ColorWarning.Subject, page: DesignTokenContrastAudit.Place, card: DesignTokenContrastAudit.Place?) -> ColorWarning? {
            let onPage = findings.first { $0.pair.place == page }
            let onCard = card.flatMap { card in findings.first { $0.pair.place == card } }
            guard let finding = onPage ?? onCard, let value = palette[finding.pair.adjustedToken] else { return nil }
            let name = finding.pair.adjustedToken
            var token = dark ? DesignApplyService.darkPaletteKey(name) : name
            if token == "color-link-dark", darkLink == .followsMain { token = "dark-color-primary" }
            return ColorWarning(
                token: token, isDark: dark, subject: subject,
                ground: onPage == nil ? .cards : onCard == nil ? .page : .pageAndCards,
                foreground: finding.foreground, background: finding.background,
                suggestedValue: Self.readable(value, on: subject == .buttonLabels ? [palette["color-background"]].compactMap { $0 } : grounds))
        }
        let links = warning(.links, page: .links, card: .cardLinks)
        // Fixing the links fixes the buttons too when one colour is for both.
        // A theme pack has white words on its buttons in dark mode, whatever the page colour is.
        let checksButtons = !picksButtonLabels && (!dark || darkLinkToken != nil)
        let buttons = !checksButtons ? nil : warning(.buttonLabels, page: .buttonLabels, card: nil)
        return [
            links,
            buttons?.token == links?.token ? nil : buttons,
            warning(.text, page: .bodyText, card: .cardText),
            warning(.secondaryText, page: .secondaryText, card: .cardSecondaryText),
        ].compactMap { $0 }
    }

    /// `value`, darker or lighter until it can be read on each of `grounds`; `nil` when no shade can.
    private static func readable(_ value: String, on grounds: [String]) -> String? {
        var result = value
        // One ground can push the colour back from another, so stop after a few rounds.
        for _ in grounds {
            for ground in grounds { result = WCAGContrast.suggestReadable(fg: result, bg: ground) }
        }
        return grounds.allSatisfy { WCAGContrast.meetsAA(fg: result, bg: $0) } ? result : nil
    }

    /// Accepts the suggested colour of `warning`. A no-op when it has none.
    public func fix(_ warning: ColorWarning) {
        if let value = warning.suggestedValue { set(warning.token, to: value) }
    }

    /// Accepts every suggested colour, in light mode and in dark mode.
    public func fixAllContrast() {
        colorWarnings.forEach(fix)
    }

    private func set(_ token: String, to value: String) {
        if let index = colors.firstIndex(where: { $0.token == token }) { colors[index].value = value }
        if let index = darkColors.firstIndex(where: { $0.token == token }) { darkColors[index].value = value }
    }

    // MARK: - The dark version of a new light colour

    /// A dark mode value that goes with a light colour the owner changed: the same colour, light
    /// enough to read on the dark page and its cards. The pane offers it and never sets it by itself,
    /// because a theme can have another colour in dark mode on purpose.
    ///
    /// - Parameter token: A light field, e.g. `color-primary`.
    /// - Returns: `nil` when there is nothing to offer: the light colour is as it was, the owner chose
    ///   a dark one already, dark mode uses the light value, or a colour isn't one Anglesite can measure.
    public func darkVersion(for token: String) -> String? {
        let darkToken = DesignDocumentTokenMapping.darkKeyPrefix + token
        guard Self.matchableTokens.contains(token),
              let light = cssVars[token], light != Self.asWritten(token, originalVars[token]),
              let color = WCAGContrast.hexToRGB(light),
              let dark = darkColors.first(where: { $0.token == darkToken })?.value, !dark.isEmpty,
              isUntouched(darkToken) else { return nil }
        let palette = palette(dark: true)
        guard let page = palette["color-background"].flatMap(WCAGContrast.hexToRGB),
              let card = palette["color-surface"].flatMap(WCAGContrast.hexToRGB) else { return nil }
        // The same grounds as for a theme in the colours of a logo (`Theme.recolored(_:)`).
        let grounds = [page, card, page.mixed(with: .white, by: 0.17)]
        let version = color.readable(on: grounds, dark: true).hex
        guard version != dark.lowercased(),
              grounds.allSatisfy({ WCAGContrast.meetsAA(fg: version, bg: $0.hex) }) else { return nil }
        return version
    }

    /// Sets the dark colour that ``darkVersion(for:)`` offers. A no-op when it offers none.
    ///
    /// - Parameter token: A light field, e.g. `color-primary`.
    public func useDarkVersion(for token: String) {
        guard let version = darkVersion(for: token) else { return }
        var targets = [DesignDocumentTokenMapping.darkKeyPrefix + token]
        // Links are in the main colour, so they go with it until the owner gives them another.
        if token == "color-primary", isUntouched("color-link-dark") { targets.append("color-link-dark") }
        for target in targets {
            set(target, to: version)
            appliedDarkVersions[target] = version
        }
    }

    /// Whether a dark field still has the value from the site, or one from ``useDarkVersion(for:)``.
    private func isUntouched(_ darkToken: String) -> Bool {
        guard let value = darkColors.first(where: { $0.token == darkToken })?.value else { return false }
        return value == (originalVars[darkToken] ?? "") || value == appliedDarkVersions[darkToken]
    }

    // MARK: - The theme's colours

    /// The name of the site's theme, when ``useThemeColors(dark:)`` can put its colours back.
    public var themeName: String? { siteTheme?.name }

    /// The theme's own value for a field. A colour that the theme leaves out is the template's.
    private func themeColor(_ token: String) -> String? {
        guard let siteTheme else { return nil }
        if let own = siteTheme.cssVars[token] { return own }
        guard DesignApplyService.isDarkPaletteKey(token) else { return DesignApplyService.templateLightValues[token] }
        return DesignApplyService.templateDarkPalette.first { DesignApplyService.darkPaletteKey($0.key) == token }?.value
    }

    /// Whether the fields of one mode have the theme's own colours.
    ///
    /// - Parameter dark: `true` for dark mode.
    /// - Returns: `true` too when the site has no theme that the pane knows.
    public func hasThemeColors(dark: Bool) -> Bool {
        (dark ? darkColors : colors).allSatisfy { field in
            guard let own = themeColor(field.token) else { return true }
            return Self.asWritten(field.token, field.value)?.lowercased() == own.lowercased()
        }
    }

    /// Puts the theme's own colours in the fields of one mode. The site changes only on ``save()``.
    ///
    /// - Parameter dark: `true` for dark mode.
    public func useThemeColors(dark: Bool) {
        for field in dark ? darkColors : colors {
            if let own = themeColor(field.token) { set(field.token, to: own) }
        }
    }

    // MARK: - Samples

    /// The colours for the sample of one mode, as the fields stand.
    ///
    /// - Parameter dark: `true` for dark mode.
    /// - Returns: The template's own value for a colour that neither the site nor the form has.
    public func sampleColors(dark: Bool) -> SampleColors {
        let palette = palette(dark: dark)
        let template = dark ? DesignApplyService.templateDarkPalette : DesignApplyService.templateLightValues
        func color(_ name: String) -> String {
            palette[name] ?? template[name] ?? DesignApplyService.templateDarkPalette[name] ?? "#808080"
        }
        let button = color("color-primary")
        // The rule for `--color-on-primary` in the template's style sheet.
        let isDarkButton = WCAGContrast.hexToRGB(button).map { WCAGContrast.relativeLuminance($0) <= 0.179 } ?? true
        return SampleColors(
            page: color("color-background"), card: color("color-surface"),
            text: color("color-text"), secondaryText: color("color-text-muted"),
            link: dark ? darkLinkToken.map(color) : button,
            button: button, buttonLabel: isDarkButton ? "#ffffff" : "#000000",
            accent: color("color-accent"))
    }
}
