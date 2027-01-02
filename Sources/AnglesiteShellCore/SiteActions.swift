import AnglesiteBridgeCore
import AnglesiteCore
import Foundation

/// What the owner does with the pages and posts of the site (#569): add, duplicate, move and delete them,
/// and change their titles and texts. Each is one step of Undo, and one change in the site's history.
///
/// The list of pages follows the files by itself (``SitePages``).
@MainActor
public final class SiteActions {
    /// What came of an action.
    public enum Outcome: Equatable, Sendable {
        /// It is done. `route` is the address to show, where the action has one.
        case done(route: String?)
        case failed(OwnerFailure)
    }

    /// Shows a step of Undo or Redo that failed.
    public var onFailure: (OwnerFailure) -> Void = { _ in }

    /// The changes that have no step in Undo yet.
    public let running = RunningChanges()

    private let source: URL
    private let creation: ContentCreationWorkflow
    private let commit: SettingsCommitter.Commit?
    private lazy var undo = ContentUndoCoordinator { [weak self] in await self?.undo($0) ?? .failed }

    /// - Parameters:
    ///   - source: The folder with the site's source.
    ///   - undoManager: The steps of the window.
    ///   - creation: Writes the files. `nil` is the app's own way.
    ///   - commit: Puts changed files into the site's history. `nil` is the app's own way.
    public init(
        source: URL, undoManager: UndoManager, creation: ContentCreationWorkflow? = nil, commit: SettingsCommitter.Commit? = nil
    ) {
        (self.source, self.commit) = (source, commit)
        self.creation = creation ?? .native(contentGraph: nil, siteDirectory: { _ in source })
        undo.undoManager = undoManager
    }

    // MARK: Add

    /// Whether the site has a place for posts, and Anglesite is where its owner writes them.
    public nonisolated static func canAddPosts(to source: URL) -> Bool {
        guard SiteEditingSurfaces.forSourceDirectory(source).typedContent else { return false }
        if case .noBlogCollection = PostCollectionResolver.resolve(siteDirectory: source) { return false }
        return true
    }

    /// Adds a page with a title and a first line.
    ///
    /// - Parameters:
    ///   - title: Its title.
    ///   - address: Its address in the site, or nothing for one from the title.
    /// - Returns: The new page's address, or why there is none.
    public func addPage(title: String, address: String) async -> Outcome {
        running.begin()
        defer { running.end() }
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = await creation.createPage(
            siteID: "", title: title, route: address.isEmpty ? nil : address, template: .standard)
        return finish(result, as: .addPage, undo: ContentUndoCoordinator.createActionName("Page"))
    }

    /// Adds a post, which visitors don't see before the owner shows it to them.
    public func addPost(title: String) async -> Outcome {
        running.begin()
        defer { running.end() }
        let result = await creation.createPost(siteID: "", title: title, collection: nil, slug: nil)
        return finish(result, as: .addPost, undo: ContentUndoCoordinator.createActionName("Post"))
    }

    /// Adds a copy of a page or a post.
    public func duplicate(_ item: SiteItem) async -> Outcome {
        running.begin()
        defer { running.end() }
        let result = if let collection = item.collection {
            await creation.duplicatePost(siteID: "", relativePath: item.file, collection: collection, title: item.title)
        } else {
            await creation.duplicatePage(siteID: "", relativePath: item.file, title: item.title)
        }
        return finish(result, as: .duplicate, undo: ContentUndoCoordinator.duplicateActionName(item.title))
    }

    private func finish(_ result: ContentCreateResult, as action: ShellFailureCopy.PageAction, undo name: String) -> Outcome {
        switch result {
        case .siteNotFound: return .failed(ShellFailureCopy.page(action, .notFound, reason: "no site"))
        case .failed(let reason, let kind): return .failed(ShellFailureCopy.page(action, kind, reason: reason))
        case .created(let file, _):
            register([.init(path: file, before: nil, after: contents(of: file))], name)
            return .done(route: route(of: file))
        }
    }

    /// The address of a new file, as the list of pages gets it.
    private func route(of file: String) -> String? {
        let listing = ContentScanner.scan(projectRoot: source, siteID: "")
        return listing.pages.first { $0.filePath == file }?.route ?? listing.posts.first { $0.filePath == file }.flatMap(postAddress(for:))
    }

    // MARK: Change

    /// Deletes a page or a post. Undo brings it back.
    public func delete(_ item: SiteItem) async -> Outcome {
        running.begin()
        defer { running.end() }
        let before = contents(of: item.file)
        switch await creation.deleteContent(siteID: "", relativePath: item.file) {
        case .deleted:
            register([.init(path: item.file, before: before, after: nil)], ContentUndoCoordinator.deleteActionName(item.title))
            return .done(route: nil)
        case .siteNotFound: return .failed(ShellFailureCopy.page(.delete, .notFound, reason: "no site"))
        case .failed(let reason, let kind): return .failed(ShellFailureCopy.page(.delete, kind, reason: reason))
        }
    }

    /// Gives a page or a post another address. The old one sends visitors to the new one.
    ///
    /// - Parameters:
    ///   - item: The page or post.
    ///   - address: For a page, its whole address in the site. For a post, the last part of it.
    public func move(_ item: SiteItem, to address: String) async -> Outcome { await relocate(item, to: address).outcome }

