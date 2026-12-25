import Foundation

/// One package of the site standing in the way of a held-back offer. Either it is a foreign
/// (template-untracked) one, with the `peerDependencies` range it declares for the offered package,
/// or it is one that the offered package needs in another version than the site keeps (#2776).
public struct DependencyPeerBlocker: Sendable, Equatable {
    public let dependentName: String
    public let requiredRange: String

    /// Memberwise initializer — blockers are normally produced by
    /// ``DependencyPeerCheck/partition(updates:foreignPeerRequirements:)``; this exists so
    /// tests (and previews) can construct them directly.
    ///
    /// - Parameters:
    ///   - dependentName: The site's package.
    ///   - requiredRange: The `peerDependencies` range that the two of them don't meet.
    public init(dependentName: String, requiredRange: String) {
        self.dependentName = dependentName
        self.requiredRange = requiredRange
    }
}

/// A template bump withheld from auto-apply because one or more of the site's own
/// dependencies declare a `peerDependencies` range the offered version falls outside (#1440).
public struct DependencyHeldUpdate: Sendable, Equatable {
    public let offer: DependencyUpdateOffer
    /// The site's blocking packages, sorted by name for stable UI order. Never empty.
    public let blockers: [DependencyPeerBlocker]

    /// Memberwise initializer — held updates are normally produced by
    /// ``DependencyPeerCheck/partition(updates:foreignPeerRequirements:)``; this exists so
    /// tests (and previews) can construct them directly.
    ///
    /// - Parameters:
    ///   - offer: The withheld bump exactly as the template offered it.
    ///   - blockers: The foreign dependencies whose peer ranges exclude it.
    public init(offer: DependencyUpdateOffer, blockers: [DependencyPeerBlocker]) {
        self.offer = offer
        self.blockers = blockers
    }
}

/// A package of the template that was not added, because npm couldn't install it beside one or more
/// of the site's own (#2776).
public struct DependencyHeldAddition: Sendable, Equatable {
    public let offer: DependencyAdditionOffer
    /// The site's packages that it doesn't work with. Never empty.
    public let blockers: [DependencyPeerBlocker]

    /// Memberwise initializer — held additions are normally produced by
    /// ``DependencySyncChecker/check(sourceDirectory:configDirectory:templateDirectory:)``; this
    /// exists so tests (and previews) can construct them directly.
    ///
    /// - Parameters:
    ///   - offer: The addition exactly as the template offered it.
    ///   - blockers: The site's packages that it doesn't work with.
    public init(offer: DependencyAdditionOffer, blockers: [DependencyPeerBlocker]) {
        self.offer = offer
        self.blockers = blockers
    }
}

/// Pre-checks template bump offers against the `peerDependencies` ranges of the site's own
/// *foreign* dependencies — packages present in the site's `package.json` that the template
/// doesn't track (#1440). Deliberately not a dependency-graph resolver: only the direct
/// peer ranges those foreign packages declare are consulted, and anything unparseable
/// degrades to "don't hold" (never guess, matching `DependencyVersionComparator`'s
/// contract) — the post-apply install (whose failure `DependencyInstallFailureScanner`
/// surfaces) is the backstop for what this check can't read.
public enum DependencyPeerCheck {
    /// Splits `updates` into offers safe to auto-apply and offers held for the owner
    /// because a foreign dependency's declared peer range excludes them.
    ///
    /// - Parameters:
    ///   - updates: The bump offers `DependencySync.diff` produced.
    ///   - foreignPeerRequirements: Foreign-dependency name → its `peerDependencies` map,
    ///     as returned by ``foreignPeerRequirements(sourceDirectory:untrackedDependencyNames:configDirectory:)``.
    /// - Returns: The offers that passed every peer check (`allowed`) and the ones a
    ///   blocker excludes (`held`), each with its full blocker list.
    public static func partition(
        updates: [DependencyUpdateOffer],
        foreignPeerRequirements: [String: [String: String]]
    ) -> (allowed: [DependencyUpdateOffer], held: [DependencyHeldUpdate]) {
        var allowed: [DependencyUpdateOffer] = []
        var held: [DependencyHeldUpdate] = []
        for offer in updates {
            var blockers: [DependencyPeerBlocker] = []
            for (dependentName, peers) in foreignPeerRequirements.sorted(by: { $0.key < $1.key }) {
                guard let requiredRange = peers[offer.name] else { continue }
                // Only an affirmative "the offered range violates this peer range" holds the
                // offer — `nil` (unparseable either side) must never block a legitimate update.
                if offeredRangeSatisfies(offer.offeredRange, peerRange: requiredRange) == false {
                    blockers.append(DependencyPeerBlocker(dependentName: dependentName, requiredRange: requiredRange))
                }
            }
            if blockers.isEmpty {
                allowed.append(offer)
            } else {
                held.append(DependencyHeldUpdate(offer: offer, blockers: blockers))
            }
        }
        return (allowed: allowed, held: held)
    }

