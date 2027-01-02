import Foundation
import AnglesiteSiteModel

/// Copies between plain Anglesite directories and `.anglesite` packages (spec §5).
///
/// Import (dir → package) and Export (package → dir) are the symmetric migration paths: the app
/// never edits a plain directory in place, so Import copies into a fresh package and Export copies
/// the package's `Source/` working tree back out.
public enum PackageTransfer {
    /// Why a transfer refused to start. All cases are pre-flight checks: the copy itself never
    /// half-completes visibly (import cleans up a partial package on failure).
    public enum TransferError: Error, Equatable, Sendable, LocalizedError {
        /// The chosen import source isn't a directory (or doesn't exist).
        case sourceNotADirectory(URL)
        /// Something already exists at the target path — the transfer never overwrites, so the
        /// user must pick a different name or folder.
        case destinationExists(URL)
        /// The chosen import source has no `astro.config.ts`, so the launcher could never open the
        /// package (#2674). `found` is the name of an Astro config file that the folder has in its
        /// place, for example `astro.config.mjs`, or `nil` when it has none.
        case missingAstroConfig(URL, found: String?)
        /// The chosen import source isn't a site Anglesite made, and has its own files at these
        /// `paths`, where Anglesite keeps files of its own. Site-open sync and the publish check
        /// (``AppOwnedScriptsGate``) would replace them with the app's (#2674).
        case ownFilesAtAppPaths(URL, paths: [String])

        /// Legible messages so the export NSAlert / import ImportError show a real reason rather
        /// than a raw "error 1" (parity with `AnglesitePackage.PackageError`, #259).
        public var errorDescription: String? {
            switch self {
            case .sourceNotADirectory:
                return "The chosen item isn't a folder."
            case .destinationExists:
                return "Something already exists at that location. Choose a different name or folder."
            case .missingAstroConfig(_, found: let found?):
                return "The folder has \(found), but Anglesite reads only astro.config.ts. Rename the file to astro.config.ts, then import the folder again."
            case .missingAstroConfig(_, found: nil):
                return "The folder has no astro.config.ts file, so it isn't the main folder of an Astro site."
            case .ownFilesAtAppPaths(_, let paths):
                return "Anglesite keeps files of its own at these paths, and would replace the site's: \(paths.joined(separator: ", ")). Rename the site's files, and change the imports that use them. Then import the folder again."
            }
        }
    }

    /// The site's Astro config, the one file that import can't supply itself. `ProjectValidator`
    /// requires it, together with `.site-config`.
    private static let astroConfigName = "astro.config.ts"

    /// The other names Astro accepts for its config that can be renamed to `astroConfigName` as
    /// they are. A new Astro project gets the first one.
    private static let renamableAstroConfigNames = ["astro.config.mjs", "astro.config.js", "astro.config.mts"]

