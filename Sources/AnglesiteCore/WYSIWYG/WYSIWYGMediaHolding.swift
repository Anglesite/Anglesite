import Foundation

/// Keeps media files the owner chose, then undid or replaced, out of the published site (#2366
/// review): everything in `public/` is deployed, so a file no page uses any more is moved into the
/// package's app-owned `Config/media-holding/` (never published, never in git), and moved back the
/// moment a page uses it again — Redo, or undoing a replacement. Undo is therefore one step that
/// covers both the prop change and the copy, and Redo never depends on the owner's original file
/// still being where it was.
///
/// Only paths the caller names are ever moved: the files this window's **Choose…** and drops
/// added, and sound or video files a **Choose…** replaced. Anything else in `public/` is the
/// owner's and is left alone.
public enum WYSIWYGMediaHolding {
    /// The folder under `Config/` that holds files no page uses.
    static let holdingFolderName = "media-holding"

    /// What ``WYSIWYGMediaHolding/reconcile(paths:siteDirectory:alsoReferenced:fileManager:logCenter:)`` did to one path.
    public enum Change: Equatable, Sendable {
        /// No page uses it: moved out of `public/` into holding.
        case heldBack(path: String)
        /// A page uses it again: moved back from holding into `public/`.
        case restored(path: String)

        /// The site path that moved.
        public var path: String {
            switch self { case .heldBack(let path), .restored(let path): path }
        }
    }

    /// Text files under `Source/src/` that can name a public file: pages, layouts, components,
    /// content entries, data and styles.
    static let scannedExtensions: Set<String> = [
        "astro", "md", "mdx", "mdoc", "markdoc", "html", "ts", "tsx", "js", "jsx", "mjs",
        "json", "yaml", "yml", "toml", "css",
    ]

    /// For each of `paths`: holds it back when no page uses it, or restores it when one does.
    ///
    /// "Uses" means the path appears in a text file under `Source/src/`, or in `alsoReferenced`
    /// — the open page's live block model, which can be ahead of the file on disk. A path that is
    /// in neither place and isn't in `public/` either is left as it is.
    ///
    /// Does nothing unless `siteDirectory` is a package's `Source/` (`Foo.anglesite/Source`):
    /// outside a package there is no `Config/` to hold files in, and deleting instead would lose
    /// what Redo needs.
    ///
    /// - Important: Synchronous file I/O that reads every text file under `src/`; call it off the
    ///   main actor.
    @discardableResult
    public static func reconcile(
        paths: Set<String>, siteDirectory: URL, alsoReferenced: Set<String> = [],
        fileManager: FileManager = .default, logCenter: LogCenter = .shared
    ) -> [Change] {
        guard !paths.isEmpty, let holding = holdingDirectory(siteDirectory: siteDirectory) else { return [] }
        let referenced = referencedPaths(among: paths, siteDirectory: siteDirectory, fileManager: fileManager)
            .union(paths.intersection(alsoReferenced))
        var changes: [Change] = []
        for path in paths.sorted() {
            // `resolve` refuses anything that leaves `public/` (`..`, another site), so the same
            // relative path is safe under the holding folder too.
            guard let published = WYSIWYGAssetLocator.resolve(src: path, siteDirectory: siteDirectory) else { continue }
            let publicRoot = siteDirectory.appendingPathComponent("public", isDirectory: true).standardizedFileURL.path
            let relative = String(published.path.dropFirst(publicRoot.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let heldURL = holding.appendingPathComponent(relative)
            let isPublished = fileManager.fileExists(atPath: published.path)
            let isHeld = fileManager.fileExists(atPath: heldURL.path)
            do {
                if referenced.contains(path), !isPublished, isHeld {
                    try fileManager.createDirectory(at: published.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fileManager.moveItem(at: heldURL, to: published)
                    changes.append(.restored(path: path))
                    log("\(path) is used on a page again — put it back in the site", stream: .stdout, to: logCenter)
                } else if !referenced.contains(path), isPublished {
                    try fileManager.createDirectory(at: heldURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if isHeld { try fileManager.removeItem(at: heldURL) }
                    try fileManager.moveItem(at: published, to: heldURL)
                    changes.append(.heldBack(path: path))
                    log("no page uses \(path) any more — moved it out of the published site", stream: .stdout, to: logCenter)
                }
            } catch {
                log("couldn't move \(path) in or out of the published site: \(error.localizedDescription)", stream: .stderr, to: logCenter)
            }
        }
        return changes
    }

    /// The name for new captions of the video at `videoPath`, such as `tour.vtt` for `/video/tour.mp4`.
    ///
    /// No file on the site or in holding has the name. Otherwise the new captions would take the place
    /// of older ones that Undo puts back.
    public static func newCaptionsFileName(
        forVideo videoPath: String, siteDirectory: URL, fileManager: FileManager = .default
    ) -> String {
        let (base, _) = WYSIWYGMediaAssetImporter.tidiedName((videoPath as NSString).lastPathComponent, fallback: "captions")
        let folder = WYSIWYGMediaFileKind.captions.publicSubdirectory
        let places = [siteDirectory.appendingPathComponent("public"), holdingDirectory(siteDirectory: siteDirectory)]
            .compactMap { $0?.appendingPathComponent(folder) }
        var counter = 1
        while true {
            let name = counter == 1 ? "\(base).vtt" : "\(base)-\(counter).vtt"
            if !places.contains(where: { fileManager.fileExists(atPath: $0.appendingPathComponent(name).path) }) { return name }
            counter += 1
        }
    }

    /// `Foo.anglesite/Config/media-holding/` for the package whose `Source/` is `siteDirectory`,
    /// or `nil` when `siteDirectory` isn't a package's `Source/`.
    static func holdingDirectory(siteDirectory: URL) -> URL? {
        let packageURL = siteDirectory.deletingLastPathComponent()
        guard siteDirectory.lastPathComponent == "Source", packageURL.pathExtension == "anglesite" else { return nil }
        return AnglesitePackage(url: packageURL).configURL.appendingPathComponent(holdingFolderName, isDirectory: true)
    }

    /// Which of `paths` appear in a text file under `Source/src/`.
    static func referencedPaths(among paths: Set<String>, siteDirectory: URL, fileManager: FileManager) -> Set<String> {
        let src = siteDirectory.appendingPathComponent("src", isDirectory: true)
        guard let enumerator = fileManager.enumerator(
            at: src, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        else { return [] }
        var found = Set<String>()
        for case let url as URL in enumerator {
            guard found.count < paths.count else { break }
            guard scannedExtensions.contains(url.pathExtension.lowercased()),
                  let text = try? String(contentsOf: url, encoding: .utf8)
            else { continue }
            for path in paths where !found.contains(path) && text.contains(path) {
                found.insert(path)
            }
        }
        return found
    }

    private static func log(_ text: String, stream: LogCenter.Stream, to logCenter: LogCenter) {
        Task { await logCenter.append(source: WYSIWYGMediaAssetImporter.logSource, stream: stream, text: text) }
    }
}
