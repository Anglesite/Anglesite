import Foundation

/// Moves an existing EmDash site's build onto the files Cloudflare's adapter 15 writes (#2081,
/// slice 3 of `docs/specs/2026-12-16-emdash-cloudflare-config-decision.md`).
///
/// Dependency sync brings `@astrojs/cloudflare` 15 and `cf` into an EmDash site's `package.json`
/// (#1962), but it changes no npm scripts and no `.gitignore`. Two things an older EmDash site
/// has would then break or leak:
///
/// - **Its `build` and `postbuild` scripts name `dist/client`.** Adapter 15 writes no `dist/` at
///   all (it builds Cloudflare's Build Output v1 under `.cloudflare/output/`), so `pagefind
///   --site dist/client` finds no pages. Each script is replaced only while it is still exactly
///   the one an older overlay wrote: the new one asks `scripts/build-output.ts` where the public
///   files are, which works on adapter 14 as well. A script the owner changed is left as theirs.
/// - **Its `.gitignore` doesn't list `.cloudflare/` or `cloudflare.config.ts`.** The first holds
///   the build and the local Worker state, the second the Worker config the app stages beside
///   the build (app-owned, kept in `Config/`, D6). Both are added, additively, like
///   `WranglerConfigFile.addingGitignoreEntry(to:)`.
///
/// Only for a site that deploys as a server-rendered EmDash Worker; the caller decides that, and
/// whether ``scriptsTheNewBuildRuns`` are in place yet (they arrive through the template sync).
/// Best-effort, like every step of ``ExistingSiteMigration``: a file that can't be read or
/// written is left as it was and tried again on the next open.
public enum EmDashBuildMigration {
    /// One npm script the overlay changed: the value every older overlay wrote, and the current one.
    public struct ScriptChange: Sendable, Equatable {
        public let name: String
        public let old: String
        public let new: String
    }

