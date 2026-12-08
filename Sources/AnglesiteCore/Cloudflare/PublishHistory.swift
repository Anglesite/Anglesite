import Foundation

/// One publish, as `Config/publish-history.json` records it (#2213, design doc §1:
/// `docs/specs/2026-12-01-going-back-to-an-earlier-published-version.md`).
public struct PublishHistoryEntry: Codable, Sendable, Equatable {
    /// How the publish started.
    public enum Origin: String, Codable, Sendable {
        /// Background publishing, after an edit.
        case edit
        /// The owner chose Publish Now.
        case manual
        /// Going back to an earlier version made this one (§3).
        case wentBack
    }

    /// The Cloudflare version this publish made.
    public var versionID: String
    /// The deployment that put it live.
    public var deploymentID: String
    /// The deployment's `created_on`.
    public var publishedAt: Date
    /// The commit the publish was built from (`PublishCheckout`), when known.
    public var sourceCommit: String?
    /// The pages (routes such as `/` or `/menu/`) whose content differs from the previous entry's,
    /// including pages added or removed. `nil` when there was nothing to compare against.
    public var changedPages: [String]?
    public var origin: Origin
    /// The `versionID` whose stored manifest holds this version's static files, or `nil` when none
    /// was recorded or verified (`assetManifest: none`). Its own `versionID` for an ordinary
    /// publish; the entry it `restoredFrom` for a `wentBack` one, which shares that manifest.
    public var assetManifest: String?
    /// `wentBack` only: the `versionID` of the entry gone back to.
    public var restoredFrom: String?

    public init(
        versionID: String,
        deploymentID: String,
        publishedAt: Date,
        sourceCommit: String? = nil,
        changedPages: [String]? = nil,
        origin: Origin,
        assetManifest: String? = nil,
        restoredFrom: String? = nil
    ) {
        self.versionID = versionID
        self.deploymentID = deploymentID
        self.publishedAt = publishedAt
        self.sourceCommit = sourceCommit
        self.changedPages = changedPages
        self.origin = origin
        self.assetManifest = assetManifest
        self.restoredFrom = restoredFrom
    }
}

/// One static file in an asset manifest: the hash and size Cloudflare keys it by. The shape
/// `scripts/asset-manifest.ts` prints and wrangler uploads.
public struct AssetManifestFile: Codable, Sendable, Hashable {
    public var hash: String
    public var size: Int

    public init(hash: String, size: Int) {
        self.hash = hash
        self.size = size
    }
}

/// A version's static files, keyed by path (`/about/index.html`).
public typealias AssetManifest = [String: AssetManifestFile]

