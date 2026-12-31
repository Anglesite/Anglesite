import Foundation

/// Decides whether a static site's `worker/` is the app's to keep current, and makes the changes
/// in the site that today's Worker code needs (#2642).
///
/// A site gets a copy of the template's Worker when it is made, and until #2642 a static site kept
/// that copy: a fix reached new sites only. The code can't be replaced by itself. It is written
/// for the template's `@dwk` packages, it is type-checked by its own `worker/tsconfig.json` and not
/// by the site's (#2259), and it imports files that the build writes first. So the Worker code and
/// its packages change together, after the site is ready for both, or neither changes.
///
/// The files of the site give the answer, with no separate record, so the site-open sync
/// (``TemplateScriptsManifest/appOwnedFiles(templateRoot:sourceDirectory:)``) and the publish check
/// (``AppOwnedScriptsGate``) can't disagree. An EmDash site isn't covered here: its Worker code is
/// always the app's (#2177).
public enum StaticSiteWorker {
    /// The Worker's entry. A site without this file has no Worker of Anglesite's, and gets one only
    /// when its owner says so (``add(replacing:sourceDirectory:configDirectory:templateDirectory:gitCommitBatch:)``).
    public static let entryPath = "worker/worker.ts"

    /// Why a site keeps the Worker code it has, and the packages that go with it.
    public enum Blocker: Sendable, Equatable {
        /// The site declares these packages at an older range that is its own or that another of its
        /// packages needs, or removed them. Empty when the app's template can't be read.
        case packages([String])
        /// The site's `tsconfig.json` can't be changed to leave `worker/` out.
        case typeScriptSettings
        /// The site's `package.json` can't be changed so that its build writes the files the Worker
        /// imports.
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
            && dataFiles.allSatisfy { FileManager.default.fileExists(atPath: sourceDirectory.appendingPathComponent($0).path) }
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

    /// Makes the site ready for today's Worker code, and adds each `Source/`-relative path to
    /// `changed` as it is written, so that a failure later doesn't leave it out of the commit. Call it when ``blocker(sourceDirectory:templateRoot:applying:)`` finds nothing. The
    /// changes work with the site's older Worker code too, so it runs before the packages change.
    /// - Throws: When a file can't be written.
    static func prepare(sourceDirectory: URL, changed: inout [String]) throws {
        func update(_ path: String, _ change: (String) -> String?) throws {
            guard let text = read(path, in: sourceDirectory), let updated = change(text), updated != text else { return }
            try updated.write(to: sourceDirectory.appendingPathComponent(path), atomically: true, encoding: .utf8)
            changed.append(path)
        }
        try update(tsconfigPath, excludingWorker)
        try update(packagePath, writingWorkerImports)
        try update(".gitignore") { EmDashBuildMigration.addingIgnoreEntries(ignoreEntries, to: $0) }
        try addDataFiles(sourceDirectory: sourceDirectory, changed: &changed)
    }

    /// Adds each of the ``dataFiles`` that the site doesn't have, as an empty list. A site from before
    /// such a file has none, and the Worker's code imports it. An EmDash site needs this too: its
    /// Worker code is always the app's.
    /// - Throws: When a file can't be written.
    static func addDataFiles(sourceDirectory: URL, changed: inout [String]) throws {
        for path in dataFiles {
            let file = sourceDirectory.appendingPathComponent(path)
            guard !FileManager.default.fileExists(atPath: file.path) else { continue }
            try "[]\n".write(to: file, atomically: true, encoding: .utf8)
            changed.append(path)
        }
    }

    /// The owner's own lists that the Worker imports: the campaigns, and the forms (#2946).
    static let dataFiles = ["utm-codes.json", "forms.json"]

    private static let packagePath = "package.json"
    private static let tsconfigPath = "tsconfig.json"

    private static func read(_ path: String, in directory: URL) -> String? {
        try? String(contentsOf: directory.appendingPathComponent(path), encoding: .utf8)
    }

