import Foundation
import Observation

/// The help for a site's kind, and the window that asks for the kind of a site that has none.
///
/// A site from a starter has its kind already (``StarterPages/kindKey``). A blank site, or one from
/// an older version of the app, has none. Then the first ``showHelp(sourceDirectory:)`` asks, saves
/// the answer with the site, and doesn't ask again.
@MainActor
@Observable
public final class SiteKindPickerModel {
    /// Why the window is open.
    public enum Purpose: Sendable, Equatable {
        /// The owner asked for help, so the help opens after the answer.
        case help
        /// The owner wants to choose another kind.
        case change
    }

    /// The kinds that the window shows under one heading.
    public struct Group: Identifiable, Equatable, Sendable {
        /// The starter's id, or `search`.
        public let id: String
        /// The starter's name. A search has none.
        public let name: String?
        /// The kinds, in the order that the owner sees.
        public let kinds: [SiteKind]
    }

    /// Whether the window is open.
    public var isPresented = false
    /// Why it is open.
    public private(set) var purpose: Purpose = .help
    /// What the owner searches for. A search selects its best result, so that Return takes it.
    public var query = "" {
        didSet {
            // A text field can write the same text again, which must not undo a click on another result.
            guard query != oldValue else { return }
            let kinds = groups.flatMap(\.kinds)
            if isSearching {
                selection = kinds.first?.id
            } else if !kinds.contains(where: { $0.id == selection }) {
                selection = nil
            }
        }
    }
    /// The id of the selected kind.
    public var selection: SiteKind.ID?
    /// Why the last answer wasn't saved.
    public private(set) var failure: (any Error)?
    /// Whether an answer is being saved.
    public private(set) var isSaving = false

    /// Whether ``save()`` has an answer to save.
    public var canSave: Bool { selectedKind != nil && !isSaving }

    /// The kinds to show: all of them under their starters, or the results of the search.
    public var groups: [Group] {
        guard let catalog else { return [] }
        guard !isSearching else {
            let found = catalog.search(query).map(\.kind)
            return found.isEmpty ? [] : [Group(id: "search", name: nil, kinds: found)]
        }
        return catalog.starters.map { starter in
            Group(id: starter.id, name: starter.name, kinds: catalog.kinds.filter { $0.starter == starter.id })
        }.filter { !$0.kinds.isEmpty }
    }

    private var catalog: SiteKindCatalog?
    private var sourceDirectory: URL?
    private let loadCatalog: @Sendable () throws -> SiteKindCatalog
    private let openHelp: @MainActor (_ anchor: String?) -> Void
    private let commit: SettingsCommitter.Commit?
    private let log: @Sendable (String) async -> Void

    /// Creates the model.
    ///
    /// - Parameters:
    ///   - loadCatalog: Reads the kinds. It runs away from the main thread.
    ///   - openHelp: Opens the page of the help book that has this anchor, or the first page for `nil`.
    ///   - commit: Commits the answer. Tests replace it.
    ///   - log: Where a failure leaves a trace. Production passes the Debug pane's log.
    public init(
        loadCatalog: @escaping @Sendable () throws -> SiteKindCatalog,
        openHelp: @escaping @MainActor (_ anchor: String?) -> Void,
        commit: SettingsCommitter.Commit? = nil,
        log: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        self.loadCatalog = loadCatalog
        self.openHelp = openHelp
        self.commit = commit
        self.log = log
    }

    /// The anchor of a kind's page in the help book. `scripts/build-industry-help.py` writes it.
    public nonisolated static func helpAnchor(kind id: SiteKind.ID) -> String { "industry-\(id)" }

    /// Opens the help for the site's kind. Asks for the kind first when the site has none that this
    /// version of the app knows.
    ///
    /// - Parameter sourceDirectory: The site's `Source/` directory.
    public func showHelp(sourceDirectory: URL) async {
        guard let saved = await read(sourceDirectory) else { return openHelp(nil) }
        if let kind = saved.kind {
            openHelp(Self.helpAnchor(kind: kind.id))
        } else {
            present(for: .help, sourceDirectory: sourceDirectory, kind: nil)
        }
    }

    /// Opens the window with the site's kind selected.
    ///
    /// - Parameter sourceDirectory: The site's `Source/` directory.
    public func changeKind(sourceDirectory: URL) async {
        guard let saved = await read(sourceDirectory) else { return openHelp(nil) }
        present(for: .change, sourceDirectory: sourceDirectory, kind: saved.kind)
    }

    /// Closes the window and opens the first page of the help. The site still has no kind.
    public func showGeneralHelp() {
        isPresented = false
        openHelp(nil)
    }

    /// Saves the selected kind with the site and closes the window. Then opens the help, when the
    /// owner asked for that.
    public func save() async {
        guard canSave, let kind = selectedKind, let sourceDirectory else { return }
        isSaving = true
        failure = nil
        defer { isSaving = false }
        do {
            let changed = try await Task.detached(priority: .userInitiated) {
                try SiteConfigFile.update(in: sourceDirectory) {
                    $0 = SiteConfigFile.upsert([(StarterPages.kindKey, kind.id)], into: $0)
                }
            }.value
            if changed {
                SettingsCommitter.commitChanged(
                    [WebsiteAnalyticsAsset.configRelativePath], in: sourceDirectory,
                    message: "anglesite: set the kind of website", commit: commit)
            }
        } catch {
            failure = error
            await log("couldn't save the kind of website: \(error)")
            return
        }
        isPresented = false
        if purpose == .help { openHelp(Self.helpAnchor(kind: kind.id)) }
    }

    private var isSearching: Bool { !query.allSatisfy(\.isWhitespace) }
    private var selectedKind: SiteKind? { catalog?.kinds.first { $0.id == selection } }

    private func present(for purpose: Purpose, sourceDirectory: URL, kind: SiteKind?) {
        self.purpose = purpose
        self.sourceDirectory = sourceDirectory
        failure = nil
        query = ""
        selection = kind?.id
        isPresented = true
    }

    /// What a site says about its kind.
    private struct Saved { let kind: SiteKind? }

    /// Reads the kinds and the site's own one. `nil` when the app's list can't be read: the caller
    /// then opens the general help.
    private func read(_ sourceDirectory: URL) async -> Saved? {
        let known = catalog, loadCatalog = loadCatalog
        do {
            let (catalog, id) = try await Task.detached(priority: .userInitiated) {
                let file = sourceDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath)
                let contents = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                return (try known ?? loadCatalog(), SiteConfigFile.value(forKey: StarterPages.kindKey, in: contents))
            }.value
            self.catalog = catalog
            return Saved(kind: catalog.kinds.first { $0.id == id })
        } catch {
            await log("couldn't read the kinds of websites: \(error)")
            return nil
        }
    }
}
