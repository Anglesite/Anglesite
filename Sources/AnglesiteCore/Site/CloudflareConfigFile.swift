import Foundation

/// The generated `cf` Worker configuration, `Config/cloudflare.config.ts` (#2081, slice 3 of
/// `docs/specs/2026-12-16-emdash-cloudflare-config-decision.md`).
///
/// The same Worker as ``WranglerConfigFile``, written for `@astrojs/cloudflare` 15 and `cf`.
/// `EmDashDeployTarget` writes both on every publish, so `Config/wrangler.toml` stays the
/// provisioning record until a later slice moves provisioning to `cf`. Like that file it is
/// app-owned and never part of the site's repository: `ContainerDeployExecutor` stages it into
/// the guest before the build, and only when the site's installed packages are adapter 15 and
/// `cf` (``WranglerInvocation/buildConfigStagingArgv(siteDirectory:configDirectory:)``), because the
/// file imports `cf/config` and would break `astro check` on a site without that package.
///
/// A static site has one too: `SocialWorkerProvisionTarget` writes it on every publish, and
/// `ContainerDeployExecutor` stages it into ``staticSiteDirectory`` just before the deploy
/// (`WranglerInvocation.staticSiteStagingArgv(configDirectory:)`).
public enum CloudflareConfigFile {
    /// `cloudflare.config.ts`.
    public static let filename = CloudflareConfigScript.filename

    /// The directory, in the site's own, that a static site's file is staged into. Not the site's
    /// root: there `cf` finds Astro and runs its build, which writes no Worker. It is inside
    /// `.cloudflare/`, which sites don't commit.
    public static let staticSiteDirectory = ".cloudflare/worker"

    /// The template's Worker, seen from ``staticSiteDirectory``.
    static let staticSiteEntrypoint = "../../\(StaticSiteWorker.entryPath)"

    /// `<configDirectory>/cloudflare.config.ts`.
    public static func url(configDirectory: URL) -> URL {
        configDirectory.appendingPathComponent(filename, isDirectory: false)
    }

    /// The file's contents, or `nil` when it doesn't exist or can't be read as UTF-8.
    public static func read(configDirectory: URL) -> String? {
        try? String(contentsOf: url(configDirectory: configDirectory), encoding: .utf8)
    }

    /// The file's contents for the site's own root, where an EmDash site's build, deploy and preview
    /// look for it, or `nil` when there is none. Always `nil` for a static site: its file is
    /// written for ``staticSiteDirectory``, and in the root it would point out of the site.
    static func readForSiteRoot(siteDirectory: URL, configDirectory: URL) -> String? {
        guard SiteEditingSurfaces.forSourceDirectory(siteDirectory).serverRenderedDeploy else { return nil }
        return read(configDirectory: configDirectory)
    }

    /// Writes `script` atomically, creating `Config/` first if needed.
    public static func write(_ script: String, configDirectory: URL, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        try script.write(to: url(configDirectory: configDirectory), atomically: true, encoding: .utf8)
    }

    /// Whether the file names the Worker's code. A static site gets a Worker only with a feature
    /// that needs one; before that, only its files are published.
    static func runsWorker(_ script: String) -> Bool {
        script.split(whereSeparator: \.isNewline).contains { $0.hasPrefix("    entrypoint: ") }
    }

    /// Whether the file declares a Durable Object class, so that Cloudflare expects the same of every
    /// later version of the Worker.
    static func declaresDurableObjects(_ script: String) -> Bool {
        script.contains(": exports.durableObject(")
    }

    /// Writes a static site's `worker`. While provisioning still has to create one of its D1 or KV
    /// resources there is no valid file, so an earlier one is removed: `cf` must not publish it.
    static func writeStaticSite(_ worker: CloudflareConfigScript.Worker, configDirectory: URL) throws {
        do {
            let script = try CloudflareConfigScript.render(worker, header: [
                "Written by Anglesite for this site (#2081). App-owned: it lives in the site's Config/,",
                "never in its repository, and is rewritten on every publish.",
            ])
            try write(script, configDirectory: configDirectory)
        } catch CloudflareConfigScript.RenderError.missingResourceID {
            remove(configDirectory: configDirectory)
        }
    }

    /// Removes the file if it exists. A copy that no longer matches the Worker must not reach a
    /// build: with none, the staging step stops an adapter 15 build with a reason instead.
    public static func remove(configDirectory: URL, fileManager: FileManager = .default) {
        try? fileManager.removeItem(at: url(configDirectory: configDirectory))
    }
}
