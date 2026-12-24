import Foundation

/// The one place that builds `npx wrangler` argv, resolves which secrets a wrangler call may see
/// in-guest, and runs the exec-and-drain-to-`LogCenter` loop shared by every `wrangler` call site
/// (`ContainerCommandRunner`, `ContainerDeployExecutor`) — see #1821.
public enum WranglerInvocation {
    /// Which Cloudflare secrets a wrangler call may see in-guest — the single source of truth
    /// every wrangler call site (`ContainerCommandRunner`'s resource-creation/secret-push/
    /// migration calls, and `ContainerDeployExecutor`'s `.wrangler`/`.bundleUpload`/
    /// `.wranglerSubcommand` steps) delegates to via `guestEnvironment(from:scope:)` below,
    /// rather than each re-declaring its own allowlist. `.tokenOnly` covers the arbitrary
    /// provisioning subcommands; `.tokenAndAccount` covers `.wrangler`/`.bundleUpload`, which also
    /// need `CLOUDFLARE_ACCOUNT_ID` (#1853).
    public enum EnvScope: Sendable {
        case tokenOnly
        case tokenAndAccount
    }

    /// `["npx", "wrangler"] + subcommand` — the argv every plain (non-shell-wrapped) wrangler
    /// invocation shares.
    public static func argv(subcommand: [String]) -> [String] {
        ["npx", "wrangler"] + subcommand
    }

    /// The guest shell argv that overwrites `wrangler.toml` in the guest's current working
    /// directory with the host package's current `Config/wrangler.toml` (#1084, #1960) — `nil`
    /// when the host has no file yet (a site that has never been scaffolded for deploy), meaning
    /// there's nothing to stage. Base64-encodes the content so it embeds directly in the `sh -c`
    /// string with no shell-quoting/escaping surface, mirroring
    /// `ContainerizationControl.writeGuestFile`. Callers run this before every wrangler
    /// invocation that reads configuration — `deploy`, `secret put`, `d1 migrations apply` —
    /// because the guest's clone of `Source/` carries no `wrangler.toml` at all.
    public static func configStagingArgv(configDirectory: URL) -> [String]? {
        guard let contents = WranglerConfigFile.read(configDirectory: configDirectory) else { return nil }
        let encoded = Data(contents.utf8).base64EncodedString()
        return ["sh", "-c", "echo \(encoded) | base64 -d > \(WranglerConfigFile.filename)"]
    }

    /// A shell test that succeeds when the guest's installed packages are `@astrojs/cloudflare`
    /// 15 or later and `cf` (#2081): the site builds into Build Output v1 and reads
    /// `cloudflare.config.ts`. Run in the site's directory.
    static let cloudflareToolchainTest =
        "[ -f node_modules/cf/package.json ] && node -e 'process.exit(parseInt(require(\"./node_modules/@astrojs/cloudflare/package.json\").version, 10) >= 15 ? 0 : 1)' 2>/dev/null"

    /// The exit status the staging script uses when the site needs `cloudflare.config.ts` and
    /// the host has none to stage.
    public static let cloudflareConfigMissingExitCode: Int32 = 3

    /// ``configStagingArgv(configDirectory:)`` for the build (#2081): the same `wrangler.toml`
    /// write, then `Config/cloudflare.config.ts`, as the guest's installed packages call for:
    ///
    /// - adapter 15 and `cf` installed: the file is written to the working directory, or, when
    ///   the host has none for it (``CloudflareConfigFile/readForSiteRoot(siteDirectory:configDirectory:)``), the script exits with ``cloudflareConfigMissingExitCode`` and says so
    ///   on stderr, because that build would publish a Worker with no bindings;
    /// - anything else: any copy left by an earlier build is removed, because the file imports
    ///   `cf/config` and `astro check` fails on a site without that package.
    ///
    /// One exec, so a build costs no more guest round trips than before. `nil` when the host has
    /// no `wrangler.toml`, as for ``configStagingArgv(configDirectory:)``: an EmDash site always
    /// has one by the time it builds, because `EmDashDeployTarget` writes both files first. The
    /// `cloudflare.config.ts` content travels base64-encoded as the positional `$1`, never
    /// spliced into the script.
    public static func buildConfigStagingArgv(siteDirectory: URL, configDirectory: URL) -> [String]? {
        guard let wrangler = configStagingArgv(configDirectory: configDirectory) else { return nil }
        let encoded = CloudflareConfigFile.readForSiteRoot(siteDirectory: siteDirectory, configDirectory: configDirectory)
            .map { Data($0.utf8).base64EncodedString() } ?? ""
        let file = CloudflareConfigFile.filename
        let script = """
            \(wrangler[2]) && \
            if \(cloudflareToolchainTest); then \
            if [ -z "$1" ]; then echo "This site builds with Cloudflare's adapter 15, but Anglesite has no \(file) for it. Publish again; the deploy log above says why it couldn't be written." >&2; exit \(cloudflareConfigMissingExitCode); fi; \
            printf '%s' "$1" | base64 -d > \(file); \
            else rm -f \(file); fi
            """
        return ["sh", "-c", script, "sh", encoded]
    }

    /// The exit status of ``deployScript`` when the build is Build Output v1 but `cf` isn't installed.
    public static let cfMissingExitCode: Int32 = 2

    /// Why ``deployScript`` stopped when `cf` isn't installed: what it means for the site, not an
    /// npm task. The site's preview installs its packages (hydrate) when it starts.
    public static let cfMissingReason =
        "This site's build publishes with Cloudflare's cf tool, and that tool isn't installed in the site's preview yet. Anglesite installs the site's packages when the preview starts, so restarting the preview and publishing again should fix this."

