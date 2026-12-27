import Foundation

/// Reads/writes `Config/dependency-baseline.json` — a flat package-name ->
/// version-range snapshot of the template's `package.json` at the moment a site
/// was scaffolded or last synced. This is app-owned state, never committed to the site's git repo
/// (`Config/` is outside `Source/` — see the `.anglesite` package model).
public enum DependencyBaseline {
    /// The baseline's file name inside a site's `Config/` directory — exposed so scaffolding,
    /// import, and tests all point at the same file instead of re-hardcoding the name.
    public static let filename = "dependency-baseline.json"

    /// The entry that records an `overrides` key (#2673), in the same flat map as the packages. No
    /// package can have this name: npm allows a `/` only after an `@scope`. An app version from
    /// before #2673 looks up package names only, so it ignores these entries.
    static func key(forOverride key: String) -> String { "overrides/\(key)" }

    /// The entry that records an update (#1440) or an addition (#2776) that was held back, with the
    /// range it was held at, so that ``DependencySyncChecker`` reports it once and not at each open.
    /// No package can have this name either.
    static func key(forHeldOffer name: String) -> String { "held/\(name)" }

    /// `packages`, plus an entry for each of `overrides`, so that one the owner removes later isn't
    /// added again.
    ///
    /// - Parameters:
    ///   - packages: Package name → version range.
    ///   - overrides: The `overrides` the site's `package.json` has now.
    /// - Returns: The map to hand to ``save(_:to:)``.
    static func recording(
        _ overrides: [String: DependencyOverride], in packages: [String: String]
    ) -> [String: String] {
        overrides.reduce(into: packages) { $0[key(forOverride: $1.key)] = $1.value.ownRange ?? "" }
    }

    /// `nil` (not a throw) when the file is absent or unreadable — that's the
    /// normal "no baseline yet" case the 3-way diff's legacy fallback handles.
    public static func load(from configDirectory: URL) -> [String: String]? {
        try? fileStore(in: configDirectory).load()
    }

    /// Atomically replaces the baseline with `packages`. Written at scaffold time and again by
    /// ``DependencySyncApplier`` after an accepted update, so the *next* 3-way diff treats the
    /// just-applied ranges as "never touched by the user" rather than re-offering them. Throws
    /// if `configDirectory` is missing rather than recreating it.
    public static func save(_ packages: [String: String], to configDirectory: URL) throws {
        try fileStore(in: configDirectory).saveIntoExistingDirectory(packages)
    }

    /// The baseline file, written compact with unsorted keys as a plain `JSONEncoder()` always
    /// wrote it (#2541). It holds no dates.
    private static func fileStore(in configDirectory: URL) -> CodableFileStore<[String: String]> {
        .json(fileURL: configDirectory.appendingPathComponent(filename), outputFormatting: [])
    }
}
