import Foundation

/// Applies a Worker-name change to a site's `Source/.site-config`, after a Worker-name collision is
/// detected at first deploy (#740, #2291). Every publish writes the Worker's configuration
/// (``CloudflareConfigFile``) from that name, so nothing else needs to change.
public enum WorkerNameRename {
    /// Why ``WorkerNameRename/apply(newName:siteDirectory:)`` refused, before any write.
    public enum RenameError: Error, Equatable, Sendable {
        /// `newName` isn't a Worker name Cloudflare takes (`WorkerSiteName.isValidWorkerName`:
        /// lowercase alphanumerics, underscores, and dashes).
        case invalidName(String)
    }

    /// Sets `.site-config`'s `CF_PROJECT_NAME` to `newName`.
    public static func apply(newName: String, siteDirectory: URL) throws {
        guard WorkerComposition.isValidSiteName(newName) else {
            throw RenameError.invalidName(newName)
        }
        let configURL = siteDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath)
        let config = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        try SiteConfigFile.upsert([("CF_PROJECT_NAME", newName)], into: config)
            .write(to: configURL, atomically: true, encoding: .utf8)
    }

    /// Records `name` as the site's when its `.site-config` has no `CF_PROJECT_NAME` (#2771).
    static func recordIfMissing(_ name: String, siteDirectory: URL) throws {
        let config = try WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory)
        guard SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: config) == nil else { return }
        try apply(newName: name, siteDirectory: siteDirectory)
    }
}
