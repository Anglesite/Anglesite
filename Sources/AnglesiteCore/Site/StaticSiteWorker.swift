import Foundation

/// Decides whether a static site's `worker/` is the app's to keep current, and makes the changes
/// in the site that today's Worker code needs (#2642).
///
/// A site gets a copy of the template's Worker when it is made, and until #2642 a static site kept
/// that copy: a fix reached new sites only. The code can't be replaced by itself. It is written
/// for the template's `@dwk` packages, it is type-checked by its own `worker/tsconfig.json` and not
/// by the site's (#2259), and it imports files that the build writes first. So the Worker code and
/// the packages change together, after the site is ready for both, or neither changes.
///
/// The files of the site give the answer, with no separate record, so the site-open sync
/// (``TemplateScriptsManifest/appOwnedFiles(templateRoot:sourceDirectory:)``) and the publish check
/// (``AppOwnedScriptsGate``) can't disagree. An EmDash site isn't covered here: its Worker code is
/// always the app's (#2177).
public enum StaticSiteWorker {
    /// The Worker's entry. A site without this file has no Worker of Anglesite's, and gets none.
    public static let entryPath = "worker/worker.ts"

    /// Why a site keeps the Worker code and packages it has.
    public enum Blocker: Sendable, Equatable {
        /// The site declares these packages at an older range that is its own, or removed them.
        case packages([String])
        /// The site's `tsconfig.json` can't be changed to leave `worker/` out.
        case typeScriptSettings
        /// The site's `prebuild` script can't be changed to write the files the Worker imports.
        case buildScript
    }

    /// Whether the site has a Worker made from the template.
    static func hasWorker(sourceDirectory: URL) -> Bool {
        FileManager.default.fileExists(atPath: sourceDirectory.appendingPathComponent(entryPath).path)
    }

    /// Whether the site's Worker code is the app's to keep current: the site has it, and everything
    /// that today's code needs is in place.
    static func isAppOwned(sourceDirectory: URL, templateRoot: URL) -> Bool {
        guard hasWorker(sourceDirectory: sourceDirectory),
              let package = read(packagePath, in: sourceDirectory),
              let ranges = try? PackageJSONDependencies.extract(from: package),
              outdatedPackages(ranges, templateRoot: templateRoot)?.isEmpty == true,
              let settings = read(tsconfigPath, in: sourceDirectory)
        else { return false }
        return excludesWorker(settings) && writesWorkerImports(package)
            && FileManager.default.fileExists(atPath: sourceDirectory.appendingPathComponent(utmCodesPath).path)
    }

    /// What stops today's Worker code in this site, once `offers` are in its `package.json`.
    /// `nil` when nothing does.
    static func blocker(
        sourceDirectory: URL, templateRoot: URL, applying offers: DependencySyncOffers
    ) -> Blocker? {
        guard let package = read(packagePath, in: sourceDirectory),
              var ranges = try? PackageJSONDependencies.extract(from: package)
        else { return .buildScript }
        for offer in offers.updates { ranges[offer.name] = offer.offeredRange }
        for offer in offers.additions { ranges[offer.name] = offer.offeredRange }
        guard let outdated = outdatedPackages(ranges, templateRoot: templateRoot) else { return .packages([]) }
        if !outdated.isEmpty { return .packages(outdated) }
        guard let settings = read(tsconfigPath, in: sourceDirectory), excludingWorker(settings) != nil else {
            return .typeScriptSettings
        }
        return writingWorkerImports(package) == nil ? .buildScript : nil
    }

    /// Makes the site ready for today's Worker code, and returns the `Source/`-relative paths that
    /// changed. Call it when ``blocker(sourceDirectory:templateRoot:applying:)`` finds nothing. The
    /// changes work with the site's older Worker code too, so it runs before the packages change.
    /// - Throws: When a file can't be written.
    static func prepare(sourceDirectory: URL) throws -> [String] {
        var changed: [String] = []
        func update(_ path: String, _ change: (String) -> String?) throws {
            guard let text = read(path, in: sourceDirectory), let updated = change(text), updated != text else { return }
            try updated.write(to: sourceDirectory.appendingPathComponent(path), atomically: true, encoding: .utf8)
            changed.append(path)
        }
        try update(tsconfigPath, excludingWorker)
        try update(packagePath, writingWorkerImports)
        try update(".gitignore") { EmDashBuildMigration.addingIgnoreEntries(ignoreEntries, to: $0) }
        // The owner's campaign list, which the Worker imports. A site from before it has none.
        let campaigns = sourceDirectory.appendingPathComponent(utmCodesPath)
        if !FileManager.default.fileExists(atPath: campaigns.path) {
            try "[]\n".write(to: campaigns, atomically: true, encoding: .utf8)
            changed.append(utmCodesPath)
        }
        return changed
    }

