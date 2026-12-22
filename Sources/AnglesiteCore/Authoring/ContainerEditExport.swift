import Foundation

/// Exports one commit from a running container's guest clone as a git bundle and imports it into
/// the host's canonical `Source/` repository — the guest-to-host half of edit persistence
/// (design spec `docs/superpowers/specs/2026-08-03-anywhere-runtime-webrtc-design.md`
/// §Architecture 5). Factored out of `LocalContainerSiteRuntime.persistEdit` so
/// `HelperEditPersister` (Anywhere-runtime P1's Mac helper — no actor lifecycle/generation state
/// of its own; one session per process) can drive the identical guest-export + host-import
/// sequence without depending on that actor. `LocalContainerSiteRuntime` keeps its own
/// generation/activeSiteID/persistence-slot guards *around* a call to this function; this
/// function itself has no opinion about site lifecycle or concurrency — callers own that.
///
/// `LocalContainerSiteRuntime.persistEdit`'s original inline version re-checked its actor's
/// generation *between* the guest exec and the host import, refusing to import into a
/// `siteDirectory` captured before a since-superseded site switch. That check is dropped here
/// deliberately, not by oversight: the `siteDirectory` a caller passes is already a value fixed
/// before the call (never re-read), and `InProcessEditPersistence.importBundle` needs the edit's
/// base commit in that repository and refuses any edited file that changed there since — a
/// superseded repository fails there instead, loudly, rather than silently importing into the
/// wrong state.
///
/// When the import sets the edit aside (#2251: the same files also changed in another app), this
/// keeps a copy of the editor's version of every file the edit touched in the site package's
/// `Config/Set Aside/<time>/`, puts those files in the guest back to the guest's `HEAD`, and then
/// rethrows, so the caller tells the owner. A set-aside is never retried.
///
/// An edit that wasn't saved for any other reason (#2589: the container didn't answer, another
/// program had the repository locked) is saved together with the next one. It has to be: the
/// sidecar builds each edit on the one before, so the host can't take the next edit without it.
/// And the preview has shown it all along, so this only makes the site's files match the preview.
public enum ContainerEditExport {
    /// The host doesn't have `commit`, which the edit being imported is built on. Thrown by an
    /// `importBundle` before it changes anything, and answered by saving that earlier edit first.
    public struct MissingBase: Error, Equatable {
        /// The full hash of the missing guest commit.
        public let commit: String

        /// - Parameter commit: The full hash of the missing guest commit.
        public init(commit: String) { self.commit = commit }
    }

    /// The subject of a guest commit that isn't an edit (#2591): the sidecar adds it under an edit
    /// to a file another app changed, to hold the version the edit started from. Must match
    /// `OUTSIDE_CHANGE_SUBJECT` in the sidecar's `server/edit-history.mjs`.
    static let outsideChangeSubject = "anglesite: outside change"

    /// Edits the host has the objects of but failed to save, so ``MissingBase`` can't reveal them.
    /// Left out, the next edit to the same file would look like a clash with another app's change.
    private actor UnsavedEdits {
        static let shared = UnsavedEdits()
        /// By `Source/` path, since the same edit to a copied site has the same hash.
        private var commits: [String: Set<String>] = [:]

        func insert(_ commit: String, in source: URL) { commits[source.path, default: []].insert(commit) }
        func remove(_ commit: String, in source: URL) { commits[source.path]?.remove(commit) }
        func first(of candidates: [String], in source: URL) -> String? {
            candidates.first { commits[source.path]?.contains($0) == true }
        }
    }

    private struct ExportedEdit {
        let commit: String
        let bundle: URL
        /// The commits the bundle is built on: the edit before this one.
        let bases: [String]
    }

    /// How many unsaved edits one call goes back through, so a guest whose history the host no
    /// longer shares fails instead of walking all of it.
    static let maxUnsavedEdits = 100

    private static let hexDigits = CharacterSet(charactersIn: "0123456789abcdefABCDEF")

    /// True when `commit` looks like a plausible (partial or full) git hash: 7–64 hex characters.
    public static func isPlausibleCommit(_ commit: String) -> Bool {
        (7...64).contains(commit.count) && commit.unicodeScalars.allSatisfy { hexDigits.contains($0) }
    }

