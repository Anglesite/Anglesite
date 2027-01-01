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
/// One that still can't be saved holds back later edits to the same files only.
public enum ContainerEditExport {
    /// The host doesn't have `commit`, which the edit being imported is built on. Thrown by an
    /// `importBundle` before it changes anything, and answered by saving that earlier edit first.
    public struct MissingBase: Error, Equatable {
        /// The full hash of the missing guest commit.
        public let commit: String

        /// - Parameter commit: The full hash of the missing guest commit.
        public init(commit: String) { self.commit = commit }
    }

    /// The commit being imported isn't an edit (#2591): the sidecar adds it under an edit to a file
    /// another app changed, to hold the version the edit started from. Thrown by an `importBundle`
    /// that has taken in its objects and written nothing.
    public struct OutsideChange: Error, Equatable {
        /// Such a commit's subject. Must match `OUTSIDE_CHANGE_SUBJECT` in the sidecar's
        /// `server/edit-history.mjs`.
        static let subject = "anglesite: outside change"

        /// Creates the error.
        public init() {}
    }

    /// Edits that failed to save, oldest first, to try again with the next one.
    private actor UnsavedEdits {
        static let shared = UnsavedEdits()
        /// By `Source/` path, since the same edit to a copied site has the same hash.
        private var commits: [String: [String]] = [:]

        func commits(in source: URL) -> [String] { commits[source.path] ?? [] }
        func insert(_ commit: String, in source: URL) {
            guard !commits(in: source).contains(commit) else { return }
            commits[source.path, default: []].append(commit)
        }
        func remove(_ commit: String, in source: URL) { commits[source.path]?.removeAll { $0 == commit } }
    }

    private struct ExportedEdit {
        let commit: String
        let bundle: URL
    }

