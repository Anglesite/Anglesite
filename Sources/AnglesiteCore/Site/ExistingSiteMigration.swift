import Foundation

/// Runs every existing-site migration step — the packages the template moved on
/// (``DependencySync``, #2642), app-owned script-file sync (`scripts/`, `src/lib/`),
/// `DeployStateRelocation` (#1960: deploy markers from `Source/` to `Config/`),
/// `EnvSchemaMigration` (#2374: the names-only list of the site's secrets),
/// `EmDashBuildMigration` (#2081: an EmDash site's build scripts and `.gitignore` for adapter 15),
/// `MarkdownTypographyMigration` (#2605: a Markdown site's Astro config runs the typography plugin),
/// `EntrySettingsMigration` (#2741, #2766: every entry of a Markdown site can set its typography and language, and be a draft),
/// `ProfileLinksLayoutMigration` (#2695: the home page links to the owner's profiles),
/// `StandardSiteLayoutMigration` (#2819: each page names the right Standard.site record),
/// `EffectComponentsRefresh` (#2753: the site's unchanged copies of the effects get the template's repairs),
/// `PopUpPartsRepair` (#2994: the cookie banner and the install prompt close),
/// and `SecurityTxtMigrationChecker`/`Applier`. It runs when a site's window opens
/// (`SiteWindowModel.loadAndStart()`). One set of decisions (#1962, owner decision D1, 2026-09-08):
///
/// - Every app-owned file the app knows the right answer for is applied without asking — a
///   missing file is created, a stale-but-untouched one refreshed, and one whose site copy had
///   been changed is **restored** to the app's copy (#1053: "the app advises; it does not
///   delegate the decision"). There is no keep-mine (D5) — these files are the app's build and
///   security machinery, not the owner's content. What changed is reported back in ``Report`` so
///   the caller can tell the owner in consequences ("Anglesite updated the parts of this site it
///   maintains"), never through a blocking sheet.
/// - `security.txt` is the one genuinely ambiguous item (a hand-authored file the app can't
///   positively classify) and the one decision still put to the owner: `securityTxtDecision` is
///   how the window asks (a sheet).
///
/// Best-effort throughout — a failure at any step is logged and does not stop the rest, since
/// this runs ahead of a preview boot or a deploy that should still proceed whenever possible.
public enum ExistingSiteMigration {
    /// The commit message every migration commit uses.
    public static let commitMessage = "chore: migrate existing site to current template baseline"

    /// What one pass changed, for the caller's owner-facing notice and runtime refresh.
    public struct Report: Sendable, Equatable {
        /// App-owned files created or refreshed silently (`TemplateScriptsSyncAction`).
        public var refreshedPaths: [String] = []
        /// App-owned files whose site copy had been changed and were restored to the app's copy.
        public var restoredPaths: [String] = []
        /// App-owned files the app couldn't write — left as they were, retried on the next pass.
        public var failedPaths: [String] = []
        /// App-owned files a later template dropped, removed because the site copy was still the
        /// app's (#2179).
        public var removedPaths: [String] = []
        /// Files a later template dropped whose site copy had been changed: left in place as the
        /// owner's, and no longer kept by the app (#2179). Nothing was written for them.
        public var releasedPaths: [String] = []
        /// The package updates, additions and overrides now in the site's `package.json`, and the
        /// updates held back this time (#1440). `nil` when there were none.
        public var dependencyOffers: DependencySyncOffers?
        /// The paths the package update changed: `package.json`, `package-lock.json` and
        /// `.site-config`. Apart from `otherTouchedPaths`, because the owner is told about them by
        /// package name.
        public var packagePaths: [String] = []
        /// Why this pass kept the site's own Worker code and its packages (#2642). `nil` when it didn't,
        /// and when an earlier pass gave the same reason.
        public var workerBlocker: StaticSiteWorker.Blocker?
        /// Non-script paths this pass touched (`.site-config`, `.gitignore`, `.env.schema`,
        /// `public/.well-known/security.txt`).
        public var otherTouchedPaths: [String] = []
        /// `true` when this pass turned on automatic typography in a Markdown site's
        /// `astro.config.ts` (#2605, `MarkdownTypographyMigration`). The path is in
        /// `otherTouchedPaths` too.
        public var typographyTurnedOn = false
        /// `true` when this pass made the home page link to the owner's profiles (#2695,
        /// `ProfileLinksLayoutMigration`). The layout's path is in `otherTouchedPaths` too.
        public var profileLinksAdded = false
        /// The cookie banner or the install prompt, when this pass made it close (`PopUpPartsRepair`).
        /// The paths are in `otherTouchedPaths` too.
        public var popUpsThatClose: [PopUpPartsRepair.Part] = []
        /// Those of `popUpsThatClose` that keep changes of the owner's.
        public var popUpsWithOwnersChanges: [PopUpPartsRepair.Part] = []
        /// `true` when the owner was asked about `security.txt` (or the headless default answered
        /// for them) and chose/was defaulted to Preserve — the one item left as theirs.
        public var securityTxtPreserved = false
        /// `false` only when something was written and the git commit for it failed (a durable
        /// retry record is left in `Config/`, see `ExistingSiteMigrationCommitter`).
        public var committed = true

