import Foundation

/// Gets what teammates published and puts it into the site on this computer, next to this person's
/// own changes that aren't published yet.
///
/// It never asks. Where two people changed the same text, this person's text stays in the file, and the
/// question waits until they publish.
public struct SharedSiteUpdater: Sendable {
    /// The result of one ``update(unless:ownerIsPresent:)``.
    public struct Update: Sendable, Equatable {
        /// The files that were written or deleted, in `Source/`.
        public var paths: [String] = []
        /// The files with a question for the next publish.
        public var openPaths: [String] = []
        /// What teammates published since the last update, newest first.
        public var publishes: [SharedCopyPublish] = []
        /// The files that the newest of ``publishes`` changed.
        public var newestPaths: [String] = []
        /// Whether a teammate has a newer app. The files that the app maintains then stay as that app
        /// wrote them.
        public var needsNewerApp = false
        /// Whether the preview needs other packages.
        public var packagesChanged = false
    }

    let copy: SharedCopy
    let configDirectory: URL
    let templateDirectory: URL?
    let appVersion: String?
    private static let author = SharedCopyAuthor(name: "Anglesite", email: "noreply@anglesite.app")
    /// What the site's history on this computer says about a teammate's changes.
    static let teamMessage = "anglesite: changes from the team"

    /// - Parameters:
    ///   - copy: The site's `Source/`, with its shared copy.
    ///   - configDirectory: The site's `Config/`.
    ///   - templateDirectory: The app's template, which says what files the app maintains.
    ///   - appVersion: The version of this app.
    public init(copy: SharedCopy, configDirectory: URL, templateDirectory: URL?, appVersion: String? = AppVersion.current()) {
        self.copy = copy
        self.configDirectory = configDirectory
        self.templateDirectory = templateDirectory
        self.appVersion = appVersion
    }

    /// Whether several people edit the site with this `Config/`.
    public static func isShared(configDirectory: URL) -> Bool { SharedSiteState.exists(in: configDirectory) }

    /// Whether a teammate's newer app maintains the site with this `Config/`, so that this app must
    /// leave the files and the packages that the app maintains as they are.
    ///
    /// - Parameters:
    ///   - sourceDirectory: The site's `Source/`.
    ///   - configDirectory: The site's `Config/`.
    ///   - appVersion: The version of this app.
    public static func isKeptByNewerApp(sourceDirectory: URL, configDirectory: URL, appVersion: String? = AppVersion.current()) -> Bool {
        isShared(configDirectory: configDirectory)
            && isNewer(try? Data(contentsOf: sourceDirectory.appendingPathComponent(settingsFile)), than: appVersion)
    }

    /// Why the files of this computer alone can't be published, when several people edit the site: a
    /// publish of them would take the others' work off the site. `nil` for a site of one person.
    ///
    /// - Parameter configDirectory: The site's `Config/`.
    static func refusalOfOwnPublish(configDirectory: URL) -> String? {
        isShared(configDirectory: configDirectory)
            ? "Several people edit this site, so its changes go out with Publish in the site's window." : nil
    }

    private static let settingsFile = ".site-config"

    private static func isNewer(_ settings: Data?, than appVersion: String?) -> Bool {
        guard let appVersion, let text = settings.flatMap({ String(data: $0, encoding: .utf8) }),
              let version = SiteConfigFile.value(forKey: "ANGLESITE_VERSION", in: text) else { return false }
        return version.compare(appVersion, options: .numeric) == .orderedDescending
    }

    /// Gets the newest version and puts it into the site. When something fails, the site's files are
    /// as they were.
    ///
    /// - Parameters:
    ///   - isEditing: Whether the person types now. It is asked right before the files change,
    ///     after every save that was asked for.
    ///   - ownerIsPresent: Whether a person just asked for this. When nobody did, the system can't ask for
    ///     the sign-in, and a sign-in that needs a question is a failure.
    /// - Returns: What changed, or `nil` when the person types, so that the caller tries again soon.
    /// - Throws: ``SharedCopyFailure``, or what stopped a file from being read or written.
    public func update(unless isEditing: @Sendable () async -> Bool, ownerIsPresent: Bool = true) async throws -> Update? {
        let source = ownerIsPresent ? copy : SharedCopy(directory: copy.directory, engine: copy.engine.withoutUserInteraction)
        guard let newest = try await source.get() else { throw SharedCopyFailure(reason: "the shared copy has no version") }
        // A file without this is the work of the person, and an import of it can wait behind this turn.
        await SettingsCommitter.settled(in: copy.directory)
        return try await SiteHistoryQueue.run(in: copy.directory) {
            guard var state = try SharedSiteState.load(from: configDirectory) else { throw SharedCopyFailure(reason: "the site isn't shared") }
            if state.version == newest.id, state.open.isEmpty { return try await summary(of: [], state: state, since: newest, upTo: newest) }
            if await isEditing() { return nil }
            let old = state.version.flatMap(SharedCopyVersion.init)
            let plan = try await plan(from: old, to: newest, state: state)
            try await carryOut(plan, from: newest)
            if old != newest {
                let file = "package.json"
                try await SharedSitePackages.updateBaseline(in: configDirectory, from: contents(of: file, at: old), to: copy.contents(of: file, at: newest))
            }
            state.version = newest.id
            state.open = plan.open
            try state.save(to: configDirectory)
            return try await summary(of: plan.writes.map(\.path), state: state, since: old, upTo: newest)
        }
    }

