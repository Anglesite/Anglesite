import Foundation
import Observation

/// Drives the design settings pane (#2555): a form over the site's `DESIGN.md` — name,
/// description, colours, fonts, text size, corners, shadows, page width and "Always"/"Never"
/// rules, the fields a design-system generator such as the Kunu Labs one asks for.
///
/// Each colour has a value for light mode and one for dark mode. The colour fields' rules (warnings,
/// the dark version of a new light colour, the theme's own colours) are in an extension.
///
/// The pane opens on what the site shows now: the `global.css` values, with `DESIGN.md` filling
/// any token `global.css` lacks. Saving writes the changed values into `global.css` and into
/// `DESIGN.md` through ``DesignDocumentEditor``, so the rest of an imported or hand-written
/// `DESIGN.md` stays as it was, and brings every token `DESIGN.md` already has into step with
/// `global.css`. A file Anglesite generated becomes the owner's on the first save (its marker is
/// removed); later design applies then keep its tokens in step instead of replacing it.
@MainActor @Observable
public final class DesignSettingsModel: Identifiable {
    /// How rounded corners are — one choice sets the template's three radii.
    public enum Corners: String, CaseIterable, Sendable {
        /// No rounding.
        case square
        /// A little rounding.
        case slight
        /// The template's own default.
        case rounded
        /// Very round: pill-shaped buttons.
        case pill
        /// Radii that match none of the choices above; saving leaves them as they are.
        case custom

        /// `radius-sm`, `radius-md` and `radius-lg` for this choice; `nil` for ``custom``.
        public var radii: (sm: String, md: String, lg: String)? {
            switch self {
            case .square: return ("0", "0", "0")
            case .slight: return ("0.125rem", "0.25rem", "0.5rem")
            case .rounded: return ("0.25rem", "0.5rem", "1rem")
            case .pill: return ("0.5rem", "1rem", "9999px")
            case .custom: return nil
            }
        }

        /// The choice whose radii are exactly these, or ``custom``.
        static func matching(sm: String?, md: String?, lg: String?) -> Corners {
            allCases.first { corners in
                guard let radii = corners.radii else { return false }
                return radii.sm == sm && radii.md == md && radii.lg == lg
            } ?? .custom
        }
    }

    /// How large body text is — sets `font-size-body`.
    public enum TextSize: String, CaseIterable, Sendable {
        /// A little smaller than the template's.
        case small
        /// The template's own default.
        case standard
        /// A little larger.
        case large
        /// Larger still.
        case extraLarge
        /// A size that matches none of the choices above; saving leaves it as it is.
        case custom

        /// `font-size-body` for this choice; `nil` for ``custom``.
        public var value: String? {
            switch self {
            case .small: return "0.9375rem"
            case .standard: return "1rem"
            case .large: return "1.125rem"
            case .extraLarge: return "1.25rem"
            case .custom: return nil
            }
        }

        /// The choice whose size is `value` — the template's own when the site sets none.
        static func matching(_ value: String?) -> TextSize {
            allCases.first { $0.value == (value ?? "1rem") } ?? .custom
        }
    }

    /// How wide the page's content gets — sets `content-width`.
    public enum PageWidth: String, CaseIterable, Sendable {
        /// About a book page: easy to read, more space either side.
        case narrow
        /// The template's own default.
        case standard
        /// Wider, for galleries and tables.
        case wide
        /// The whole window.
        case full
        /// A width that matches none of the choices above; saving leaves it as it is.
        case custom

        /// `content-width` for this choice; `nil` for ``custom``.
        public var value: String? {
            switch self {
            case .narrow: return "48rem"
            case .standard: return "72rem"
            case .wide: return "90rem"
            case .full: return "100%"
            case .custom: return nil
            }
        }

        /// The choice whose width is `value` — the template's own when the site sets none.
        static func matching(_ value: String?) -> PageWidth {
            allCases.first { $0.value == (value ?? "72rem") } ?? .custom
        }
    }

    /// How much cards and other raised things stand off the page — sets `shadow-sm` and
    /// `shadow-md`.
    public enum Shadows: String, CaseIterable, Sendable {
        /// Flat: the template's own default.
        case flat
        /// A light shadow.
        case soft
        /// A clear shadow.
        case strong
        /// Shadows that match none of the choices above; saving leaves them as they are.
        case custom

