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
        try SiteConfigFile.update(in: siteDirectory) { try setName(newName, in: &$0) }
    }

    /// Records `name` as the site's when its `.site-config` has no `CF_PROJECT_NAME` (#2771).
    static func recordIfMissing(_ name: String, siteDirectory: URL) throws {
        try SiteConfigFile.update(in: siteDirectory) { config in
            guard SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: config) == nil else { return }
            try setName(name, in: &config)
        }
    }

    private static func setName(_ name: String, in config: inout String) throws {
        guard WorkerComposition.isValidSiteName(name) else { throw RenameError.invalidName(name) }
        config = SiteConfigFile.upsert([("CF_PROJECT_NAME", name)], into: config)
    }
}
