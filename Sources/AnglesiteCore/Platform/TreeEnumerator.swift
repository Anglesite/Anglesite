import Foundation

extension FileManager {
    /// The files and folders under `root`, without hidden ones, from an enumerator whose
    /// `skipDescendants()` skips the folder it just returned and no other.
    ///
    /// That is `enumerator(at:includingPropertiesForKeys:options:)` on macOS and Linux. On Windows,
    /// Foundation's own enumerator goes into no more folders at all after the first
    /// `skipDescendants()`, so a `node_modules` can hide the rest of a site, and it doesn't count a
    /// name that starts with a dot as hidden (#568).
    func treeEnumerator(at root: URL, includingPropertiesForKeys keys: [URLResourceKey]?) -> DirectoryEnumerator? {
        #if os(Windows)
        return WindowsTreeEnumerator(root: root, fileManager: self)
        #else
        return enumerator(at: root, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
        #endif
    }
}

#if os(Windows)
private final class WindowsTreeEnumerator: FileManager.DirectoryEnumerator {
    private let fileManager: FileManager
    /// What is left to return, last first, with its depth under the root.
    private var stack: [(url: URL, level: Int)] = []
    /// The folder returned last, which `nextObject()` goes into unless it was skipped.
    private var pending: URL?
    private var currentLevel = 0

    init(root: URL, fileManager: FileManager) {
        self.fileManager = fileManager
        pending = root
        super.init()
    }

    override var level: Int { currentLevel }
    override var fileAttributes: [FileAttributeKey: Any]? { nil }
    override var directoryAttributes: [FileAttributeKey: Any]? { nil }

    override func skipDescendants() { pending = nil }

    override func nextObject() -> Any? {
        if let folder = pending {
            pending = nil
            let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names.sorted(by: >) where !name.hasPrefix(".") {
                stack.append((folder.appendingPathComponent(name), currentLevel + 1))
            }
        }
        guard let next = stack.popLast() else { return nil }
        currentLevel = next.level
        // A link isn't a folder here, so a loop of them can't happen.
        let type = (try? fileManager.attributesOfItem(atPath: next.url.path))?[.type] as? FileAttributeType
        if type == .typeDirectory { pending = next.url }
        return next.url
    }
}
#endif