        /// `shadow-sm` and `shadow-md` for this choice; `nil` for ``custom``.
        public var values: (sm: String, md: String)? {
            switch self {
            case .flat: return ("none", "none")
            case .soft: return ("0 1px 2px rgb(0 0 0 / 0.06)", "0 2px 8px rgb(0 0 0 / 0.08)")
            case .strong: return ("0 1px 3px rgb(0 0 0 / 0.12)", "0 6px 16px rgb(0 0 0 / 0.16)")
            case .custom: return nil
            }
        }

        /// The choice whose shadows are exactly these — flat when the site sets none.
        static func matching(sm: String?, md: String?) -> Shadows {
            allCases.first { choice in
                guard let values = choice.values else { return false }
                return values.sm == (sm ?? "none") && values.md == (md ?? "none")
            } ?? .custom
        }
    }

    /// Why ``turnOnSizes()`` didn't turn on the text size, shadows and page width fields.
    public enum SizesFailure: Equatable, Sendable {
        /// Reading or writing the stylesheet failed; `message` says why.
        case writeFailed(message: String)
    }

    /// One colour field: the template token it sets and its current value.
    public struct ColorField: Identifiable, Sendable, Equatable {
        /// The template token, e.g. `color-primary` or `dark-color-primary`; also the identity.
        public let token: String
        /// The value, as hex.
        public var value: String
        /// The token, for `Identifiable`.
        public var id: String { token }
    }

    /// Stable identity for sheet presentation.
    public let id = UUID()
    /// The design's name — the front matter's `name`.
    public var name: String
    /// One sentence on the design — the front matter's `description`.
    public var summary: String
    /// The colour fields, in form order: the values for light mode, or for both modes on a site that
    /// has no dark mode (``offersDarkColors``).
    public var colors: [ColorField]
    /// The same colours in dark mode, under their `dark-` keys, and `color-link-dark` when the site or
    /// its theme has a link colour of its own there. A field is empty when dark mode uses the light
    /// value. No fields on a site that has no dark mode.
    public var darkColors: [ColorField]
    /// `true` when the site's `global.css` has a dark palette to write to.
    public let offersDarkColors: Bool
    /// The heading font list.
    public var headingFont: String
    /// The body font list.
    public var bodyFont: String
    /// How rounded corners are.
    public var corners: Corners
    /// How large body text is.
    public var textSize: TextSize
    /// How wide the page's content gets.
    public var pageWidth: PageWidth
    /// How much cards stand off the page.
    public var shadows: Shadows
    /// "Always" rules, one per line.
    public var alwaysRules: String
    /// "Never" rules, one per line.
    public var neverRules: String
    /// `true` when the file's "Always" rules are more than a flat list (prose, nested items, a
    /// deeper heading): the pane shows them as editable only in `DESIGN.md` itself, because
    /// replacing them would drop what the form can't show.
    public let alwaysRulesLocked: Bool
    /// The same for the "Never" rules.
    public let neverRulesLocked: Bool
    /// `true` when the site's radii matched none of the choices when the pane opened, so the
    /// "as in your design file" choice stays on offer after the owner tries another one.
    public private(set) var offersCustomCorners: Bool
    /// The same for the text size. Read again after ``turnOnSizes()``, from the values it wrote.
    public private(set) var offersCustomTextSize: Bool
    /// The same for the page width.
    public private(set) var offersCustomPageWidth: Bool
    /// The same for the shadows.
    public private(set) var offersCustomShadows: Bool
    /// `true` when the site's `global.css` has the rules that read the text size, page width and
    /// shadow tokens. A site made before they were added (#2555) has its own copy of the
    /// stylesheet without them, so the pane hides those fields rather than offer settings that
    /// change nothing, and offers ``turnOnSizes()`` instead.
    public internal(set) var offersSizes: Bool
    /// Why the last ``turnOnSizes()`` didn't turn the fields on; `nil` when it did, or before it
    /// was called.
    public internal(set) var sizesFailure: SizesFailure?
    /// Size tokens the site's stylesheet keeps to itself on a site made before #2573: rules
    /// inside `@media` or `@layer`, or a `font` shorthand Anglesite can't read, set them, so the
    /// size-rules block left them out and the pane hides their choices.
    public internal(set) var heldBackSizeTokens: Set<String>
    /// `true` when the theme changes the colors of a photo on the site, or when the owner turned that
    /// off, so that the pane offers ``matchesPhotos``.
    public let offersPhotoColors: Bool
    /// Whether photos take the colors of the theme. `false` shows them in their own colors.
    public var matchesPhotos: Bool
    /// Outcome of the last ``save()``; `nil` until then.
    public internal(set) var saveResult: Result<AppliedDesign, DesignApplyError>?