    private static let packagePath = "package.json"
    private static let tsconfigPath = "tsconfig.json"
    private static let utmCodesPath = "utm-codes.json"

    private static func read(_ path: String, in directory: URL) -> String? {
        try? String(contentsOf: directory.appendingPathComponent(path), encoding: .utf8)
    }

    // MARK: Packages

    /// The packages the Worker needs that `ranges` has not, or has at an older range than the
    /// template: its `@dwk` packages, and the types it is written against. A newer range is fine.
    /// `nil` when the template's `package.json` can't be read.
    private static func outdatedPackages(_ ranges: [String: String], templateRoot: URL) -> [String]? {
        guard let text = read(packagePath, in: templateRoot),
              let template = try? PackageJSONDependencies.extract(from: text) else { return nil }
        return template.filter { name, range in
            guard name.hasPrefix("@dwk/") || name == "@cloudflare/workers-types" else { return false }
            guard let current = ranges[name] else { return true }
            return current != range && DependencyVersionComparator.isNewer(range, than: current) != false
        }.keys.sorted()
    }

    // MARK: tsconfig.json

    /// The ways to write `worker/` in a tsconfig's `exclude`.
    private static let workerPatterns: Set<String> = ["worker", "./worker", "worker/", "worker/**", "worker/**/*"]

    private static func excluded(_ settings: String) -> [String]?? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(settings.utf8))) as? [String: Any] else { return nil }
        guard let value = object["exclude"] else { return .some(nil) }
        guard let patterns = value as? [String] else { return nil }
        return patterns
    }

    static func excludesWorker(_ settings: String) -> Bool {
        guard case .some(.some(let patterns)) = excluded(settings) else { return false }
        return !workerPatterns.isDisjoint(with: patterns)
    }

    /// `settings` (a `tsconfig.json`) with `worker` in its `exclude`; every other byte stays.
    /// `nil` when it isn't plain JSON, or the edit wouldn't read back as intended.
    static func excludingWorker(_ settings: String) -> String? {
        guard let current = excluded(settings) else { return nil }
        if excludesWorker(settings) { return settings }
        var updated = settings
        if let current {
            guard let open = settings.range(of: #""exclude"\s*:\s*\["#, options: .regularExpression) else { return nil }
            updated.insert(contentsOf: current.isEmpty ? #""worker""# : #""worker", "#, at: open.upperBound)
        } else {
            // A list replaces the compiler's own, which leaves out packages and build output.
            guard let brace = settings.firstIndex(of: "{") else { return nil }
            let isEmpty = settings[settings.index(after: brace)...].first { !$0.isWhitespace } == "}"
            updated.insert(
                contentsOf: "\n  \"exclude\": [\"node_modules\", \"dist\", \"worker\"]" + (isEmpty ? "\n" : ","),
                at: settings.index(after: brace))
        }
        guard case .some(.some(let after)) = excluded(updated), excludesWorker(updated),
              Set(after).subtracting(["worker"]) == Set(current ?? ["node_modules", "dist"]) else { return nil }
        return updated
    }

    // MARK: package.json scripts

    /// The scripts that write `worker/experiments.json` and `worker/mcp-config.json`, which the
    /// Worker imports. They arrive with the app-owned `scripts/`.
    private static let importWriters = ["scripts/experiments-artifact.ts", "scripts/mcp-artifact.ts"]

    private static let ignoreEntries = [
        EmDashBuildMigration.IgnoreEntry(
            entry: "worker/experiments.json", header: "# Generated at prebuild by scripts/experiments-artifact.ts."),
        EmDashBuildMigration.IgnoreEntry(
            entry: "worker/mcp-config.json", header: "# Generated at prebuild by scripts/mcp-artifact.ts."),
    ]

    private static func prebuild(_ package: String) -> String? {
        let object = (try? JSONSerialization.jsonObject(with: Data(package.utf8))) as? [String: Any]
        return (object?["scripts"] as? [String: Any])?["prebuild"] as? String
    }

    static func writesWorkerImports(_ package: String) -> Bool {
        guard let prebuild = prebuild(package) else { return false }
        return importWriters.allSatisfy(prebuild.contains)
    }

    /// `package` (a `package.json`) with the scripts in ``importWriters`` at the end of its
    /// `prebuild` script. `nil` when it has no such script, or the edit isn't safe.
    static func writingWorkerImports(_ package: String) -> String? {
        guard let old = prebuild(package), !old.isEmpty else { return nil }
        let missing = importWriters.filter { !old.contains($0) }
        if missing.isEmpty { return package }
        let new = ([old] + missing.map { "npx tsx \($0)" }).joined(separator: " && ")
        return EmDashBuildMigration.updatingScripts(
            [EmDashBuildMigration.ScriptChange(name: "prebuild", old: old, new: new)], in: package)
    }
}
