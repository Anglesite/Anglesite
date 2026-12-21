import Foundation
import Observation

/// Drives the design settings pane (#2555): a form over the site's `DESIGN.md` — name,
/// description, colours, fonts, corners and "Always"/"Never" rules, the fields a design-system
/// generator such as the Kunu Labs one asks for.
///
/// The pane opens on what the site has now: `DESIGN.md`'s tokens where it has them, the
/// `global.css` values otherwise. Saving writes the changed values into `global.css` and into
/// `DESIGN.md` through ``DesignDocumentEditor``, so the rest of an imported or hand-written
/// `DESIGN.md` stays as it was. A file Anglesite generated becomes the owner's on the first save
/// (its marker is removed), so a later theme apply does not regenerate it over their rules.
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

    /// One colour field: the template token it sets and its current value.
    public struct ColorField: Identifiable, Sendable, Equatable {
        /// The template token, e.g. `color-primary`; also the identity.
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
    /// The colour fields, in form order.
    public var colors: [ColorField]
    /// The heading font list.
    public var headingFont: String
    /// The body font list.
    public var bodyFont: String
    /// How rounded corners are.
    public var corners: Corners
    /// "Always" rules, one per line.
    public var alwaysRules: String
    /// "Never" rules, one per line.
    public var neverRules: String
    /// Outcome of the last ``save()``; `nil` until then.
    public internal(set) var saveResult: Result<AppliedDesign, DesignApplyError>?

    /// The template tokens the colour fields set, in form order.
    public static let colorTokens = [
        "color-primary", "color-accent", "color-background", "color-surface", "color-text", "color-text-muted",
    ]
    /// The `## ` section and its aliases that hold the rules.
    static let rulesSection = ["Do's and Don'ts", "Dos and Don'ts", "Do's & Don'ts"]

    private let package: AnglesitePackage
    /// `DESIGN.md` as it was when the pane opened; `nil` when the site has none.
    private let originalMarkdown: String?
    /// The text edits start from: the site's `DESIGN.md`, or — when it has none — one rendered
    /// from its current tokens, so a first save writes a whole design file, not a bare stub.
    private let baseMarkdown: String
    /// The template values the form opened with, to tell which ones the owner changed.
    private let originalVars: [String: String]
    /// The design.md token path each template value came from, when it came from `DESIGN.md`.
    private let tokenSources: [String: String]
    private let originalName: String
    private let originalSummary: String
    private let originalAlways: [String]
    private let originalNever: [String]

    /// Opens the pane on `package`'s current design.
    ///
    /// - Parameter package: The site.
    public init(package: AnglesitePackage) {
        self.package = package
        let designURL = package.sourceURL.appendingPathComponent(DesignApplyService.designContextRelativePath)
        let markdown = try? String(contentsOf: designURL, encoding: .utf8)
        originalMarkdown = markdown
        let document = DesignDocumentParser.parse(markdown ?? "")
        let mapping = DesignDocumentTokenMapping.map(document)
        let css = (try? String(
            contentsOf: package.sourceURL.appendingPathComponent(DesignApplyService.globalCSSRelativePath),
            encoding: .utf8)) ?? ""
        let vars = Self.rootVars(in: css).merging(mapping.cssVars) { _, fromDesign in fromDesign }
        originalVars = vars
        tokenSources = mapping.sources
        baseMarkdown = markdown ?? DesignContextDocument.render(
            axes: nil, cssVars: vars, brandVoicePreamble: nil, freedesignmdSystem: nil, appliedThemeOrPackID: nil)

        let name = document.name ?? ""
        originalName = name
        self.name = name
        originalSummary = document.description ?? ""
        summary = originalSummary
        colors = Self.colorTokens.map { ColorField(token: $0, value: vars[$0] ?? "") }
        headingFont = vars["font-heading"] ?? ""
        bodyFont = vars["font-body"] ?? ""
        corners = Corners.matching(sm: vars["radius-sm"], md: vars["radius-md"], lg: vars["radius-lg"])
        originalAlways = DesignDocumentEditor.bulletItems(markdown ?? "", section: Self.rulesSection, subsection: "Always")
        originalNever = DesignDocumentEditor.bulletItems(markdown ?? "", section: Self.rulesSection, subsection: "Never")
        alwaysRules = originalAlways.joined(separator: "\n")
        neverRules = originalNever.joined(separator: "\n")
    }

    /// The template values the form holds now: only values that pass the import checks
    /// (``DesignDocumentTokenMapping``), so a half-typed colour is never written.
    public var cssVars: [String: String] {
        var vars: [String: String] = [:]
        for field in colors {
            if let value = DesignDocumentTokenMapping.checked(field.value, as: .color) { vars[field.token] = value }
        }
        if let value = DesignDocumentTokenMapping.checked(headingFont, as: .fontFamily) { vars["font-heading"] = value }
        if let value = DesignDocumentTokenMapping.checked(bodyFont, as: .fontFamily) { vars["font-body"] = value }
        if let radii = corners.radii {
            vars["radius-sm"] = radii.sm
            vars["radius-md"] = radii.md
            vars["radius-lg"] = radii.lg
        }
        return vars
    }

    /// The colour fields whose text is not a colour Anglesite can use, by token — the pane marks
    /// them. An empty field is not listed: it just leaves that colour as it is.
    public var invalidColorTokens: Set<String> {
        Set(colors.filter { !$0.value.isEmpty && DesignDocumentTokenMapping.checked($0.value, as: .color) == nil }.map(\.token))
    }

    /// Readability findings for the colours as they stand (#2021). Advisory: they never block
    /// ``save()``.
    public var contrastFindings: [DesignTokenContrastFinding] {
        DesignTokenContrastAudit.findings(for: originalVars.merging(cssVars) { _, new in new })
    }

    /// Accepts every suggested colour fix.
    public func fixAllContrast() {
        let fixed = DesignTokenContrastAudit.applyingAllFixes(to: originalVars.merging(cssVars) { _, new in new })
        for index in colors.indices {
            if let value = fixed[colors[index].token], value != colors[index].value { colors[index].value = value }
        }
    }

    /// The values the owner changed since the pane opened.
    var changedVars: [String: String] {
        cssVars.filter { originalVars[$0.key] != $0.value }
    }

    /// `DESIGN.md` as it will be after ``save()``: the file the site has (or a new one) with the
    /// changed values and rules set in place and, once anything changed, Anglesite's marker
    /// removed.
    public var designMarkdown: String {
        var markdown = baseMarkdown
        var values: [String: String] = [:]
        let defaultPaths = Dictionary(
            DesignContextDocument.tokenPaths.map { ($0.cssVar, $0.path.joined(separator: ".")) },
            uniquingKeysWith: { first, _ in first })
        for (token, value) in changedVars {
            var source = tokenSources[token]
            // A file with one font family fills both slots from it (see the mapping); a new
            // heading font then gets its own token rather than changing the body's.
            if token == "font-heading", source == tokenSources["font-body"] { source = nil }
            guard let path = source ?? defaultPaths[token] else { continue }
            values[path] = value
        }
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        if trimmedName != originalName, !trimmedName.isEmpty { values["name"] = trimmedName }
        let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedSummary != originalSummary, !trimmedSummary.isEmpty { values["description"] = trimmedSummary }
        markdown = DesignDocumentEditor.settingValues(markdown, values)

        for (subsection, text, original) in [("Always", alwaysRules, originalAlways), ("Never", neverRules, originalNever)] {
            let items = Self.lines(text)
            guard items != original else { continue }
            markdown = DesignDocumentEditor.replacingSubsection(
                markdown, section: Self.rulesSection, subsection: subsection,
                body: items.map { "- \($0)" }.joined(separator: "\n"))
        }
        guard markdown != baseMarkdown else { return baseMarkdown }
        return DesignDocumentEditor.removingOwnershipMarker(markdown)
    }

    /// `true` when saving would change something.
    public var hasChanges: Bool {
        !changedVars.isEmpty || designMarkdown != baseMarkdown
    }

    /// Writes the changed values into `global.css` and the new `DESIGN.md`, landing the outcome in
    /// ``saveResult``.
    public func save() {
        let markdown = designMarkdown
        let designURL = package.sourceURL.appendingPathComponent(DesignApplyService.designContextRelativePath)
        let input = DesignApplyInput(
            cssVars: changedVars, rationaleMarkdown: nil,
            brandSummary: summary.isEmpty ? "Updated the design settings." : summary,
            sourceLabel: "Design settings")
        let result = DesignApplyService.apply(input, to: package)
        guard case .success(var applied) = result else {
            saveResult = result
            return
        }
        do {
            if markdown != originalMarkdown {
                try markdown.write(to: designURL, atomically: true, encoding: .utf8)
                applied = AppliedDesign(
                    updatedVars: applied.updatedVars,
                    writtenFiles: applied.writtenFiles + [DesignApplyService.designContextRelativePath],
                    skippedNotices: applied.skippedNotices)
            }
            saveResult = .success(applied)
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

    /// The `--name: value;` declarations of the first top-level `:root` block in `css`, keyed
    /// without `--`.
    nonisolated static func rootVars(in css: String) -> [String: String] {
        // Comments can hold `;` and `:` of their own, so they go first.
        let stripped = css.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
        guard let open = stripped.range(of: ":root {") ?? stripped.range(of: ":root{"),
              let close = stripped[open.upperBound...].firstIndex(of: "}") else { return [:] }
        var vars: [String: String] = [:]
        for declaration in stripped[open.upperBound..<close].split(separator: ";") {
            let parts = declaration.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard key.hasPrefix("--") else { continue }
            vars[String(key.dropFirst(2))] = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return vars
    }
}
