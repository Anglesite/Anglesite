import Foundation

/// The packages that Anglesite put in a site's `package.json` and has since dropped (#2081).
///
/// ``DependencySync`` leaves a package that the template no longer has: it can't tell the app's own
/// from one that the owner added. These two it can. Sites use `cf` in place of Wrangler, and
/// `@cloudflare/vitest-plugin` in place of the test tool that brought Wrangler with it. While a site
/// still declares them, it can't use the template's lockfile, and what the old packages need of the
/// others can hold back an update that every new site has.
enum RetiredPackages {
    static let wrangler = "wrangler"
    static let testTool = "@cloudflare/vitest-pool-workers"

    /// Each retired package, with the one that does its work now.
    static let replacements = [wrangler: "cf", testTool: "@cloudflare/vitest-plugin"]

    private static let testSettingsPath = "vitest.config.ts"
    private static let typeScriptSettingsPath = "tsconfig.json"

    /// The packages to take out of the site, sorted. One stays when the owner changed its range,
    /// when something of the owner's still uses it, or when its replacement isn't there yet.
    ///
    /// - Parameters:
    ///   - packageText: The site's raw `package.json`.
    ///   - site: The packages it declares, with their ranges.
    ///   - baseline: The site's ``DependencyBaseline``, if it has one.
    ///   - template: The packages that the template declares.
    ///   - additions: What is about to be added to the site.
    ///   - sourceDirectory: The site's `Source/`.
    static func toRemove(
        packageText: String,
        site: [String: String],
        baseline: [String: String]?,
        template: [String: String],
        additions: [DependencyAdditionOffer],
        sourceDirectory: URL
    ) -> [String] {
        replacements.compactMap { name, replacement in
            guard let range = site[name], template[name] == nil,
                  baseline == nil || baseline?[name] == range,
                  site[replacement] != nil || additions.contains(where: { $0.name == replacement }),
                  !isUsed(name, packageText: packageText, sourceDirectory: sourceDirectory)
            else { return nil }
            return name
        }.sorted()
    }

    /// Whether the site uses `name` in a way that no template of ours did.
    private static func isUsed(_ name: String, packageText: String, sourceDirectory: URL) -> Bool {
        if name == wrangler {
            // A project that was imported can deploy with Wrangler by itself. No template had a
            // script that runs it, and no site gets its config file in Source/ any more.
            return EmDashBuildMigration.scriptsObject(packageText)?.values.contains { $0.contains(name) } != false
                || ["wrangler.toml", "wrangler.json", "wrangler.jsonc"].contains {
                    FileManager.default.fileExists(atPath: sourceDirectory.appendingPathComponent($0).path)
                }
        }
        // Every template so far used one import of it, which the replacement has too. Its older
        // `/config` entry has no replacement.
        guard let settings = read(testSettingsPath, in: sourceDirectory) else { return false }
        let uses = settings.components(separatedBy: name).count - 1
        return uses != settings.components(separatedBy: "{ cloudflareTest } from \"\(name)\"").count - 1
    }

    /// Names the replacement in the site's own settings files, which the app doesn't keep current,
    /// and adds each path to `changed` as it is written. Without this `astro check` stops the
    /// build at an import that it can't find.
    ///
    /// - Parameters:
    ///   - retired: What ``toRemove(packageText:site:baseline:template:additions:sourceDirectory:)`` found.
    ///   - ownsTypeScriptSettings: Whether `tsconfig.json` is the site's own. On an EmDash site it
    ///     is the app's, and the file sync brings it.
    /// - Throws: When a file can't be written.
    static func renameInSettings(
        _ retired: [String], sourceDirectory: URL, ownsTypeScriptSettings: Bool, changed: inout [String]
    ) throws {
        guard retired.contains(testTool), let replacement = replacements[testTool] else { return }
        for path in [testSettingsPath] + (ownsTypeScriptSettings ? [typeScriptSettingsPath] : []) {
            guard let text = read(path, in: sourceDirectory), text.contains(testTool) else { continue }
            try text.replacingOccurrences(of: testTool, with: replacement)
                .write(to: sourceDirectory.appendingPathComponent(path), atomically: true, encoding: .utf8)
            if !changed.contains(path) { changed.append(path) }
        }
    }

    private static func read(_ path: String, in directory: URL) -> String? {
        try? String(contentsOf: directory.appendingPathComponent(path), encoding: .utf8)
    }
}
