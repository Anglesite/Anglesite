import Foundation

/// Gives a site the template's current copy of an effect component that the site never changed.
///
/// A site has its own copy of each effect in `src/components/effects/`, and `BlockManifestSync` only
/// adds the ones it doesn't have. So a repair in the template never reached a site that already
/// existed. The first one that has to: six effects moved without end, and a visitor could not stop
/// them (#2753).
///
/// The copy is the owner's file. It is replaced only when it is, letter for letter, one that the
/// template shipped before (`earlierShippedHashes`); a copy that the owner changed stays as it is.
/// Best-effort, like every step of ``ExistingSiteMigration``.
public enum EffectComponentsRefresh {
    /// Where the effects are, relative to `Source/`.
    static let directory = "src/components/effects"

    /// The template script that the current copies load. It must be the template's copy first, or
    /// the site's next build would fail.
    static let scriptTheyLoad = "src/lib/effects/ambient-motion.ts"

    /// For each component, the `VectorMath.stableHash` of every copy that the template shipped before
    /// the current one. When a repair to a component must reach existing sites, add the hash of the
    /// copy that it replaces.
    static let earlierShippedHashes: [String: Set<String>] = [
        "AuroraGradient": ["7fe2e32c66397f4"],
        "BlobMorph": ["9af88783357db748", "aac4966701e1bd3"],
        "DotGridPulse": ["8e3f310aa42195d9", "6dcb4b7922b63d7e"],
        "GrainOverlay": ["ce08ce32ae226ff2"],
        "MeshGradient": ["d17803634659437d", "33983a7141ff5f9"],
        "ParticleField": ["5078a99a6128088e"],
    ]

    /// Replaces each unchanged earlier copy. Both lists are paths relative to `Source/`: the copies
    /// it replaced, and the ones it couldn't write. Without the template, or before the script sync,
    /// it does nothing.
    static func apply(sourceDirectory: URL, templateDirectory: URL?) -> (replaced: [String], failed: [String]) {
        guard let templateDirectory,
              let script = try? Data(contentsOf: sourceDirectory.appendingPathComponent(scriptTheyLoad)),
              script == (try? Data(contentsOf: templateDirectory.appendingPathComponent(scriptTheyLoad)))
        else { return ([], []) }
        var replaced: [String] = []
        var failed: [String] = []
        for (component, hashes) in earlierShippedHashes.sorted(by: { $0.key < $1.key }) {
            let path = "\(directory)/\(component).astro"
            let file = sourceDirectory.appendingPathComponent(path)
            guard let copy = try? String(contentsOf: file, encoding: .utf8), hashes.contains(VectorMath.stableHash(copy)),
                  let current = try? Data(contentsOf: templateDirectory.appendingPathComponent(path))
            else { continue }
            do {
                try current.write(to: file, options: .atomic)
                replaced.append(path)
            } catch {
                failed.append(path)
            }
        }
        return (replaced, failed)
    }
}
