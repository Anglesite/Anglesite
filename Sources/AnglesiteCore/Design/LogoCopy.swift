import Foundation

/// The app's copy of an owner's logo, as a picture file in the temporary folder.
///
/// The file goes away with the last reference to it: when the owner removes or replaces the logo, and
/// when the window with the theme chooser closes.
public final class LogoCopy: Sendable {
    /// The picture file.
    public let url: URL

    /// Takes over the file at `url`, which nothing else may use.
    public init(url: URL) { self.url = url }

    deinit { try? FileManager.default.removeItem(at: url) }
}
