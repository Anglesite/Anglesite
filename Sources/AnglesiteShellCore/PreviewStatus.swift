import Foundation

/// What a shell's window shows in the place of the preview, and its words.
///
/// Plain strings, not `String(localized:)`, as in ``ShellFailureCopy``.
public enum PreviewStatus: Equatable, Sendable {
    /// No site is open.
    case noSite
    /// The site starts.
    ///
    /// - Parameters:
    ///   - name: The site's name.
    ///   - step: What takes the time now.
    case starting(name: String, step: StartStep)
    /// The preview is at `url`.
    case ready(name: String, url: URL)
    /// The site or its preview didn't open. `message` is for the owner.
    case failed(name: String, message: String)

    /// What a site waits for while it starts.
    public enum StartStep: Equatable, Sendable {
        /// The container image downloads, which takes minutes.
        ///
        /// - Parameter percent: How much is there, or `nil` when nobody knows.
        case download(percent: Int?)
        /// The container and the dev server start.
        case boot
    }

    /// The title of the window.
    public var windowTitle: String {
        switch self {
        case .noSite: "Anglesite"
        case .starting(let name, _), .ready(let name, _), .failed(let name, _): name
        }
    }

    /// The large line in the place of the preview, or `nil` when the preview itself is there.
    public var heading: String? {
        switch self {
        case .noSite: "No Site Open"
        case .starting(let name, _): "Starting \(name)…"
        case .ready: nil
        case .failed: "Preview Failed"
        }
    }

    /// The text below ``heading``.
    public var explanation: String? {
        switch self {
        case .noSite: "Open a .anglesite package to start its preview."
        case .starting(_, .download):
            "Downloading the tools Anglesite needs to show your site. This happens once, and again after some updates. It can take several minutes."
        case .starting(_, .boot):
            "Booting the site container and dev server. First boot clones the site and installs dependencies."
        case .ready: nil
        case .failed(_, let message): message
        }
    }
}
