import Foundation

/// Makes an accepted assistant change one ⌘Z step (#2318, #2330): reads the files it writes
/// before and after the change and hands the differences to `register` (production:
/// `ContentUndoCoordinator.register(group:)`, the same before/after record New, Delete and Rename
/// use). Portable and UndoManager-free so it is tested on every platform.
public enum AssistantEditSnapshot {
    /// One file's contents before and after a change. `nil` means the file did not exist, so
    /// undoing a change that created a file removes it again.
    public struct FileChange: Equatable, Sendable {
        public let relativePath: String
        public let before: String?
        public let after: String?

        public init(relativePath: String, before: String?, after: String?) {
            self.relativePath = relativePath
            self.before = before
            self.after = after
        }
    }

    /// The file `relativePath` names inside `sourceDirectory`, or `nil` when it would resolve
    /// outside it. The path can come from the model, and an undo record writes to it, so a path
    /// like `../../x` must never get one.
    public static func fileURL(relativePath: String, in sourceDirectory: URL) -> URL? {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/") else { return nil }
        let root = sourceDirectory.standardizedFileURL.path
        let candidate = sourceDirectory.appendingPathComponent(relativePath).standardizedFileURL
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard candidate.path.hasPrefix(prefix) else { return nil }
        return candidate
    }

    /// Wraps `apply` so each attempt is registered as one undo record covering every file in
    /// `relativePaths` that it changed.
    ///
    /// Registers whatever the attempt changed, even an attempt that reports failure after writing
    /// some files. Registers nothing when it changed none of the files, when any path is outside
    /// the site, or when a file that existed could not be read before (Undo would then remove
    /// it): a partial record would undo only part of the change, so it is all or nothing.
    public static func wrap(
        _ apply: @escaping @Sendable (String) async -> Bool,
        relativePaths: [String],
        sourceDirectory: URL,
        register: @escaping @Sendable (_ changes: [FileChange]) async -> Void
    ) -> @Sendable (String) async -> Bool {
        var files: [(path: String, url: URL)] = []
        for path in relativePaths {
            guard let url = fileURL(relativePath: path, in: sourceDirectory) else { return apply }
            if !files.contains(where: { $0.url == url }) { files.append((path, url)) }
        }
        guard !files.isEmpty else { return apply }
        let snapshotFiles = files
        return { text in
            var before: [String?] = []
            var readable = true
            for file in snapshotFiles {
                if FileManager.default.fileExists(atPath: file.url.path) {
                    guard let contents = try? String(contentsOf: file.url, encoding: .utf8) else {
                        readable = false
                        break
                    }
                    before.append(contents)
                } else {
                    before.append(nil)
                }
            }
            let landed = await apply(text)
            // Record whatever changed even when the change reports failure: a theme can write
            // some files and then fail (#2330 review). The owner can undo that part, and a
            // Try Again stacks its own record on top, taken from the state the failure left.
            guard readable else { return landed }
            let changes = zip(snapshotFiles, before).compactMap { file, before -> FileChange? in
                let after = try? String(contentsOf: file.url, encoding: .utf8)
                return after == before ? nil : FileChange(relativePath: file.path, before: before, after: after)
            }
            if !changes.isEmpty { await register(changes) }
            return landed
        }
    }
}
