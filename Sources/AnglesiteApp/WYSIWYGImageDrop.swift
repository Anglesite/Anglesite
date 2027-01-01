import Foundation
import AnglesiteBridgeCore
import AnglesiteCore

/// A picture drop that landed: the new image block, its `src`, and the page model right after the
/// insert (the baseline the alt-text suggestion compares against, #2287).
struct WYSIWYGDroppedImage {
    let blockId: BlockId
    let assetPath: String
    let model: BlockModel
}

/// A Finder/Photos picture drop onto the edit preview (#1588 Task 13): copies the picture into the
/// site's `public/images` and inserts an image block for it where the drop landed, selected.
///
/// The drop target is resolved **before** anything is read or copied (#2334), so a drop with
/// nowhere to land writes nothing. If the insert is then refused, the copy is removed again, so a
/// failed drop leaves no new file in the site. The one exception is a host error, where the write
/// may have landed before the error and the copy may be in use.
///
/// Every failure is logged to `LogCenter` and shown to the owner on the canvas's drop-failure
/// banner (`WYSIWYGDropFailure`); a drop that works clears the banner. `resolveTarget` is
/// `resolveWYSIWYGDropTarget(at:webView:)` and `loadBytes` is
/// `WYSIWYGImageDropHandler.loadImageBytes(from:)` in the app; tests pass their own.
///
/// - Parameter license: The license to embed in the picture's metadata before it's copied
///   (#1671), or `nil` for none. A license that can't be embedded is logged, and the picture goes
///   in without it.
/// - Returns: The inserted block, or `nil` when the drop didn't work.
@MainActor
func insertDroppedImage(
    canvas: WYSIWYGCanvasController, siteDirectory: URL, license: LicenseRef?,
    logCenter: LogCenter = .shared,
    resolveTarget: () async -> Result<WYSIWYGDropTargetPayload, WYSIWYGDropTargetFailure>,
    loadBytes: () async -> Data?
) async -> WYSIWYGDroppedImage? {
    let target: WYSIWYGDropTargetPayload
    switch await resolveTarget() {
    case .success(let resolved):
        target = resolved
    case .failure(let reason):
        await logCenter.append(
            source: WYSIWYGImageAssetIngestor.logSource, level: .error,
            text: "dropped image had no place on the page to go — nothing added")
        canvas.reportDropFailure(WYSIWYGDropFailure.noPlace(reason, subject: .image))
        return nil
    }

    guard var bytes = await loadBytes() else {
        // `loadImageBytes` already logged why.
        canvas.reportDropFailure(WYSIWYGDropFailure.unreadableImage)
        return nil
    }

    // #1671: embed the license (mirroring `Insert ▸ Image…`) before `ingest` writes the copy.
    if let license, let type = WYSIWYGImageAssetIngestor.sniffedUTType(bytes) {
        do {
            if case .embedded(let embedded) = try LicenseMetadataEmbedder.embed(license, into: bytes, type: type) {
                bytes = embedded
            }
        } catch {
            await logCenter.append(
                source: WYSIWYGImageAssetIngestor.logSource, level: .warn,
                text: "failed to embed license metadata into dropped image: \(error.localizedDescription)") // owner-error-text: not shown (Debug pane)
        }
    }

    let content: BlockNodeContent
    let assetPath: String
    var drawing: SiteDrawing?
    do {
        // #2019: `ingest` reads settings and may decode/re-encode a large photo synchronously —
        // keep that off the main actor.
        let dropped = bytes
        let added = try await Task.detached(priority: .userInitiated) {
            try DroppedPicture(dropped, siteDirectory: siteDirectory, logCenter: logCenter)
        }.value
        guard let added else {
            // `ingest` already logged why it refused the bytes.
            canvas.reportDropFailure(WYSIWYGDropFailure.notUsableImage)
            return nil
        }
        switch added {
        case .photo(let path):
            assetPath = path
            // The image goes in with no `alt`, so that it has a note until the owner describes it or says
            // that it is decoration. The on-device model's description arrives later as a suggestion in
            // the inspector (#2287).
            content = BlockNodeContent(
                kind: .astro, componentName: "img",
                props: ["src": .string(path)],
                slots: [:], sourceSpan: [0, 0])
        case .drawing(let added):
            assetPath = added.assetPath
            content = added.block(in: canvas.blockPalette).content()
            drawing = added
        }
    } catch {
        await logCenter.append(
            source: WYSIWYGImageAssetIngestor.logSource, level: .error,
            text: "failed to write dropped image into public/images: \(error.localizedDescription)") // owner-error-text: not shown (Debug pane)
        canvas.reportDropFailure(WYSIWYGDropFailure.notSaved(error, subject: .image))
        return nil
    }

    let newId = UUID().uuidString
    switch await canvas.insertBlockAndSelect(
        parentId: target.parentId, slot: target.slot, index: target.index, newId: newId, block: content
    ) {
    case .applied(let model):
        canvas.drawingWasAdded(drawing)
        await canvas.commitMedia([assetPath])
        return WYSIWYGDroppedImage(blockId: newId, assetPath: assetPath, model: model)
    case .rejected(let reason, let message, _):
        await logCenter.append(
            source: WYSIWYGImageAssetIngestor.logSource, level: .error,
            text: "inserting an image block for \(assetPath) was refused: \(reason.rawValue) — \(message ?? "no detail")")
        if reason != .hostError {
            // `ingest` named the copy freshly, so nothing else can use it: take it back out.
            await removeAbandonedImage(assetPath, siteDirectory: siteDirectory, logCenter: logCenter)
        }
        canvas.reportDropFailure(WYSIWYGDropFailure.refused(reason: reason, message: message, subject: .image))
        return nil
    }
}

