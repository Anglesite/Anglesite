// Portable target: the check is Foundation-only, and this is the AnglesiteCore test target the
// Linux CI leg runs.
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("An added or updated package must fit the versions that the site keeps (#2776)")
struct DependencyOfferCheckTests {
    private static let seo = DependencyAdditionOffer(
        name: "astro-seo-schema", offeredRange: "^7.0.2", section: .dependencies)
    private static let seoPeers = DependencyOfferCheck.Peers(ranges: ["astro": "^7.0.0", "schema-dts": "^1.1.0"])

    private static func check(
        updates: [DependencyUpdateOffer] = [],
        additions: [DependencyAdditionOffer] = [],
        declared: [String: String],
        sitePeers: [String: [String: String]] = [:],
        templatePeers: [String: DependencyOfferCheck.Peers] = ["astro-seo-schema": seoPeers],
        overrides: [String: DependencyOverride] = [:]
    ) -> DependencySyncOffers {
        DependencyOfferCheck.holdingBackConflicts(
            in: DependencySyncOffers(updates: updates, additions: additions),
            declared: declared, sitePeers: sitePeers, templatePeers: templatePeers, overrides: overrides)
    }

    @Test("an addition is held back for a version that the site keeps")
    func addition() {
        let result = Self.check(additions: [Self.seo], declared: ["astro": "^7.4.12", "schema-dts": "^2.0.0"])
        #expect(result.additions.isEmpty)
        #expect(result.heldAdditions == [DependencyHeldAddition(
            offer: Self.seo, blockers: [DependencyPeerBlocker(dependentName: "schema-dts", requiredRange: "^1.1.0")])])
    }

    @Test("an addition comes in beside a version that fits, or none, or one that can't be read", arguments: [
        "^1.1.5", "1.1.2", "^1.0.0", ">=1", "latest", "github:me/schema-dts", nil,
    ])
    func fits(schema: String?) {
        var declared = ["astro": "^7.4.12"]
        declared["schema-dts"] = schema
        #expect(Self.check(additions: [Self.seo], declared: declared).additions == [Self.seo])
    }

    @Test("an update of the same sync counts, not the version that it replaces")
    func updateComesFirst() {
        let update = DependencyUpdateOffer(name: "astro", currentRange: "^5.0.0", offeredRange: "^7.5.2")
        let result = Self.check(updates: [update], additions: [Self.seo], declared: ["astro": "^5.0.0"])
        #expect(result.additions == [Self.seo])
        #expect(result.updates == [update])
    }

    /// Astro stays at 6 for a plugin of the site, so `astro-seo-schema` 7 has nothing to work with.
    @Test("an update is held back too, for a version that the site keeps")
    func update() {
        let update = DependencyUpdateOffer(name: "astro-seo-schema", currentRange: "^6.0.0", offeredRange: "^7.0.2")
        let result = Self.check(updates: [update], declared: ["astro": "^6.4.0", "astro-seo-schema": "^6.0.0"])
        #expect(result.updates.isEmpty)
        #expect(result.heldUpdates == [DependencyHeldUpdate(
            offer: update, blockers: [DependencyPeerBlocker(dependentName: "astro", requiredRange: "^7.0.0")])])
    }

    /// npm brings in a missing peer by itself, and stops at that one's conflict.
    @Test("a package that needs a held-back one is held back with it, unless it can do without", arguments: [true, false])
    func chain(optional: Bool) {
        let layout = DependencyAdditionOffer(name: "layout", offeredRange: "1.0.0", section: .dependencies)
        let result = Self.check(
            additions: [layout, Self.seo], declared: ["schema-dts": "^2.0.0"],
            templatePeers: [
                "astro-seo-schema": Self.seoPeers,
                "layout": .init(ranges: ["astro-seo-schema": "^7.0.0"], optional: optional ? ["astro-seo-schema"] : []),
            ])
        #expect(result.additions == (optional ? [layout] : []))
        #expect(result.heldAdditions.map(\.offer.name) == (optional ? ["astro-seo-schema"] : ["astro-seo-schema", "layout"]))
        #expect(result.heldAdditions.allSatisfy { $0.blockers.map(\.dependentName) == ["schema-dts"] })
    }

    /// `react-dom` 18 needs `react` 18. While both are updated together, its old need doesn't count.
    @Test("an update must fit what a package that stays needs", arguments: [true, false])
    func packageThatStays(isUpdatedToo: Bool) {
        let react = DependencyUpdateOffer(name: "react", currentRange: "^18.3.1", offeredRange: "^19.3.1")
        let dom = DependencyUpdateOffer(name: "react-dom", currentRange: "18.3.1", offeredRange: "^19.3.1")
        let result = Self.check(
            updates: isUpdatedToo ? [react, dom] : [react], declared: ["react": "^18.3.1", "react-dom": "18.3.1"],
            sitePeers: ["react-dom": ["react": "^18.3.1"]], templatePeers: ["react-dom": .init(ranges: ["react": "^19.3.1"])])
        #expect(result.updates == (isUpdatedToo ? [react, dom] : []))
        #expect(result.heldUpdates.flatMap(\.blockers)
            == (isUpdatedToo ? [] : [DependencyPeerBlocker(dependentName: "react-dom", requiredRange: "^18.3.1")]))
    }

    /// `react-dom` is held back in the first round, and in the next one it holds `react` back.
    @Test("a package whose update is held back stays, and what it needs counts again")
    func heldPackageStays() {
        let react = DependencyUpdateOffer(name: "react", currentRange: "^18.3.1", offeredRange: "^19.3.1")
        let dom = DependencyUpdateOffer(name: "react-dom", currentRange: "18.3.1", offeredRange: "^19.3.1")
        let result = Self.check(
            updates: [react, dom], declared: ["react": "^18.3.1", "react-dom": "18.3.1", "charts": "1.0.0"],
            sitePeers: ["react-dom": ["react": "^18.3.1"], "charts": ["react-dom": "^18.0.0"]], templatePeers: [:])
        #expect(result.updates.isEmpty)
        #expect(result.heldUpdates.map(\.offer.name) == ["react", "react-dom"])
    }

    /// Without the Vite plugin the site can't publish its Worker, and the owner has to know.
    @Test("the notice says so when the site can't publish without the package")
    func publishPackage() {
        let plugin = DependencyHeldAddition(
            offer: DependencyAdditionOffer(name: "@cloudflare/vite-plugin", offeredRange: "2.2.0", section: .devDependencies),
            blockers: [DependencyPeerBlocker(dependentName: "vite", requiredRange: "^7.0.0 || ^8.0.0")])
        #expect(DependencySyncCopy.heldCopy(for: plugin)
            == "Anglesite didn't add @cloudflare/vite-plugin, because it doesn't work with this site's version of vite. "
            + "With both, the site's preview couldn't open. "
            + "Until the site has another version of vite, Anglesite can't publish its server code.")
    }

    /// npm refuses a wrong version of an optional peer as well.
    @Test("an optional peer of the wrong version holds an addition back")
    func optionalPeer() {
        let validator = DependencyAdditionOffer(name: "html-validate", offeredRange: "^11.29.0", section: .devDependencies)
        let peers = ["html-validate": DependencyOfferCheck.Peers(ranges: ["jest": "^29.0.3 || ^30.0.0"], optional: ["jest"])]
        #expect(Self.check(additions: [validator], declared: ["jest": "^28.0.0"], templatePeers: peers).additions.isEmpty)
        #expect(Self.check(additions: [validator], declared: [:], templatePeers: peers).additions == [validator])
    }

    @Test("a package of the site's own that doesn't accept the addition holds it back")
    func foreignPeer() {
        let typescript = DependencyAdditionOffer(name: "typescript", offeredRange: "^5.9.3", section: .devDependencies)
        func result(_ range: String) -> DependencySyncOffers {
            Self.check(additions: [typescript], declared: ["linter": "1.0.0"], sitePeers: ["linter": ["typescript": range]])
        }
        #expect(result("^6.0.0").heldAdditions.first?.blockers
            == [DependencyPeerBlocker(dependentName: "linter", requiredRange: "^6.0.0")])
        #expect(result(">=5.9.5 <7").additions == [typescript])
    }

    /// `@astroanimate/core` accepts no Astro newer than 6; the template's override takes care of it.
    @Test("an override answers for the package that it is about", arguments: [
        ["@astroanimate/core": DependencyOverride.nested(["astro": .range("$astro")])],
        ["astro": .range("$astro")],
        [:],
    ])
    func overridden(overrides: [String: DependencyOverride]) {
        let core = DependencyAdditionOffer(name: "@astroanimate/core", offeredRange: "0.1.2", section: .dependencies)
        let result = Self.check(
            additions: [core], declared: ["astro": "^7.5.2"],
            templatePeers: ["@astroanimate/core": .init(ranges: ["astro": "^4.0.0 || ^5.0.0 || ^6.0.0"])],
            overrides: overrides)
        #expect(result.additions == (overrides.isEmpty ? [] : [core]))
    }

    @Test("two ranges meet when npm can pick one version for both", arguments: [
        ("^7.0.0", "^7.2.0", true), ("^7.4.12", "5 || 6 || 7", true), ("~1.0.5", "^1.1.0", false),
        ("1.0.0", "^1.1.0", false), ("2.x", "^1.1.0", false), ("^2.0.0", ">2.5.0 <3", true),
        ("^2.0.0", "1.0.0 - 2.3", true), ("^3.0.0", "*", true), ("^2.0.0", "workspace:*", nil), (">=1", "^2.0.0", nil),
        ("^1.0.0 || ^2.0.0", "^3.0.0", nil), ("*", "^3.0.0", nil), ("7", "^7.2.0", true), ("^19.3.1", ">= 16.8.0", true),
        ("^19.3.1", ">= 16.8", true), ("^ 2.0.0", "^1.1.0", false), ("^19.3.1", ">= 16.8.0 < 19", false),
        ("^0.6.9", "~0.10.1", false),
    ] as [(String, String, Bool?)])
    func ranges(range: String, peerRange: String, expected: Bool?) {
        #expect(DependencyPeerCheck.canMeet(range, peerRange: peerRange) == expected)
    }

    @Test("the template's peers come from its lockfile")
    func lockfile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("peers-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(DependencyOfferCheck.templatePeers(templateDirectory: directory).isEmpty)
        try Data("""
            { "packages": {
              "": { "peerDependencies": { "root": "1" } },
              "node_modules/html-validate": {
                "peerDependencies": { "jest": "^30.0.0", "vitest": "^4.0.1" },
                "peerDependenciesMeta": { "jest": { "optional": true } }
              },
              "node_modules/pagefind": { "version": "1.6.0" }
            } }
            """.utf8).write(to: directory.appendingPathComponent("package-lock.json"))
        #expect(DependencyOfferCheck.templatePeers(templateDirectory: directory) == [
            "html-validate": .init(ranges: ["jest": "^30.0.0", "vitest": "^4.0.1"], optional: ["jest"]),
        ])
    }
}