    /// Checks that `sourceDir` is a site that Anglesite can open once it is imported. Import calls
    /// this first; the app also calls it before it asks where to save the package.
    ///
    /// A folder with no `.site-config` is a site that Anglesite didn't make. Opening it brings in
    /// the app-owned `scripts/`, `src/lib/` and `worker/` files, and a file already at one of those paths
    /// would be "restored" to the app's copy: right for a changed copy of the app's file, but here
    /// it is the owner's own code. The publish check pins the same paths, so the two can't both
    /// stay, and the folder is refused. A folder that has a `.site-config` is taken as one of
    /// Anglesite's, whose older copies the sync is there to refresh.
    ///
    /// - Parameters:
    ///   - sourceDir: The folder the owner chose.
    ///   - templateDirectory: The app's template, which says which paths are the app's. With
    ///     `nil` that check is skipped, as site-open sync is.
    ///   - fileManager: The file manager to look with.
    /// - Throws: ``TransferError/sourceNotADirectory(_:)``,
    ///   ``TransferError/missingAstroConfig(_:found:)`` or
    ///   ``TransferError/ownFilesAtAppPaths(_:paths:)``.
    public static func checkImportable(
        _ sourceDir: URL,
        templateDirectory: URL? = TemplateRuntime.resolve().url,
        fileManager: FileManager = .default
    ) throws {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: sourceDir.path, isDirectory: &isDir), isDir.boolValue else {
            throw TransferError.sourceNotADirectory(sourceDir)
        }
        func has(_ name: String) -> Bool {
            fileManager.fileExists(atPath: sourceDir.appendingPathComponent(name).path)
        }
        guard has(astroConfigName) else {
            throw TransferError.missingAstroConfig(sourceDir, found: renamableAstroConfigNames.first(where: has))
        }
        guard !has(WebsiteAnalyticsAsset.configRelativePath), let templateDirectory else { return }
        var pins = AppOwnedScriptsGate.pins(templateDirectory: templateDirectory)
        // A Worker of the site's own at the app's path: the first open would replace it (#2642).
        if has(StaticSiteWorker.entryPath) {
            pins += TemplateScriptsManifest.workerFiles(templateRoot: templateDirectory).compactMap { file in
                (try? Data(contentsOf: templateDirectory.appendingPathComponent(file.templatePath)))
                    .map { AppOwnedScriptsGate.Pin(relativePath: file.sitePath, content: $0) }
            }
        }
        let comparison = AppOwnedScriptsGate.verify(sourceDirectory: sourceDir, pins: pins)
        // A path that exists but can't be read counts too: what is there is still the owner's.
        let ownPaths = comparison.modifiedPaths + comparison.missingPaths.filter(has)
        guard ownPaths.isEmpty else {
            throw TransferError.ownFilesAtAppPaths(sourceDir, paths: ownPaths.sorted())
        }
    }

    /// The packages that the first open of an imported site would move to a new major version
    /// (#2690). That open runs the dependency sync, which raises the site's ranges to the
    /// template's without asking; for a site with its own code, a new major version can break it.
    ///
    /// Runs the sync's own check on the folder as it is, so the answer includes what the sync holds
    /// back (#1440). It takes the baseline from a legacy `.anglesite/`, where import does.
    ///
    /// - Parameters:
    ///   - sourceDir: The folder the owner chose.
    ///   - templateDirectory: The app's template.
    /// - Returns: The updates in ``DependencySyncOffers/majorUpdates``, sorted by name. Empty when
    ///   there are none, or when the folder's `package.json` can't be read.
    public static func majorUpdatesAtFirstOpen(
        of sourceDir: URL, templateDirectory: URL
    ) -> [DependencyUpdateOffer] {
        ExistingSiteMigration.packagePlan(
            sourceDirectory: sourceDir,
            configDirectory: sourceDir.appendingPathComponent(".anglesite", isDirectory: true),
            templateDirectory: templateDirectory
        )?.offers.majorUpdates ?? []
    }

    /// Copy `sourceDir`'s tree into a new package's `Source/`, preserving an existing `.git`,
    /// migrating any `<sourceDir>/.anglesite/` into the package's `Config/`, and stamping a fresh
    /// `Info.plist` marker. An Astro site that Anglesite didn't make has no `.site-config`, so the
    /// copy gets a small one (#2674). The original `sourceDir` is left untouched.
    ///
    /// - Parameters:
    ///   - sourceDir: The folder to import.
    ///   - packageURL: Where to make the package. Nothing may exist there yet.
    ///   - displayName: The site's name, for the marker and for a new `.site-config`.
    ///   - language: The `LANG` of a new `.site-config`; defaults to this computer's language, as
    ///     for a new site.
    ///   - templateDirectory: The app's template, for
    ///     ``checkImportable(_:templateDirectory:fileManager:)``.
    ///   - fileManager: The file manager to copy with.
    /// - Returns: The new package.
    /// - Throws: A ``TransferError`` before anything is made, or the error of a failed copy or
    ///   write, after the partial package is removed.
    @discardableResult
    public static func importDirectory(
        _ sourceDir: URL,
        toPackageAt packageURL: URL,
        displayName: String,
        language: String = SiteLanguageAsset.hostLanguageTag(),
        templateDirectory: URL? = TemplateRuntime.resolve().url,
        fileManager: FileManager = .default
    ) throws -> AnglesitePackage {
        try checkImportable(sourceDir, templateDirectory: templateDirectory, fileManager: fileManager)
        guard !fileManager.fileExists(atPath: packageURL.path) else {
            throw TransferError.destinationExists(packageURL)
        }

        var succeeded = false
        defer {
            if !succeeded {
                try? fileManager.removeItem(at: packageURL)
            }
        }

        let pkg = AnglesitePackage(url: packageURL)
        try fileManager.createDirectory(at: pkg.url, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: pkg.configURL, withIntermediateDirectories: true)

        // Copy the whole tree (incl. .git) into Source/. copyItem creates Source/.
        try fileManager.copyItem(at: sourceDir, to: pkg.sourceURL)

        // Migrate a legacy hidden .anglesite/ dir from Source/ into Config/.
        let legacy = pkg.sourceURL.appendingPathComponent(".anglesite", isDirectory: true)
        if fileManager.fileExists(atPath: legacy.path) {
            let contents = try fileManager.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil)
            for item in contents {
                let dest = pkg.configURL.appendingPathComponent(item.lastPathComponent)
                if fileManager.fileExists(atPath: dest.path) { try fileManager.removeItem(at: dest) }
                try fileManager.moveItem(at: item, to: dest)
            }
            try fileManager.removeItem(at: legacy)
        }

        let siteConfig = pkg.sourceURL.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath)
        if !fileManager.fileExists(atPath: siteConfig.path) {
            var entries = [
                (key: "SITE_NAME", value: SiteScaffolder.safeConfigValue(displayName)),
                (key: SiteLanguageAsset.configKey, value: language),
            ]
            // The site's own file, so Anglesite makes none and the publish check expects this one.
            if fileManager.fileExists(atPath: pkg.sourceURL.appendingPathComponent("public/.well-known/security.txt").path) {
                entries.append((key: "SECURITY_TXT_MODE", value: SecurityReportingAsset.Mode.manual.rawValue))
            }
            try SiteConfigFile.upsert(entries, into: "").write(to: siteConfig, atomically: true, encoding: .utf8)
        }

        try pkg.writeMarker(.init(displayName: displayName), fileManager: fileManager)
        succeeded = true
        return pkg
    }

    /// Copy `package`'s `Source/` working tree to `destinationDir`. Always omits `node_modules/`;
    /// omits `.git` unless `includeGit`. `destinationDir` must not already exist.
    ///
    /// If the package has been migrated to the split-repo layout (#875/#877) — `Source/.git` is a
    /// relative gitfile pointing at `Config/repo.nosync/` — a naive copy of that gitfile would
    /// produce a dangling pointer outside the package. So when `includeGit` is true and the
    /// package is split, the real repository is re-embedded as an ordinary `.git` directory
    /// instead: exported/cloned copies always stay plain, self-contained repos with no
    /// Anglesite-isms, matching what a package with an embedded (unmigrated) repo already does.
    public static func exportSource(
        of package: AnglesitePackage,
        to destinationDir: URL,
        includeGit: Bool,
        fileManager: FileManager = .default
    ) throws {
        guard !fileManager.fileExists(atPath: destinationDir.path) else {
            throw TransferError.destinationExists(destinationDir)
        }
        // Copy the excluded directories' *siblings* rather than copy-all-then-prune: copying the
        // whole tree first would temporarily double disk usage and waste time on a multi-GB
        // node_modules we immediately delete. The excluded dirs are always top-level in an Astro
        // project, so a top-level filtered copy is sufficient (and preserves hidden files like
        // .gitignore / .site-config that aren't excluded).
        var excluded: Set<String> = ["node_modules"]
        var reembedGitFrom: URL?
        if includeGit {
            let gitPath = package.sourceURL.appendingPathComponent(".git", isDirectory: false)
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: gitPath.path, isDirectory: &isDir), !isDir.boolValue {
                excluded.insert(".git")
                reembedGitFrom = package.liveRepositoryURL
            }
        } else {
            excluded.insert(".git")
        }
        try fileManager.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        let entries = try fileManager.contentsOfDirectory(
            at: package.sourceURL, includingPropertiesForKeys: nil, options: [])
        for entry in entries where !excluded.contains(entry.lastPathComponent) {
            try fileManager.copyItem(at: entry, to: destinationDir.appendingPathComponent(entry.lastPathComponent))
        }
        if let reembedGitFrom {
            try fileManager.copyItem(at: reembedGitFrom, to: destinationDir.appendingPathComponent(".git"))
        }
    }
}
