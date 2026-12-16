import Foundation

/// The generated `cf` Worker configuration, `Config/cloudflare.config.ts` (#2081, slice 3 of
/// `docs/specs/2026-12-16-emdash-cloudflare-config-decision.md`).
///
/// The same Worker as ``WranglerConfigFile``, written for `@astrojs/cloudflare` 15 and `cf`.
/// `EmDashDeployTarget` writes both on every publish, so `Config/wrangler.toml` stays the
/// provisioning record until a later slice moves provisioning to `cf`. Like that file it is
/// app-owned and never part of the site's repository: `ContainerDeployExecutor` stages it into
/// the guest before the build, and only when the site's installed packages are adapter 15 and
/// `cf` (``WranglerInvocation/buildConfigStagingArgv(configDirectory:)``), because the
/// file imports `cf/config` and would break `astro check` on a site without that package.
public enum CloudflareConfigFile {
    /// `cloudflare.config.ts`.
    public static let filename = CloudflareConfigScript.filename

    /// `<configDirectory>/cloudflare.config.ts`.
    public static func url(configDirectory: URL) -> URL {
        configDirectory.appendingPathComponent(filename, isDirectory: false)
    }

    /// The file's contents, or `nil` when it doesn't exist or can't be read as UTF-8.
    public static func read(configDirectory: URL) -> String? {
        try? String(contentsOf: url(configDirectory: configDirectory), encoding: .utf8)
    }

    /// Writes `script` atomically, creating `Config/` first if needed.
    public static func write(_ script: String, configDirectory: URL, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        try script.write(to: url(configDirectory: configDirectory), atomically: true, encoding: .utf8)
    }

    /// Removes the file if it exists. A copy that no longer matches the Worker must not reach a
    /// build: with none, the staging step stops an adapter 15 build with a reason instead.
    public static func remove(configDirectory: URL, fileManager: FileManager = .default) {
        try? fileManager.removeItem(at: url(configDirectory: configDirectory))
    }
}