    /// The template tokens the colour fields set, in form order.
    public static let colorTokens = [
        "color-primary", "color-accent", "color-background", "color-surface", "color-text", "color-text-muted",
    ]
    /// The `## ` section and its aliases that hold the rules.
    static let rulesSection = ["Do's and Don'ts", "Dos and Don'ts", "Do's & Don'ts", "Do and Don't"]

    /// How the dark link colour goes with the dark main colour.
    enum DarkLink { case none, followsMain, field }
    let darkLink: DarkLink
    /// The theme that the site's style file belongs to; `nil` when it has none of the catalog's.
    let siteTheme: Theme?
    /// `true` when `global.css` picks the words on a button itself, so that any main colour is readable.
    let picksButtonLabels: Bool
    /// The dark versions that ``useDarkVersion(for:)`` set, by field.
    var appliedDarkVersions: [String: String] = [:]

    /// Values from ``use(_:)`` that no field of the form can show.
    private var importedVars: [String: String] = [:]

    private let package: AnglesitePackage
    /// `DESIGN.md` as it was when the pane opened; `nil` when the site has none.
    private let originalMarkdown: String?
    /// The text edits start from: the site's `DESIGN.md`, or — when it has none — one rendered
    /// from its current tokens, so a first save writes a whole design file, not a bare stub.
    private let baseMarkdown: String
    /// The template values the form opened with, to tell which ones the owner changed. The size
    /// values are read again after ``turnOnSizes()`` writes them.
    private(set) var originalVars: [String: String]
    /// The template values `DESIGN.md` gives, which fill any token `global.css` lacks.
    private let designVars: [String: String]
    private let originalName: String
    private let originalSummary: String
    private let originalAlways: [String]
    private let originalNever: [String]
    /// What `global.css` says now. ``save()`` changes it with the file.
    private var originalMatchesPhotos: Bool
    /// `true` from the moment that ``save()`` wrote the photo choice until a save succeeds, because
    /// only then is the file committed.
    private var photoChoiceNeedsCommit = false

