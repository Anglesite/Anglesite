import AppKit
import AnglesiteCore

/// Copies the owner's logo as a PNG into the temporary folder. The theme chooser measures the copy,
/// shows it, and lets the on-device model look at it.
///
/// The copy is needed because the app may read a file that the owner picks or drops only at that
/// moment. AppKit draws it, so an SVG or a PDF works too. It never goes into the site.
enum ThemeLogoFile {
    /// The longest side of the copy, in pixels.
    private static let side = 1024.0

    /// Copies the picture at `file`. Not for the main thread: a large picture takes a while.
    ///
    /// - Returns: `nil` when the file has no picture, and for an address on the web.
    nonisolated static func copy(of file: URL) -> LogoCopy? {
        guard file.isFileURL, let picture = NSImage(contentsOf: file),
              picture.size.width > 0, picture.size.height > 0 else { return nil }
        let scale = side / max(picture.size.width, picture.size.height)
        let width = max(1, Int(picture.size.width * scale)), height = max(1, Int(picture.size.height * scale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        picture.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage(),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("theme-logo-\(UUID().uuidString).png")
        do { try png.write(to: copy) } catch { return nil }
        return LogoCopy(url: copy)
    }
}
