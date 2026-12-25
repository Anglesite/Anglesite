import Testing
import Foundation
@testable import AnglesiteCore

@Suite struct DependencySyncCheckerTests {
    private func tmpDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func writeFile(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func makeSite(siteConfig: String?, packageJSON: String, baseline: [String: String]?) throws -> (source: URL, config: URL) {
        let root = tmpDir()
        let source = root.appendingPathComponent("Source")
        let config = root.appendingPathComponent("Config")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try writeFile(packageJSON, to: source.appendingPathComponent("package.json"))
        if let siteConfig {
            try writeFile(siteConfig, to: source.appendingPathComponent(".site-config"))
        }
        if let baseline {
            try DependencyBaseline.save(baseline, to: config)
        }
        return (source, config)
    }

    private func makeTemplate(packageJSON: String) throws -> URL {
        let dir = tmpDir()
        try writeFile(packageJSON, to: dir.appendingPathComponent("package.json"))
        return dir
    }

    private static let stalePackageJSON = """
    { "dependencies": { "astro": "^5.0.0" } }
    """
    private static let currentTemplatePackageJSON = """
    { "dependencies": { "astro": "^6.4.8" } }
    """

    /// #2642: the version number stays the same between builds, and the template's packages don't.
    @Test func aCurrentVersionStampDoesNotHideAnOlderPackage() throws {
        let (source, config) = try makeSite(
            siteConfig: "ANGLESITE_VERSION=1.4.0\n", packageJSON: Self.stalePackageJSON,
            baseline: ["astro": "^5.0.0"])
        let template = try makeTemplate(packageJSON: Self.currentTemplatePackageJSON)
        let offers = DependencySyncChecker.check(
            sourceDirectory: source, configDirectory: config, templateDirectory: template
        )
        #expect(offers.updates.map(\.offeredRange) == ["^6.4.8"])
    }

    @Test func offersANewerRangeForAnUntouchedPackage() throws {
        let (source, config) = try makeSite(
            siteConfig: "ANGLESITE_VERSION=1.2.0\n",
            packageJSON: Self.stalePackageJSON,
            baseline: ["astro": "^5.0.0"]
        )
        let template = try makeTemplate(packageJSON: Self.currentTemplatePackageJSON)
        let offers = DependencySyncChecker.check(
            sourceDirectory: source, configDirectory: config, templateDirectory: template
        )
        #expect(offers.updates == [DependencyUpdateOffer(name: "astro", currentRange: "^5.0.0", offeredRange: "^6.4.8")])
    }

    @Test func worksWithNoSiteConfigAtAll() throws {
        let (source, config) = try makeSite(siteConfig: nil, packageJSON: Self.stalePackageJSON, baseline: nil)
        let template = try makeTemplate(packageJSON: Self.currentTemplatePackageJSON)
        let offers = DependencySyncChecker.check(
            sourceDirectory: source, configDirectory: config, templateDirectory: template
        )
        #expect(offers.updates == [DependencyUpdateOffer(name: "astro", currentRange: "^5.0.0", offeredRange: "^6.4.8")])
    }

    @Test func returnsEmptyRatherThanThrowingWhenPackageJSONIsMissing() throws {
        let root = tmpDir()
        let source = root.appendingPathComponent("Source")
        let config = root.appendingPathComponent("Config")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let template = try makeTemplate(packageJSON: Self.currentTemplatePackageJSON)
        let offers = DependencySyncChecker.check(
            sourceDirectory: source, configDirectory: config, templateDirectory: template
        )
        #expect(offers.isEmpty)
    }

    @Test func surfacesANewTemplateDevDependencyAsAnAdditionOffer() throws {
        let (source, config) = try makeSite(
            siteConfig: "ANGLESITE_VERSION=1.2.0\n",
            packageJSON: """
            { "dependencies": { "astro": "^6.4.8" }, "devDependencies": {} }
            """,
            baseline: ["astro": "^6.4.8"]
        )
        let template = try makeTemplate(packageJSON: """
        { "dependencies": { "astro": "^6.4.8" }, "devDependencies": { "html-validate": "^11.6.0" } }
        """)
        let offers = DependencySyncChecker.check(
            sourceDirectory: source, configDirectory: config, templateDirectory: template
        )
        #expect(offers.additions == [DependencyAdditionOffer(name: "html-validate", offeredRange: "^11.6.0", section: .devDependencies)])
    }

    // MARK: - #1440: foreign peerDependencies hold a bump out of the auto-offer

    /// The #1426/#1440 repro, end to end: an imported site carries its own (untracked)
    /// `@astrojs/cloudflare@13.5.0`, whose `peerDependencies` require `astro ^6.3.0`. The
    /// template legitimately bumps `astro` to `^7.1.3` — but applying that would leave the
    /// site unable to `npm install` at all, so the bump must be held for the owner, not
    /// silently auto-offered as a safe update.
    @Test func holdsABumpThatViolatesAForeignDependencysPeerRange() throws {
        let (source, config) = try makeSite(
            siteConfig: "ANGLESITE_VERSION=1.2.0\n",
            packageJSON: """
            { "dependencies": { "astro": "^6.2.0", "@astrojs/cloudflare": "13.5.0" } }
            """,
            baseline: ["astro": "^6.2.0"]
        )
        try """
        {
          "lockfileVersion": 3,
          "packages": {
            "node_modules/@astrojs/cloudflare": {
              "version": "13.5.0",
              "peerDependencies": { "astro": "^6.3.0" }
            }
          }
        }
        """.write(to: source.appendingPathComponent("package-lock.json"), atomically: true, encoding: .utf8)
        let template = try makeTemplate(packageJSON: """
        { "dependencies": { "astro": "^7.1.3" } }
        """)
        let offers = DependencySyncChecker.check(
            sourceDirectory: source, configDirectory: config, templateDirectory: template
        )
        #expect(offers.updates.isEmpty)
        #expect(offers.heldUpdates == [
            DependencyHeldUpdate(
                offer: DependencyUpdateOffer(name: "astro", currentRange: "^6.2.0", offeredRange: "^7.1.3"),
                blockers: [DependencyPeerBlocker(dependentName: "@astrojs/cloudflare", requiredRange: "^6.3.0")]
            )
        ])
        #expect(!offers.isEmpty)  // held bumps still surface the sheet, so the owner learns why
    }

    @Test func stillOffersABumpAForeignPeerRangeAllows() throws {
        let (source, config) = try makeSite(
            siteConfig: "ANGLESITE_VERSION=1.2.0\n",
            packageJSON: """
            { "dependencies": { "astro": "^6.2.0", "@astrojs/cloudflare": "14.2.1" } }
            """,
            baseline: ["astro": "^6.2.0"]
        )
        try """
        {
          "lockfileVersion": 3,
          "packages": {
            "node_modules/@astrojs/cloudflare": {
              "version": "14.2.1",
              "peerDependencies": { "astro": "^7.2.0 || ^6.4.0" }
            }
          }
        }
        """.write(to: source.appendingPathComponent("package-lock.json"), atomically: true, encoding: .utf8)
        let template = try makeTemplate(packageJSON: """
        { "dependencies": { "astro": "^6.4.8" } }
        """)
        let offers = DependencySyncChecker.check(
            sourceDirectory: source, configDirectory: config, templateDirectory: template
        )
        #expect(offers.updates == [DependencyUpdateOffer(name: "astro", currentRange: "^6.2.0", offeredRange: "^6.4.8")])
        #expect(offers.heldUpdates.isEmpty)
    }

    /// A dependency the template *does* track is never treated as a foreign blocker —
    /// tracked packages are the template's own responsibility to keep mutually compatible.
    @Test func doesNotTreatTemplateTrackedDependenciesAsForeignBlockers() throws {
        let (source, config) = try makeSite(
            siteConfig: "ANGLESITE_VERSION=1.2.0\n",
            packageJSON: """
            { "dependencies": { "astro": "^6.2.0", "astro-seo-schema": "^5.0.0" } }
            """,
            baseline: ["astro": "^6.2.0", "astro-seo-schema": "^5.0.0"]
        )
        try """
        {
          "lockfileVersion": 3,
          "packages": {
            "node_modules/astro-seo-schema": {
              "peerDependencies": { "astro": "^6.0.0" }
            }
          }
        }
        """.write(to: source.appendingPathComponent("package-lock.json"), atomically: true, encoding: .utf8)
        // The template tracks astro-seo-schema (and would bump it alongside astro).
        let template = try makeTemplate(packageJSON: """
        { "dependencies": { "astro": "^7.1.3", "astro-seo-schema": "^6.0.0" } }
        """)
        let offers = DependencySyncChecker.check(
            sourceDirectory: source, configDirectory: config, templateDirectory: template
        )
        #expect(offers.updates.count == 2)
        #expect(offers.heldUpdates.isEmpty)
    }

    /// #2776: the owner chose the version of `react-dom`, so it stays, and `react` with it.
    @Test func holdsABumpThatATrackedPackageOfTheOwnersVersionRefuses() throws {
        let (source, config) = try makeSite(
            siteConfig: nil,
            packageJSON: """
            { "dependencies": { "react": "^18.2.0", "react-dom": "18.3.1" } }
            """,
            baseline: ["react": "^18.2.0", "react-dom": "^18.2.0"])
        try writeFile("""
        { "packages": { "node_modules/react-dom": { "peerDependencies": { "react": "^18.3.1" } } } }
        """, to: source.appendingPathComponent("package-lock.json"))
        let template = try makeTemplate(packageJSON: """
        { "dependencies": { "react": "^19.3.1", "react-dom": "^19.3.1" } }
        """)
        let offers = DependencySyncChecker.check(
            sourceDirectory: source, configDirectory: config, templateDirectory: template)
        #expect(offers.updates.isEmpty)
        #expect(offers.heldUpdates.map(\.offer.name) == ["react"])
        #expect(offers.heldUpdates.first?.blockers.map(\.dependentName) == ["react-dom"])
    }

    // MARK: - #2673: the template's overrides come with its packages

    /// An imported Astro 7 site without the template's packages. `@astroanimate/core` accepts no
    /// Astro newer than 6, so adding it without its override makes `npm install` fail (ERESOLVE).
    @Test func addsTheOverrideThatAnAddedPackageNeedsToInstall() throws {
        let (source, config) = try makeSite(
            siteConfig: "SITE_NAME=Imported\n",
            packageJSON: """
            { "dependencies": {}, "devDependencies": { "astro": "^7.4.7" }, "overrides": { "svgo": { "css-what": "^8.1.0" } } }
            """,
            baseline: nil
        )
        let template = try makeTemplate(packageJSON: """
        {
          "dependencies": { "astro": "^7.5.1", "@astroanimate/core": "0.1.2" },
          "overrides": { "@astroanimate/core": { "astro": "$astro" } }
        }
        """)
        let offers = DependencySyncChecker.check(
            sourceDirectory: source, configDirectory: config, templateDirectory: template)
        #expect(offers.overrides == [
            DependencyOverrideOffer(key: "@astroanimate/core", value: .nested(["astro": .range("$astro")]))
        ])

        try DependencySyncApplier.apply(offers, sourceDirectory: source, configDirectory: config, runningAppVersion: "1.4.0")
        let updated = try String(contentsOf: source.appendingPathComponent("package.json"), encoding: .utf8)
        #expect(try PackageJSONDependencies.extract(from: updated) == ["astro": "^7.5.1", "@astroanimate/core": "0.1.2"])
        #expect(try PackageJSONDependencies.extractOverrides(from: updated) == [
            "svgo": .nested(["css-what": .range("^8.1.0")]),
            "@astroanimate/core": .nested(["astro": .range("$astro")]),
        ])
    }

    /// A site that an earlier version of the app already gave the package, but not the override.
    @Test func repairsASiteThatAlreadyHasThePackages() throws {
        let packageJSON = """
        { "dependencies": { "astro": "^7.5.1", "@astroanimate/core": "0.1.2" } }
        """
        let (source, config) = try makeSite(
            siteConfig: "ANGLESITE_VERSION=1.2.0\n", packageJSON: packageJSON,
            baseline: ["astro": "^7.5.1", "@astroanimate/core": "0.1.2"])
        let template = try makeTemplate(packageJSON: """
        {
          "dependencies": { "astro": "^7.5.1", "@astroanimate/core": "0.1.2" },
          "overrides": { "@astroanimate/core": { "astro": "$astro" } }
        }
        """)
        let offers = DependencySyncChecker.check(
            sourceDirectory: source, configDirectory: config, templateDirectory: template)
        #expect(offers.updates.isEmpty && offers.additions.isEmpty)
        #expect(offers.overrides.map(\.key) == ["@astroanimate/core"])
        #expect(!offers.isEmpty)
    }

    private func overrideKeys(packageJSON: String, lockedPackages: String, template: String) throws -> [String] {
        let (source, config) = try makeSite(siteConfig: nil, packageJSON: packageJSON, baseline: nil)
        try writeFile(
            "{ \"lockfileVersion\": 3, \"packages\": { \(lockedPackages) } }",
            to: source.appendingPathComponent("package-lock.json"))
        return DependencySyncChecker.check(
            sourceDirectory: source, configDirectory: config,
            templateDirectory: try makeTemplate(packageJSON: template)
        ).overrides.map(\.key)
    }

    private static let zodTemplate = """
    { "dependencies": { "astro": "^7.5.1" }, "overrides": { "zod": "^4.6.6", "ws@8": "^8.23.1" } }
    """

    /// npm applies a root override to every kind of requirement, and reports no error when it
    /// gives a peer the wrong major version.
    @Test(arguments: ["dependencies", "peerDependencies", "optionalDependencies"])
    func keepsOutAnOverrideThatWouldBreakTheSitesOwnDependency(section: String) throws {
        #expect(try overrideKeys(
            packageJSON: """
            { "dependencies": { "astro": "^7.5.1", "old-plugin": "^1.0.0" } }
            """,
            lockedPackages: """
            "node_modules/old-plugin": { "\(section)": { "zod": "^3.25.0" } }
            """,
            template: Self.zodTemplate) == ["ws@8"])
    }

    /// `old-plugin` gets the `helper` nested in it, which needs `zod` 3, not the one at the top.
    @Test func followsTheLockfileToWhatADependencyInstalls() throws {
        #expect(try overrideKeys(
            packageJSON: """
            { "dependencies": { "astro": "^7.5.1", "old-plugin": "^1.0.0" } }
            """,
            lockedPackages: """
            "node_modules/old-plugin": { "dependencies": { "@x/helper": "^1.0.0" } },
            "node_modules/@x/helper": { "dependencies": { "zod": "^4.0.0" } },
            "node_modules/old-plugin/node_modules/@x/helper": { "dependencies": { "leaf": "^1.0.0" } },
            "node_modules/leaf": { "dependencies": { "zod": "^3.25.0", "old-plugin": "^1.0.0" } }
            """,
            template: Self.zodTemplate) == ["ws@8"])
    }

    /// The lockfile describes the site before this sync: Astro 5 needs `zod` 3, but the same
    /// sync moves the site to Astro 7. A foreign package that has Astro as a peer changes nothing.
    @Test func ignoresWhatThePackagesTheTemplateTracksNeededBefore() throws {
        #expect(try overrideKeys(
            packageJSON: """
            { "dependencies": { "astro": "^5.18.2", "own-plugin": "^1.0.0" } }
            """,
            lockedPackages: """
            "node_modules/astro": { "dependencies": { "zod": "^3.25.76", "zod-to-ts": "^1.2.0" } },
            "node_modules/zod-to-ts": { "peerDependencies": { "zod": "^3" } },
            "node_modules/own-plugin": { "peerDependencies": { "astro": ">=5" } }
            """,
            template: Self.zodTemplate) == ["ws@8", "zod"])
    }
}