    /// Opens the pane on `package`'s current design.
    ///
    /// - Parameters:
    ///   - package: The site.
    ///   - themes: The themes that the site's can be one of, for ``useThemeColors(dark:)``. Without
    ///     them the pane can't tell which colours are the theme's.
    public init(package: AnglesitePackage, themes: ThemeCatalog? = nil) {
        self.package = package
        let designURL = package.sourceURL.appendingPathComponent(DesignApplyService.designContextRelativePath)
        let markdown = try? String(contentsOf: designURL, encoding: .utf8)
        originalMarkdown = markdown
        let document = DesignDocumentParser.parse(markdown ?? "")
        let mapping = DesignDocumentTokenMapping.map(document)
        let css = (try? String(
            contentsOf: package.sourceURL.appendingPathComponent(DesignApplyService.globalCSSRelativePath),
            encoding: .utf8)) ?? ""
        designVars = mapping.cssVars
        let vars = Self.currentVars(design: mapping.cssVars, css: css)
        originalVars = vars
        baseMarkdown = markdown ?? DesignContextDocument.render(
            axes: nil, cssVars: vars, brandVoicePreamble: nil, freedesignmdSystem: nil, appliedThemeOrPackID: nil)

        let name = document.name ?? ""
        originalName = name
        self.name = name
        originalSummary = document.description ?? ""
        summary = originalSummary
        colors = Self.colorTokens.map { ColorField(token: $0, value: vars[$0] ?? "") }
        let siteTheme = themes.flatMap { ThemeFiles.theme(ofSiteAt: package.sourceURL, css: css, in: $0) }
        self.siteTheme = siteTheme
        let darkCSS = DesignApplyService.darkRootVars(in: css)
        offersDarkColors = !darkCSS.isEmpty
        let darkLink = Self.darkLink(css: darkCSS, theme: siteTheme)
        self.darkLink = darkLink
        darkColors = darkCSS.isEmpty ? [] : Self.darkColorTokens(link: darkLink).map {
            ColorField(token: $0, value: vars[$0] ?? "")
        }
        picksButtonLabels = css.contains("--color-on-primary:")
        headingFont = vars["font-heading"] ?? ""
        bodyFont = vars["font-body"] ?? ""
        let corners = Corners.matching(sm: vars["radius-sm"], md: vars["radius-md"], lg: vars["radius-lg"])
        self.corners = corners
        offersCustomCorners = corners == .custom
        let matchesPhotos = !PhotoColorRules.keepsTrueColors(css)
        originalMatchesPhotos = matchesPhotos
        self.matchesPhotos = matchesPhotos
        offersPhotoColors = !matchesPhotos || PhotoColorRules.applies(to: package.sourceURL)
        offersSizes = Self.readsSizeTokens(css)
        heldBackSizeTokens = Self.heldBackSizeTokens(in: css)
        let textSize = TextSize.matching(vars["font-size-body"])
        self.textSize = textSize
        offersCustomTextSize = textSize == .custom
        let pageWidth = PageWidth.matching(vars["content-width"])
        self.pageWidth = pageWidth
        offersCustomPageWidth = pageWidth == .custom
        let shadows = Shadows.matching(sm: vars["shadow-sm"], md: vars["shadow-md"])
        self.shadows = shadows
        offersCustomShadows = shadows == .custom
        let always = DesignDocumentEditor.flatListItems(markdown ?? "", section: Self.rulesSection, subsection: "Always")
        let never = DesignDocumentEditor.flatListItems(markdown ?? "", section: Self.rulesSection, subsection: "Never")
        alwaysRulesLocked = always == nil
        neverRulesLocked = never == nil
        originalAlways = always ?? []
        originalNever = never ?? []
        alwaysRules = originalAlways.joined(separator: "\n")
        neverRules = originalNever.joined(separator: "\n")
    }

    /// The template values the form holds now: only values that pass the import checks
    /// (``DesignDocumentTokenMapping``), so a half-typed colour is never written.
    public var cssVars: [String: String] {
        var vars = importedVars
        for field in colors + darkColors {
            if let value = DesignDocumentTokenMapping.checked(field.value, as: .color) { vars[field.token] = value }
        }
        if darkLink == .followsMain { vars["color-link-dark"] = vars["dark-color-primary"] }
        if let value = DesignDocumentTokenMapping.checked(headingFont, as: .fontFamily) { vars["font-heading"] = value }
        if let value = DesignDocumentTokenMapping.checked(bodyFont, as: .fontFamily) { vars["font-body"] = value }
        if let radii = corners.radii {
            vars["radius-sm"] = radii.sm
            vars["radius-md"] = radii.md
            vars["radius-lg"] = radii.lg
        }
        if offersSizes {
            let heldBack = heldBackSizeTokens
            if let size = textSize.value, !heldBack.contains("font-size-body") { vars["font-size-body"] = size }
            if let width = pageWidth.value, !heldBack.contains("content-width") { vars["content-width"] = width }
            if let values = shadows.values, heldBack.isDisjoint(with: ["shadow-sm", "shadow-md"]) {
                vars["shadow-sm"] = values.sm
                vars["shadow-md"] = values.md
            }
        }
        return vars
    }

    /// What the pane shows for each token: `global.css` is what the site shows, so it wins —
    /// its top-level `:root` and dark block, then the defaults of ``DesignSizeRules``' block — and `DESIGN.md`
    /// fills what `global.css` lacks. A size token that only points at another
    /// (`var(--ap-measure)`) is read as the value it stands for, so the pickers can match it.
    nonisolated static func currentVars(design: [String: String], css: String) -> [String: String] {
        // `siteVars` also reads the dark block, under the `dark-` keys.
        let fromCSS = DesignApplyService.siteVars(in: css)
            .merging(DesignSizeRules.blockVars(in: css)) { site, _ in site }
        var vars = design.merging(fromCSS) { _, fromCSS in fromCSS }
        for token in DesignSizeRules.tokens.map({ $0.name }) {
            if let value = fromCSS[token] { vars[token] = DesignSizeRules.resolved(value, in: css) }
        }
        return vars
    }

