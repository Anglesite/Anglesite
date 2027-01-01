import Foundation

/// Owner-facing names for the app-owned files the site-open migration touches — framed around
/// what the file *does for the site*, never its path (CLAUDE.md "The app advises; it does not
/// delegate the decision"; owner decision D1). A handful of files carry a consequence worth
/// naming; everything else rolls up into a generic group so the owner never reads ~40 raw paths.
public enum AppOwnedFileDescription {
    /// The plain-language name for one app-owned relative path, or `nil` when it belongs to the
    /// generic "site framework" group.
    public static func name(for relativePath: String) -> String? {
        switch relativePath {
        case "scripts/pre-deploy-check.ts": return "Security check"
        case "scripts/edge-artifacts.ts": return "AI-crawler and content-licensing signals"
        case "scripts/csp.ts": return "Content security policy"
        case "scripts/well-known.ts": return "Well-known site files"
        case "scripts/redirects.ts": return "Redirects"
        case EnvSchemaFile.path: return "List of the secrets this site can use"
        // An EmDash site's overlay routes (#2177): what its readers see of each article.
        case "src/pages/articles/[slug].astro", "src/pages/articles/index.astro": return "Article pages"
        case "src/pages/tags/index.astro", "src/pages/tags/[tag]/index.astro": return "Tag pages"
        case "src/lib/syndication-plugin.ts": return "Sharing new articles with followers"
        case "astro.config.ts", "tsconfig.json": return "Site build settings"
        case ProfileLinksLayoutMigration.layoutPath, "src/layouts/BlogPost.astro", "src/layouts/Hentry.astro",
             "src/layouts/Hreview.astro": return "Page layout"
        case EntrySettingsMigration.configPath: return "Settings for your entries"
        case PopUpPartsRepair.Part.consentBanner.componentPath, PopUpPartsRepair.Part.consentBanner.scriptPath:
            return "Cookie banner"
        case PopUpPartsRepair.Part.installPrompt.componentPath, PopUpPartsRepair.Part.installPrompt.scriptPath:
            return "Install prompt"
        default:
            if relativePath.hasPrefix("worker/") { return "Server code" }
            // Their motion stops by itself now (#2753).
            return relativePath.hasPrefix(EffectComponentsRefresh.directory + "/") ? "Moving effects" : nil
        }
    }

    /// The owner-facing line for a set of paths: named files first (sorted), then one rolled-up
    /// count for the rest — e.g. `["Security check", "Redirects", "3 site framework files"]`.
    public static func summary(for relativePaths: [String]) -> [String] {
        // Several files can share a name ("Article pages"); each name is listed once.
        let named = Set(relativePaths.compactMap(name(for:))).sorted()
        let unnamed = relativePaths.filter { name(for: $0) == nil }.count
        var lines = named
        if unnamed > 0 {
            lines.append(unnamed == 1 ? "1 site framework file" : "\(unnamed) site framework files")
        }
        return lines
    }
}

/// The non-blocking notice shown after a site opens and the app has applied the updates it
/// maintains (#1962) — replacing the two blocking sheets ("Site Scripts Customized",
/// "Dependency Updates Available") that used to ask the owner to adjudicate scripts and semver.
/// The primary line is phrased about the site; the technical detail (which files, which
/// packages) sits behind a Details disclosure for the curious. Built here, in `AnglesiteCore`,
/// so the wording is unit-tested off the hosted app target.
public struct SiteOpenUpdateNotice: Sendable, Equatable {
    /// The one sentence the banner shows.
    public let message: String
    /// The Details disclosure's lines, in display order.
    public let details: [String]
    /// The sentence to show in place of ``message`` while visitors still get the site's older
    /// server code (#2642). `nil` when the update didn't change that code.
    public let publishMessage: String?

    /// Memberwise, for tests and previews.
    public init(message: String, details: [String], publishMessage: String? = nil) {
        self.message = message
        self.details = details
        self.publishMessage = publishMessage
    }

