import AppKit
import UniformTypeIdentifiers
import AnglesiteCore

/// File-menu / launcher actions that are window-independent. Today this is just the
/// “open an existing package as a site” flow, extracted from `SitesLauncherView`
/// so the File ▸ Open Site… command and the launcher footer share one implementation —
/// in particular the MAS security-scoped-bookmark minting, which must live in exactly one place.
@MainActor
enum SiteActions {
    /// Surfaced when opening or importing a chosen package fails. Carries the package name so the
    /// owner message names it — the regression that motivated this was a generic “couldn't add
    /// the chosen folder” that dropped the name. The owner copy is ``failure`` (#2292): the
    /// underlying error's own text goes only in its Show Details `detail`, never the summary.
    struct ImportError: OwnerPresentableError {
        enum Action { case open, importFolder }

        let folderName: String
        let underlying: Error
        var action: Action = .open

        var title: String {
            switch action {
            case .open: String(localized: "Couldn't Open the Site")
            case .importFolder: String(localized: "Couldn't Import the Site")
            }
        }

        var failure: OwnerFacingCopy.Failure {
            if underlying is ReauthorizationMismatchError {
                return OwnerFacingCopy.failure(
                    String(localized: "“\(folderName)” is a different site."),
                    safe: String(localized: "Its files are unchanged."),
                    next: String(localized: "Choose the original site instead."))
            }
            switch action {
            case .open:
                return OwnerFacingCopy.failure(
                    String(localized: "Anglesite couldn't open “\(folderName)”."),
                    safe: String(localized: "Its files are unchanged."),
                    next: String(localized: "Check that it is an Anglesite site, then try again."),
                    error: underlying)
            case .importFolder:
                // Say what is wrong with the folder, not just that import failed (#2674). The file
                // names go in Show Details, with the rest of the reason.
                let safe = String(localized: "The folder you chose is unchanged.")
                switch underlying as? PackageTransfer.TransferError {
                case .missingAstroConfig(_, found: nil):
                    return OwnerFacingCopy.failure(
                        String(localized: "“\(folderName)” doesn't hold a site that Anglesite can open."),
                        safe: safe, next: String(localized: "Choose the main folder of the site."), error: underlying)
                case .missingAstroConfig:
                    return OwnerFacingCopy.failure(
                        String(localized: "Anglesite can't open “\(folderName)” yet, because its settings file needs a different name."),
                        safe: safe,
                        next: String(localized: "Show Details names the file. Rename it, then import the folder again."),
                        error: underlying)
                case .ownFilesAtAppPaths:
                    return OwnerFacingCopy.failure(
                        String(localized: "Anglesite can't import “\(folderName)” yet, because some of its files have the same names as files that Anglesite uses."),
                        safe: safe,
                        next: String(localized: "Show Details names the files. Rename them, then import the folder again."),
                        error: underlying)
                case .sourceNotADirectory, .destinationExists, nil:
                    break
                }
                return OwnerFacingCopy.failure(
                    String(localized: "Anglesite couldn't import “\(folderName)”."),
                    safe: safe,
                    next: String(localized: "Check that it is an Anglesite site folder, then try again."),
                    error: underlying)
            }
        }
    }

    /// Register an existing `.anglesite` package and (on MAS) mint its security-scoped bookmark —
    /// the ONLY mint call site, shared by every open path: Finder-open (`onOpenURL`), launcher
    /// drag-drop (#524), the Dock menu, File ▸ Open Site… (`pickAndRegisterSite`), and Import
    /// (`importPackage`). `record` reads and validates the marker, throwing a legible error for
    /// non-packages.
    static func registerPackage(at url: URL) async throws -> SiteStore.Site {
        try await registerPackage(AnglesitePackage(url: url))
    }

    /// Variant for callers that already hold a constructed package (Import creates one via
    /// `PackageTransfer` before registering). Every open path funnels through here, which makes
    /// this the natural heal-on-open point (#877): before recording, migrate the package to the
    /// split-repo layout if it still has an embedded `Source/.git` — already-split packages are a
    /// no-op. `siteStore` is an injection seam for tests; production always uses `.shared`.
    static func registerPackage(_ package: AnglesitePackage, siteStore: SiteStore = .shared) async throws -> SiteStore.Site {
        // `migrate`'s file coordination (NSFileCoordinator) can block waiting on iCloud Drive to
        // relinquish the item — run it off the main actor so heal-on-open doesn't stall the UI.
        // `AnglesitePackage` is `Sendable`, so it crosses into the detached task safely.
        try await Task.detached {
            _ = try RepoRelocator.migrate(package: package)
        }.value
        let site = try await siteStore.record(package)
        #if ANGLESITE_MAS
        // The current access grant (open panel, drag, or LaunchServices open) is the only chance
        // to mint a scoped bookmark — persist it now so the grant survives relaunch. Mint from
        // `site.packageURL` (the canonicalized path the store recorded) so the bookmark's path
        // matches what subprocesses are spawned against. Propagate failures (never `try?`): a
        // grantless site silently fails to preview at open.
        let bookmark = try SecurityScopedBookmark.create(for: site.packageURL)
        try await siteStore.setBookmark(bookmark, for: site.id)
        #endif
        return site
    }

