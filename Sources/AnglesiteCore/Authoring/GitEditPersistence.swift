#if !canImport(Darwin)
import Foundation

/// Brings an edit of the page from the site's container into the owner's files on Linux and Windows
/// (#569). It does with the `git` command what `InProcessEditPersistence` does on the Mac with libgit2,
/// and has the same rules: an edit to a file that another app changed is refused, and everything else in
/// the folder stays as it is.
public enum GitEditPersistence {
    /// Writes and commits the files that an edit adds, changes or removes, and only those.
    ///
    /// - Parameters:
    ///   - bundle: The file that the container made, with one commit.
    ///   - commit: The full hash of that commit.
    ///   - source: The site's own repository.
    /// - Throws: ``ContainerEditExport/MissingBase`` when the repository lacks the commit the edit is built
    ///   on, ``ContainerEditExport/OutsideChange`` for a commit that isn't an edit, and otherwise
    ///   ``SiteRuntimePersistenceError``. The folder is then as it was.
    public static func importBundle(_ bundle: URL, commit: String, into source: URL) async throws {
        // A change the app has saved and not committed yet would look like another app's work.
        await SettingsCommitter.settled(in: source)
        try await SiteHistoryQueue.run(in: source) {
            try await Import(source: source).run(bundle, commit)
        }
    }

    private struct Import {
        let source: URL

        func run(_ bundle: URL, _ commit: String) async throws {
            for base in ContainerEditExport.requiredCommits(ofBundle: try Data(contentsOf: bundle)) {
                guard await git("cat-file", "-e", "\(base)^{commit}") != nil else {
                    throw ContainerEditExport.MissingBase(commit: base)
                }
            }
            // The objects stay when the edit is refused. Git removes them later.
            // `URL.path` has a slash before the drive's letter on Windows, which git doesn't take.
            let file = bundle.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? bundle.path
            let refs = try await need("unpack the edit", "bundle", "unbundle", file)
                .split(whereSeparator: \.isNewline)
            guard refs.count == 1 else { throw failure("exported bundle did not carry exactly one ref") }
            guard refs[0].hasPrefix("\(commit) ") else { throw failure("exported commit did not match the requested edit") }

            let text = try await need("read the edit", "show", "--no-patch", "--format=%P%x00%B", commit)
                .split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false)
            let parents = text[0].split(separator: " ")
            guard parents.count == 1, text.count == 2 else { throw failure("exported edit is not a single change") }
            let message = text[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if message == ContainerEditExport.OutsideChange.subject { throw ContainerEditExport.OutsideChange() }

            let base = String(parents[0])
            // Less any file that the host already has exactly as the edit left it.
            let changes = try await files("HEAD", commit)
            let edited = try await Set(files(base, commit).keys).intersection(changes.keys)
            let (dirty, hasStaged) = try await uncommitted()
            let changedSinceBase = try await edited.intersection(files(base, "HEAD").keys)
            switch EditImportPlan.verdict(edited: edited, dirty: dirty, hasStaged: hasStaged, changedSinceBase: changedSinceBase) {
            case .apply: break
            case .blockedByOutsideEdits(let paths): throw SiteRuntimePersistenceError.setAside(paths: paths, reason: .outsideEdits)
            case .blockedByNewerChanges(let paths): throw SiteRuntimePersistenceError.setAside(paths: paths, reason: .newerChanges)
            case .blockedByStagedChanges:
                throw SiteRuntimePersistenceError.setAside(paths: edited.sorted(), reason: .stagedChanges)
            }
            guard !edited.isEmpty else { return }
            guard edited.allSatisfy({ changes[$0]?.isFile == true }) else {
                throw failure("overlay edit contains an unsupported git object")
            }

            let removed = edited.filter { changes[$0]?.isRemoved == true }.sorted()
            let written = edited.subtracting(removed).sorted()
            do {
                if !written.isEmpty { try await need("write the edit", ["checkout", "--quiet", commit, "--"] + written.map(literal)) }
                if !removed.isEmpty { try await need("remove a file", ["rm", "--quiet", "--"] + removed.map(literal)) }
                let identity = await HostGit.identity(in: source)
                // As with libgit2, no hook of the folder runs, and nothing asks for a signature's password.
                try await need(
                    "commit the edit", identity + ["commit", "--quiet", "--no-verify", "--no-gpg-sign", "--cleanup=verbatim", "-m", message])
            } catch {
                // A half-written edit would block each later one.
                await git(["reset", "--quiet", "HEAD", "--"] + edited.sorted().map(literal))
                let known = edited.filter { changes[$0]?.isAdded == false }.sorted()
                if !known.isEmpty { await git(["checkout", "--quiet", "HEAD", "--"] + known.map(literal)) }
                for path in edited where changes[path]?.isAdded == true {
                    try? FileManager.default.removeItem(at: source.appending(path: path))
                }
                throw error
            }
        }

        /// What is different in a file between two commits.
        private struct Change {
            let isAdded, isRemoved, isFile: Bool
        }

        private func files(_ old: String, _ new: String) async throws -> [String: Change] {
            let parts = try await need("compare the edit", "diff-tree", "-r", "-z", "--raw", "--no-renames", old, new)
                .split(separator: "\0", omittingEmptySubsequences: true)
            var files: [String: Change] = [:]
            // `:100644 100644 <old> <new> M`, and then the path.
            for index in stride(from: 0, to: parts.count - 1, by: 2) {
                let words = parts[index].dropFirst().split(separator: " ")
                guard words.count == 5 else { throw failure("couldn't read the changes of the edit") }
                files[String(parts[index + 1])] = Change(
                    isAdded: words[4] == "A", isRemoved: words[4] == "D", isFile: words[1].hasPrefix("100") || words[4] == "D")
            }
            return files
        }

        private func uncommitted() async throws -> (paths: Set<String>, hasStaged: Bool) {
            let parts = try await need("look at the folder", "status", "--porcelain", "-z", "--no-renames")
                .split(separator: "\0", omittingEmptySubsequences: true)
            // `XY path`, with the state of the index in X.
            return (Set(parts.map { String($0.dropFirst(3)) }), parts.contains { !" ?!".contains($0.first ?? " ") })
        }

        /// A path as git's patterns have it, so that `[slug].astro` is that file only.
        private func literal(_ path: String) -> String { ":(top,literal)\(path)" }

        @discardableResult
        private func git(_ arguments: [String]) async -> String? {
            await HostGit.run(arguments, in: source, source: "git:edit")
        }
        private func git(_ arguments: String...) async -> String? { await git(arguments) }

        @discardableResult
        private func need(_ step: String, _ arguments: [String]) async throws -> String {
            guard let output = await git(arguments) else { throw failure("git couldn't \(step)") }
            return output
        }
        private func need(_ step: String, _ arguments: String...) async throws -> String { try await need(step, arguments) }

        private func failure(_ reason: String) -> SiteRuntimePersistenceError { .syncFailed(reason) }
    }
}
#endif
