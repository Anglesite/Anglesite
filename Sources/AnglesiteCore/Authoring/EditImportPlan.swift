import Foundation

/// Decides whether an editor edit exported from the container can land on the host's `Source/`
/// (#2251), from plain path facts, so the rule is the same on every platform and testable without
/// libgit2. `InProcessEditPersistence` gathers the facts and applies the result.
///
/// The old rule refused whenever `Source/` had *any* uncommitted change, or whenever another
/// commit had landed since the container was hydrated. Since #2244, editing a file in another app
/// without committing is a supported way to work, and the old rule turned one open file into a
/// block on every editor save. Now only an actual overlap refuses:
///
/// - an edited path also has uncommitted changes on the host (the owner's other app and the
///   editor changed the same file), or
/// - an edited path changed on the host since the commit the edit was made against.
///
/// Anything staged on the host refuses too: the edit is committed through the index, and a staged
/// change would ride along into a commit the owner didn't make. A refusal sets the editor's change
/// aside (`SiteRuntimePersistenceError.setAside`); it isn't retried, because with no merge it could
/// only ever land if the owner undid their other change.
public enum EditImportPlan {
    public enum Verdict: Equatable, Sendable {
        /// Safe: write these paths from the edit and commit just them.
        case apply
        /// These edited paths also have uncommitted changes on the host.
        case blockedByOutsideEdits([String])
        /// These edited paths changed on the host since the edit's base commit.
        case blockedByNewerChanges([String])
        /// The host has staged changes, which a commit would sweep in.
        case blockedByStagedChanges
    }

    /// - Parameters:
    ///   - edited: Paths the edit adds, changes or removes.
    ///   - dirty: Paths with uncommitted host changes, as `git status` reports them. An untracked
    ///     directory is reported once with a trailing `/` and covers everything under it.
    ///   - hasStaged: Whether anything is staged on the host.
    ///   - changedSinceBase: Edited paths whose content at the host's `HEAD` differs from the
    ///     edit's base commit. Empty when `HEAD` *is* the base.
    public static func verdict(edited: Set<String>, dirty: Set<String>, hasStaged: Bool, changedSinceBase: Set<String>) -> Verdict {
        let overlapping = edited.filter { path in
            dirty.contains { overlaps(path, $0) }
        }
        if !overlapping.isEmpty { return .blockedByOutsideEdits(overlapping.sorted()) }
        if !changedSinceBase.isEmpty { return .blockedByNewerChanges(changedSinceBase.sorted()) }
        if hasStaged { return .blockedByStagedChanges }
        return .apply
    }

    /// Whether edited `path` is covered by dirty entry `dirty` (the path itself, or an untracked
    /// directory containing it).
    static func overlaps(_ path: String, _ dirty: String) -> Bool {
        if path == dirty { return true }
        let directory = dirty.hasSuffix("/") ? dirty : dirty + "/"
        return path.hasPrefix(directory)
    }

    /// `path` as a pathspec that matches exactly that file. `git_index_add_all` treats its paths as
    /// fnmatch patterns, so an Astro dynamic route like `src/pages/[slug].astro` would otherwise be
    /// a character class that matches nothing (or other files): each pattern character is
    /// backslash-escaped.
    public static func literalPathspec(_ path: String) -> String {
        var escaped = ""
        for character in path {
            if "*?[]\\".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }
}

extension SiteRuntimePersistenceError {
    /// The owner-facing text for an editor change that was set aside. Phrased about the owner's
    /// files, never about git; says plainly that it wasn't saved and that a copy was kept.
    static func setAsideMessage(for paths: [String], reason: SetAsideReason) -> String {
        let names = paths.map(displayName)
        let list: String
        switch names.count {
        case 0, 1: list = names.first ?? "this page"
        case 2: list = "\(names[0]) and \(names[1])"
        case 3: list = "\(names[0]), \(names[1]) and \(names[2])"
        default: list = "\(names[0]), \(names[1]) and \(names.count - 2) more"
        }
        let that = names.count == 1 ? "that file" : "those files"
        switch reason {
        case .outsideEdits:
            return "Your change to \(list) wasn't saved, because \(that) also changed in another app. "
                + "The preview now shows \(that) as saved there, and a copy of your change was kept with this site."
        case .newerChanges:
            return "Your change to \(list) wasn't saved, because \(that) was updated from somewhere else in the meantime. "
                + "The preview now shows the updated version, and a copy of your change was kept with this site."
        case .stagedChanges:
            return "Your change to \(list) wasn't saved, because changes from another app are partway through being recorded. "
                + "A copy of your change was kept with this site."
        }
    }

    /// `src/pages/about.md` → `about.md`: the part an owner recognizes.
    static func displayName(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }
}
