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
    /// The row that a go-back is building again, because Cloudflare no longer has it (#2483). That
    /// takes minutes rather than seconds, so the sheet says so beside that row, and the owner can
    /// look at others meanwhile.
    private(set) var rebuildingID: EarlierVersion.ID?
    /// Why the last go-back didn't happen, for the sheet's message beside ``failedID``'s row. Cleared
    /// by the next attempt, and when the owner opens the sheet again.
    private(set) var failure: PublishGoBack.Failure?
    /// The row that ``failure`` is about.
    private(set) var failedID: EarlierVersion.ID?
    /// File lists by version, for "what going back will undo". Loaded for the live row and each
    /// selected row.
    private var manifests: [String: AssetManifest] = [:]
    private var configDirectory: URL?

    /// Goes back to an entry: pauses, calls Cloudflare, records it. Returns `nil` on success. The
    /// flag is whether to leave publishing paused afterwards (always, except an Undo that puts
    /// back an unpaused state). `onRebuild` runs if the version has to be built again.
    var performGoBack: (
        PublishHistoryEntry, _ leavingPaused: Bool, _ onRebuild: @escaping @MainActor () -> Void
    ) async -> PublishGoBack.Failure? = { _, _, _ in .failed }
    /// Whether automatic publishing is paused now, so an Undo can put that back.
    var isPublishingPaused: () -> Bool = { false }
    /// The undo manager Edit ▸ Undo uses while the sheet is key: the sheet's own, set by the view
    /// from its environment, so Undo Go Back is offered only while the sheet is open (§4).
    weak var undoManager: UndoManager?

    var selectedRow: EarlierVersion? { rows.first { $0.id == selection } }
    var liveRow: EarlierVersion? { rows.first(where: \.isLive) }

    /// Opens the sheet on `configDirectory`'s history, with the live row selected, or the one that is
    /// being built again.
    func open(configDirectory: URL) async {
        self.configDirectory = configDirectory
        failure = nil
        await reload()
        // The first is set when a go-back failed during the reload.
        selection = (failure == nil ? nil : failedID) ?? rebuildingID ?? liveRow?.id ?? rows.first?.id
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
        let wasPaused = isPublishingPaused()
        guard await goBack(to: row, leavingPaused: true) else { return }
        guard let previous, previous.entry.assetManifest != nil else { return }
        registerUndo(goingBackTo: previous, leavingPaused: wasPaused)
    }

    /// Offers Edit ▸ Undo Go Back: going back to `previous`, and putting publishing back to
    /// paused or not as it was. If the undo can't run (a go-back is still running, or it fails),
    /// it's offered again rather than used up.
    private func registerUndo(goingBackTo previous: EarlierVersion, leavingPaused: Bool) {
        guard let undoManager else { return }
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                Task { @MainActor in
                    model.selection = previous.id
                    if await !model.goBack(to: previous, leavingPaused: leavingPaused) {
                        model.registerUndo(goingBackTo: previous, leavingPaused: leavingPaused)
                    }
                }
            }
        }
        undoManager.setActionName(String(localized: "Go Back"))
        undoManager.endUndoGrouping()
    }

    /// Goes back to `row` and refreshes the list. Returns whether it went back.
    private func goBack(to row: EarlierVersion, leavingPaused: Bool) async -> Bool {
        guard !isGoingBack else { return false }
        isGoingBack = true
        failure = nil
        defer {
            isGoingBack = false
            rebuildingID = nil
        }
        let result = await performGoBack(row.entry, leavingPaused) { [weak self] in self?.rebuildingID = row.id }
        await reload()
        guard let result else { return true }
        // Building a version again takes minutes, so by now the owner can have selected another row
        // or closed the sheet. Nothing else would tell them that the site is as it was (#2483).
        failure = result
        failedID = row.id
        selection = row.id
        sheetPresented = true
        return false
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
        case .rebuildNotReady:
            String(localized: "Anglesite has to build that version again, and it can't do that right now. Wait until your site's preview is showing and any backup or site check has finished, then try again.")
        case .rebuildRefused:
            String(localized: "That version didn't pass the checks that run before every publish, so it can't go live again. Your site is unchanged.")
        case .rebuildFailed:
            String(localized: "Cloudflare no longer has that version, and building it again didn't work. Try again, or choose a more recent one.")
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
