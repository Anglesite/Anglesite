import Foundation

/// A clean checkout of the site's committed work in the guest, which Publish builds and scans
/// instead of the preview's working copy (#2255).
///
/// Since #2244, edits saved in another app reach the preview's working copy (`/workspace/site`)
/// before they're committed. The owner decided Publish deploys **only committed work** (git is
/// the source of truth, #72), so every Publish step runs in this checkout instead: a detached
/// `git worktree` of the host's branch tip (`origin`, the read-only host share) at ``path``, with
/// `node_modules` shared from the working copy through a symlink.
public enum PublishCheckout {
    /// Where the checkout lives in the guest.
    public static let path = "/workspace/publish"

    /// The preview's working copy, which the checkout is made from.
    public static let workingCopy = "/workspace/site"

    /// `argv` (run in ``workingCopy``) that makes ``path`` an exact checkout of the host's
    /// committed tip and prints that commit. Reuses an existing checkout already at that commit,
    /// resetting any tracked file a previous attempt changed (untracked build output is kept and
    /// rebuilt anyway); otherwise recreates it.
    public static func prepareArgv() -> [String] {
        let script = """
        set -e
        d="$1"; src="$2"
        git fetch -q origin
        target=$(git rev-parse -q --verify '@{u}^{commit}' 2>/dev/null || git rev-parse 'HEAD^{commit}')
        if [ "$(git -C "$d" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null)" = "$target" ] \\
          && [ "$(git -C "$d" rev-parse --show-toplevel 2>/dev/null)" = "$d" ]; then
          git -C "$d" reset -q --hard "$target"
        else
          git worktree remove --force "$d" >/dev/null 2>&1 || rm -rf "$d"
          git worktree prune
          git worktree add -q --detach "$d" "$target"
        fi
        [ -e "$d/node_modules" ] || ln -s "$src/node_modules" "$d/node_modules"
        printf '%s\\n' "$target"
        """
        return ["sh", "-c", script, "anglesite-publish-checkout", path, workingCopy]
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