    /// Whether the version the offered range would install at minimum (its floor — e.g.
    /// `^7.1.3` → `7.1.3`) satisfies `peerRange`. Checking the floor, not full range
    /// intersection, is deliberate scope (#1440): the floor is what a fresh
    /// `npm install` of the offered range will actually pick, and full range-set
    /// intersection is the dependency-resolver territory this feature stays out of.
    /// `nil` when either side can't be parsed — callers must treat `nil` as "don't
    /// hold", never guess.
    static func offeredRangeSatisfies(_ offeredRange: String, peerRange: String) -> Bool? {
        // A disjunctive offered range has no single floor worth reasoning about.
        guard !offeredRange.contains("||") else { return nil }
        guard let components = DependencyVersionComparator.numericComponents(offeredRange) else { return nil }
        let floor = padded(components)
        return satisfies(floor, range: peerRange)
    }

    /// Whether npm can pick a version that is in both ranges. Unlike
    /// ``offeredRangeSatisfies(_:peerRange:)`` this looks at all of `range`, because one that the
    /// site declares can start far below what npm installs: `^7.0.0` does meet `^7.2.0`.
    ///
    /// - Returns: `nil` when either side can't be read, or `range` has no upper end (`>=5`,
    ///   `latest`). Callers must treat it as "don't hold", never guess.
    static func canMeet(_ range: String, peerRange: String) -> Bool? {
        let range = joiningOperators(range), peerRange = joiningOperators(peerRange)
        guard let (low, high) = bounds(of: range) else { return nil }
        // Two ranges meet where one of them starts, so only those versions need a look.
        var starts = [low]
        for token in peerRange.split(whereSeparator: { " |".contains($0) }) {
            guard let start = parsePartial(String(token.drop { "^~<>=".contains($0) }))?.triple else { continue }
            starts += [start, [start[0], start[1], start[2] + 1]]  // `>1.2.3` starts at 1.2.4
        }
        var sawUnparseable = false
        for start in starts where compare(start, low) >= 0 && compare(start, high) < 0 {
            switch satisfies(start, range: peerRange) {
            case true: return true
            case false: continue
            case nil: sawUnparseable = true
            }
        }
        return sawUnparseable ? nil : false
    }

    /// The first version of a single `^`, `~`, exact or partial range, and the first one past it.
    private static func bounds(of range: String) -> (low: [Int], high: [Int])? {
        let sign = range.first.flatMap { "^~=".contains($0) ? $0 : nil }
        guard let bound = parsePartial(sign == nil ? range : String(range.dropFirst())), bound.count > 0 else { return nil }
        let t = bound.triple
        switch sign {
        case "^": return (t, caretUpperBoundary(bound))
        case "~": return (t, bound.count >= 2 ? [t[0], t[1] + 1, 0] : [t[0] + 1, 0, 0])
        default: return (t, bound.count == 3 ? [t[0], t[1], t[2] + 1] : upperBoundary(bound))
        }
    }

