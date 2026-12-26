import Foundation

/// Publishes the kept posts at the host of the owner's old server, after the site itself (#2693).
///
/// The host gets a Worker of its own that has only files. The site's Worker can't be there too: it
/// is a Fediverse server, and other servers don't accept a new one at an old one's address.
///
/// A failure here never fails the site's publish. The reason is in the log and in the host's entry,
/// and the next publish tries again.
public struct OldAddressPublisher: Sendable {
    /// What Cloudflare has at a host.
    struct Host: Sendable, Equatable {
        /// Whether a domain of the account holds the host.
        var hasDomain: Bool
        /// The Worker that the host shows.
        var worker: String?
        /// The DNS records that a Worker would replace.
        var records: [String]
    }

    let lookUp: @Sendable (_ host: String, _ apiToken: String) async throws -> Host
    var now: @Sendable () -> Date = { Date() }

    /// Asks the live Cloudflare API.
    public static let live = OldAddressPublisher { host, apiToken in
        let client = HTTPCloudflareClient()
        guard let zoneID = try await client.resolveZoneID(containing: host, apiToken: apiToken) else {
            return Host(hasDomain: false, worker: nil, records: [])
        }
        let records = try await client.listDNSRecords(zoneID: zoneID, apiToken: apiToken)
            .filter { $0.name.lowercased() == host && ["A", "AAAA", "CNAME"].contains($0.type) }
        return Host(
            hasDomain: true, worker: try await client.workerAttached(to: host, apiToken: apiToken),
            records: records.map { "\($0.type) \($0.content)" })
    }

    /// Publishes each host that the owner chose. The site must be live already.
    func publish(
        context: DeployTargetContext, environment: [String: String],
        workerNames: @Sendable (_ apiToken: String) async throws -> [String]
    ) async {
        let store = OldAddressStore(configDirectory: context.configDirectory)
        let addresses = store.load()
        guard !addresses.isEmpty else { return }
        let source = "deploy:\(context.siteID)"
        let accounts = OldPostsStore(sourceDirectory: context.siteDirectory).accounts()
        for address in addresses {
            let account = accounts.first { $0.host == address.host }
            // Nothing to show, and nothing to take away.
            guard account != nil || address.isOnline else { continue }
            var address = address
            do {
                address.problem = nil
                try await publish(
                    &address, account: account, store: store, context: context, environment: environment,
                    workerNames: workerNames, source: source)
            } catch is Cancelled {
                continue
            } catch is TakenBack {
                try? store.remove(address.host)
                await LogCenter.shared.append(
                    source: source, stream: .stdout,
                    text: "\(address.host) doesn't show the old posts anymore, because it was changed in Cloudflare. Anglesite leaves it as it is.")
                continue
            } catch {
                address.problem = error as? OldAddress.Problem ?? .notPublished
                await LogCenter.shared.append(
                    source: source, stream: .stderr, text: "couldn't publish the old posts at \(address.host): \(error)")
            }
            do {
                try store.update(address)
            } catch {
                await LogCenter.shared.append(
                    source: source, stream: .stderr, text: "couldn't record the publish of the old posts at \(address.host): \(error)")
            }
        }
    }

    /// The owner took the host back in Cloudflare, for example to start the old server again.
    private struct TakenBack: Error {}
    /// The owner took the choice back while the site was published.
    private struct Cancelled: Error {}
    private struct Failure: Error, CustomStringConvertible { let description: String }

    private func publish(
        _ address: inout OldAddress, account: OldPostsRecord?, store: OldAddressStore, context: DeployTargetContext,
        environment: [String: String], workerNames: @Sendable (_ apiToken: String) async throws -> [String], source: String
    ) async throws {
        let config = try WebsiteAnalyticsAsset.loadConfig(siteDirectory: context.siteDirectory)
        guard let siteHost = SiteAddress.homePage(in: config).flatMap(URL.init(string:))?.host,
              let home = URL(string: "https://\(siteHost)/"),
              let project = SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: config), !project.isEmpty
        else { throw Failure(description: "the site has no address or project name yet") }
        guard siteHost != address.host else { throw OldAddress.Problem.isSiteAddress }
        if !address.isOnline, Self.moveNeedsOldServer(at: address.host, configDirectory: context.configDirectory, now: now()) {
            throw OldAddress.Problem.moveNeedsOldServer
        }

        let host = try await lookUp(address.host, context.credential)
        guard host.hasDomain else { throw OldAddress.Problem.notOnCloudflare }
        if address.isOnline, host.worker != address.worker { throw TakenBack() }
        let worker = try await workerName(for: address, project: project, host: host) { try await workerNames(context.credential) }
        // `cf` gives the host to this Worker whatever it shows now, so this must come first.
        // Another kind of project, Pages, has only a record that names it.
        guard host.worker == nil || host.worker == worker, !host.records.contains(where: { $0.hasSuffix(".pages.dev") })
        else { throw OldAddress.Problem.usedByAnotherProject }
        address.worker = worker
        if host.worker == nil {
            address.replacedRecords = host.records
        } else {
            // Also after a publish that attached the host and then failed. The records are its own now.
            address.isOnline = true
        }
        // Saved before the command, because it can replace the records and then fail, and the app can
        // quit. The next publish must know its own Worker, and the owner the records.
        guard try store.update(address) else { throw Cancelled() }
        if host.worker == nil, !host.records.isEmpty {
            await LogCenter.shared.append(
                source: source, stream: .stdout,
                text: "\(address.host) shows the old posts from now on. This replaces its DNS records: \(host.records.joined(separator: ", "))")
        }