    /// Whether to ask the owner to publish: the site is online, and with the server code from
    /// before this update.
    ///
    /// - Parameters:
    ///   - lastPublished: When the site was last published, if that is known.
    ///   - hasPublishedBefore: Whether it was published at all; a site published by an older app
    ///     has no date.
    ///   - updatedAt: When the update that this notice is about was made.
    public func asksToPublish(lastPublished: Date?, hasPublishedBefore: Bool, updatedAt: Date) -> Bool {
        publishMessage != nil && (lastPublished.map { $0 < updatedAt } ?? hasPublishedBefore)
    }

    /// Builds the notice for one site open, or `nil` when there is nothing to tell the owner
    /// (nothing written, and no dependency update applied or held back).
    ///
    /// - Parameters:
    ///   - migration: What `ExistingSiteMigration.run` wrote. In its `dependencyOffers`, the
    ///     updates, additions and overrides landed; what was held back is reported as such (#1440, #2776).
    ///   - runsServerCode: Whether the site has server code online (`CloudflareConfigFile.runsWorker`).
    ///     Without it, a publish brings visitors nothing from an update of that code.
    public static func build(
        migration: ExistingSiteMigration.Report, runsServerCode: Bool = false
    ) -> SiteOpenUpdateNotice? {
        let dependencyOffers = migration.dependencyOffers
        var details: [String] = []

        if !migration.restoredPaths.isEmpty {
            details.append("Restored, because this copy had been changed: "
                + AppOwnedFileDescription.summary(for: migration.restoredPaths).joined(separator: ", ") + ".")
        }
        if !migration.refreshedPaths.isEmpty {
            details.append("Updated: "
                + AppOwnedFileDescription.summary(for: migration.refreshedPaths).joined(separator: ", ") + ".")
        }
        if !migration.removedPaths.isEmpty {
            details.append("Removed, because Anglesite no longer uses them: "
                + AppOwnedFileDescription.summary(for: migration.removedPaths).joined(separator: ", ") + ".")
        }
        if !migration.releasedPaths.isEmpty {
            details.append("Kept as yours, because you had changed them and Anglesite no longer uses them: "
                + AppOwnedFileDescription.summary(for: migration.releasedPaths).joined(separator: ", ") + ".")
        }
        if !migration.failedPaths.isEmpty {
            let count = migration.failedPaths.count
            details.append(count == 1
                ? "1 file couldn't be updated and will be retried the next time this site opens."
                : "\(count) files couldn't be updated and will be retried the next time this site opens.")
        }

        // With no names, the app's own template couldn't be read: nothing about this site.
        let workerBlocker = migration.workerBlocker == .packages([]) ? nil : migration.workerBlocker
        if let workerBlocker {
            let kept = "Kept this site's server code as it is, because "
            switch workerBlocker {
            case .packages(let names):
                details.append(kept + "this site doesn't have the version that Anglesite needs of: \(names.joined(separator: ", ")).")
            case .typeScriptSettings, .buildScript:
                details.append(kept + "its build settings are its own.")
            }
        }

        let dependenciesApplied = (dependencyOffers?.updates.count ?? 0) + (dependencyOffers?.additions.count ?? 0)
            + (dependencyOffers?.overrides.count ?? 0) + (dependencyOffers?.retired.count ?? 0)
        if let offers = dependencyOffers {
            // An override often comes with the package it is for; name that package once.
            let updatedNames = Set(
                offers.updates.map(\.name) + offers.additions.map(\.name) + offers.overrides.map(\.packageName)
            ).sorted()
            if !updatedNames.isEmpty {
                details.append("Updated the site's building blocks: " + updatedNames.joined(separator: ", ") + ".")
            }
            if !offers.retired.isEmpty {
                details.append("Removed building blocks that Anglesite no longer uses: "
                    + offers.retired.joined(separator: ", ") + ".")
            }
            for held in offers.heldUpdates {
                details.append(DependencySyncCopy.heldCopy(for: held))
            }
            for held in offers.heldAdditions {
                details.append(DependencySyncCopy.heldCopy(for: held))
            }
        }

        // A silent security.txt backfill/adopt (or a `.gitignore`/`.site-config` touch that
        // rides along with it) only ever lands in `otherTouchedPaths` — never `refreshedPaths` or
        // `restoredPaths` — so without this it can be the *only* thing a pass did and still leave
        // `details` empty (#1975 review): the banner would say something was updated with nothing
        // to show behind Details. `securityTxtPreserved` already covers the one case that's
        // named specifically (the owner's file was left alone); everything else in
        // `otherTouchedPaths` rolls up generically, same as any other app-owned file.
        if !migration.otherTouchedPaths.isEmpty && !migration.securityTxtPreserved {
            details.append("Updated: "
                + AppOwnedFileDescription.summary(for: migration.otherTouchedPaths).joined(separator: ", ") + ".")
        }
        if migration.securityTxtPreserved {
            details.append("Your hand-written security contact file was left as yours to maintain.")
        }
        if migration.typographyTurnedOn {
            details.append("Quotes, dashes and other punctuation in your pages now follow each page's language.")
        }
        if migration.profileLinksAdded {
            details.append("Your home page now links to the profiles in your Fediverse profile. Publish your site to bring this online.")
        }
        for part in migration.popUpsThatClose {
            let closes = switch part {
            case .consentBanner: "Your cookie banner now closes when a visitor answers it."
            case .installPrompt: "Your install prompt now closes when a visitor answers it."
            }
            details.append(closes
                + (migration.popUpsWithOwnersChanges.contains(part) ? " Your own changes to it are still there." : "")
                + " Publish your site to bring this online.")
        }
        if !migration.committed {
            details.append("The changes are on disk but couldn't be recorded in the site's history yet — Anglesite will retry the next time this site opens.")
        }

        let wroteSomething = !migration.isEmpty || dependenciesApplied > 0
        // A released file (#2179) is kept as it is, like a held-back bump: worth a notice even
        // when nothing was written.
        let heldOnly = !wroteSomething
            && (!(dependencyOffers?.heldUpdates.isEmpty ?? true) || !(dependencyOffers?.heldAdditions.isEmpty ?? true)
                || !migration.releasedPaths.isEmpty
                || workerBlocker != nil)
        guard wroteSomething || heldOnly || !migration.failedPaths.isEmpty else { return nil }

        let message: String
        if wroteSomething {
            message = dependenciesApplied > 0
                ? "Anglesite updated the parts of this site it maintains. Your site will rebuild."
                : "Anglesite updated the parts of this site it maintains."
        } else if !migration.failedPaths.isEmpty {
            // #1975 review: check this before `heldOnly` — a real write failure with nothing
            // successfully written must never be reported as the more benign "kept as it is"
            // just because a held-back dependency bump also happened to be present.
            message = "Anglesite couldn't update part of this site; it will try again next time."
        } else if heldOnly {
            message = "Anglesite kept part of this site as it is — see Details."
        } else {
            message = "Anglesite couldn't update part of this site; it will try again next time."
        }
        return SiteOpenUpdateNotice(
            message: message, details: details,
            // A publish builds only committed work (#2255), so it can't bring the rest online yet.
            publishMessage: runsServerCode && migration.committed && changesServerCode(migration)
                ? "Anglesite updated this site's server code. Publish the site to put it online." : nil)
    }

    /// Whether the pass changed what the site's Worker runs: its code in `worker/`, less the tests
    /// and type declarations there, an EmDash site's own entry and middleware, or one of the
    /// packages that it is made of. Not the pages that an EmDash site's Worker renders.
    private static func changesServerCode(_ migration: ExistingSiteMigration.Report) -> Bool {
        let files = migration.refreshedPaths + migration.restoredPaths + migration.removedPaths
        return files.contains { path in
            path == "src/worker.ts" || path == "src/middleware.ts"
                || path.hasPrefix("worker/") && path.hasSuffix(".ts")
                && !path.hasSuffix(".test.ts") && !path.hasSuffix(".d.ts")
        }
            || migration.dependencyOffers?.updates.contains { $0.name.hasPrefix("@dwk/") } == true
    }
}