    /// Copy a plain Anglesite directory into a package, bootstrap its `Source/` as a committable
    /// git repo, then register the package. Kept separate from the panel flow so the migration
    /// behavior is unit-testable without driving AppKit.
    static func importDirectory(
        _ sourceDir: URL,
        toPackageAt dest: URL,
        displayName: String,
        bootstrapGit: @escaping @Sendable (_ sourceDirectory: URL) async throws -> Void = { sourceDirectory in
            try await RepoBootstrap.live().commitAll(source: sourceDirectory)
        },
        register: @escaping @MainActor @Sendable (_ package: AnglesitePackage) async throws -> SiteStore.Site = { package in
            try await registerPackage(package)
        }
    ) async throws -> SiteStore.Site {
        // The tree copy can be large (it may include node_modules) — run it off the main actor so
        // the import doesn't stall the UI. On failure after the copy created the package, clean up
        // the orphan; a `destinationExists` throw comes from importDirectory itself (before it
        // creates anything), so it lands in the caller's catch and never deletes a pre-existing dir.
        let pkg = try await Task.detached {
            try PackageTransfer.importDirectory(sourceDir, toPackageAt: dest, displayName: displayName)
        }.value
        do {
            try ensureImportGitignore(in: pkg.sourceURL)
            try await bootstrapGit(pkg.sourceURL)
            return try await register(pkg)
        } catch {
            // Git bootstrap or record/bookmark failed after importDirectory wrote the package —
            // remove the orphan (we created it this call) so it isn't left invisible-and-unopenable
            // on disk. If registration persisted the recents entry before a later failure (for
            // example bookmark minting in MAS), unwind that entry too.
            if let marker = try? pkg.readMarker() {
                try? await SiteStore.shared.remove(id: marker.siteID.uuidString)
            }
            try? FileManager.default.removeItem(at: pkg.url)
            throw error
        }
    }

    /// Import can receive a plain, non-git working directory that already has local build output
    /// or secrets. Seed the baseline ignores before `RepoBootstrap.commitAll` stages everything.
    private static func ensureImportGitignore(in sourceDirectory: URL, fileManager: FileManager = .default) throws {
        let url = sourceDirectory.appendingPathComponent(".gitignore")
        let required = [
            "node_modules/",
            "dist/",
            ".astro/",
            // An imported project can have either: the local data of its own Workers.
            ".wrangler/",
            ".cloudflare/",
            ".env*",
        ]
        var existing = fileManager.fileExists(atPath: url.path)
            ? try String(contentsOf: url, encoding: .utf8)
            : ""
        let lines = existing.split(whereSeparator: \.isNewline).map(String.init)
        var missing = required.filter { !lines.contains($0) }
        // The names-only list of the site's secrets is committed (#2374). Git goes by the last
        // matching line, so this one has to come after `.env*`. A list that holds a value stays
        // ignored, and so does one that the owner's own line names.
        let schemaLine = "!/\(EnvSchemaFile.path)"
        let envLine = lines.lastIndex(of: ".env*")
        let isListed = envLine.map { lines[$0...].contains(schemaLine) } ?? false
        if !isListed,
           !EnvSchemaMigration.ignoresSchemaByName(existing),
           fileManager.fileExists(atPath: sourceDirectory.appendingPathComponent(EnvSchemaFile.path).path),
           EnvSchemaFile.isCommittable(EnvSchemaFile.path, sourceDirectory: sourceDirectory) {
            missing.append(schemaLine)
        }
        guard !missing.isEmpty else { return }

        if !existing.isEmpty && !existing.hasSuffix("\n") { existing += "\n" }
        if !existing.isEmpty { existing += "\n" }
        existing += "# Local build artifacts and secrets are not committed by Anglesite imports.\n"
        existing += missing.joined(separator: "\n")
        existing += "\n"
        try existing.write(to: url, atomically: true, encoding: .utf8)
    }

