import Foundation
import AnglesiteSiteModel

/// Runs the deterministic new-site pipeline and emits progress. No Claude. Every subprocess
/// goes through the injected `CommandRunner` (production: `ProcessSupervisor.shared.run`).
public actor SiteScaffolder {

    /// Progress events from the pipeline, in emission order. The milestone cases mark a step
    /// *starting* (the wizard's progress list checks them off as they arrive); `warning` reports
    /// a non-fatal problem within a step without stopping the pipeline, while `failed` is
    /// terminal — the stream finishes after it, as it does after `done`.
    public enum ScaffoldStep: Sendable, Equatable {
        /// Milestone steps: package skeleton, template copy, theme, homepage/content writes,
        /// dependency install (delegated to the runtime), and registry recording.
        case creatingFolder, copyingTemplate, applyingTheme, writingContent, installing, registering
        /// A step partially failed but the site is still viable (e.g. theme not applied, git init
        /// skipped); `step` names the milestone it happened within. `problem` is what the wizard
        /// words for the owner; `detail` is the technical text for Show Details (#2292).
        case warning(step: String, problem: ScaffoldProblem, detail: String)
        /// A fatal failure in `step`; nothing after it ran, and no site was registered.
        case failed(step: String, problem: ScaffoldProblem, detail: String)
        /// The pipeline finished and the package is registered; `siteID` is the recorded site's
        /// registry ID, ready to open.
        case done(siteID: String)
    }

    /// What went wrong in a ``ScaffoldStep/warning(step:problem:detail:)`` or
    /// ``ScaffoldStep/failed(step:problem:detail:)``, in terms of its effect on the owner's site
    /// (#2292). The wizards word each case; the step's `detail` keeps the raw error.
    public enum ScaffoldProblem: String, Sendable, Equatable, CaseIterable {
        // Warnings: the site was still created.
        /// The dependency baseline wasn't saved, so dependency sync is off for this site.
        case updateTrackingOff
        /// `git init` failed.
        case historyNotStarted
        /// The initial commit failed, so a container runtime can't check the site out.
        case firstSaveSkipped
        /// `THIRD-PARTY-NOTICES.md` wasn't written.
        case creditsNotWritten
        /// The theme pack or palette wasn't applied.
        case themeNotApplied
        /// The catalog had no themes.
        case noThemes
        /// The homepage headline/blurb wasn't written.
        case homepageNotWritten
        /// The first pages for the owner's kind of site weren't written, so the site is a blank one.
        case starterNotAdded
        /// The logo wasn't installed.
        case logoNotAdded
        /// `Config/cloudflare.config.ts` wasn't written.
        case publishSettingsNotWritten
        /// `.site-config` wasn't written.
        case siteSettingsNotWritten
        /// The hero image wasn't installed.
        case heroImageNotAdded
        // Failures: nothing was registered.
        /// The package skeleton couldn't be created.
        case couldNotCreateFile
        /// The template couldn't be copied in.
        case couldNotCopyTemplate
        /// The EmDash overlay or starter-content removal failed (the package is removed).
        case couldNotSetUpEmDash
        /// The owner's existing EmDash install couldn't be connected (the package is removed).
        case couldNotConnectEmDash
        /// The package exists but couldn't be added to the recents registry.
        case couldNotAddToList
    }

    /// Run a command, return its result. cwd may be nil.
    public typealias CommandRunner = @Sendable (_ executable: URL, _ args: [String], _ cwd: URL?) async throws -> ProcessSupervisor.RunResult
    /// Register a freshly-scaffolded package and return the Site (production: SiteStore.shared.record).
    public typealias Register = @Sendable (_ package: AnglesitePackage) async throws -> SiteStore.Site
    /// Loads one attribution source's catalog (production: `AttributionCatalog.load`). Injectable
    /// so tests don't depend on `Bundle.main` having real `Resources/Attributions/*.json`.
    public typealias AttributionsLoader = @Sendable (_ source: AttributionSource) throws -> [OSSAttribution]
    /// Initialize a git repo in the source dir (production: `git init` via ProcessSupervisor).
    public typealias GitInit = @Sendable (_ sourceDirectory: URL) async throws -> Void
    /// Land the initial commit once template/theme/content are all written (production:
    /// `RepoBootstrap.commitAll` — local init+commit only, no GitHub).
    public typealias GitCommit = @Sendable (_ sourceDirectory: URL) async throws -> Void

    private let sitesRoot: URL
    private let templateURL: URL
    private let catalog: ThemeCatalog
    private let run: CommandRunner
    private let gitInit: GitInit
    private let gitCommit: GitCommit
    private let register: Register
    private let attributionsLoader: AttributionsLoader
    private let fileManager: FileManager
    private let appVersion: @Sendable () -> String?
    private let hostLanguage: @Sendable () -> String

    /// `catalog` (not a fixed theme) so the owner's Look-step choice resolves at pipeline time
    /// from `draft.themeID`. `appVersion` defaults to `AppVersion.current()` (i.e. `Bundle.main`);
    /// tests inject a fixed string since `Bundle.main` inside `swift test` is the test runner and
    /// has no `CFBundleShortVersionString`. `hostLanguage` defaults to
    /// `SiteLanguageAsset.hostLanguageTag()` (i.e. `Locale.current`); tests inject a fixed tag
    /// since the host locale running `swift test` varies by machine (#956).
    public init(sitesRoot: URL, templateURL: URL, catalog: ThemeCatalog,
                run: @escaping CommandRunner, gitInit: @escaping GitInit,
                gitCommit: @escaping GitCommit,
                register: @escaping Register,
                attributionsLoader: @escaping AttributionsLoader = { try AttributionCatalog.load($0) },
                fileManager: FileManager = .default,
                appVersion: @escaping @Sendable () -> String? = { AppVersion.current() },
                hostLanguage: @escaping @Sendable () -> String = { SiteLanguageAsset.hostLanguageTag() }) {
        self.sitesRoot = sitesRoot
        self.templateURL = templateURL
        self.catalog = catalog
        self.run = run
        self.gitInit = gitInit
        self.gitCommit = gitCommit
        self.register = register
        self.attributionsLoader = attributionsLoader
        self.fileManager = fileManager
        self.appVersion = appVersion
        self.hostLanguage = hostLanguage
    }

    /// Runs the whole pipeline for the wizard's finished draft, streaming ``ScaffoldStep``s as it
    /// goes. `nonisolated` and immediately returning: the stream is the only result channel —
    /// success is `.done`, failure `.failed`, and the stream finishes after either — so the
    /// wizard binds its progress UI to this without awaiting the actor.
    public nonisolated func scaffold(_ draft: NewSiteDraft) -> AsyncStream<ScaffoldStep> {
        AsyncStream<ScaffoldStep>(bufferingPolicy: .unbounded) { continuation in
            Task {
                await self.runPipeline(draft) { step in continuation.yield(step) }
                continuation.finish()
            }
        }
    }

    private func runPipeline(_ draft: NewSiteDraft, emit: @Sendable (ScaffoldStep) -> Void) async {
        let fileName = packageFileName(for: draft)
        let parentURL = draft.saveDirectory ?? sitesRoot
        let packageURL = parentURL.appendingPathComponent(fileName, isDirectory: true)

        // 1. Package skeleton (dir + Source/ + Config/ + Info.plist marker).
        emit(.creatingFolder)
        let package: AnglesitePackage
        do {
            (package, _) = try AnglesitePackage.createSkeleton(
                at: packageURL, displayName: draft.name, kind: draft.siteKind, fileManager: fileManager)
        } catch { return emit(.failed(step: "creatingFolder", problem: .couldNotCreateFile, detail: humanize(error))) }
        let siteDir = package.sourceURL   // everything below runs in Source/

        // 2. scaffold.sh (cwd = Source/)
        emit(.copyingTemplate)
        let scaffoldScript = templateURL.appendingPathComponent("scripts/scaffold.sh")
        do {
            let r = try await run(URL(fileURLWithPath: "/bin/zsh"),
                                  [scaffoldScript.path, "--yes", siteDir.path], siteDir)
            if r.exitCode != 0 {
                return emit(.failed(step: "copyingTemplate", problem: .couldNotCopyTemplate, detail: "scaffold.sh exited \(r.exitCode)\n\(r.stderr)"))
            }
        } catch { return emit(.failed(step: "copyingTemplate", problem: .couldNotCopyTemplate, detail: humanize(error))) }

        // Write the dependency baseline (spec §3) and correct the ANGLESITE_VERSION
        // stamp scaffold.sh just wrote (it hardcodes a "1.0.0" placeholder — the real
        // value is a Swift-side concern, since scaffold.sh has no access to the running
        // app's version). Both are best-effort: a failure here must never fail the
        // overall scaffold, since the site itself was already created successfully —
        // but unlike the version stamp, losing the baseline silently disables
        // dependency-sync for this site going forward, so it surfaces as a warning.
        let configDir = package.configURL
        do {
            let templatePackageText = try String(
                contentsOf: EmDashScaffold.packageTemplateDirectory(templateURL: templateURL, kind: draft.siteKind)
                    .appendingPathComponent("package.json"), encoding: .utf8)
            let templateDeps = try PackageJSONDependencies.extract(from: templatePackageText)
            let templateOverrides = try PackageJSONDependencies.extractOverrides(from: templatePackageText)
            try DependencyBaseline.save(
                DependencyBaseline.recording(templateOverrides, in: templateDeps), to: configDir)
        } catch {
            emit(.warning(step: "copyingTemplate", problem: .updateTrackingOff, detail: "Dependency baseline not saved: \(humanize(error))"))
        }
        if let currentAppVersion = appVersion() {
            _ = try? SiteConfigFile.update(in: siteDir) {
                $0 = SiteConfigFile.upsert([("ANGLESITE_VERSION", currentAppVersion)], into: $0)
            }
        }

        // 2a. An EmDash site's articles live in EmDash (#2050, decision 2), so the template's
        // starter entries never enter its repo, and the site is server-rendered against EmDash
        // (decision 4), so the template's EmDash overlay goes on top. Fatal: a leftover starter
        // post would be published from git on a site whose content is supposed to come only from
        // EmDash, and without the overlay the site can't show EmDash's articles at all. The
        // half-built package is removed too: its marker already says EmDash, a kind that can't be
        // changed, so it could never become a usable site.
        if draft.siteKind == .emdash {
            do {
                try EmDashScaffold.removeStarterContent(siteDirectory: siteDir, fileManager: fileManager)
                try EmDashScaffold.applyTemplateOverlay(
                    templateURL: templateURL, siteDirectory: siteDir, fileManager: fileManager)
            }
            catch {
                try? fileManager.removeItem(at: package.url)
                return emit(.failed(step: "copyingTemplate", problem: .couldNotSetUpEmDash, detail: humanize(error)))
            }
        }

        // 2b. git init in Source/ (non-fatal — coordinates with #68).
        var historyStarted = true
        do { try await gitInit(siteDir) }
        catch {
            historyStarted = false
            emit(.warning(step: "copyingTemplate", problem: .historyNotStarted, detail: "git init skipped: \(humanize(error))"))
        }

        // 2c. Third-party notice for the npm dependencies this site is scaffolded with — the
        // overlay's set for an EmDash site (#2088), the template's own otherwise (non-fatal, same
        // handling as the dependency baseline above — the site is still viable without it).
        do {
            let attributions = try attributionsLoader(.siteTemplate(for: draft.siteKind))
            let notice = ThirdPartyNoticeRenderer.render(attributions)
            try notice.write(to: siteDir.appendingPathComponent("THIRD-PARTY-NOTICES.md"), atomically: true, encoding: .utf8)
        } catch {
            emit(.warning(step: "copyingTemplate", problem: .creditsNotWritten, detail: "Third-party notice file not written: \(humanize(error))"))
        }

        // 3. Theme (non-fatal). Resolve the owner's chosen theme; fall back to the first available.
        // Pack overlay first (spec §3): a pack-bearing theme copies its layout/component/style
        // files over the scaffolded chassis, then ThemeApplier reaffirms the palette. Both
        // degrade to warnings — a failed overlay leaves a working base-chassis site.
        emit(.applyingTheme)
        if let theme = resolvedTheme(for: draft) {
            if let pack = theme.pack {
                do { try PackApplier.apply(packNamed: pack, templateURL: templateURL,
                                           siteDirectory: siteDir, fileManager: fileManager) }
                catch { emit(.warning(step: "applyingTheme", problem: .themeNotApplied, detail: "Theme pack not applied: \(humanize(error))")) }
            }
            do { try ThemeApplier.apply(theme, siteDirectory: siteDir, fileManager: fileManager) }
            catch { emit(.warning(step: "applyingTheme", problem: .themeNotApplied, detail: humanize(error))) }
        } else {
            emit(.warning(step: "applyingTheme", problem: .noThemes, detail: "No themes available; left default look."))
        }

        // 4. Homepage (non-fatal). Skipped when the draft has no content at all — the chooser
        // flow (#1071) ships the template's placeholder copy for the owner to edit in the
        // preview; intents/AI paths that supply real words still get them written.
        emit(.writingContent)
        let metadataDescription = draft.tagline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? draft.blurb
            : draft.tagline
        let hasHomepageContent = !draft.headline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !draft.blurb.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let starter: StarterPages?
        do {
            starter = try await addStarter(draft, siteDir: siteDir, configDir: configDir)
        } catch {
            starter = nil
            emit(.warning(step: "writingContent", problem: .starterNotAdded, detail: "Starter pages not written: \(humanize(error))"))
        }
        if hasHomepageContent, starter == nil {
            do { try HomepageWriter.write(headline: draft.headline, blurb: draft.blurb,
                                          tagline: metadataDescription, siteDirectory: siteDir, fileManager: fileManager) }
            catch { emit(.warning(step: "writingContent", problem: .homepageNotWritten, detail: humanize(error))) }
        }

        var logoPublicPath: String?
        if let logo = draft.logoURL {
            do {
                logoPublicPath = try LogoAsset.install(from: logo, siteName: draft.name,
                                                       siteDirectory: siteDir, fileManager: fileManager)
            } catch {
                emit(.warning(step: "writingContent", problem: .logoNotAdded, detail: "Logo not added: \(humanize(error))"))
            }
        }

        // Cloudflare Worker config (#701): a per-site-unique name (the same slug the wizard's
        // uniqueness check ran against) so a fresh site is deployable without hand-editing
        // a file, and two sites never clobber each other's Worker. `WorkerSiteName` (not
        // the bare folder `SiteSlug`) so the name also fits Cloudflare's resource-name budget (#1750).
        // Written into `Config/`, not `Source/` (#1960): it's app-owned provisioning state.
        let projectSlug = WorkerSiteName.derive(from: draft.name)
        do { try writeWorkerConfig(siteName: projectSlug, configDir: configDir) }
        catch { emit(.warning(step: "writingContent", problem: .publishSettingsNotWritten, detail: "Cloudflare Worker config not written: \(humanize(error))")) }

        var siteConfigWritten = false
        do {
            try appendSiteConfig(draft, logoPublicPath: logoPublicPath, metadataDescription: metadataDescription, siteDir: siteDir, cfProjectName: projectSlug)
            siteConfigWritten = true
        }
        catch { emit(.warning(step: "writingContent", problem: .siteSettingsNotWritten, detail: "Site metadata not written: \(humanize(error))")) }

        // 4a. An EmDash site connected to an install the owner already has (#2106): record it so
        // the first publish deploys to that install rather than setting up a new one. Here, after
        // `.site-config` exists and before the initial commit, so the commit carries the install's
        // Worker name. Fatal, and the package is removed: an EmDash site that silently set up a
        // second EmDash instead of the owner's own would publish an empty site.
        if draft.siteKind == .emdash, let install = draft.emdashInstall {
            // The connection lives partly in `.site-config` (the Worker to publish to), so it can't
            // be recorded on a site whose metadata couldn't be written.
            guard siteConfigWritten else {
                try? fileManager.removeItem(at: package.url)
                return emit(.failed(
                    step: "writingContent", problem: .couldNotConnectEmDash,
                    detail: ".site-config wasn't written, so the site wasn't connected to \(install.workerName)."))
            }
            do {
                try await EmDashConnection.connect(install, sourceDirectory: siteDir, configDirectory: configDir)
            } catch {
                try? fileManager.removeItem(at: package.url)
                return emit(.failed(step: "writingContent", problem: .couldNotConnectEmDash, detail: humanize(error)))
            }
        }

        // 4b. Optional hero image (Image Playground, #92) — non-blocking. Only when the owner
        // generated one in the wizard; copies it into public/ and references it from the homepage.
        if let hero = draft.heroImageURL {
            do {
                try HeroImage.install(from: hero, headline: draft.headline, siteName: draft.name,
                                      siteDirectory: siteDir, fileManager: fileManager)
            } catch {
                emit(.warning(step: "writingContent", problem: .heroImageNotAdded, detail: "Hero image not added: \(humanize(error))"))
            }
        }

        // 4b-2. The pages for this kind of site, and for content that a caller wrote above: a new
        // site starts without them (`SitePageSets`). Best-effort: the next open tries again.
        _ = try? SitePageSets.addNeeded(
            sourceDirectory: siteDir, templateDirectory: templateURL,
            requested: draft.siteType == .community ? ["community"] : [])

        // 4c. Initial commit, once all template/theme/content writes above have landed (non-fatal,
        // matching git init's handling above). Without this, a freshly scaffolded site has no
        // commits, so a container runtime that clones it and runs `git checkout HEAD` fails and
        // the site can never preview.
        do { try await gitCommit(siteDir) }
        catch {
            // With no history, a failed first commit is the same problem the owner was already
            // told about: report it as such, so the wizard shows one row, not two (#2463 review).
            emit(.warning(step: "writingContent", problem: historyStarted ? .firstSaveSkipped : .historyNotStarted,
                          detail: "Initial commit skipped: \(humanize(error))"))
        }

        // 5. Dependency install is handled by the selected runtime after scaffold.
        emit(.installing)

        // 6. Register the package
        emit(.registering)
        do {
            let site = try await register(package)
            emit(.done(siteID: site.id))
        } catch { emit(.failed(step: "registering", problem: .couldNotAddToList, detail: humanize(error))) }
    }

    /// Writes a `Config/cloudflare.config.ts` that publishes only the site's files. Every publish
    /// writes it again, with a Worker once a feature needs one.
    private func writeWorkerConfig(siteName: String, configDir: URL) throws {
        let composed = try WorkerComposition.compose(siteName: siteName, workers: [])
        if let worker = composed.staticSiteWorker {
            try CloudflareConfigFile.writeStaticSite(worker, configDirectory: configDir)
        }
    }

    /// Writes the first pages for the owner's kind of site, over the template's.
    ///
    /// - Returns: The pages, or `nil` for a site that starts blank.
    private func addStarter(
        _ draft: NewSiteDraft, siteDir: URL, configDir: URL
    ) async throws -> StarterPages? {
        guard draft.siteKind != .emdash, let kind = draft.starter,
              let starter = try StarterPages.load(kind: kind.id, starter: kind.starter, templateDirectory: templateURL)
        else { return nil }
        // The settings come first, so that no page has a form whose messages have no place to go.
        // When a step fails, the settings go back too, and the site is the blank one.
        let settings = SiteConfigStore(configDirectory: configDir)
        var blankSiteConfig: String?
        do {
            if starter.hasForm { _ = try await settings.update { $0.inboxCaptureEnabled = true } }
            try SiteConfigFile.update(in: siteDir) { contents in
                let blank = contents
                SitePageSets.markAdded(starter.pageSets, in: &contents)
                Self.append(starter.configValues, to: &contents)
                blankSiteConfig = blank
            }
            // An unanswered headline is the site's name, which the header has already.
            try starter.write(
                into: siteDir, templateDirectory: templateURL, headline: draft.headline == draft.name ? "" : draft.headline,
                blurb: draft.blurb, withPicture: draft.heroImageURL == nil)
        } catch {
            if let blankSiteConfig { _ = try? SiteConfigFile.update(in: siteDir) { $0 = blankSiteConfig } }
            if starter.hasForm { _ = try? await settings.update { $0.inboxCaptureEnabled = nil } }
            throw error
        }
        return starter
    }

    /// Append owner answers without clobbering existing lines (e.g. ANGLESITE_VERSION).
    private func appendSiteConfig(_ draft: NewSiteDraft, logoPublicPath: String?,
                                  metadataDescription: String, siteDir: URL, cfProjectName: String) throws {
        var values: [(String, String)] = [("SITE_NAME", draft.name)]
        // `.blank` is the chooser flow's "no answer" (#1071) — nothing reads SITE_TYPE back,
        // so an unasked question writes no key rather than a fake answer.
        if draft.siteType != .blank { values.append(("SITE_TYPE", draft.siteType.rawValue)) }
        values.append(contentsOf: [
            ("DOMAIN_CHOICE", draft.domainChoice.rawValue),
            ("CF_PROJECT_NAME", cfProjectName),
            ("LANG", hostLanguage()),
            (SitePageSets.timeZoneKey, TimeZone.current.identifier),
        ])
        if draft.domainChoice == .transfer && !draft.domain.isEmpty { values.append(("DOMAIN", draft.domain)) }
        if draft.themeID == CustomTheme.id {
            values.append(contentsOf: [
                ("THEME", CustomTheme.id),
                ("COLOR_PRIMARY", draft.customPrimaryColor),
                ("COLOR_ACCENT", draft.customAccentColor),
            ])
        } else {
            values.append(("THEME", draft.themeID))
        }
        if !metadataDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            values.append(("TAGLINE", metadataDescription))
        }
        if let logoPublicPath { values.append(("LOGO", logoPublicPath)) }
        try appendSiteConfigValues(values, siteDir: siteDir)
    }

    private func appendSiteConfigValues(_ values: [(String, String)], siteDir: URL) throws {
        try SiteConfigFile.update(in: siteDir) { Self.append(values, to: &$0) }
    }

    private static func append(_ values: [(String, String)], to contents: inout String) {
        for (key, value) in values {
            guard !contents.contains("\n\(key)=") && !contents.hasPrefix("\(key)=") else { continue }
            if !contents.isEmpty && !contents.hasSuffix("\n") { contents += "\n" }
            contents += "\(key)=\(safeConfigValue(value))\n"
        }
    }

    /// The first line of `value`, trimmed: `.site-config` holds one `KEY=value` per line, so a line
    /// break in an owner's text must not add another. `PackageTransfer` uses it too.
    static func safeConfigValue(_ value: String) -> String {
        (value.components(separatedBy: .newlines).first ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func resolvedTheme(for draft: NewSiteDraft) -> Theme? {
        if draft.themeID == CustomTheme.id {
            return CustomTheme.make(primary: draft.customPrimaryColor, accent: draft.customAccentColor)
        }
        return catalog.theme(id: draft.themeID)?.recolored(draft.themeColors) ?? catalog.themes.first
    }

    private func packageFileName(for draft: NewSiteDraft) -> String {
        let raw = draft.saveFileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = raw.isEmpty ? "\(SiteSlug.derive(from: draft.name)).anglesite" : raw
        return base.hasSuffix(".anglesite") ? base : "\(base).anglesite"
    }

    /// The technical text for a step's `detail` — Show Details only, never the owner's line.
    private func humanize(_ error: Error) -> String { OwnerPhrasing.technicalDetail(for: error) }
}
