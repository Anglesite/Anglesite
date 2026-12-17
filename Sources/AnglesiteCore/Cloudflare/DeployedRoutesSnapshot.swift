import Foundation

/// Reads/writes `Config/last-deployed-routes.json` — the route set published by the most recent
/// successful deploy. App-owned state (never committed to the site's git repo, matching
/// `DependencyBaseline`'s precedent), used solely as the "previous" side of
/// `RouteCoverageScanner`'s diff.
public enum DeployedRoutesSnapshot {
    /// The snapshot's filename inside the package's `Config/` directory — public so tests and
    /// callers resolve the same path this type reads and writes.
    public static let filename = "last-deployed-routes.json"

    /// `nil` (not a throw) when the file is absent or unreadable — the normal "no prior deploy
    /// yet" case, which `RouteCoverageScanner` treats as "nothing to diff against."
    public static func load(from configDirectory: URL) -> [String]? {
        try? fileStore(in: configDirectory).load()
    }

    /// Writes the route set, deduplicated and sorted so identical route sets always produce
    /// byte-identical files (stable diffs), and atomically so a crash mid-write can't leave a
    /// torn snapshot for the next ``load(from:)`` to misread as "no prior deploy." Throws if
    /// `configDirectory` is missing rather than recreating it.
    public static func save(_ routes: [String], to configDirectory: URL) throws {
        try fileStore(in: configDirectory).saveIntoExistingDirectory(Array(Set(routes)).sorted())
    }

    /// The snapshot file, written compact (no pretty-printing) as a plain `JSONEncoder()` always
    /// wrote it, so existing files keep the same bytes (#2541). It holds no dates.
    private static func fileStore(in configDirectory: URL) -> CodableFileStore<[String]> {
        .json(fileURL: configDirectory.appendingPathComponent(filename), outputFormatting: [])
    }
}