    /// The site's design tokens as the pane shows them, with the changes that are not saved yet, for
    /// another design tool. Throws when `global.css` can't be read.
    public func tokensExport() throws -> DesignTokensExport {
        let css = try String(
            contentsOf: package.sourceURL.appendingPathComponent(DesignApplyService.globalCSSRelativePath), encoding: .utf8)
        let name = name.trimmingCharacters(in: .whitespaces)
        return try DesignTokensExport(
            name: name.isEmpty ? package.url.deletingPathExtension().lastPathComponent : name,
            css: DesignApplyService.upsertRootVars(changedVars, in: css) ?? css)
    }

    /// What a file with design tokens changes in the form, and the names of the tokens that the site has
    /// no use for. Nothing changes until ``use(_:)`` and then ``save()``.
    public func changes(from file: DesignTokensImport) -> (changes: [DesignTokensImport.Change], unused: [String]) {
        file.changes(to: originalVars.merging(cssVars) { _, shown in shown })
    }

    /// Puts imported values in the form.
    public func use(_ changes: [DesignTokensImport.Change]) {
        let values = Dictionary(changes.map { ($0.token, $0.after) }) { _, last in last }
        importedVars.merge(values) { _, new in new }
        for index in colors.indices { colors[index].value = values[colors[index].token] ?? colors[index].value }
        for index in darkColors.indices { darkColors[index].value = values[darkColors[index].token] ?? darkColors[index].value }
        headingFont = values["font-heading"] ?? headingFont
        bodyFont = values["font-body"] ?? bodyFont
        // A choice of the form sets these, unless no choice has the values.
        let vars = originalVars.merging(cssVars) { _, shown in shown }.merging(values) { _, new in new }
        corners = .matching(sm: vars["radius-sm"], md: vars["radius-md"], lg: vars["radius-lg"])
        offersCustomCorners = offersCustomCorners || corners == .custom
        guard offersSizes else { return }
        textSize = .matching(vars["font-size-body"])
        offersCustomTextSize = offersCustomTextSize || textSize == .custom
        pageWidth = .matching(vars["content-width"])
        offersCustomPageWidth = offersCustomPageWidth || pageWidth == .custom
        shadows = .matching(sm: vars["shadow-sm"], md: vars["shadow-md"])
        offersCustomShadows = offersCustomShadows || shadows == .custom
    }

    /// Adds the rules that read the text size, shadow and page width tokens to the end of a site's
    /// `global.css` made before the template had them (``DesignSizeRules``), then shows those
    /// fields. No existing line of the file changes, and each default it adds is the value the
    /// file used before, so the site keeps its look until the owner picks a size. A block that
    /// was partly deleted gets its missing parts back. The size fields are then read again from
    /// the file, so they show what the site uses; unsaved changes to the other fields are kept.
    /// Lands any failure in ``sizesFailure``.
    public func turnOnSizes() {
        let cssURL = package.sourceURL.appendingPathComponent(DesignApplyService.globalCSSRelativePath)
        do {
            var css = try String(contentsOf: cssURL, encoding: .utf8)
            // `nil` when the file already reads the tokens: another window or an agent added
            // them since the pane opened.
            if let updated = DesignSizeRules.appending(to: css) {
                try updated.write(to: cssURL, atomically: true, encoding: .utf8)
                css = updated
                SettingsCommitter.commitDesign(
                    .success(AppliedDesign(updatedVars: [:], writtenFiles: [DesignApplyService.globalCSSRelativePath])),
                    in: package.sourceURL)
            }
            offersSizes = Self.readsSizeTokens(css)
            heldBackSizeTokens = Self.heldBackSizeTokens(in: css)
            sizesFailure = nil
            reloadSizes(from: css)
        } catch {
            sizesFailure = .writeFailed(message: (error as NSError).localizedDescription)
        }
    }

    /// Sets the text size, page width and shadow fields, and the values they count changes
    /// from, to what `css` gives. The other fields keep what the owner typed.
    private func reloadSizes(from css: String) {
        let vars = Self.currentVars(design: designVars, css: css)
        for token in DesignSizeRules.tokens.map({ $0.name }) {
            originalVars[token] = vars[token]
        }
        textSize = TextSize.matching(vars["font-size-body"])
        offersCustomTextSize = textSize == .custom
        pageWidth = PageWidth.matching(vars["content-width"])
        offersCustomPageWidth = pageWidth == .custom
        shadows = Shadows.matching(sm: vars["shadow-sm"], md: vars["shadow-md"])
        offersCustomShadows = shadows == .custom
    }

