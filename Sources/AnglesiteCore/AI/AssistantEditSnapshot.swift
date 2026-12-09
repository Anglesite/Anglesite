import Foundation

/// Makes an accepted assistant edit one ⌘Z step (#2318): reads the page file before and after the
/// change and hands both to `register` (production: `ContentUndoCoordinator.register`, the same
/// before/after record New, Delete and Rename use). Portable and UndoManager-free so it is tested
/// on every platform.
public enum AssistantEditSnapshot {
    /// The file `relativePath` names inside `sourceDirectory`, or `nil` when it would resolve
    /// outside it. The path comes from the model, and an undo record writes to it, so a path like
    /// `../../x` must never get one.
    public static func fileURL(relativePath: String, in sourceDirectory: URL) -> URL? {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/") else { return nil }
        let root = sourceDirectory.standardizedFileURL.path
        let candidate = sourceDirectory.appendingPathComponent(relativePath).standardizedFileURL
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard candidate.path.hasPrefix(prefix) else { return nil }
        return candidate
    }

    /// Wraps `apply` so a change that lands in `relativePath` is registered as one undo record.
    /// Registers nothing when the change does not land, when the path is outside the site, when
    /// the file could not be read before (a missing "before" would make Undo delete the file), or
    /// when the file did not change.
    public static func wrap(
        _ apply: @escaping @Sendable (String) async -> Bool,
        relativePath: String?,
        sourceDirectory: URL,
        register: @escaping @Sendable (_ relativePath: String, _ before: String, _ after: String) async -> Void
    ) -> @Sendable (String) async -> Bool {
        guard let relativePath, let url = fileURL(relativePath: relativePath, in: sourceDirectory) else {
            return apply
        }
        return { text in
            let before = try? String(contentsOf: url, encoding: .utf8)
            let landed = await apply(text)
            guard landed,
                  let before,
                  let after = try? String(contentsOf: url, encoding: .utf8),
                  after != before
            else { return landed }
            await register(relativePath, before, after)
            return landed
        }
    }
}
