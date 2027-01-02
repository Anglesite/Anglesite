import AnglesiteCore
import AnglesiteSiteModel
import AppKit
import Foundation

// What the models of shared editing in AnglesiteCore need from the Mac: its words, its panels, and when
// it wakes.

extension SharedSiteModel {
    /// Off until two people have tested it on two Macs.
    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["ANGLESITE_SHARED_EDITING"] == "1"
            || UserDefaults.standard.bool(forKey: AppSettings.Key.sharedEditingEnabled)
    }

    /// The model of one site window.
    static func forWindow() -> SharedSiteModel {
        SharedSiteModel(publish: .forWindow(), observeWake: { wake in
            let center = NSWorkspace.shared.notificationCenter
            let observer = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
                // `queue: .main` makes this block run on the main thread.
                MainActor.assumeIsolated { wake() }
            }
            return { center.removeObserver(observer) }
        })
    }

    /// Starts to get changes, when several people edit the site. The other parameters are those of
    /// ``start(siteID:package:templateDirectory:appVersion:isEditing:didChange:)``.
    func start(
        for site: CurrentSite, isEnabled: Bool = SharedSiteModel.isEnabled, isEditing: @escaping @MainActor @Sendable () -> Bool,
        didChange: @escaping @MainActor @Sendable (SharedSiteUpdater.Update) async -> Void
    ) {
        guard isEnabled else { return stop() }
        start(
            siteID: site.id, package: AnglesitePackage(url: site.packageURL), templateDirectory: TemplateRuntime.resolve().url,
            isEditing: isEditing, didChange: didChange)
    }
}

extension SharedSitePublishModel {
    static func forWindow() -> SharedSitePublishModel {
        SharedSitePublishModel(fallbackMessage: { review in
            for case .page(let name, _) in review.items { return String(localized: "Changed “\(name)”") }
            return String(localized: "Changed the site")
        }, didPublish: {
            NSAccessibility.post(
                element: NSApp as Any, notification: .announcementRequested,
                userInfo: [
                    .announcement: String(localized: "Your changes are published"),
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ])
        })
    }
}

extension SharedSitePublishModel.Failure {
    var ownerFacing: OwnerFacingCopy.Failure {
        switch self {
        case .notChecked(let detail):
            .init(
                summary: String(localized: "Anglesite's safety check couldn't run, so nothing was published. Your changes are saved. When the preview shows, try again."),
                detail: detail)
        case .notSent(let detail):
            .init(
                summary: String(localized: "Anglesite couldn't publish your changes. They are saved on this Mac. Check your internet connection, then try again."),
                detail: detail)
        }
    }
}

extension JoinSiteModel {
    static func forWindow() -> JoinSiteModel {
        JoinSiteModel(
            folder: defaultFolder(AppSettings.shared), onConnected: { AppSettings.shared.gitHubAccount = $0 },
            register: { try await SiteActions.registerPackage($0) })
    }

    /// The folder for new sites. A site that a team edits can't be in iCloud Drive, which is the usual
    /// place: iCloud and the team's copy would both change the files.
    private static func defaultFolder(_ settings: AppSettings) -> URL {
        settings.sitesRootSource == .iCloudContainer
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Sites", isDirectory: true) : settings.sitesRoot
    }

    /// Downloads the chosen site and opens it. The app in the Mac App Store can write only to a folder that
    /// the person chose, so it asks for one first.
    func joinOrOpenSelected(onJoined: @escaping @MainActor (SiteStore.Site) -> Void) {
        #if ANGLESITE_MAS
        if let selected, siteHere(selected) == nil { guard chooseFolder() else { return } }
        #endif
        joinSelected(onJoined: onJoined)
    }

    /// Asks where the new site goes.
    ///
    /// - Returns: Whether the person chose a folder.
    @discardableResult
    func chooseFolder() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose the folder for the site. It can't be in iCloud Drive.")
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        folder = url
        return true
    }
}

extension JoinSiteModel.Failure {
    var ownerFacing: OwnerFacingCopy.Failure {
        switch self {
        case .token(let message, let detail): .init(summary: message, detail: detail)
        case .signInEnded:
            .init(summary: String(localized: "GitHub doesn't accept the sign-in any more. Sign in again."), detail: nil)
        case .noConnection(let detail):
            Self.copy(
                String(localized: "Anglesite couldn't reach GitHub."), next: String(localized: "Check your internet connection, then try again."),
                detail)
        case .noList(let detail):
            Self.copy(
                String(localized: "Anglesite couldn't get your sites from GitHub."), next: String(localized: "Try again in a few minutes."),
                detail)
        case .folderInCloud(let path):
            .init(summary: String(localized: "A site that a team edits can't be in iCloud Drive. Choose another folder."), detail: path)
        case .notOpened(let packageName, let detail):
            Self.copy(
                String(localized: "The site is on this Mac, but Anglesite couldn't open it."),
                next: String(localized: "Choose File ▸ Open Site…, then choose “\(packageName)”."), detail)
        case .notASite:
            .init(summary: String(localized: "This isn't a site that Anglesite can open. Ask the person who made it."), detail: nil)
        case .fileNames(let paths):
            .init(
                summary: String(localized: "Some files in this site have names that don't work on every computer. Ask the person who made the site to rename them."),
                detail: paths.joined(separator: "\n"))
        case .notDownloaded(let detail):
            .init(
                summary: String(localized: "Anglesite couldn't download the site. Check your internet connection and the free space on this Mac, then try again."),
                detail: detail)
        }
    }

    private static func copy(_ happened: String, next: String, _ detail: String) -> OwnerFacingCopy.Failure {
        .init(summary: OwnerPhrasing.compose(happened: happened, safe: nil, next: next), detail: detail)
    }
}