    private func summary(
        of paths: [String], state: SharedSiteState, since old: SharedCopyVersion?, upTo newest: SharedCopyVersion
    ) async throws -> Update {
        let publishes = try await copy.publishes(after: old, upTo: newest)
        var newestPaths: [String] = []
        if let first = publishes.first {
            let before = publishes.dropFirst().first?.version ?? old
            newestPaths = try await copy.changes(from: before, to: first.version).map(\.path)
        }
        return try await Update(
            paths: paths.sorted(), openPaths: state.open.keys.sorted(), publishes: publishes, newestPaths: newestPaths,
            needsNewerApp: Self.isNewer(copy.contents(of: Self.settingsFile, at: newest), than: appVersion),
            packagesChanged: paths.contains("package.json"))
    }

    // MARK: What to do

    /// One file to change.
    struct Write {
        enum Contents {
            /// The shared copy's file, which is read again when it is written, because it can be a big photo.
            case theirs
            case merged(Data)
            case none
        }
        let path: String
        let contents: Contents
        /// `nil` leaves it as it is.
        var isExecutable: Bool?

        var isDelete: Bool { if case .none = contents { true } else { false } }
    }

    struct Plan {
        var writes: [Write] = []
        var open: [String: SharedSiteState.Base] = [:]
    }

    /// The files that the app maintains.
    var appOwnedPaths: Set<String> {
        templateDirectory.map { Set(TemplateScriptsManifest.appOwnedFiles(templateRoot: $0, sourceDirectory: copy.directory).map(\.sitePath)) } ?? []
    }

    private func plan(from old: SharedCopyVersion?, to newest: SharedCopyVersion, state: SharedSiteState) async throws -> Plan {
        let changes = try await copy.changes(from: old, to: newest)
        let changed = Dictionary(uniqueKeysWithValues: changes.map { ($0.path, $0) })
        for change in changes {
            guard Self.isSafe(change.path) else { throw SharedCopyFailure(reason: "\(change.path) isn't a name for a site's file") }
            guard change.form != .other || change.kind == .deleted else { throw SharedCopyFailure(reason: "\(change.path) is a link, and a site has only files") }
        }
        let appOwned = appOwnedPaths
        // A file that only got other capital letters is one file on a Mac and on a PC.
        let deleted = Dictionary(changes.filter { $0.kind == .deleted }.map { ($0.path.lowercased(), $0.path) }, uniquingKeysWith: { first, _ in first })
        var oldNames: [String: String] = [:]
        for change in changes where change.kind == .added { oldNames[change.path] = deleted[change.path.lowercased()] }

        var plan = Plan(), packages: Data?
        plan.writes = oldNames.values.map { Write(path: $0, contents: .none) }
        for path in Set(changed.keys).union(state.open.keys).subtracting(oldNames.values).sorted() {
            let change = changed[path], oldName = oldNames[path]
            let ours = try oldName.flatMap(read) ?? read(path), theirs = change?.kind == .deleted ? nil : try await copy.contents(of: path, at: newest)
            let held = state.open[path] ?? oldName.flatMap { state.open[$0] }
            let base: Data? = if let text = held?.text {
                Data(text.utf8)
            } else if let held {
                try await contents(of: path, at: held.version.flatMap(SharedCopyVersion.init))
            } else if change?.kind == .added {
                // There can be a folder with this name in the old version.
                if let oldName { try await contents(of: oldName, at: old) } else { nil }
            } else {
                try await contents(of: path, at: old)
            }

            var result: Data?
            switch SharedFileMerge.merge(path: path, base: base, ours: ours?.contents, theirs: theirs, appOwnedPaths: appOwned) {
            case .contents(let data): result = data
            case .deleted: result = nil
            case .appOwned:
                result = theirs
                if path == "package.json", let theirs {
                    result = SharedSitePackages.adding(from: ours?.contents, since: base, to: theirs)
                }
            case .parts(let merge):
                result = Data(merge.text { _ in .ours }.utf8)
                plan.open[path] = .init(text: merge.openBase)
            case .wholeFile:
                result = ours?.contents
                plan.open[path] = held ?? .init(version: old?.id)
            }
            if path == "package.json" { packages = result }

            let isExecutable: Bool? = change.flatMap { $0.kind == .deleted || $0.form == .other ? nil : $0.form == .executable }
            guard oldName != nil || result != ours?.contents || (result != nil && isExecutable != nil && isExecutable != ours?.isExecutable) else { continue }
            let contents: Write.Contents = result == nil ? .none : result == theirs ? .theirs : .merged(result!)
            plan.writes.append(Write(path: path, contents: contents, isExecutable: isExecutable))
        }

        // The lock file is only for the shared copy's packages. Without one, the preview makes it again.
        let lock = "package-lock.json"
        if plan.writes.contains(where: { $0.path == lock || $0.path == "package.json" }),
           try await !SharedSitePackages.installTheSame(packages ?? read("package.json")?.contents, copy.contents(of: "package.json", at: newest)) {
            plan.writes.removeAll { $0.path == lock }
            if try read(lock) != nil { plan.writes.append(Write(path: lock, contents: .none)) }
        }
        return plan
    }

