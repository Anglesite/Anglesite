import Foundation

/// Enumerates the exact set of files this refresh mechanism keeps current in a site (the
/// "app-owned" set, design doc §Scope): everything `scripts/scaffold.sh`'s `rsync` copies from
/// `Resources/Template/scripts/`, plus every file under `Resources/Template/src/lib/` — pure
/// framework logic (`robots-config.ts`, `rsl.ts`, `licensing.ts`, `embed-card.ts`, etc.) that
/// several app-owned scripts (`edge-artifacts.ts`, `csp.ts`, `pre-deploy-check.ts`,
/// `remark-embeds.ts`) import at build time. `src/lib/` is not "site content" the way
/// `src/data/`, `src/content/`, and `src/pages/` are — no site ever customizes it, and
/// `scaffold.sh` copies it wholesale with no excludes of its own, so it belongs in the same
/// app-owned set as `scripts/` rather than behind #745's general "`src/` is out of scope"
/// boundary (which is about site content, not this directory). Mirrors `scaffold.sh`'s own
/// exclude list (`Resources/Template/scripts/scaffold.sh:43-58`) rather than re-parsing the shell
/// script; the two lists are kept in sync by hand, the same way every other template-path
/// consumer (`TemplateRuntime`, `ThemeCatalog`) already duplicates path knowledge rather than
/// sharing it with the shell script.
public enum TemplateScriptsManifest {
    /// Names excluded only when they sit directly inside `scripts/` itself — matches rsync's own
    /// anchoring rules for a pattern containing a slash (`scripts/themes.ts` does not match
    /// `scripts/embeds/themes.ts`). The `.test.ts` suffix exclusion below is applied with the same
    /// top-level-only restriction, deliberately reproducing the anchoring quirk `scaffold.sh` has
    /// today (design doc §Scope) rather than silently fixing it as a side effect of this feature.
    /// `check-pack.ts` and `build-packs.sh` are pack-authoring tooling `scaffold.sh` never ships
    /// to a site at all (its own exclude list drops both) — this set must match that exactly, or
    /// this mechanism ships a file into every site whose imports (`./themes`, correctly excluded
    /// below) were never migrated alongside it.
    private static let scriptsTopLevelExcludedNames: Set<String> = [
        "scaffold.sh", "themes.ts", "themes.json", "check-pack.ts", "build-packs.sh",
    ]

    /// Relative paths (e.g. `"scripts/pre-deploy-check.ts"`, `"scripts/embeds/adapters.ts"`,
    /// `"src/lib/robots-config.ts"`), sorted for deterministic iteration order. Returns `[]` if
    /// neither `templateRoot/scripts` nor `templateRoot/src/lib` exists or can be enumerated.
    public static func appOwnedRelativePaths(templateRoot: URL) -> [String] {
        var results = enumerate(
            root: templateRoot.appendingPathComponent("scripts"),
            relativePrefix: "scripts",
            topLevelExcludedNames: scriptsTopLevelExcludedNames,
            excludeTopLevelTestFiles: true
        )
        // `scaffold.sh` has no `src/lib/*` excludes at all (not even `.test.ts` files — those are
        // shipped and run as part of every site's own `npm test`), so nothing is excluded here
        // beyond `.DS_Store`.
        results += enumerate(
            root: templateRoot.appendingPathComponent("src/lib"),
            relativePrefix: "src/lib",
            topLevelExcludedNames: [],
            excludeTopLevelTestFiles: false
        )
        return results.sorted()
    }

    /// One app-owned file: where it sits in the site, and where the app's copy of it sits in the
    /// template. The two differ only for an EmDash site's overlay files (`emdash/src/worker.ts` is
    /// the site's `src/worker.ts`).
    public struct AppOwnedFile: Sendable, Equatable {
        /// The file's path in the site's `Source/`, which baselines and restores are keyed on.
        public let sitePath: String
        /// The file's path under the template root, which the app's bytes are read from.
        public let templatePath: String

        public init(sitePath: String, templatePath: String) {
            self.sitePath = sitePath
            self.templatePath = templatePath
        }
    }