    #if ANGLESITE_MAS
    /// Obtain (or reuse) a security-scoped grant to `sitesRoot` under the sandboxed (MAS) build.
    /// Shared by `SitesLauncherView.presentNewSite()` and `importPackage()` below — MAS
    /// security-scoped-bookmark minting lives in exactly one place (see this enum's doc comment).
    /// Returns the started-accessing URL, or nil if the user cancelled the grant panel.
    static func ensureSitesRootAccess(_ sitesRoot: URL) async -> URL? {
        if let data = AppSettings.shared.sitesRootBookmark,
           let resolved = try? SecurityScopedBookmark.resolve(data),
           resolved.url.startAccessingSecurityScopedResource() {
            if resolved.isStale, let fresh = try? SecurityScopedBookmark.create(for: resolved.url) {
                AppSettings.shared.sitesRootBookmark = fresh
            }
            return resolved.url
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = sitesRoot
        panel.prompt = String(localized: "Grant Access")
        panel.message = String(localized: "Choose your Sites folder so Anglesite can create the new site there.")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        if let data = try? SecurityScopedBookmark.create(for: url) {
            AppSettings.shared.sitesRootBookmark = data
        }
        return url.startAccessingSecurityScopedResource() ? url : nil
    }
    #endif

    /// Everything a scaffolding flow needs before it can build a site: template/theme catalog,
    /// sites-root resolution (with MAS security-scope handling), a name-uniqueness check, and a
    /// ready `SiteScaffolder`. Shared by `SitesLauncherView`'s New Site/New Community flows and
    /// `importWXR()` (#1636) so the MAS-bookmark-sensitive setup exists in exactly one place.
    @MainActor
    struct ScaffoldingContext {
        let catalog: ThemeCatalog
        let scaffolder: SiteScaffolder
        let templateURL: URL
        let isNameTaken: (String) -> Bool
        /// The security-scoped sites-root URL this call started accessing, under MAS, when the
        /// sites root isn't the app's own iCloud container — `nil` otherwise (iCloud container,
        /// or non-MAS build). The caller owns stopping access on this URL once it's done with it;
        /// `resolveScaffoldingContext()` doesn't stop it itself, since callers need it to outlive
        /// this one call (a wizard sheet stays open across several scaffolding steps).
        let sitesRootAccess: URL?
    }

    /// The kinds of site that the New Site window offers, with the ids of those that have pages.
    ///
    /// - Returns: `nil` when the files can't be read. The window then offers the blank site alone, so
    ///   the owner can still make one, and the error is in the Debug pane's log.
    static func siteKinds(templateURL: URL) async -> (catalog: SiteKindCatalog, withPages: Set<String>)? {
        do {
            return try await Task.detached(priority: .userInitiated) {
                let catalog = try SiteKindCatalog.load(templateDirectory: templateURL)
                return (catalog, try StarterPages.kinds(of: catalog, templateDirectory: templateURL))
            }.value
        } catch {
            await LogCenter.shared.append(
                source: "new-site", level: .warn, text: "couldn't read the kinds of site: \(error)")
            return nil
        }
    }

    /// Resolves everything `ScaffoldingContext` needs: loads the template/theme catalog, resolves
    /// (and, under MAS, grants access to) the sites root, and builds a `SiteScaffolder` wired to
    /// production `ProcessSupervisor`/`GitInitRunner`/`RepoBootstrap`/`SiteStore`.
    ///
    /// `settings`/`bundle` mirror `TemplateRuntime.resolve(settings:bundle:)`'s own test seam
    /// (defaulting to the live app values, same as `SiteWindowModel.resolvedThemeCatalog`) so
    /// tests can point at a fixture template and a fake iCloud-container answer instead of
    /// depending on `Bundle.main` (never the app bundle under `swift test`) or this machine's
    /// real iCloud state.
    ///
    /// `onFailure`, when supplied, is called with an owner-facing failure on the two failure paths
    /// a caller would otherwise have no way to explain to the user: the template is missing, or
    /// the theme catalog fails to load (both signs of a broken install). It is deliberately NOT
    /// called when the MAS sites-root-access grant panel is cancelled — that's a user choice, not
    /// an error worth surfacing. Defaults to `nil` so callers that don't need this messaging (like
    /// a future `importWXR()`) can omit it.
    ///
    /// - Returns: The context, or `nil` if the template is missing, the catalog fails to load, or
    ///   (under MAS, outside the iCloud container) the user cancels the access-grant panel.
    @MainActor
    static func resolveScaffoldingContext(
        settings: AppSettings = .shared, bundle: Bundle = .main, onFailure: ((OwnerFacingCopy.Failure) -> Void)? = nil
    ) async -> ScaffoldingContext? {
        let resolution = TemplateRuntime.resolve(settings: settings, bundle: bundle)
        guard let templateURL = resolution.url else {
            onFailure?(OwnerFacingCopy.failure(
                String(localized: "Anglesite can't create a site because part of the app is missing."),
                safe: String(localized: "Your existing sites are unchanged."),
                next: String(localized: "Reinstall Anglesite, then try again.")))
            return nil
        }
        let catalog: ThemeCatalog
        do {
            catalog = try ThemeCatalog.load(templateURL: templateURL)
        } catch {
            onFailure?(OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't load its site designs."),
                safe: String(localized: "Your existing sites are unchanged."),
                next: String(localized: "Reinstall Anglesite, then try again."),
                error: error))
            return nil
        }

        let sitesRoot = settings.sitesRoot
        var sitesRootAccess: URL?
        #if ANGLESITE_MAS
        if settings.sitesRootSource != .iCloudContainer {
            guard let rootScope = await ensureSitesRootAccess(sitesRoot) else { return nil }
            sitesRootAccess = rootScope
        }
        #endif
        try? FileManager.default.createDirectory(at: sitesRoot, withIntermediateDirectories: true)

        try? await SiteStore.shared.load()
        let knownSites = await SiteStore.shared.sites
        let takenSlugs = Set(knownSites.map { SiteSlug.derive(from: $0.name) })
        let isNameTaken: (String) -> Bool = { name in
            takenSlugs.contains(SiteSlug.derive(from: name))
                || FileManager.default.fileExists(atPath: sitesRoot.appendingPathComponent("\(name).anglesite").path)
        }

        let scaffolder = SiteScaffolder(
            sitesRoot: sitesRoot, templateURL: templateURL, catalog: catalog,
            run: { exe, args, cwd in
                try await ProcessSupervisor.shared.run(source: "scaffold", executable: exe, arguments: args, currentDirectoryURL: cwd)
            },
            gitInit: { sourceDir in try GitInitRunner.run(in: sourceDir) },
            gitCommit: { sourceDir in try await RepoBootstrap.live().commitAll(source: sourceDir) },
            register: { package in
                let site = try await SiteStore.shared.record(package)
                #if ANGLESITE_MAS
                let bm = try SecurityScopedBookmark.create(for: site.packageURL)
                try await SiteStore.shared.setBookmark(bm, for: site.id)
                #endif
                return site
            }
        )
        return ScaffoldingContext(catalog: catalog, scaffolder: scaffolder, templateURL: templateURL,
                                  isNameTaken: isNameTaken, sitesRootAccess: sitesRootAccess)
    }

    /// Pick a plain Anglesite directory, choose where to save the new package, copy it in, and
    /// register the package. Returns the new site, or nil if the owner cancelled a panel or the
    /// update alert.
    static func importPackage() async throws -> SiteStore.Site? {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = false
        picker.prompt = String(localized: "Choose")
        picker.message = String(localized: "Choose the main folder of the site to import.")
        guard picker.runModal() == .OK, let sourceDir = picker.url else { return nil }

        // Refuse a folder that could never open before the owner names and places a package (#2674).
        do {
            try PackageTransfer.checkImportable(sourceDir)
        } catch {
            throw ImportError(folderName: sourceDir.lastPathComponent, underlying: error, action: .importFolder)
        }

        // Ask before the save panel, so that Cancel leaves nothing behind (#2690).
        guard confirmUpdates(toSiteIn: sourceDir) else { return nil }

        // NSSavePanel silently ignores a directoryURL that doesn't exist yet and reverts to its
        // last-used location, so create the sites root first — otherwise Import as a fresh
        // install's first action wouldn't default into the Anglesite folder at all (#865). Under
        // the sandbox this can need the same security-scoped grant New Site needs — gate on the
        // declared source, not a write probe (createDirectory reports success for an existing but
        // unwritable directory, so probing alone silently no-ops here — #865 PR review), and hold
        // the scope open for the rest of this function via `defer`.
        let sitesRoot = AppSettings.shared.sitesRoot
        var scopedRootURL: URL?
        defer { scopedRootURL?.stopAccessingSecurityScopedResource() }
        #if ANGLESITE_MAS
        if AppSettings.shared.sitesRootSource != .iCloudContainer {
            guard let rootScope = await ensureSitesRootAccess(sitesRoot) else { return nil }  // user cancelled
            scopedRootURL = rootScope
        }
        #endif
        try? FileManager.default.createDirectory(at: sitesRoot, withIntermediateDirectories: true)

        // The whole folder name: a folder called "example.com" is that site, not "example" (#2674).
        let name = sourceDir.lastPathComponent
        let save = NSSavePanel()
        save.message = String(localized: "Save the imported site package.")
        save.nameFieldStringValue = "\(name).anglesite"
        save.directoryURL = sitesRoot
        guard save.runModal() == .OK, let dest = save.url else { return nil }

        do {
            return try await importDirectory(sourceDir, toPackageAt: dest, displayName: name)
        } catch {
            throw ImportError(folderName: sourceDir.lastPathComponent, underlying: error, action: .importFolder)
        }
    }