        /// Creates an empty report.
        public init() {}

        /// Every path written this pass — what the committer staged.
        public var touchedPaths: [String] {
            packagePaths + refreshedPaths + restoredPaths + removedPaths + otherTouchedPaths
        }
        /// `true` when nothing at all was written.
        public var isEmpty: Bool { touchedPaths.isEmpty }
    }

    /// Runs the migration. `templateDirectory` is `nil` when the app's template can't be resolved
    /// (matches the existing `TemplateRuntime` guards); package and script-file migration, and the
    /// `.env.schema` and an EmDash site's npm script change that depend on it, are skipped in that
    /// case, but `security.txt`/`.gitignore` migration still runs since it needs no template.
    /// `runningAppVersion` is what a package update stamps into `.site-config`.
    /// `securityTxtDecision` is only invoked for `SecurityTxtMigrationPlan.needsDecision`.
    public static func run(
        sourceDirectory: URL,
        configDirectory: URL,
        templateDirectory: URL?,
        runningAppVersion: String? = AppVersion.current(),
        securityTxtDecision: @Sendable () async -> SecurityTxtMigrationApplier.Decision,
        source: String,
        logCenter: LogCenter = .shared,
        gitCommitBatch: (@Sendable (URL, [String], String) async -> String?)? = nil
    ) async -> Report {
        // #1990: an async closure parameter must not default to a function reference — Swift 6.3.3
        // (Xcode 26.6) re-emits the synthesized default-argument closure in every client
        // module with a different context size and the linker mixes the copies, so the task
        // allocator aborts. Optional parameter, resolved here, is the safe shape.
        let gitCommitBatch = gitCommitBatch ?? InboxSubmissionCommitter.processGitCommitBatch
        // #745: retry a commit an interrupted prior migration didn't finish, before looking for
        // any new work — otherwise a stale pending commit could sit alongside a fresh one.
        await ExistingSiteMigrationCommitter.retryPendingCommit(
            sourceDirectory: sourceDirectory, configDirectory: configDirectory, message: commitMessage,
            gitCommitBatch: gitCommitBatch
        )

        var report = Report()

        // On a site that several people edit, a teammate can have a newer app. Its files and packages
        // are right, and this app's older ones would go back to everybody with the next publish.
        if SharedSiteUpdater.isKeptByNewerApp(
            sourceDirectory: sourceDirectory, configDirectory: configDirectory, appVersion: runningAppVersion) {
            await logCenter.append(
                source: source, level: .info,
                text: "Existing-site migration left the site as it is, because a teammate's newer version of Anglesite maintains it.")
            return report
        }

        // #1960: app-owned deploy state (the `CF_WORKER_*`/`CF_SOURCE_BUCKET` markers)
        // leaves `Source/` for `Config/`. Never a decision — the app knows where its own
        // state belongs — so it runs identically here and in the windowed path.
        report.otherTouchedPaths += DeployStateRelocation.apply(sourceDirectory: sourceDirectory, configDirectory: configDirectory)

        if let templateDirectory {
            // #2642: first, because the sync below brings the Worker code only to a site that has
            // its packages, and into the same commit. A publish builds only committed work (#2255).
            await updatePackages(
                in: &report, sourceDirectory: sourceDirectory, configDirectory: configDirectory,
                templateDirectory: templateDirectory, runningAppVersion: runningAppVersion,
                source: source, logCenter: logCenter)

            let plan = TemplateScriptsSyncChecker.check(
                sourceDirectory: sourceDirectory, configDirectory: configDirectory, templateDirectory: templateDirectory
            )
            // Applied one action at a time, not as a single batch: `applyQueued` throws on the
            // first file it can't process but leaves every earlier write (and its baseline entry)
            // intact — batching the call would silently drop those already-landed files from the
            // report, so they'd never reach the committer or its pending-commit retry record.
            for action in plan.toApply {
                do {
                    try TemplateScriptsSyncApplier.applyQueued(
                        [action], sourceDirectory: sourceDirectory, configDirectory: configDirectory,
                        templateDirectory: templateDirectory
                    )
                    report.refreshedPaths.append(action.relativePath)
                } catch {
                    report.failedPaths.append(action.relativePath)
                    await logCenter.append(
                        source: source, level: .warn,
                        text: "Existing-site migration couldn't refresh \(action.relativePath) (\(error)) — it will be retried on the next open."
                    )
                }
            }
            // A divergence is an app-owned file whose site copy had been changed. Restored, not
            // kept: the pre-#1962 "keep my version" path is gone (D1/D5), and leaving a changed
            // copy of e.g. the pre-deploy gate in place is exactly what #1958's deploy-time
            // verification exists to refuse.
            let unsaved = await ExistingSiteMigrationCommitter.saveOwnText(
                of: plan.divergences.map(\.relativePath), sourceDirectory: sourceDirectory, gitCommitBatch: gitCommitBatch)
            for divergence in plan.divergences {
                // Replacing it now would lose the owner's text for good.
                if unsaved.contains(divergence.relativePath) {
                    report.failedPaths.append(divergence.relativePath)
                    // The check recorded this text as the baseline, so the next pass would take
                    // the file for the app's own and replace it without a word.
                    var baseline = TemplateScriptsBaseline.load(from: configDirectory)
                    baseline.files[divergence.relativePath] = nil
                    try? baseline.save(to: configDirectory)
                    await logCenter.append(
                        source: source, level: .warn,
                        text: "Existing-site migration left \(divergence.relativePath) as it is, because its text couldn't be saved in the site's history first — it will be retried on the next open."
                    )
                    continue
                }
                do {
                    try TemplateScriptsSyncApplier.restore(
                        divergence, sourceDirectory: sourceDirectory, configDirectory: configDirectory,
                        templateDirectory: templateDirectory
                    )
                    report.restoredPaths.append(divergence.relativePath)
                } catch {
                    report.failedPaths.append(divergence.relativePath)
                    await logCenter.append(
                        source: source, level: .warn,
                        text: "Existing-site migration couldn't restore \(divergence.relativePath) (\(error)) — it will be retried on the next open."
                    )
                }
            }
            // #2179: a file the template no longer ships. Removed only when the site copy is still
            // the app's; one the owner changed stays theirs (`releasedCustomized`).
            for relativePath in plan.toRemove {
                do {
                    try TemplateScriptsSyncApplier.remove(
                        relativePath: relativePath, sourceDirectory: sourceDirectory, configDirectory: configDirectory)
                    report.removedPaths.append(relativePath)
                } catch {
                    report.failedPaths.append(relativePath)
                    await logCenter.append(
                        source: source, level: .warn,
                        text: "Existing-site migration couldn't remove \(relativePath), which the template no longer includes (\(error)) — it will be retried on the next open."
                    )
                }
            }
            report.releasedPaths = plan.releasedCustomized
            if !plan.releasedCustomized.isEmpty {
                await logCenter.append(
                    source: source, level: .info,
                    text: "Existing-site migration left \(plan.releasedCustomized.joined(separator: ", ")) in place: the template no longer includes it, and this copy had been changed, so it is the site's own now."
                )
            }
            // #2374: the names-only list of the site's secrets. After the sync above, which brings
            // the safety check that lets the file through. An owner's own list is never changed.
            let schemaPaths = EnvSchemaMigration.apply(
                sourceDirectory: sourceDirectory, configDirectory: configDirectory, templateDirectory: templateDirectory)
            let alreadyTouched = report.otherTouchedPaths
            report.otherTouchedPaths += schemaPaths.filter { !alreadyTouched.contains($0) }

            // The rule above needs to know whose files these are, also when no package changed.
            if let runningAppVersion, SharedSiteUpdater.isShared(configDirectory: configDirectory),
               !(report.refreshedPaths + report.restoredPaths + report.removedPaths).isEmpty,
               (try? SiteConfigFile.update(in: sourceDirectory, {
                   $0 = SiteConfigFile.upsert([("ANGLESITE_VERSION", runningAppVersion)], into: $0)
               })) == true, !report.touchedPaths.contains(".site-config") {
                report.otherTouchedPaths.append(".site-config")
            }
        }

        // #2081: an EmDash site's build scripts and `.gitignore` move to the files Cloudflare's
        // adapter 15 writes, before dependency sync's adapter 15 reaches its next build. The new
        // scripts work on adapter 14 too, so this doesn't wait for the bump. It runs after the
        // template sync above, because the new scripts run the template's current
        // `scripts/build-output.ts` and `scripts/validate-html.ts`, which arrive through that
        // sync. The scripts change waits until the site's copies of both match the template's
        // (``EmDashBuildMigration/scriptsInPlace(sourceDirectory:templateDirectory:)``): no
        // template, or a file that failed to sync, leaves the old scripts, which still build on
        // adapter 14, and the change is tried again on the next open. The `.gitignore` change
        // needs neither file, so it always runs.
        if SiteEditingSurfaces.forSourceDirectory(sourceDirectory).serverRenderedDeploy {
            report.otherTouchedPaths += EmDashBuildMigration.apply(
                sourceDirectory: sourceDirectory,
                changingScripts: EmDashBuildMigration.scriptsInPlace(
                    sourceDirectory: sourceDirectory, templateDirectory: templateDirectory))
        }

        // #2605: a static Markdown site made before #2557 still runs Astro's English-only
        // SmartyPants. Its Astro config is its own file, so only the template's own lines are
        // changed, and only once the site's package.json declares polytypo and remark-polytypo
        // and the template sync above has brought the scripts the plugin loads, which build
        // without the packages (`MarkdownTypographyMigration`); until then nothing is written
        // and this is tried again on the next open.
        if SiteEditingSurfaces.forSourceDirectory(sourceDirectory).staticDeploy {
            switch MarkdownTypographyMigration.apply(sourceDirectory: sourceDirectory, templateDirectory: templateDirectory) {
            case .turnedOn:
                report.otherTouchedPaths.append(MarkdownTypographyMigration.configPath)
                report.typographyTurnedOn = true
            case .leftAsWritten:
                await logCenter.append(
                    source: source, level: .info,
                    text: "Existing-site migration left astro.config.ts as it is: it isn't the template's older file, so Markdown pages keep Astro's English-only SmartyPants. To typeset them by each page's language, import remarkTypography from ./scripts/remark-typography.ts and use unified({ smartypants: false, remarkPlugins: [remarkTypography, …] }), with remarkTypography first."
                )
            case .writeFailed:
                report.failedPaths.append(MarkdownTypographyMigration.configPath)
                await logCenter.append(
                    source: source, level: .warn,
                    text: "Existing-site migration couldn't turn on typography in astro.config.ts — it will be retried on the next open."
                )
            case .alreadyDecided, .waiting, .noConfig:
                break
            }
            // #2741, #2766: not only after the step above. An owner can set the typography or the
            // language of any entry, and the key stops the build of a site whose collections don't
            // know it.
            do {
                let outcome = try EntrySettingsMigration.apply(sourceDirectory: sourceDirectory)
                if outcome.changed {
                    report.otherTouchedPaths.append(EntrySettingsMigration.configPath)
                }
                if !outcome.without.isEmpty {
                    await logCenter.append(
                        source: source, level: .info,
                        text: "Existing-site migration left these collections in \(EntrySettingsMigration.configPath) as they are, because they aren't written as the template's: \(outcome.without.joined(separator: ", ")). Without these fields, a `lang`, `typography` or `draft` key in one of their entries can stop the site's build. To use it there, add the field to the collection."
                    )
                }
            } catch {
                report.failedPaths.append(EntrySettingsMigration.configPath)
                await logCenter.append(
                    source: source, level: .warn,
                    text: "Existing-site migration couldn't add the entry settings to \(EntrySettingsMigration.configPath) (\(error)) — it will be retried on the next open."
                )
            }
        }

        // #2695: after the template sync above, which brings the scripts that the new line loads.
        do {
            if try ProfileLinksLayoutMigration.apply(
                sourceDirectory: sourceDirectory, configDirectory: configDirectory, templateDirectory: templateDirectory) {
                report.otherTouchedPaths.append(ProfileLinksLayoutMigration.layoutPath)
                report.profileLinksAdded = true
            }
        } catch {
            report.failedPaths.append(ProfileLinksLayoutMigration.layoutPath)
            await logCenter.append(
                source: source, level: .warn,
                text: "Existing-site migration couldn't add the profile links to \(ProfileLinksLayoutMigration.layoutPath) (\(error)) — it will be retried on the next open."
            )
        }

        // #2819: after the template sync too, which brings the script that the changed line calls.
        if SiteEditingSurfaces.forSourceDirectory(sourceDirectory).staticDeploy {
            let layouts = StandardSiteLayoutMigration.apply(
                sourceDirectory: sourceDirectory, templateDirectory: templateDirectory)
            let alreadyTouched = report.otherTouchedPaths
            report.otherTouchedPaths += layouts.changed.filter { !alreadyTouched.contains($0) }
            report.failedPaths += layouts.failed
            if !layouts.left.isEmpty {
                await logCenter.append(
                    source: source, level: .info,
                    text: "Existing-site migration left \(layouts.left.joined(separator: ", ")) as written, because it isn't laid out as the template's. The site.standard.document link of these pages names the wrong record until the layout gives BaseLayout the entry's date as documentDate."
                )
            }
            if !layouts.failed.isEmpty {
                await logCenter.append(
                    source: source, level: .warn,
                    text: "Existing-site migration couldn't add the entry's date to \(layouts.failed.joined(separator: ", ")) — it will be retried on the next open."
                )
            }
        }

        // #2753: after the template sync too, which brings the script that the new copies load.
        let effects = EffectComponentsRefresh.apply(sourceDirectory: sourceDirectory, templateDirectory: templateDirectory)
        report.otherTouchedPaths += effects.replaced
        report.failedPaths += effects.failed
        for path in effects.failed {
            await logCenter.append(
                source: source, level: .warn,
                text: "Existing-site migration couldn't update \(path) — it will be retried on the next open."
            )
        }

        // #2994: a part that its owner changed keeps the changes and gets only the rule that closes it.
        let popUps = PopUpPartsRepair.apply(sourceDirectory: sourceDirectory, templateDirectory: templateDirectory)
        report.otherTouchedPaths += popUps.changed
        report.popUpsThatClose = popUps.closes
        report.popUpsWithOwnersChanges = popUps.keptChanges
        report.failedPaths += popUps.failed
        if !popUps.left.isEmpty {
            await logCenter.append(
                source: source, level: .info,
                text: "Existing-site migration left \(popUps.left.joined(separator: ", ")) as written, because it isn't laid out as the template's. If it doesn't close, give it a style with `display: none` for `[hidden]`, and load its script from /scripts/."
            )
        }
        for path in popUps.failed {
            await logCenter.append(
                source: source, level: .warn,
                text: "Existing-site migration couldn't update \(path) — it will be retried on the next open."
            )
        }

        switch SecurityTxtMigrationChecker.check(sourceDirectory: sourceDirectory) {
        case .nothingToDo:
            break
        case .silentBackfillMode(let mode):
            report.otherTouchedPaths += SecurityTxtMigrationApplier.applyBackfill(mode: mode, sourceDirectory: sourceDirectory)
        case .silentAdopt:
            // The app already positively resolved this — marker-owned, or an unmarked file that
            // exactly matches the old generator's shape — so it applies the same way an
            // unmodified `scripts/` file silently refreshes, no decision needed.
            report.otherTouchedPaths += SecurityTxtMigrationApplier.applyDecision(.adopt, sourceDirectory: sourceDirectory)
        case .needsDecision:
            let decision = await securityTxtDecision()
            report.otherTouchedPaths += SecurityTxtMigrationApplier.applyDecision(decision, sourceDirectory: sourceDirectory)
            report.securityTxtPreserved = decision == .preserve
        }

        report.committed = await ExistingSiteMigrationCommitter.commit(
            touchedPaths: report.touchedPaths, sourceDirectory: sourceDirectory, configDirectory: configDirectory,
            message: commitMessage, gitCommitBatch: gitCommitBatch
        )
        if !report.committed {
            await logCenter.append(
                source: source, level: .warn,
                text: "Existing-site migration wrote files but couldn't commit them — they'll be retried on the next open."
            )
        }
        if !report.restoredPaths.isEmpty {
            await logCenter.append(
                source: source, level: .info,
                text: "Existing-site migration restored \(report.restoredPaths.count) app-owned file(s) that had been changed: \(report.restoredPaths.joined(separator: ", "))."
            )
        }
        if report.securityTxtPreserved {
            await logCenter.append(
                source: source, level: .info,
                text: "Existing-site migration left public/.well-known/security.txt as hand-authored (SECURITY_TXT_MODE=manual)."
            )
        }
        return report
    }

