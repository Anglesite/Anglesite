import Foundation
import Observation

/// Drives the design settings pane (#2555): a form over the site's `DESIGN.md` — name,
/// description, colours, fonts, corners and "Always"/"Never" rules, the fields a design-system
/// generator such as the Kunu Labs one asks for.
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
    /// `true` when the file's "Always" rules are more than a flat list (prose, nested items, a
    /// deeper heading): the pane shows them as editable only in `DESIGN.md` itself, because
    /// replacing them would drop what the form can't show.
    public let alwaysRulesLocked: Bool
    /// The same for the "Never" rules.
    public let neverRulesLocked: Bool
    /// `true` when the site's radii matched none of the choices when the pane opened, so the
    /// "as in your design file" choice stays on offer after the owner tries another one.
    public let offersCustomCorners: Bool
    /// Outcome of the last ``save()``; `nil` until then.
    public internal(set) var saveResult: Result<AppliedDesign, DesignApplyError>?

    /// The template tokens the colour fields set, in form order.
    public static let colorTokens = [
        "color-primary", "color-accent", "color-background", "color-surface", "color-text", "color-text-muted",
    ]
    /// The `## ` section and its aliases that hold the rules.
    static let rulesSection = ["Do's and Don'ts", "Dos and Don'ts", "Do's & Don'ts", "Do and Don't"]

    private let package: AnglesitePackage
    /// `DESIGN.md` as it was when the pane opened; `nil` when the site has none.
    private let originalMarkdown: String?
    /// The text edits start from: the site's `DESIGN.md`, or — when it has none — one rendered
    /// from its current tokens, so a first save writes a whole design file, not a bare stub.
    private let baseMarkdown: String
    /// The template values the form opened with, to tell which ones the owner changed.
    private let originalVars: [String: String]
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
        // global.css is what the site shows, so it wins; DESIGN.md fills what global.css lacks.
        let vars = mapping.cssVars.merging(DesignApplyService.rootVars(in: css)) { _, fromCSS in fromCSS }
        originalVars = vars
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
        let corners = Corners.matching(sm: vars["radius-sm"], md: vars["radius-md"], lg: vars["radius-lg"])
        self.corners = corners
        offersCustomCorners = corners == .custom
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
        cssVars.filter { Self.asWritten($0.key, originalVars[$0.key]) != $0.value }
    }

    /// `value` as the form would write it, so a hand-written `#fff` or `Inter` in `global.css`
    /// doesn't count as a change the moment the pane opens.
    private static func asWritten(_ token: String, _ value: String?) -> String? {
        guard let value else { return nil }
        if token.hasPrefix("color-") { return DesignDocumentTokenMapping.checked(value, as: .color) ?? value }
        if token.hasPrefix("font-") { return DesignDocumentTokenMapping.checked(value, as: .fontFamily) ?? value }
        return value
    }

    /// `DESIGN.md` as it will be after ``save()``: the file the site has (or a new one) with the
    /// changed values and rules set in place, every token it already has brought into step with
    /// `global.css`, and — once anything changed — Anglesite's marker removed.
    public var designMarkdown: String {
        designMarkdown(from: baseMarkdown)
    }

    /// The same edits made to `base` — the text when the pane opened, or the file as it is at
    /// save time.
    private func designMarkdown(from base: String) -> String {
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
        markdown = DesignDocumentSync.updatingExistingTokens(markdown, to: originalVars.merging(cssVars) { _, new in new })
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
    }

    /// Writes the changed values into `global.css` and the new `DESIGN.md`, landing the outcome in
    /// ``saveResult``. No entry goes into `docs/brand.md`: these are adjustments, not a new design.
    public func save() {
        let designURL = package.sourceURL.appendingPathComponent(DesignApplyService.designContextRelativePath)
        // Make the edits to the file as it is now, not as it was when the pane opened, so a
        // change an agent or another window made meanwhile is kept.
        let current = try? String(contentsOf: designURL, encoding: .utf8)
        let markdown = designMarkdown(from: current ?? baseMarkdown)
        let input = DesignApplyInput(
            cssVars: changedVars, rationaleMarkdown: nil,
            brandSummary: summary.isEmpty ? "Updated the design settings." : summary,
            sourceLabel: "Design settings", recordsBrandEntry: false)
        let result = DesignApplyService.apply(input, to: package)
        guard case .success(var applied) = result else {
            saveResult = result
            return
        }
        do {
            if markdown != (try? String(contentsOf: designURL, encoding: .utf8)) {
                try markdown.write(to: designURL, atomically: true, encoding: .utf8)
                if !applied.writtenFiles.contains(DesignApplyService.designContextRelativePath) {
                    applied = AppliedDesign(
                        updatedVars: applied.updatedVars,
                        writtenFiles: applied.writtenFiles + [DesignApplyService.designContextRelativePath],
                        skippedNotices: applied.skippedNotices)
                }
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
}