    /// Reads the `peerDependencies` maps of the named untracked site dependencies: the
    /// site's `package-lock.json` (v2/v3 `packages` entries) is authoritative when it has
    /// an entry for the package; `node_modules/<name>/package.json` is the fallback.
    /// Missing files or entries just yield nothing for that name — this feeds a hold-back
    /// check that must degrade to "no divergence", never block or throw.
    ///
    /// - Parameters:
    ///   - sourceDirectory: The site's `Source/` directory (where `package-lock.json` and
    ///     `node_modules/` live).
    ///   - untrackedDependencyNames: The site dependencies the template's `package.json`
    ///     doesn't declare — the only packages whose peer ranges are foreign constraints.
    ///   - configDirectory: The site's `Config/`, whose copy of the last lockfile answers for a
    ///     package that neither source has: see `replacedLockfileName`.
    /// - Returns: Foreign-dependency name → its non-empty `peerDependencies` map; names
    ///   with no readable peer requirements are simply absent.
    public static func foreignPeerRequirements(
        sourceDirectory: URL,
        untrackedDependencyNames: Set<String>,
        configDirectory: URL? = nil
    ) -> [String: [String: String]] {
        let lockEntries = peerEntries(lockfilePackages(at: sourceDirectory.appendingPathComponent("package-lock.json")))
        let replaced = lockEntries == nil
            ? peerEntries(replacedLockfilePackages(sourceDirectory: sourceDirectory, configDirectory: configDirectory)) : nil
        var result: [String: [String: String]] = [:]
        for name in untrackedDependencyNames {
            let peers: [String: String]
            if let lockPeers = lockEntries?["node_modules/\(name)"] {
                peers = lockPeers  // entry present; an empty map authoritatively means "no peers"
            } else {
                peers = nodeModulesPeerDependencies(sourceDirectory: sourceDirectory, packageName: name)
                    ?? replaced?["node_modules/\(name)"] ?? [:]
            }
            if !peers.isEmpty { result[name] = peers }
        }
        return result
    }

    /// The ranges that the site's *foreign* dependencies ask for, themselves and through what they
    /// install, by the package they ask for (#2673). Read from `package-lock.json`.
    ///
    /// A package the template tracks is left out, with everything only it brings in: the template
    /// keeps its own packages compatible with its overrides, and the lockfile may still describe
    /// the version that this very sync is about to replace.
    ///
    /// - Parameters:
    ///   - sourceDirectory: The site's `Source/` directory.
    ///   - untrackedDependencyNames: The site dependencies the template doesn't declare.
    ///   - trackedDependencyNames: The packages the template declares.
    ///   - configDirectory: The site's `Config/`, whose copy of the last lockfile is read when
    ///     the site has none: see `replacedLockfileName`.
    /// - Returns: Package name → the ranges required of it; empty without a readable lockfile.
    public static func foreignRequirements(
        sourceDirectory: URL,
        untrackedDependencyNames: Set<String>,
        trackedDependencyNames: Set<String>,
        configDirectory: URL? = nil
    ) -> [String: [String]] {
        guard let packages = lockfilePackages(at: sourceDirectory.appendingPathComponent("package-lock.json"))
            ?? replacedLockfilePackages(sourceDirectory: sourceDirectory, configDirectory: configDirectory)
        else { return [:] }
        var result: [String: [String]] = [:]
        var pending = untrackedDependencyNames.map { "node_modules/\($0)" }
        var visited: Set<String> = []
        while let path = pending.popLast() {
            guard visited.insert(path).inserted, let entry = packages[path] as? [String: Any] else { continue }
            // A root override applies to peer and optional requirements too.
            for section in ["dependencies", "peerDependencies", "optionalDependencies"] {
                for (name, range) in entry[section] as? [String: String] ?? [:] {
                    result[name, default: []].append(range)
                    guard !trackedDependencyNames.contains(name) else { continue }
                    if let installed = lockfilePath(of: name, requiredBy: path, in: packages) { pending.append(installed) }
                }
            }
        }
        return result
    }

