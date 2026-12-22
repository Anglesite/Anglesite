// Portable target: Foundation only, over a temporary site and template; the Linux CI leg runs it.
import AnglesiteSiteModel
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Existing sites get .env.schema (#2374)")
struct EnvSchemaMigrationTests {
    private static let gate = "scripts/pre-deploy-check.ts"
    private static let schema = "# Names only.\nAPI_KEY=\n"
    private static let exception = "!/.env.schema"

    /// A site made before the template had the schema, and that template.
    private struct Fixture {
        let root: URL
        let site: AnglesitePackage
        var template: URL { root.appendingPathComponent("Template", isDirectory: true) }
        var source: URL { site.sourceURL }

        /// The default lists `wrangler.toml`, so `DeployStateRelocation` has nothing to add.
        init(gitignore: String? = "wrangler.toml\n") throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("env-schema-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            (site, _) = try AnglesitePackage.createSkeleton(
                at: root.appendingPathComponent("Site.anglesite", isDirectory: true), displayName: "Site", kind: .anglesite)
            try FileManager.default.createDirectory(at: site.configURL, withIntermediateDirectories: true)
            try write("// new check\n", to: EnvSchemaMigrationTests.gate, in: template)
            try write(EnvSchemaMigrationTests.schema, to: ".env.schema", in: template)
            try write("// old check\n", to: EnvSchemaMigrationTests.gate, in: source)
            try write("SECURITY_TXT_MODE=disabled\n", to: ".site-config", in: source)
            if let gitignore { try write(gitignore, to: ".gitignore", in: source) }
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        func write(_ content: String, to path: String, in directory: URL) throws {
            let url = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        }

        func read(_ path: String) -> String? {
            try? String(contentsOf: source.appendingPathComponent(path), encoding: .utf8)
        }

        func open() async -> ExistingSiteMigration.Report {
            await ExistingSiteMigration.runNoninteractively(
                sourceDirectory: source, configDirectory: site.configURL, templateDirectory: template,
                source: "test", logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" })
        }

        func apply() -> [String] {
            EnvSchemaMigration.apply(
                sourceDirectory: source, configDirectory: site.configURL, templateDirectory: template)
        }
    }

    @Test("an older site gets the file on its next open, once, and is told")
    func createdOnOpen() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let report = await fixture.open()
        #expect(fixture.read(".env.schema") == Self.schema)
        #expect(report.otherTouchedPaths == [".gitignore", ".env.schema"])
        #expect(fixture.read(".gitignore")?.hasPrefix("wrangler.toml\n\n#") == true)
        #expect(fixture.read(".gitignore")?.hasSuffix("\n\(Self.exception)\n") == true)
        let notice = SiteOpenUpdateNotice.build(migration: report, dependencyOffers: nil)
        #expect(notice?.details.contains { $0.contains("List of the secrets this site can use") } == true)

        #expect(await fixture.open().isEmpty)
    }

    @Test("it follows the template while it is the app's, on a new site too")
    func followsTemplate() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("// new check\n", to: Self.gate, in: fixture.source)
        // As the scaffold writes it: the first pass only records it.
        try fixture.write(Self.schema, to: ".env.schema", in: fixture.source)
        #expect(fixture.apply().isEmpty)

        // The scaffold's `.gitignore` has no exception line, so the first refresh adds it.
        let newer = Self.schema + "TOKEN=\n"
        try fixture.write(newer, to: ".env.schema", in: fixture.template)
        #expect(fixture.apply() == [".gitignore", ".env.schema"])
        #expect(fixture.read(".env.schema") == newer)

        let newest = newer + "SECRET=\n"
        try fixture.write(newest, to: ".env.schema", in: fixture.template)
        #expect(fixture.apply() == [".env.schema"])
        #expect(fixture.read(".env.schema") == newest)
    }

    @Test("the owner's own file, or one they changed or deleted, is left alone")
    func ownersFile() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let own = "MY_KEY=\n"
        try fixture.write(own, to: ".env.schema", in: fixture.source)
        #expect(await fixture.open().otherTouchedPaths.isEmpty)
        #expect(fixture.read(".env.schema") == own)
        #expect(fixture.read(".gitignore") == "wrangler.toml\n")

        // Changed after the app wrote it, then the template moves on.
        try FileManager.default.removeItem(at: fixture.source.appendingPathComponent(".env.schema"))
        #expect(fixture.apply() == [".gitignore", ".env.schema"])
        try fixture.write(Self.schema + own, to: ".env.schema", in: fixture.source)
        try fixture.write(Self.schema + "TOKEN=\n", to: ".env.schema", in: fixture.template)
        #expect(fixture.apply().isEmpty)
        #expect(fixture.read(".env.schema") == Self.schema + own)

        try FileManager.default.removeItem(at: fixture.source.appendingPathComponent(".env.schema"))
        #expect(fixture.apply().isEmpty)
        #expect(fixture.read(".env.schema") == nil)
    }

    @Test("nothing is written while the site's safety check is an older one, or for a template file with a value")
    func waitsForSafetyCheck() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(fixture.apply().isEmpty)

        try fixture.write("// new check\n", to: Self.gate, in: fixture.source)
        try fixture.write("API_KEY=abc\n", to: ".env.schema", in: fixture.template)
        #expect(fixture.apply().isEmpty)
        #expect(fixture.read(".env.schema") == nil)
        #expect(fixture.read(".gitignore") == "wrangler.toml\n")
    }

    @Test("a site that ignores the schema by name keeps doing so; one with no .gitignore isn't given one")
    func gitignoreChoices() async throws {
        for rule in [".env.schema", "/.env.schema", "**/.env.schema"] {
            let ignoring = try Fixture(gitignore: "wrangler.toml\n\(rule)\n")
            defer { ignoring.remove() }
            #expect(await ignoring.open().otherTouchedPaths.isEmpty, "\(rule)")
            #expect(ignoring.read(".env.schema") == nil, "\(rule)")
        }

        let without = try Fixture(gitignore: nil)
        defer { without.remove() }
        #expect(await without.open().otherTouchedPaths == [".env.schema"])
        #expect(without.read(".gitignore") == nil)
    }

    @Test("a refresh leaves a file the owner has since ignored by name, and gets past a wider rule")
    func refreshChecksGitignore() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = await fixture.open()
        let newer = Self.schema + "TOKEN=\n"
        try fixture.write(newer, to: ".env.schema", in: fixture.template)

        let ignored = try #require(fixture.read(".gitignore")) + "/.env.schema\n"
        try fixture.write(ignored, to: ".gitignore", in: fixture.source)
        #expect(fixture.apply().isEmpty)
        #expect(fixture.read(".env.schema") == Self.schema)
        #expect(fixture.read(".gitignore") == ignored)

        try fixture.write("wrangler.toml\n.env*\n", to: ".gitignore", in: fixture.source)
        #expect(fixture.apply() == [".gitignore", ".env.schema"])
        #expect(fixture.read(".env.schema") == newer)
    }

    @Test("a commit that is tried again leaves out a schema that holds a value by then")
    func retryLeavesOutValue() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("API_KEY=abc\n", to: ".env.schema", in: fixture.source)
        try ExistingSiteMigrationPendingCommit(pendingPaths: [".env.schema", ".gitignore"]).save(to: fixture.site.configURL)

        #expect(await ExistingSiteMigrationCommitter.retryPendingCommit(
            sourceDirectory: fixture.source, configDirectory: fixture.site.configURL, message: "test",
            gitCommitBatch: { _, paths, _ in paths == [".gitignore"] ? "sha" : nil }))
        #expect(ExistingSiteMigrationPendingCommit.load(from: fixture.site.configURL).pendingPaths.isEmpty)
    }

    @Test("the exception is added after any rule that hides the file, and only when it isn't in effect")
    func ignoreException() {
        for rule in [".env*", ".env.*", "/.env*", "**/.env.*", ".*", "*", ".env.??????"] {
            let hidden = "\(Self.exception)\n\(rule)\n"
            let updated = EnvSchemaMigration.addingIgnoreException(to: hidden)
            #expect(updated.hasPrefix(hidden) && updated.hasSuffix("\n\(Self.exception)\n"), "\(rule)")
            #expect(EnvSchemaMigration.addingIgnoreException(to: updated) == updated, "\(rule)")
        }
        // Rules that don't hide it, after an exception already in effect.
        for rule in [".env", ".env.local", ".env*/", "config/.env*", "# .env*", "!.env.example", "*.log"] {
            let text = ".env*\n!.env.schema\n\(rule)\n"
            #expect(EnvSchemaMigration.addingIgnoreException(to: text) == text, "\(rule)")
        }
        // The owner's text stays as it was, Windows line endings and a missing last one included.
        #expect(EnvSchemaMigration.addingIgnoreException(to: "dist/\r\n.env*").hasPrefix("dist/\r\n.env*\n\n#"))
        #expect(EnvSchemaMigration.addingIgnoreException(to: "").hasPrefix("#"))
    }

    @Test(
        "with a rule that hides every .env file, the file still lands in the site's commit",
        .enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/git")))
    func committedPastIgnoreRule() async throws {
        let fixture = try Fixture(gitignore: "wrangler.toml\n.env*\n")
        defer { fixture.remove() }
        @discardableResult
        func git(_ arguments: String...) throws -> String {
            try Repo.run(fixture.source, "/usr/bin/git", arguments)
        }
        try git("init", "--quiet")
        try git("config", "user.name", "Test")
        try git("config", "user.email", "test@example.invalid")
        try git("config", "commit.gpgsign", "false")
        try git("add", "--all")
        try git("commit", "--quiet", "-m", "older site")

        let report = await ExistingSiteMigration.runNoninteractively(
            sourceDirectory: fixture.source, configDirectory: fixture.site.configURL,
            templateDirectory: fixture.template, source: "test", logCenter: LogCenter())

        #expect(report.committed)
        #expect(try git("show", "HEAD:.env.schema") + "\n" == Self.schema)
        #expect(try git("status", "--porcelain").isEmpty)
        #expect(try git("rev-list", "--count", "HEAD") == "2")
    }
}