    /// The environment key that carries the secrets a publish sends with the new Worker
    /// version, as one JSON object of name to value (#2081 slice 4). Only the `.wrangler` step's
    /// guest sees it, and ``deployScript`` passes it to `cf`/`wrangler` on stdin, so a secret is
    /// never on a command line or in a file.
    public static let deploySecretsEnvironmentKey = "ANGLESITE_DEPLOY_SECRETS_JSON"

    /// The guest shell script the `.wrangler` step runs (#2081): `cf deploy --prebuilt` when the
    /// build left Build Output v1 (`@astrojs/cloudflare` 15), otherwise `wrangler deploy`, as
    /// before. The step's own arguments (`--message`) follow the script as `"$@"`; both commands
    /// take them.
    ///
    /// - `--no-provision`: the app provisions the Worker's resources itself and records their
    ///   ids, so `cf` must never create one it doesn't know about.
    /// - No `--force`: in a non-interactive run `cf` stops on remote changes it didn't make, and
    ///   that stop is the owner's to look at.
    /// - `2>&1`: `cf` writes its whole deploy report to stderr; the step reads stdout for the
    ///   deployed URL and version ID, as it does for wrangler. For the same reason the missing-`cf`
    ///   reason goes to stdout: the step's result carries stdout only.
    /// - `--tag` and `--message`: `cf` 1.1.0 takes both, as wrangler does (`cf deploy --help`,
    ///   and a `--prebuilt --no-provision --dry-run --tag anglesite --message …` run exits 0).
    /// - `--secrets-file /dev/stdin` (#2081 slice 4): only when the target sends secrets in
    ///   ``deploySecretsEnvironmentKey``. Both tools read the file as JSON first, and keep every
    ///   secret the file doesn't name. Without secrets, their input is empty. The tool's own
    ///   subshell unsets the variable before `exec`, so neither the tool nor anything it starts
    ///   (npm scripts, esbuild, a site dependency) has the secrets in its environment. The `cf`
    ///   branch exits with that subshell's status rather than falling through to wrangler.
    public static let deployScript = """
        if [ -n "$\(deploySecretsEnvironmentKey)" ]; then set -- "$@" --secrets-file /dev/stdin; fi; \
        if [ -f .cloudflare/output/v1/config.json ]; then \
        if [ ! -x node_modules/.bin/cf ]; then echo "\(cfMissingReason)"; exit \(cfMissingExitCode); fi; \
        printf '%s' "$\(deploySecretsEnvironmentKey)" | (unset \(deploySecretsEnvironmentKey); exec node_modules/.bin/cf deploy --prebuilt --no-provision "$@" 2>&1); exit $?; \
        fi; \
        printf '%s' "$\(deploySecretsEnvironmentKey)" | (unset \(deploySecretsEnvironmentKey); exec npx wrangler deploy "$@")
        """

    /// The exit status of ``cfSubcommandScript`` when the site doesn't publish with `cf` (its
    /// installed packages aren't `@astrojs/cloudflare` 15 and `cf`), so nothing ran.
    public static let notCloudflareToolchainExitCode: Int32 = 4

    /// The guest shell script a `.cfSubcommand` step runs (#2081 slice 4): the site's own `cf`
    /// with the step's arguments as `"$@"`, only when the internal `cloudflareToolchainTest` passes, and
    /// otherwise exit ``notCloudflareToolchainExitCode``. Never `npx cf`, which could fetch a `cf`
    /// the site didn't install. Its input is empty, so `cf` never waits on a prompt.
    public static let cfSubcommandScript =
        "if \(cloudflareToolchainTest); then exec node_modules/.bin/cf \"$@\" </dev/null; fi; exit \(notCloudflareToolchainExitCode)"

    /// Filters `environment` down to the keys `scope` allows across the host→guest boundary.
    public static func guestEnvironment(from environment: [String: String], scope: EnvScope) -> [String: String] {
        let allowlist: Set<String> = {
            switch scope {
            case .tokenOnly: return ["CLOUDFLARE_API_TOKEN"]
            case .tokenAndAccount: return ["CLOUDFLARE_API_TOKEN", "CLOUDFLARE_ACCOUNT_ID"]
            }
        }()
        return environment.filter { allowlist.contains($0.key) }
    }

    /// Runs `argv` in `siteID`'s container via `control.exec`, streaming stdout/stderr into
    /// `logCenter` under `source` line-by-line as it arrives, draining fully on every exit path
    /// (success or thrown error) before returning/rethrowing — the same drain discipline
    /// `ContainerDeployExecutor.run` already documents (never leak a buffered line, never leave
    /// the drain task still running when this function returns).
    public static func exec(
        control: any LocalContainerControl,
        siteID: String,
        argv: [String],
        environment: [String: String],
        workingDirectory: String = "/workspace/site",
        logCenter: LogCenter,
        source: String
    ) async throws -> ContainerExecResult {
        let (lines, continuation) = AsyncStream<(String, LogCenter.Stream)>.makeStream(bufferingPolicy: .unbounded)
        let drain = Task.detached(priority: .utility) {
            for await (line, stream) in lines {
                await logCenter.append(source: source, stream: stream, text: line)
            }
        }
        do {
            let result = try await control.exec(
                siteID: siteID,
                argv: argv,
                environment: environment,
                workingDirectory: workingDirectory,
                onOutput: { line, stream in continuation.yield((line, stream)) }
            )
            continuation.finish()
            _ = await drain.value
            return result
        } catch {
            continuation.finish()
            _ = await drain.value
            throw error
        }
    }
}
