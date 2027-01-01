import AnglesiteCore
import AnglesiteShellCore
import AnglesiteSiteModel
import AnglesiteWindowsContainer
import Foundation
import WindowsUISupport

/// Anglesite for Windows (#569). It owns the windows, one for each open site, and what they share.
final class AnglesiteWindowsApp: XamlApplication {
    override func launched() { ui { Windows.shared.start() } }
}

/// The open windows, and what they share.
@MainActor
final class Windows {
    static let shared = Windows()

    /// One virtual machine for all sites. It runs only while a site is open.
    let container = WslContainerControl()
    let placements = WindowPlacements(fileURL: WslContainerControl.Options.defaultStorage
        .deletingLastPathComponent().appending(path: "windows.json"))
    private(set) var open: [MainWindow] = []
    /// The sites that were open before, for the menus and the first page.
    private(set) var recent: [SiteStore.Site] = [] {
        didSet { open.forEach { $0.show(recent: recent) } }
    }

    /// Reads the list of sites. Without it, the first site that opens would replace the list.
    private var loading: Task<Void, Never>?

    fileprivate func start() {
        // Until the app has a Debug pane, the log is for a developer who starts it from a terminal. Not
        // `print`, whose text waits in a buffer.
        Task.detached {
            let log = await LogCenter.shared.subscribe()
            for await line in log.stream {
                try? FileHandle.standardError.write(contentsOf: Data("[\(line.source)/\(line.level.rawValue)] \(line.text)\n".utf8))
            }
        }
        loading = Task {
            do { try await SiteStore.shared.load() } catch { log("The recent sites did not open: \(error)", level: .warn) }
        }
        SingleInstance.takeLaterStarts()
        let path = CommandLine.arguments.dropFirst().first
        open(path.map { URL(filePath: $0) }, from: nil)
        Task {
            await loading?.value
            for await sites in SiteStore.shared.changeStream() { recent = sites }
        }
    }

    /// Puts a site on the list of recent sites.
    func record(_ package: AnglesitePackage) async throws -> SiteStore.Site {
        await loading?.value
        return try await SiteStore.shared.record(package)
    }

    /// Opens a site, or a window without one.
    ///
    /// - Parameters:
    ///   - url: The `.anglesite` package. If a window has it already, that one comes to the front.
    ///   - window: The window that asks. It takes the site if it has none.
    func open(_ url: URL?, from window: MainWindow?) {
        // A window that closes takes nothing any more, and its container can need some seconds to stop.
        let usable = open.filter { $0.closing == nil }
        if let url, let same = usable.first(where: { $0.hasSite(at: url) }) { return same.activate() }
        let before = url.flatMap { url in open.first { $0.closing != nil && $0.hasSite(at: url) }?.closing }
        let free = window ?? usable.first
        if let url, let free, free.closing == nil, !free.hasSite { return free.open(AnglesitePackage(url: url), after: before) }
        let new = MainWindow(app: self, others: open.map(\.frame))
        open.append(new)
        new.show(recent: recent)
        new.activate()
        new.start(with: url.map { AnglesitePackage(url: $0) }, after: before)
    }

    /// Takes a closed window off the list. WinUI ends the app after the last one.
    func didClose(_ window: MainWindow) { open.removeAll { $0 === window } }

    /// Closes all windows, which ends the app.
    func exit() { open.forEach { $0.close() } }

    func log(_ text: String, level: ConsoleLevel = .info) {
        Task { await LogCenter.shared.append(source: "window", level: level, text: text) }
    }
}
