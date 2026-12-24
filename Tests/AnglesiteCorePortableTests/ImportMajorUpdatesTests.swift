// Portable target: the dependency check is Foundation-only, and this is the AnglesiteCore test
// target the Linux CI leg runs.
import AnglesiteSiteModel
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Import knows which major versions the first open would change (#2690)")
struct ImportMajorUpdatesTests {
    private static let template = #"{"dependencies":{"astro":"^7.5.1","zod":"^4.1.0"},"devDependencies":{"typescript":"^5.9.3"}}"#

    /// The updates import would ask about, the ones the sync finds in the imported package, and
    /// every update that the sync writes there, asked about or not.
    private static func updates(
        package: String, extraFiles: [String: String] = [:]
    ) throws -> (asked: [String], synced: [String], written: [String]) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("import-major-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let site = root.appendingPathComponent("blog", isDirectory: true)
        let templateURL = root.appendingPathComponent("Template", isDirectory: true)
        var files = ["blog/package.json": package, "blog/astro.config.ts": "", "Template/package.json": template]
        for (path, content) in extraFiles { files["blog/\(path)"] = content }
        for (path, content) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }
        let asked = PackageTransfer.majorUpdatesAtFirstOpen(
            of: site, templateDirectory: templateURL, runningAppVersion: "1.0")
        let imported = try PackageTransfer.importDirectory(
            site, toPackageAt: root.appendingPathComponent("Blog.anglesite", isDirectory: true),
            displayName: "Blog", templateDirectory: templateURL)
        let synced = ExistingSiteMigration.packageUpdates(
            sourceDirectory: imported.sourceURL, configDirectory: imported.configURL,
            templateDirectory: templateURL, runningAppVersion: "1.0")?.offers ?? DependencySyncOffers()
        return (asked.map(\.name), synced.majorUpdates.map(\.name), synced.updates.map(\.name))
    }

    @Test("a new major version is asked about, and the import and the first open agree")
    func majorOnly() throws {
        let result = try Self.updates(package: #"{"dependencies":{"astro":"^5.0.0","zod":"^4.0.0"},"devDependencies":{"typescript":">=5"}}"#)
        #expect(result.asked == ["astro"])
        #expect(result.synced == result.asked)
    }

    @Test("a range that can't be read, such as the owner's own fork, is asked about when the sync replaces it", arguments: [
        "npm:@me/astro@5.0.0", "github:me/astro#v5.0.0", "<=5",
    ])
    func unreadableRange(astro: String) throws {
        let result = try Self.updates(package: #"{"dependencies":{"astro":"\#(astro)"}}"#)
        #expect(result.written == ["astro"])
        #expect(result.asked == result.written)
    }

    @Test("an update in the same release line is written but not asked about", arguments: ["7.0.0", "~7.1.0", "^7.0.0"])
    func sameLine(astro: String) throws {
        let result = try Self.updates(package: #"{"dependencies":{"astro":"\#(astro)"}}"#)
        #expect(result.written == ["astro"])
        #expect(result.asked.isEmpty)
    }

    @Test("a site that is current, or newer, is not asked about", arguments: ["^7.5.1", "^8.0.0", "latest"])
    func currentSite(astro: String) throws {
        let result = try Self.updates(package: #"{"dependencies":{"astro":"\#(astro)"}}"#)
        #expect(result.asked.isEmpty)
        #expect(result.written.isEmpty)
    }

    @Test("an update that the sync holds back for another package is not asked about")
    func heldUpdate() throws {
        let lockfile = #"{"lockfileVersion":3,"packages":{"node_modules/@astrojs/mdx":{"peerDependencies":{"astro":"^5.0.0"}}}}"#
        let result = try Self.updates(
            package: #"{"dependencies":{"astro":"^5.0.0","@astrojs/mdx":"^4.0.0"}}"#,
            extraFiles: ["package-lock.json": lockfile])
        #expect(result.asked.isEmpty)
        #expect(result.synced.isEmpty)
    }

    @Test("a range that an older site's baseline shows as the owner's own is not asked about")
    func legacyBaseline() throws {
        let result = try Self.updates(
            package: #"{"dependencies":{"astro":"^5.0.0","zod":"^3.0.0"}}"#,
            extraFiles: [".anglesite/dependency-baseline.json": #"{"astro":"^4.0.0","zod":"^3.0.0"}"#])
        #expect(result.asked == ["zod"])
        #expect(result.synced == result.asked)
    }
}