    // MARK: Packages

    /// `offers` for a site that keeps its older Worker code: without the packages that the code runs
    /// on, is checked against, or is tested with. The site still gets all the others, which the
    /// app-owned `scripts/` and `src/lib/` need, and ``publishPackages``.
    static func withoutWorkerPackages(_ offers: DependencySyncOffers) -> DependencySyncOffers {
        func isWorkers(_ name: String) -> Bool {
            if publishPackages.contains(name) { return false }
            return name.hasPrefix("@dwk/") || name.hasPrefix("@cloudflare/") || name == "vitest"
        }
        return DependencySyncOffers(
            updates: offers.updates.filter { !isWorkers($0.name) },
            additions: offers.additions.filter { !isWorkers($0.name) })
    }

    /// What a site's Worker is bundled with (#2081), whatever code it has: without them the publish
    /// stops (``CloudflareInvocation/cfMissingReason``). The upload uses the app's own `cf`.
    static let publishPackages: Set<String> = ["cf", "@cloudflare/vite-plugin"]

    /// The packages in the `types` of the template's `worker/tsconfig.json`. A site without one of
    /// them can't build: the compiler stops at a type definition it can't find.
    static let typePackages: Set<String> = ["@cloudflare/workers-types", "@cloudflare/vitest-plugin"]

    /// The packages the Worker needs that `ranges` has not, or has at an older range than the
    /// template: its `@dwk` packages, and the types it is written against, which its
    /// `tsconfig.json` names. A newer range is fine.
    /// `nil` when the template's `package.json` can't be read.
    private static func outdatedPackages(_ ranges: [String: String], templateRoot: URL) -> [String]? {
        guard let text = read(packagePath, in: templateRoot),
              let template = try? PackageJSONDependencies.extract(from: text) else { return nil }
        return template.filter { name, range in
            guard name.hasPrefix("@dwk/") || typePackages.contains(name) else { return false }
            guard let current = ranges[name] else { return true }
            return current != range && DependencyVersionComparator.isNewer(range, than: current) != false
        }.keys.sorted()
    }

    // MARK: tsconfig.json

    /// The ways to write `worker/` in a tsconfig's `exclude`.
    private static let workerPatterns: Set<String> = ["worker", "./worker", "worker/", "worker/**", "worker/**/*"]

    /// `settings` as plain JSON, with a space for each byte of a comment and for a comma before a
    /// closing bracket, which TypeScript allows. An offset in it is thus the same in `settings`.
    private static func plainJSON(_ settings: String) -> String {
        var bytes = Array(settings.utf8)
        var index = 0
        var comma: Int?
        func byte(_ offset: Int) -> UInt8? { offset < bytes.count ? bytes[offset] : nil }
        while let current = byte(index) {
            switch current {
            case UInt8(ascii: "\""):
                comma = nil
                index += 1
                while let character = byte(index), character != UInt8(ascii: "\"") {
                    index += character == UInt8(ascii: "\\") ? 2 : 1
                }
            case UInt8(ascii: "/") where byte(index + 1) == UInt8(ascii: "/"):
                while let character = byte(index), character != UInt8(ascii: "\n") {
                    bytes[index] = UInt8(ascii: " ")
                    index += 1
                }
                continue
            case UInt8(ascii: "/") where byte(index + 1) == UInt8(ascii: "*"):
                let start = index
                index += 2
                while index < bytes.count, !(bytes[index] == UInt8(ascii: "*") && byte(index + 1) == UInt8(ascii: "/")) {
                    index += 1
                }
                index = min(index + 2, bytes.count)
                for offset in start..<index { bytes[offset] = UInt8(ascii: " ") }
                continue
            case UInt8(ascii: ","):
                comma = index
            case UInt8(ascii: "]"), UInt8(ascii: "}"):
                if let comma { bytes[comma] = UInt8(ascii: " ") }
                comma = nil
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r"):
                break
            default:
                comma = nil
            }
            index += 1
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The `exclude` list of `settings`, `.some(nil)` when it has none, and `nil` when the file
    /// can't be read as a tsconfig.
    private static func excluded(_ settings: String) -> [String]?? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(plainJSON(settings).utf8))) as? [String: Any]
        else { return nil }
        guard let value = object["exclude"] else { return .some(nil) }
        guard let patterns = value as? [String] else { return nil }
        return patterns
    }

