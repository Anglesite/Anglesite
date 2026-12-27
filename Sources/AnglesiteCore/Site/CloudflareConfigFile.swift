import Foundation

/// The generated Cloudflare Worker configuration, `Config/cloudflare.config.ts` (#1960 decision D6,
/// #2081): what the site's last publish sent, or tried to.
///
/// Every reader and writer of the file goes through here. `SiteScaffolder` writes a new site's;
/// `SocialWorkerProvisionTarget` (a static site) and `EmDashDeployTarget` write it from nothing on
/// every publish; `ContainerDeployExecutor` stages it into the guest, for an EmDash site into its
/// root before the build (``CloudflareInvocation/buildConfigStagingArgv(siteDirectory:configDirectory:)``)
/// and for a static site into ``staticSiteDirectory`` before the deploy
/// (`CloudflareInvocation.staticSiteStagingArgv(configDirectory:)`).
///
/// It carries infrastructure identifiers (D1, KV, R2 and queue names and IDs) that Anglesite creates
/// on the owner's behalf: app-owned state, not site content, so it is never part of the `Source/`
/// repository.
public enum CloudflareConfigFile {
    /// `cloudflare.config.ts`.
    public static let filename = CloudflareConfigScript.filename

    /// The directory, in the site's own, that a static site's file is staged into. Not the site's
    /// root: there `cf` finds Astro and runs its build, which writes no Worker. It is inside
    /// `.cloudflare/`, which sites don't commit.
    public static let staticSiteDirectory = ".cloudflare/worker"

    /// The template's Worker, seen from ``staticSiteDirectory``.
    static let staticSiteEntrypoint = "../../\(StaticSiteWorker.entryPath)"

    /// The Worker's code for a site whose file declares a Durable Object class that the template
    /// doesn't have (#2685): ``keptClassesModule(for:)``, staged beside the file.
    static let keptClassesFilename = "kept-classes.ts"
    static let keptClassesEntrypoint = "./\(keptClassesFilename)"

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

    /// The name of the site's Worker: the one that the file configures or, for a site that no
    /// publish wrote a file for yet, because an Anglesite that used Wrangler published it last, the
    /// one in the `.site-config` that the publish read.
    static func workerName(configDirectory: URL, siteDirectory: URL) -> String? {
        if let name = workerName(configDirectory: configDirectory) { return name }
        let config = try? String(contentsOf: siteDirectory.appendingPathComponent(".site-config"), encoding: .utf8)
        guard read(configDirectory: configDirectory) == nil, let config,
              let name = SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: config), !name.isEmpty
        else { return nil }
        return name
    }

    /// The name of the Worker that the file configures, or `nil` when there is no file.
    static func workerName(configDirectory: URL) -> String? {
        let prefix = "    name: \""
        guard let line = read(configDirectory: configDirectory)?.split(whereSeparator: \.isNewline)
            .first(where: { $0.hasPrefix(prefix) }), line.hasSuffix("\",") else { return nil }
        let name = line.dropFirst(prefix.count).dropLast(2)
        return name.isEmpty ? nil : String(name)
    }

    /// Whether the file turns on Workers Issues for the Worker.
    static func issuesEnabled(configDirectory: URL) -> Bool {
        read(configDirectory: configDirectory)?.contains("issues: { enabled: true }") == true
    }

    /// Whether the site has server code online, going by the configuration of its last publish. If
    /// that was with an Anglesite that used Wrangler, there is no file, so the site's settings say it:
    /// the features it published, and what Cloudflare made for them.
    public static func runsWorker(configDirectory: URL) async -> Bool {
        if let script = read(configDirectory: configDirectory) { return runsWorker(script) }
        guard let settings = try? await SiteConfigStore(configDirectory: configDirectory).load() else { return false }
        return settings.lastDeployedWorkerIDs?.isEmpty == false
            || (settings.provisionedWorkerResources ?? .init()) != .init()
            || settings.emdashResources?.isComplete == true
    }

    /// Whether the file names the Worker's code. A static site gets a Worker only with a feature
    /// that needs one; before that, only its files are published.
    static func runsWorker(_ script: String) -> Bool {
        script.split(whereSeparator: \.isNewline).contains { $0.hasPrefix("    entrypoint: ") }
    }

    /// Whether the file declares a Durable Object class, so that Cloudflare expects the same of every
    /// later version of the Worker.
    static func declaresDurableObjects(_ script: String) -> Bool {
        script.contains(durableObjectExport)
    }

    /// What follows a Durable Object class's name in the file.
    private static let durableObjectExport = ": exports.durableObject("

    /// The module that ``keptClassesEntrypoint`` names, or `nil` when `script` doesn't use it: the
    /// template's Worker, and an empty class for each one that `script` declares and the template
    /// doesn't have. Cloudflare refuses a declared class that the code lacks, and keeps the objects
    /// of a class for as long as it is declared. Nothing binds an empty class, so its objects only stay.
    static func keptClassesModule(for script: String) -> String? {
        let lines = script.split(whereSeparator: \.isNewline)
        guard lines.contains(where: { $0 == "    entrypoint: \"\(keptClassesEntrypoint)\"," }) else { return nil }
        let classes = lines.compactMap { line in
            line.range(of: durableObjectExport).map { line[..<$0.lowerBound].trimmingCharacters(in: .whitespaces) }
        }.filter { !WorkerComposition.durableObjectClasses.contains($0) }
        return """
            // Written by Anglesite: the site's Worker, and the classes of a Worker it replaced, whose data stays.
            import { DurableObject } from "cloudflare:workers";

            export * from "\(staticSiteEntrypoint)";
            export { default } from "\(staticSiteEntrypoint)";
            \(classes.map { "export class \($0) extends DurableObject {}" }.joined(separator: "\n"))

            """
    }

    /// Writes a static site's `worker`.
    static func writeStaticSite(_ worker: CloudflareConfigScript.Worker, configDirectory: URL) throws {
        try write(configDirectory: configDirectory) {
            try CloudflareConfigScript.render(worker, header: [
                "Written by Anglesite for this site (#2081). App-owned: it lives in the site's Config/,",
                "never in its repository, and is rewritten on every publish.",
            ])
        }
    }

    /// Writes what `render` returns. On a failure, such as a D1 binding whose database wasn't
    /// created, the earlier file is removed: a copy that no longer matches the Worker must not reach
    /// a build or a deploy, whose staging then stops with a reason instead.
    static func write(configDirectory: URL, render: () throws -> String) throws {
        do {
            try write(render(), configDirectory: configDirectory)
        } catch {
            try? FileManager.default.removeItem(at: url(configDirectory: configDirectory))
            throw error
        }
    }
}
