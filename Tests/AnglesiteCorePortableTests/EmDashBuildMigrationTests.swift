// An existing EmDash site's build scripts and .gitignore, moved to the files Cloudflare's
// adapter 15 writes (#2081). Portable target: pure Foundation, run by the Linux CI leg.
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
        #expect(scripts["build"] == "astro check && npm run check:worker && astro build && npx tsx scripts/validate-html.ts")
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
}
