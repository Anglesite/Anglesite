import Foundation

/// The guest scripts that run Cloudflare's `cf`, the files each needs beside it, which secrets a
/// call may see in-guest, and the exec-and-drain-to-`LogCenter` loop that every call shares (#1821,
/// #2081).
public enum CloudflareInvocation {
    /// The exit status the staging script uses when the site needs `cloudflare.config.ts` and
    /// the host has none to stage.
    public static let cloudflareConfigMissingExitCode: Int32 = 3

    /// The guest command that writes `Config/cloudflare.config.ts` to the working directory of an
    /// EmDash site, whose build reads it there (#2081). The file imports `cf/config`, which the
    /// app's EmDash template installs. With no file for the site
    /// (`CloudflareConfigFile.readForSiteRoot(siteDirectory:configDirectory:)`), the script exits
    /// with ``cloudflareConfigMissingExitCode`` and says so on stderr, because that build would
    /// publish a Worker with no bindings. `nil` for a static site, whose build needs none.
    ///
    /// The file's text travels base64-encoded as the positional `$1`, never spliced into the script.
    public static func buildConfigStagingArgv(siteDirectory: URL, configDirectory: URL) -> [String]? {
        guard SiteEditingSurfaces.forSourceDirectory(siteDirectory).serverRenderedDeploy else { return nil }
        let encoded = CloudflareConfigFile.readForSiteRoot(siteDirectory: siteDirectory, configDirectory: configDirectory)
            .map { Data($0.utf8).base64EncodedString() } ?? ""
        let file = CloudflareConfigFile.filename
        let script = """
            if [ -z "$1" ]; then echo "Anglesite has no \(file) for this site, and its build needs one. Publish again; the deploy log above says why it couldn't be written." >&2; exit \(cloudflareConfigMissingExitCode); fi; \
            printf '%s' "$1" | base64 -d > \(file)
            """
        return ["sh", "-c", script, "sh", encoded]
    }

    /// The exit status of a script here when `cf` isn't installed.
    public static let cfMissingExitCode: Int32 = 2

    /// Why a script here stopped when `cf` isn't installed: what it means for the site, not an
    /// npm task. The site's preview installs its packages (hydrate) when it starts.
    public static let cfMissingReason =
        "This site's build publishes with Cloudflare's cf tool, and that tool isn't installed in the site's preview yet. Anglesite installs the site's packages when the preview starts, so restarting the preview and publishing again should fix this."

    /// The environment key that carries the secrets a publish sends with the new Worker
    /// version, as one JSON object of name to value (#2081 slice 4). Only the `.deploy` step's
    /// guest sees it, and ``deployScript`` passes it to `cf` on stdin, so a secret is
    /// never on a command line or in a file.
    public static let deploySecretsEnvironmentKey = "ANGLESITE_DEPLOY_SECRETS_JSON"

    /// Lets `cf deploy` replace a live version that `cf` didn't make. Going back to an earlier
    /// version (`PublishGoBack`) uploads through Cloudflare's API, and `cf` would refuse every
    /// publish after it.
    static let replaceLiveVersionFlag = "--force"

    /// A shell guard that stops with ``cfMissingReason`` when the site has no `cf` of its own. Never
    /// `npx cf`, which could fetch one that the site didn't install.
    static let requireCf =
        "if [ ! -x node_modules/.bin/cf ]; then echo \"\(cfMissingReason)\"; exit \(cfMissingExitCode); fi"

