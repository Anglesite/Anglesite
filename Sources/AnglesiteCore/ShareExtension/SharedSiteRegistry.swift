import Foundation

/// One entry in the share-extension-visible site manifest — the trimmed subset of
/// `SiteStore.Site` a share extension needs to list sites and resolve folder access (#1450).
public struct SharedSite: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let bookmarkData: Data
    public let lastSeen: Date

    public init(id: String, name: String, bookmarkData: Data, lastSeen: Date) {
        self.id = id
        self.name = name
        self.bookmarkData = bookmarkData
        self.lastSeen = lastSeen
    }
}

/// Publishes/reads the share-extension site manifest, a single JSON file in the App Group
/// container. The main app calls `publish` whenever `SiteStore` persists; the share extension —
/// a separate sandboxed process with no visibility into the main app's own container — calls
/// `read` to list sites and resolve a chosen site's bookmark.
///
/// Deliberately dumb: no actor, no caching — every operation is a single file read/write against
/// an injected directory URL, so tests exercise it against a plain temp directory with no App
/// Group entitlement required.
public enum SharedSiteRegistry {
    private static let manifestFilename = "shared-sites.json"

    /// Best-effort publish, most-recently-seen first (mirrors `SiteStore`'s own MRU order, so the
    /// extension's default site pick matches the app's). Never throws: a write failure (e.g. the
    /// App Group container is unavailable, as on every ad-hoc Debug build with no real Team) just
    /// means the extension has nothing to list, not a broken app.
    public static func publish(_ sites: [SharedSite], to directory: URL, fileManager: FileManager = .default) {
        do {
            try manifestStore(in: directory, fileManager: fileManager)
                .save(sites.sorted { $0.lastSeen > $1.lastSeen })
        } catch {
            // Best-effort (#1450, mirrors LinkPostImageCapture's rule): sharing is a bonus
            // feature, never a reason to fail whatever bookmark mutation triggered this publish.
        }
    }

    /// Reads the manifest. Empty array (never throws) when the file is absent or unreadable — the
    /// extension shows "no sites" rather than crashing when the app hasn't published yet, or the
    /// App Group isn't provisioned.
    public static func read(from directory: URL, fileManager: FileManager = .default) -> [SharedSite] {
        manifestStore(in: directory, fileManager: fileManager).loadOrDefault([])
    }

    /// The manifest file in `directory`. It has always been written compact with sorted keys
    /// (#2541), so it passes `[.sortedKeys]` instead of `CodableFileStore.json`'s pretty-printed
    /// default; ISO 8601 dates match the default.
    private static func manifestStore(in directory: URL, fileManager: FileManager) -> CodableFileStore<[SharedSite]> {
        .json(
            fileURL: directory.appendingPathComponent(manifestFilename),
            fileManager: fileManager,
            outputFormatting: [.sortedKeys]
        )
    }
}
