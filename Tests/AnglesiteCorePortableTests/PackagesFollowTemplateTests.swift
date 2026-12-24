import Foundation
import Testing
@testable import AnglesiteCore
import AnglesiteSiteModel

/// #2642: the packages of an existing site follow the template's `package.json` at each open, in
/// the same commit as the app-owned files that import them.
@Suite struct PackagesFollowTemplateTests {
    /// A site package in a temporary folder, with the template it is migrated against.
    private struct Fixture {
        let source: URL
        let config: URL
        let template: URL

        init(kind: AnglesitePackage.SiteKind = .anglesite, stamp: String = "0.0.9") throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("packages-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let (package, _) = try AnglesitePackage.createSkeleton(
                at: root.appendingPathComponent("Site.anglesite", isDirectory: true), displayName: "Site", kind: kind)
            source = package.sourceURL
            config = package.configURL
            template = root.appendingPathComponent("Template", isDirectory: true)
            for directory in [source, config, template] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            try write("SECURITY_TXT_MODE=disabled\nANGLESITE_VERSION=\(stamp)\n", to: ".site-config", in: source)
        }

        func write(_ text: String, to path: String, in directory: URL) throws {
            let url = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }

        func read(_ path: String, in directory: URL) -> String? {
            try? String(contentsOf: directory.appendingPathComponent(path), encoding: .utf8)
        }