    /// The guest shell script the `.deploy` step runs on an EmDash site (#2081): `cf deploy
    /// --prebuilt`, for the Build Output v1 that the site's build left. The step's own arguments
    /// (`--message`) follow the script as `"$@"`.
    ///
    /// - `--no-provision`: the app provisions the Worker's resources itself and records their
    ///   ids, so `cf` must never create one it doesn't know about.
    /// - No `--force`: in a non-interactive run `cf` stops on remote changes it didn't make, and
    ///   that stop is the owner's to look at. The exception is `replaceLiveVersionFlag`, which the
    ///   step passes when the change is the app's own.
    /// - `2>&1`: `cf` writes its whole deploy report to stderr; the step reads stdout for the
    ///   deployed URL and version ID. For the same reason the missing-`cf` reason goes to stdout:
    ///   the step's result carries stdout only.
    /// - `--secrets-file /dev/stdin` (#2081 slice 4): only when the target sends secrets in
    ///   ``deploySecretsEnvironmentKey``. `cf` reads the file as JSON first, and keeps every
    ///   secret the file doesn't name. Without secrets, its input is empty. Its own subshell
    ///   unsets the variable before `exec`, so neither `cf` nor anything it starts has the
    ///   secrets in its environment.
    public static let deployScript = """
        \(requireCf); \
        if [ -n "$\(deploySecretsEnvironmentKey)" ]; then set -- "$@" --secrets-file /dev/stdin; fi; \
        printf '%s' "$\(deploySecretsEnvironmentKey)" | (unset \(deploySecretsEnvironmentKey); exec node_modules/.bin/cf deploy --prebuilt --no-provision "$@" 2>&1)
        """

    // MARK: Static sites (#2081)

    /// What `cf` needs beside a static site's `cloudflare.config.ts` to bundle its Worker with
    /// Vite, by file name, in ``CloudflareConfigFile/staticSiteDirectory``. `cf` picks the bundler
    /// from this `package.json` and doesn't look for one above it. The published files are the ones
    /// that the site's own build wrote and the pre-deploy check scanned: Vite copies its public
    /// directory unchanged.
    ///
    /// `cacheDir`, because `node_modules` is a link to the site's: in the default one, `cf dev`
    /// deletes the bundled dependencies that the site's running `astro dev` serves.
    ///
    /// - Parameter siteRoot: The site's directory, as seen from the one the files are staged into.
    static func staticWorkerProject(siteRoot: String) -> KeyValuePairs<String, String> {
        [
            "package.json": """
                { "private": true, "type": "module", "devDependencies": { "@cloudflare/vite-plugin": "*", "vite": "*" } }

                """,
            "vite.config.ts": """
                import { cloudflare } from "@cloudflare/vite-plugin";
                import { defineConfig } from "vite";

                export default defineConfig({ cacheDir: ".vite", publicDir: "\(siteRoot)/dist", plugins: [cloudflare()] });

                """,
        ]
    }

    /// The guest command that makes a static site's ``CloudflareConfigFile/staticSiteDirectory``
    /// from `Config/cloudflare.config.ts`, for ``staticSiteDeployScript``: the file alone for a site
    /// that has only files, and ``staticWorkerProject`` and the site's packages with it for one with
    /// a Worker. `nil` when the host has no file. Each file's text is base64 in a positional
    /// parameter, never spliced into the script.
    static func staticSiteStagingArgv(configDirectory: URL) -> [String]? {
        guard let config = CloudflareConfigFile.read(configDirectory: configDirectory) else { return nil }
        let directory = CloudflareConfigFile.staticSiteDirectory
        return stagingArgv(
            config, after: "rm -rf \(directory) && mkdir -p \(directory) && cd \(directory)",
            workerSiteRoot: CloudflareConfigFile.runsWorker(config) ? "../.." : nil)
    }

    /// Writes `config`, and ``staticWorkerProject(siteRoot:)`` and the site's packages for a site
    /// with a Worker, into the directory that `prepare` makes and enters.
    private static func stagingArgv(_ config: String, after prepare: String, workerSiteRoot: String?) -> [String] {
        var files = [(name: CloudflareConfigFile.filename, text: config)]
        var script = prepare
        if let workerSiteRoot {
            files += staticWorkerProject(siteRoot: workerSiteRoot).map { ($0.key, $0.value) }
            if let module = CloudflareConfigFile.keptClassesModule(for: config) {
                files.append((name: CloudflareConfigFile.keptClassesFilename, text: module))
            }
            script += " && ln -sfn \(workerSiteRoot)/node_modules node_modules"
        }
        for (index, file) in files.enumerated() {
            script += " && printf '%s' \"$\(index + 1)\" | base64 -d > \(file.name)"
        }
        return ["sh", "-c", script, "sh"] + files.map { Data($0.text.utf8).base64EncodedString() }
    }

