import Foundation

/// Rewrites remote image URLs captured during import into local, first-party `/images/…` paths
/// (#1615).
///
/// The imported site's strict CSP (see `PreDeployCheck`) blocks remote image origins by default,
/// so an untouched `https://original-site.example/photo.jpg` reference would render broken once
/// deployed. This installs the bytes ``ImportSnapshot`` already captured into the new site's
/// `public/images/` (via ``LinkImageAsset``) and rewrites the markdown to point at the local copy
/// instead.
public enum AssetLocalizer {
    /// What ``standardPreparation`` made of a picture.
    public enum PreparedPicture: Sendable, Equatable {
        /// The bytes to write, and whether the picture was larger before.
        case ready(Data, madeSmaller: Bool)
        /// The picture can't be in the new site.
        case refused(String)
    }

    /// Makes a picture ready for the web as a picture that the owner drops on a page (``ImageOptimizer``):
    /// not larger than a screen needs, in a format that browsers show, and without the place where it was
    /// taken. An animated picture stays as it is. Only Apple's systems can change a picture.
    public static let standardPreparation: @Sendable (Data) -> PreparedPicture = { bytes in
        #if canImport(Darwin)
        switch ImageOptimizer.optimise(bytes) {
        case .optimised(let result):
            let smaller = result.changes.contains { if case .downscaled = $0 { true } else { false } }
            return .ready(result.data, madeSmaller: smaller)
        case .unchanged, .failed: return .ready(bytes, madeSmaller: false)
        case .locationNotRemoved(let reason): return .refused(reason)
        }
        #else
        return .ready(bytes, madeSmaller: false)
        #endif
    }

    /// Rewrites remote image URLs in `markdown` to local `/images/…` paths, installing the
    /// captured bytes into the site's `public/images/`. Unmatched or refused images keep
    /// their remote URL and gain a problem entry (the strict CSP will block them at runtime).
    ///
    /// - Parameters:
    ///   - markdown: The item's Markdown body, containing zero or more occurrences of each URL in
    ///     `imageURLs`.
    ///   - imageURLs: The image URLs referenced by `markdown`, in the order they should be
    ///     numbered — each becomes slug `"<itemSlug>-<n>"` (1-based) on success.
    ///   - itemSlug: The importing item's slug, used as the installed image's filename prefix.
    ///   - snapshot: The crawl snapshot, used to resolve each URL to its captured asset record.
    ///   - snapshotDirectory: The directory the snapshot's asset bytes live under; each asset's
    ///     `relativePath` is relative to this.
    ///   - siteDirectory: The destination site's `Source/` directory, where `public/images/` is
    ///     created if needed.
    ///   - prepare: Makes each picture ready for the web.
    /// - Returns: The rewritten markdown, the site-relative paths of every image actually
    ///   installed (in `imageURLs` order), the remote-URL → served-path mapping for those same
    ///   images, how many of them were made smaller, and one ``ImportProblem`` per URL that was refused or couldn't be resolved.
    ///
    ///   `localizedURLs` exists because Markdown isn't the only place an imported image URL
    ///   lands: the `photos` collection's `image:` frontmatter field and the `bookmarks`
    ///   collection's come from ``ImportItem``'s hint and `images` list, not from the body. Those
    ///   callers need the same rewrite applied to a value that was never part of `markdown`, and
    ///   a mapping is the honest seam for that — the alternative, re-running the body rewrite
    ///   over a synthetic one-line string, would silently return the value unchanged whenever the
    ///   image was refused, which is exactly the case that has to stay visible.
    public static func localize(
        markdown: String, imageURLs: [String], itemSlug: String,
        snapshot: ImportSnapshot, snapshotDirectory: URL, siteDirectory: URL,
        prepare: (Data) -> PreparedPicture = standardPreparation
    ) -> (markdown: String, installedPaths: [String], localizedURLs: [String: String],
          madeSmaller: Int, problems: [ImportProblem]) {
        var rewritten = markdown
        var installedPaths: [String] = []
        var localizedURLs: [String: String] = [:]
        var problems: [ImportProblem] = []
        var processedURLs: Set<String> = []
        var madeSmaller = 0

        for (index, url) in imageURLs.enumerated() {
            // A duplicate URL later in the list would otherwise re-install the same bytes under
            // a new slug and leave the returned mapping/installedPaths inconsistent with what the
            // markdown actually references (which was already rewritten by the first occurrence).
            // The first occurrence — success or refusal — wins; every later duplicate is a no-op.
            guard processedURLs.insert(url).inserted else { continue }

            let n = index + 1

            func refuse(_ reason: String) {
                problems.append(ImportProblem(
                    sourceURL: url, message: "Image could not be imported: \(reason)", kind: .imageNotCopied))
            }

            guard let asset = snapshot.asset(forURL: url) else {
                refuse("no captured asset for this URL")
                continue
            }
            let assetFile = snapshotDirectory.appendingPathComponent(asset.relativePath)
            guard let original = try? Data(contentsOf: assetFile) else {
                refuse("captured file is unreadable")
                continue
            }
            let bytes: Data
            let isSmaller: Bool
            // An SVG is text, and nothing makes it smaller. It can hold a script, so only its drawing comes over.
            let drawing = SniffedFileType(sniffing: original) == nil ? try? SVGCleaner.clean(original).document : nil
            switch drawing.map({ .ready(Data($0.source.utf8), madeSmaller: false) }) ?? prepare(original) {
            case .ready(let data, let smaller): (bytes, isSmaller) = (data, smaller)
            case .refused(let reason):
                refuse(reason)
                continue
            }
            guard bytes.count <= ImportedFile.maximumBytes else {
                refuse("image exceeds the \(ImportedFile.maximumBytes)-byte limit")
                continue
            }
            guard let format = drawing == nil ? LinkImageAsset.format(sniffing: bytes) : .svg else {
                refuse("unrecognized or unsupported image format")
                continue
            }

            let slug = "\(itemSlug)-\(n)"
            guard let installedPath = try? LinkImageAsset.install(
                bytes: bytes, format: format, slug: slug, siteDirectory: siteDirectory
            ) else {
                refuse("could not write the image into the site")
                continue
            }

            installedPaths.append(installedPath)
            if isSmaller { madeSmaller += 1 }
            let publicPath = LinkImageAsset.publicURLPath(slug: slug, format: format)
            localizedURLs[url] = publicPath
            rewritten = Self.replacingURL(url, in: rewritten, with: publicPath)
        }

        return (rewritten, installedPaths, localizedURLs, madeSmaller, problems)
    }