    /// The same, with the file that it is in then.
    func relocate(_ item: SiteItem, to address: String) async -> (outcome: Outcome, file: String) {
        running.begin()
        defer { running.end() }
        let move: PageMover.Move?
        do {
            move = if item.collection == nil {
                try PageMover.move(page: item.file, at: item.route ?? "/", to: address, in: source)
            } else {
                try PageMover.move(post: item.file, at: item.route, to: address, in: source)
            }
        } catch {
            return (.failed(ShellFailureCopy.move(error)), item.file)
        }
        guard let move else { return (.done(route: nil), item.file) }
        // A change that was just saved can still be on its way into the site's history (#2679).
        await SettingsCommitter.settled(in: source)
        do {
            let (source, changes) = (source, try await Task.detached { [source] in try PageMover.apply(move, in: source) }.value)
            await SettingsCommitter.run(
                changes.map(\.path), in: source, message: "anglesite: move \(move.oldRoute) to \(move.newRoute)", commit: commit)
            register(changes, "Change Address")
            return (.done(route: move.newRoute), move.to)
        } catch {
            return (.failed(ShellFailureCopy.page(.move, .other, reason: "\(error)")), item.file)
        }
    }

    /// Writes a change of the text of a page's or a post's file, such as of its title.
    ///
    /// - Parameters:
    ///   - file: The file in the site's folder.
    ///   - name: What Undo calls it.
    ///   - change: Makes the new text from the text now, or `nil` when it can't.
    public func edit(_ file: String, _ name: String, _ change: (String) -> String?) async -> Outcome {
        running.begin()
        defer { running.end() }
        await SettingsCommitter.settled(in: source)
        guard let before = contents(of: file), let after = change(before) else {
            return .failed(ShellFailureCopy.page(.change, .notFound, reason: "no text to change in \(file)"))
        }
        guard after != before else { return .done(route: nil) }
        do {
            try Data(after.utf8).write(to: source.appending(path: file), options: .atomic)
        } catch {
            return .failed(ShellFailureCopy.page(.change, .other, reason: "\(error)"))
        }
        await SettingsCommitter.run([file], in: source, message: "anglesite: edit \(file)", commit: commit)
        register([.init(path: file, before: before, after: after)], name)
        return .done(route: nil)
    }

    /// Shows a post to visitors from the next publish on, or hides it again.
    public func setDraft(_ isDraft: Bool, of item: SiteItem) async -> Outcome {
        running.begin()
        defer { running.end() }
        guard let collection = item.collection else { return .done(route: nil) }
        let before = contents(of: item.file)
        let result = isDraft
            ? await creation.unpublish(siteID: "", relativePath: item.file, collection: collection)
            : await creation.publish(siteID: "", relativePath: item.file, collection: collection)
        switch result {
        case .created:
            register([.init(path: item.file, before: before, after: contents(of: item.file))], isDraft ? "Hide Post" : "Show Post")
            return .done(route: nil)
        case .siteNotFound: return .failed(ShellFailureCopy.page(.change, .notFound, reason: "no site"))
        case .failed(let reason, let kind): return .failed(ShellFailureCopy.page(.change, kind, reason: reason))
        }
    }

    // MARK: Undo

    /// The files that the steps of Undo write.
    private var stepFiles: Set<String> = []

    /// Forgets the steps when a teammate's change is in one of these files. A step writes the whole file as it
    /// was, which would take the teammate's text away again.
    public func forgetSteps(changing paths: some Sequence<String>) {
        guard !stepFiles.isDisjoint(with: paths) else { return }
        undo.invalidateAll()
        stepFiles = []
    }

    private func register(_ changes: [PageMover.FileChange], _ name: String) {
        stepFiles.formUnion(changes.map(\.path))
        undo.register(group: changes.filter { $0.before != nil || $0.after != nil }.map {
            .init(relativePath: $0.path, before: $0.before, after: $0.after, actionName: name)
        })
    }

    /// Makes one step of Undo from what a change in the Style tab wrote.
    public func register(style changes: [AssistantEditSnapshot.FileChange]) {
        register(changes.map { .init(path: $0.relativePath, before: $0.before, after: $0.after) }, "Change Style")
    }

    private func undo(_ step: ContentUndoCoordinator.Mutation) async -> ContentUndoCoordinator.ApplyOutcome {
        await SettingsCommitter.settled(in: source)
        let problem: (String, ContentFailureKind)
        if let contents = step.before {
            switch await creation.restoreContent(siteID: "", relativePath: step.relativePath, contents: contents) {
            case .created: return .applied
            case .siteNotFound: problem = ("no site", .notFound)
            case .failed(let reason, let kind): problem = (reason, kind)
            }
        } else {
            switch await creation.deleteContent(siteID: "", relativePath: step.relativePath) {
            case .deleted: return .applied
            case .siteNotFound: problem = ("no site", .notFound)
            case .failed(let reason, let kind): problem = (reason, kind)
            }
        }
        onFailure(ShellFailureCopy.page(.undo, problem.1, reason: problem.0))
        return .failed
    }

    func contents(of file: String) -> String? { try? String(contentsOf: source.appending(path: file), encoding: .utf8) }
}
