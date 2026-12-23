import Testing
@testable import AnglesiteCore

/// #2673: which of the template's `overrides` a site gets.
@Suite struct DependencyOverrideSyncTests {
    private static let animate: DependencyOverride = .nested(["astro": .range("$astro")])

    private func keys(
        site: [String: DependencyOverride] = [:],
        baseline: [String: String]? = nil,
        template: [String: DependencyOverride],
        declared: [String: String] = ["astro": "^7.5.1"],
        locked: [String: [String]] = [:]
    ) -> [String] {
        DependencySync.overrideAdditions(
            site: site, baseline: baseline, template: template, declaredRanges: declared, lockedRequirements: locked
        ).map(\.key)
    }

    @Test func offersEveryOverrideTheSiteLacksSortedByKey() {
        #expect(keys(template: ["zod": .range("^4.6.6"), "@astroanimate/core": Self.animate, "ws@8": .range("^8.23.1")])
            == ["@astroanimate/core", "ws@8", "zod"])
    }

    @Test func theOwnersOverrideWinsUnderAnySelector() {
        #expect(keys(site: ["zod": .range("4.0.0")], template: ["zod": .range("^4.6.6")]).isEmpty)
        #expect(keys(site: ["undici@6": .range("6.1.0")], template: ["undici@7": .range("^7.30.1")]).isEmpty)
        #expect(keys(site: ["@scope/a@1": .range("1.0.0")], template: ["@scope/a": .range("^1.2.0")]).isEmpty)
    }

    @Test func anEntryTheTemplateAddedEarlierDoesNotKeepOutASecondOneForThatPackage() {
        let undici7: DependencyOverride = .range("^7.30.1")
        #expect(keys(site: ["undici@7": undici7], template: ["undici@7": undici7, "undici@6": .range("^6.9.0")])
            == ["undici@6"])
    }

    @Test func anOverrideTheOwnerRemovedIsNotAddedAgain() {
        #expect(keys(baseline: ["overrides/zod": "^4.6.6"], template: ["zod": .range("^4.6.6")]).isEmpty)
        // A baseline from before overrides were recorded says nothing about them.
        #expect(keys(baseline: ["astro": "^7.5.1", "zod": "^4.6.6"], template: ["zod": .range("^4.6.6")]) == ["zod"])
    }

    /// npm stops with `EOVERRIDE` for each of the refused cases here.
    @Test func neverOffersWhatNpmRefusesBesideTheSitesOwnDependencies() {
        #expect(keys(template: ["@astroanimate/core": Self.animate], declared: [:]).isEmpty)
        #expect(keys(template: ["zod": .range("^4.6.6")], declared: ["zod": "^3.25.0"]).isEmpty)
        #expect(keys(template: ["zod": .nested([".": .range("^4.6.6")])], declared: ["zod": "^3.25.0"]).isEmpty)
        // The same range, or a reference to the site's own, is no conflict.
        #expect(keys(template: ["zod": .range("^4.6.6")], declared: ["zod": "^4.6.6"]) == ["zod"])
        #expect(keys(template: ["zod": .range("$zod")], declared: ["zod": "^3.25.0"]) == ["zod"])
        // Declaring a package doesn't rule out an override for what is inside it.
        #expect(keys(template: ["@astroanimate/core": Self.animate], declared: ["astro": "^7.5.1", "@astroanimate/core": "0.1.2"])
            == ["@astroanimate/core"])
    }

    @Test(arguments: [
        (["^3.25.0"], false),
        (["^4.0.0", "^3.25.0"], false),
        (["^3.25.0 || ^4.0.0"], true),
        // Same major: lifting these is the point of the override.
        (["4.1.0"], true),
        (["^4.6.7"], true),
        ([">=3"], true),
        (["latest"], true),
        ([], true),
    ] as [([String], Bool)])
    func neverMovesAnInstalledDependentToAnotherMajor(requirements: [String], offered: Bool) {
        #expect(keys(template: ["zod": .range("^4.6.6")], locked: ["zod": requirements]) == (offered ? ["zod"] : []))
    }

    @Test func aKeyWithASelectorOnlyConcernsTheVersionsItNames() {
        #expect(keys(template: ["undici@7": .range("^7.30.1")], locked: ["undici": ["^8.0.0"]]) == ["undici@7"])
    }
}