    /// Why a static site's publish stopped with no `Config/cloudflare.config.ts` to stage.
    static let staticSiteConfigMissingReason =
        "Anglesite has no Cloudflare settings for this site yet. Publish the site again; the deploy log above says why they couldn't be written."

    /// The exit status of ``staticSiteDeployScript`` on a site with Astro's Cloudflare adapter.
    static let staticSiteAdapterExitCode: Int32 = 5

    /// Why ``staticSiteDeployScript`` stopped there. The adapter puts the site's pages in another
    /// directory, with server code that Anglesite doesn't publish, so `dist/` isn't the site.
    static let staticSiteAdapterReason =
        "This site uses Astro's Cloudflare adapter, and Anglesite can't publish a site that does. To publish it, take @astrojs/cloudflare out of the site's Astro settings and packages."

    /// The exit status of ``staticSiteDeployScript`` for ``staticSiteBundlerLeftOutReason``.
    static let staticSiteBundlerLeftOutExitCode: Int32 = 6

    /// Why ``staticSiteDeployScript`` stopped when the site's own `package.json` doesn't have the
    /// Vite plugin, which ``DependencyOfferCheck`` holds back beside an old Vite (#2776). Then
    /// restarting the preview, as ``cfMissingReason`` says, changes nothing.
    static let staticSiteBundlerLeftOutReason =
        "This site doesn't have @cloudflare/vite-plugin, which Anglesite publishes its server code with. Anglesite leaves it out when it doesn't work with the site's version of another package, such as vite. The site can be published once that package has a version that works with it."

    /// The exit status of ``staticSiteDeployScript`` for ``staticSiteWorkerMissingReason``.
    static let staticSiteWorkerMissingExitCode: Int32 = 7

    /// Why ``staticSiteDeployScript`` stopped on a site that uses a feature with server code and has
    /// none of it (#2773). A site that comes from elsewhere gets that code only when its owner says so
    /// (``StaticSiteWorker/addition(sourceDirectory:templateDirectory:)``).
    static let staticSiteWorkerMissingReason =
        "This site uses a feature that needs Anglesite's server code, and the site doesn't have it yet. Open the site's settings, choose Workers, and click Add Server Code. Then publish again."

    /// The reason a publish script of this type printed before it stopped with `exitCode`, or `nil`
    /// when the deploy tool itself failed.
    static func stopReason(exitCode: Int32, output: String) -> String? {
        let reason: String
        switch exitCode {
        case cfMissingExitCode: reason = cfMissingReason
        case staticSiteAdapterExitCode: reason = staticSiteAdapterReason
        case staticSiteBundlerLeftOutExitCode: reason = staticSiteBundlerLeftOutReason
        case staticSiteWorkerMissingExitCode: reason = staticSiteWorkerMissingReason
        default: return nil
        }
        return output.contains(reason) ? reason : nil
    }