    /// What ``run(sourceDirectory:configDirectory:templateDirectory:runningAppVersion:securityTxtDecision:source:logCenter:gitCommitBatch:)``
    /// changes in a site's packages.
    struct PackagePlan {
        /// The updates, less the Worker's own when there is a `blocker`.
        var offers: DependencySyncOffers
        /// The directory whose `package.json` the updates come from.
        let template: URL
        /// Whether the site has a Worker that these packages must agree with (``StaticSiteWorker``).
        let hasStaticWorker: Bool
        /// Whether it is an EmDash site, whose `tsconfig.json` the file sync brings.
        let isEmDash: Bool
        /// Why the site keeps its Worker code, and the packages that go with it.
        var blocker: StaticSiteWorker.Blocker?
    }

    /// The ``PackagePlan`` for a site. An import asks about the same updates first
    /// (``PackageTransfer/majorUpdatesAtFirstOpen(of:templateDirectory:)``), so both must get
    /// them here. `nil` for a site of a kind this app doesn't know.
    static func packagePlan(sourceDirectory: URL, configDirectory: URL, templateDirectory: URL) -> PackagePlan? {
        // A site whose kind can't be read may be an EmDash one, which follows other packages.
        let kind = SiteEditingSurfaces.forSourceDirectory(sourceDirectory).kind
        if case .unrecognized = kind { return nil }
        let packageTemplate = EmDashScaffold.packageTemplateDirectory(templateURL: templateDirectory, kind: kind)
        var plan = PackagePlan(
            offers: DependencySyncChecker.check(
                sourceDirectory: sourceDirectory, configDirectory: configDirectory, templateDirectory: packageTemplate),
            template: packageTemplate,
            hasStaticWorker: kind != .emdash && StaticSiteWorker.hasWorker(sourceDirectory: sourceDirectory),
            isEmDash: kind == .emdash)
        // #2642: Worker code from before December 2026 doesn't build with today's packages, and
        // today's code doesn't build with the older ones. So they change together or not at all.
        if plan.hasStaticWorker,
           let blocker = StaticSiteWorker.blocker(
               sourceDirectory: sourceDirectory, templateRoot: templateDirectory, applying: plan.offers) {
            plan.blocker = blocker
            // Checked again: what fits beside the template's packages may not fit beside the older ones.
            plan.offers = DependencySyncChecker.check(
                sourceDirectory: sourceDirectory, configDirectory: configDirectory,
                templateDirectory: packageTemplate, keepsOlderWorker: true)
        }
        return plan
    }

