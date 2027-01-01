import Foundation

/// One saved version of a site: the id of a Git commit.
public struct SharedCopyVersion: Sendable, Hashable, CustomStringConvertible {
    /// The commit's full id, in hexadecimal.
    public let id: String
    public var description: String { id }

    /// - Parameter id: A full commit id. Anything else gives `nil`, so that no other text can get
    ///   into a Git command.
    public init?(_ id: String) {
        guard id.utf8.count == 40 || id.utf8.count == 64, id.utf8.allSatisfy({ "0123456789abcdef".utf8.contains($0) }) else { return nil }
        self.id = id
    }
}

/// A file that differs between two versions.
public struct SharedCopyChange: Sendable, Hashable {
    /// What happened to the file.
    public enum Kind: Sendable, Hashable {
        case added, changed, deleted
    }

    /// What Git keeps under the path.
    public enum Form: Sendable, Hashable {
        case file
        /// A file that is a program.
        case executable
        /// A link to another path, or another repository. The app never writes one.
        case other
    }

    /// The file's path in `Source/`, with `/` between folders.
    public let path: String
    public let kind: Kind
    /// The form in the newer version, or in the older one for a file that was deleted.
    public let form: Form

    /// - Parameters:
    ///   - path: The file's path in `Source/`.
    ///   - kind: What happened to it.
    ///   - form: What it is.
    public init(path: String, kind: Kind, form: Form = .file) {
        self.path = path
        self.kind = kind
        self.form = form
    }

    init(path: String, kind: Kind, mode: UInt32) {
        self.init(path: path, kind: kind, form: mode == 0o100755 ? .executable : mode & 0o170000 == 0o100000 ? .file : .other)
    }
}

/// One entry of a shared site's history: who published, when, and what.
public struct SharedCopyPublish: Sendable, Hashable, Identifiable {
    public let version: SharedCopyVersion
    /// The name of the person.
    public let author: String
    public let date: Date
    /// The first line of what they wrote about it.
    public let message: String

    public var id: SharedCopyVersion { version }
}

/// The person whose name a published version has.
public struct SharedCopyAuthor: Codable, Sendable, Hashable {
    public let name: String
    public let email: String

    /// - Parameters:
    ///   - name: The person's name. An empty one becomes "Anglesite".
    ///   - email: The address for the site's history, which everyone with the shared copy can read.
    ///     An empty one becomes an address of Anglesite's.
    public init(name: String, email: String) {
        // Git keeps both on one line, with the address between `<` and `>`.
        func clean(_ text: String) -> String {
            String(text.unicodeScalars.map { $0 == "<" || $0 == ">" || $0.value < 0x20 ? " " : Character($0) })
                .trimmingCharacters(in: CharacterSet(charactersIn: " .,:;\"'"))
        }
        self.name = clean(name).isEmpty ? "Anglesite" : clean(name)
        self.email = clean(email).isEmpty ? "noreply@anglesite.app" : clean(email)
    }
}

/// Why Git's work with the shared copy failed.
public struct SharedCopyFailure: Error, Sendable, Equatable {
    /// For the log and a Details disclosure. It is not worded for the owner.
    public let reason: String
}

/// A site that several people edit, each with a full copy on their own computer. This is the Git
/// work between one person's copy and the shared one: get a first copy, get what is new, compare
/// two versions, and send a version if nobody was faster.
///
/// A Mac uses libgit2, because the sandbox of the app can't start the `git` program. Windows and
/// Linux use that program. Both engines do only small steps. What decides if a version can go out
/// is here, once, and the same tests run on both.
///
/// It doesn't change the files of the site, apart from the first copy, and it doesn't check them:
/// the caller runs the checks of a publish before ``send(_:onto:message:author:)``.
public struct SharedCopy: Sendable {
    /// The result of ``send(_:onto:message:author:)``.
    public enum SendResult: Sendable, Equatable {
        /// The shared copy has the files now, as this version. Someone can have sent another one after it.
        case sent(SharedCopyVersion)
        /// The shared copy has exactly these files already.
        case unchanged
        /// Someone else sent a version first, so nothing was sent. Merge it, then try again. `nil`
        /// when the shared copy has no version any more.
        case overtaken(newest: SharedCopyVersion?)
    }

    /// The branch that is the live site.
    static let branch = "main"
    static let trackingRef = "refs/remotes/origin/\(branch)"

    /// The site's `Source/`.
    public let directory: URL
    let engine: any SharedCopyEngine

    /// The copy in `directory`, with the engine for this system.
    ///
    /// - Parameter directory: The site's `Source/`, whose remote `origin` is the shared copy.
    public init(directory: URL) {
        self.init(directory: directory, engine: SharedCopyEngines.live)
    }

    init(directory: URL, engine: any SharedCopyEngine) {
        self.directory = directory
        self.engine = engine
    }