    /// `true` when `css` has a rule that reads each of the body text size, the page width and
    /// the card shadow.
    nonisolated static func readsSizeTokens(_ css: String) -> Bool {
        let heldBack = heldBackSizeTokens(in: css)
        return ["font-size-body", "content-width", "shadow-md"].allSatisfy {
            css.contains("var(--\($0)") || heldBack.contains($0)
        }
    }

    /// The size tokens ``DesignSizeRules``' block left out of `css`, because the file sets them
    /// in a way the block would override; empty when the file has no block.
    nonisolated static func heldBackSizeTokens(in css: String) -> Set<String> {
        DesignSizeRules.hasBlock(css) ? Set(DesignSizeRules.heldBackTokens(in: css).keys) : []
    }

    /// The values the owner changed since the pane opened. A size the site doesn't set yet
    /// counts as the template's own, so opening and saving the pane doesn't add one.
    var changedVars: [String: String] {
        cssVars.filter { Self.asWritten($0.key, originalVars[$0.key] ?? Self.templateDefaults[$0.key]) != $0.value }
    }

    /// The template's own values for the size tokens, which the stylesheet's rules fall back to.
    static let templateDefaults: [String: String] = [
        "font-size-body": "1rem", "content-width": "72rem", "shadow-sm": "none", "shadow-md": "none",
    ]

    /// `value` as the form would write it, so a hand-written `#fff` or `Inter` in `global.css`
    /// doesn't count as a change the moment the pane opens.
    static func asWritten(_ token: String, _ value: String?) -> String? {
        guard let value else { return nil }
        if token.hasPrefix("color-") || token.hasPrefix("dark-color-") { return DesignDocumentTokenMapping.checked(value, as: .color) ?? value }
        if token == "font-heading" || token == "font-body" {
            return DesignDocumentTokenMapping.checked(value, as: .fontFamily) ?? value
        }
        return value
    }

    /// `DESIGN.md` as it will be after ``save()``: the file the site has (or a new one) with the
    /// changed values and rules set in place, every token it already has brought into step with
    /// `global.css`, and — once anything changed — Anglesite's marker removed.
    public var designMarkdown: String {
        designMarkdown(from: baseMarkdown, syncingTo: originalVars.merging(cssVars) { _, new in new })
    }

    /// The same edits made to `base` — the text when the pane opened, or the file as it is at
    /// save time — with the tokens it already has brought into step with `siteVars`.
    private func designMarkdown(from base: String, syncingTo siteVars: [String: String]) -> String {
        var values = DesignDocumentSync.values(for: changedVars, in: base)
        var removed: Set<String> = []
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        if trimmedName != originalName {
            if trimmedName.isEmpty { removed.insert("name") } else { values["name"] = trimmedName }
        }
        let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedSummary != originalSummary {
            if trimmedSummary.isEmpty { removed.insert("description") } else { values["description"] = trimmedSummary }
        }
        var markdown = DesignDocumentEditor.settingValues(base, values)
        markdown = DesignDocumentEditor.removingValues(markdown, removed)
        markdown = DesignDocumentSync.updatingExistingTokens(markdown, to: siteVars)
        for (subsection, items) in changedRules {
            // `nil` only for a locked list, which `changedRules` never holds.
            if let replaced = DesignDocumentEditor.replacingFlatList(
                markdown, section: Self.rulesSection, subsection: subsection, items: items) {
                markdown = replaced
            }
        }
        guard markdown != base else { return base }
        return DesignDocumentEditor.removingOwnershipMarker(markdown)
    }

    /// The rules lists the owner changed, by subsection; a locked list is never included.
    private var changedRules: [(subsection: String, items: [String])] {
        var changed: [(subsection: String, items: [String])] = []
        if !alwaysRulesLocked, Self.lines(alwaysRules) != originalAlways { changed.append(("Always", Self.lines(alwaysRules))) }
        if !neverRulesLocked, Self.lines(neverRules) != originalNever { changed.append(("Never", Self.lines(neverRules))) }
        return changed
    }

