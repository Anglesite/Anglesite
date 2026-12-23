import Foundation

/// One value in a `package.json`'s `overrides` object. npm allows a version range, or an object
/// that scopes further overrides to what one package installs.
public enum DependencyOverride: Sendable, Equatable {
    /// A version range, or a `$name` reference to the range the project itself declares for `name`.
    case range(String)
    /// Overrides that apply only inside the package this value belongs to. The key `.` holds the
    /// range for that package itself.
    case nested([String: DependencyOverride])

    /// Reads one value of a parsed `overrides` object.
    ///
    /// - Parameter json: The value as `JSONSerialization` returns it.
    /// - Returns: `nil` when the value, or anything inside it, is neither a string nor an object:
    ///   there is nothing safe to copy from it.
    init?(json: Any) {
        if let range = json as? String {
            self = .range(range)
        } else if let object = json as? [String: Any] {
            var entries: [String: DependencyOverride] = [:]
            for (key, value) in object {
                guard let entry = DependencyOverride(json: value) else { return nil }
                entries[key] = entry
            }
            self = .nested(entries)
        } else {
            return nil
        }
    }

    /// The range this override sets for the package it is keyed on, or `nil` when it changes only
    /// what that package installs.
    var ownRange: String? {
        switch self {
        case .range(let range): return range
        case .nested(let entries): return entries["."]?.ownRange
        }
    }

    /// Every package a `$name` reference points at, at any depth.
    var referencedNames: Set<String> {
        switch self {
        case .range(let range): return range.hasPrefix("$") ? [String(range.dropFirst())] : []
        case .nested(let entries): return entries.values.reduce(into: []) { $0.formUnion($1.referencedNames) }
        }
    }
}

/// One `overrides` entry the template has that the site does not (#2673).
public struct DependencyOverrideOffer: Sendable, Equatable {
    /// The key as npm writes it: a package name, with an optional version selector (`ws@8`).
    public let key: String
    public let value: DependencyOverride

    /// Memberwise initializer — offers are normally produced by
    /// ``DependencySync/overrideAdditions(site:baseline:template:declaredRanges:lockedRequirements:)``;
    /// this exists so tests (and previews) can construct them directly.
    ///
    /// - Parameters:
    ///   - key: The `overrides` key, exactly as the template writes it.
    ///   - value: What the template sets for it.
    public init(key: String, value: DependencyOverride) {
        self.key = key
        self.value = value
    }

    /// The package the entry is about: `key` without its version selector.
    public var packageName: String { Self.packageName(forKey: key) }

    /// Splits a version selector off an `overrides` key. A scoped name starts with an `@` of its
    /// own, so only a later one starts the selector.
    static func packageName(forKey key: String) -> String {
        guard let selector = key.dropFirst().firstIndex(of: "@") else { return key }
        return String(key[..<selector])
    }
}

extension DependencySync {
    /// The template's `overrides` the site needs (#2673). The template's packages only install
    /// together *with* its overrides: `@astroanimate/core` accepts no Astro newer than 6, for
    /// example, so adding that package to an Astro 7 site without the override makes every
    /// `npm install` fail, and the site can't be previewed.
    ///
    /// An override is left out when it could do harm or isn't wanted:
    /// - the site already overrides that package, under any selector: the owner's choice wins;
    /// - `baseline` shows the site had it before, so it was removed on purpose;
    /// - it refers (`$name`) to a package the site doesn't declare, or sets another range than the
    ///   site declares for the same package. npm refuses to install either (`EOVERRIDE`);
    /// - it would move a package that something installed needs to another major version.
    ///
    /// - Parameters:
    ///   - site: The site's current `overrides`.
    ///   - baseline: The site's ``DependencyBaseline``, or `nil` when it has none yet.
    ///   - template: The bundled template's `overrides`.
    ///   - declaredRanges: Every package the site declares itself, with its range, as it will be
    ///     *after* the offered bumps and additions.
    ///   - lockedRequirements: Package name → the ranges the packages in the site's lockfile ask
    ///     for, from ``DependencyPeerCheck/lockedRequirements(sourceDirectory:)``.
    /// - Returns: The overrides to add, sorted by key.
    public static func overrideAdditions(
        site: [String: DependencyOverride],
        baseline: [String: String]?,
        template: [String: DependencyOverride],
        declaredRanges: [String: String],
        lockedRequirements: [String: [String]] = [:]
    ) -> [DependencyOverrideOffer] {
        // An entry that equals the template's own isn't a choice the owner made, so it doesn't
        // keep out a second template entry for the same package (`undici@7` beside `undici@6`).
        let ownersPackages = Set(site.filter { template[$0.key] != $0.value }
            .map { DependencyOverrideOffer.packageName(forKey: $0.key) })

        return template.sorted { $0.key < $1.key }.compactMap { key, value in
            let offer = DependencyOverrideOffer(key: key, value: value)
            let name = offer.packageName
            guard site[key] == nil, !ownersPackages.contains(name),
                  baseline?[DependencyBaseline.key(forOverride: key)] == nil,
                  value.referencedNames.allSatisfy({ declaredRanges[$0] != nil })
            else { return nil }
            if let range = value.ownRange, range != "$\(name)" {
                if let declared = declaredRanges[name], declared != range { return nil }
                // A key with a selector only ever matches the versions it names.
                if key == name, movesToAnotherMajor(range, requirements: lockedRequirements[name] ?? []) { return nil }
            }
            return offer
        }
    }

    /// Whether forcing `range` gives at least one of `requirements` a major version it doesn't
    /// accept. A difference inside the same major is what the template's overrides are for: they
    /// lift an exact pin to a release with a security fix. Anything unparseable counts as
    /// accepted, matching ``DependencyPeerCheck``'s "never guess".
    private static func movesToAnotherMajor(_ range: String, requirements: [String]) -> Bool {
        guard let major = DependencyVersionComparator.numericComponents(range)?.first else { return false }
        return requirements.contains { requirement in
            guard DependencyPeerCheck.offeredRangeSatisfies(range, peerRange: requirement) == false else { return false }
            return requirement.components(separatedBy: "||").allSatisfy { alternative in
                guard let required = DependencyVersionComparator.numericComponents(alternative)?.first else { return false }
                return required != major
            }
        }
    }
}