/// The app's record of recent publishes and the static files each one served (#2213, design doc
/// §1). Cloudflare doesn't report an old version's files, so going back to one depends on this
/// copy.
///
/// Layout, all under the package's `Config/` (app-owned, never in git):
/// - `publish-history.json` — the entries, oldest first.
/// - `publish-manifests/<versionID>.json` — one per stored manifest: either the whole path → hash
///   map, or the changes from an earlier stored manifest (`base`). A full map is written every
///   ``fullManifestInterval``th manifest, so reading one never follows a long chain.
/// - `publish-manifests/files.json` — each distinct hash's size, stored once. A hash names the
///   file's content, so the same file published again costs nothing more.
///
/// The history keeps the ``maximumEntries`` most recent entries, the most Cloudflare lets a Worker
/// go back to. Trimming keeps every manifest a remaining entry needs (a `wentBack` entry shares
/// the manifest of the entry it restored), and rewrites one whose `base` would be dropped as a
/// full map.
public actor PublishHistoryStore {
    /// The history file, inside `Config/`.
    public static let filename = "publish-history.json"
    /// The manifest directory, inside `Config/`.
    public static let manifestsDirectoryName = "publish-manifests"
    /// Cloudflare keeps the 100 most recent versions available to go back to.
    public static let maximumEntries = 100
    /// Every this-many-th stored manifest is written whole rather than as changes.
    public static let fullManifestInterval = 20

    private struct HistoryFile: Codable {
        var version = 1
        var entries: [PublishHistoryEntry] = []
    }

    /// A stored manifest: `full`, or `set`/`removed` relative to the manifest stored as `base`.
    private struct StoredManifest: Codable, Equatable {
        var base: String?
        /// Distance from the nearest full map (0 for a full map).
        var depth: Int
        var full: [String: String]?
        var set: [String: String]?
        var removed: [String]?
    }

    private let configDirectory: URL
    private let fileManager: FileManager

    public init(configDirectory: URL, fileManager: FileManager = .default) {
        self.configDirectory = configDirectory
        self.fileManager = fileManager
    }

    private var historyURL: URL { configDirectory.appendingPathComponent(Self.filename) }
    private var manifestsURL: URL {
        configDirectory.appendingPathComponent(Self.manifestsDirectoryName, isDirectory: true)
    }
    private var sizesURL: URL { manifestsURL.appendingPathComponent("files.json") }
    private func manifestURL(_ key: String) -> URL { manifestsURL.appendingPathComponent("\(key).json") }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return try Self.decoder().decode(type, from: Data(contentsOf: url))
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encoder().encode(value).write(to: url, options: .atomic)
    }

    /// Every entry, oldest first. Empty when nothing has been recorded or the file can't be read.
    public func entries() -> [PublishHistoryEntry] {
        (try? read(HistoryFile.self, from: historyURL))?.entries ?? []
    }

    /// The static files `entry` served, or `nil` when it has no stored manifest or the manifest
    /// can't be read whole (a missing file, an unknown hash).
    public func manifest(for entry: PublishHistoryEntry) -> AssetManifest? {
        guard let key = entry.assetManifest,
              let paths = try? resolvePaths(key),
              let sizes = try? read([String: Int].self, from: sizesURL) ?? [:]
        else { return nil }
        var manifest: AssetManifest = [:]
        for (path, hash) in paths {
            guard let size = sizes[hash] else { return nil }
            manifest[path] = AssetManifestFile(hash: hash, size: size)
        }
        return manifest
    }

    /// Records a publish. With a `manifest`, stores it under the entry's `versionID` (unless the
    /// entry already points at another stored manifest, as a `wentBack` entry does) and fills in
    /// `changedPages` against the previous entry's manifest when the caller left it `nil`. Then
    /// trims the history to ``maximumEntries``.
    ///
    /// - Returns: The entry as recorded.
    @discardableResult
    public func append(_ entry: PublishHistoryEntry, manifest: AssetManifest? = nil) throws -> PublishHistoryEntry {
        var history = (try read(HistoryFile.self, from: historyURL)) ?? HistoryFile()
        var entry = entry
        let previous = history.entries.last
        if let manifest {
            if entry.assetManifest == nil || entry.assetManifest == entry.versionID {
                try store(manifest, as: entry.versionID, after: previous?.assetManifest)
                entry.assetManifest = entry.versionID
            }
            if entry.changedPages == nil, let previous, let before = self.manifest(for: previous) {
                entry.changedPages = Self.changedPages(from: before, to: manifest)
            }
        }
        let countBefore = history.entries.count
        history.entries.removeAll { $0.versionID == entry.versionID }
        let replaced = history.entries.count != countBefore
        history.entries.append(entry)
        if history.entries.count > Self.maximumEntries {
            history.entries.removeFirst(history.entries.count - Self.maximumEntries)
        }
        try write(history, to: historyURL)
        // Only dropping an entry can leave a manifest or size unused, so an ordinary publish
        // doesn't re-read every stored manifest.
        if replaced || history.entries.count < countBefore + 1 {
            try collectGarbage(keeping: history.entries)
        }
        return entry
    }

    // MARK: Manifest storage

    private func store(_ manifest: AssetManifest, as key: String, after baseKey: String?) throws {
        var sizes = try read([String: Int].self, from: sizesURL) ?? [:]
        var sizesChanged = false
        for file in manifest.values where sizes[file.hash] != file.size {
            sizes[file.hash] = file.size
            sizesChanged = true
        }
        if sizesChanged { try write(sizes, to: sizesURL) }

        let paths = manifest.mapValues(\.hash)
        var stored = StoredManifest(base: nil, depth: 0, full: paths)
        if let baseKey, baseKey != key,
           let base = try read(StoredManifest.self, from: manifestURL(baseKey)),
           base.depth + 1 < Self.fullManifestInterval,
           let basePaths = try? resolvePaths(baseKey) {
            let set = paths.filter { basePaths[$0.key] != $0.value }
            let removed = basePaths.keys.filter { paths[$0] == nil }.sorted()
            stored = StoredManifest(
                base: baseKey, depth: base.depth + 1, full: nil,
                set: set.isEmpty ? nil : set, removed: removed.isEmpty ? nil : removed)
        }
        try write(stored, to: manifestURL(key))
    }

    private func resolvePaths(_ key: String) throws -> [String: String] {
        var chain: [StoredManifest] = []
        var next: String? = key
        while let current = next {
            guard chain.count <= Self.fullManifestInterval,
                  let stored = try read(StoredManifest.self, from: manifestURL(current))
            else { throw CocoaError(.fileReadCorruptFile) }
            chain.append(stored)
            next = stored.full == nil ? stored.base : nil
        }
        guard var paths = chain.last?.full else { throw CocoaError(.fileReadCorruptFile) }
        for stored in chain.dropLast().reversed() {
            for path in stored.removed ?? [] { paths[path] = nil }
            for (path, hash) in stored.set ?? [:] { paths[path] = hash }
        }
        return paths
    }

    /// Deletes stored manifests and sizes no remaining entry needs. A kept manifest whose chain
    /// would lose a link is rewritten as a full map first.
    private func collectGarbage(keeping entries: [PublishHistoryEntry]) throws {
        let keep = Set(entries.compactMap(\.assetManifest))
        guard let files = try? fileManager.contentsOfDirectory(atPath: manifestsURL.path) else { return }
        let stored = Set(files.filter { $0.hasSuffix(".json") && $0 != "files.json" }.map { String($0.dropLast(5)) })

        for key in keep.sorted() where stored.contains(key) {
            var chain: [String] = []
            var next: String? = key
            while let current = next, let manifest = try read(StoredManifest.self, from: manifestURL(current)) {
                chain.append(current)
                next = manifest.full == nil ? manifest.base : nil
            }
            if chain.dropFirst().contains(where: { !keep.contains($0) }) {
                let paths = try resolvePaths(key)
                // Later manifests built on this one keep their depth; rewriting as full only
                // shortens their chains.
                try write(StoredManifest(base: nil, depth: 0, full: paths), to: manifestURL(key))
            }
        }

        var hashes = Set<String>()
        for key in stored {
            guard keep.contains(key) else {
                try? fileManager.removeItem(at: manifestURL(key))
                continue
            }
            if let paths = try? resolvePaths(key) { hashes.formUnion(paths.values) }
        }
        if var sizes = try read([String: Int].self, from: sizesURL) {
            let before = sizes.count
            sizes = sizes.filter { hashes.contains($0.key) }
            if sizes.count != before { try write(sizes, to: sizesURL) }
        }
    }

    // MARK: Changed pages

    /// The pages whose files differ between two manifests, as routes, sorted: an `.html` file
    /// added, removed or changed. `/index.html` is `/`, `/menu/index.html` is `/menu/`, and any
    /// other page keeps its path (`/404.html`).
    public static func changedPages(from before: AssetManifest, to after: AssetManifest) -> [String] {
        let paths = Set(before.keys).union(after.keys).filter { $0.lowercased().hasSuffix(".html") }
        return Set(paths.filter { before[$0]?.hash != after[$0]?.hash }.map(route(forPagePath:))).sorted()
    }

    /// The route a page file is served at.
    public static func route(forPagePath path: String) -> String {
        if path == "/index.html" { return "/" }
        if path.hasSuffix("/index.html") { return String(path.dropLast("index.html".count)) }
        return path
    }
}
