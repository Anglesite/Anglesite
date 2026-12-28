import AppKit
import AnglesiteCore

/// The owner's logo as a PNG in the temporary folder. The theme chooser measures it, shows it, and
/// lets the on-device model look at it.
///
/// The copy is needed because the app may read a file that the owner picks or drops only at that
/// moment. AppKit draws it, so an SVG or a PDF works too. It never goes into the site.
enum ThemeLogoFile {
    /// The longest side of the copy.
    private static let side = 1024.0

    /// Copies the picture at `url`.
    ///
    /// - Returns: `nil` when the file has no picture.
    static func copy(of url: URL) -> URL? {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        guard let picture = NSImage(contentsOf: url), picture.size.width > 0, picture.size.height > 0 else { return nil }
        let scale = side / max(picture.size.width, picture.size.height)
        var frame = CGRect(x: 0, y: 0, width: picture.size.width * scale, height: picture.size.height * scale)
        guard let image = picture.cgImage(forProposedRect: &frame, context: nil, hints: nil),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("theme-logo-\(UUID().uuidString).png")
        do { try png.write(to: copy) } catch { return nil }
        return copy
    }

    /// Deletes a copy that is no longer shown.
    static func remove(_ copy: URL?) {
        if let copy { try? FileManager.default.removeItem(at: copy) }
    }
}
