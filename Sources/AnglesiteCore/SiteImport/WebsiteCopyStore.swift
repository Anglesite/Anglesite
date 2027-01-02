import Foundation

/// The folders on this Mac with the copies of old websites that aren't a new site yet (#1615). Each website has
/// its own, so that a copy goes on after its window closed or the app quit.
public struct WebsiteCopyStore: Sendable {
    /// How long a copy waits for its owner. The old website can change in the meantime.
    static let lifetime: TimeInterval = 7 * 24 * 60 * 60

    private let root: URL

    /// - Parameter root: Has the folders. Nothing else may be in it.
    public init(root: URL) {
        self.root = root
    }

    /// The folders in Application Support.
    public static var inApplicationSupport: WebsiteCopyStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return WebsiteCopyStore(root: support.appendingPathComponent("Anglesite/Website Copies", isDirectory: true))
    }

    /// The folder for the copy of `website`, for ``PageCopier``. It can be missing.
    public func directory(for website: OldWebsite) -> URL {
        root.appendingPathComponent(ImportSnapshot.htmlKey(website.url.absoluteString), isDirectory: true)
    }

    /// How many pages of `website` are here from an earlier copy.
    public func savedPageCount(of website: OldWebsite) -> Int {
        guard let list = PageCopier.savedList(in: directory(for: website)), list.home == website.url else { return 0 }
        return list.openedCount
    }

    public func remove(_ website: OldWebsite) {
        try? FileManager.default.removeItem(at: directory(for: website))
    }

    /// Deletes the copies that nobody went on with for a week.
    public func removeOld(now: Date = Date()) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            // The list changes after each page. A copy that just started doesn't have one yet.
            let saved = [PageCopier.listFile(in: folder), folder].lazy
                .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.first
            if now.timeIntervalSince(saved ?? .distantPast) > Self.lifetime { try? FileManager.default.removeItem(at: folder) }
        }
    }
}
