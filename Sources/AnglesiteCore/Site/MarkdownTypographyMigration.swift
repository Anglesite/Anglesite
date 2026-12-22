import Foundation

/// Turns on automatic typography (#2557) in the Astro config of a Markdown site made before it
/// existed (#2605).
///
/// A Markdown site's `astro.config.ts` is the site's own file, not an app-owned one
/// (`TemplateScriptsManifest` keeps only an EmDash site's), so the template's change to it never
/// reached older sites: their Markdown bodies keep Astro's English-only SmartyPants, and the
/// Typography settings and per-entry `typography: false` don't reach them. This step makes the
/// template's own change, and only that change, to a config that still has the lines every
/// template from July 30 to December 21, 2026 wrote (``edits``): `remarkTypography` is imported
/// and runs first, and SmartyPants is turned off. Every other byte stays. A config that has been
/// changed in any of those lines, or that already names the plugin or SmartyPants, is left as
/// the owner's.
///
/// It runs once the site *declares* both packages the plugin uses, `polytypo` and
/// `remark-polytypo`, in its `package.json` (dependency sync adds them there; any version will
/// do, as the plugin loads whatever is installed and never fails a page), and the scripts the
/// plugin loads (``scriptsThePluginLoads``) are the template's copies, which arrive through the
/// template sync.
/// It doesn't wait for them to be installed: dependency sync deletes `package-lock.json`, and the
/// preview's `npm install` that writes it again happens in the guest, after this step, so a check
/// for it would wait forever. Instead the plugin falls back at build: `remark-typography.ts`
/// loads both packages when the config loads, and when they're missing (a deploy's or an audit's
/// `npm run build`, or a resumed preview, before any install) it leaves every page as typed with
/// one warning, so the changed config builds either way.
///
/// "Fall back at build" is the chosen default; a later change can swap it for either of two
/// others, which would let the config wait until the packages are really there: record in the
/// site's `Config/` what the preview boot's `npm install` installed, and check that here; or run
/// this step once the preview is ready and check the guest's `node_modules` through
/// `control.exec`.
///
/// Only for a static Markdown (Anglesite) site; the caller decides that. Best-effort, like every
/// step of ``ExistingSiteMigration``.
public enum MarkdownTypographyMigration {
    /// The file this step changes, relative to `Source/`.
    public static let configPath = "astro.config.ts"

    /// The packages the plugin uses at build time. Both must be in `package.json` before the
    /// config names the plugin, so the site's next install brings them; until then it builds
    /// with its Markdown as typed.
    public static let requiredPackages = ["polytypo", "remark-polytypo"]

    /// The template scripts `remark-typography.ts` loads, itself included, and the declarations
    /// `astro check` needs for them while the packages are missing. Each must be the template's
    /// copy before the config names the plugin: an older `remark-typography.ts` imports
    /// `remark-polytypo` directly and would fail a build that hasn't installed it.
    public static let scriptsThePluginLoads = [
        "scripts/anglesite-config.ts",
        "scripts/config.ts",
        "scripts/polytypo.d.ts",
        "scripts/remark-typography.ts",
        "scripts/typography-settings.ts",
    ]

    /// One exact text change: `old` must occur exactly once in the config.
    public struct Edit: Sendable, Equatable {
        public let old: String
        public let new: String
    }

    /// The template's change to `astro.config.ts` for #2557, as text edits. Applied together to
    /// an older template's config they give the current template's file, byte for byte
    /// (`MarkdownTypographyMigrationTests`). Each starts at the end of the line before, so it
    /// matches only a whole line as the template wrote it, indentation included.
    public static let edits: [Edit] = [
        Edit(
            old: "\nimport remarkEmbeds from \"./scripts/remark-embeds.ts\";\n",
            new: "\nimport remarkEmbeds from \"./scripts/remark-embeds.ts\";\n"
                + "import remarkTypography from \"./scripts/remark-typography.ts\";\n"),
        Edit(
            old: "\n  markdown: {\n"
                + "    processor: unified({ remarkPlugins: [remarkEmbeds] }),\n",
            new: "\n  // #2557: typography is polytypo's, by each page's language (scripts/remark-typography.ts), so\n"
                + "  // Astro's English-only SmartyPants is off. remarkTypography reads the page's source, so it runs\n"
                + "  // before remarkEmbeds changes the tree.\n"
                + "  markdown: {\n"
                + "    processor: unified({ smartypants: false, remarkPlugins: [remarkTypography, remarkEmbeds] }),\n"),
    ]