        let files = try OldAddressFiles.texts(
            host: address.host, account: account, home: home,
            newAccount: await Self.newAccount(home: home, context: context))
        let argv = Self.argv(
            host: address.host, worker: worker, home: home, hasPosts: account != nil, files: files, published: address.fingerprint)
        guard let result = await context.executor.publishOldPosts(argv: argv, environment: environment, source: source) else {
            throw Failure(description: "this publish can't run it")
        }
        guard result.exitCode == 0, let fingerprint = Self.fingerprint(in: result.output) else {
            if !address.isOnline { address.isOnline = (try? await lookUp(address.host, context.credential).worker) == worker }
            throw Failure(description: result.exitCode.map { "exit \($0)" } ?? result.output)
        }
        address.fingerprint = fingerprint
        address.isOnline = true
    }

    /// Whether a move that the owner began still needs the server at `host`.
    static func moveNeedsOldServer(at host: String, configDirectory: URL, now: Date) -> Bool {
        guard let move = try? MastodonMoveRecord.store(in: configDirectory).load(),
              URL(string: move.oldActor)?.host?.lowercased() == host else { return false }
        if case .notNeeded = move.oldServer(at: now, calendar: .current) { return false }
        return true
    }

    /// The Worker's name: the one it has, or `<site>-old-posts`, or the next free one.
    private func workerName(
        for address: OldAddress, project: String, host: Host, taken: () async throws -> [String]
    ) async throws -> String {
        if let worker = address.worker { return worker }
        let name = "\(project)-old-posts"
        // A site that was cloned or imported again has no entry, and its Worker still has the host.
        if host.worker == name { return name }
        let taken = Set(try await taken())
        guard taken.contains(name) else { return name }
        guard let free = WorkerSiteName.firstFreeName(after: name, taken: taken) else {
            throw Failure(description: "every name like \(name) is taken")
        }
        return free
    }

    /// The site's Fediverse account, when the site has one.
    private static func newAccount(home: URL, context: DeployTargetContext) async -> (handle: String, actor: URL)? {
        guard let settings = try? await SiteConfigStore(configDirectory: context.configDirectory).load(),
              DeployCoordinator.resolveActiveWorkerIDs(settings: settings, sourceDirectory: context.siteDirectory)
                  .ids?.contains(WorkerComposition.activitypubWorkerID) == true,
              let host = home.host,
              let name = DeployCoordinator.resolveEffectiveActivityPubUsername(siteDirectory: context.siteDirectory)
        else { return nil }
        return ("\(name)@\(host)", ActivityPubActor.actorURL(siteURL: home, siteDirectory: context.siteDirectory))
    }

    // MARK: In the guest

    private static let marker = "anglesite-old-posts:"

    /// The guest command, in the checkout that the site was published from. It copies the pages from
    /// the site's history, adds `files`, and sends them, unless `published` says that they are there
    /// already. Every value is a positional parameter, never spliced into the script.
    static func argv(
        host: String, worker: String, home: URL, hasPosts: Bool, files: [String: String], published: String?
    ) -> [String] {
        // `host` and `worker` have only letters, digits, dots and hyphens.
        let config = """
            import { defineConfig } from "cf/config";

            export default defineConfig({
              worker: {
                name: "\(worker)",
                compatibilityDate: "\(WorkerComposition.compatibilityDate)",
                compatibilityFlags: [],
                domains: ["\(host)"],
                assets: { notFoundHandling: "404-page" },
              },
            });

            """
        let directory = ".cloudflare/old-posts"
        let script = """
            \(CloudflareInvocation.prepareTool)
            pages=none; if [ -n "$1" ]; then pages=$(git rev-parse --verify "HEAD:$1") || exit 1; fi; \
            print=$( (printf '%s\\n' "$pages" "$3"; shift 3; printf '%s\\n' "$@") | sha256sum | cut -d ' ' -f 1); \
            if [ "$print" != "$2" ]; then \
            rm -rf \(directory) && mkdir -p \(directory)/files/.well-known || exit 1; \
            if [ -n "$1" ]; then cp -R "$1/." \(directory)/files/ && rm -f \(directory)/files/account.json \
            && find \(directory)/files -name '*.html' -exec sed -i "s|<a href=\\"/\\">Home</a>|<a href=\\"$3\\">Home</a>|" {} + || exit 1; fi; \
            cd \(directory) || exit 1; shift 3; \
            while [ $# -gt 1 ]; do printf '%s' "$2" | base64 -d > "$1" || exit 1; shift 2; done; \
            \(CloudflareInvocation.linkTool) && export CF_DELEGATION=1 || exit 1; \
            "$cf" deploy files --no-provision \(CloudflareInvocation.replaceLiveVersionFlag) </dev/null 2>&1 || exit $?; \
            fi; echo "\(marker)$print"
            """
        let staged = [(CloudflareConfigFile.filename, config)] + files.sorted { $0.key < $1.key }.map { ("files/\($0.key)", $0.value) }
        return ["sh", "-c", script, "sh", hasPosts ? "public/\(OldPostsStore.directory)/\(host)" : "", published ?? "", home.absoluteString]
            + staged.flatMap { [$0.0, Data($0.1.utf8).base64EncodedString()] }
    }

    static func fingerprint(in output: String) -> String? {
        output.split(whereSeparator: \.isNewline).last { $0.hasPrefix(marker) }.map { String($0.dropFirst(marker.count)) }
    }
}