    static func excludesWorker(_ settings: String) -> Bool {
        guard case .some(.some(let patterns)) = excluded(settings) else { return false }
        return !workerPatterns.isDisjoint(with: patterns)
    }

    /// `settings` (a `tsconfig.json`) with `worker` in its `exclude`; every other byte stays,
    /// comments included. `nil` when the edit wouldn't read back as intended.
    static func excludingWorker(_ settings: String) -> String? {
        guard let current = excluded(settings) else { return nil }
        if excludesWorker(settings) { return settings }
        let plain = plainJSON(settings)
        let position: String.Index
        let text: String
        if let current {
            guard let open = plain.range(of: #""exclude"\s*:\s*\["#, options: .regularExpression) else { return nil }
            position = open.upperBound
            text = current.isEmpty ? #""worker""# : #""worker", "#
        } else {
            // A list replaces the compiler's own, which leaves out packages and build output.
            guard let brace = plain.firstIndex(of: "{") else { return nil }
            position = plain.index(after: brace)
            let isEmpty = plain[position...].first { !$0.isWhitespace } == "}"
            text = "\n  \"exclude\": [\"node_modules\", \"dist\", \"worker\"]" + (isEmpty ? "\n" : ",")
        }
        var bytes = Array(settings.utf8)
        bytes.insert(contentsOf: text.utf8, at: plain.utf8.distance(from: plain.startIndex, to: position))
        let updated = String(decoding: bytes, as: UTF8.self)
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
    /// `prebuild` script, which npm runs before `build`. A site that comes from elsewhere can have no
    /// such script, and gets one (#2773). `nil` when it has no scripts, or the edit isn't safe.
    static func writingWorkerImports(_ package: String) -> String? {
        guard let old = prebuild(package) else { return addingPrebuild(importCommands(importWriters), to: package) }
        guard !old.isEmpty else { return nil }
        let missing = importWriters.filter { !old.contains($0) }
        if missing.isEmpty { return package }
        return EmDashBuildMigration.updatingScripts(
            [EmDashBuildMigration.ScriptChange(
                name: "prebuild", old: old, new: "\(old) && \(importCommands(missing))")],
            in: package)
    }

    private static func importCommands(_ scripts: [String]) -> String {
        scripts.map { "npx tsx \($0)" }.joined(separator: " && ")
    }

    /// `package` with a `prebuild` script before its other scripts; every other byte stays. `nil`
    /// when it has no scripts, or has a `prebuild` that isn't text.
    private static func addingPrebuild(_ command: String, to package: String) -> String? {
        func scripts(_ text: String) -> [String: Any]? {
            ((try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any])?["scripts"] as? [String: Any]
        }
        guard let before = scripts(package), before["prebuild"] == nil else { return nil }
        // The first name in the list keeps its place in the line, so the new one gets the same.
        guard let pattern = try? NSRegularExpression(pattern: #""scripts"\s*:\s*\{(\s*)(?=")"#) else { return nil }
        for match in pattern.matches(in: package, range: NSRange(package.startIndex..., in: package)) {
            guard let space = Range(match.range(at: 1), in: package) else { continue }
            var updated = package
            updated.insert(contentsOf: "\(package[space])\"prebuild\": \"\(command)\",", at: space.lowerBound)
            // Another object in the file can have a list with this name.
            guard var after = scripts(updated), after.removeValue(forKey: "prebuild") as? String == command,
                  NSDictionary(dictionary: after).isEqual(to: before) else { continue }
            return updated
        }
        return nil
    }
}
