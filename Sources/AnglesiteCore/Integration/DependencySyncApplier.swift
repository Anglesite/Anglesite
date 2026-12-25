import Foundation

/// Applies an accepted dependency-sync decision (spec §6, #1108): rewrites
/// `package.json`'s version ranges and inserts any accepted new-dependency
/// entries and the `overrides` they need (#2673), takes out the packages that the app no longer
/// uses (#2081), replaces the now-stale `package-lock.json`,
/// refreshes the baseline for updates, additions, overrides and held-back offers, and bumps the
/// `ANGLESITE_VERSION` stamp. The lockfile change, baseline save, and version bump are best-effort
/// (`try?`) once the package.json rewrite itself has succeeded — none of them are
/// things the user's file-open flow should hard-fail on.
///
/// The lockfile becomes the template's own when the site now declares exactly the packages the
/// template does: those versions were tested together, and the preview installs them from the
/// image without a download. For any other site it moves to `Config/`, so the next preview boot's
/// `hydrate.sh` resolves the packages through its normal `npm install` path.
public enum DependencySyncApplier {
    /// The only failures `apply` surfaces — both about the `package.json` rewrite itself. Every
    /// later step (lockfile delete, baseline save, version stamp) is deliberately best-effort
    /// and never reaches the caller (see the type doc comment).
    public enum ApplyError: Error, Equatable {
        /// `Source/package.json` couldn't be read — nothing was modified.
        case readFailed
        /// The rewritten `package.json` couldn't be written back; the atomic write means the
        /// original file is still intact.
        case writeFailed
    }

    /// What one ``apply(_:sourceDirectory:configDirectory:templateDirectory:runningAppVersion:)``
    /// did to the site.
    public struct Applied: Sendable, Equatable {
        /// The offers that are in `package.json` now, and the held-back ones it recorded.
        public let offers: DependencySyncOffers
        /// The `Source/`-relative paths that changed, for the caller to commit. A publish builds
        /// only committed work (#2255), so without a commit it keeps the old packages.
        public let changedPaths: [String]
    }

