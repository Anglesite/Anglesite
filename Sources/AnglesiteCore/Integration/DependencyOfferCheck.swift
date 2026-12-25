import Foundation

/// Checks what the app is about to write in a site's `package.json` for version conflicts (#2776).
///
/// ``DependencyPeerCheck/partition(updates:foreignPeerRequirements:)`` asks whether the site's own
/// packages accept an update. This asks the same for an addition, and for each package of the
/// template that the site keeps at a version of its own. And it asks the other way around: whether
/// an added or updated package accepts the versions that the site keeps. `astro-seo-schema` needs `schema-dts` 1, and
/// next to a site's own `schema-dts` 2 npm installs nothing at all (`ERESOLVE`), so the preview
/// can't open.
enum DependencyOfferCheck {
    /// What one of the template's packages needs of the packages beside it.
    struct Peers: Sendable, Equatable {
        /// Package name → the range needed of it.
        var ranges: [String: String]
        /// The ones that may be missing. npm still refuses a wrong version of them.
        var optional: Set<String> = []
    }

    /// The peers of each package at the top of the template's `package-lock.json`.
    ///
    /// - Parameter templateDirectory: The directory whose `package.json` the site follows.
    /// - Returns: Package name → its peers. Empty without a readable lockfile: nothing is then
    ///   held back for what a package of the template needs.
    static func templatePeers(templateDirectory: URL) -> [String: Peers] {
        let lockfile = templateDirectory.appendingPathComponent("package-lock.json")
        let prefix = "node_modules/"
        var result: [String: Peers] = [:]
        for (path, value) in DependencyPeerCheck.lockfilePackages(at: lockfile) ?? [:] {
            guard path.hasPrefix(prefix), let entry = value as? [String: Any],
                  let ranges = entry["peerDependencies"] as? [String: String]
            else { continue }
            let optional = (entry["peerDependenciesMeta"] as? [String: [String: Any]] ?? [:])
                .filter { $0.value["optional"] as? Bool == true }
            result[String(path.dropFirst(prefix.count))] = Peers(ranges: ranges, optional: Set(optional.keys))
        }
        return result
    }

    /// Moves each update and addition that npm couldn't install in this site from `offers` to its
    /// held-back ones. Holding one back can leave another without what it needs, so this repeats
    /// until the rest fit together.
    ///
    /// - Parameters:
    ///   - offers: The updates and additions, and the updates that are held back already.
    ///   - declared: Every package that the site declares now, with its range.
    ///   - sitePeers: The peers of each package that the site has now, as installed. Those of one
    ///     that is about to be updated don't count.
    ///   - templatePeers: The peers of the template's packages.
    ///   - overrides: The `overrides` that the site will have. npm goes by an override in place of
    ///     what the package itself asks for.
    static func holdingBackConflicts(
        in offers: DependencySyncOffers,
        declared: [String: String],
        sitePeers: [String: [String: String]],
        templatePeers: [String: Peers],
        overrides: [String: DependencyOverride]
    ) -> DependencySyncOffers {
        var updates = offers.updates
        var additions = offers.additions
        var heldUpdates = offers.heldUpdates
        var heldAdditions = offers.heldAdditions

        while true {
            var ranges = declared
            for offer in updates { ranges[offer.name] = offer.offeredRange }
            for offer in additions { ranges[offer.name] = offer.offeredRange }
            let missing = heldAdditions.reduce(into: [:]) { $0[$1.offer.name] = $1.blockers }

            let keptPeers = sitePeers.filter { dependent, _ in !updates.contains { $0.name == dependent } }
                .sorted { $0.key < $1.key }

            /// The site's packages that `name` can't be installed beside at `offeredRange`: the ones
            /// that need another version of it, then the ones that it needs another version of.
            func blockers(_ name: String, _ offeredRange: String) -> [DependencyPeerBlocker] {
                let refusing = keptPeers.compactMap { dependent, peers -> DependencyPeerBlocker? in
                    guard let range = peers[name], !isOverridden(name, for: dependent, by: overrides),
                          DependencyPeerCheck.canMeet(offeredRange, peerRange: range) == false
                    else { return nil }
                    return DependencyPeerBlocker(dependentName: dependent, requiredRange: range)
                }
                guard let peers = templatePeers[name] else { return refusing }
                return eachOnce(refusing + peers.ranges.sorted { $0.key < $1.key }.flatMap { peer, range -> [DependencyPeerBlocker] in
                    guard !isOverridden(peer, for: name, by: overrides) else { return [] }
                    if let kept = ranges[peer] {
                        guard DependencyPeerCheck.canMeet(kept, peerRange: range) == false else { return [] }
                        return [DependencyPeerBlocker(dependentName: peer, requiredRange: range)]
                    }
                    // npm would bring in the held-back package by itself, and its conflict with it.
                    return peers.optional.contains(peer) ? [] : missing[peer] ?? []
                })
            }

            let blockedUpdates = updates.compactMap { offer -> DependencyHeldUpdate? in
                let found = blockers(offer.name, offer.offeredRange)
                return found.isEmpty ? nil : DependencyHeldUpdate(offer: offer, blockers: found)
            }
            let blockedAdditions = additions.compactMap { offer -> DependencyHeldAddition? in
                let found = blockers(offer.name, offer.offeredRange)
                return found.isEmpty ? nil : DependencyHeldAddition(offer: offer, blockers: found)
            }
            if blockedUpdates.isEmpty, blockedAdditions.isEmpty { break }
            let blockedNames = Set(blockedUpdates.map(\.offer.name) + blockedAdditions.map(\.offer.name))
            updates.removeAll { blockedNames.contains($0.name) }
            additions.removeAll { blockedNames.contains($0.name) }
            heldUpdates += blockedUpdates
            heldAdditions += blockedAdditions
        }
        return DependencySyncOffers(
            updates: updates, additions: additions,
            heldUpdates: heldUpdates.sorted { $0.offer.name < $1.offer.name },
            heldAdditions: heldAdditions.sorted { $0.offer.name < $1.offer.name },
            overrides: offers.overrides, retired: offers.retired)
    }

    /// `blockers` with one entry for each of the site's packages.
    private static func eachOnce(_ blockers: [DependencyPeerBlocker]) -> [DependencyPeerBlocker] {
        var seen: Set<String> = []
        return blockers.filter { seen.insert($0.dependentName).inserted }
    }

    /// Whether `overrides` decide which version of `peer` the package `name` gets.
    private static func isOverridden(
        _ peer: String, for name: String, by overrides: [String: DependencyOverride]
    ) -> Bool {
        overrides.contains { key, value in
            let package = DependencyOverrideOffer.packageName(forKey: key)
            if package == peer, value.ownRange != nil { return true }
            guard package == name, case .nested(let entries) = value else { return false }
            return entries.contains {
                DependencyOverrideOffer.packageName(forKey: $0.key) == peer && $0.value.ownRange != nil
            }
        }
    }
}
