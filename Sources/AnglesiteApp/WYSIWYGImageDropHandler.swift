import Foundation
import UniformTypeIdentifiers
import AnglesiteCore

/// Reads raw image bytes from a Finder/Photos drag's `NSItemProvider`s (#1588 Task 13, design
/// doc §4: "Finder/Photos drag-in → asset ingestion"). Tries `public.image` first (what Photos
/// hands over, and what Finder offers for files whose UTI conforms to image), then falls back to
/// `public.file-url` (a plain file drag) read straight off disk.
///
/// Every `nil` return is logged to `LogCenter` first (the plan's Global Constraints: "no silent
/// failure paths — every bridge rejection/drop logs"). The caller (`insertDroppedImage`) turns a
/// `nil` into a short owner message on the canvas (#2334, `WYSIWYGDropFailure.unreadableImage`);
/// the technical reason stays here, in the debug pane.
@MainActor
enum WYSIWYGImageDropHandler {
    /// `LogCenter` source string for the whole Finder/Photos drop pipeline — matches
    /// `WYSIWYGScriptHandler`'s `"wysiwyg-bridge"` naming so the debug pane groups them together.
    nonisolated static let logSource = "wysiwyg-drop"

    static func loadImageBytes(from providers: [NSItemProvider], logCenter: LogCenter = .shared) async -> Data? {
        guard let provider = providers.first else {
            await logCenter.append(source: logSource, stream: .stderr, text: "drop carried no item providers")
            return nil
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            do {
                return try await loadDataRepresentation(provider, typeIdentifier: UTType.image.identifier)
            } catch {
                await logCenter.append(
                    source: logSource, stream: .stderr,
                    text: "failed to read \(UTType.image.identifier) representation: \(error.localizedDescription)") // owner-error-text: not shown (Debug pane)
            }
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            do {
                let urlData = try await loadDataRepresentation(provider, typeIdentifier: UTType.fileURL.identifier)
                guard let url = URL(dataRepresentation: urlData, relativeTo: nil) else {
                    await logCenter.append(
                        source: logSource, stream: .stderr, text: "dropped file-url item was not a decodable URL")
                    return nil
                }
                return try Data(contentsOf: url)
            } catch {
                await logCenter.append(
                    source: logSource, stream: .stderr,
                    text: "failed to read dropped file contents: \(error.localizedDescription)") // owner-error-text: not shown (Debug pane)
                return nil
            }
        }
        await logCenter.append(
            source: logSource, stream: .stderr,
            text: "drop offered no image or file-url representation (types: \(provider.registeredTypeIdentifiers.joined(separator: ", ")))")
        return nil
    }

    /// What a drop carries, decided before any bytes are read (#2366).
    enum DropContent: Equatable {
        /// A sound or video file: starts the matching player block.
        case media(url: URL, kind: WYSIWYGMediaFileKind)
        /// A picture (Photos, or a Finder image file): the image path below handles it.
        case image
        /// A Finder file that is neither: refused (and logged) without reading it, so an `.avi`
        /// or `.mkv` is never read into memory as would-be image bytes.
        case unsupported(fileName: String)
    }

    /// Classifies a drop by its first item, from its type and file name only.
    static func classify(_ providers: [NSItemProvider], logCenter: LogCenter = .shared) async -> DropContent {
        guard let provider = providers.first,
              !provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
              provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
              let urlData = try? await loadDataRepresentation(provider, typeIdentifier: UTType.fileURL.identifier),
              let url = URL(dataRepresentation: urlData, relativeTo: nil)
        else { return .image }
        if let kind = WYSIWYGMediaFileKind.player(forFileNamed: url.lastPathComponent) {
            return .media(url: url, kind: kind)
        }
        if WYSIWYGMediaFileKind.image.accepts(fileNamed: url.lastPathComponent) {
            return .image
        }
        await logCenter.append(
            source: logSource, stream: .stderr,
            text: "dropped \(url.lastPathComponent) isn't a picture, sound file or video the editor can use — ignoring drop")
        return .unsupported(fileName: url.lastPathComponent)
    }

    private static func loadDataRepresentation(_ provider: NSItemProvider, typeIdentifier: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let data else {
                    continuation.resume(throwing: CocoaError(.fileReadUnknown))
                    return
                }
                continuation.resume(returning: data)
            }
        }
    }
}
