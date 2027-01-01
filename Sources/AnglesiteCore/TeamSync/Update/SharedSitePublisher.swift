import Foundation

/// Publishes one person's changes of a site that several people edit.
///
/// It gets the newest version, checks the result, and sends one change with the person's name. When a
/// teammate publishes in the same moment, it starts again with their version. Visitors see the change
/// after the site's host builds it.
public struct SharedSitePublisher: Sendable {
    /// What a publish would send, for the question before it.
    public struct Review: Sendable, Equatable {
        /// One line of the list.
        public enum Item: Sendable, Hashable {
            /// A page or a post, by the name of its file.
            case page(String, SharedCopyChange.Kind)
            /// How many pictures and other files for visitors.
            case media(Int)
            /// Colors, components, menus or settings, which can change all pages.
            case wholeSite
            /// Files that the app maintains.
            case app
        }
        public var items: [Item] = []

        public var isEmpty: Bool { items.isEmpty }

        public init(_ changes: [SharedCopyChange] = []) {
            var media = 0, hasWholeSite = false, hasApp = false
            for change in changes {
                if let name = SharedSiteSchedule.Subject.pageName(of: change.path) {
                    items.append(.page(name, change.kind))
                } else if ["public/", "src/assets/", "src/content/"].contains(where: { change.path.hasPrefix($0) }) {
                    media += 1
                } else if ["scripts/", "src/lib/", "worker/", "package", ".site-config", ".gitattributes", ".gitignore"].contains(where: { change.path.hasPrefix($0) }) {
                    hasApp = true
                } else {
                    hasWholeSite = true
                }
            }
            if media > 0 { items.append(.media(media)) }
            if hasWholeSite { items.append(.wholeSite) }
            if hasApp { items.append(.app) }
        }
    }

    /// How a publish ended.
    public enum Outcome: Sendable, Equatable {
        /// The shared copy has the changes now.
        case sent(SharedCopyVersion)
        /// The shared copy has everything already.
        case nothingToSend
        /// Two people changed the same text in these files, so the person must choose first. See
        /// ``SharedSitePublisher/questions()``.
        case questions([String])
        /// A teammate's newer app maintains the site, and this one can't check it.
        case needsNewerApp
        /// The safety check stopped it. Nothing left this computer.
        case blocked(failures: [PreDeployCheck.ScanFailure], warnings: [PreDeployCheck.ScanWarning])
        /// The safety check couldn't run, in the owner's words. Nothing left this computer.
        case notChecked(reason: String)
    }

    /// What it does now.
    public enum Step: Sendable, Equatable {
        case gettingChanges, checking, sending
    }

    /// GitHub refuses a bigger file.
    static let largestFile = 100 * 1024 * 1024

    private let updater: SharedSiteUpdater
    private let check: @Sendable () async -> SourcePublishGate.Outcome
    private let restoreAppFiles: @Sendable () async -> Void

    /// - Parameters:
    ///   - updater: Gets the newest version of the same site.
    ///   - check: The safety check on the site's newest saved version, such as ``SourcePublishGate``.
    public init(updater: SharedSiteUpdater, check: @escaping @Sendable () async -> SourcePublishGate.Outcome) {
        self.init(updater: updater, check: check, restoreAppFiles: {
            _ = await AppOwnedScriptsGate.enforce(
                sourceDirectory: updater.copy.directory, configDirectory: updater.configDirectory,
                templateDirectory: updater.templateDirectory, source: "team")
        })
    }

    init(
        updater: SharedSiteUpdater, check: @escaping @Sendable () async -> SourcePublishGate.Outcome,
        restoreAppFiles: @escaping @Sendable () async -> Void
    ) {
        self.updater = updater
        self.check = check
        self.restoreAppFiles = restoreAppFiles
    }

    /// What this person changed since the newest version that the site has. It uses no network.
    ///
    /// - Throws: ``SharedCopyFailure``.
    public func review() async throws -> Review {
        await SettingsCommitter.settled(in: updater.copy.directory)
        guard let state = try SharedSiteState.load(from: updater.configDirectory), let saved = try await updater.copy.saved() else { return Review() }
        return try await Review(updater.copy.changes(from: state.version.flatMap(SharedCopyVersion.init), to: saved))
    }

    /// The questions that ``publish(message:fallbackAuthor:onUpdate:onStep:)`` stopped for.
    ///
    /// - Throws: ``SharedCopyFailure``.
    public func questions() async throws -> [SharedSiteQuestion] { try await updater.questions() }

    /// Answers them, so that the next publish can go out.
    ///
    /// - Parameter answers: A choice for each question.
    /// - Returns: The files that changed, or `nil` when a text changed meanwhile: ask again.
    /// - Throws: ``SharedCopyFailure``. The site's files are then as they were.
    public func answer(_ answers: [(SharedSiteQuestion, SharedTextMerge.Choice)]) async throws -> SharedSiteUpdater.Update? {
        try await updater.answer(answers)
    }

