import Foundation

/// The preview's dev server in the guest (#2081 slice 5,
/// `docs/specs/2026-12-16-emdash-cloudflare-config-decision.md`).
///
/// On an EmDash site, `astro dev` runs the site's own Worker
/// (`src/worker.ts`, which also routes the social endpoints) on the Workers runtime, with the
/// bindings in `cloudflare.config.ts`. That is what `cf dev` starts too: it runs the project's
/// framework dev command. So the preview stages the app-owned `Config/cloudflare.config.ts` into
/// its clone before `astro dev` starts, and the separate local Worker session
/// (`LocalContainerControl.startWorkersDev`) isn't started for such a site.
///
/// The dev server keeps the bindings local: `@cloudflare/vite-plugin` simulates each D1, R2, KV
/// and queue binding unless the config asks for a remote one, and the app's writer never does.
/// The resource IDs in the file only name the local stores.
public enum PreviewDevServer {
    /// The guest command that installs the site's packages and serves the preview, with the
    /// `cloudflare.config.ts` staging step between them. Staging runs after the install, because
    /// its test reads the installed packages.
    ///
    /// A failed staging step logs a line and the preview still starts, as it did before this
    /// step existed: without the file, `astro dev` serves the site without its Worker bindings.
    ///
    /// - Parameters:
    ///   - siteDirectory: The guest clone, `/workspace/site`.
    ///   - port: The guest port `astro dev` listens on.
    ///   - host: The address `astro dev` binds.
    ///   - cloudflareConfig: `Config/cloudflare.config.ts`, or `nil` when the site has none.
    ///   - keepsCopy: Whether the clone is from an earlier open (``KeptSiteCopy``). Its packages are
    ///     then used again. It can also have the lock file of an `astro dev` that the guest's end
    ///     stopped, and Astro would take any process with the same number for that one.
    /// - Returns: `sh -lc <script> sh <base64 config>`. The file's text travels as `$1`, base64
    ///   encoded, never spliced into the script.
    public static func launchArgv(
        siteDirectory: String, port: Int, host: String, cloudflareConfig: String?, keepsCopy: Bool = false
    ) -> [String] {
        let install = keepsCopy
            ? KeptSiteCopy.installScript(siteDirectory: siteDirectory)
            : "/usr/local/bin/anglesite-hydrate \(siteDirectory)"
        let script = "\(install) && cd \(siteDirectory) && "
            + "{ \(configStagingScript) || echo \(stagingFailedNote) >&2; true; } && "
            + "npx astro dev\(keepsCopy ? " --ignore-lock" : "") --port \(port) --host \(host)"
        return ["sh", "-lc", script, "sh", configArgument(cloudflareConfig)]
    }

    /// Writes `$1` (base64) to `cloudflare.config.ts` in the working directory, only when `$1` is
    /// set and `cf` is installed. On a site whose packages aren't up to date yet, the file would
    /// import `cf/config`, which isn't there. A fresh clone has no copy, because the file is
    /// never in the site's repository (D6).
    ///
    /// The text is decoded to a side file and moved into place, so a failed decode or write
    /// leaves no `cloudflare.config.ts` behind: a partial one would break `astro dev` and pass
    /// ``servesWorkerTest``.
    public static let configStagingScript =
        "if [ -n \"$1\" ] && \(cfInstalledTest); then "
        + "printf '%s' \"$1\" | base64 -d > \(partialFilename) && mv -f \(partialFilename) \(CloudflareConfigFile.filename) "
        + "|| { rm -f \(partialFilename); false; }; fi"

    /// Succeeds, in the site's directory, when the site's own `cf` is installed.
    private static let cfInstalledTest = "[ -x node_modules/.bin/cf ]"

    /// Where ``configStagingScript`` decodes the file before moving it into place.
    static let partialFilename = "\(CloudflareConfigFile.filename).partial"

    /// Exits 0, run in the guest clone, when the preview's dev server runs the site's own Worker:
    /// `cloudflare.config.ts` was staged. The runtime then
    /// points the local Worker URL at the preview and starts no separate session.
    public static let servesWorkerTest =
        "[ -f \(CloudflareConfigFile.filename) ] && \(cfInstalledTest)"

    /// `$1` for ``launchArgv(siteDirectory:port:host:cloudflareConfig:keepsCopy:)``: the file's text in
    /// base64, or empty for none.
    static func configArgument(_ cloudflareConfig: String?) -> String {
        cloudflareConfig.map { Data($0.utf8).base64EncodedString() } ?? ""
    }

    /// Single-quoted for the shell; the Debug pane shows it under the preview's log.
    private static let stagingFailedNote =
        "'anglesite: could not stage cloudflare.config.ts; the preview runs without the Worker bindings'"
}