    /// Makes the first copy on this computer.
    ///
    /// - Parameters:
    ///   - address: The address of the shared copy.
    ///   - directory: Where the site's `Source/` goes. It must not exist, or be empty.
    /// - Returns: The new copy.
    /// - Throws: ``SharedCopyFailure``, or `CancellationError`. Nothing is left in `directory` then.
    public static func make(from address: String, at directory: URL) async throws -> SharedCopy {
        try await make(from: address, at: directory, engine: SharedCopyEngines.live)
    }

    static func make(from address: String, at directory: URL, engine: any SharedCopyEngine) async throws -> SharedCopy {
        let copy = try await download(from: address, at: directory, engine: engine)
        do {
            try await copy.writeFiles()
            try Task.checkCancellation()
            return copy
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    /// The first part of ``make(from:at:)``: the copy has all versions, and no files of the site yet. So
    /// their names can be checked before ``writeFiles()`` makes them.
    static func download(from address: String, at directory: URL, engine: any SharedCopyEngine) async throws -> SharedCopy {
        // Checked before anything that can clean up after itself: what is there now is never deleted.
        if (try? FileManager.default.attributesOfItem(atPath: directory.path)) != nil {
            guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path), files.isEmpty else {
                throw SharedCopyFailure(reason: "\(directory.path) is there already and isn't an empty folder")
            }
        }
        do {
            try await engine.clone(from: address, to: directory)
            try Task.checkCancellation()
            let copy = SharedCopy(directory: directory, engine: engine)
            guard try await copy.saved() == engine.version(of: trackingRef, in: directory) else {
                throw SharedCopyFailure(reason: "the main branch of the shared copy isn't named \(branch)")
            }
            return copy
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    /// Writes the site's files as they are in the saved version, over what is in the folder.
    func writeFiles() async throws {
        if try await saved() != nil { try await engine.writeFiles(in: directory) }
    }

    /// The version that is saved on this computer; `nil` when nothing is saved yet.
    public func saved() async throws -> SharedCopyVersion? {
        try await engine.version(of: "HEAD", in: directory)
    }

    /// The newest version of the shared copy that is on this computer. It uses no network.
    func newestHere() async throws -> SharedCopyVersion? { try await engine.version(of: Self.trackingRef, in: directory) }

    /// Gets what is new in the shared copy. The site's own files stay as they are.
    ///
    /// - Returns: The newest version there; `nil` when the shared copy is empty.
    /// - Throws: ``SharedCopyFailure``, also when there is no connection.
    public func get() async throws -> SharedCopyVersion? {
        try await engine.fetch(in: directory)
        return try await engine.version(of: Self.trackingRef, in: directory)
    }

    /// Compares two versions.
    ///
    /// - Parameters:
    ///   - old: The version to start from; `nil` for an empty site.
    ///   - new: The version to compare it with.
    /// - Returns: The files that differ, sorted by path. A file with a new name is one that was
    ///   deleted and one that was added.
    /// - Throws: ``SharedCopyFailure`` when a version isn't on this computer.
    public func changes(from old: SharedCopyVersion?, to new: SharedCopyVersion) async throws -> [SharedCopyChange] {
        if old == new { return [] }
        return try await engine.changes(from: old, to: new, in: directory)
            .sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
    }

    /// Reads a file of a version, byte for byte as it was saved.
    ///
    /// - Parameters:
    ///   - path: The file's path in `Source/`, with `/` between folders.
    ///   - version: The version to read from.
    /// - Returns: The contents; `nil` when the version has no such file.
    /// - Throws: ``SharedCopyFailure``.
    public func contents(of path: String, at version: SharedCopyVersion) async throws -> Data? {
        try await engine.contents(of: path, at: version, in: directory)
    }

    /// The versions that came after another one, newest first.
    ///
    /// - Parameters:
    ///   - old: The version to start after; `nil` for the whole history.
    ///   - new: The newest version to include.
    ///   - limit: The most entries to give.
    /// - Returns: The entries.
    /// - Throws: ``SharedCopyFailure``.
    public func publishes(after old: SharedCopyVersion?, upTo new: SharedCopyVersion, limit: Int = 50) async throws -> [SharedCopyPublish] {
        if old == new { return [] }
        return try await engine.publishes(after: old, upTo: new, limit: limit, in: directory)
    }

    /// Saves files of the site on this computer, and nothing else that changed there. The caller has
    /// the site's turn in ``SiteHistoryQueue``.
    ///
    /// - Parameters:
    ///   - written: The files to save as they are now.
    ///   - deleted: The files that are gone.
    ///   - message: What the change is, for the history on this computer.
    ///   - author: Whose change it is.
    /// - Returns: The saved version. It is the one before when these files have no change.
    /// - Throws: ``SharedCopyFailure``.
    func save(written: [String], deleted: [String], message: String, author: SharedCopyAuthor) async throws -> SharedCopyVersion {
        try await engine.save(written: written, deleted: deleted, message: message, author: author, in: directory)
    }

    /// Sends the files of a saved version as one new version of the shared copy, with the person's
    /// name. The steps in between, such as each saved edit, stay on this computer.
    ///
    /// It never replaces another person's version: the new one comes directly after `newest`, and
    /// the shared copy takes it only while `newest` is still the last one. When the branch was deleted
    /// there, the new version puts it back with its whole history.
    ///
    /// - Parameters:
    ///   - saved: The version whose files to send.
    ///   - newest: The version of the shared copy that `saved` already contains, from ``get()``;
    ///     `nil` when the shared copy was empty.
    ///   - message: What the version is, for the site's history.
    ///   - author: Who sends it.
    /// - Returns: Whether the version is there, or who was faster.
    /// - Throws: ``SharedCopyFailure`` when it isn't known if the version is there, or when the
    ///   shared copy refused it for another reason.
    public func send(
        _ saved: SharedCopyVersion, onto newest: SharedCopyVersion?, message: String, author: SharedCopyAuthor
    ) async throws -> SendResult {
        if let newest, try await engine.tree(of: newest, in: directory) == engine.tree(of: saved, in: directory) { return .unchanged }
        let version = try await engine.commit(filesOf: saved, after: newest, message: message, author: author, in: directory)
        do {
            try await engine.push(version, in: directory)
        } catch let failure {
            // The connection can end after the version arrived, and someone else can be faster. What
            // the shared copy has now tells which it was, and no text of a server is needed for that.
            let current: SharedCopyVersion?
            do { current = try await get() } catch { throw failure }
            if let current, try await engine.isVersion(version, in: current, in: directory) { return .sent(version) }
            if current != newest { return .overtaken(newest: current) }
            throw failure
        }
        do {
            try await engine.record(version, in: directory)
        } catch {
            // The version is there. The next `get()` notes it.
            await LogCenter.shared.append(
                source: SharedCopyEngines.logSource, stream: .stderr, text: "the sent version couldn't be noted on this computer: \(error)")
        }
        return .sent(version)
    }
}

/// The steps that libgit2 and the `git` program each do in their own way. ``SharedCopy`` puts them
/// together.
protocol SharedCopyEngine: Sendable {
    /// Makes a full copy of the repository at `address`, and writes none of the site's files.
    func clone(from address: String, to directory: URL) async throws
    /// Writes the files of `HEAD`, which has a version, over what is there.
    func writeFiles(in directory: URL) async throws
    /// Gets the new versions from `origin`, and forgets a branch that isn't there any more.
    func fetch(in directory: URL) async throws
    /// The version that a name such as `HEAD` stands for; `nil` when there is none. It throws when the
    /// name is there and its version can't be read.
    func version(of reference: String, in directory: URL) async throws -> SharedCopyVersion?
    /// Whether `version` is `newer` or comes before it.
    func isVersion(_ version: SharedCopyVersion, in newer: SharedCopyVersion, in directory: URL) async throws -> Bool
    /// The id of all the files of a version. It is the same for two versions with the same files.
    func tree(of version: SharedCopyVersion, in directory: URL) async throws -> String
    func changes(from old: SharedCopyVersion?, to new: SharedCopyVersion, in directory: URL) async throws -> [SharedCopyChange]
    func contents(of path: String, at version: SharedCopyVersion, in directory: URL) async throws -> Data?
    /// The versions after `old` up to `new`, newest first.
    func publishes(after old: SharedCopyVersion?, upTo new: SharedCopyVersion, limit: Int, in directory: URL) async throws -> [SharedCopyPublish]
    /// Saves these files on top of `HEAD`. A deleted one that `HEAD` doesn't have is no error.
    func save(written: [String], deleted: [String], message: String, author: SharedCopyAuthor, in directory: URL) async throws -> SharedCopyVersion
    /// Makes a version with the files of `saved` that comes after `parent`. No branch moves.
    func commit(
        filesOf saved: SharedCopyVersion, after parent: SharedCopyVersion?, message: String, author: SharedCopyAuthor, in directory: URL
    ) async throws -> SharedCopyVersion
    /// Makes `version` the newest one at `origin`, only if it comes after the newest one there.
    func push(_ version: SharedCopyVersion, in directory: URL) async throws
    /// Notes that `version` is the newest one at `origin`.
    func record(_ version: SharedCopyVersion, in directory: URL) async throws
    /// The same steps for work that nobody just asked for: when the system would ask the person whether
    /// the app can read the sign-in, the step fails (see ``SecretStore/withoutUserInteraction``).
    var withoutUserInteraction: any SharedCopyEngine { get }
}

extension SharedCopyEngine {
    var withoutUserInteraction: any SharedCopyEngine { self }
}

enum SharedCopyEngines {
    static var live: any SharedCopyEngine {
        #if canImport(Darwin)
        LibGit2SharedCopyEngine()
        #else
        GitProgramSharedCopyEngine()
        #endif
    }

    /// The source of this work's lines in the log.
    static let logSource = "git:shared"
    static let unreadableNames = "a file's name isn't UTF-8, so the list of files can't be read"

    /// Whether the app's GitHub access may go to `address`.
    static func isGitHub(_ address: String) -> Bool {
        guard let url = URLComponents(string: address) else { return false }
        return url.scheme?.lowercased() == "https" && url.host?.lowercased() == "github.com" && (url.port ?? 443) == 443 && url.user == nil
    }
}
