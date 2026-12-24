import Foundation

/// Top-level entry point for the dependency-sync feature: the full 3-way diff over the files of
/// one site. Never throws — any
/// unreadable/malformed input degrades to "nothing to offer" (spec §7), since
/// this is a diagnostic convenience feature that must never block a site opening.
public enum DependencySyncChecker {
    /// Runs the whole check for one site, returning the offers to surface (empty = nothing to
    /// show). Any unreadable or malformed input degrades to `[]` per the type contract.
    ///
    /// The files themselves decide, at each open (#2642). The check used to stop when the site's
    /// `ANGLESITE_VERSION` stamp matched the app's version, on the idea that one app version has
    /// one template (spec §3.1). The template also changes between builds with one version
    /// number: a site then got the template's new code at each open, and never the packages that
    /// the code needs. The check reads three small files, so it needs no shortcut.
    ///
    /// - Parameters:
    ///   - sourceDirectory: The site's `Source/`.
    ///   - configDirectory: The site's `Config/`, which holds its ``DependencyBaseline``.
    ///   - templateDirectory: The directory whose `package.json` the site follows
    ///     (``EmDashScaffold/packageTemplateDirectory(templateURL:kind:)``).
    /// - Returns: The offers. An update that is held back is in them only until
    ///   ``DependencySyncApplier`` has recorded it once at that range.
    public static func check(
        sourceDirectory: URL,
        configDirectory: URL,
        templateDirectory: URL
    ) -> DependencySyncOffers {
        guard let sitePackageText = try? String(
                contentsOf: sourceDirectory.appendingPathComponent("package.json"), encoding: .utf8),
              let siteDeps = try? PackageJSONDependencies.extract(from: sitePackageText),
              let templatePackageText = try? String(
                contentsOf: templateDirectory.appendingPathComponent("package.json"), encoding: .utf8),
              let templateSections = try? PackageJSONDependencies.extractSections(from: templatePackageText)
        else { return DependencySyncOffers() }

        var templateDeps = templateSections.dependencies
        templateDeps.merge(templateSections.devDependencies) { _, new in new }

        let baseline = DependencyBaseline.load(from: configDirectory)
        let offers = DependencySync.diff(
            site: siteDeps,
            baseline: baseline,
            template: templateDeps,
            templateDevDependencyNames: Set(templateSections.devDependencies.keys)
        )

        // #1440: the site's *foreign* dependencies (declared in its package.json but not
        // tracked by the template) may pin a peer range a template bump would violate —
        // e.g. an imported site's own @astrojs/cloudflare requiring the astro major the
        // template just moved past. Such a bump is held for the owner, not auto-offered.
        // A package of the app's own that goes away holds nothing back (#2081).
        let retired = RetiredPackages.toRemove(
            packageText: sitePackageText, site: siteDeps, baseline: baseline, template: templateDeps,
            additions: offers.additions, sourceDirectory: sourceDirectory)
        let untrackedNames = Set(siteDeps.keys).subtracting(templateDeps.keys).subtracting(retired)
        var allowed: [DependencyUpdateOffer] = []
        var held: [DependencyHeldUpdate] = []
        if !offers.updates.isEmpty {
            let foreignPeers = DependencyPeerCheck.foreignPeerRequirements(
                sourceDirectory: sourceDirectory, untrackedDependencyNames: untrackedNames,
                configDirectory: configDirectory)
            (allowed, held) = DependencyPeerCheck.partition(
                updates: offers.updates, foreignPeerRequirements: foreignPeers)
        }
        let overrides = overrideOffers(
            sitePackageText: sitePackageText, templatePackageText: templatePackageText, baseline: baseline,
            updates: allowed, additions: offers.additions,
            foreignRequirements: DependencyPeerCheck.foreignRequirements(
                sourceDirectory: sourceDirectory, untrackedDependencyNames: untrackedNames,
                trackedDependencyNames: Set(templateDeps.keys), configDirectory: configDirectory))
        let unreported = held.filter {
            baseline?[DependencyBaseline.key(forHeldUpdate: $0.offer.name)] != $0.offer.offeredRange
        }
        return DependencySyncOffers(
            updates: allowed, additions: offers.additions, heldUpdates: unreported, overrides: overrides,
            retired: retired)
    }

    /// The template's `overrides` to add beside the offered packages (#2673), checked against the
    /// `package.json` as it will be once `updates` and `additions` are in it.
    private static func overrideOffers(
        sitePackageText: String,
        templatePackageText: String,
        baseline: [String: String]?,
        updates: [DependencyUpdateOffer],
        additions: [DependencyAdditionOffer],
        foreignRequirements: [String: [String]]
    ) -> [DependencyOverrideOffer] {
        guard let template = try? PackageJSONDependencies.extractOverrides(from: templatePackageText), !template.isEmpty,
              let site = try? PackageJSONDependencies.extractOverrides(from: sitePackageText),
              var declaredRanges = try? PackageJSONDependencies.extractDeclaredRanges(from: sitePackageText)
        else { return [] }
        for offer in additions { declaredRanges[offer.name] = offer.offeredRange }
        for offer in updates { declaredRanges[offer.name] = offer.offeredRange }
        return DependencySync.overrideAdditions(
            site: site, baseline: baseline, template: template, declaredRanges: declaredRanges,
            foreignRequirements: foreignRequirements)
    }
}