    /// Runs the guest-side bundle-export script inside `siteID`'s container, then imports the
    /// resulting bundle into `sourceDirectory`. Throws `SiteRuntimePersistenceError` on any
    /// failure — the same taxonomy `LocalContainerSiteRuntime.persistEdit` already surfaces.
    ///
    /// Earlier edits that weren't saved go first, each as its own commit and under the same rules.
    /// One of those that clashes with another app's change is logged and left out; the owner was
    /// told when it failed. Any other failure of one stops here, with `commit` not saved either.
    ///
    /// - Parameters:
    ///   - commit: The guest-side commit hash to export. Callers are expected to have already
    ///     checked `isPlausibleCommit` for their own reason string; this function does not
    ///     re-validate the input commit (only the container's *returned* full hash, below).
    ///   - siteID: The container's identity, passed straight to `control.exec`.
    ///   - control: The container backend to `exec` the export script against. Must be the same
    ///     `LocalContainerControl` instance that booted `siteID` — `exec` addresses an in-process
    ///     guest VM handle, not a system-wide registry.
    ///   - sourceDirectory: The host's canonical `Source/` git repository to import into.
    ///   - onLog: Receives the export script's stderr lines as they arrive, plus one final
    ///     `"persisted <commit> to Source"` (`.stdout`) summary line per saved edit. Logs nothing
    ///     when `commit` fails — callers own 100% of failure logging, from the thrown error, to
    ///     their own log sink (`LogCenter`, stderr, `os.Logger`, ...).
    ///   - importBundle: The host-side import hop. Defaults to
    ///     `InProcessEditPersistence.importBundle`; injectable so callers can fake the libgit2 hop
    ///     in tests without touching a real repository. Throws ``MissingBase`` when the host lacks
    ///     the commit the edit is built on.
    public static func exportAndImport(
        commit: String,
        siteID: String,
        control: any LocalContainerControl,
        sourceDirectory: URL,
        onLog: @escaping @Sendable (String, LogCenter.Stream) -> Void,
        importBundle: @Sendable (URL, String, URL) async throws -> Void = { bundle, commit, source in
            // Must match InProcessEditPersistence's own `#if canImport(Darwin)` gate exactly —
            // `#if !os(iOS)` is also true on Linux, where that type doesn't exist at all (#1444
            // CI: this compiled on every macOS run, since Darwin and !iOS agree there, and only
            // broke on the Linux portable-target build).
            #if canImport(Darwin)
            try await InProcessEditPersistence.importBundle(bundle, commit: commit, into: source)
            #else
            throw SiteRuntimePersistenceError.syncFailed("edit persistence is unavailable on this platform")
            #endif
        }
    ) async throws {
        // The top is the edit to save next; anything under it is waiting for it.
        var stack: [ExportedEdit] = []
        defer { for edit in stack { try? FileManager.default.removeItem(at: edit.bundle) } }
        var exported = Set<String>()
        func push(_ commit: String, isEarlier: Bool) async throws {
            let edit = try await export(
                commit: commit, isEarlier: isEarlier, siteID: siteID, control: control, onLog: onLog)
            stack.append(edit)
            guard exported.insert(edit.commit).inserted, stack.count <= maxUnsavedEdits else {
                throw SiteRuntimePersistenceError.syncFailed("an earlier edit this one is built on couldn't be saved")
            }
        }

        try await push(commit, isEarlier: false)
        while let edit = stack.last {
            if let unsaved = await UnsavedEdits.shared.first(of: edit.bases, in: sourceDirectory) {
                try await push(unsaved, isEarlier: true)
                continue
            }
            do {
                try await importBundle(edit.bundle, edit.commit, sourceDirectory)
                onLog("persisted \(edit.commit) to Source", .stdout)
            } catch let missing as MissingBase {
                try await push(missing.commit, isEarlier: true)
                continue
            } catch let error as SiteRuntimePersistenceError where error.isSetAside {
                guard stack.count > 1 else {
                    await UnsavedEdits.shared.remove(edit.commit, in: sourceDirectory)
                    await setAside(commit: edit.commit, siteID: siteID, control: control, sourceDirectory: sourceDirectory, onLog: onLog)
                    throw error
                }
                onLog("earlier edit \(edit.commit) still not saved: \(error.localizedDescription)", .stderr)
            } catch {
                await UnsavedEdits.shared.insert(edit.commit, in: sourceDirectory)
                throw error is SiteRuntimePersistenceError
                    ? error : SiteRuntimePersistenceError.syncFailed(error.localizedDescription)
            }
            await UnsavedEdits.shared.remove(edit.commit, in: sourceDirectory)
            stack.removeLast()
            try? FileManager.default.removeItem(at: edit.bundle)
        }
    }