    /// Publishes the saved work of this person.
    ///
    /// - Parameters:
    ///   - message: What changed, in the person's words. The whole team reads it.
    ///   - fallbackAuthor: Who publishes, when the site doesn't know it yet.
    ///   - onUpdate: A teammate's publish came into the site's files.
    ///   - onStep: What it does now.
    /// - Returns: How it ended.
    /// - Throws: ``SharedCopyFailure``, for example without a connection. The work is still saved here.
    public func publish(
        message: String, fallbackAuthor: SharedCopyAuthor, onUpdate: @Sendable (SharedSiteUpdater.Update) async -> Void = { _ in },
        onStep: @Sendable (Step) async -> Void = { _ in }
    ) async throws -> Outcome {
        // Each time that a teammate is faster, their version comes in first. More than some times in a
        // row is another problem.
        for _ in 0..<5 {
            await onStep(.gettingChanges)
            guard let update = try await updater.update(unless: { false }) else { continue }
            if !update.paths.isEmpty { await onUpdate(update) }
            if update.needsNewerApp { return .needsNewerApp }
            if !update.openPaths.isEmpty { return .questions(update.openPaths) }
            // A teammate's app of the same version can have other files. The check would take them for a
            // change by someone else, so this app's own come back first.
            if !update.paths.isEmpty { await restoreAppFiles() }

            let copy = updater.copy
            guard let state = try SharedSiteState.load(from: updater.configDirectory), let saved = try await copy.saved() else {
                throw SharedCopyFailure(reason: "the site isn't shared")
            }
            let newest = state.version.flatMap(SharedCopyVersion.init)
            let changes = try await copy.changes(from: newest, to: saved)
            if changes.isEmpty { return .nothingToSend }

            await onStep(.checking)
            let unfit = try await unfitFiles(in: saved, changes: changes)
            switch await check() {
            case .passed where unfit.isEmpty: break
            case .passed(let warnings): return .blocked(failures: unfit, warnings: warnings)
            case .blocked(let failures, let warnings): return .blocked(failures: unfit + failures, warnings: warnings)
            case .error(let reason): return .notChecked(reason: reason)
            case .siteNotRunning: return .notChecked(reason: SourcePublishGate.siteNotRunningReason)
            }
            // The check read the newest saved version. Work that was saved meanwhile isn't checked.
            guard try await copy.saved() == saved else { continue }

            await onStep(.sending)
            let author = state.author.map { SharedCopyAuthor(name: $0.name, email: $0.email) } ?? fallbackAuthor
            switch try await copy.send(saved, onto: newest, message: message, author: author) {
            case .sent(let version):
                try await note(version, after: newest)
                return .sent(version)
            case .unchanged: return .nothingToSend
            case .overtaken: continue
            }
        }
        throw SharedCopyFailure(reason: "teammates published each time in the same moment")
    }

    /// Writes down that the site has its own publish in it, and that it isn't known to be live.
    private func note(_ version: SharedCopyVersion, after newest: SharedCopyVersion?) async throws {
        try await SiteHistoryQueue.run(in: updater.copy.directory) {
            guard var state = try SharedSiteState.load(from: updater.configDirectory) else { return }
            state.sent = version.id
            // A check for changes that ran at the same time knows more.
            if state.version == newest?.id { state.version = version.id }
            try state.save(to: updater.configDirectory)
        }
    }

    /// The files that a teammate can't get.
    private func unfitFiles(in saved: SharedCopyVersion, changes: [SharedCopyChange]) async throws -> [PreDeployCheck.ScanFailure] {
        let files = try await updater.copy.changes(from: nil, to: saved)
        var failures = SharedSiteFileNames.findings(in: files.map(\.path)).map { finding in
            let problem = switch finding.problem {
            case .reserved(let name): "Windows or Git keeps the name \(name) for itself"
            case .character(let character, let name): "Windows allows no \(character.value < 0x20 ? "control character" : String(character)) in the name \(name)"
            case .finalDotOrSpace(let name): "the name \(name) ends with a dot or a space, which Windows removes"
            case .sameAs(let path): "Macs and PCs take it for the same file as \(path)"
            }
            return PreDeployCheck.ScanFailure(
                category: .sharedFile, message: "\(finding.path): \(problem)", file: finding.path, remediation: "Give the file another name.")
        }
        failures += files.filter { $0.form == .other }.map {
            PreDeployCheck.ScanFailure(
                category: .sharedFile, message: "\($0.path) is a link to another place", file: $0.path,
                remediation: "Put a copy of the file there instead.")
        }
        for change in changes where change.kind != .deleted {
            let url = updater.copy.directory.appendingPathComponent(change.path)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
            guard let size, size.intValue > Self.largestFile else { continue }
            failures.append(PreDeployCheck.ScanFailure(
                category: .sharedFile, message: "\(change.path) is bigger than 100 MB", file: change.path, remediation: "Use a smaller file."))
        }
        return failures
    }
}
