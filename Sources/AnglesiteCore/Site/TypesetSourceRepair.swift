import Foundation

/// The "Fix Punctuation" repair for a Markdown file the opt-in typography check found
/// (`fix: "typeset-source"`, category `typography-source`, #2557). The build already shows
/// visitors curly quotes, the right dashes and ellipses; this changes the owner's own file to
/// match, the one time Anglesite changes source for typography, and only on the owner's press.
///
/// The site's own `scripts/typography-check.ts` does the typesetting, in the site's container,
/// so it uses the site's polytypo, settings and per-page language exactly as the build does. It
/// runs with `--print`: it reads the preview's copy of the file and prints the new text with the
/// SHA-256 of the file's bytes, and changes nothing there (a file that isn't UTF-8 text is refused
/// instead, ``Outcome/notUTF8``). This repair then checks that hash against the file on this Mac (a mismatch means the preview hasn't caught up with an edit
/// yet, so nothing is written), writes the new text here, and commits that one file, as
/// ``IgnoreFileRepair`` commits its change. The preview picks the change up from the Mac like any
/// other edit (`HostSourceSync`).
///
/// The owner then publishes or backs up when ready; the safety check runs then, as always.
public struct TypesetSourceRepair: Sendable {
    public enum Outcome: Equatable, Sendable {
        /// The file is fixed and the change is saved.
        case repaired
        /// The check found nothing left to change in the file.
        case alreadyRepaired
        /// The path isn't a Markdown file inside the site's `src/`, or it or a folder on the way
        /// is a symbolic link (a write would replace the link, or land outside `src/`), so the app
        /// won't touch it.
        case refused
        /// The file isn't UTF-8 text, so the check refused to typeset it: decoding it would turn the
        /// unreadable bytes into U+FFFD and writing that back would lose them. Trying again won't
        /// help until the file is saved as UTF-8; the owner changes the quotes themselves.
        case notUTF8
        /// The check couldn't run, its answer couldn't be read, the file changed meanwhile, or
        /// writing or saving failed. The message is for the Debug pane.
        case failed(String)
    }

    /// Runs `argv` in the site's working copy and returns its stdout and exit status. Production
    /// runs it in the site's container; tests answer it directly.
    public typealias Run = @Sendable (_ argv: [String]) async throws -> (stdout: String, exitCode: Int32)
    /// Commits what is staged plus `relPaths`, returning the commit id. Injectable for tests.
    public typealias CommitBatch = @Sendable (_ root: URL, _ relPaths: [String], _ message: String) async -> String?

    private let run: Run
    private let commitBatch: CommitBatch

    public init(run: @escaping Run, commitBatch: CommitBatch? = nil) {
        self.run = run
        self.commitBatch = commitBatch ?? InboxSubmissionCommitter.processGitCommitBatch
    }

    public static let commitMessagePrefix = "style: fix punctuation"

    /// The command the site runs for `path` (already validated).
    public static func argv(path: String) -> [String] {
        ["npx", "tsx", "scripts/typography-check.ts", "--fix", path, "--print"]
    }

    /// `typography-check.ts --fix … --print`'s answer for one file.
    struct PrintedFile: Decodable, Equatable {
        let file: String
        let changes: Int?
        let inputSha256: String?
        let content: String?
        let error: String?
        /// Set with `error` when the refusal has a kind the app words for the owner: `not-utf8`.
        let errorCode: String?
    }

    /// `errorCode` for a file whose bytes aren't UTF-8 text.
    static let notUTF8ErrorCode = "not-utf8"

    private struct PrintReport: Decodable {
        let version: Int
        let files: [PrintedFile]
    }

    /// The report's entry for `path`, or `nil` when the output isn't the version-1 report.
    static func printedFile(from stdout: String, path: String) -> PrintedFile? {
        // The report is the last line; npm or tsx may print notices before it.
        let lines = stdout.split(whereSeparator: \.isNewline)
        guard let last = lines.last(where: { $0.hasPrefix("{") }),
              let report = try? JSONDecoder().decode(PrintReport.self, from: Data(last.utf8)),
              report.version == 1
        else { return nil }
        return report.files.first { $0.file == path }
    }

    /// Applies the repair to `relPath` (the scan's site-relative `file`) in `sourceDirectory`.
    public func repair(sourceDirectory: URL, relPath: String) async -> Outcome {
        guard let path = Self.validatedPath(relPath) else { return .refused }
        guard !Self.passesThroughSymbolicLink(path, in: sourceDirectory) else { return .refused }
        let output: (stdout: String, exitCode: Int32)
        do {
            output = try await run(Self.argv(path: path))
        } catch {
            return .failed("Couldn't run the punctuation check: \(error.localizedDescription)")
        }
        guard let printed = Self.printedFile(from: output.stdout, path: path) else {
            return .failed("The punctuation check gave no answer for \(path) (exit \(output.exitCode)).")
        }
        if printed.errorCode == Self.notUTF8ErrorCode { return .notUTF8 }
        if let error = printed.error { return .failed("The punctuation check refused \(path): \(error)") }
        guard let changes = printed.changes, let expected = printed.inputSha256 else {
            return .failed("The punctuation check's answer for \(path) is incomplete.")
        }
        if changes == 0 { return .alreadyRepaired }
        guard let content = printed.content else {
            return .failed("The punctuation check's answer for \(path) has no text.")
        }
        let fileURL = sourceDirectory.appendingPathComponent(path)
        guard let current = try? Data(contentsOf: fileURL) else {
            return .failed("Couldn't read \(path).")
        }
        guard PortableSHA256.hexDigest(of: current) == expected else {
            return .failed("\(path) on this Mac differs from the preview's copy, so it wasn't changed. Try again in a moment.")
        }
        do {
            try Data(content.utf8).write(to: fileURL, options: .atomic)
        } catch {
            return .failed("Couldn't write \(path): \(error.localizedDescription)")
        }
        guard await commitBatch(sourceDirectory, [path], "\(Self.commitMessagePrefix) in \(path)") != nil else {
            return .failed("Fixed \(path), but couldn't save the change as a new version.")
        }
        return .repaired
    }

    /// Whether `path` (already validated), or any folder on the way to it, is a symbolic link in
    /// `sourceDirectory`. An `.atomic` write would replace a linked file with a regular one, and a
    /// linked folder could lead the write outside `src/`, so such a path is refused.
    static func passesThroughSymbolicLink(_ path: String, in sourceDirectory: URL,
                                          fileManager: FileManager = .default) -> Bool {
        var url = sourceDirectory
        for segment in path.split(separator: "/") {
            url.appendPathComponent(String(segment))
            // `attributesOfItem` doesn't follow a link, unlike `fileExists(atPath:isDirectory:)`.
            let type = (try? fileManager.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
            if type == .typeSymbolicLink { return true }
        }
        return false
    }

    /// `relPath` normalised, or `nil` unless it names a Markdown file (`.md`, `.mdx`) inside the
    /// site's `src/`: relative, no `.` or `..` segments, no empty segments. The script checks the
    /// same again, and also refuses a symlink that leads out of `src/`.
    public static func validatedPath(_ relPath: String) -> String? {
        var path = relPath.replacingOccurrences(of: "\\", with: "/")
        while path.hasPrefix("./") { path.removeFirst(2) }
        guard !path.isEmpty, !path.hasPrefix("/") else { return nil }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        guard segments.count >= 2, segments[0] == "src" else { return nil }
        let name = segments[segments.count - 1].lowercased()
        guard name.hasSuffix(".md") || name.hasSuffix(".mdx"), name != ".md", name != ".mdx" else { return nil }
        return path
    }
}