    /// `true` when the owner changed something. A `DESIGN.md` that had fallen out of step with
    /// `global.css` doesn't count by itself; it is brought into step on the next save.
    public var hasChanges: Bool {
        !changedVars.isEmpty
            || name.trimmingCharacters(in: .whitespaces) != originalName
            || summary.trimmingCharacters(in: .whitespacesAndNewlines) != originalSummary
            || !changedRules.isEmpty
            || matchesPhotos != originalMatchesPhotos
            || photoChoiceNeedsCommit
    }

    /// Writes the changed values into `global.css` and the new `DESIGN.md`, landing the outcome in
    /// ``saveResult``. No entry goes into `docs/brand.md`: these are adjustments, not a new design.
    public func save() {
        let designURL = package.sourceURL.appendingPathComponent(DesignApplyService.designContextRelativePath)
        let cssURL = package.sourceURL.appendingPathComponent(DesignApplyService.globalCSSRelativePath)
        // The photo choice is written into the whole file, so a file that can't be read must stay as it is.
        guard matchesPhotos == originalMatchesPhotos || (try? String(contentsOf: cssURL, encoding: .utf8)) != nil else {
            saveResult = .failure(.missingGlobalCSS)
            return
        }
        // Make the edits to the file as it is now, not as it was when the pane opened, so a
        // change an agent or another window made meanwhile is kept.
        let current = try? String(contentsOf: designURL, encoding: .utf8)
        let input = DesignApplyInput(
            cssVars: changedVars, rationaleMarkdown: nil,
            brandSummary: summary.isEmpty ? "Updated the design settings." : summary,
            sourceLabel: "Design settings", recordsBrandEntry: false)
        let result = DesignApplyService.apply(input, to: package)
        guard case .success(var applied) = result else {
            saveResult = result
            return
        }
        // Bring DESIGN.md into step with global.css as it is now — this save's values over
        // whatever the site has since the pane opened — not with the values the pane opened on:
        // those would undo an edit made to DESIGN.md (and followed into global.css) meanwhile.
        let css = (try? String(contentsOf: cssURL, encoding: .utf8)) ?? ""
        // Read it as the pane does: the dark block and the size-rules block count too.
        let siteVars = Self.currentVars(design: [:], css: css).merging(changedVars) { _, changed in changed }
        let markdown = designMarkdown(from: current ?? baseMarkdown, syncingTo: siteVars)
        do {
            // Read again, and throw rather than write over a file that can't be read.
            if matchesPhotos != originalMatchesPhotos {
                let current = try String(contentsOf: cssURL, encoding: .utf8)
                let withPhotos = PhotoColorRules.stylesheet(current, keepingTrueColors: !matchesPhotos)
                try withPhotos.write(to: cssURL, atomically: true, encoding: .utf8)
                originalMatchesPhotos = matchesPhotos
                photoChoiceNeedsCommit = true
            }
            if photoChoiceNeedsCommit, !applied.writtenFiles.contains(DesignApplyService.globalCSSRelativePath) {
                applied = AppliedDesign(
                    updatedVars: applied.updatedVars,
                    writtenFiles: applied.writtenFiles + [DesignApplyService.globalCSSRelativePath],
                    skippedNotices: applied.skippedNotices)
            }
            if markdown != (try? String(contentsOf: designURL, encoding: .utf8)) {
                try markdown.write(to: designURL, atomically: true, encoding: .utf8)
                if !applied.writtenFiles.contains(DesignApplyService.designContextRelativePath) {
                    applied = AppliedDesign(
                        updatedVars: applied.updatedVars,
                        writtenFiles: applied.writtenFiles + [DesignApplyService.designContextRelativePath],
                        skippedNotices: applied.skippedNotices)
                }
            }
            photoChoiceNeedsCommit = false
            saveResult = .success(applied)
            // A publish leaves out what isn't committed (#2679).
            SettingsCommitter.commitDesign(.success(applied), in: package.sourceURL)
        } catch {
            saveResult = .failure(.writeFailed(
                message: (error as NSError).localizedDescription, partiallyWritten: applied.writtenFiles))
        }
    }

    /// Non-empty lines of `text`, trimmed, without a leading list marker.
    nonisolated static func lines(_ text: String) -> [String] {
        text.components(separatedBy: "\n").compactMap { line in
            var item = line.trimmingCharacters(in: .whitespaces)
            if item.hasPrefix("- ") || item.hasPrefix("* ") { item = String(item.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
            return item.isEmpty ? nil : item
        }
    }
}