    /// The app-owned files of the site whose `Source/` is `sourceDirectory`, sorted by site path.
    /// For an Anglesite site, ``appOwnedRelativePaths(templateRoot:)``, and its `worker/` when
    /// ``StaticSiteWorker`` finds that the app keeps it (#2642). An EmDash site
    /// (#2050) also owns its overlay's code and routes and the social Worker they import (#2177,
    /// owner decision 2026-10-30): see ``emdashOverlayFiles(templateRoot:)``.
    public static func appOwnedFiles(templateRoot: URL, sourceDirectory: URL) -> [AppOwnedFile] {
        var files: [String: AppOwnedFile] = [:]
        for path in appOwnedRelativePaths(templateRoot: templateRoot) {
            files[path] = AppOwnedFile(sitePath: path, templatePath: path)
        }
        if SiteEditingSurfaces.forSourceDirectory(sourceDirectory).serverRenderedDeploy {
            // The overlay's copy wins where both have the file: it is what the site was given.
            for file in emdashOverlayFiles(templateRoot: templateRoot) { files[file.sitePath] = file }
        } else if StaticSiteWorker.isAppOwned(sourceDirectory: sourceDirectory, templateRoot: templateRoot) {
            for file in workerFiles(templateRoot: templateRoot) { files[file.sitePath] = file }
        }
        return files.values.sorted { $0.sitePath < $1.sitePath }
    }

    /// Where the app's copy of the site file `sitePath` sits under the template root: its overlay
    /// path on an EmDash site when the overlay supplies it, else `sitePath` itself. The same answer
    /// ``appOwnedFiles(templateRoot:sourceDirectory:)`` gives for that file, from one file-exists
    /// check rather than a walk of the template, since the sync applier asks once per file.
    public static func templatePath(forSitePath sitePath: String, templateRoot: URL, sourceDirectory: URL) -> String {
        guard isOverlaySitePath(sitePath),
              SiteEditingSurfaces.forSourceDirectory(sourceDirectory).serverRenderedDeploy
        else { return sitePath }
        let overlayPath = "\(EmDashScaffold.overlayDirectoryName)/\(sitePath)"
        return FileManager.default.fileExists(atPath: templateRoot.appendingPathComponent(overlayPath).path)
            ? overlayPath : sitePath
    }

    /// The overlay files outside its `src/` that an EmDash site owns: its Astro config, and its
    /// `tsconfig.json` (#2259). The tsconfig decides which program type-checks the app-owned
    /// `worker/` (the root one excludes it; `worker/tsconfig.json` checks it without lib.dom), so
    /// it has to move in step with `worker/`: a site left on an older tsconfig would check a newer
    /// Worker with the wrong types and fail its build in files the owner cannot fix.
    static let overlayRootFileNames = ["astro.config.ts", "tsconfig.json"]

    /// Earlier contents the app itself shipped for a file that joined the app-owned set after
    /// sites already had it, keyed by site path. A site meeting such a file for the first time has
    /// no baseline, so the sync checker cannot otherwise tell an untouched older copy from one the
    /// owner edited, and would report every site's as restored "because this copy had been
    /// changed". A copy matching one of these is the app's own older file: refreshed without a
    /// notice. Add the outgoing contents here when a file joins the set; nothing needs adding for
    /// later edits, which a baseline then covers.
    private static let earlierShippedContents: [String: [String]] = [
        // The overlay tsconfig before worker/ had its own (755e8d8, until #2261).
        "tsconfig.json": [
            """
            {
              "extends": "astro/tsconfigs/strict",
              "compilerOptions": {
                "types": ["@cloudflare/workers-types", "@cloudflare/vitest-pool-workers/types", "node"]
              },
              "exclude": ["packs", "dist"]
            }

            """,
        ],
    ]

    /// Whether `contentHash` (a `VectorMath.stableHash`) is that of a copy of `sitePath` the app
    /// shipped before the file was app-owned: see `earlierShippedContents`.
    static func isEarlierShippedCopy(sitePath: String, contentHash: String) -> Bool {
        if sitePath.hasPrefix("worker/"), earlierWorkerHashes.contains(contentHash) { return true }
        return earlierShippedContents[sitePath]?.contains { VectorMath.stableHash($0) == contentHash } ?? false
    }