/// A picture that is in the site now.
private enum DroppedPicture {
    case photo(String)
    case drawing(SiteDrawing)

    /// - Returns: `nil` for a file that the site can't show. The reason is logged.
    init?(_ bytes: Data, siteDirectory: URL, logCenter: LogCenter) throws {
        if SniffedFileType(sniffing: bytes) == nil, let drawing = try SiteDrawing.add(bytes, siteDirectory: siteDirectory) {
            self = .drawing(drawing)
        } else if let path = try WYSIWYGImageAssetIngestor.ingest(bytes: bytes, siteDirectory: siteDirectory, logCenter: logCenter) {
            self = .photo(path)
        } else {
            return nil
        }
    }
}

/// Adds an SVG file that the owner chose with Insert ▸ Image… to the page, after the selected block.
///
/// - Returns: `false` when the bytes aren't an SVG file that can be read. Nothing was added then.
@MainActor
func insertChosenDrawing(
    _ bytes: Data, canvas: WYSIWYGCanvasController, siteDirectory: URL, logCenter: LogCenter = .shared
) async -> Bool {
    let drawing: SiteDrawing
    do {
        guard let added = try SiteDrawing.add(bytes, siteDirectory: siteDirectory) else { return false }
        drawing = added
    } catch {
        canvas.reportDropFailure(WYSIWYGDropFailure.notSaved(error, subject: .image))
        return true
    }
    let place = canvas.model.placeForNewBlock(after: canvas.selectedBlockId)
    switch await canvas.insertBlock(drawing.block(in: canvas.blockPalette), at: place) {
    case .applied:
        canvas.drawingWasAdded(drawing)
        await canvas.commitMedia([drawing.assetPath])
    case .rejected(let reason, let message, _):
        if reason != .hostError {
            await removeAbandonedImage(drawing.assetPath, siteDirectory: siteDirectory, logCenter: logCenter)
        }
        canvas.reportDropFailure(WYSIWYGDropFailure.refused(reason: reason, message: message, subject: .image))
    }
    return true
}

extension WYSIWYGCanvasController {
    /// Clears the message of an earlier drop. When something was taken out of `drawing`, the owner hears
    /// so, because the drawing can look different than in the program that made it.
    fileprivate func drawingWasAdded(_ drawing: SiteDrawing?) {
        if drawing?.removed.isEmpty == false {
            reportDropFailure(WYSIWYGDropFailure.drawingMadeSafe)
        } else {
            dismissDropFailure()
        }
    }
}

/// Deletes the copy a failed picture drop wrote (#2334), logging what happened.
private func removeAbandonedImage(_ assetPath: String, siteDirectory: URL, logCenter: LogCenter) async {
    let url = WYSIWYGImageAssetIngestor.fileURL(forAssetPath: assetPath, siteDirectory: siteDirectory)
    do {
        try FileManager.default.removeItem(at: url)
        await logCenter.append(
            source: WYSIWYGImageAssetIngestor.logSource, level: .info,
            text: "removed \(assetPath) — its drop was not added to the page")
    } catch {
        await logCenter.append(
            source: WYSIWYGImageAssetIngestor.logSource, level: .warn,
            text: "could not remove \(assetPath) after its drop was refused: \(error.localizedDescription)") // owner-error-text: not shown (Debug pane)
    }
}