    /// Writes the files that `markdown` has links to into the site, and changes the links. A link to a
    /// file that can't come over still opens the old site, and gets one ``ImportProblem``.
    ///
    /// - Parameters:
    ///   - markdown: The item's Markdown body.
    ///   - files: The addresses of the files (``ImportItem/files``).
    ///   - siteURL: The address of the old site.
    ///   - snapshot: Has the record of each downloaded file.
    ///   - snapshotDirectory: The directory of the downloaded files.
    ///   - siteDirectory: The destination site's `Source/` directory.
    /// - Returns: The changed text, the site-relative paths of the files, and the problems.
    public static func localizeFiles(
        markdown: String, files: [String], siteURL: String?,
        snapshot: ImportSnapshot, snapshotDirectory: URL, siteDirectory: URL
    ) -> (markdown: String, installedPaths: [String], problems: [ImportProblem]) {
        var rewritten = markdown
        var installedPaths: [String] = []
        var problems: [ImportProblem] = []
        for url in files {
            do {
                guard ImportedFile.canComeOver(url) else { throw ImportedFile.Refusal.kind }
                guard let asset = snapshot.asset(forURL: url),
                      let bytes = try? Data(contentsOf: snapshotDirectory.appendingPathComponent(asset.relativePath))
                else { throw ImportedFile.Refusal(reason: "it wasn't downloaded") }
                let installed = try ImportedFile.install(bytes, from: url, siteURL: siteURL, siteDirectory: siteDirectory)
                installedPaths.append(installed.path)
                rewritten = replacingURL(url, in: rewritten, with: installed.address)
            } catch {
                problems.append(ImportProblem(
                    sourceURL: url, message: "File could not be imported: \(error.localizedDescription)", kind: .fileNotCopied))
            }
        }
        return (rewritten, installedPaths, problems)
    }

    /// Replaces every occurrence of `url` in `markdown` with `replacement`, but only where `url`
    /// isn't immediately adjacent to another URL-continuing character on either side.
    ///
    /// A plain `replacingOccurrences(of:with:)` would treat `url` as a bare substring match, so
    /// replacing `https://e.com/photo.jpg` would also corrupt a longer, distinct reference like
    /// `https://e.com/photo.jpg?v=2` mid-string — silently smuggling an unvalidated URL fragment
    /// (`?v=2`) past the refusal path this function exists to enforce. That's the right boundary,
    /// guarded by a negative lookahead over the characters a URL can continue with
    /// (`[A-Za-z0-9?&=%._~/-]`). The same corruption can happen on the left: `url` appearing as
    /// the *suffix* of a longer token, e.g. a tracking link `https://a.example/hit?dest=<url>`,
    /// would otherwise get its outer URL mangled too. A symmetric negative lookbehind over the
    /// same character class guards that side, keeping replace-ALL semantics for exact,
    /// standalone matches (including ones directly preceded by Markdown syntax like `(` or `]`,
    /// which aren't in the class) while leaving both longer and embedded URLs untouched.
    private static func replacingURL(_ url: String, in markdown: String, with replacement: String) -> String {
        let pattern = "(?<![A-Za-z0-9?&=%._~/-])" + NSRegularExpression.escapedPattern(for: url)
            + "(?![A-Za-z0-9?&=%._~/-])"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return markdown }
        let template = NSRegularExpression.escapedTemplate(for: replacement)
        let range = NSRange(markdown.startIndex..<markdown.endIndex, in: markdown)
        return regex.stringByReplacingMatches(in: markdown, range: range, withTemplate: template)
    }
}