    func contents(of path: String, at version: SharedCopyVersion?) async throws -> Data? {
        guard let version else { return nil }
        return try await copy.contents(of: path, at: version)
    }

    /// Whether the app may write a file with this path, which another person chose.
    static func isSafe(_ path: String) -> Bool {
        path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { name in
            #if os(Windows)
            if SharedSiteFileNames.problem(inName: String(name)) != nil { return false }
            #endif
            // A Mac leaves out the characters that nobody sees when it looks up a name.
            let seen = String(String.UnicodeScalarView(name.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint }))
            return !["", ".", "..", ".git", "git~1"].contains(seen.lowercased()) && !name.contains("\0")
        }
    }

    // MARK: The files

    func read(_ path: String) throws -> (contents: Data, isExecutable: Bool)? {
        let url = copy.directory.appendingPathComponent(path)
        // A folder on the way that is a link could lead out of the site.
        var folder = copy.directory
        for name in path.split(separator: "/").dropLast() {
            folder.appendPathComponent(String(name))
            guard let type = Self.attributes(of: folder)?[.type] as? FileAttributeType else { return nil }
            // A file where a folder must be: it is deleted first, if the plan is right.
            if type == .typeRegular { return nil }
            guard type == .typeDirectory else { throw SharedCopyFailure(reason: "\(path) is behind a link") }
        }
        guard let attributes = Self.attributes(of: url) else { return nil }
        switch attributes[.type] as? FileAttributeType {
        case .typeRegular?: break
        case .typeDirectory?: return nil
        default: throw SharedCopyFailure(reason: "\(path) isn't a file")
        }
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
        return (try Data(contentsOf: url), permissions & 0o100 != 0)
    }

    /// Without following a link.
    private static func attributes(of url: URL) -> [FileAttributeKey: Any]? { try? FileManager.default.attributesOfItem(atPath: url.path) }

    private static func isFile(_ url: URL) -> Bool { attributes(of: url)?[.type] as? FileAttributeType == .typeRegular }

    /// Changes the files and saves them in the site's history, or puts everything back.
    ///
    /// - Parameter message: The first line for the site's history on this computer.
    func carryOut(_ plan: Plan, from newest: SharedCopyVersion, message: String = Self.teamMessage) async throws {
        guard !plan.writes.isEmpty else { return }
        let files = FileManager.default
        let backup = files.temporaryDirectory.appendingPathComponent("anglesite-before-\(UUID().uuidString)")
        try files.createDirectory(at: backup, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: backup) }
        // The deleted ones first: a new file can have the name of an old folder, or an old name in other letters.
        let writes = plan.writes.filter(\.isDelete) + plan.writes.filter { !$0.isDelete }
        var done: [(url: URL, backup: URL?)] = []
        do {
            for (index, write) in writes.enumerated() {
                let url = copy.directory.appendingPathComponent(write.path)
                let isThere = Self.isFile(url)
                let before = isThere ? backup.appendingPathComponent(String(index)) : nil
                if let before { try files.copyItem(at: url, to: before) }
                done.append((url, before))
                switch write.contents {
                case .none:
                    if isThere { try files.removeItem(at: url) }
                    removeEmptyFolders(above: url)
                case .theirs:
                    guard let data = try await copy.contents(of: write.path, at: newest) else { throw SharedCopyFailure(reason: "\(write.path) is gone from the shared copy") }
                    try self.write(data, to: url, isExecutable: write.isExecutable)
                case .merged(let data):
                    try self.write(data, to: url, isExecutable: write.isExecutable)
                }
            }
            _ = try await copy.save(
                written: writes.filter { !$0.isDelete }.map(\.path), deleted: writes.filter(\.isDelete).map(\.path),
                message: message, author: Self.author)
        } catch {
            for (url, before) in done.reversed() {
                // Only a file that was written here. A folder with this name is the person's.
                if Self.isFile(url) { try? files.removeItem(at: url) }
                guard let before else {
                    removeEmptyFolders(above: url)
                    continue
                }
                try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? files.moveItem(at: before, to: url)
            }
            throw error
        }
    }

    private func write(_ data: Data, to url: URL, isExecutable: Bool?) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        #if !os(Windows)
        if let isExecutable {
            try FileManager.default.setAttributes([.posixPermissions: isExecutable ? 0o755 : 0o644], ofItemAtPath: url.path)
        }
        #endif
    }

    /// Git keeps no empty folders.
    private func removeEmptyFolders(above url: URL) {
        let root = copy.directory.standardizedFileURL.path
        var folder = url.deletingLastPathComponent().standardizedFileURL
        while folder.path.hasPrefix(root + "/"), (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            guard (try? FileManager.default.removeItem(at: folder)) != nil else { return }
            folder.deleteLastPathComponent()
        }
    }
}
