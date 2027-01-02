import Foundation

/// The folders that iCloud Drive or OneDrive keeps the same on all computers of a person. A site that a
/// team edits can't be in one: that service and the team's copy would both change the files, and its
/// history would come to another computer in parts.
enum CloudFolder {
    /// Whether `url` is in such a folder.
    ///
    /// - Parameter environment: Windows names the folders of OneDrive there, one for each account.
    static func contains(_ url: URL, environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        #if canImport(Darwin)
        FileManager.default.isUbiquitousItem(at: url)
        #else
        ["OneDrive", "OneDriveConsumer", "OneDriveCommercial"].compactMap { environment[$0] }.filter { !$0.isEmpty }.contains { folder in
            // Windows takes two names that differ only in the case of their letters for the same one.
            func parts(_ url: URL) -> [String] { url.standardizedFileURL.pathComponents.map { $0.lowercased() } }
            return parts(url).starts(with: parts(URL(fileURLWithPath: folder, isDirectory: true)))
        }
        #endif
    }
}
