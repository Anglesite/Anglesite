import Foundation
import AnglesiteBridgeCore
import AnglesiteCore

/// A Finder drop of a sound or video file onto the edit preview (#2366): copies the file into the
/// site and inserts an Audio Player or Video Player block with it already set, where the drop
/// landed — the same one-gesture shape as a dropped picture (#1588 Task 13). The insert is one
/// undo step ("Undo Add Video"); undoing it moves the copy out of the published site, and Redo
/// moves it back (`WYSIWYGCanvasController.reconcileMedia()`).
///
/// The drop target is resolved **before** anything is copied, so a drop with nowhere to land
/// writes nothing. Every refusal is logged to `LogCenter` (the drop pipeline's "no silent failure
/// paths" rule), under the same `"wysiwyg-drop"` source as a picture drop, and shown to the owner
/// on the canvas's drop-failure banner (#2334). `resolveTarget` is
/// `resolveWYSIWYGDropTarget(at:webView:)` in the app; tests pass a fixed result.
@MainActor
func insertDroppedMedia(
    _ url: URL, kind: WYSIWYGMediaFileKind, canvas: WYSIWYGCanvasController, siteDirectory: URL,
    logCenter: LogCenter = .shared,
    resolveTarget: () async -> Result<WYSIWYGDropTargetPayload, WYSIWYGDropTargetFailure>
) async {
    guard let entry = WYSIWYGBlockPalette.mediaPlayer(for: kind),
          let srcProp = entry.props.first(where: { $0.fileKind == kind })?.name
    else {
        await logCenter.append(
            source: WYSIWYGMediaAssetImporter.logSource, level: .warn,
            text: "no player block for a dropped \(kind.rawValue) file — ignoring drop")
        return
    }
    let target: WYSIWYGDropTargetPayload
    switch await resolveTarget() {
    case .success(let resolved):
        target = resolved
    case .failure(let reason):
        await logCenter.append(
            source: WYSIWYGMediaAssetImporter.logSource, level: .error,
            text: "dropped \(url.lastPathComponent) had no place on the page to go — nothing added")
        canvas.reportDropFailure(WYSIWYGDropFailure.noPlace(reason, subject: .init(kind)))
        return
    }
    let path: String
    do {
        path = try await Task.detached(priority: .userInitiated) {
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            return try await WYSIWYGMediaAssetImporter.importFile(
                at: url, kind: kind, siteDirectory: siteDirectory, logCenter: logCenter)
        }.value
    } catch {
        await logCenter.append(
            source: WYSIWYGMediaAssetImporter.logSource, level: .error,
            text: "failed to add dropped \(url.lastPathComponent) to the site: \(error.localizedDescription)") // owner-error-text: not shown (Debug pane)
        if case .unsupportedFile? = error as? WYSIWYGMediaAssetImporter.ImportError {
            canvas.reportDropFailure(WYSIWYGDropFailure.unsupportedFile)
        } else {
            canvas.reportDropFailure(WYSIWYGDropFailure.notSaved(error, subject: .init(kind)))
        }
        return
    }
    canvas.trackMedia([path])
    let content = BlockNodeContent(
        kind: entry.item.block.kind, componentName: entry.componentName, props: [srcProp: .string(path)], slots: [:], sourceSpan: [0, 0],
        manifestName: entry.item.block.manifestName)
    let actionName = kind == .audio ? String(localized: "Add Sound") : String(localized: "Add Video")
    let result = await canvas.insertBlockAndSelect(
        parentId: target.parentId, slot: target.slot, index: target.index, newId: UUID().uuidString,
        block: content, undoActionName: actionName)
    guard case .rejected(let reason, let message, _) = result else {
        canvas.dismissDropFailure()
        await canvas.commitMedia([path])
        return
    }
    await logCenter.append(
        source: WYSIWYGMediaAssetImporter.logSource, level: .error,
        text: "inserting a \(entry.componentName) block for dropped \(url.lastPathComponent) was refused: \(reason.rawValue) — \(message ?? "no detail")")
    // Nothing uses the copy now: take it back out of the published site.
    await canvas.reconcileMedia()
    canvas.reportDropFailure(WYSIWYGDropFailure.refused(reason: reason, message: message, subject: .init(kind)))
}