    /// Exports `commit` from the guest into a temporary bundle file, which the caller removes.
    ///
    /// `isEarlier` says `commit` was found by walking back from a later edit, so it's refused if
    /// it turns out to be one of the host's own commits rather than an edit.
    private static func export(
        commit: String, isEarlier: Bool, siteID: String, control: any LocalContainerControl,
        onLog: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> ExportedEdit {
        // Export exactly the requested commit through stdout as a base64 git bundle. The canonical
        // repo remains mounted read-only, so no guest process can alter its worktree, refs, or hooks.
        let exportScript = #"""
        set -eu
        runtime=/workspace/site
        commit="$1"
        ref=refs/heads/anglesite-persist
        bundle=/tmp/anglesite-persist-$$.bundle
        cleanup() {
          git -C "$runtime" update-ref -d "$ref" >/dev/null 2>&1 || true
          rm -f "$bundle"
        }
        trap cleanup EXIT HUP INT TERM

        full=$(git -C "$runtime" rev-parse "$commit^{commit}")
        if [ "${2:-}" = earlier ] && upstream=$(git -C "$runtime" rev-parse -q --verify '@{u}') \
          && git -C "$runtime" merge-base --is-ancestor "$full" "$upstream"; then
          echo "the site's files no longer have commit $full, which this edit is built on" >&2
          exit 3
        fi
        git -C "$runtime" update-ref "$ref" "$full"
        if parent=$(git -C "$runtime" rev-parse "$full^" 2>/dev/null); then
          git -C "$runtime" bundle create "$bundle" "$ref" "^$parent"
        else
          git -C "$runtime" bundle create "$bundle" "$ref"
        fi
        printf '%s\n' "$full"
        base64 "$bundle"
        """#

        let result: ContainerExecResult
        do {
            result = try await control.exec(
                siteID: siteID,
                argv: ["sh", "-c", exportScript, "anglesite-export", commit] + (isEarlier ? ["earlier"] : []),
                environment: [:],
                workingDirectory: "/workspace/site",
                onOutput: { line, stream in
                    // stdout is the base64 bundle transport, not human-readable diagnostic output.
                    guard stream == .stderr else { return }
                    onLog(line, stream)
                }
            )
        } catch {
            throw SiteRuntimePersistenceError.syncFailed(error.localizedDescription)
        }
        guard result.exitCode == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw SiteRuntimePersistenceError.syncFailed(
                detail.isEmpty ? "git handoff exited \(result.exitCode)" : detail)
        }

        let outputParts = result.stdout.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard outputParts.count == 2 else {
            throw SiteRuntimePersistenceError.syncFailed("container returned an invalid git bundle")
        }
        let fullCommit = String(outputParts[0])
        guard (40...64).contains(fullCommit.count),
              fullCommit.unicodeScalars.allSatisfy({ hexDigits.contains($0) }),
              let bundleData = Data(base64Encoded: String(outputParts[1]), options: .ignoreUnknownCharacters)
        else {
            throw SiteRuntimePersistenceError.syncFailed("container returned an invalid git bundle")
        }

        let bundleURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("anglesite-persist-\(UUID().uuidString).bundle")
        do {
            try bundleData.write(to: bundleURL, options: .atomic)
        } catch {
            throw SiteRuntimePersistenceError.syncFailed(error.localizedDescription)
        }
        return ExportedEdit(commit: fullCommit, bundle: bundleURL, bases: requiredCommits(ofBundle: bundleData))
    }

    /// The commits a git bundle needs its reader to have already: the `-<hash>` lines of its
    /// header. Empty for a self-contained bundle, or data that isn't a bundle.
    static func requiredCommits(ofBundle data: Data) -> [String] {
        var commits: [String] = []
        var rest = data[...]
        var isFirstLine = true
        // The header is text up to the first empty line; the pack after it is binary.
        while let end = rest.firstIndex(of: UInt8(ascii: "\n")), end > rest.startIndex {
            let line = String(decoding: rest[rest.startIndex..<end], as: UTF8.self)
            rest = rest[rest.index(after: end)...]
            if isFirstLine {
                guard line.hasPrefix("# v"), line.hasSuffix(" git bundle") else { return [] }
                isFirstLine = false
            } else if line.hasPrefix("-") {
                commits.append(String(line.dropFirst().prefix { $0 != " " }))
            }
        }
        return commits
    }

    // MARK: - Set aside (#2251)

    /// `argv` (run in the guest working copy) that prints, for each file `commit` touched, a
    /// `F <path>` line, the editor's version as base64 and a `.` line — or `D <path>` if the edit
    /// removed it — and then puts that file back as the guest's `HEAD` has it (removing it if
    /// `HEAD` has none), so the preview stops showing the change and later host syncs see the file
    /// as untouched. Paths are taken literally (`--literal-pathspecs`), so `[slug].astro` is that
    /// file.
    public static func setAsideArgv(commit: String) -> [String] {
        let script = #"""
        set -u
        commit="$1"
        git -c core.quotePath=false diff-tree --no-commit-id --name-only -r "$commit" | while IFS= read -r p; do
          if git cat-file -e "$commit:$p" 2>/dev/null; then
            printf 'F %s\n' "$p"
            git show "$commit:$p" | base64
            printf '.\n'
          else
            printf 'D %s\n' "$p"
          fi
          if git cat-file -e "HEAD:$p" 2>/dev/null; then
            git --literal-pathspecs checkout -q HEAD -- "$p" || printf 'could not restore %s\n' "$p" >&2
          else
            rm -f -- "$p"
          fi
        done
        """#
        return ["sh", "-c", script, "anglesite-set-aside", commit]
    }

    /// Parses ``setAsideArgv(commit:)``'s output: each touched path, with the editor's bytes or
    /// `nil` for a removal. Unsafe paths (absolute, or with a `..` component) are dropped.
    public static func parseSetAside(_ stdout: String) -> [(path: String, contents: Data?)] {
        var files: [(path: String, contents: Data?)] = []
        var current: String?
        var body = ""
        for line in stdout.split(separator: "\n", omittingEmptySubsequences: false) {
            if let path = current {
                if line == "." {
                    if isSafeRelativePath(path), let data = Data(base64Encoded: body, options: .ignoreUnknownCharacters) {
                        files.append((path, data))
                    }
                    current = nil
                    body = ""
                } else {
                    body += line
                }
            } else if line.hasPrefix("F ") {
                current = String(line.dropFirst(2))
            } else if line.hasPrefix("D ") {
                let path = String(line.dropFirst(2))
                if isSafeRelativePath(path) { files.append((path, nil)) }
            }
        }
        return files
    }

    static func isSafeRelativePath(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
    }

    /// Where a set-aside copy goes: `<package>/Config/Set Aside/<time>/`, or `nil` when
    /// `sourceDirectory` isn't a package's `Source/` (no `Config/` beside it).
    public static func setAsideDirectory(for sourceDirectory: URL, at date: Date = Date()) -> URL? {
        let config = sourceDirectory.deletingLastPathComponent().appendingPathComponent("Config", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: config.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return config.appendingPathComponent("Set Aside", isDirectory: true)
            .appendingPathComponent(formatter.string(from: date), isDirectory: true)
    }

    /// Keeps a copy of `commit`'s files with the site and puts them back in the guest. Best
    /// effort: every failure is logged, none thrown — the owner is told the change wasn't saved
    /// either way.
    static func setAside(
        commit: String, siteID: String, control: any LocalContainerControl, sourceDirectory: URL,
        onLog: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async {
        let result: ContainerExecResult
        do {
            result = try await control.exec(
                siteID: siteID, argv: setAsideArgv(commit: commit), environment: [:],
                workingDirectory: "/workspace/site",
                onOutput: { line, stream in
                    guard stream == .stderr else { return }
                    onLog(line, stream)
                })
        } catch {
            onLog("couldn't set aside edit \(commit): \(error.localizedDescription)", .stderr)
            return
        }
        if result.exitCode != 0 {
            onLog("setting aside edit \(commit) exited \(result.exitCode)", .stderr)
        }
        let files = parseSetAside(result.stdout).filter { $0.contents != nil }
        guard !files.isEmpty else { return }
        guard let directory = setAsideDirectory(for: sourceDirectory) else {
            onLog("no place to keep a copy of edit \(commit): the site has no Config folder", .stderr)
            return
        }
        for file in files {
            guard let contents = file.contents else { continue }
            let target = directory.appendingPathComponent(file.path)
            do {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try contents.write(to: target, options: .atomic)
            } catch {
                onLog("couldn't keep a copy of \(file.path): \(error.localizedDescription)", .stderr)
            }
        }
        onLog("kept a copy of the unsaved change in \(directory.path)", .stdout)
    }
}