    /// The guest shell script the `.deploy` step runs on a static site (#2081), in the directory
    /// that `staticSiteStagingArgv(configDirectory:)` made. A site with a Worker is bundled with
    /// `cf build`, then deployed as built; a site with only files is deployed from `dist/`.
    /// Its flags, `2>&1` and the secrets are as ``deployScript`` says, but it always replaces what is
    /// live, with a warning in the log, as `wrangler deploy` always did on these sites. `cf build`
    /// runs the site's own code through Vite and needs no account, so it sees neither secrets nor token.
    static let staticSiteDeployScript = """
        if [ -d node_modules/@astrojs/cloudflare ]; then echo "\(staticSiteAdapterReason)"; exit \(staticSiteAdapterExitCode); fi; \
        \(requireCf); \
        cf="$PWD/node_modules/.bin/cf"; cd \(CloudflareConfigFile.staticSiteDirectory) || exit 1; \
        if [ -f package.json ]; then \
        if [ ! -f ../../\(StaticSiteWorker.entryPath) ]; then echo "\(staticSiteWorkerMissingReason)"; exit \(staticSiteWorkerMissingExitCode); fi; \
        if [ ! -f node_modules/@cloudflare/vite-plugin/package.json ]; then \
        if [ -f ../../package.json ] && ! grep -q '"@cloudflare/vite-plugin"' ../../package.json; then echo "\(staticSiteBundlerLeftOutReason)"; exit \(staticSiteBundlerLeftOutExitCode); fi; \
        echo "\(cfMissingReason)"; exit \(cfMissingExitCode); fi; \
        (unset \(deploySecretsEnvironmentKey) CLOUDFLARE_API_TOKEN CLOUDFLARE_ACCOUNT_ID; exec "$cf" build </dev/null 2>&1) || exit $?; \
        set -- --prebuilt "$@"; \
        else set -- ../../dist "$@"; fi; \
        if [ -n "$\(deploySecretsEnvironmentKey)" ]; then set -- "$@" --secrets-file /dev/stdin; fi; \
        printf '%s' "$\(deploySecretsEnvironmentKey)" | (unset \(deploySecretsEnvironmentKey); exec "$cf" deploy --no-provision \(replaceLiveVersionFlag) "$@" 2>&1)
        """

    /// The guest shell script a `.cfSubcommand` step runs: the site's own `cf` with the step's
    /// arguments as `"$@"`. Its input is empty, so `cf` never waits on a prompt.
    public static let cfSubcommandScript = "\(requireCf); exec node_modules/.bin/cf \"$@\" </dev/null"

    // MARK: Share a Draft (#2781)

    /// The directory, in the site's checkout, that ``draftUploadScript`` runs `cf` in. It is not
    /// ``CloudflareConfigFile/staticSiteDirectory``: the configuration there has the live site's
    /// bindings, and a draft must never have those.
    static let draftDirectory = ".cloudflare/draft"

    /// The guest shell script that uploads the built `dist/` as a Worker Preview. `$1` is the
    /// draft's own `cloudflare.config.ts`, base64-encoded, and `$2` is the preview's name.
    ///
    /// - `cf previews deploy`, never `cf deploy`: it makes no version of the Worker, so the live
    ///   site can't change.
    /// - The directory argument makes `cf` upload files alone. It refuses a configuration that has code.
    /// - No `2>&1`: `cf` prints the preview as JSON on stdout, and everything else on stderr.
    static let draftUploadScript = """
        if [ -d node_modules/@astrojs/cloudflare ]; then echo "\(staticSiteAdapterReason)"; exit \(staticSiteAdapterExitCode); fi; \
        \(requireCf); \
        cf="$PWD/node_modules/.bin/cf"; \
        rm -rf \(draftDirectory) && mkdir -p \(draftDirectory) && cd \(draftDirectory) || exit 1; \
        printf '%s' "$1" | base64 -d > \(CloudflareConfigFile.filename) || exit 1; \
        exec "$cf" previews deploy ../../dist --preview-name "$2" </dev/null
        """

    /// The guest command that runs ``draftUploadScript``.
    static func draftUploadArgv(config: String, previewName: String) -> [String] {
        ["sh", "-c", draftUploadScript, "sh", Data(config.utf8).base64EncodedString(), previewName]
    }

    // MARK: Local preview of a static site's Worker (#2081)

