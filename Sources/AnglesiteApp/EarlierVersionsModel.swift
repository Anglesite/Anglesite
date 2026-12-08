import Foundation
import Observation
import AnglesiteCore

/// The Earlier Versions sheet's state (#2213, design doc §2): the site's publish history as rows,
/// the selected one, and going back to it. Which rows show and what each would change is decided
/// in `AnglesiteCore` (``EarlierVersions``); this holds what the sheet is showing.
///
/// Going back itself — pausing publishing around it, the Cloudflare calls — is
/// `SiteWindowModel`'s, handed in as ``performGoBack``.
@MainActor
@Observable
final class EarlierVersionsModel {
    /// Bound to the sheet in `SiteWindow`.
    var sheetPresented = false
    private(set) var rows: [EarlierVersion] = []
    var selection: EarlierVersion.ID?
    /// True while a go-back runs; the action is disabled and a progress indicator shows.
    private(set) var isGoingBack = false
    /// Why the last go-back didn't happen, for the sheet's message. Cleared by the next attempt.
    private(set) var failure: PublishGoBack.Failure?
    /// File lists by version, for "what going back will undo". Loaded for the live row and each
    /// selected row.
    private var manifests: [String: AssetManifest] = [:]
    private var configDirectory: URL?

    /// Goes back to an entry: pauses, calls Cloudflare, records it. Returns `nil` on success.
    var performGoBack: (PublishHistoryEntry) async -> PublishGoBack.Failure? = { _ in .failed }
    /// The window's undo manager, for Edit ▸ Undo Go Back while the sheet is open (§4).
    weak var undoManager: UndoManager?

    var selectedRow: EarlierVersion? { rows.first { $0.id == selection } }
    var liveRow: EarlierVersion? { rows.first(where: \.isLive) }

    /// Opens the sheet on `configDirectory`'s history, with the live row selected.
    func open(configDirectory: URL) async {
        self.configDirectory = configDirectory
        failure = nil
        await reload()
        selection = liveRow?.id ?? rows.first?.id
        sheetPresented = true
    }

    /// Closes the sheet. Undo Go Back is offered only while it's open.
    func close() {
        sheetPresented = false
        undoManager?.removeAllActions(withTarget: self)
    }

    /// The pages going back to `row` would change, as routes, or `nil` when unknown.
    func pagesChanged(goingBackTo row: EarlierVersion) -> [String]? {
        guard let live = liveRow, live.id != row.id else { return nil }
        return EarlierVersions.pagesChanged(goingBackTo: manifests[row.id], from: manifests[live.id])
    }

    /// Loads the file lists the selected row's detail needs.
    func loadSelectionDetail() async {
        guard let configDirectory else { return }
        let store = PublishHistoryStore(configDirectory: configDirectory)
        for row in [liveRow, selectedRow].compactMap({ $0 }) where manifests[row.id] == nil {
            if let manifest = await store.manifest(for: row.entry) { manifests[row.id] = manifest }
        }
    }

    /// Goes back to the selected row, then offers Undo Go Back to the row that was live.
    func goBackToSelection() async {
        guard let row = selectedRow, !row.isLive, !isGoingBack else { return }
        let previous = liveRow
        guard await goBack(to: row) else { return }
        guard let previous, previous.entry.assetManifest != nil, let undoManager else { return }
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                Task { @MainActor in
                    model.selection = previous.id
                    _ = await model.goBack(to: previous)
                }
            }
        }
        undoManager.setActionName(String(localized: "Go Back"))
        undoManager.endUndoGrouping()
    }

    /// Goes back to `row` and refreshes the list. Returns whether it went back.
    private func goBack(to row: EarlierVersion) async -> Bool {
        isGoingBack = true
        failure = nil
        defer { isGoingBack = false }
        let result = await performGoBack(row.entry)
        failure = result
        await reload()
        return result == nil
    }

    private func reload() async {
        guard let configDirectory else { return }
        rows = EarlierVersions.rows(from: await PublishHistoryStore(configDirectory: configDirectory).entries())
        if let selection, !rows.contains(where: { $0.id == selection }) { self.selection = liveRow?.id }
        await loadSelectionDetail()
    }
}

extension PublishGoBack.Failure {
    /// What the owner is told (design doc §5). Details are in the Debug pane.
    var ownerMessage: String {
        switch self {
        case .notRestorable:
            String(localized: "This version can't be restored.")
        case .versionNoLongerKept:
            String(localized: "That version is no longer kept. Choose a more recent one.")
        case .filesNoLongerKept:
            String(localized: "That version's pages are no longer kept. Choose a more recent one.")
        case .settingsChanged:
            String(localized: "This version can't be restored because your site's settings have changed since then.")
        case .signInNeeded:
            String(localized: "Sign in to Cloudflare again, then try going back.")
        case .offline:
            String(localized: "Going back needs an internet connection.")
        case .failed:
            String(localized: "Going back didn't work. Your site is unchanged.")
        }
    }
}