    /// Applies accepted `offers` to the site: rewrites `Source/package.json`'s version ranges,
    /// then best-effort replaces the stale lockfile, folds the offered ranges into the
    /// ``DependencyBaseline``, and stamps `.site-config`'s `ANGLESITE_VERSION` with
    /// `runningAppVersion`, as a record of which app last changed the packages.
    ///
    /// - Parameters:
    ///   - offers: What ``DependencySyncChecker`` found, or one offer of it.
    ///   - sourceDirectory: The site's `Source/`.
    ///   - configDirectory: The site's `Config/`.
    ///   - templateDirectory: The directory the offers came from, for its lockfile. With `nil` the
    ///     site's lockfile always moves to `Config/`.
    ///   - runningAppVersion: The app's version, or `nil` when it has none (a test host): the stamp
    ///     then stays as it is.
    /// - Returns: What was really written. An offer whose place isn't in the file is not in it.
    /// - Throws: `ApplyError` only when `package.json` can't be read or written — the one step
    ///   whose failure would leave the offer silently unapplied.
    @discardableResult
    public static func apply(
        _ offers: DependencySyncOffers,
        sourceDirectory: URL,
        configDirectory: URL,
        templateDirectory: URL? = nil,
        runningAppVersion: String?
    ) throws -> Applied {
        let packageJSONURL = sourceDirectory.appendingPathComponent("package.json")
        guard let originalText = try? String(contentsOf: packageJSONURL, encoding: .utf8) else {
            throw ApplyError.readFailed
        }
        var updatedText = PackageJSONDependencies.apply(offers.updates, to: originalText)
        updatedText = PackageJSONDependencies.applyAdditions(offers.additions, to: updatedText)
        updatedText = PackageJSONDependencies.applyOverrides(offers.overrides, to: updatedText)
        updatedText = PackageJSONDependencies.removing(offers.retired, from: updatedText)

        // Re-parse once and reuse the result for everything below. This both
        // gates the write against ever landing corrupted JSON on disk (`applyAdditions`
        // does text insertion, not just in-place substitution, so a bug there could
        // in principle produce invalid output) and tells us which offers actually
        // landed — `PackageJSONDependencies.apply`/`.applyAdditions` are both
        // best-effort and silently no-op an offer whose target name/section isn't
        // found in the site's package.json.
        guard let landedSections = try? PackageJSONDependencies.extractSections(from: updatedText) else {
            throw ApplyError.writeFailed
        }
        let landed = landedSections.dependencies.merging(landedSections.devDependencies) { _, new in new }

        do {
            try updatedText.write(to: packageJSONURL, atomically: true, encoding: .utf8)
        } catch {
            throw ApplyError.writeFailed
        }

        // Only invalidate the lockfile when an offer actually changed package.json (#1440):
        // a decision that lands nothing — e.g. every bump was held back by a foreign peer
        // range, or a stale offer's target isn't in the file — must not force the next boot
        // through a from-scratch resolve for an unchanged dependency set.
        var changedPaths: [String] = []
        if updatedText != originalText {
            changedPaths = ["package.json", lockfileName]
            replaceLockfile(
                sourceDirectory: sourceDirectory, configDirectory: configDirectory, packageText: updatedText,
                templateDirectory: templateDirectory)
        }

        // Seed from every dependency in the freshly-written package.json when the
        // site has no baseline yet (legacy sites scaffolded before the baseline
        // mechanism existed, or sites created via File > Import) — mirrors what
        // `SiteScaffolder` writes at scaffold time (the full template dependency
        // set, not just what changed). Without this, a site's baseline would end
        // up containing only the name(s) from *this* accepted offer, and
        // `DependencySync.diff`'s `guard let baselineRange = baseline[name]` would
        // silently withhold future bump offers for every other dependency the
        // site has.
        var newBaseline = DependencyBaseline.load(from: configDirectory) ?? landed
        // Only baseline an update/addition that actually landed in `updatedText`:
        // the merged range now equals the offered range. Applies equally to both
        // kinds — `applyAdditions` also silently skips an offer whose name is
        // already present in the target section (see its own doc comment), so an
        // addition's mere presence in `landed` doesn't prove *this* offer wrote
        // it; only an exact range match does. Baselining an offer that silently
        // no-opped would make `DependencySync.diff`'s gates think it already
        // landed and withhold it forever, with no way for the user to ever see or
        // recover it.
        let landedUpdates = offers.updates.filter { landed[$0.name] == $0.offeredRange }
        let landedAdditions = offers.additions.filter { landed[$0.name] == $0.offeredRange }
        for offer in landedUpdates { newBaseline[offer.name] = offer.offeredRange }
        for offer in landedAdditions { newBaseline[offer.name] = offer.offeredRange }
        let landedRetired = offers.retired.filter { landed[$0] == nil }
        for name in landedRetired { newBaseline[name] = nil }
        // Every override in the file, not only the ones just added: the baseline answers "did this
        // site ever have it", so that an override the owner removes isn't added again.
        let landedOverrides = (try? PackageJSONDependencies.extractOverrides(from: updatedText)) ?? [:]
        newBaseline = DependencyBaseline.recording(landedOverrides, in: newBaseline)
        for held in offers.heldUpdates {
            newBaseline[DependencyBaseline.key(forHeldOffer: held.offer.name)] = held.offer.offeredRange
        }
        for held in offers.heldAdditions {
            newBaseline[DependencyBaseline.key(forHeldOffer: held.offer.name)] = held.offer.offeredRange
        }
        try? DependencyBaseline.save(newBaseline, to: configDirectory)

        if let runningAppVersion, updatedText != originalText {
            let siteConfigURL = sourceDirectory.appendingPathComponent(".site-config")
            let existingConfig = (try? String(contentsOf: siteConfigURL, encoding: .utf8)) ?? ""
            let updatedConfig = SiteConfigFile.upsert([("ANGLESITE_VERSION", runningAppVersion)], into: existingConfig)
            if updatedConfig != existingConfig,
               (try? updatedConfig.write(to: siteConfigURL, atomically: true, encoding: .utf8)) != nil {
                changedPaths.append(".site-config")
            }
        }
        return Applied(
            offers: DependencySyncOffers(
                updates: landedUpdates, additions: landedAdditions, heldUpdates: offers.heldUpdates,
                heldAdditions: offers.heldAdditions,
                overrides: offers.overrides.filter { landedOverrides[$0.key] == $0.value }, retired: landedRetired),
            changedPaths: changedPaths)
    }

    private static let lockfileName = "package-lock.json"

    /// Gives the site the template's lockfile when `packageText` declares the same packages as the
    /// template's `package.json`, and moves the site's to `Config/` in every other case, where
    /// ``DependencyPeerCheck`` still reads what the site's own packages need.
    private static func replaceLockfile(
        sourceDirectory: URL, configDirectory: URL, packageText: String, templateDirectory: URL?
    ) {
        let siteLockfile = sourceDirectory.appendingPathComponent(lockfileName)
        let copy = configDirectory.appendingPathComponent(DependencyPeerCheck.replacedLockfileName)
        if let templateDirectory,
           let templateText = try? String(
               contentsOf: templateDirectory.appendingPathComponent("package.json"), encoding: .utf8),
           let sitePackages = PackageJSONDependencies.installInputs(of: packageText),
           sitePackages == PackageJSONDependencies.installInputs(of: templateText),
           let lockfile = try? Data(contentsOf: templateDirectory.appendingPathComponent(lockfileName)),
           (try? lockfile.write(to: siteLockfile, options: .atomic)) != nil {
            try? FileManager.default.removeItem(at: copy)
            return
        }
        if let lockfile = try? Data(contentsOf: siteLockfile) { try? lockfile.write(to: copy, options: .atomic) }
        try? FileManager.default.removeItem(at: siteLockfile)
    }
}