    /// Asks the owner whether to go on when the first open would move the site in `sourceDir` to a
    /// new major version of something it uses (#2690). `true` when they continue, or when there is
    /// nothing to ask. Reads the same template as the site-open sync
    /// (`SiteWindowModel`), so the alert and the update can't disagree.
    private static func confirmUpdates(toSiteIn sourceDir: URL) -> Bool {
        guard let templateURL = TemplateRuntime.resolve().url else { return true }
        let updates = PackageTransfer.majorUpdatesAtFirstOpen(of: sourceDir, templateDirectory: templateURL)
        guard let copy = ImportUpdateCopy.alert(folderName: sourceDir.lastPathComponent, updates: updates) else { return true }
        while true {
            let alert = NSAlert()
            alert.messageText = copy.title
            alert.informativeText = copy.text
            alert.addButton(withTitle: String(localized: "Continue"))
            // Set by hand: AppKit gives Escape only to a button titled "Cancel" in English.
            alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
            alert.addButton(withTitle: String(localized: "Show Details"))
            switch alert.runModal() {
            case .alertFirstButtonReturn: return true
            case .alertThirdButtonReturn: FailureAlert.presentDetails(copy.detail)  // then ask again
            default: return false
            }
        }
    }

    /// Export the given site's source tree to a chosen folder, with an opt-in for `.git` history.
    static func exportSource(of site: SiteStore.Site) {
        let save = NSSavePanel()
        save.message = String(localized: "Export this site's source files to a folder.")
        save.nameFieldStringValue = site.name
        let gitToggle = NSButton(checkboxWithTitle: String(localized: "Include this site's change history"), target: nil, action: nil)
        gitToggle.state = .off
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 28))
        gitToggle.frame = NSRect(x: 12, y: 4, width: 256, height: 20)
        accessory.addSubview(gitToggle)
        save.accessoryView = accessory
        guard save.runModal() == .OK, let dest = save.url else { return }
        let includeGit = gitToggle.state == .on
        let pkgURL = site.packageURL
        // Off-load the copy from the main actor; surface any failure back on main via NSAlert.
        Task.detached {
            do {
                try PackageTransfer.exportSource(of: AnglesitePackage(url: pkgURL), to: dest, includeGit: includeGit)
            } catch {
                await MainActor.run { NSAlert(error: error).runModal() }
            }
        }
    }

    /// Surfaced by `reauthorize(_:)` when the folder picked in the "Locate…" panel isn't the same
    /// package as the site being repaired — guards against silently rebinding a recents entry to
    /// an unrelated package that happens to share a name (#776).
    struct ReauthorizationMismatchError: LocalizedError {
        var errorDescription: String? {
            String(localized: "That's a different site — choose the original package folder instead.")
        }
    }

    /// True when `picked`'s marker UUID matches `expectedID`.
    static func markerMatches(_ picked: AnglesitePackage, expectedID: String) -> Bool {
        (try? picked.readMarker())?.siteID.uuidString == expectedID
    }

    /// Re-grant access to `site` after its security-scoped bookmark stopped resolving (#776 — a
    /// reboot, or a preceding runtime failure, can invalidate the sandbox extension even though
    /// the package on disk is untouched). Prompts an `NSOpenPanel` anchored at the site's
    /// last-known location, confirms the chosen folder is the SAME package by marker UUID (not
    /// just path), then re-registers it through the shared `registerPackage` path — which
    /// re-validates against the just-granted access and mints a fresh bookmark, healing both
    /// `isValid` and `needsReauthorization` for every observer of `SiteStore.changeStream()`.
    ///
    /// - Returns: the healed site, or `nil` if the panel was cancelled.
    /// - Throws: `ImportError` wrapping `ReauthorizationMismatchError` on a mismatched pick, or any
    ///   error from re-registration.
    static func reauthorize(_ site: SiteStore.Site) async throws -> SiteStore.Site? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.anglesiteSite]
        panel.treatsFilePackagesAsDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = site.packageURL.deletingLastPathComponent()
        panel.prompt = String(localized: "Grant Access")
        panel.message = String(
            localized: "Anglesite lost access to “\(site.name)”, likely after a restart. Locate it again to restore access."
        )
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        let package = AnglesitePackage(url: url)
        guard markerMatches(package, expectedID: site.id) else {
            throw ImportError(folderName: url.lastPathComponent, underlying: ReauthorizationMismatchError())
        }
        do {
            return try await registerPackage(package)
        } catch {
            throw ImportError(folderName: url.lastPathComponent, underlying: error)
        }
    }

    /// Surfaced when importing a website fails at any stage — parse, scaffold, or write. The
    /// owner copy is ``failure`` (#2292); the underlying error goes only in its `detail`.
    struct WXRImportError: OwnerPresentableError {
        /// The name of the export file, or the domain of a website that was copied from its address.
        let fileName: String
        let underlying: Error
        var isCopy = false
        /// Copy that already describes the failure better than the generic import sentence — the
        /// setup failure from `resolveScaffoldingContext`, which keeps its own Show Details text.
        var setupFailure: OwnerFacingCopy.Failure?

        var title: String { String(localized: "Couldn't Import the Website") }

        var failure: OwnerFacingCopy.Failure {
            if let setupFailure { return setupFailure }
            // A scaffold failure already has the right owner sentence and next step: a registry
            // failure, for one, must not say "Try again" — the package exists (#2463 review).
            if let scaffold = underlying as? ScaffoldFailure, let problem = scaffold.problem {
                return OwnerFacingCopy.Failure(
                    summary: ScaffoldProblemCopy.text(for: problem), detail: scaffold.detail)
            }
            return OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't import “\(fileName)”."),
                safe: isCopy
                    ? String(localized: "Your old website is unchanged, and its copied pages are still on this Mac.")
                    : String(localized: "The export file is unchanged."),
                next: underlying is WXRParseError
                    ? String(localized: "Check that it's the export file of your website, then try again.")
                    : String(localized: "Try again."),
                error: underlying)
        }
    }

    struct ScaffoldFailure: LocalizedError {
        /// Kept for logging — not surfaced in `errorDescription`, since `SiteScaffolder`'s step
        /// names (`"creatingFolder"`, `"copyingTemplate"`, …) are internal identifiers, not
        /// owner-facing language.
        let step: String
        /// What went wrong, for `WXRImportError.failure`'s owner copy. `nil` only for the setup
        /// path, which carries its own `OwnerFacingCopy.Failure`.
        var problem: SiteScaffolder.ScaffoldProblem?
        /// The owner sentence for `errorDescription`.
        let message: String
        /// The step's technical text — logs and Show Details only (#2292).
        var detail: String? = nil
        var errorDescription: String? { message }

        init(step: String, problem: SiteScaffolder.ScaffoldProblem, detail: String) {
            self.step = step
            self.problem = problem
            self.message = ScaffoldProblemCopy.text(for: problem)
            self.detail = detail
        }

        init(step: String, message: String) {
            self.step = step
            self.message = message
        }
    }

    /// An export file that the owner chose.
    struct WXRFile: Sendable {
        /// The name that the owner sees, for a site's name and an error's text.
        let name: String
        let data: Data
    }

    /// The chosen files are from more than one website, whose pages would go into one new site.
    struct WXRFilesFromDifferentSites: LocalizedError {
        let hosts: [String]
        var errorDescription: String? { "The files are exports of \(hosts.joined(separator: ", "))." }
    }

    /// What the owner says about the pages that are switched off on the old site (#1615).
    struct PageChoice: Sendable {
        /// The pages that stay on the old site.
        var leavingOut: [SwitchedOffPage] = []
        /// Whether the old site can have such pages, and nothing says which ones they are.
        var isUnknown = false
    }

    /// Asks about the pages of the files, before anything is written. Throws `CancellationError` when the
    /// owner stops the import.
    typealias PageQuestion = @MainActor (_ exports: [(channel: WXRChannel, entries: [WXREntry])]) async throws -> PageChoice

    /// What an import is about to do, before anything is written.
    struct ImportReview: Sendable {
        /// The name that the new site gets.
        let siteName: String
        let outline: ImportOutline
        let catalog: ThemeCatalog
        /// The themes to choose from, and the one that is chosen at first.
        let themes: [Theme]
        let themeID: String
        let templateURL: URL
    }

    /// Shows the review to the owner and gets the look of the new site. Throws `CancellationError` when the
    /// owner stops the import.
    typealias ReviewQuestion = @MainActor (_ review: ImportReview) async throws -> ThemeChoice

    /// The content of an old website, ready for a new site.
    private struct ImportContent: Sendable {
        var siteName: String
        /// The address of the old website.
        var siteURL: String
        /// Its own line about itself.
        var tagline = ""
        var resolved: ResolvedContent
        var menu: ImportedMenu?
        var pages = PageChoice()
        var outline: ImportOutline
        /// The website that the content was copied from, page by page. Its owner has to prove that it is
        /// theirs before the new site is published (``WebsiteProof``).
        var copiedWebsite: CopiedWebsite?
    }

    /// Parses WXR (WordPress export) files of one website, scaffolds a fresh site for their content, and
    /// writes the imported posts/pages into it (#1636). Panel-free core — `importWXR(from:question:review:)` below
    /// reads the files and calls this, mirroring `importDirectory`/`importPackage`'s existing split so
    /// the actual import logic is unit-testable without driving AppKit.
    ///
    /// - Parameters:
    ///   - files: The `.xml` export files. Squarespace puts one blog in a file, so a site can need two.
    ///   - context: A scaffolding context (`resolveScaffoldingContext()`).
    ///   - question: Asks the owner which pages to leave out.
    ///   - review: Shows the owner what comes and what stays behind. Without it, the site gets the default theme.
    ///   - converter: Converts each entry's HTML body to Markdown (production:
    ///     `OffscreenHTMLConverter`).
    ///   - assetDownloader: Fetches the images and files referenced in imported content.
    ///   - commitGit: Lands a commit for the imported content, on top of the scaffold's own
    ///     initial commit, injectable for tests.
    ///   - now: The deterministic clock forwarded to `ImportTransform`.
    ///   - siteStore: Where the just-scaffolded site is looked up by ID once `context.scaffolder`
    ///     reports `.done` — `context.scaffolder`'s own `register` closure is what actually wrote
    ///     it there (in production, `resolveScaffoldingContext()` registers through
    ///     `SiteStore.shared`, the same store this defaults to). Injectable, matching
    ///     `registerPackage(_:siteStore:)`'s existing seam above, so tests can exercise a real
    ///     scaffold → register → look-up round trip against an isolated store instead of writing
    ///     to the real, on-disk `~/Library/Application Support/Anglesite/recents.json`.
    /// - Returns: The newly created, already-registered site, and the completed `ImportReport`
    ///   describing what was written (so a caller can show the owner an import summary).
    /// - Throws: `WXRImportError` wrapping whatever stage failed. A failure after scaffolding
    ///   already created and registered the new site removes both the recents entry and the
    ///   package directory before rethrowing, matching `importDirectory` below — otherwise a
    ///   failed import would leave a mysterious, contentless site in the launcher.
    static func importWXR(
        files: [WXRFile], context: ScaffoldingContext, question: PageQuestion = { _ in PageChoice() },
        review: ReviewQuestion? = nil, converter: any ImportHTMLConverter,
        assetDownloader: WXRAssetDownloader = WXRAssetDownloader(),
        commitGit: @escaping @Sendable (_ sourceDirectory: URL) async throws -> Void = { sourceDirectory in
            try await RepoBootstrap.live().commitAll(source: sourceDirectory)
        },
        now: Date = Date(),
        siteStore: SiteStore = .shared
    ) async throws -> (site: SiteStore.Site, report: ImportReport) {
        var fileName = files.first?.name ?? ""
        do {
            var exports: [(channel: WXRChannel, entries: [WXREntry])] = []
            for file in files {
                fileName = file.name
                try Task.checkCancellation()
                exports.append(try WXRParser.parse(file.data))
            }
            fileName = files.first?.name ?? ""
            try requireOneSite(exports.map(\.channel), fileName: fileName)
            let choice = try await question(exports)
            let (items, extractionProblems) = await WXRRung.items(
                from: exports, leavingOut: Set(choice.leavingOut.map(\.id)), convert: converter)
            try Task.checkCancellation()
            let menu = exports.lazy.compactMap { ImportedMenu(channel: $0.channel, entries: $0.entries) }.first

            let resolved = ResolvedContent(items: items, homepage: nil, skippedURLs: [], problems: extractionProblems)
            let content = ImportContent(
                siteName: Self.candidateSiteName(
                    title: exports.first?.channel.title, fallback: (fileName as NSString).deletingPathExtension, isNameTaken: context.isNameTaken),
                siteURL: exports.lazy.compactMap(\.channel.link).first ?? "",
                tagline: exports.lazy.compactMap(\.channel.tagline).first ?? "", resolved: resolved, menu: menu, pages: choice,
                outline: await Task.detached { [exports] in
                    var outline = ImportOutline(
                        exports: exports, content: resolved, menu: menu, leavingOut: choice.leavingOut, now: now)
                    outline.switchedOffPagesUnknown = choice.isUnknown
                    return outline
                }.value)
            let theme = try await chooseTheme(for: content, context: context, review: review)
            return try await build(
                content, theme: theme, context: context, assetDownloader: assetDownloader, commitGit: commitGit, now: now, siteStore: siteStore)
        } catch let error as WXRImportError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            throw WXRImportError(fileName: fileName, underlying: error)
        }
    }

    /// Makes a new site from the pages of an old website that were copied from its address. Panel-free core of
    /// ``importCopy(_:of:review:)``, with the same steps as ``importWXR(files:context:question:review:converter:assetDownloader:commitGit:now:siteStore:)``.
    ///
    /// - Parameters:
    ///   - copy: The pages that were copied.
    ///   - list: The list of the pages, which says what was left out.
    static func importCopy(
        _ copy: CopiedSite, list: PageList, context: ScaffoldingContext, review: ReviewQuestion? = nil,
        assetDownloader: WXRAssetDownloader = WXRAssetDownloader(looksUpNames: true),
        commitGit: @escaping @Sendable (_ sourceDirectory: URL) async throws -> Void = { sourceDirectory in
            try await RepoBootstrap.live().commitAll(source: sourceDirectory)
        },
        now: Date = Date(),
        siteStore: SiteStore = .shared
    ) async throws -> (site: SiteStore.Site, report: ImportReport) {
        let website = CopiedWebsite(address: copy.url)
        do {
            let (resolved, menu, outline) = await Task.detached {
                let resolved = copy.content()
                return (resolved, copy.menu, ImportOutline(copy: copy, list: list, content: resolved, now: now))
            }.value
            try Task.checkCancellation()
            let content = ImportContent(
                siteName: Self.candidateSiteName(title: copy.name, fallback: website.name, isNameTaken: context.isNameTaken),
                siteURL: copy.url.absoluteString, tagline: copy.tagline ?? "", resolved: resolved, menu: menu, outline: outline,
                copiedWebsite: website)
            let theme = try await chooseTheme(for: content, context: context, review: review)
            return try await build(
                content, theme: theme, context: context, assetDownloader: assetDownloader, commitGit: commitGit, now: now, siteStore: siteStore)
        } catch let error as CancellationError {
            throw error
        } catch {
            throw WXRImportError(fileName: website.name, underlying: error, isCopy: true)
        }
    }

    /// Shows the review. A ready-made design has pages of its own, so the only one here is the default,
    /// which is a design for posts.
    private static func chooseTheme(for content: ImportContent, context: ScaffoldingContext, review: ReviewQuestion?) async throws -> ThemeChoice {
        let themeID = context.catalog.defaultThemeID(for: .blog)
        guard let review else { return ThemeChoice(id: themeID) }
        return try await review(ImportReview(
            siteName: content.siteName, outline: content.outline, catalog: context.catalog,
            themes: context.catalog.offered.filter { $0.category == nil || $0.id == themeID }, themeID: themeID,
            templateURL: context.templateURL))
    }

    /// Makes the new site and writes the content into it.
    private static func build(
        _ content: ImportContent, theme: ThemeChoice, context: ScaffoldingContext, assetDownloader: WXRAssetDownloader,
        commitGit: @Sendable (_ sourceDirectory: URL) async throws -> Void, now: Date, siteStore: SiteStore
    ) async throws -> (site: SiteStore.Site, report: ImportReport) {
        var draft = NewSiteDraft(siteType: .blog, name: content.siteName)
        draft.themeID = theme.id
        draft.themeColors = theme.colors
        draft.tagline = content.tagline
        // The name would go into the template's home page, and `ImportHomePage` couldn't see any more that
        // nobody changed that page.
        draft.headline = ""

        var completedSiteID: String?
        for await step in context.scaffolder.scaffold(draft) {
            if case .failed(let stepName, let problem, let detail) = step {
                throw ScaffoldFailure(step: stepName, problem: problem, detail: detail)
            }
            if case .done(let id) = step { completedSiteID = id }
        }
        guard let siteID = completedSiteID,
              let site = await siteStore.sites.first(where: { $0.id == siteID })
        else {
            throw ScaffoldFailure(
                step: "registering", problem: .couldNotAddToList,
                detail: "The scaffold pipeline ended without a registered site.")
        }

        // From here on, a package has been scaffolded and registered — any further failure
        // must clean up the orphan (recents entry + package directory) before rethrowing,
        // mirroring `importDirectory`'s catch block below. `Data(contentsOf:)`'s caller
        // already moved that read off the main actor; `ImportTransform.run` does its own
        // per-item file I/O for potentially hundreds of posts, so it's detached here too —
        // same reasoning as `importDirectory`'s `Task.detached` around `PackageTransfer`.
        do {
            if let copied = content.copiedWebsite {
                // First of all, so that no other step can leave a copy that can be published.
                try WebsiteProof.mark(copied, sourceDirectory: site.sourceDirectory, configDirectory: site.configDirectory)
            }
            let assetsDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent("wxr-import-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: assetsDirectory) }
            let items = content.resolved.items
            let limit = content.copiedWebsite == nil ? .max : PageCopier.maximumBytesOfFiles
            let images = await assetDownloader.download(urls: items.flatMap(\.images), into: assetsDirectory, limit: limit)
            let linkedFiles = await assetDownloader.download(
                urls: items.flatMap(\.files).filter(ImportedFile.canComeOver), kind: .fileNotCopied, into: assetsDirectory, limit: limit)

            let sourceDirectory = site.sourceDirectory
            let configDirectory = site.configDirectory
            let templateURL = context.templateURL
            let report = try await Task.detached {
                var report = try ImportTransform.run(
                    resolved: content.resolved, assets: images.assets + linkedFiles.assets, assetsDirectory: assetsDirectory,
                    siteURL: content.siteURL, downloadProblems: images.problems + linkedFiles.problems,
                    sourceDirectory: sourceDirectory, configDirectory: configDirectory,
                    now: now, onStep: { _ in })
                // The old site can show its posts there, which no file says.
                try ImportHomePage.addIfMissing(
                    for: content.resolved, now: now, siteName: content.siteName, tagline: content.tagline, sourceDirectory: sourceDirectory)
                // The lists for the post types that came with the import.
                try SitePageSets.addNeeded(sourceDirectory: sourceDirectory, templateDirectory: templateURL)
                // The old site's menu, which can have links to those lists.
                if let menu = content.menu {
                    menu.install(
                        for: content.resolved, now: now, sourceDirectory: sourceDirectory, templateDirectory: templateURL,
                        report: &report)
                }
                if !content.pages.leavingOut.isEmpty { report.switchedOffPagesLeftOut = content.pages.leavingOut.map(\.title) }
                if content.pages.isUnknown { report.switchedOffPagesUnknown = true }
                try report.save(to: configDirectory)
                return report
            }.value

            try await commitGit(site.sourceDirectory)
            return (site, report)
        } catch {
            try? await siteStore.remove(id: site.id)
            try? FileManager.default.removeItem(at: site.packageURL)
            throw error
        }
    }

    /// Stops an import of files from more than one website.
    private static func requireOneSite(_ channels: [WXRChannel], fileName: String) throws {
        var hosts: [String] = []
        for channel in channels {
            guard let host = channel.link.flatMap({ WebAddress($0)?.host }) else { continue }
            let name = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            if !hosts.contains(name) { hosts.append(name) }
        }
        guard hosts.count > 1 else { return }
        let error = WXRFilesFromDifferentSites(hosts: hosts)
        throw WXRImportError(fileName: fileName, underlying: error, setupFailure: OwnerFacingCopy.failure(
            String(localized: "These files are from different websites."),
            safe: String(localized: "Nothing was imported."),
            next: String(localized: "Import the files of one website at a time."), error: error))
    }

    /// Site name for the freshly scaffolded package: the title of the old website when present,
    /// non-empty, and not already taken; `fallback` otherwise; a numbered suffix
    /// (`"Name 2"`, `"Name 3"`, …) if even that collides.
    private static func candidateSiteName(title: String?, fallback: String, isNameTaken: (String) -> Bool) -> String {
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let base = title.isEmpty ? fallback : title
        guard isNameTaken(base) else { return base }
        var suffix = 2
        while isNameTaken("\(base) \(suffix)") { suffix += 1 }
        return "\(base) \(suffix)"
    }

    /// Asks the owner for the export files of their old website.
    /// - Returns: The files, or an empty list when the owner cancelled the panel.
    static func chooseExportFiles() -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.xml]
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose the file from your old website. If one website has more than one file, choose all of them.")
        return panel.runModal() == .OK ? panel.urls : []
    }

    /// The search in the theme chooser of a site that doesn't exist yet.
    static func themeSearch(catalog: ThemeCatalog, templateURL: URL) -> ThemeSearch {
        ThemeSearch.onThisMac(
            catalog: catalog, siteID: "new-site", siteDirectory: templateURL,
            copyLogo: ThemeLogoFile.copy(of:),
            log: { await LogCenter.shared.append(source: "themes", level: .warn, text: $0) })
    }

    /// Resolves a scaffolding context and imports the chosen files, for the Import Website window.
    /// - Parameters:
    ///   - urls: The `.xml` files.
    ///   - question: Asks the owner which pages to leave out.
    ///   - review: Shows the owner what comes and what stays behind, and asks for the look.
    /// - Returns: the newly created site, or `nil` if the user cancelled a MAS sites-root access grant.
    /// - Throws: `WXRImportError` if the template is missing, the theme catalog fails to load,
    ///   or parsing/scaffolding/writing the import fails, and `CancellationError` from a question.
    static func importWXR(from urls: [URL], question: PageQuestion, review: @escaping ReviewQuestion) async throws -> SiteStore.Site? {
        guard let fileName = urls.first?.lastPathComponent else { return nil }
        return try await importing(fileName) { context in
            // A real WordPress export can be 50-200MB — read it off the main actor so choosing a
            // large file doesn't freeze the UI before the scaffold/convert work even starts.
            let files = try await Task.detached {
                try urls.map { WXRFile(name: $0.lastPathComponent, data: try Data(contentsOf: $0)) }
            }.value
            return try await importWXR(
                files: files, context: context, question: question, review: review, converter: OffscreenHTMLConverter())
        }
    }

    /// Resolves a scaffolding context and makes a site from a copy, for the Import Website window.
    /// - Parameters:
    ///   - copier: Has the copied pages.
    ///   - website: The old website.
    ///   - review: Shows the owner what comes and what stays behind, and asks for the look.
    /// - Returns: As ``importWXR(from:question:review:)``, and it throws the same.
    static func importCopy(_ copier: PageCopier, of website: OldWebsite, review: @escaping ReviewQuestion) async throws -> SiteStore.Site? {
        try await importing(CopiedWebsite(address: website.url).name, isCopy: true) { context in
            try await importCopy(await copier.copiedSite(), list: await copier.list, context: context, review: review)
        }
    }

    /// Gets a copy of an old website ready. It goes on with an earlier one.
    /// - Throws: ``MissingImportEngine``, or ``PageFinder/Refusal`` for a host that doesn't let a program read it.
    static func startCopy(of website: OldWebsite, in copies: WebsiteCopyStore) throws -> ImportWebsiteModel.PageCopy {
        guard let reader = OffscreenPageReader(website: website) else { throw MissingImportEngine() }
        return .init(copier: try PageCopier(website: website, directory: copies.directory(for: website)), reader: reader)
    }

    /// The app was built without `JS/import-engine`.
    struct MissingImportEngine: Error {}

    /// Runs an import with a scaffolding context, and shows what it brought over.
    /// - Returns: `nil` if the user cancelled a MAS sites-root access grant.
    private static func importing(
        _ name: String, isCopy: Bool = false, _ work: @MainActor (ScaffoldingContext) async throws -> (site: SiteStore.Site, report: ImportReport)
    ) async throws -> SiteStore.Site? {
        // `onFailure` distinguishes a real setup problem (template missing, catalog load failed —
        // worth an alert) from the MAS access-grant panel simply being cancelled (silent) —
        // `resolveScaffoldingContext` returns `nil` for both, but only calls
        // `onFailure` for the former. Without this, a broken install would make the Import
        // Website window silently do nothing, the same gap Task 6's review caught and fixed for
        // the New Site/New Community launcher flows.
        var setupFailure: OwnerFacingCopy.Failure?
        // The whole failure rides along, so the import alert shows its summary and keeps its
        // detail under Show Details (#2292).
        guard let context = await resolveScaffoldingContext(onFailure: { setupFailure = $0 })
        else {
            if let setupFailure {
                // `underlying` is only for logs and `String(reflecting:)`: `failure` uses
                // `setupFailure` whenever it is set.
                throw WXRImportError(fileName: name,
                                     underlying: ScaffoldFailure(step: "setup", message: setupFailure.summary),
                                     isCopy: isCopy, setupFailure: setupFailure)
            }
            return nil
        }
        defer { context.sitesRootAccess?.stopAccessingSecurityScopedResource() }

        do {
            let (site, report) = try await work(context)
            presentImportSummaryAlert(for: report)
            return site
        } catch let error as WXRImportError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            throw WXRImportError(fileName: name, underlying: error, isCopy: isCopy)
        }
    }

    /// Shows the owner what a completed import brought over — counts by content type, plus
    /// any items that couldn't be brought over cleanly, were deliberately left behind, or failed
    /// to save — in `ImportSummaryCopy`'s owner language. The problems themselves are under Show
    /// Details (#2292).
    private static func presentImportSummaryAlert(for report: ImportReport) {
        let copy = ImportSummaryCopy.alert(for: report)
        let alert = NSAlert()
        alert.messageText = copy.title
        alert.informativeText = copy.text
        alert.addButton(withTitle: String(localized: "OK"))
        guard let detail = copy.detail else {
            alert.runModal()
            return
        }
        alert.addButton(withTitle: String(localized: "Show Details"))
        if alert.runModal() == .alertSecondButtonReturn {
            FailureAlert.presentDetails(detail)
        }
    }

    /// Run the package picker, register the chosen `.anglesite` package with `SiteStore`, and
    /// (on MAS) mint + persist a security-scoped bookmark so the grant survives relaunch.
    ///
    /// - Returns: the newly registered site, or `nil` if the user cancelled the panel.
    /// - Throws: `ImportError` (naming the chosen package) if registration or bookmarking fails.
    static func pickAndRegisterSite() async throws -> SiteStore.Site? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.anglesiteSite]
        panel.treatsFilePackagesAsDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Open")
        panel.message = String(localized: "Choose an Anglesite site package.")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        do {
            return try await registerPackage(at: url)
        } catch {
            throw ImportError(folderName: url.lastPathComponent, underlying: error)
        }
    }
}