    /// Words whose presence means the config already decides typography for itself: it names the
    /// plugin (this step ran, the site is new, or the owner added it) or sets SmartyPants.
    private static let decidedMarkers = ["remark-typography", "remarkTypography", "smartypants"]

    /// What one pass did.
    public enum Outcome: Sendable, Equatable {
        /// The config already names the plugin or sets SmartyPants: nothing to do.
        case alreadyDecided
        /// The packages aren't in `package.json` yet, the scripts the plugin loads aren't the
        /// template's, or there is no template to check them against. Nothing was written;
        /// tried again next open.
        case waiting
        /// The config was changed: typography is on for the site's Markdown pages.
        case turnedOn
        /// The site has no `astro.config.ts` (an imported site may use another name). Nothing to do.
        case noConfig
        /// The config isn't one this step can change safely. Left as it is.
        case leftAsWritten
        /// The new config couldn't be written. Nothing changed; tried again next open.
        case writeFailed
    }

    /// `contents` (an `astro.config.ts`) with every edit in ``edits`` made, or `nil` when the
    /// config already decides typography for itself or any edit's `old` text doesn't occur in it
    /// exactly once.
    public static func updatingConfig(_ contents: String) -> String? {
        guard !decidesTypography(contents) else { return nil }
        var updated = contents
        for edit in edits {
            guard occurrences(of: edit.old, in: updated) == 1,
                  let range = updated.range(of: edit.old) else { return nil }
            updated.replaceSubrange(range, with: edit.new)
        }
        return updated
    }

    /// Whether `contents` already names the plugin or sets SmartyPants.
    public static func decidesTypography(_ contents: String) -> Bool {
        decidedMarkers.contains { contents.contains($0) }
    }

    /// Whether both ``requiredPackages`` are in the site's `package.json`, as `dependencies` or
    /// `devDependencies`, at any version. Not whether they're installed: the plugin builds
    /// without them (see the type's comment).
    public static func packagesDeclared(sourceDirectory: URL) -> Bool {
        guard let package = try? String(
                  contentsOf: sourceDirectory.appendingPathComponent("package.json"), encoding: .utf8),
              let declared = try? PackageJSONDependencies.extract(from: package)
        else { return false }
        return requiredPackages.allSatisfy { declared[$0] != nil }
    }

    /// Whether every file in ``scriptsThePluginLoads`` is in the site and the same as the copy
    /// the template sync takes it from. `false` with no template: nothing can vouch for them then.
    public static func scriptsInPlace(sourceDirectory: URL, templateDirectory: URL?) -> Bool {
        guard let templateDirectory else { return false }
        let appOwned = TemplateScriptsManifest.appOwnedFiles(templateRoot: templateDirectory, sourceDirectory: sourceDirectory)
        return scriptsThePluginLoads.allSatisfy { path in
            guard let file = appOwned.first(where: { $0.sitePath == path }),
                  let template = try? String(
                      contentsOf: templateDirectory.appendingPathComponent(file.templatePath), encoding: .utf8),
                  let site = try? String(contentsOf: sourceDirectory.appendingPathComponent(path), encoding: .utf8)
            else { return false }
            return site == template
        }
    }

    /// Makes the change to the Markdown site whose `Source/` is `sourceDirectory`, once it
    /// declares the packages and has the template's scripts. See ``Outcome``.
    public static func apply(sourceDirectory: URL, templateDirectory: URL?) -> Outcome {
        let configURL = sourceDirectory.appendingPathComponent(configPath)
        guard let contents = try? String(contentsOf: configURL, encoding: .utf8) else { return .noConfig }
        if decidesTypography(contents) { return .alreadyDecided }
        guard packagesDeclared(sourceDirectory: sourceDirectory),
              scriptsInPlace(sourceDirectory: sourceDirectory, templateDirectory: templateDirectory)
        else { return .waiting }
        guard let updated = updatingConfig(contents) else { return .leftAsWritten }
        do {
            try updated.write(to: configURL, atomically: true, encoding: .utf8)
        } catch {
            return .writeFailed
        }
        return .turnedOn
    }

    /// How many times `needle` occurs in `haystack`, without overlaps.
    private static func occurrences(of needle: String, in haystack: String) -> Int {
        var count = 0
        var searchRange = haystack.startIndex..<haystack.endIndex
        while let found = haystack.range(of: needle, range: searchRange) {
            count += 1
            searchRange = found.upperBound..<haystack.endIndex
        }
        return count
    }
}
