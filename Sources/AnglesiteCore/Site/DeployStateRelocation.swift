import Foundation

/// Moves app-owned deploy state out of a site's `Source/` repo into its package's `Config/`
/// (#1960, decision D6) — one of the existing-site migration steps `ExistingSiteMigration` and
/// `SiteWindowModel.loadAndStart()` run on every open, under the #745 mechanism (idempotent
/// check → silent apply → batch commit via `ExistingSiteMigrationCommitter`).
///
/// `.site-config`'s `CF_WORKER_DEPLOYED` / `CF_WORKER_PROVISIONED` / `CF_SOURCE_BUCKET` become
/// `SiteSettings.workerDeployed` / `.workerProvisioned` / `.sourceBundleBucket`. Settings are written
/// *before* the keys are removed from `.site-config`, so an interruption leaves both (re-copied
/// harmlessly next time) rather than neither.
///
/// A site from before #1960 may still have a `Source/wrangler.toml`. Nothing reads it (#2081).
///
/// No decision is ever asked: the app knows where its own state belongs ("the app advises; it does
/// not delegate the decision"). The other keys in `.site-config` (`SITE_URL`, `CF_PROJECT_NAME`,
/// `ATPROTO_DID`, …) stay put — the template's build scripts read them, so they are build input,
/// not app-only state; see `docs/specs/2026-09-08-site-file-ownership-classification-decision.md`.
public enum DeployStateRelocation {
    /// The `.site-config` keys that move to `SiteSettings`, in the order they are migrated.
    public static let legacyMarkerKeys = ["CF_WORKER_DEPLOYED", "CF_WORKER_PROVISIONED", "CF_SOURCE_BUCKET"]

    /// What ``DeployStateRelocation/check(sourceDirectory:configDirectory:fileManager:)`` found still
    /// living in `Source/`.
    public struct Plan: Equatable, Sendable {
        /// The subset of ``legacyMarkerKeys`` still present in `.site-config`.
        public var legacyMarkerKeys: [String] = []
        /// `true` when nothing needs to move — the common case on every open after the first.
        public var isEmpty: Bool {
            legacyMarkerKeys.isEmpty
        }

        public init(legacyMarkerKeys: [String] = []) {
            self.legacyMarkerKeys = legacyMarkerKeys
        }
    }

    /// Read-only inspection — never touches disk beyond reading `.site-config`.
    public static func check(sourceDirectory: URL, configDirectory: URL, fileManager: FileManager = .default) -> Plan {
        var plan = Plan()
        let siteConfigURL = sourceDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath)
        if let config = try? String(contentsOf: siteConfigURL, encoding: .utf8) {
            plan.legacyMarkerKeys = legacyMarkerKeys.filter { SiteConfigFile.value(forKey: $0, in: config) != nil }
        }
        return plan
    }

    /// Applies what ``check(sourceDirectory:configDirectory:fileManager:)`` finds and returns the
    /// `Source/`-relative paths it changed, for the caller to hand to
    /// `ExistingSiteMigrationCommitter.commit`. Best-effort: a failure retries on the next open.
    @discardableResult
    public static func apply(sourceDirectory: URL, configDirectory: URL, fileManager: FileManager = .default) -> [String] {
        let plan = check(sourceDirectory: sourceDirectory, configDirectory: configDirectory, fileManager: fileManager)
        var touched: [String] = []

        if !plan.legacyMarkerKeys.isEmpty {
            let siteConfigURL = sourceDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath)
            if let config = try? String(contentsOf: siteConfigURL, encoding: .utf8) {
                var settings = (try? SiteConfigStore.read(from: configDirectory, fileManager: fileManager)) ?? SiteSettings()
                if SiteConfigFile.value(forKey: "CF_WORKER_DEPLOYED", in: config) != nil { settings.workerDeployed = true }
                if SiteConfigFile.value(forKey: "CF_WORKER_PROVISIONED", in: config) != nil { settings.workerProvisioned = true }
                if let bucket = SiteConfigFile.value(forKey: "CF_SOURCE_BUCKET", in: config)?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !bucket.isEmpty {
                    settings.sourceBundleBucket = bucket
                }
                if (try? SiteConfigStore.write(settings, to: configDirectory, fileManager: fileManager)) != nil {
                    let stripped = SiteConfigFile.remove(plan.legacyMarkerKeys, from: config)
                    if (try? stripped.write(to: siteConfigURL, atomically: true, encoding: .utf8)) != nil {
                        touched.append(WebsiteAnalyticsAsset.configRelativePath)
                    }
                }
            }
        }

        return touched
    }
}
