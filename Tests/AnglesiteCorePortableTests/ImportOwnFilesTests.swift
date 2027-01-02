// Portable target: import and site-open sync are Foundation-only, and this is the AnglesiteCore
// test target the Linux CI leg runs.
import AnglesiteTestSupport
import AnglesiteSiteModel
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Import never lets the app replace an owner's own code (#2674)")
struct ImportOwnFilesTests {
    private static func withFolders(
        site: [String: String], _ body: (_ site: URL, _ template: URL, _ package: URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("import-own-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let siteURL = root.appendingPathComponent("blog", isDirectory: true)
        let template = root.appendingPathComponent("Template", isDirectory: true)
        try write(["scripts/pre-deploy-check.ts": "// gate\n", "src/lib/tags.ts": "// app's\n"], in: template)
        try write(site.merging(["astro.config.ts": "export default {};\n"]) { own, _ in own }, in: siteURL)
        try await body(siteURL, template, root.appendingPathComponent("Blog.anglesite", isDirectory: true))
    }

    private static func write(_ files: [String: String], in root: URL) throws {
        for (path, content) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }
    }

    private static func read(_ path: String, in root: URL) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private static func open(_ package: AnglesitePackage, template: URL) async -> ExistingSiteMigration.Report {
        await ExistingSiteMigration.run(
            sourceDirectory: package.sourceURL, configDirectory: package.configURL, templateDirectory: template,
            source: "test", logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" })
    }

    @Test("a site with its own file at an app-owned path is refused by name, and nothing is made or changed")
    func ownFileIsRefused() async throws {
        try await Self.withFolders(site: ["src/lib/tags.ts": "// owner's\n"]) { site, template, packageURL in
            let expected = PackageTransfer.TransferError.ownFilesAtAppPaths(site, paths: ["src/lib/tags.ts"])
            #expect(throws: expected) {
                _ = try PackageTransfer.importDirectory(
                    site, toPackageAt: packageURL, displayName: "Blog", templateDirectory: template)
            }
            #expect(expected.localizedDescription.contains("src/lib/tags.ts"))
            #expect(!FileManager.default.fileExists(atPath: packageURL.path))
            let original = try Self.read("src/lib/tags.ts", in: site)
            #expect(original == "// owner's\n")
        }
    }

    @Test("a site with a Worker of its own at the app's path is refused, and one with other Worker files is not (#2642)")
    func ownWorkerIsRefused() async throws {
        let own = ["worker/worker.ts": "// owner's\n", "worker/other.ts": "// owner's\n"]
        try await Self.withFolders(site: own) { site, template, _ in
            try Self.write(["worker/worker.ts": "// app's\n", "worker/mcp-server.ts": "// app's\n"], in: template)
            #expect(throws: PackageTransfer.TransferError.ownFilesAtAppPaths(site, paths: ["worker/worker.ts"])) {
                try PackageTransfer.checkImportable(site, templateDirectory: template)
            }
            try FileManager.default.moveItem(
                at: site.appendingPathComponent("worker/worker.ts"), to: site.appendingPathComponent("worker/mcp-server.ts"))
            #expect(throws: Never.self) { try PackageTransfer.checkImportable(site, templateDirectory: template) }
        }
    }

    @Test("a site whose own code is at other paths imports, and its first open leaves that code as it was")
    func otherOwnFilesSurviveTheFirstOpen() async throws {
        let own = ["src/lib/my-tags.ts": "// owner's\n", "scripts/build.mjs": "// owner's\n", "src/lib/tags.ts": "// app's\n"]
        try await Self.withFolders(site: own) { site, template, packageURL in
            let package = try PackageTransfer.importDirectory(
                site, toPackageAt: packageURL, displayName: "Blog", templateDirectory: template)
            let report = await Self.open(package, template: template)

            for (path, content) in own {
                let imported = try Self.read(path, in: package.sourceURL)
                #expect(imported == content)
            }
            #expect(report.restoredPaths.isEmpty)
            #expect(report.refreshedPaths == ["scripts/pre-deploy-check.ts"])
        }
    }

    @Test("a site's own security.txt stays its owner's", arguments: [true, false])
    func ownSecurityTxt(hasFile: Bool) async throws {
        let files = hasFile ? ["public/.well-known/security.txt": "Contact: mailto:someone@example.com\n"] : [:]
        try await Self.withFolders(site: files) { site, template, packageURL in
            let package = try PackageTransfer.importDirectory(
                site, toPackageAt: packageURL, displayName: "Blog", templateDirectory: template)
            let config = try Self.read(".site-config", in: package.sourceURL)
            #expect(config.contains("SECURITY_TXT_MODE=manual") == hasFile)
        }
    }

    @Test("an older Anglesite site still imports, and its first open brings the app's files up to date")
    func olderAnglesiteSiteStillImports() async throws {
        let files = [".site-config": "SITE_NAME=Blog\n", "src/lib/tags.ts": "// app's older copy\n"]
        try await Self.withFolders(site: files) { site, template, packageURL in
            let package = try PackageTransfer.importDirectory(
                site, toPackageAt: packageURL, displayName: "Blog", templateDirectory: template)
            _ = await Self.open(package, template: template)
            let refreshed = try Self.read("src/lib/tags.ts", in: package.sourceURL)
            #expect(refreshed == "// app's\n")
        }
    }
}