    /// How many edits the host never got one call goes back through, so a guest whose history the
    /// host no longer shares fails instead of walking all of it.
    static let maxMissingEdits = 100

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
    /// One of those that clashes with another app's change is given up, with a copy kept as for any
    /// set-aside; the owner was told when it failed. One that fails some other way is kept for next
    /// time, and `commit` fails with the same error if it touches any of the same files.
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
    ///     the commit the edit is built on, and ``OutsideChange`` when there's no edit to save.
    public static func exportAndImport(
        commit: String,
        siteID: String,
        control: any LocalContainerControl,
        sourceDirectory: URL,
        onLog: @escaping @Sendable (String, LogCenter.Stream) -> Void,
        importBundle: @escaping @Sendable (URL, String, URL) async throws -> Void = { bundle, commit, source in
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
        var run = SaveRun(
            siteID: siteID, control: control, sourceDirectory: sourceDirectory, onLog: onLog, importBundle: importBundle)
        defer { for bundle in run.bundles { try? FileManager.default.removeItem(at: bundle) } }
        try await run.save(commit)
    }

    /// One call's work: the requested edit, and the unsaved ones before it.
    private struct SaveRun {
        let siteID: String
        let control: any LocalContainerControl
        let sourceDirectory: URL
        let onLog: @Sendable (String, LogCenter.Stream) -> Void
        let importBundle: @Sendable (URL, String, URL) async throws -> Void

        /// Every temporary file made, for the caller to remove.
        private(set) var bundles: [URL] = []
        /// Earlier edits that couldn't be saved this time. An edit to any of the same files has to
        /// wait for them: it holds their changes too, and saving them after it would undo it.
        private var held: [String: (paths: Set<String>, error: SiteRuntimePersistenceError)] = [:]
        /// Edits the host turned out not to have.
        private var missing: Set<String> = []

        init(
            siteID: String, control: any LocalContainerControl, sourceDirectory: URL,
            onLog: @escaping @Sendable (String, LogCenter.Stream) -> Void,
            importBundle: @escaping @Sendable (URL, String, URL) async throws -> Void
        ) {
            self.siteID = siteID
            self.control = control
            self.sourceDirectory = sourceDirectory
            self.onLog = onLog
            self.importBundle = importBundle
        }

        mutating func save(_ commit: String) async throws {
            let edit = try await export(commit)
            let unsaved = await UnsavedEdits.shared.commits(in: sourceDirectory)
            if !unsaved.isEmpty {
                let touched = try await touchedPaths(of: unsaved, before: edit.commit)
                for earlier in unsaved {
                    guard let paths = touched[earlier] else {
                        // From before the site was reopened: the new guest has none of those edits.
                        await UnsavedEdits.shared.remove(earlier, in: sourceDirectory)
                        continue
                    }
                    if let error = heldError(for: paths) {
                        held[earlier] = (paths, error)
                    } else {
                        try await saveEarlier(earlier)
                    }
                }
            }
            try await save(edit, isEarlier: false)
        }

        private mutating func saveEarlier(_ commit: String) async throws {
            try await save(try await export(commit, isEarlier: true), isEarlier: true)
        }

        /// Imports `edit`, first saving any edit under it that the host never got. An earlier edit
        /// that fails is held and logged; the requested one throws.
        private mutating func save(_ exported: ExportedEdit, isEarlier: Bool) async throws {
            var edit = exported
            var included = Set<String>()
            while true {
                if !held.isEmpty {
                    let paths = try await touchedPaths(of: [edit.commit], before: edit.commit)[edit.commit] ?? []
                    if let error = heldError(for: paths) {
                        await UnsavedEdits.shared.insert(edit.commit, in: sourceDirectory)
                        guard isEarlier else { throw error }
                        held[edit.commit] = (paths, error)
                        return
                    }
                }
                do {
                    try await importBundle(edit.bundle, edit.commit, sourceDirectory)
                    onLog("persisted \(edit.commit) to Source", .stdout)
                } catch let base as MissingBase where held[base.commit] != nil {
                    // Held without being sent. This edit needs it there, though not saved.
                    guard included.insert(base.commit).inserted else { throw Self.missingEarlierEdit }
                    edit = try await export(edit.commit, including: base.commit, isEarlier: isEarlier)
                    continue
                } catch let base as MissingBase {
                    guard missing.insert(base.commit).inserted, missing.count <= maxMissingEdits else { throw Self.missingEarlierEdit }
                    try await saveEarlier(base.commit)
                    continue
                } catch is OutsideChange {
                    onLog("\(edit.commit) only holds another app's change; nothing to save", .stdout)
                } catch let error as SiteRuntimePersistenceError where error.isSetAside {
                    await UnsavedEdits.shared.remove(edit.commit, in: sourceDirectory)
                    // An earlier edit's files stay as they are in the guest: later edits are on top.
                    await setAside(
                        commit: edit.commit, restoringGuest: !isEarlier, siteID: siteID, control: control,
                        sourceDirectory: sourceDirectory, onLog: onLog)
                    guard isEarlier else { throw error }
                    onLog(ConsoleLevel.error.marking("gave up on earlier edit \(edit.commit): \(error.localizedDescription)"), .stderr)
                } catch {
                    let error = error as? SiteRuntimePersistenceError ?? .syncFailed(error.localizedDescription)
                    await UnsavedEdits.shared.insert(edit.commit, in: sourceDirectory)
                    guard isEarlier else { throw error }
                    onLog(ConsoleLevel.warn.marking("earlier edit \(edit.commit) still not saved: \(error.localizedDescription)"), .stderr)
                    held[edit.commit] = (try await touchedPaths(of: [edit.commit], before: edit.commit)[edit.commit] ?? [], error)
                    return
                }
                await UnsavedEdits.shared.remove(edit.commit, in: sourceDirectory)
                return
            }
        }

        private static let missingEarlierEdit = SiteRuntimePersistenceError.syncFailed(
            "an earlier edit this one is built on couldn't be sent")

        private func heldError(for paths: Set<String>) -> SiteRuntimePersistenceError? {
            held.values.first { !$0.paths.isDisjoint(with: paths) }?.error
        }

        private mutating func export(
            _ commit: String, including oldest: String? = nil, isEarlier: Bool = false
        ) async throws -> ExportedEdit {
            let edit = try await ContainerEditExport.export(
                commit: commit, including: oldest, isEarlier: isEarlier, siteID: siteID, control: control, onLog: onLog)
            bundles.append(edit.bundle)
            return edit
        }

        /// The files each of `commits` touches, leaving out any commit that isn't `tip` or one of
        /// the edits before it.
        private func touchedPaths(of commits: [String], before tip: String) async throws -> [String: Set<String>] {
            let script = #"""
            tip="$1"; shift
            for c in "$@"; do
              git merge-base --is-ancestor "$c" "$tip" 2>/dev/null || continue
              printf 'C %s\n' "$c"
              git -c core.quotePath=false diff-tree --no-commit-id --name-only -r "$c" | sed 's/^/P /'
            done
            """#
            let onLog = self.onLog
            let result: ContainerExecResult
            do {
                result = try await control.exec(
                    siteID: siteID, argv: ["sh", "-c", script, "anglesite-edit-paths", tip] + commits, environment: [:],
                    workingDirectory: "/workspace/site",
                    onOutput: { line, stream in
                        // stdout is data, not diagnostic output.
                        guard stream == .stderr else { return }
                        onLog(line, stream)
                    })
            } catch {
                throw SiteRuntimePersistenceError.syncFailed(error.localizedDescription)
            }
            guard result.exitCode == 0 else {
                throw SiteRuntimePersistenceError.syncFailed("reading the unsaved edits exited \(result.exitCode)")
            }
            var touched: [String: Set<String>] = [:]
            var current: String?
            for line in result.stdout.split(separator: "\n") {
                if line.hasPrefix("C ") {
                    current = String(line.dropFirst(2))
                    touched[String(line.dropFirst(2))] = []
                } else if line.hasPrefix("P "), let current {
                    touched[current]?.insert(String(line.dropFirst(2)))
                }
            }
            return touched
        }
    }

    /// Exports `commit` from the guest into a temporary bundle file, which the caller removes.
    ///
    /// The bundle also carries the commits before it back to `oldest`, if given. `isEarlier` says
    /// `commit` was found by walking back from a later edit, so it's refused if it turns out to be
    /// one of the host's own commits rather than an edit.
    private static func export(
        commit: String, including oldest: String?, isEarlier: Bool, siteID: String, control: any LocalContainerControl,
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
        if parent=$(git -C "$runtime" rev-parse "${3:-$full}^" 2>/dev/null); then
          git -C "$runtime" bundle create "$bundle" "$ref" "^$parent"
        else
          git -C "$runtime" bundle create "$bundle" "$ref"
        fi
        printf '%s\n' "$full"
        base64 < "$bundle"
        """#

        let options = isEarlier || oldest != nil
            ? [isEarlier ? "earlier" : "requested"] + (oldest.map { [$0] } ?? []) : []
        let result: ContainerExecResult
        do {
            result = try await control.exec(
                siteID: siteID,
                argv: ["sh", "-c", exportScript, "anglesite-export", commit] + options,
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
        return ExportedEdit(commit: fullCommit, bundle: bundleURL)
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
    ///
    /// - Parameters:
    ///   - commit: The edit to set aside.
    ///   - restoringGuest: Pass `false` to only print the files, and leave them as they are.
    /// - Returns: The arguments to run.
    public static func setAsideArgv(commit: String, restoringGuest: Bool = true) -> [String] {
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
          [ "$2" = restore ] || continue
          if git cat-file -e "HEAD:$p" 2>/dev/null; then
            git --literal-pathspecs checkout -q HEAD -- "$p" || printf 'could not restore %s\n' "$p" >&2
          else
            rm -f -- "$p"
          fi
        done
        """#
        return ["sh", "-c", script, "anglesite-set-aside", commit, restoringGuest ? "restore" : "keep"]
    }

    /// Parses ``setAsideArgv(commit:restoringGuest:)``'s output: each touched path, with the
    /// editor's bytes or `nil` for a removal. Unsafe paths (absolute, or with a `..` component)
    /// are dropped.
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

    /// Keeps a copy of `commit`'s files with the site and, when `restoringGuest`, puts them back in
    /// the guest. Best effort: every failure is logged, none thrown — the owner is told the change wasn't saved
    /// either way.
    static func setAside(
        commit: String, restoringGuest: Bool = true, siteID: String, control: any LocalContainerControl,
        sourceDirectory: URL, onLog: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async {
        let result: ContainerExecResult
        do {
            result = try await control.exec(
                siteID: siteID, argv: setAsideArgv(commit: commit, restoringGuest: restoringGuest), environment: [:],
                workingDirectory: "/workspace/site",
                onOutput: { line, stream in
                    guard stream == .stderr else { return }
                    onLog(line, stream)
                })
        } catch {
            onLog(ConsoleLevel.error.marking("couldn't set aside edit \(commit): \(error.localizedDescription)"), .stderr)
            return
        }
        if result.exitCode != 0 {
            onLog(ConsoleLevel.error.marking("setting aside edit \(commit) exited \(result.exitCode)"), .stderr)
        }
        let files = parseSetAside(result.stdout).filter { $0.contents != nil }
        guard !files.isEmpty else { return }
        guard let directory = setAsideDirectory(for: sourceDirectory) else {
            onLog(ConsoleLevel.error.marking("no place to keep a copy of edit \(commit): the site has no Config folder"), .stderr)
            return
        }
        for file in files {
            guard let contents = file.contents else { continue }
            let target = directory.appendingPathComponent(file.path)
            do {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try contents.write(to: target, options: .atomic)
            } catch {
                onLog(ConsoleLevel.error.marking("couldn't keep a copy of \(file.path): \(error.localizedDescription)"), .stderr)
            }
        }
        onLog("kept a copy of the unsaved change in \(directory.path)", .stdout)
    }
}