    /// The scripts an older EmDash overlay wrote that name adapter 14's `dist/client`, and what
    /// the overlay has now. `EmDashBuildMigrationTests` holds `new` to the overlay's `package.json`.
    public static let scriptChanges: [ScriptChange] = [
        ScriptChange(
            name: "build",
            old: "astro check && npm run check:worker && astro build && npx tsx scripts/validate-html.ts dist/client",
            new: "astro check && npm run check:worker && astro build && npx tsx scripts/validate-html.ts"),
        ScriptChange(
            name: "postbuild",
            old: "npx pagefind --site dist/client",
            new: #"npx pagefind --site "$(npx tsx scripts/build-output.ts)""#),
    ]

    /// The template scripts the new `build` and `postbuild` run: `scripts/build-output.ts`, and a
    /// `scripts/validate-html.ts` that finds the public files itself when given no folder. Both
    /// arrive through the template sync, so ``ExistingSiteMigration`` changes the scripts only
    /// once ``scriptsInPlace(sourceDirectory:templateDirectory:)``.
    public static let scriptsTheNewBuildRuns = ["scripts/build-output.ts", "scripts/validate-html.ts"]

    /// Whether the site whose `Source/` is `sourceDirectory` has every file in
    /// ``scriptsTheNewBuildRuns``, each the same as the copy the template sync takes it from.
    /// `false` with no template: nothing can vouch for the site's copies then.
    public static func scriptsInPlace(sourceDirectory: URL, templateDirectory: URL?) -> Bool {
        guard let templateDirectory else { return false }
        let appOwned = TemplateScriptsManifest.appOwnedFiles(templateRoot: templateDirectory, sourceDirectory: sourceDirectory)
        return scriptsTheNewBuildRuns.allSatisfy { path in
            guard let file = appOwned.first(where: { $0.sitePath == path }),
                  let template = try? String(
                      contentsOf: templateDirectory.appendingPathComponent(file.templatePath), encoding: .utf8),
                  let site = try? String(contentsOf: sourceDirectory.appendingPathComponent(path), encoding: .utf8)
            else { return false }
            return site == template
        }
    }

    /// One `.gitignore` entry and the comment written above it. The template's own `.gitignore`
    /// carries the same entries for new sites.
    public struct IgnoreEntry: Sendable, Equatable {
        public let entry: String
        public let header: String
    }

    /// The entries an EmDash site's `.gitignore` needs for adapter 15.
    public static let ignoreEntries: [IgnoreEntry] = [
        IgnoreEntry(
            entry: ".cloudflare/",
            header: "# Build Output v1 from @astrojs/cloudflare 15 (EmDash sites), and the build manifest beside it."),
        IgnoreEntry(
            entry: CloudflareConfigFile.filename,
            header: "# The Worker config Anglesite stages next to the build of an EmDash site for `cf` and Cloudflare's adapter 15 (#2081)."),
    ]

    /// `contents` (a `package.json`) with every script in ``scriptChanges`` that still has its
    /// old value set to the new one, or `nil` when none does. Only the matched `"name": "value"`
    /// pairs change; every other byte, formatting included, stays. `nil` too when `contents`
    /// isn't a JSON object, or the edit would leave it one that doesn't read back as intended.
    public static func updatingScripts(in contents: String) -> String? {
        updatingScripts(scriptChanges, in: contents)
    }

    /// ``updatingScripts(in:)`` for any `changes`.
    static func updatingScripts(_ changes: [ScriptChange], in contents: String) -> String? {
        guard let scripts = scriptsObject(contents) else { return nil }
        var updated = contents
        var changed: [ScriptChange] = []
        for change in changes where scripts[change.name] == change.old {
            let pattern = NSRegularExpression.escapedPattern(for: jsonQuoted(change.name))
                + #"(\s*:\s*)"#
                + NSRegularExpression.escapedPattern(for: jsonQuoted(change.old))
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            let range = NSRange(updated.startIndex..., in: updated)
            // Exactly one pair, or the file holds the script twice (a nested "scripts" object, say)
            // and a text edit can't tell which one npm runs.
            guard regex.numberOfMatches(in: updated, range: range) == 1 else { return nil }
            let template = NSRegularExpression.escapedTemplate(for: jsonQuoted(change.name))
                + "$1"
                + NSRegularExpression.escapedTemplate(for: jsonQuoted(change.new))
            updated = regex.stringByReplacingMatches(in: updated, range: range, withTemplate: template)
            changed.append(change)
        }
        guard !changed.isEmpty, let after = scriptsObject(updated),
              changed.allSatisfy({ after[$0.name] == $0.new }) else { return nil }
        return updated
    }

    /// `contents` (a `.gitignore`) with every entry in ``ignoreEntries`` it doesn't list yet
    /// added at the end under its comment; `contents` unchanged when it lists them all.
    public static func addingIgnoreEntries(to contents: String) -> String {
        addingIgnoreEntries(ignoreEntries, to: contents)
    }

    /// ``addingIgnoreEntries(to:)`` for any `entries`.
    static func addingIgnoreEntries(_ entries: [IgnoreEntry], to contents: String) -> String {
        var lines = contents.isEmpty ? [] : contents.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        let listed = Set(lines.map { line -> String in
            var entry = line.trimmingCharacters(in: .whitespaces)
            if entry.hasPrefix("/") { entry.removeFirst() }
            if entry.hasSuffix("/") { entry.removeLast() }
            return entry
        })
        var added = false
        for item in entries {
            let bare = item.entry.hasSuffix("/") ? String(item.entry.dropLast()) : item.entry
            guard !listed.contains(bare) else { continue }
            if !lines.isEmpty { lines.append("") }
            lines.append(item.header)
            lines.append(item.entry)
            added = true
        }
        return added ? lines.joined(separator: "\n") + "\n" : contents
    }

    /// Applies both changes to the site whose `Source/` is `sourceDirectory`, and returns the
    /// `Source/`-relative paths it wrote, for ``ExistingSiteMigration`` to commit. With
    /// `changingScripts` `false`, only the `.gitignore` changes: the caller found that
    /// ``scriptsTheNewBuildRuns`` aren't in place yet. A site with no `.gitignore` is not given
    /// one, as in `DeployStateRelocation`.
    @discardableResult
    public static func apply(sourceDirectory: URL, changingScripts: Bool = true) -> [String] {
        var touched: [String] = []
        let packageURL = sourceDirectory.appendingPathComponent("package.json")
        if changingScripts,
           let package = try? String(contentsOf: packageURL, encoding: .utf8),
           let updated = updatingScripts(in: package),
           (try? updated.write(to: packageURL, atomically: true, encoding: .utf8)) != nil {
            touched.append("package.json")
        }
        let gitignoreURL = sourceDirectory.appendingPathComponent(".gitignore")
        if let gitignore = try? String(contentsOf: gitignoreURL, encoding: .utf8) {
            let updated = addingIgnoreEntries(to: gitignore)
            if updated != gitignore, (try? updated.write(to: gitignoreURL, atomically: true, encoding: .utf8)) != nil {
                touched.append(".gitignore")
            }
        }
        return touched
    }

    /// The `scripts` object of `contents`, string values only; `nil` when `contents` isn't a JSON
    /// object. A package without scripts reads as empty.
    private static func scriptsObject(_ contents: String) -> [String: String]? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(contents.utf8))) as? [String: Any] else {
            return nil
        }
        return (object["scripts"] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
    }

    /// `value` as a JSON string literal. Enough for the literals in ``scriptChanges``: it escapes
    /// backslashes and double quotes, and they hold no control characters.
    private static func jsonQuoted(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
