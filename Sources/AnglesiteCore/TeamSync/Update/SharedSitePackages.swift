import Foundation

/// Puts two versions of a shared site's `package.json` together.
///
/// The app writes this file: the version from the newest app is right. Only a package that one person
/// added, for example with an integration, is missing from the other person's file.
enum SharedSitePackages {
    /// The shared copy's file, with the packages that only this person added.
    ///
    /// - Returns: `theirs` when this person added none, or when a file isn't JSON.
    static func adding(from ours: Data?, since base: Data?, to theirs: Data) -> Data {
        guard let ours = sections(ours), let declared = ranges(theirs), let text = String(data: theirs, encoding: .utf8) else { return theirs }
        let before = ranges(base) ?? [:]
        func added(_ packages: [String: String], _ section: DependencySection) -> [DependencyAdditionOffer] {
            packages.filter { before[$0.key] == nil && declared[$0.key] == nil }.sorted { $0.key < $1.key }
                .map { DependencyAdditionOffer(name: $0.key, offeredRange: $0.value, section: section) }
        }
        let offers = added(ours.dependencies, .dependencies) + added(ours.devDependencies, .devDependencies)
        return offers.isEmpty ? theirs : Data(PackageJSONDependencies.applyAdditions(offers, to: text).utf8)
    }

    /// Whether one lock file is right for both.
    static func installTheSame(_ first: Data?, _ second: Data?) -> Bool {
        func inputs(_ data: Data?) -> Data? { text(data).flatMap(PackageJSONDependencies.installInputs) }
        return inputs(first) == inputs(second)
    }

    /// Makes the packages that a teammate's app updated count as the app's here too. Without this, the
    /// app would take them for the owner's own choice and never offer the next update.
    static func updateBaseline(in configDirectory: URL, from old: Data?, to new: Data?) {
        guard var baseline = DependencyBaseline.load(from: configDirectory), let old = ranges(old), let new = ranges(new) else { return }
        let before = baseline
        for name in Set(old.keys).union(new.keys) where old[name] != new[name] && baseline[name] == old[name] { baseline[name] = new[name] }
        if baseline != before { try? DependencyBaseline.save(baseline, to: configDirectory) }
    }

    private static func text(_ data: Data?) -> String? { data.flatMap { String(data: $0, encoding: .utf8) } }
    private static func sections(_ data: Data?) -> (dependencies: [String: String], devDependencies: [String: String])? {
        text(data).flatMap { try? PackageJSONDependencies.extractSections(from: $0) }
    }
    private static func ranges(_ data: Data?) -> [String: String]? {
        text(data).flatMap { try? PackageJSONDependencies.extractDeclaredRanges(from: $0) }
    }
}
