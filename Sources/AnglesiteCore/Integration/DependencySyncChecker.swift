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
    /// - Returns: The offers. An update or an addition that is held back is in them only until
    ///   ``DependencySyncApplier`` has recorded it once at that range.
    public static func check(
        sourceDirectory: URL,
        configDirectory: URL,
        templateDirectory: URL
    ) -> DependencySyncOffers {
        check(
            sourceDirectory: sourceDirectory, configDirectory: configDirectory,
            templateDirectory: templateDirectory, keepsOlderWorker: false)
    }

    /// The same check for a site that may keep its older Worker code (``StaticSiteWorker``). With
    /// `keepsOlderWorker` it keeps the packages of that code too, and everything else is checked
    /// against those.
    static func check(
        sourceDirectory: URL,
        configDirectory: URL,
        templateDirectory: URL,
        keepsOlderWorker: Bool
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
        var offers = DependencySync.diff(
            site: siteDeps,
            baseline: baseline,
            template: templateDeps,
            templateDevDependencyNames: Set(templateSections.devDependencies.keys)
        )
        if keepsOlderWorker { offers = StaticSiteWorker.withoutWorkerPackages(offers) }

        // #1440: the site's *foreign* dependencies (declared in its package.json but not
        // tracked by the template) may pin a peer range a template bump would violate —
        // e.g. an imported site's own @astrojs/cloudflare requiring the astro major the
        // template just moved past. Such a bump is held for the owner, not auto-offered.
        // A package of the app's own that goes away holds nothing back (#2081). With older Worker
        // code all of them stay, because that code is tested with one of them.
        let retired = keepsOlderWorker ? [] : RetiredPackages.toRemove(
            packageText: sitePackageText, site: siteDeps, baseline: baseline, template: templateDeps,
            additions: offers.additions, sourceDirectory: sourceDirectory)
        let untrackedNames = Set(siteDeps.keys).subtracting(templateDeps.keys).subtracting(retired)
        let sitePeers = offers.updates.isEmpty && offers.additions.isEmpty ? [:]
            : DependencyPeerCheck.foreignPeerRequirements(
                sourceDirectory: sourceDirectory, untrackedDependencyNames: Set(siteDeps.keys).subtracting(retired),
                configDirectory: configDirectory)
        let (allowed, held) = DependencyPeerCheck.partition(
            updates: offers.updates, foreignPeerRequirements: sitePeers.filter { untrackedNames.contains($0.key) })
        let foreignRequirements = DependencyPeerCheck.foreignRequirements(
            sourceDirectory: sourceDirectory, untrackedDependencyNames: untrackedNames,
            trackedDependencyNames: Set(templateDeps.keys), configDirectory: configDirectory)
        func overrides(for offers: DependencySyncOffers) -> [DependencyOverrideOffer] {
            overrideOffers(
                sitePackageText: sitePackageText, templatePackageText: templatePackageText, baseline: baseline,
                updates: offers.updates, additions: offers.additions, foreignRequirements: foreignRequirements)
        }

        // #2776: the offers and what the site keeps against each other's peers, with the overrides
        // that come along. For a package at the template's own range, the template's lockfile says
        // what npm installs now; the site's can describe an older release.
        let templatePeers = DependencyOfferCheck.templatePeers(templateDirectory: templateDirectory)
        let installedPeers = sitePeers.merging(
            templatePeers.filter { siteDeps[$0.key] != nil && siteDeps[$0.key] == templateDeps[$0.key] }
                .mapValues(\.ranges)) { _, template in template }
        let candidates = DependencySyncOffers(updates: allowed, additions: offers.additions, heldUpdates: held)
        let siteOverrides = (try? PackageJSONDependencies.extractOverrides(from: sitePackageText)) ?? [:]
        let checked = DependencyOfferCheck.holdingBackConflicts(
            in: candidates,
            declared: (try? PackageJSONDependencies.extractDeclaredRanges(from: sitePackageText)) ?? siteDeps,
            sitePeers: installedPeers, templatePeers: templatePeers,
            overrides: overrides(for: candidates).reduce(into: siteOverrides) { $0[$1.key] = $1.value })

        func isUnreported(_ name: String, _ range: String) -> Bool {
            baseline?[DependencyBaseline.key(forHeldOffer: name)] != range
        }
        let heldNames = Set(checked.heldAdditions.map(\.offer.name))
        return DependencySyncOffers(
            updates: checked.updates, additions: checked.additions,
            heldUpdates: checked.heldUpdates.filter { isUnreported($0.offer.name, $0.offer.offeredRange) },
            heldAdditions: checked.heldAdditions.filter { isUnreported($0.offer.name, $0.offer.offeredRange) },
            overrides: overrides(for: checked),
            // The app's old package stays while the one that takes its place can't come in.
            retired: retired.filter { !heldNames.contains(RetiredPackages.replacements[$0] ?? "") })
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