    /// Brings the site's `package.json` up to the template's and records the result in `report`.
    /// A static site with a Worker is also made ready for the template's Worker code, which the
    /// file sync that follows then brings. A file that can't be written stays as it was; the next
    /// pass finds the same updates.
    private static func updatePackages(
        in report: inout Report,
        sourceDirectory: URL,
        configDirectory: URL,
        templateDirectory: URL,
        runningAppVersion: String?,
        source: String,
        logCenter: LogCenter
    ) async {
        guard let plan = packagePlan(
            sourceDirectory: sourceDirectory, configDirectory: configDirectory, templateDirectory: templateDirectory)
        else { return }
        var baseline = TemplateScriptsBaseline.load(from: configDirectory)
        let keptReason = plan.blocker.map { "\($0)" }
        if baseline.keptWorkerReason != keptReason {
            report.workerBlocker = plan.blocker
            baseline.keptWorkerReason = keptReason
            try? baseline.save(to: configDirectory)
            if let keptReason {
                await logCenter.append(
                    source: source, level: .info,
                    text: "Existing-site migration kept the site's worker/ and its packages as they are: \(keptReason).")
            }
        }
        do {
            if plan.hasStaticWorker, plan.blocker == nil {
                try StaticSiteWorker.prepare(sourceDirectory: sourceDirectory, changed: &report.otherTouchedPaths)
            } else if plan.isEmDash, StaticSiteWorker.hasWorker(sourceDirectory: templateDirectory) {
                try StaticSiteWorker.addDataFiles(sourceDirectory: sourceDirectory, changed: &report.otherTouchedPaths)
            }
            if plan.offers.isEmpty { return }
            try RetiredPackages.renameInSettings(
                plan.offers.retired, sourceDirectory: sourceDirectory,
                ownsTypeScriptSettings: !plan.isEmDash, changed: &report.otherTouchedPaths)
            let applied = try DependencySyncApplier.apply(
                plan.offers, sourceDirectory: sourceDirectory, configDirectory: configDirectory,
                templateDirectory: plan.template, runningAppVersion: runningAppVersion)
            report.dependencyOffers = applied.offers.isEmpty ? nil : applied.offers
            report.packagePaths = applied.changedPaths
        } catch {
            report.failedPaths.append("package.json")
            await logCenter.append(
                source: source, level: .warn,
                text: "Existing-site migration couldn't update the site's packages (\(error)) — it will be retried on the next open.")
        }
    }
}
