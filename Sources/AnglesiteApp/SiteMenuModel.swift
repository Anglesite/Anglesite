import AnglesiteCore
import Foundation
import Observation

/// The navigation menu in Website Settings ▸ Menu (#2945).
@MainActor
@Observable
final class SiteMenuModel {
    /// The menu as the owner has it now, saved or not.
    var menu = SiteMenu()
    /// The selected line, which the buttons under the list work on.
    var selection: UUID?
    /// The pages that a new link can open.
    private(set) var pages: [SiteMenuPages.Page] = []
    /// Whether the site's header is the owner's own, so that the menu shows beside it.
    private(set) var showsBesideOwnHeader = false
    private(set) var failure: OwnerFacingCopy.Failure?
    private(set) var isSaving = false
    private(set) var loadFailed = false
    /// The window's undo manager. The view sets it.
    @ObservationIgnored weak var undoManager: UndoManager?

    private var savedMenu = SiteMenu()
    private let sourceDirectory: URL
    private let templateDirectory: URL?
    private let commitSettings: SettingsCommitter

    init(sourceDirectory: URL, templateDirectory: URL?, commitSettings: SettingsCommitter) {
        self.sourceDirectory = sourceDirectory
        self.templateDirectory = templateDirectory
        self.commitSettings = commitSettings
    }

    private var store: SiteMenuStore {
        SiteMenuStore(sourceDirectory: sourceDirectory, templateDirectory: templateDirectory)
    }

    var isDirty: Bool { menu != savedMenu && !loadFailed }

    // MARK: File

    /// Reads the menu that the site shows now. Returns the error, when the site has a menu file that can't be read.
    @discardableResult
    func load() -> (any Error)? {
        pages = SiteMenuPages.pages(in: sourceDirectory)
        showsBesideOwnHeader = store.showsBesideOwnHeader
        selection = nil
        do {
            menu = try store.load()
            savedMenu = menu
            failure = nil
            loadFailed = false
            return nil
        } catch {
            menu = SiteMenu()
            savedMenu = menu
            failure = OwnerFacingCopy.failure(
                String(localized: "Anglesite can't read this site's menu. The menu can't be changed here until its file is repaired."),
                error: error)
            loadFailed = true
            return error
        }
    }

    @discardableResult
    func save() async -> Bool {
        guard isDirty else { return true }
        guard !isSaving else { return false }
        isSaving = true
        failure = nil
        defer { isSaving = false }
        let store = store
        let edited = menu
        do {
            let completed = try edited.completed()
            let changed = try await Task.detached(priority: .userInitiated) { try store.save(completed) }.value
            savedMenu = completed
            // The owner can type while the file is written.
            if menu == edited { menu = completed }
            showsBesideOwnHeader = store.showsBesideOwnHeader
            await commitSettings(changed, "anglesite: update the navigation menu").value
            return true
        } catch let problem as SiteMenu.Problem {
            failure = OwnerFacingCopy.failure(
                Self.sentence(for: problem),
                safe: String(localized: "The menu on your site is unchanged."),
                next: String(localized: "Correct the line, then save again."))
            return false
        } catch SiteMenuStore.InstallError.noPlace(let mark) {
            failure = OwnerFacingCopy.failure(
                String(localized: "Anglesite can't add the menu, because this site's layout is your own."),
                safe: String(localized: "The menu on your site is unchanged."),
                next: String(localized: "Show Details names the comment that the layout needs."),
                error: SiteMenuStore.InstallError.noPlace(mark))
            return false
        } catch {
            failure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save the menu."),
                safe: String(localized: "The menu on your site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
            return false
        }
    }

    private static func sentence(for problem: SiteMenu.Problem) -> String {
        switch problem {
        case .noLabel(let address) where address.isEmpty:
            String(localized: "A folder in the menu has no title.")
        case .noLabel(let address):
            String(localized: "The link to \(address) has no title.")
        case .noAddress(let label):
            String(localized: "The link “\(label)” doesn't open anything yet.")
        case .badAddress(let label):
            String(localized: "A visitor can't open the address of the link “\(label)”.")
        }
    }

    // MARK: Changes

    /// Adds a link or a folder at the selected line, and selects it.
    func add(_ item: SiteMenu.Item) {
        change(String(localized: "Add to Menu")) { $0.add(item, after: selection) }
        selection = item.id
    }

    /// Removes the selected line. A folder goes with its links.
    func removeSelection() {
        guard let selection else { return }
        var next: UUID?
        change(String(localized: "Remove from Menu")) { next = $0.remove(selection) }
        self.selection = next
    }

    func canMoveSelection(_ direction: SiteMenu.Direction) -> Bool {
        selection.map { menu.canMove($0, direction) } ?? false
    }

    func moveSelection(_ direction: SiteMenu.Direction) {
        guard let selection else { return }
        change(String(localized: "Move in Menu")) { $0.move(selection, direction) }
    }

    /// Moves a line that the owner dragged.
    func moveRow(from source: Int, to destination: Int) {
        change(String(localized: "Move in Menu")) { $0.moveRow(from: source, to: destination) }
    }

    /// Makes one change that Edit ▸ Undo takes back.
    private func change(_ name: String, _ edit: (inout SiteMenu) -> Void) {
        let before = menu
        edit(&menu)
        if menu != before { registerUndo(to: before, name: name) }
    }

    private func registerUndo(to earlier: SiteMenu, name: String) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                let current = model.menu
                model.menu = earlier
                if let selection = model.selection, earlier[id: selection] == nil { model.selection = nil }
                // While it undoes, the undo manager keeps this for Redo.
                model.registerUndo(to: current, name: name)
            }
        }
        undoManager.setActionName(name)
    }
}
