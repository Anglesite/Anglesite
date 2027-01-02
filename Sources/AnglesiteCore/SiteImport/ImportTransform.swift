import Foundation

/// A phase the import transform has started, reported through `ImportTransform.run`'s `onStep`
/// callback so a caller can drive a progress UI without polling.
///
/// Every case except `.warning` is emitted exactly once, immediately before the phase it names
/// begins. `.warning` can be emitted any number of times during the content-writing phase, one
/// per per-item problem (an asset that couldn't be localized, or a file that couldn't be
/// written) — those problems never abort the run, they only ever add to the final
/// ``ImportReport/writeProblems``.
public enum ImportStep: Sendable, Equatable {
    /// Resolving the crawled snapshot into deduplicated import items (``ImportSourceResolver``).
    case resolvingContent
    /// Classifying `itemCount` resolved items into collection/page destinations
    /// (``ContentClassifier``).
    case classifying(itemCount: Int)
    /// About to render and write `fileCount` content files (one per classified item).
    case writingContent(fileCount: Int)
    /// About to localize up to `imageCount` referenced images into `public/images/`.
    case localizingAssets(imageCount: Int)
    /// About to compute and merge `count` redirects into `redirects.json`.
    case writingRedirects(count: Int)
    /// Applying homepage-derived seeds to `.site-config`.
    case seedingConfig
    /// Persisting the completed ``ImportReport`` to the site's `Config/` directory.
    case savingReport
    /// A non-fatal problem was encountered and recorded in the eventual report; the run
    /// continues.
    case warning(String)
}

/// A fatal precondition failure that stops
/// ``ImportTransform/run(snapshot:snapshotDirectory:sourceDirectory:configDirectory:now:onStep:)``
/// before it writes anything.
public enum ImportTransformError: Error, Equatable {
    /// `sourceDirectory` (the site's scaffolded `Source/` tree) doesn't exist at the given path.
    /// The transform assumes scaffolding already ran — see the task-level scaffold step that
    /// must precede an import — and refuses to write into a tree that isn't there.
    case sourceDirectoryMissing(String)
}

/// Orchestrates the full website-import pipeline: turns a crawled ``ImportSnapshot`` into content
/// files, localized images, redirects, and seeded `.site-config` inside an already-scaffolded
/// `Source/` tree, and persists an ``ImportReport`` describing what happened.
///
/// This is pure wiring — every real decision (how to resolve, classify, render, localize, or
/// redirect) lives in the component it delegates to (``ImportSourceResolver``,
/// ``ContentClassifier``, ``ImportEmitter``, ``AssetLocalizer``, ``RedirectsEmitter``,
/// ``ImportSiteConfig``, ``ImportPlanBuilder``). `ImportTransform` only sequences those calls,
/// reports progress, and turns a per-item failure into a recorded problem instead of an aborted
/// run.
public enum ImportTransform {
    /// Runs the full transform against an already-scaffolded `Source/` tree.
    ///
    /// Sequence: verify `sourceDirectory` exists → resolve the snapshot → classify the resolved
    /// items → for each classified item, localize its images, render it, and write the result →
    /// merge redirects for changed paths into `redirects.json` → seed `.site-config` from the
    /// homepage → assemble and save an ``ImportReport``. Every phase reports its ``ImportStep``
    /// via `onStep` immediately before it starts.
    ///
    /// A per-item failure — an image that couldn't be localized, or a file that couldn't be
    /// written — is recorded as an ``ImportProblem`` in the returned report's `writeProblems`
    /// and reported as `.warning` through `onStep`; it never aborts the run. Only a missing
    /// `sourceDirectory` throws.
    ///
    /// - Parameters:
    ///   - snapshot: The crawled site snapshot to import.
    ///   - snapshotDirectory: The directory `snapshot`'s captured asset bytes live under —
    ///     forwarded to ``AssetLocalizer`` to resolve each asset's `relativePath`.
    ///   - sourceDirectory: The destination site's `Source/` directory. Must already exist
    ///     (already scaffolded); content files, `public/images/`, `redirects.json`, and
    ///     `.site-config` are all written relative to it.
    ///   - configDirectory: The destination site's `Config/` directory, where the completed
    ///     ``ImportReport`` is saved.
    ///   - now: The deterministic clock used everywhere a fallback date is needed — undated blog
    ///     items (``ContentClassifier``) and undated frontmatter (``ImportEmitter``) — so the
    ///     transform's output never depends on wall-clock time.
    ///   - onStep: Called synchronously with each ``ImportStep`` as the run progresses.
    /// - Returns: The completed, already-saved ``ImportReport``.
    /// - Throws: ``ImportTransformError/sourceDirectoryMissing(_:)`` if `sourceDirectory` doesn't
    ///   exist, or any error `ImportReport.save(to:)` raises persisting the final report.
    @discardableResult
    public static func run(
        snapshot: ImportSnapshot, snapshotDirectory: URL,
        sourceDirectory: URL, configDirectory: URL,
        now: Date, onStep: @Sendable (ImportStep) -> Void
    ) throws -> ImportReport {
        try preflight(sourceDirectory: sourceDirectory)
        onStep(.resolvingContent)
        let resolved = ImportSourceResolver.resolve(snapshot)
        return try runResolved(resolved, assetSnapshot: snapshot, snapshotDirectory: snapshotDirectory,
                               sourceDirectory: sourceDirectory, configDirectory: configDirectory,
                               now: now, onStep: onStep)
    }