    /// Where the copy of `name` that the package at `path` gets is installed: in its own
    /// `node_modules`, or the nearest one above it.
    private static func lockfilePath(of name: String, requiredBy path: String, in packages: [String: Any]) -> String? {
        var directory = path
        while true {
            let candidate = directory.isEmpty ? "node_modules/\(name)" : "\(directory)/node_modules/\(name)"
            if packages[candidate] != nil { return candidate }
            if directory.isEmpty { return nil }
            directory = directory.range(of: "/node_modules/", options: .backwards)
                .map { String(directory[..<$0.lowerBound]) } ?? ""
        }
    }

    /// Whether `range` could be met without leaving the release line that `offeredRange` starts
    /// in. A line is what a caret range stays inside: one major version, or one `0.x` minor.
    /// `false` only when every alternative of `range` rules the whole line out; anything
    /// unparseable counts as accepted, never guess.
    static func acceptsReleaseLine(of offeredRange: String, range: String) -> Bool {
        guard offeredRangeSatisfies(offeredRange, peerRange: range) == false,
              let components = DependencyVersionComparator.numericComponents(offeredRange)
        else { return true }
        let floor = padded(components)
        let line = floor[0] > 0 ? [floor[0]] : [0, floor[1]]
        return range.components(separatedBy: "||").contains { alternative in
            guard satisfies(padded(line), range: alternative) == false else { return true }
            // An upper bound (`<4.0.0`) names a line without accepting anything in it.
            return joiningOperators(alternative).split(separator: " ").contains { token in
                guard !token.hasPrefix("<") else { return false }
                guard let required = DependencyVersionComparator.numericComponents(String(token)) else { return false }
                return Array(padded(required).prefix(line.count)) == line
            }
        }
    }

    // MARK: - Peer-requirement sources

    /// The copy in `Config/` of the lockfile that ``DependencySyncApplier`` last deleted. The next
    /// one is made inside the preview's container and never comes back to the site, so without the
    /// copy an update held back today would have nothing to hold it at the next open.
    static let replacedLockfileName = "replaced-package-lock.json"

    /// ``lockfilePackages(at:)`` for the copy in `Config/`, less the packages whose range in the
    /// site's `package.json` changed since: the copy describes a version the site no longer has.
    private static func replacedLockfilePackages(sourceDirectory: URL, configDirectory: URL?) -> [String: Any]? {
        guard let configDirectory,
              let packages = lockfilePackages(at: configDirectory.appendingPathComponent(replacedLockfileName)),
              let root = packages[""] as? [String: Any],
              let package = try? String(contentsOf: sourceDirectory.appendingPathComponent("package.json"), encoding: .utf8),
              let declared = try? PackageJSONDependencies.extract(from: package)
        else { return nil }
        let locked = ["dependencies", "devDependencies"].reduce(into: [String: String]()) { ranges, section in
            ranges.merge(root[section] as? [String: String] ?? [:]) { _, new in new }
        }
        return packages.filter { path, _ in
            guard path.hasPrefix("node_modules/"), let range = declared[String(path.dropFirst("node_modules/".count))]
            else { return true }
            return locked[String(path.dropFirst("node_modules/".count))] == range
        }
    }

