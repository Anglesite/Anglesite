import Foundation

/// Applies a Worker-name change to an already-scaffolded site's `Config/wrangler.toml` and
/// `Source/.site-config`, after a Worker-name collision is detected at first deploy (#740).
///
/// Only the `name = "..."` line in `wrangler.toml` is rewritten — not a full regenerate via
/// `WorkerComposition.generateWranglerToml` — because there is no reader that reconstructs the
/// `[Feature]` list or provisioned D1/KV resource IDs from an already-written file, and a full
/// regenerate would silently drop any social-feature config a user provisioned (via
/// `SocialWorkerProvisionCommand`) before their first deploy.
public enum WorkerNameRename {
    /// Ways ``WorkerNameRename/apply(newName:siteDirectory:configDirectory:repairingConfig:fileManager:)`` can
    /// refuse — all thrown before any write, so a failed rename never leaves the two files
    /// half-updated.
    public enum RenameError: Error, Equatable, Sendable {
        /// `newName` doesn't satisfy wrangler's `name` rule (`WorkerSiteName.isValidWorkerName`:
        /// lowercase alphanumerics, underscores, and dashes).
        case invalidName(String)
        /// No `Config/wrangler.toml` — the site was never scaffolded for deploy, so there is
        /// nothing to rename.
        case wranglerConfigMissing
        /// `wrangler.toml` exists but has no `name = "..."` line to rewrite — surfaced rather
        /// than appending one, since a hand-edited file shouldn't be silently restructured.
        case nameLineNotFound
    }

    /// Rewrites `Config/wrangler.toml`'s `name = "..."` line and `.site-config`'s
    /// `CF_PROJECT_NAME` to `newName`. Throws `.invalidName` before touching any file if
    /// `newName` doesn't satisfy wrangler's lowercase `name` rule
    /// (`WorkerComposition.isValidSiteName`), so a rejected name never gets partially written.
    ///
    /// With `repairingConfig` (#2291), a missing `wrangler.toml` is regenerated as the
    /// static-only config `SiteScaffolder` writes, and a file with no top-level `name` line gets
    /// one prepended, instead of throwing `.wranglerConfigMissing` / `.nameLineNotFound`. The
    /// app uses this when it picks a free name for the owner: it knows how to fix both, so it
    /// doesn't ask.
    ///
    /// If writing `.site-config` fails after `wrangler.toml` was written, `wrangler.toml` is
    /// restored (or removed, if it was created here), so the two files never disagree.
    public static func apply(
        newName: String,
        siteDirectory: URL,
        configDirectory: URL,
        repairingConfig: Bool = false,
        fileManager: FileManager = .default
    ) throws {
        guard WorkerComposition.isValidSiteName(newName) else {
            throw RenameError.invalidName(newName)
        }

        let original = WranglerConfigFile.read(configDirectory: configDirectory)
        let renamed: String
        if let original {
            if let rewritten = WranglerConfigFile.rewritingName(newName, in: original) {
                renamed = rewritten
            } else if repairingConfig {
                // Top-level keys must precede the first table, so prepending is valid TOML.
                renamed = "name = \"\(newName)\"\n" + original
            } else {
                throw RenameError.nameLineNotFound
            }
        } else if repairingConfig {
            renamed = try WorkerComposition.generateWranglerToml(siteName: newName, workers: []).toml
        } else {
            throw RenameError.wranglerConfigMissing
        }
        try WranglerConfigFile.write(renamed, configDirectory: configDirectory, fileManager: fileManager)

        let configURL = siteDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath)
        let config = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        let updated = SiteConfigFile.upsert([("CF_PROJECT_NAME", newName)], into: config)
        do {
            try updated.write(to: configURL, atomically: true, encoding: .utf8)
        } catch {
            if let original {
                try? WranglerConfigFile.write(original, configDirectory: configDirectory, fileManager: fileManager)
            } else {
                try? fileManager.removeItem(at: WranglerConfigFile.url(configDirectory: configDirectory))
            }
            throw error
        }
    }
}