    /// Runs the transform from already-resolved content, skipping ``ImportSourceResolver`` (#1636).
    ///
    /// For sources that build their own ``ImportItem``s directly rather than through a crawled
    /// ``ImportSnapshot`` — the WXR rung has no live crawl to resolve against, since it reads a
    /// one-shot export file instead. `assets`/`assetsDirectory` stand in for a crawl snapshot's
    /// asset inventory purely so ``AssetLocalizer`` needs no changes: it only ever reads
    /// `snapshot.asset(forURL:)` and `snapshotDirectory`, never a snapshot's `pages` or `probes`,
    /// so a snapshot built from just `assets` satisfies it completely.
    ///
    /// - Parameters:
    ///   - resolved: The already-resolved, already-deduplicated content to classify and write.
    ///   - assets: Downloaded asset records for every image `resolved`'s items reference (see
    ///     ``WXRAssetDownloader``).
    ///   - assetsDirectory: The directory `assets`' `relativePath`s are relative to.
    ///   - siteURL: The address of the old site, which says where a file keeps its address.
    ///   - downloadProblems: The pictures and files that couldn't be downloaded. The report has their
    ///     reasons, in place of a second problem for each.
    ///   - sourceDirectory: The destination site's `Source/` directory. Must already exist.
    ///   - configDirectory: The destination site's `Config/` directory.
    ///   - now: The deterministic fallback clock (see the `snapshot:` overload's doc comment).
    ///   - onStep: Called synchronously with each ``ImportStep`` as the run progresses. Never
    ///     receives `.resolvingContent` — there is nothing to resolve.
    /// - Returns: The completed, already-saved ``ImportReport``.
    /// - Throws: ``ImportTransformError/sourceDirectoryMissing(_:)`` if `sourceDirectory` doesn't
    ///   exist, or any error `ImportReport.save(to:)` raises persisting the final report.
    @discardableResult
    public static func run(
        resolved: ResolvedContent, assets: [CapturedAsset], assetsDirectory: URL,
        siteURL: String = "", downloadProblems: [ImportProblem] = [],
        sourceDirectory: URL, configDirectory: URL,
        now: Date, onStep: @Sendable (ImportStep) -> Void
    ) throws -> ImportReport {
        try preflight(sourceDirectory: sourceDirectory)
        let assetSnapshot = ImportSnapshot(siteURL: siteURL, probes: SiteProbes(), pages: [],
                                           assets: assets, conversions: [:])
        return try runResolved(resolved, assetSnapshot: assetSnapshot, downloadProblems: downloadProblems,
                               snapshotDirectory: assetsDirectory,
                               sourceDirectory: sourceDirectory, configDirectory: configDirectory,
                               now: now, onStep: onStep)
    }

