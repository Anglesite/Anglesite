// An existing EmDash site's build scripts and .gitignore, moved to the files Cloudflare's
// adapter 15 writes (#2081). Portable target: pure Foundation, run by the Linux CI leg.
import AnglesiteTestSupport
import AnglesiteSiteModel
import Testing
import Foundation
@testable import AnglesiteCore

@Suite("EmDashBuildMigration (#2081)")
struct EmDashBuildMigrationTests {
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)

    /// The scripts part of an EmDash site's package.json as an older overlay wrote it.
    private static let olderPackage = #"""
    {
      "name": "anglesite-emdash-site",
      "scripts": {
        "dev": "astro dev",
        "build": "astro check && npm run check:worker && astro build && npx tsx scripts/validate-html.ts dist/client",
        "postbuild": "npx pagefind --site dist/client",
        "preview": "astro preview"
      },
      "dependencies": {
        "@astrojs/cloudflare": "15.0.0"
      }
    }

    """#

    private static func scripts(_ contents: String) throws -> [String: String] {
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contents.utf8)) as? [String: Any])
        return try #require(object["scripts"] as? [String: String])
    }

    @Test("the new scripts are the overlay's own")
    func newScriptsAreTheOverlays() throws {
        let overlay = try String(
            contentsOf: Self.template.appendingPathComponent("emdash/package.json"), encoding: .utf8)
        let scripts = try Self.scripts(overlay)
        for change in EmDashBuildMigration.scriptChanges {
            #expect(scripts[change.name] == change.new, "script \(change.name)")
            #expect(change.old.contains("dist/client"), "script \(change.name)")
        }
    }

    @Test("an older overlay's build and postbuild are replaced, and nothing else changes")
    func replacesOlderScripts() throws {
        let updated = try #require(EmDashBuildMigration.updatingScripts(in: Self.olderPackage))
        let scripts = try Self.scripts(updated)
        #expect(scripts["build"] == "astro check --minimumSeverity warning && npm run check:worker && astro build && npx tsx scripts/validate-html.ts")
        #expect(scripts["postbuild"] == #"npx pagefind --site "$(npx tsx scripts/build-output.ts)""#)
        #expect(scripts["dev"] == "astro dev")
        #expect(scripts["preview"] == "astro preview")
        #expect(updated.contains(#""postbuild": "npx pagefind --site \"$(npx tsx scripts/build-output.ts)\"""#))
        // Every other line is byte for byte the same.
        let before = Self.olderPackage.components(separatedBy: "\n")
        let after = updated.components(separatedBy: "\n")
        #expect(before.count == after.count)
        let differing = zip(before, after).filter { $0 != $1 }.map(\.0)
        #expect(differing.count == 2)
        #expect(differing.allSatisfy { $0.contains("dist/client") })
        // Run again, there is nothing left to change.
        #expect(EmDashBuildMigration.updatingScripts(in: updated) == nil)
    }

    @Test("a script the owner changed is left as theirs")
    func customizedScriptStays() throws {
        let customized = Self.olderPackage.replacingOccurrences(
            of: #""postbuild": "npx pagefind --site dist/client""#,
            with: #""postbuild": "npx pagefind --site dist/client --verbose""#)
        let updated = try #require(EmDashBuildMigration.updatingScripts(in: customized))
        let scripts = try Self.scripts(updated)
        #expect(scripts["postbuild"] == "npx pagefind --site dist/client --verbose")
        #expect(scripts["build"]?.hasSuffix("validate-html.ts") == true)
    }

    @Test("a current package.json, or one that isn't JSON, is left alone")
    func nothingToChange() throws {
        let overlay = try String(
            contentsOf: Self.template.appendingPathComponent("emdash/package.json"), encoding: .utf8)
        #expect(EmDashBuildMigration.updatingScripts(in: overlay) == nil)
        #expect(EmDashBuildMigration.updatingScripts(in: "not json") == nil)
        #expect(EmDashBuildMigration.updatingScripts(in: #"{"name": "x"}"#) == nil)
    }

    @Test("the .gitignore gets both entries once, under their comments")
    func addsIgnoreEntries() {
        let before = "node_modules/\ndist/\n.wrangler/\nwrangler.toml\n"
        let after = EmDashBuildMigration.addingIgnoreEntries(to: before)
        #expect(after.hasPrefix(before))
        let lines = after.components(separatedBy: "\n")
        #expect(lines.filter { $0 == ".cloudflare/" }.count == 1)
        #expect(lines.filter { $0 == "cloudflare.config.ts" }.count == 1)
        #expect(EmDashBuildMigration.addingIgnoreEntries(to: after) == after)
    }

    @Test("an entry the .gitignore already lists, in any common spelling, isn't added again")
    func keepsListedEntries() {
        for listed in ["/.cloudflare\n/cloudflare.config.ts\n", ".cloudflare\ncloudflare.config.ts\n", "/.cloudflare/\ncloudflare.config.ts\n"] {
            #expect(EmDashBuildMigration.addingIgnoreEntries(to: listed) == listed, "\(listed)")
        }
        let onlyOne = EmDashBuildMigration.addingIgnoreEntries(to: ".cloudflare/\n")
        #expect(onlyOne.components(separatedBy: "\n").filter { $0 == ".cloudflare/" }.count == 1)
        #expect(onlyOne.hasSuffix("cloudflare.config.ts\n"))
    }

    @Test("a new site's .gitignore already lists both entries")
    func templateGitignoreListsEntries() throws {
        let gitignore = try String(contentsOf: Self.template.appendingPathComponent(".gitignore"), encoding: .utf8)
        #expect(EmDashBuildMigration.addingIgnoreEntries(to: gitignore) == gitignore)
    }

    @Test("apply writes both files and reports them; a site without a .gitignore isn't given one")
    func applyReportsTouchedPaths() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: source) }
        try Self.olderPackage.write(to: source.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)

        #expect(EmDashBuildMigration.apply(sourceDirectory: source) == ["package.json"])
        #expect(!FileManager.default.fileExists(atPath: source.appendingPathComponent(".gitignore").path))

        try "node_modules/\n".write(to: source.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        #expect(EmDashBuildMigration.apply(sourceDirectory: source) == [".gitignore"])
        #expect(EmDashBuildMigration.apply(sourceDirectory: source).isEmpty)
    }

    @Test("with changingScripts false, apply changes only the .gitignore")
    func applyWithoutScripts() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: source) }
        try Self.olderPackage.write(to: source.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "node_modules/\n".write(to: source.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)

        #expect(EmDashBuildMigration.apply(sourceDirectory: source, changingScripts: false) == [".gitignore"])
        #expect(try String(contentsOf: source.appendingPathComponent("package.json"), encoding: .utf8) == Self.olderPackage)
    }

    // MARK: - In ExistingSiteMigration: the scripts change waits for the scripts it runs

    /// An EmDash package whose `Source/` holds an older overlay's package.json, a `.gitignore`
    /// without the adapter 15 entries, and the old `scripts/validate-html.ts`.
    private static func olderEmDashSite(in root: URL) throws -> AnglesitePackage {
        let (package, _) = try AnglesitePackage.createSkeleton(
            at: root.appendingPathComponent("Site.anglesite", isDirectory: true), displayName: "Site", kind: .emdash)
        for directory in [package.sourceURL, package.configURL, package.sourceURL.appendingPathComponent("scripts")] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Self.olderPackage.write(to: package.sourceURL.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "node_modules/\n".write(to: package.sourceURL.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try "// old validate-html\n".write(
            to: package.sourceURL.appendingPathComponent("scripts/validate-html.ts"), atomically: true, encoding: .utf8)
        try "SECURITY_TXT_MODE=disabled\n".write(
            to: package.sourceURL.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        return package
    }

    private static func tempRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("emdash-build-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func migrate(_ site: AnglesitePackage, template: URL?) async -> ExistingSiteMigration.Report {
        await ExistingSiteMigration.runNoninteractively(
            sourceDirectory: site.sourceURL, configDirectory: site.configURL, templateDirectory: template,
            source: "test", logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" })
    }

    @Test("template unresolved: package.json is left as it was, and the .gitignore still gets its entries")
    func templateUnresolvedLeavesScripts() async throws {
        let root = try Self.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let site = try Self.olderEmDashSite(in: root)

        let report = await Self.migrate(site, template: nil)

        #expect(try String(contentsOf: site.sourceURL.appendingPathComponent("package.json"), encoding: .utf8) == Self.olderPackage)
        #expect(!report.otherTouchedPaths.contains("package.json"))
        #expect(report.otherTouchedPaths.contains(".gitignore"))
        let gitignore = try String(contentsOf: site.sourceURL.appendingPathComponent(".gitignore"), encoding: .utf8)
        #expect(EmDashBuildMigration.addingIgnoreEntries(to: gitignore) == gitignore)
    }

    @Test("a template without scripts/build-output.ts leaves package.json as it was")
    func templateWithoutBuildOutputLeavesScripts() async throws {
        let root = try Self.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let site = try Self.olderEmDashSite(in: root)
        let template = root.appendingPathComponent("Template", isDirectory: true)
        try FileManager.default.createDirectory(at: template.appendingPathComponent("scripts"), withIntermediateDirectories: true)
        try "// new validate-html\n".write(
            to: template.appendingPathComponent("scripts/validate-html.ts"), atomically: true, encoding: .utf8)

        let report = await Self.migrate(site, template: template)

        #expect(try String(contentsOf: site.sourceURL.appendingPathComponent("package.json"), encoding: .utf8) == Self.olderPackage)
        #expect(!report.otherTouchedPaths.contains("package.json"))
        #expect(report.otherTouchedPaths.contains(".gitignore"))
    }

    @Test("a site copy that differs from the template's isn't in place")
    func staleCopyIsNotInPlace() throws {
        let root = try Self.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let site = try Self.olderEmDashSite(in: root)
        let template = root.appendingPathComponent("Template", isDirectory: true)
        try FileManager.default.createDirectory(at: template.appendingPathComponent("scripts"), withIntermediateDirectories: true)
        for path in EmDashBuildMigration.scriptsTheNewBuildRuns {
            try "// \(path)\n".write(to: template.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        try "// scripts/build-output.ts\n".write(
            to: site.sourceURL.appendingPathComponent("scripts/build-output.ts"), atomically: true, encoding: .utf8)

        // validate-html.ts is still the old one.
        #expect(!EmDashBuildMigration.scriptsInPlace(sourceDirectory: site.sourceURL, templateDirectory: template))
        #expect(!EmDashBuildMigration.scriptsInPlace(sourceDirectory: site.sourceURL, templateDirectory: nil))
        try "// scripts/validate-html.ts\n".write(
            to: site.sourceURL.appendingPathComponent("scripts/validate-html.ts"), atomically: true, encoding: .utf8)
        #expect(EmDashBuildMigration.scriptsInPlace(sourceDirectory: site.sourceURL, templateDirectory: template))
    }

    @Test("once the template sync brings both scripts, package.json gets the new build and postbuild in the same pass")
    func templateSyncThenScripts() async throws {
        let root = try Self.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let site = try Self.olderEmDashSite(in: root)
        let template = root.appendingPathComponent("Template", isDirectory: true)
        try FileManager.default.createDirectory(at: template.appendingPathComponent("scripts"), withIntermediateDirectories: true)
        for path in EmDashBuildMigration.scriptsTheNewBuildRuns {
            try "// \(path)\n".write(to: template.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        try FileManager.default.createDirectory(at: template.appendingPathComponent("worker"), withIntermediateDirectories: true)
        try "// Worker\n".write(to: template.appendingPathComponent("worker/worker.ts"), atomically: true, encoding: .utf8)

        let report = await Self.migrate(site, template: template)

        for path in EmDashBuildMigration.scriptsTheNewBuildRuns {
            #expect(try String(contentsOf: site.sourceURL.appendingPathComponent(path), encoding: .utf8) == "// \(path)\n")
            #expect(!report.failedPaths.contains(path))
        }
        #expect(report.otherTouchedPaths.contains("package.json"))
        // The Worker code that comes with the sync imports the owner's lists (#2946).
        for path in StaticSiteWorker.dataFiles {
            #expect(report.otherTouchedPaths.contains(path))
            #expect(try String(contentsOf: site.sourceURL.appendingPathComponent(path), encoding: .utf8) == "[]\n")
        }
        let scripts = try Self.scripts(String(contentsOf: site.sourceURL.appendingPathComponent("package.json"), encoding: .utf8))
        for change in EmDashBuildMigration.scriptChanges {
            #expect(scripts[change.name] == change.new)
        }
    }
}
