import Foundation
#if canImport(Darwin)
import SwiftGit2
import Clibgit2
#endif

/// Adds the template's Worker to a static site that has none (#2773). A site that comes from
/// elsewhere has no Worker of Anglesite's, and it needs one as soon as its owner turns on a feature
/// that runs in it. The code goes in only when the owner says so, because it changes the site's own
/// build settings and can replace files in a `worker/` of the site's own. From then on the Worker is
/// the app's to keep current, as on every other site (#2642).
extension StaticSiteWorker {
    /// Whether a site can get the Worker, and what that changes.
    public enum Addition: Sendable, Equatable {
        /// The site has a Worker already, or it is of a kind that brings its own.
        case notNeeded
        /// The Worker can be added. `replacing` has the site's own files, by `Source/`-relative path,
        /// that are where the Worker's go and that differ from them.
        case available(replacing: [String])
        /// The site can't run today's Worker code.
        case blocked(Blocker)
    }

    /// Why the Worker wasn't added.
    public enum AdditionError: Error, Sendable, Equatable {
        /// The site changed since the owner was asked: other files of its own would be replaced, or
        /// the Worker can't be added now.
        case siteChanged
        /// The site's own files couldn't be saved in its history first, so they weren't replaced.
        case ownFilesNotSaved([String])
        /// The site's `.gitignore` leaves these files of the Worker out of its history, and a publish
        /// builds only what is there.
        case leftOutOfHistory([String])
        /// The commit failed. A publish builds only what is in the history, so the entry is out again.
        case notCommitted
    }

    /// The message of the commit that adds the Worker.
    static let additionMessage = "feat: add Anglesite's server code"

    /// Finds whether the site can get the Worker, and changes nothing. The site's packages must be
    /// there already: opening the site adds them (``ExistingSiteMigration``).
    ///
    /// - Parameters:
    ///   - sourceDirectory: The site's `Source/`.
    ///   - templateDirectory: The app's template, or `nil` when it can't be found.
    public static func addition(sourceDirectory: URL, templateDirectory: URL?) -> Addition {
        guard case .anglesite = SiteEditingSurfaces.forSourceDirectory(sourceDirectory).kind,
              !hasWorker(sourceDirectory: sourceDirectory) else { return .notNeeded }
        guard let templateDirectory else { return .blocked(.packages([])) }
        if let blocker = blocker(
            sourceDirectory: sourceDirectory, templateRoot: templateDirectory, applying: DependencySyncOffers()) {
            return .blocked(blocker)
        }
        let own = TemplateScriptsManifest.workerFiles(templateRoot: templateDirectory).filter { file in
            let site = sourceDirectory.appendingPathComponent(file.sitePath)
            guard FileManager.default.fileExists(atPath: site.path) else { return false }
            // One that can't be read counts too: what is there is still the owner's.
            guard let text = try? Data(contentsOf: site) else { return true }
            return text != (try? Data(contentsOf: templateDirectory.appendingPathComponent(file.templatePath)))
        }
        return .available(replacing: own.map(\.sitePath))
    }

    /// Adds the Worker, with the changes in the site's settings that it needs, in one commit. The
    /// site's own files that it replaces are in the site's history first.
    ///
    /// - Parameters:
    ///   - replacing: The files that the owner agreed to replace, from
    ///     ``addition(sourceDirectory:templateDirectory:)``.
    ///   - sourceDirectory: The site's `Source/`.
    ///   - configDirectory: The site's `Config/`.
    ///   - templateDirectory: The app's template.
    ///   - gitCommitBatch: Makes the commits; for tests.
    /// - Throws: ``AdditionError``, or ``TemplateScriptsSyncApplier/ApplyError`` for a file that can't
    ///   be written. After any error the site has no Worker still, and this can run again.
    public static func add(
        replacing: [String], sourceDirectory: URL, configDirectory: URL, templateDirectory: URL,
        gitCommitBatch: (@Sendable (URL, [String], String) async -> String?)? = nil
    ) async throws {
        // Resolved here, not as a default argument: see `ExistingSiteMigration.run` (#1990).
        let gitCommitBatch = gitCommitBatch ?? InboxSubmissionCommitter.processGitCommitBatch
        guard case .available(let own) = addition(
            sourceDirectory: sourceDirectory, templateDirectory: templateDirectory),
            Set(own).isSubset(of: replacing) else { throw AdditionError.siteChanged }
        let paths = TemplateScriptsManifest.workerFiles(templateRoot: templateDirectory).map(\.sitePath)
        let ignored = await ignoredPaths(among: paths, in: sourceDirectory)
        if !ignored.isEmpty { throw AdditionError.leftOutOfHistory(ignored) }
        if !own.isEmpty {
            var unsaved = await ExistingSiteMigrationCommitter.saveOwnText(
                of: own, sourceDirectory: sourceDirectory, gitCommitBatch: gitCommitBatch)
            // That doesn't tell of a file that git doesn't list, or of a site with no history, and
            // there the owner's text would be gone.
            for path in own where !unsaved.contains(path) {
                if await IgnoreFileRepair.readHead(sourceDirectory, path)?.hasPath != true { unsaved.append(path) }
            }
            if !unsaved.isEmpty { throw AdditionError.ownFilesNotSaved(unsaved.sorted()) }
        }

        var changed: [String] = []
        let written = Result {
            try prepare(sourceDirectory: sourceDirectory, changed: &changed)
            // The entry last: with it the site has a Worker.
            for path in paths.filter({ $0 != entryPath }) + [entryPath] {
                try TemplateScriptsSyncApplier.applyQueued(
                    [.create(relativePath: path)], sourceDirectory: sourceDirectory,
                    configDirectory: configDirectory, templateDirectory: templateDirectory)
                changed.append(path)
            }
        }
        // What was written before a failure too: a second try finds it in place and leaves it out.
        let committed = await ExistingSiteMigrationCommitter.commit(
            touchedPaths: changed, sourceDirectory: sourceDirectory, configDirectory: configDirectory,
            message: additionMessage, gitCommitBatch: gitCommitBatch)
        try written.get()
        if !committed {
            try? FileManager.default.removeItem(at: sourceDirectory.appendingPathComponent(entryPath))
            throw AdditionError.notCommitted
        }
    }

    /// Those of `paths` that the site's ignore rules keep out of its history. The commit wouldn't have
    /// them, and on a Mac it wouldn't say so.
    private static func ignoredPaths(among paths: [String], in sourceDirectory: URL) async -> [String] {
        #if canImport(Darwin)
        SwiftGit2Bootstrap.ensureInitialized
        guard case .success(let repo) = Repository.at(sourceDirectory) else { return [] }
        return paths.filter { path in
            var ignored: Int32 = 0
            return git_ignore_path_is_ignored(&ignored, repo.pointer, path) == GIT_OK.rawValue && ignored == 1
        }
        #else
        // Its exit code is 1 when there are none.
        let result = try? await ProcessSupervisor.shared.run(
            source: "git:server-code", executable: URL(fileURLWithPath: "/usr/bin/git"),
            arguments: ["check-ignore", "--"] + paths, currentDirectoryURL: sourceDirectory)
        return result?.stdout.split(whereSeparator: \.isNewline).map(String.init) ?? []
        #endif
    }
}