        func migrate(
            template: URL? = nil, commit: (@Sendable (URL, [String], String) async -> String?)? = nil
        ) async -> ExistingSiteMigration.Report {
            await ExistingSiteMigration.run(
                sourceDirectory: source, configDirectory: config, templateDirectory: template ?? self.template,
                runningAppVersion: "0.1.0", securityTxtDecision: { .preserve }, source: "test",
                logCenter: LogCenter(), gitCommitBatch: commit ?? { _, _, _ in "sha" })
        }
    }

    private static func package(micropub: String, extra: String = "") -> String {
        """
        {
          "name": "a-site",
          "dependencies": { "@dwk/micropub": "\(micropub)"\(extra) },
          "devDependencies": {}
        }
        """
    }

    private actor Commits {
        private(set) var batches: [[String]] = []
        func record(_ paths: [String]) { batches.append(paths) }
    }

    @Test func aPackageUpdateGoesIntoTheSameCommitAsTheFilesThatNeedIt() async throws {
        let site = try Fixture()
        try site.write(Self.package(micropub: "1.0.0-beta.9"), to: "package.json", in: site.source)
        try site.write("the site's", to: "package-lock.json", in: site.source)
        try DependencyBaseline.save(["@dwk/micropub": "1.0.0-beta.9"], to: site.config)
        try site.write(Self.package(micropub: "1.0.0-beta.18"), to: "package.json", in: site.template)
        try site.write("the template's", to: "package-lock.json", in: site.template)
        try site.write("new", to: "scripts/a.ts", in: site.template)

        let commits = Commits()
        let report = await site.migrate(commit: { _, paths, _ in await commits.record(paths); return "sha" })

        #expect(report.dependencyOffers?.updates == [
            DependencyUpdateOffer(name: "@dwk/micropub", currentRange: "1.0.0-beta.9", offeredRange: "1.0.0-beta.18"),
        ])
        #expect(await commits.batches == [[".site-config", "package-lock.json", "package.json", "scripts/a.ts"]])
        #expect(site.read("package-lock.json", in: site.source) == "the template's")
        let notice = try #require(SiteOpenUpdateNotice.build(migration: report))
        #expect(notice.details == ["Updated: 1 site framework file.", "Updated the site's building blocks: @dwk/micropub."])

        let second = await site.migrate()
        #expect(second.isEmpty)
        #expect(second.dependencyOffers == nil)
    }

    /// The template's lockfile doesn't cover a package that only the site has.
    @Test func aSiteWithItsOwnPackageLosesTheStaleLockfile() async throws {
        let site = try Fixture()
        try site.write(
            Self.package(micropub: "1.0.0-beta.9", extra: #", "left-pad": "^1.3.0""#), to: "package.json", in: site.source)
        try site.write("the site's", to: "package-lock.json", in: site.source)
        try site.write(Self.package(micropub: "1.0.0-beta.18"), to: "package.json", in: site.template)
        try site.write("the template's", to: "package-lock.json", in: site.template)

        let report = await site.migrate()

        #expect(report.packagePaths == ["package.json", "package-lock.json", ".site-config"])
        #expect(site.read("package-lock.json", in: site.source) == nil)
        #expect(site.read("package.json", in: site.source)?.contains(#""left-pad": "^1.3.0""#) == true)
    }

    /// The check now runs at each open, so a held-back update must not bring its notice each time.
    @Test func aHeldBackUpdateIsReportedOnceForEachRange() async throws {
        let site = try Fixture(kind: .emdash)
        try site.write(
            #"{ "dependencies": { "astro": "^6.2.0", "plugin": "1.0.0" } }"#, to: "package.json", in: site.source)
        let lockfile = """
        { "packages": { "node_modules/plugin": { "peerDependencies": { "astro": "^6.3.0" } } } }
        """
        try site.write(lockfile, to: "package-lock.json", in: site.source)
        try site.write(#"{ "dependencies": { "astro": "^7.1.3" } }"#, to: "emdash/package.json", in: site.template)

        let first = await site.migrate()
        #expect(first.dependencyOffers?.heldUpdates.map(\.offer.offeredRange) == ["^7.1.3"])
        #expect(first.isEmpty)
        #expect(await site.migrate().dependencyOffers == nil)

        try site.write(#"{ "dependencies": { "astro": "^7.5.1" } }"#, to: "emdash/package.json", in: site.template)
        #expect(await site.migrate().dependencyOffers?.heldUpdates.map(\.offer.offeredRange) == ["^7.5.1"])
        #expect(site.read("package-lock.json", in: site.source) == lockfile)
    }

    /// The other update deletes the lockfile that says why the first one is held.
    @Test func anUpdateStaysHeldAfterAnotherOneDeletesTheLockfile() async throws {
        let site = try Fixture(kind: .emdash)
        func package(plugin: String) -> String {
            #"{ "dependencies": { "astro": "^6.2.0", "@dwk/micropub": "1.0.0-beta.9", "plugin": "\#(plugin)" } }"#
        }
        try site.write(package(plugin: "1.0.0"), to: "package.json", in: site.source)
        try site.write("""
            { "packages": {
              "": { "dependencies": { "plugin": "1.0.0" } },
              "node_modules/plugin": { "peerDependencies": { "astro": "^6.3.0" } }
            } }
            """, to: "package-lock.json", in: site.source)
        try site.write(
            #"{ "dependencies": { "astro": "^7.1.3", "@dwk/micropub": "1.0.0-beta.18" } }"#,
            to: "emdash/package.json", in: site.template)

        let first = await site.migrate()
        #expect(first.dependencyOffers?.updates.map(\.name) == ["@dwk/micropub"])
        #expect(first.dependencyOffers?.heldUpdates.map(\.offer.name) == ["astro"])
        #expect(site.read("package-lock.json", in: site.source) == nil)

        #expect(await site.migrate().dependencyOffers == nil)
        #expect(site.read("package.json", in: site.source)?.contains(#""astro": "^6.2.0""#) == true)

        // Another version of the package may accept the update, and the old lockfile can't tell.
        let updated = try #require(site.read("package.json", in: site.source))
            .replacingOccurrences(of: #""plugin": "1.0.0""#, with: #""plugin": "2.0.0""#)
        try site.write(updated, to: "package.json", in: site.source)
        #expect(await site.migrate().dependencyOffers?.updates.map(\.name) == ["astro"])
    }

    /// Nothing changed at the first open, but this app version has compared the packages.
    @Test func aStaticSiteWithNothingToUpdateAlsoWaitsForTheNextAppVersion() async throws {
        let site = try Fixture()
        let package = Self.package(micropub: "1.0.0-beta.9")
        try site.write(package, to: "package.json", in: site.source)
        try site.write(package, to: "package.json", in: site.template)
        #expect(await site.migrate().isEmpty)

        try site.write(Self.package(micropub: "1.0.0-beta.18"), to: "package.json", in: site.template)
        #expect(await site.migrate().dependencyOffers == nil)
        #expect(site.read("package.json", in: site.source) == package)
    }

    /// The version number doesn't change between builds, and an EmDash site gets its Worker code
    /// from each one. A static site keeps its old Worker code, which can't use the new packages.
    @Test(arguments: [(AnglesitePackage.SiteKind.emdash, true), (.anglesite, false)])
    func onlyAnEmDashSiteFollowsATemplateOfTheSameAppVersion(
        kind: AnglesitePackage.SiteKind, updates: Bool
    ) async throws {
        let site = try Fixture(kind: kind, stamp: "0.1.0")
        try site.write(Self.package(micropub: "1.0.0-beta.9"), to: "package.json", in: site.source)
        for path in ["package.json", "emdash/package.json"] {
            try site.write(Self.package(micropub: "1.0.0-beta.18"), to: path, in: site.template)
        }

        #expect(await site.migrate().dependencyOffers?.updates.isEmpty == (updates ? false : nil))
    }

    /// An EmDash site whose marker can't be read would follow the wrong packages.
    @Test func aSiteOfAnUnknownKindKeepsItsPackages() async throws {
        let site = try Fixture(kind: .unrecognized("from-a-later-app"))
        let package = Self.package(micropub: "1.0.0-beta.9")
        try site.write(package, to: "package.json", in: site.source)
        try site.write(Self.package(micropub: "1.0.0-beta.18"), to: "package.json", in: site.template)

        #expect(await site.migrate().dependencyOffers == nil)
        #expect(site.read("package.json", in: site.source) == package)
    }

    /// With the app's real template: a site made before a package update ends with exactly the
    /// packages and lockfile that a new site gets.
    @Test(arguments: [AnglesitePackage.SiteKind.anglesite, .emdash])
    func anOlderSiteEndsWithTheTemplatesOwnPackages(kind: AnglesitePackage.SiteKind) async throws {
        let site = try Fixture(kind: kind)
        let template = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Template", isDirectory: true)
        let packages = EmDashScaffold.packageTemplateDirectory(templateURL: template, kind: kind)
        let current = try #require(site.read("package.json", in: packages))
        let declared = try PackageJSONDependencies.extract(from: current)
        let activityPub = try #require(declared["@dwk/activitypub"])
        let older = current.replacingOccurrences(
            of: "\"@dwk/activitypub\": \"\(activityPub)\"", with: "\"@dwk/activitypub\": \"1.0.0-beta.1\"")
        #expect(older != current)
        try site.write(older, to: "package.json", in: site.source)
        try site.write("{}", to: "package-lock.json", in: site.source)
        let overrides = try PackageJSONDependencies.extractOverrides(from: current)
        try DependencyBaseline.save(
            DependencyBaseline.recording(overrides, in: PackageJSONDependencies.extract(from: older)), to: site.config)

        let report = await site.migrate(template: template)

        #expect(report.dependencyOffers?.updates.map(\.name) == ["@dwk/activitypub"])
        #expect(site.read("package.json", in: site.source) == current)
        #expect(site.read("package-lock.json", in: site.source) == site.read("package-lock.json", in: packages))
    }
}
