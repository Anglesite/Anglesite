import Foundation
import AnglesiteCore

/// A Finder drop of a sound or video file onto the edit preview (#2366): copies the file into the
/// site and inserts an Audio Player or Video Player block with it already set, where the drop
/// landed — the same one-gesture shape as a dropped picture (#1588 Task 13). The insert is one
/// undo step ("Undo Add Video"); undoing it moves the copy out of the published site, and Redo
/// moves it back (`WYSIWYGCanvasController.reconcileMedia()`).
///
/// The drop target is resolved **before** anything is copied, so a drop with nowhere to land
/// writes nothing. Every refusal is logged to `LogCenter` (the drop pipeline's "no silent failure
/// paths" rule), under the same `"wysiwyg-drop"` source as a picture drop. `resolveTarget` is
/// `resolveWYSIWYGDropTarget(at:webView:)` in the app; tests pass a fixed target.
@MainActor
func insertDroppedMedia(
    _ url: URL, kind: WYSIWYGMediaFileKind, canvas: WYSIWYGCanvasController, siteDirectory: URL,
    logCenter: LogCenter = .shared,
    resolveTarget: () async -> WYSIWYGDropTargetPayload?
) async {
    guard let entry = WYSIWYGCanvasController.mediaPlayerEntry(for: kind),
          let srcProp = entry.props.first(where: { $0.fileKind == kind })?.name
    else {
        await logCenter.append(
            source: WYSIWYGMediaAssetImporter.logSource, stream: .stderr,
            text: "no player block for a dropped \(kind.rawValue) file — ignoring drop")
        return
    }
    guard let target = await resolveTarget() else {
        await logCenter.append(
            source: WYSIWYGMediaAssetImporter.logSource, stream: .stderr,
            text: "dropped \(url.lastPathComponent) had no place on the page to go — nothing added")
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
            source: WYSIWYGMediaAssetImporter.logSource, stream: .stderr,
            text: "failed to add dropped \(url.lastPathComponent) to the site: \(error.localizedDescription)") // owner-error-text: not shown (Debug pane)
        return
    }
    canvas.trackMedia([path])
    let content = BlockNodeContent(
        kind: entry.kind, componentName: entry.componentName, props: [srcProp: .string(path)], slots: [:], sourceSpan: [0, 0])
    let actionName = kind == .audio ? String(localized: "Add Sound") : String(localized: "Add Video")
    let result = await canvas.insertBlockAndSelect(
        parentId: target.parentId, slot: target.slot, index: target.index, newId: UUID().uuidString,
        block: content, undoActionName: actionName)
    guard case .rejected(let reason, let message, _) = result else { return }
    await logCenter.append(
        source: WYSIWYGMediaAssetImporter.logSource, stream: .stderr,
        text: "inserting a \(entry.componentName) block for dropped \(url.lastPathComponent) was refused: \(reason.rawValue) — \(message ?? "no detail")")
    // Nothing uses the copy now: take it back out of the published site.
    await canvas.reconcileMedia()
}
