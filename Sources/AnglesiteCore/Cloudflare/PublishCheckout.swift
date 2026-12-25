import Foundation

/// A clean checkout of the site's committed work in the guest, which Publish builds and scans
/// instead of the preview's working copy (#2255).
///
/// Since #2244, edits saved in another app reach the preview's working copy (`/workspace/site`)
/// before they're committed. The owner decided Publish deploys **only committed work** (git is
/// the source of truth, #72), so every Publish step runs in a checkout instead: a detached
/// `git worktree` of the host's branch tip (`origin`, the read-only host share), with
/// `node_modules` shared from the working copy through a symlink.
///
/// Each attempt (one `ContainerDeployExecutor`: a Publish, or one source-push gate run) gets its
/// own fresh checkout under ``root``, so a Backup that commits and gates while a Publish is
/// building never moves or resets the directory that Publish is reading. Checkouts are removed
/// when an attempt releases them, and any left behind are pruned by a later prepare once they're
/// ``staleAfterMinutes`` old.
///
/// Building an earlier version again (#2483) uses the same kind of checkout, at that version's
/// commit (``Earlier``).
public enum PublishCheckout {
    /// Where attempts' checkouts live in the guest, one directory each.
    public static let root = "/workspace/publish"

    /// The preview's working copy, which checkouts are made from.
    public static let workingCopy = "/workspace/site"

    /// How old a leftover checkout must be before a later prepare removes it: far longer than
    /// any Publish attempt runs.
    public static let staleAfterMinutes = 360

    /// The earlier version a checkout holds instead of the site's current work (#2483).
    public struct Earlier: Sendable, Equatable {
        /// The commit that version was published from.
        public var commit: String
        /// Files and directories that stay as the site has them now, by path from its root. What
        /// must match the packages in `node_modules`, today's Worker or the app belongs here; a path
        /// the site no longer has is taken out of the checkout.
        public var currentPaths: [String]

        public init(commit: String, currentPaths: [String]) {
            self.commit = commit
            self.currentPaths = currentPaths
        }
    }

    /// A new attempt's checkout path, under ``root``.
    public static func newPath() -> String {
        root + "/" + UUID().uuidString.lowercased()
    }

    /// `argv` (run in ``workingCopy``) that makes `path` a fresh, exact checkout of the host's
    /// committed tip and prints that commit. Any existing directory at `path` is replaced, never
    /// reused, so nothing a previous run left there survives. Also removes leftover checkouts
    /// older than ``staleAfterMinutes``.
    ///
    /// With `earlier`, the checkout is of that commit, with its `currentPaths` as in the tip. It
    /// prints the earlier commit.
    public static func prepareArgv(path: String, earlier: Earlier? = nil) -> [String] {
        // Literal pathspecs, so `[slug].astro` matches only itself.
        let target = earlier == nil ? "target=\"$tip\"" : """
        commit="$5"; shift 5
        target=$(git rev-parse -q --verify "$commit^{commit}") || { echo "the site's history has no commit $commit" >&2; exit 1; }
        """
        let current = earlier == nil ? "" : """

        for path in "$@"; do
          rm -rf "${d:?}/$path"
          if git cat-file -e "$tip:$path" 2>/dev/null; then git --literal-pathspecs -C "$d" checkout -q "$tip" -- "$path"; fi
        done
        """
        let script = """
        set -e
        d="$1"; src="$2"; root="$3"; stale="$4"
        git fetch -q origin
        tip=$(git rev-parse -q --verify '@{u}^{commit}' 2>/dev/null || git rev-parse 'HEAD^{commit}')
        \(target)
        mkdir -p "$root"
        find "$root" -mindepth 1 -maxdepth 1 -type d -mmin +"$stale" | while IFS= read -r old; do
          git worktree remove --force "$old" >/dev/null 2>&1 || rm -rf "$old"
        done
        git worktree remove --force "$d" >/dev/null 2>&1 || rm -rf "$d"
        git worktree prune
        git worktree add -q --detach "$d" "$target"\(current)
        ln -s "$src/node_modules" "$d/node_modules"
        printf '%s\\n' "$target"
        """
        return ["sh", "-c", script, "anglesite-publish-checkout", path, workingCopy, root, String(staleAfterMinutes)]
            + (earlier.map { [$0.commit] + $0.currentPaths } ?? [])
    }

    /// `argv` (run in ``workingCopy``) that removes an attempt's checkout at `path`.
    public static func releaseArgv(path: String) -> [String] {
        let script = """
        git worktree remove --force "$1" >/dev/null 2>&1 || rm -rf "$1"
        git worktree prune
        """
        return ["sh", "-c", script, "anglesite-publish-release", path]
    }

    /// The commit `prepareArgv` printed, or `nil` if it printed something else.
    public static func preparedCommit(from stdout: String) -> String? {
        let line = stdout.split(separator: "\n").last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        let isHex = !line.isEmpty && line.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "0123456789abcdef").contains($0) }
        return isHex && (40...64).contains(line.count) ? line : nil
    }

    /// Prepares the checkout at most once per Publish attempt, so every step of one attempt sees
    /// the same commit even if another lands meanwhile. Concurrent first callers share one run.
    public actor Pin {
        private var outcome: Result<String, PrepareError>?
        private var inFlight: Task<Result<String, PrepareError>, Never>?

        public init() {}

        /// The commit prepared so far, or `nil` before a successful prepare.
        public var preparedCommit: String? {
            if case .success(let commit) = outcome { return commit }
            return nil
        }

        /// The prepared commit, preparing it with `prepare` on the first call.
        public func commit(
            prepare: @escaping @Sendable () async -> Result<String, PrepareError>
        ) async -> Result<String, PrepareError> {
            if let outcome { return outcome }
            if let inFlight { return await inFlight.value }
            let task = Task { await prepare() }
            inFlight = task
            let result = await task.value
            outcome = result
            inFlight = nil
            return result
        }
    }

    /// Why the checkout couldn't be prepared.
    public struct PrepareError: Error, Equatable, Sendable {
        public var detail: String
        public init(_ detail: String) { self.detail = detail }
    }
}
