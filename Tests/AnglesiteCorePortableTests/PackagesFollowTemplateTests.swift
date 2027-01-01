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

    @Test("a site that a teammate's newer app maintains stays as it is, and a refresh says which app made it")
    func sharedSite() async throws {
        let site = try Fixture(stamp: "0.2.0")
        try SharedSiteState().save(to: site.config)
        try site.write(Self.package(micropub: "1.0.0-beta.20"), to: "package.json", in: site.source)
        try site.write(Self.package(micropub: "1.0.0-beta.18"), to: "package.json", in: site.template)
        try site.write("newer", to: "scripts/a.ts", in: site.source)
        try site.write("older", to: "scripts/a.ts", in: site.template)
        #expect(await site.migrate().isEmpty)
        #expect(site.read("scripts/a.ts", in: site.source) == "newer")

        try site.write("SECURITY_TXT_MODE=disabled\nANGLESITE_VERSION=0.0.9\n", to: ".site-config", in: site.source)
        try site.write(Self.package(micropub: "1.0.0-beta.18"), to: "package.json", in: site.source)
        let report = await site.migrate()
        #expect(Set(report.touchedPaths) == ["scripts/a.ts", ".site-config"])
        #expect(site.read(".site-config", in: site.source)?.contains("ANGLESITE_VERSION=0.1.0") == true)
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

    private static let realTemplate = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)

    /// #2776, with the packages that the app really adds: `astro-seo-schema` needs `schema-dts` 1.
    @Test func anImportedSiteWithNewerSchemaTypesGetsEveryPackageThatFits() async throws {
        let site = try Fixture()
        try site.write(
            #"{ "dependencies": { "astro": "^7.4.12" }, "devDependencies": { "schema-dts": "^2.0.0" } }"#,
            to: "package.json", in: site.source)

        let report = await site.migrate(template: Self.realTemplate)

        let held = try #require(report.dependencyOffers?.heldAdditions)
        #expect(held.map(\.offer.name) == ["astro-seo-schema"])
        #expect(held.first?.blockers.map(\.dependentName) == ["schema-dts"])
        let template = try PackageJSONDependencies.extract(from: #require(site.read("package.json", in: Self.realTemplate)))
        let packages = try PackageJSONDependencies.extract(from: #require(site.read("package.json", in: site.source)))
        #expect(packages["schema-dts"] == "^2.0.0")
        #expect(Set(template.keys).subtracting(packages.keys) == ["astro-seo-schema"])
        #expect(SiteOpenUpdateNotice.build(migration: report)?.details.contains(
            "Anglesite didn't add astro-seo-schema, because it doesn't work with this site's version of schema-dts. "
                + "With both, the site's preview couldn't open.") == true)

        #expect(await site.migrate(template: Self.realTemplate).dependencyOffers == nil)

        // Once the site has a version that fits, the package comes in after all.
        let text = try #require(site.read("package.json", in: site.source))
        try site.write(text.replacingOccurrences(of: "^2.0.0", with: "^1.1.5"), to: "package.json", in: site.source)
        #expect(await site.migrate(template: Self.realTemplate).dependencyOffers?.additions.map(\.name) == ["astro-seo-schema"])
    }

    /// The template's own packages must never hold each other back.
    @Test func anImportedSiteWithNoPackagesOfItsOwnGetsAllOfTheTemplates() async throws {
        let site = try Fixture()
        try site.write(#"{ "dependencies": {}, "devDependencies": {} }"#, to: "package.json", in: site.source)

        let offers = try #require(await site.migrate(template: Self.realTemplate).dependencyOffers)

        #expect(offers.heldAdditions.isEmpty)
        let template = try PackageJSONDependencies.extract(from: #require(site.read("package.json", in: Self.realTemplate)))
        #expect(Set(offers.additions.map(\.name)) == Set(template.keys))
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

    /// The version number doesn't change between builds, but the template does.
    @Test(arguments: [AnglesitePackage.SiteKind.emdash, .anglesite])
    func aSiteFollowsATemplateOfTheSameAppVersion(kind: AnglesitePackage.SiteKind) async throws {
        let site = try Fixture(kind: kind, stamp: "0.1.0")
        try site.write(Self.package(micropub: "1.0.0-beta.9"), to: "package.json", in: site.source)
        for path in ["package.json", "emdash/package.json"] {
            try site.write(Self.package(micropub: "1.0.0-beta.18"), to: path, in: site.template)
        }

        #expect(await site.migrate().dependencyOffers?.updates.count == 1)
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

    // MARK: Packages that the app no longer uses (#2081)

    private static let oldTestSettings = """
        import { cloudflareTest } from "@cloudflare/vitest-pool-workers";
        import { defineConfig } from "vitest/config";

        """

    private static func olderPackage(scripts: String = "", wrangler: String = "4.153.0") -> String {
        """
        {
          "scripts": {\(scripts)},
          "dependencies": { "astro": "7.0.0" },
          "devDependencies": {
            "@cloudflare/vitest-pool-workers": "0.23.0",
            "typescript": "5.0.0",
            "wrangler": "\(wrangler)"
          }
        }
        """
    }

    private static let currentPackage = """
        {
          "dependencies": { "astro": "7.0.0" },
          "devDependencies": {
            "@cloudflare/vitest-plugin": "1.13.0",
            "cf": "1.2.0",
            "typescript": "5.0.0"
          }
        }
        """

    private func olderSite(_ package: String, testSettings: String = oldTestSettings) throws -> Fixture {
        let site = try Fixture()
        try site.write(package, to: "package.json", in: site.source)
        try site.write(testSettings, to: "vitest.config.ts", in: site.source)
        try site.write(
            #"{ "compilerOptions": { "types": ["@cloudflare/vitest-pool-workers/types", "node"] } }"#,
            to: "tsconfig.json", in: site.source)
        try DependencyBaseline.save(
            ["astro": "7.0.0", "@cloudflare/vitest-pool-workers": "0.23.0", "typescript": "5.0.0", "wrangler": "4.153.0"],
            to: site.config)
        try site.write(Self.currentPackage, to: "package.json", in: site.template)
        try site.write("the template's", to: "package-lock.json", in: site.template)
        return site
    }

    @Test func thePackagesThatAnglesiteDroppedLeaveTheSite() async throws {
        let site = try olderSite(Self.olderPackage())

        let report = await site.migrate()

        #expect(report.dependencyOffers?.retired == ["@cloudflare/vitest-pool-workers", "wrangler"])
        let package = try #require(site.read("package.json", in: site.source))
        #expect(try PackageJSONDependencies.extract(from: package)
            == PackageJSONDependencies.extract(from: Self.currentPackage))
        // The site has the template's packages, so it gets the lockfile they were tested with.
        #expect(site.read("package-lock.json", in: site.source) == "the template's")
        // Its own settings name the new test tool, or the build can't find the type definitions.
        #expect(site.read("vitest.config.ts", in: site.source)
            == Self.oldTestSettings.replacingOccurrences(of: "vitest-pool-workers", with: "vitest-plugin"))
        #expect(site.read("tsconfig.json", in: site.source)?.contains(#"["@cloudflare/vitest-plugin/types", "node"]"#) == true)
        #expect(report.otherTouchedPaths.contains("vitest.config.ts"))
        #expect(DependencyBaseline.load(from: site.config)?.keys.contains("wrangler") == false)
        #expect(SiteOpenUpdateNotice.build(migration: report)?.details.contains {
            $0.hasPrefix("Removed building blocks") && $0.contains("wrangler")
        } == true)
        #expect(await site.migrate().dependencyOffers == nil, "once is enough")
    }

    /// #2773: a new Astro project has none. Without `cf` it can't be published at all.
    @Test func aProjectWithNoDevDependenciesGetsWhatItPublishesWith() async throws {
        let site = try olderSite(#"{ "dependencies": { "astro": "7.0.0" } }"#)
        _ = await site.migrate()
        let ranges = try PackageJSONDependencies.extract(from: try #require(site.read("package.json", in: site.source)))
        #expect(ranges["cf"] != nil)
        #expect(await site.migrate().dependencyOffers == nil)
    }

    @Test func aPackageThatTheOwnerUsesStays() async throws {
        // A script of theirs, a range of theirs, and test settings that the replacement can't run.
        let deploys = try olderSite(Self.olderPackage(scripts: #" "ship": "wrangler deploy" "#))
        #expect(await deploys.migrate().dependencyOffers?.retired == ["@cloudflare/vitest-pool-workers"])
        let ranged = try olderSite(Self.olderPackage(wrangler: "^4.0.0"))
        #expect(await ranged.migrate().dependencyOffers?.retired == ["@cloudflare/vitest-pool-workers"])
        // A version that no template had, also when the baseline has it: an imported project's own.
        let imported = try olderSite(Self.olderPackage(wrangler: "4.100.0"))
        try DependencyBaseline.save(["wrangler": "4.100.0", "@cloudflare/vitest-pool-workers": "0.23.0"], to: imported.config)
        #expect(await imported.migrate().dependencyOffers?.retired == ["@cloudflare/vitest-pool-workers"])
        let settings = #"import { defineWorkersConfig } from "@cloudflare/vitest-pool-workers/config";"#
        let tests = try olderSite(Self.olderPackage(), testSettings: settings)
        #expect(await tests.migrate().dependencyOffers?.retired == ["wrangler"])
        #expect(tests.read("vitest.config.ts", in: tests.source) == settings)
        #expect(tests.read("tsconfig.json", in: tests.source)?.contains("vitest-pool-workers") == true)
        for name in ["vitest.config.mts", "vite.config.ts", "vitest.workspace.js"] {
            let elsewhere = try olderSite(Self.olderPackage())
            try FileManager.default.removeItem(at: elsewhere.source.appendingPathComponent("vitest.config.ts"))
            try elsewhere.write(settings, to: name, in: elsewhere.source)
            #expect(await elsewhere.migrate().dependencyOffers?.retired == ["wrangler"], "\(name)")
        }
        // With no place for the replacements, the old ones stay in use.
        let flat = try olderSite(#"""
            { "dependencies": { "astro": "7.0.0", "@cloudflare/vitest-pool-workers": "0.23.0", "wrangler": "4.153.0" },
              "devDependencies": [] }
            """#)
        _ = await flat.migrate()
        #expect(flat.read("package.json", in: flat.source)?.contains("wrangler") == true)
        #expect(flat.read("vitest.config.ts", in: flat.source) == Self.oldTestSettings)
        let configured = try olderSite(Self.olderPackage())
        try configured.write("{}", to: "wrangler.jsonc", in: configured.source)
        #expect(await configured.migrate().dependencyOffers?.retired == ["@cloudflare/vitest-pool-workers"])
    }

    @Test(arguments: [
        (#"{ "devDependencies": { "wrangler": "4.0.0" } }"#, #"{ "devDependencies": {  } }"#),
        (#"{ "devDependencies": { "wrangler": "4.0.0", "zod": "4.0.0" } }"#, #"{ "devDependencies": { "zod": "4.0.0" } }"#),
        (#"{ "devDependencies": { "a": "1.0.0", "wrangler": "4.0.0", "zod": "4.0.0" } }"#,
         #"{ "devDependencies": { "a": "1.0.0", "zod": "4.0.0" } }"#),
        (#"{ "dependencies": { "a": "1.0.0", "wrangler": "4.0.0" }, "wrangler": "x" }"#,
         #"{ "dependencies": { "a": "1.0.0" }, "wrangler": "x" }"#),
        (#"{ "devDependencies": { "wrangler-extra": "4.0.0" } }"#, #"{ "devDependencies": { "wrangler-extra": "4.0.0" } }"#),
    ])
    func removingAPackageKeepsTheRestOfTheFile(before: String, after: String) throws {
        #expect(PackageJSONDependencies.removing(["wrangler"], from: before) == after)
        #expect(throws: Never.self) { try PackageJSONDependencies.extract(from: after) }
    }
}