    /// The Worker that the local preview of a static site runs: the one a publish sends, with the
    /// site's active `workers` and nothing of its Cloudflare account. The preview keeps its data in
    /// files of its own, so its D1 and KV IDs only have to be the same from one start to the next.
    static func localWorkerConfig(siteName: String, workers: [WorkerDescriptor], siteRoot: String) throws -> String {
        let composed = try WorkerComposition.compose(
            siteName: siteName, workers: workers, resources: .init(d1DatabaseID: "local", kvNamespaceID: "local"))
        guard var worker = composed.staticSiteWorker, worker.entrypoint != nil else {
            throw LocalWorkerError.noWorker
        }
        worker.entrypoint = "\(siteRoot)/\(StaticSiteWorker.entryPath)"
        return try CloudflareConfigScript.render(worker)
    }

    /// Why ``localWorkerArgv(directory:port:)`` stopped when the site's packages aren't all there.
    static let localWorkerToolMissingReason =
        "This site's social features run locally with Cloudflare's cf tool, and that tool isn't fully installed in the site's preview yet. Anglesite installs the site's packages when the preview starts, so restarting the preview should fix this."

    public enum LocalWorkerError: Error, Equatable, CustomStringConvertible {
        /// None of the active features has code to run.
        case noWorker

        public var description: String { "the site has no Worker to preview" }
    }

    /// The guest command that makes `directory` for ``localWorkerArgv(directory:port:)``. It is
    /// outside `siteRoot`, so a preview changes no file of the site, and it is kept between starts,
    /// because `cf` keeps the preview's data in it.
    public static func localWorkerStagingArgv(
        siteName: String, workers: [WorkerDescriptor], siteRoot: String, directory: String
    ) throws -> [String] {
        stagingArgv(
            try localWorkerConfig(siteName: siteName, workers: workers, siteRoot: siteRoot),
            after: "mkdir -p \(directory) && cd \(directory)", workerSiteRoot: siteRoot)
    }

    /// The guest command that runs the Worker at `port`, until it is stopped. `exec`, so that a stop
    /// reaches `cf`, which stops the processes it started. `cf dev` hands its arguments to Vite:
    /// `--strictPort` because the app forwards this port and no other, and `--host` because Vite's
    /// own `localhost` can be IPv6 only.
    public static func localWorkerArgv(directory: String, port: UInt32) -> [String] {
        ["sh", "-lc", """
            cd \(directory) || exit 1; \
            if [ ! -x node_modules/.bin/cf ] || [ ! -f node_modules/@cloudflare/vite-plugin/package.json ]; then \
            echo "\(localWorkerToolMissingReason)"; exit \(cfMissingExitCode); fi; \
            exec node_modules/.bin/cf dev --port \(port) --strictPort --host 127.0.0.1 </dev/null
            """]
    }

    // MARK: Guest calls

    /// What a failed `cf` command printed, as text to read and to show. With no terminal, `cf`
    /// ends a failed command with one line of JSON; Cloudflare's own errors in it become
    /// `[code] message`, as `cf` prints them in a terminal. Any other output comes back unchanged.
    static func cfFailureText(_ output: String) -> String {
        struct Line: Decodable {
            struct Failure: Decodable {
                struct APIError: Decodable { var code: Int?; var message: String? }
                var message: String
                var errors: [APIError]?
            }
            var error: Failure
        }
        guard let line = output.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix(#"{"error":{"#) }),
              let failure = try? JSONDecoder().decode(Line.self, from: Data(line.utf8)).error
        else { return output }
        let errors = (failure.errors ?? []).compactMap { error in
            error.message.map { message in error.code.map { "[\($0)] \(message)" } ?? message }
        }
        return errors.isEmpty ? failure.message : errors.joined(separator: "\n")
    }

    /// The keys of `environment` that a `cf` call may see in-guest: the token, and the account that
    /// the deploy target resolved, because `cf` stops in a non-interactive run when the token
    /// reaches more than one account and none is named (#1853).
    public static func guestEnvironment(from environment: [String: String]) -> [String: String] {
        environment.filter { ["CLOUDFLARE_API_TOKEN", "CLOUDFLARE_ACCOUNT_ID"].contains($0.key) }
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