    /// Verifies `sourceDirectory` exists — shared precondition for both `run` overloads above.
    private static func preflight(sourceDirectory: URL) throws {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: sourceDirectory.path, isDirectory: &isDirectory)
        guard exists, isDirectory.boolValue else {
            throw ImportTransformError.sourceDirectoryMissing(sourceDirectory.path)
        }
    }

    /// The shared body of both `run` overloads: classify → write content/images → redirects →
    /// seed config → save report. `assetSnapshot`/`snapshotDirectory` are only ever read by
    /// ``AssetLocalizer`` inside `writeContent`.
    @discardableResult
    private static func runResolved(
        _ resolved: ResolvedContent, assetSnapshot: ImportSnapshot, downloadProblems: [ImportProblem] = [],
        snapshotDirectory: URL,
        sourceDirectory: URL, configDirectory: URL,
        now: Date, onStep: @Sendable (ImportStep) -> Void
    ) throws -> ImportReport {
        let assetSnapshot = assetSnapshot.indexed()
        onStep(.classifying(itemCount: resolved.items.count))
        let all = ContentClassifier.classify(resolved, now: now)
        let classified = all.filter { !$0.isLeftOut }

        var writeProblems = downloadProblems
        let written = writeContent(
            classified, snapshot: assetSnapshot, snapshotDirectory: snapshotDirectory,
            sourceDirectory: sourceDirectory, now: now,
            writeProblems: &writeProblems, onStep: onStep)

        // A draft has no address yet that an old link could open.
        let redirectEntries = RedirectsEmitter.entries(
            for: classified.filter { !$0.item.hadPassword },
            keeping: (written.images + written.files).map { String($0.dropFirst("public".count)) })
        onStep(.writingRedirects(count: redirectEntries.count))
        writeRedirects(redirectEntries, sourceDirectory: sourceDirectory,
                       writeProblems: &writeProblems, onStep: onStep)

        let seeds = ImportSiteConfig.seeds(fromHomepage: resolved.homepage)
        onStep(.seedingConfig)
        writeSiteConfig(seeds, sourceDirectory: sourceDirectory,
                        writeProblems: &writeProblems, onStep: onStep)

        let plan = ImportPlanBuilder.plan(resolved: resolved, classified: classified, seeds: seeds)
        var report = ImportReport(plan: plan, writtenPaths: written.paths,
                                  installedImagePaths: written.images,
                                  redirects: redirectEntries, writeProblems: writeProblems)
        if !written.files.isEmpty { report.installedFilePaths = written.files }
        if written.picturesMadeSmaller > 0 { report.picturesMadeSmaller = written.picturesMadeSmaller }
        let drafts = classified.filter {
            $0.item.hadPassword && written.paths.contains(ImportEmitter.emission(for: $0, now: now).relativePath)
        }
        if !drafts.isEmpty { report.passwordDrafts = drafts.map(name(of:)) }
        let leftOut = all.filter(\.isLeftOut)
        if !leftOut.isEmpty { report.passwordItemsLeftOut = leftOut.map(name(of:)) }

        onStep(.savingReport)
        try report.save(to: configDirectory)
        return report
    }

    /// What the import summary calls an item: its title, or its old address without one.
    private static func name(of classified: ClassifiedItem) -> String {
        let title = classified.item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? classified.item.sourceURL : title
    }

    /// Localizes and writes every classified item's content file, in order.
    ///
    /// For each item: localizes its referenced images (``AssetLocalizer``) into `public/images/`
    /// under `sourceDirectory`, renders the localized item (``ImportEmitter``), then writes the
    /// result to `sourceDirectory`, creating any missing intermediate directories. A localization
    /// problem or a write failure is appended to `writeProblems` and reported as `.warning`
    /// through `onStep`; the item is otherwise skipped and the loop continues.
    ///
    /// - Parameters:
    ///   - classified: The classified items to localize, render, and write, in the order they
    ///     should be written.
    ///   - snapshot: The crawled site snapshot, forwarded to ``AssetLocalizer`` to resolve
    ///     captured assets.
    ///   - snapshotDirectory: The directory `snapshot`'s captured asset bytes live under.
    ///   - sourceDirectory: The destination site's `Source/` directory.
    ///   - now: The deterministic fallback clock for undated frontmatter.
    ///   - writeProblems: Accumulates one ``ImportProblem`` per localization or write failure.
    ///   - onStep: Called with `.warning` for each problem as it's recorded.
    /// - Returns: The site-relative paths of every content file, image and other file that was written,
    ///   in processing order, and how many pictures were made smaller.
    private static func writeContent(
        _ classified: [ClassifiedItem], snapshot: ImportSnapshot, snapshotDirectory: URL,
        sourceDirectory: URL, now: Date, writeProblems: inout [ImportProblem],
        onStep: @Sendable (ImportStep) -> Void
    ) -> (paths: [String], images: [String], files: [String], picturesMadeSmaller: Int) {
        onStep(.writingContent(fileCount: classified.count))
        let totalImageCount = classified.reduce(0) { $0 + $1.item.images.count }
        onStep(.localizingAssets(imageCount: totalImageCount))

        var writtenPaths: [String] = []
        var installedImagePaths: [String] = []
        var installedFilePaths: [String] = []
        var picturesMadeSmaller = 0
        // What failed already has its reason.
        let reported = Set(writeProblems.map(\.sourceURL))
        let newAddresses = ImportedLinks(classified, siteURL: snapshot.siteURL)

        for classifiedItem in classified {
            let slug = itemSlug(for: classifiedItem.destination)
            let localized = AssetLocalizer.localize(
                markdown: classifiedItem.item.markdown, imageURLs: classifiedItem.item.images,
                itemSlug: slug, snapshot: snapshot, snapshotDirectory: snapshotDirectory,
                siteDirectory: sourceDirectory)
            installedImagePaths.append(contentsOf: localized.installedPaths)
            picturesMadeSmaller += localized.madeSmaller
            let withFiles = AssetLocalizer.localizeFiles(
                markdown: localized.markdown, files: classifiedItem.item.files, siteURL: snapshot.siteURL,
                snapshot: snapshot, snapshotDirectory: snapshotDirectory, siteDirectory: sourceDirectory)
            for path in withFiles.installedPaths where !installedFilePaths.contains(path) { installedFilePaths.append(path) }
            for problem in localized.problems + withFiles.problems where !reported.contains(problem.sourceURL) {
                writeProblems.append(problem)
                onStep(.warning(problem.message))
            }

            var localizedItem = classifiedItem.item
            localizedItem.markdown = newAddresses.rewriting(withFiles.markdown)
            // The body isn't the only place an image URL reaches the emitted file: `photos` builds
            // its required `image:` from the item's `.photo` hint and `bookmarks` its optional one
            // from `images.first`. Both go through frontmatter, which `AssetLocalizer` never sees,
            // so apply the same URL → served-path mapping here. An image that was refused isn't in
            // the mapping and keeps its remote URL — already reported as an `ImportProblem` above,
            // so it stays visible rather than being silently rewritten to a file that isn't there.
            localizedItem.images = localizedItem.images.map { localized.localizedURLs[$0] ?? $0 }
            if case .photo(let image, let alt) = localizedItem.hint, let localPath = localized.localizedURLs[image] {
                localizedItem.hint = .photo(image: localPath, alt: alt)
            }
            let localizedClassified = ClassifiedItem(item: localizedItem, destination: classifiedItem.destination)
            let emission = ImportEmitter.emission(for: localizedClassified, now: now)
            let fileURL = sourceDirectory.appendingPathComponent(emission.relativePath)

            do {
                try FileManager.default.createDirectory(
                    at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try emission.contents.write(to: fileURL, atomically: true, encoding: .utf8)
                writtenPaths.append(emission.relativePath)
                if case .page = classifiedItem.destination {
                    // The template's own page at this address, such as About. Astro can't build two.
                    try? FileManager.default.removeItem(at: fileURL.deletingPathExtension().appendingPathExtension("astro"))
                }
            } catch {
                let message = "Could not write \(emission.relativePath): \(error.localizedDescription)"
                writeProblems.append(ImportProblem(
                    sourceURL: classifiedItem.item.sourceURL, message: message, kind: .postNotSaved))
                onStep(.warning(message))
            }
        }

        return (writtenPaths, installedImagePaths, installedFilePaths, picturesMadeSmaller)
    }

    /// Merges `entries` into `sourceDirectory/redirects.json`.
    ///
    /// An *absent* file starts from an empty redirect set (`[]`) — the template's own scaffold
    /// ships one, but a defensive fallback keeps this robust if that assumption is ever violated.
    /// An *existing but unreadable* file is a different case entirely and is never treated as
    /// empty: doing so would overwrite the owner's redirects — the ones keeping their old inbound
    /// links alive — with only this import's entries, destroying data the app couldn't read but
    /// could still see was there. That case records an ``ImportProblem``, reports `.warning`, and
    /// leaves the file untouched. A merge or write failure is handled the same way.
    ///
    /// - Parameters:
    ///   - entries: The redirects computed for this run (``RedirectsEmitter/entries(for:keeping:)``).
    ///   - sourceDirectory: The destination site's `Source/` directory.
    ///   - writeProblems: Accumulates one ``ImportProblem`` if the file is unreadable, or if the
    ///     merge or write fails.
    ///   - onStep: Called with `.warning` if a problem is recorded.
    private static func writeRedirects(
        _ entries: [RedirectEntry], sourceDirectory: URL,
        writeProblems: inout [ImportProblem], onStep: @Sendable (ImportStep) -> Void
    ) {
        let redirectsURL = sourceDirectory.appendingPathComponent("redirects.json")
        let existingJSON: String
        if FileManager.default.fileExists(atPath: redirectsURL.path) {
            do {
                existingJSON = try String(contentsOf: redirectsURL, encoding: .utf8)
            } catch {
                let message = "Could not read redirects.json, so it was left unchanged: "
                    + error.localizedDescription
                writeProblems.append(ImportProblem(sourceURL: redirectsURL.path, message: message, kind: .redirectsNotSaved))
                onStep(.warning(message))
                return
            }
        } else {
            existingJSON = "[]"
        }

        do {
            let merged = try RedirectsEmitter.merge(existingJSON: existingJSON, adding: entries)
            try merged.write(to: redirectsURL, atomically: true, encoding: .utf8)
        } catch {
            let message = "Could not update redirects.json: \(error.localizedDescription)"
            writeProblems.append(ImportProblem(sourceURL: redirectsURL.path, message: message, kind: .redirectsNotSaved))
            onStep(.warning(message))
        }
    }

    /// Applies homepage-derived `seeds` to `sourceDirectory/.site-config`, creating the file if
    /// the scaffold hasn't (an absent file reads as empty text, and ``ImportSiteConfig/apply``
    /// appends every seeded key to it). A write failure is appended to `writeProblems` and
    /// reported as `.warning`.
    /// - Parameters:
    ///   - seeds: The homepage-derived seed values to apply.
    ///   - sourceDirectory: The destination site's `Source/` directory.
    ///   - writeProblems: Accumulates one ``ImportProblem`` if the write fails.
    ///   - onStep: Called with `.warning` if a problem is recorded.
    private static func writeSiteConfig(
        _ seeds: SiteConfigSeeds, sourceDirectory: URL,
        writeProblems: inout [ImportProblem], onStep: @Sendable (ImportStep) -> Void
    ) {
        do {
            try SiteConfigFile.update(in: sourceDirectory) { $0 = ImportSiteConfig.apply(seeds, toConfigText: $0) }
        } catch {
            let configURL = sourceDirectory.appendingPathComponent(".site-config")
            let message = "Could not write .site-config: \(error.localizedDescription)"
            writeProblems.append(ImportProblem(sourceURL: configURL.path, message: message, kind: .settingsNotSaved))
            onStep(.warning(message))
        }
    }

    /// The slug ``AssetLocalizer`` should use as an installed image's filename prefix for an
    /// item bound for `destination`: a collection entry's own slug, or a page's route reduced to
    /// a single slug-safe token via ``ContentScaffold/slugify(_:)`` (e.g. `/about` → `about`).
    private static func itemSlug(for destination: ImportDestination) -> String {
        switch destination {
        case .collection(_, let slug):
            return slug
        case .page(let route):
            return ContentScaffold.slugify(route)
        }
    }
}
