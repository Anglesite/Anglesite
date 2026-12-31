import Foundation

/// Best-effort propagation of a site's display-name rename into its `.site-config`.
///
/// `SITE_NAME` is the name that the pages show, in the header and in link previews. It follows every
/// rename, before and after the first publish, so the owner has one name for the site and not two.
///
/// `CF_PROJECT_NAME` is the name of the site's Worker, and it is part of the site's `workers.dev`
/// address. It follows a rename only until the site touches Cloudflare (#1182): a change after that
/// would make a second Worker and leave the first one, with its address and its data, behind.
/// `WorkerNameRename` is the opposite case: it changes the Worker's name after a name collision, and
/// leaves `SITE_NAME` untouched.
public enum UntitledSitePropagation {
    /// Writes `newDisplayName` to `SITE_NAME`, and its slug to `CF_PROJECT_NAME` while that name can
    /// still change.
    ///
    /// `CF_PROJECT_NAME` can change when the site hasn't touched Cloudflare yet (neither
    /// `SiteSettings.workerDeployed` nor `.workerProvisioned` is set in `Config/settings.plist`,
    /// #1960) and it still equals the slug derived from the *current* `SITE_NAME`, so nobody chose
    /// another project name by hand.
    ///
    /// Silently does nothing if `.site-config` is missing/unreadable/unwritable, or if
    /// `newDisplayName` is blank once sanitized — a display-name rename must never fail or throw
    /// because of this.
    ///
    /// - Returns: Whether `.site-config` changed, so the caller can commit it (#2630).
    @discardableResult
    public static func propagateIfUntitled(
        newDisplayName: String,
        siteDirectory: URL,
        configDirectory: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        let configURL = siteDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath)
        guard fileManager.fileExists(atPath: configURL.path) else { return false }

        // .site-config only stores single-line `KEY=value` entries — take the first line only, so
        // an embedded newline in newDisplayName (e.g. from a hand-edited plist string) can't
        // inject extra lines into this git-tracked file.
        let sanitizedName = (newDisplayName.components(separatedBy: .newlines).first ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sanitizedName.isEmpty else { return false }

        let settings = (try? SiteConfigStore.read(from: configDirectory, fileManager: fileManager)) ?? SiteSettings()
        let isOnCloudflare = settings.workerDeployed == true || settings.workerProvisioned == true
        let newSlug = WorkerSiteName.derive(from: sanitizedName)

        let changed = try? SiteConfigFile.update(in: siteDirectory) { config in
            var values = [(key: "SITE_NAME", value: sanitizedName)]
            // What DeployCoordinator.resolveWorkerSiteName reads at publish time.
            if !isOnCloudflare, WorkerComposition.isValidSiteName(newSlug),
               let currentSiteName = SiteConfigFile.value(forKey: "SITE_NAME", in: config),
               let currentProjectName = SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: config),
               currentProjectName == WorkerSiteName.derive(from: currentSiteName) {
                values.append((key: "CF_PROJECT_NAME", value: newSlug))
            }
            config = SiteConfigFile.upsert(values, into: config)
        }
        return changed == true
    }
}