    /// The lockfile's `packages` object (v2/v3), or `nil` when there is no readable lockfile.
    static func lockfilePackages(at lockURL: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: lockURL),
              let json = try? JSONSerialization.jsonObject(with: data),
              let root = json as? [String: Any]
        else { return nil }
        return root["packages"] as? [String: Any]
    }

    /// Every entry of a lockfile's `packages`, keyed as written (`node_modules/<name>`),
    /// mapped to its `peerDependencies` (empty when the entry declares none). `nil` when
    /// there is no readable lockfile at all — distinct from "entry absent", so the caller
    /// can fall back per package.
    private static func peerEntries(_ packages: [String: Any]?) -> [String: [String: String]]? {
        guard let packages else { return nil }
        var entries: [String: [String: String]] = [:]
        for (key, value) in packages {
            guard let entry = value as? [String: Any] else { continue }
            entries[key] = entry["peerDependencies"] as? [String: String] ?? [:]
        }
        return entries
    }

    private static func nodeModulesPeerDependencies(sourceDirectory: URL, packageName: String) -> [String: String]? {
        let pkgURL = sourceDirectory
            .appendingPathComponent("node_modules")
            .appendingPathComponent(packageName)
            .appendingPathComponent("package.json")
        guard let data = try? Data(contentsOf: pkgURL),
              let json = try? JSONSerialization.jsonObject(with: data),
              let root = json as? [String: Any]
        else { return nil }
        return root["peerDependencies"] as? [String: String]
    }

    // MARK: - Minimal npm range matching (never guess)

    /// Whether `version` (a padded `[major, minor, patch]`) satisfies the npm range
    /// string. Supports the shapes real `peerDependencies` overwhelmingly use — `^`/`~`,
    /// exact and partial/`x` wildcard versions, `>=`/`>`/`<=`/`<`/`=` comparators,
    /// space-joined conjunctions, `a - b` hyphen ranges, and `||` alternatives. Anything
    /// else is `nil`. Pre-release suffixes are compared by their numeric core only (the
    /// one deliberate imprecision; peer ranges pinning pre-releases are vanishingly rare).
    private static func satisfies(_ version: [Int], range: String) -> Bool? {
        let trimmed = joiningOperators(range)
        guard !trimmed.isEmpty else { return true }
        var sawUnparseableGroup = false
        for group in trimmed.components(separatedBy: "||") {
            switch satisfiesGroup(version, group.trimmingCharacters(in: .whitespaces)) {
            case true: return true
            case false: continue
            case nil: sawUnparseableGroup = true
            }
        }
        // Every parseable alternative said no — but an unparseable one might have said
        // yes, so the honest answer there is "don't know".
        return sawUnparseableGroup ? nil : false
    }

    /// `range` trimmed, and with each operator next to its version: npm reads `>= 16.8.0` as
    /// `>=16.8.0`, and packages are published with both.
    private static func joiningOperators(_ range: String) -> String {
        range.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"([\^~<>=])\s+"#, with: "$1", options: .regularExpression)
    }

    /// One `||` alternative: a space-joined conjunction of comparators, or a hyphen range.
    private static func satisfiesGroup(_ version: [Int], _ group: String) -> Bool? {
        let tokens = group.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard !tokens.isEmpty else { return true }
        if let dashIndex = tokens.firstIndex(of: "-") {
            guard tokens.count == 3, dashIndex == 1,
                  let low = parsePartial(tokens[0]), let high = parsePartial(tokens[2])
            else { return nil }
            guard compare(version, low.triple) >= 0 else { return false }
            // `1.2.3 - 2.3` means `>=1.2.3 <2.4.0`; a full `- 2.3.4` upper bound is inclusive.
            return high.count == 3
                ? compare(version, high.triple) <= 0
                : compare(version, upperBoundary(high)) < 0
        }
        var sawUnparseable = false
        for token in tokens {
            switch satisfiesComparator(version, token) {
            case false: return false
            case nil: sawUnparseable = true
            case true: break
            }
        }
        return sawUnparseable ? nil : true
    }

    private static func satisfiesComparator(_ version: [Int], _ token: String) -> Bool? {
        if token.hasPrefix(">=") {
            guard let bound = parsePartial(String(token.dropFirst(2))) else { return nil }
            return compare(version, bound.triple) >= 0
        }
        if token.hasPrefix("<=") {
            guard let bound = parsePartial(String(token.dropFirst(2))), bound.count == 3 else { return nil }
            return compare(version, bound.triple) <= 0
        }
        if token.hasPrefix(">") {
            // npm reads `>1.2` as `>=1.3.0` — partial bounds after `>` are ambiguous
            // enough that guessing isn't worth it.
            guard let bound = parsePartial(String(token.dropFirst())), bound.count == 3 else { return nil }
            return compare(version, bound.triple) > 0
        }
        if token.hasPrefix("<") {
            guard let bound = parsePartial(String(token.dropFirst())) else { return nil }
            return compare(version, bound.triple) < 0
        }
        if token.hasPrefix("^") {
            guard let bound = parsePartial(String(token.dropFirst())) else { return nil }
            guard compare(version, bound.triple) >= 0 else { return false }
            return compare(version, caretUpperBoundary(bound)) < 0
        }
        if token.hasPrefix("~") {
            guard let bound = parsePartial(String(token.dropFirst())) else { return nil }
            guard compare(version, bound.triple) >= 0 else { return false }
            let upper = bound.count >= 2
                ? [bound.triple[0], bound.triple[1] + 1, 0]
                : [bound.triple[0] + 1, 0, 0]
            return compare(version, upper) < 0
        }
        let bare = token.hasPrefix("=") ? String(token.dropFirst()) : token
        guard let bound = parsePartial(bare) else { return nil }
        switch bound.count {
        case 3: return compare(version, bound.triple) == 0
        case 0: return true  // `*` / `x`
        default:  // `6`, `6.1`, `6.x`, `6.1.x`: everything within the specified prefix
            return compare(version, bound.triple) >= 0 && compare(version, upperBoundary(bound)) < 0
        }
    }

    /// `^`'s upper bound: the first version that changes the leftmost non-zero component
    /// (`^6.3.0` → `7.0.0`, `^0.2.3` → `0.3.0`, `^0.0.3` → `0.0.4`).
    private static func caretUpperBoundary(_ bound: (triple: [Int], count: Int)) -> [Int] {
        let t = bound.triple
        if t[0] > 0 || bound.count == 1 { return [t[0] + 1, 0, 0] }  // ^6.3.0 → 7.0.0; ^0 → 1.0.0
        if t[1] > 0 || bound.count == 2 { return [0, t[1] + 1, 0] }  // ^0.2.3 → 0.3.0; ^0.0 → 0.1.0
        return [0, 0, t[2] + 1]  // ^0.0.3 → 0.0.4
    }

    /// The first version past a partial bound's specified prefix (`6` → `7.0.0`, `6.1` → `6.2.0`).
    private static func upperBoundary(_ bound: (triple: [Int], count: Int)) -> [Int] {
        bound.count <= 1
            ? [bound.triple[0] + 1, 0, 0]
            : [bound.triple[0], bound.triple[1] + 1, 0]
    }

    /// Parses one version token into a zero-padded `[major, minor, patch]` plus how many
    /// components were actually written (0 for a pure wildcard). Pre-release/build
    /// suffixes are cut at the first `-`/`+`. `nil` for anything that isn't digits and
    /// `x`/`X`/`*` wildcards.
    private static func parsePartial(_ raw: String) -> (triple: [Int], count: Int)? {
        let core = raw.prefix { $0 != "-" && $0 != "+" }
        guard !core.isEmpty else { return nil }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 3 else { return nil }
        var triple = [0, 0, 0]
        var count = 0
        for (index, part) in parts.enumerated() {
            if ["x", "X", "*"].contains(String(part)) { break }  // wildcard ends the specified prefix
            guard !part.isEmpty, part.allSatisfy(\.isNumber), let value = Int(part) else { return nil }
            triple[index] = value
            count = index + 1
        }
        return (triple, count)
    }

    private static func padded(_ components: [Int]) -> [Int] {
        [
            components.count > 0 ? components[0] : 0,
            components.count > 1 ? components[1] : 0,
            components.count > 2 ? components[2] : 0,
        ]
    }

    /// Lexicographic triple comparison: negative when `a < b`, 0 when equal, positive when `a > b`.
    private static func compare(_ a: [Int], _ b: [Int]) -> Int {
        for index in 0..<3 where a[index] != b[index] {
            return a[index] < b[index] ? -1 : 1
        }
        return 0
    }
}
