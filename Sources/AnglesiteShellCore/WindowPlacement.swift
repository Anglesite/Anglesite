import AnglesiteCore
import Foundation

/// Where a window is and what it shows, to open it the same the next time. Sizes are in the screen's
/// own pixels.
public struct WindowPlacement: Codable, Equatable, Sendable {
    /// A part of the screen.
    public struct Frame: Codable, Equatable, Sendable {
        public var x, y, width, height: Int
        public init(x: Int, y: Int, width: Int, height: Int) {
            (self.x, self.y, self.width, self.height) = (x, y, width, height)
        }
    }

    /// The window's frame, or the one that it goes back to from the full screen.
    public var frame: Frame
    public var isMaximized: Bool
    /// Whether the list of pages is there.
    public var showsPages: Bool
    /// Whether the settings are there.
    public var showsSettings: Bool?
    /// The page in the preview, or `nil` for the home page.
    public var route: String?

    public init(frame: Frame, isMaximized: Bool = false, showsPages: Bool = true, showsSettings: Bool = false, route: String? = nil) {
        (self.frame, self.isMaximized, self.showsPages, self.showsSettings, self.route) = (frame, isMaximized, showsPages, showsSettings, route)
    }

    /// The frame for a new window on a screen.
    ///
    /// - Parameters:
    ///   - saved: The frame of the last time. The screen can be another one now.
    ///   - others: The frames of the app's open windows. A new window is never exactly on another one.
    ///   - screen: The part of the screen without the taskbar.
    ///   - scale: The screen's scale, where 1 is 100%.
    public static func frame(saved: Frame?, others: [Frame], on screen: Frame, scale: Double) -> Frame {
        func pixels(_ points: Int) -> Int { Int((Double(points) * scale).rounded()) }
        var frame = saved ?? Frame(x: 0, y: 0, width: pixels(1280), height: pixels(820))
        frame.width = min(max(frame.width, pixels(480)), screen.width)
        frame.height = min(max(frame.height, pixels(360)), screen.height)
        if saved == nil {
            frame.x = screen.x + (screen.width - frame.width) / 2
            frame.y = screen.y + (screen.height - frame.height) / 2
        }
        let step = pixels(32)
        while others.contains(where: { $0.x == frame.x && $0.y == frame.y }) {
            frame.x += step
            frame.y += step
        }
        frame.x = min(max(frame.x, screen.x), screen.x + screen.width - frame.width)
        frame.y = min(max(frame.y, screen.y), screen.y + screen.height - frame.height)
        return frame
    }
}

/// The placements of all sites' windows, in one file.
public struct WindowPlacements: Sendable {
    private let file: CodableFileStore<[String: WindowPlacement]>

    /// - Parameter fileURL: The file. It is there after the first ``save(_:for:)``.
    public init(fileURL: URL) { file = .json(fileURL: fileURL) }

    /// The placement of a site's window the last time. A file that can't be read has none.
    public func placement(for siteID: String) -> WindowPlacement? { file.loadOrDefault([:])[siteID] }

    /// Keeps a placement.
    public func save(_ placement: WindowPlacement, for siteID: String) throws {
        var all = file.loadOrDefault([:])
        all[siteID] = placement
        try file.save(all)
    }
}