    /// The hash of every file that the template's `worker/` held from its first version until it
    /// became app-owned on static sites (#2642), for ``isEarlierShippedCopy(sitePath:contentHash:)``.
    /// Made from every file that `git log -m --raw --no-renames -- Resources/Template/worker` names;
    /// `-m` adds what a merge itself wrote. Nothing needs adding later: a baseline then covers it.
    private static let earlierWorkerHashes = Set("""
        1077ac252dd2f850 12be7c53a9c8a6fc 1300f7a2aaff9119 141d7703df93c11d 15f8e45118d69584 17bff8d341b595ac
        192fa44bff20eeb8 19f522dab196ba85 1c9ebc7bc5f63781 1ccc72275c36bfed 1d4387e054e76927 2011afc0e784a1ce
        2350bc49d4f5a38 23a8fdf914ad8f8b 273d99af1ef8d21e 27621a9787218ad3 287a675a632813da 2a3e56202fb22aff
        2a6b275dc922f320 2b1398b6e5f8be34 2bac79c0dfe95d65 2bdf5c5429c70cfd 2eb9f6d5fa62f49c 2f4e1d9db6bca931
        2fb52c38c6660aa8 2ff0d92171b53c33 2ffaddd1edf5763c 30539974a6b31c4c 30aa3f08faf36e8 311a870678558cd9
        3248e82ecf51aa4b 33c690ac61f63944 33e56294ae20fb27 3576bc1827d84054 35f7f12989dd5f62 37df4b41c6d0bfe6
        39aecf6940df0594 39c749e0e480a2be 3a02a1083ae057a9 3a905b74696924b3 3b57a9c6802c7d23 3cac287f99d1b55a
        3e92c44a8e9d6e9e 3edfccce84267ac5 3ee8c06ef3b638a 4133332ffc9660c5 42e29005d307f6a4 43a2f1a6ddf6eb80
        466d1bd0ceb54b9d 4674a883537b5933 483da3aa2a7906ba 4bbe5ec997efa070 4cffd38bf9e0d967 4e77e76b1b0f5f7
        4fbc3037215d94f2 50566a8c521d1d08 520328f42c39a8dd 53cb53be734f5da2 54918767fafe8601 54fca3c8486464ad
        5662ef153ff34d81 5778f44b1125b103 57cc089d3ca1d927 5824220c0de36c23 591cc41fc9c1085d 5a33b4ee988c6c8b
        5a4ab2b98fb6df2d 5ad9f411c4c82c4a 5e291aa348ce5b67 5e2cef24a49cd6d8 5ef8c8d1def25e2f 608392f53a0ca966
        611ff38f251edd25 656804bd18e24c9d 66a542649ba89821 68097cfa8e507a3d 6a881a572a772a46 6ad47cfaa21d680b
        6ce5b98caa8a9adf 6e1f8d6eb2403732 6ff55b4e8e11fd9 7337ff591caf8a1a 738279214fc1a79a 75bfb5ba2b84b75b
        7651f3082c76548e 76f731606b86357 77fa0f77e1c73469 7815b43cde1e8c7c 794bbc15057cf5d 7965a87861902a80
        7b6d48f0b677cfb3 7b95957876f889ff 7bf22eb5f34a5508 7d332602bed91fbd 8294e875fac877f4 84a7b62b134e8a41
        84afa59c44e432f9 87f8e3e05b714bc3 8a740b6547715a10 8e25547c4b725dd4 8e7545544651ab2e 8e9543bdc980348b
        8f76ab85f0dbe16c 9025c162a23f9953 904a84f469819811 94befcd8fa2f2d79 953eecd109213f05 95bbe9585193e408
        97bb3b6f709ade0f 981cdca6752cfd7 999fa5b385e4fbc9 9a11ffeb412bc630 9a901531d5c42386 9ade561fa373d243
        9b3906855b07c728 9dbd3b003b31207f 9ea893a7cba75098 a00dbf267f3048f1 a0a84ef7b1cd7aef a18cf4fc241658cf
        a1e33a8d27a70596 a34061ebefcc9b9b a4d8c86eef4d1b7b a55829395e2731fb a78254981ab6a1b0 ab68333158dd42c0
        ab74baffbcef6c9 ab7a088de667d693 ab85ad3d353d7bf af8072c9d4522f8d b15cd79728e4c1bc b5146ebc37a94215
        b623486a2021515c b8851d33a2a1db33 b986418f9a859619 bae903a307d62483 bc9d8e430f465f79 c0c1c4d06f016f10
        c1652b798a91f9dd c169cc6cf01af1d1 c3ed3aaf03846252 c401e800f5fd99c1 c5831f4c152d20d5 c7dc9faea661ba1c
        c7fa08f9cf8e876d cb091eae3e48062a cb7f01d245102974 ccc7d509c15d1244 cd29ca0d5ae3c0b8 cd627458d489ee47
        d064780547aecb97 d170023e763bb419 d25e6f264353e435 d37559ff28a0a0d d4fa9452ce421454 d4fd6f6515f7ec02
        d6da68b64b8279f5 da30c697fe620a12 daf99697048f708a dba99bc5b2fcb26b dc29c0d1a20ea1fd dc7a56b33ada8cce
        dceb3be54913499e dd1e0426c4e816e3 ddc078151f67ed07 de6dcd56426def0a e78e46a62e811a92 ea6624f53fe3334
        eb4c0ed586d56842 edeb3a4ea22f1428 f2036ab651fca6cf f20c45a063ae43e4 f3fdc46ccfa5dc11 f6757ff9ae907805
        f80062d00d1d75cd f8628be3c69b6b3c f96e893fe2403c0e f9821cb23c5109d1 fc1132c69a1b320 fc35da98ae9e3664
        fddcfff51b614d24
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Whether `sitePath` is where an overlay file would sit in a site: under `src/`, or one of
    /// `overlayRootFileNames`.
    private static func isOverlaySitePath(_ sitePath: String) -> Bool {
        overlayRootFileNames.contains(sitePath) || sitePath.hasPrefix("src/")
    }

    /// Build-time artifacts each site generates into `worker/` (gitignored there), so never the
    /// app's to pin even if a template checkout happens to have them.
    private static let workerGeneratedNames: Set<String> = ["experiments.json", "mcp-config.json"]

    /// What an EmDash site owns beyond ``appOwnedRelativePaths(templateRoot:)``: everything under
    /// the overlay's `src/` (its Worker entry, middleware, live-collections config, `src/lib/`
    /// modules and the article, feed, sitemap and tag routes), its `astro.config.ts` and its
    /// `tsconfig.json` (`overlayRootFileNames`), which `EmDashScaffold.applyTemplateOverlay`
    /// copies over the template; and the template's `worker/`, the social Worker the overlay's
    /// entry and syndication import, which must move in step with them. The overlay's
    /// `package.json` and lockfile are dependency sync's (`DependencySync`), and its `seed/` is
    /// applied once, when the site is made.
    public static func emdashOverlayFiles(templateRoot: URL) -> [AppOwnedFile] {
        let overlay = templateRoot.appendingPathComponent(EmDashScaffold.overlayDirectoryName)
        var files = enumerate(
            root: overlay.appendingPathComponent("src"), relativePrefix: "src",
            topLevelExcludedNames: [], excludeTopLevelTestFiles: false
        ).map { AppOwnedFile(sitePath: $0, templatePath: "\(EmDashScaffold.overlayDirectoryName)/\($0)") }
        for name in overlayRootFileNames
        where FileManager.default.fileExists(atPath: overlay.appendingPathComponent(name).path) {
            files.append(AppOwnedFile(
                sitePath: name, templatePath: "\(EmDashScaffold.overlayDirectoryName)/\(name)"))
        }
        files += workerFiles(templateRoot: templateRoot)
        return files.sorted { $0.sitePath < $1.sitePath }
    }

    /// The template's `worker/`, less what each site generates there. Nothing else in a site's
    /// `worker/` is the app's, such as the subscribe Worker that an integration adds.
    static func workerFiles(templateRoot: URL) -> [AppOwnedFile] {
        enumerate(
            root: templateRoot.appendingPathComponent("worker"), relativePrefix: "worker",
            topLevelExcludedNames: workerGeneratedNames, excludeTopLevelTestFiles: false
        ).map { AppOwnedFile(sitePath: $0, templatePath: $0) }
    }

    private static func enumerate(
        root: URL,
        relativePrefix: String,
        topLevelExcludedNames: Set<String>,
        excludeTopLevelTestFiles: Bool
    ) -> [String] {
        // No `.skipsHiddenFiles`: rsync's `--exclude='.DS_Store'` has no slash, so per rsync's own
        // anchoring rules it matches at *any* depth, not just top-level — but it names only that
        // one file. `.skipsHiddenFiles` would instead drop every dotfile at every depth, which is
        // a wider exclusion than `scaffold.sh` actually applies. `.DS_Store` is matched by name
        // below instead, keeping this manifest exact rather than incidentally broader.
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey]
        ) else { return [] }

        let rootPath = root.standardizedFileURL.path
        var results: [String] = []
        for case let fileURL as URL in enumerator {
            let isDirectory = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDirectory { continue }
            if fileURL.lastPathComponent == ".DS_Store" { continue }

            let standardizedPath = fileURL.standardizedFileURL.path
            guard standardizedPath.hasPrefix(rootPath + "/") else { continue }
            let relativeToRoot = String(standardizedPath.dropFirst(rootPath.count + 1))

            let isTopLevel = !relativeToRoot.contains("/")
            if isTopLevel && topLevelExcludedNames.contains(relativeToRoot) { continue }
            if isTopLevel && excludeTopLevelTestFiles && relativeToRoot.hasSuffix(".test.ts") { continue }

            results.append(relativePrefix + "/" + relativeToRoot)
        }
        return results
    }
}
