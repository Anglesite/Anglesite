import Testing
import Foundation
import AnglesiteCore
import AnglesiteSiteModel
@testable import AnglesiteAppCore

@Suite("SiteActions import")
@MainActor
struct SiteActionsImportTests {
    actor ImportRecorder {
        private(set) var bootstrappedSource: URL?

        func recordBootstrap(_ sourceDirectory: URL) {
            bootstrappedSource = sourceDirectory
        }
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("site-actions-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePlainSite(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for sentinel in ProjectValidator.requiredSentinels {
            let file = url.appendingPathComponent(sentinel)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try "{}\n".write(to: file, atomically: true, encoding: .utf8)
        }
    }

    @Test("import bootstraps git in the copied Source before registering")
    func importBootstrapsSourceBeforeRegistering() async throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("plain-site", isDirectory: true)
        try makePlainSite(at: source)
        let dest = root.appendingPathComponent("Imported.anglesite", isDirectory: true)

        let recorder = ImportRecorder()
        var registeredPackage: AnglesitePackage?
        let site = try await SiteActions.importDirectory(
            source,
            toPackageAt: dest,
            displayName: "Imported",
            bootstrapGit: { sourceDirectory in
                await recorder.recordBootstrap(sourceDirectory)
                try FileManager.default.createDirectory(
                    at: sourceDirectory.appendingPathComponent(".git"),
                    withIntermediateDirectories: true
                )
            },
            register: { package in
                registeredPackage = package
                #expect(FileManager.default.fileExists(atPath: package.sourceURL.appendingPathComponent(".git").path))
                return SiteStore.Site(
                    id: "site-id",
                    name: "Imported",
                    packageURL: package.url,
                    isValid: true,
                    missingSentinels: []
                )
            }
        )

        #expect(site.id == "site-id")
        #expect(await recorder.bootstrappedSource == dest.appendingPathComponent("Source", isDirectory: true))
        #expect(registeredPackage?.url == dest)
    }

    @Test("an imported Astro site with no .site-config opens, and its first commit has the new file (#2674)")
    func importedAstroSiteIsValid() async throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("example.com", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try "export default {};\n".write(
            to: source.appendingPathComponent("astro.config.ts"), atomically: true, encoding: .utf8)
        let store = SiteStore(persistenceURL: root.appendingPathComponent("recents.json"))

        let site = try await SiteActions.importDirectory(
            source,
            toPackageAt: root.appendingPathComponent("Imported.anglesite", isDirectory: true),
            displayName: "example.com",
            bootstrapGit: { sourceDirectory in
                #expect(FileManager.default.fileExists(
                    atPath: sourceDirectory.appendingPathComponent(".site-config").path))
            },
            register: { try await store.record($0) }
        )

        #expect(site.isValid)
        #expect(site.missingSentinels.isEmpty)
    }

    @Test("import seeds gitignore before git bootstrap stages the copied Source")
    func importSeedsGitignoreBeforeBootstrap() async throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("plain-site", isDirectory: true)
        try makePlainSite(at: source)
        try "custom-cache/\n".write(to: source.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try "SECRET=1\n".write(to: source.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(
            at: source.appendingPathComponent("node_modules/@rollup/rollup-darwin-arm64"),
            withIntermediateDirectories: true
        )
        try "binary\n".write(
            to: source.appendingPathComponent("node_modules/@rollup/rollup-darwin-arm64/index.js"),
            atomically: true,
            encoding: .utf8
        )

        let dest = root.appendingPathComponent("Imported.anglesite", isDirectory: true)
        _ = try await SiteActions.importDirectory(
            source,
            toPackageAt: dest,
            displayName: "Imported",
            bootstrapGit: { sourceDirectory in
                let gitignore = try String(
                    contentsOf: sourceDirectory.appendingPathComponent(".gitignore"),
                    encoding: .utf8
                )
                #expect(gitignore.contains("custom-cache/"))
                #expect(gitignore.contains("node_modules/"))
                #expect(gitignore.contains("dist/"))
                #expect(gitignore.contains(".astro/"))
                #expect(gitignore.contains(".wrangler/"))
                #expect(gitignore.contains(".cloudflare/"))
                #expect(gitignore.contains(".env*"))
            },
            register: { package in
                SiteStore.Site(
                    id: "site-id",
                    name: "Imported",
                    packageURL: package.url,
                    isValid: true,
                    missingSentinels: []
                )
            }
        )
    }

    @Test("import commits a names-only .env.schema, and keeps one ignored that holds a value or is ignored by name (#2374)", arguments: [
        ("API_KEY=\n", "", true),
        ("API_KEY=\n", "!/.env.schema\n.env*\n", true),
        ("API_KEY=abc\n", "", false),
        ("API_KEY=\n", "/.env.schema\n", false),
    ])
    func importKeepsEnvSchema(schema: String, gitignore: String, committed: Bool) async throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("plain-site", isDirectory: true)
        try makePlainSite(at: source)
        try schema.write(to: source.appendingPathComponent(".env.schema"), atomically: true, encoding: .utf8)
        try gitignore.write(to: source.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        _ = try await SiteActions.importDirectory(
            source,
            toPackageAt: root.appendingPathComponent("Imported.anglesite", isDirectory: true),
            displayName: "Imported",
            bootstrapGit: { sourceDirectory in
                let lines = try String(
                    contentsOf: sourceDirectory.appendingPathComponent(".gitignore"), encoding: .utf8
                ).split(separator: "\n")
                let ignored = try #require(lines.lastIndex(of: ".env*"))
                #expect(lines[ignored...].contains("!/.env.schema") == committed)
            },
            register: { package in
                SiteStore.Site(
                    id: "site-id", name: "Imported", packageURL: package.url, isValid: true, missingSentinels: [])
            }
        )
    }

    @Test("import removes copied package when git bootstrap fails")
    func importCleansUpWhenBootstrapFails() async throws {
        struct Boom: Error {}

        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("plain-site", isDirectory: true)
        try makePlainSite(at: source)
        let dest = root.appendingPathComponent("Imported.anglesite", isDirectory: true)

        await #expect(throws: Boom.self) {
            _ = try await SiteActions.importDirectory(
                source,
                toPackageAt: dest,
                displayName: "Imported",
                bootstrapGit: { _ in throw Boom() },
                register: { _ in
                    Issue.record("register must not run when bootstrap fails")
                    return SiteStore.Site(
                        id: "site-id",
                        name: "Imported",
                        packageURL: dest,
                        isValid: true,
                        missingSentinels: []
                    )
                }
            )
        }
        #expect(!FileManager.default.fileExists(atPath: dest.path))
    }
}
