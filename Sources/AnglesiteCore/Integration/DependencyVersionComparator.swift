import Foundation

/// Ordering-only comparison between two package.json version-range strings (e.g.
/// `"^6.4.8"`, `"~1.2.3"`, `">=3.9.9"`). Deliberately does not implement full semver
/// range-set matching (whether a range *matches* a version) — only whether one
/// range's leading version is greater than another's, which is all the
/// dependency-sync feature needs (spec §3).
public enum DependencyVersionComparator {
    /// Parses the leading `major.minor.patch` out of a range string, ignoring any
    /// prefix characters (`^`, `~`, `>=`, etc.) and any non-numeric suffix on the
    /// final component (pre-release tags like `-beta.1`). Returns `nil` when the
    /// string has no parseable leading numeric version at all (e.g. `"*"`,
    /// `"workspace:*"`, `"latest"`).
    static func numericComponents(_ range: String) -> [Int]? {
        let trimmed = range.drop { !$0.isNumber }
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        var components: [Int] = []
        for part in parts {
            let digits = part.prefix { $0.isNumber }
            guard !digits.isEmpty, let value = Int(digits) else { break }
            components.append(value)
        }
        return components.isEmpty ? nil : components
    }

    /// Splits the leading version of a range into its release part and its pre-release
    /// identifiers: `"^1.0.0-beta.18"` is `("^1.0.0", ["beta", "18"])`. The identifiers are empty
    /// for a release.
    private static func splitPreRelease(_ range: String) -> (release: String, preRelease: [Substring]) {
        let trimmed = range.drop { !$0.isNumber }
        let version = trimmed.prefix { !$0.isWhitespace && $0 != "+" }
        guard let dash = version.firstIndex(of: "-") else { return (String(version), []) }
        return (String(version[..<dash]), version[version.index(after: dash)...].split(separator: "."))
    }

    /// Returns `true` when `candidate` is a strictly newer version than `other`,
    /// `false` when strictly older or equal, `nil` when either side can't be
    /// parsed — callers must treat `nil` as "don't offer an update", never guess.
    ///
    /// A pre-release comes before the release it leads to, as in semver: `1.0.0-beta.9`, then
    /// `1.0.0-beta.18`, then `1.0.0`. The template pins its `@dwk` packages to such versions.
    public static func isNewer(_ candidate: String, than other: String) -> Bool? {
        let (candidateRelease, candidatePre) = splitPreRelease(candidate)
        let (otherRelease, otherPre) = splitPreRelease(other)
        guard let a = numericComponents(candidateRelease), let b = numericComponents(otherRelease) else { return nil }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        guard !candidatePre.isEmpty, !otherPre.isEmpty else { return candidatePre.isEmpty && !otherPre.isEmpty }
        for (x, y) in zip(candidatePre, otherPre) where x != y {
            switch (Int(x), Int(y)) {
            case let (x?, y?): return x > y
            case (nil, nil): return x > y
            // A numeric identifier comes before any other.
            case (_?, nil): return false
            case (nil, _?): return true
            }
        }
        return candidatePre.count > otherPre.count
    }
}
