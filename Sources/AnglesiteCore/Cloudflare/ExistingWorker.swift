import Foundation
// URLRequest lives in FoundationNetworking on non-Darwin platforms; a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A Worker that was in the owner's Cloudflare account before Anglesite published the site to it
/// (#2685): the site can come with one, with followers and stored data. The owner says whether it
/// is the site's own; ``WorkerTakeoverOffer/record(siteDirectory:configDirectory:)`` then saves what it uses as
/// the site's resources, so that the next publish goes to it instead of to a new, empty one.
///
/// A publish never deletes a database, a namespace, a bucket or a queue. The objects of a Durable
/// Object class are the exception, and `WorkerComposition.compose` keeps every class declared.
public struct ExistingWorker: Sendable, Equatable {
    /// Why Anglesite can't publish to the Worker without a risk to its data.
    public enum Problem: Sendable, Equatable {
        /// Its features use more than one database, and the site's Worker has one for them all.
        case severalDatabases
        /// It keeps objects that Anglesite can't declare: in Cloudflare's older kind of storage, or
        /// of a class whose name can't be written in the configuration.
        case objectsNotKept
    }

    public let name: String
    /// The host names on which it answers, sorted. Empty when it has only its workers.dev address.
    public let hostnames: [String]
    /// What the features of the site's Worker can use of it. A queue is in it only when the Worker's
    /// `queue()` handler would know it by its name; for the others, a publish makes a new one.
    public let resources: WorkerComposition.ProvisionedResources
    /// The classes Cloudflare holds its objects for.
    public let durableObjectClasses: [WorkerDurableObjectClass]
    /// The catalog IDs of the features it has storage for.
    public let featureIDs: Set<String>
    /// Whether it has the secret that the passwords for WebDAV were made with. A publish with
    /// WebDAV on replaces it.
    public let hasWebdavPasswords: Bool
    /// The last part of its Fediverse account's address, when it has the setting for that (#2684).
    public let actorSlug: String?
    public let problem: Problem?

    public init(
        name: String, hostnames: [String] = [], resources: WorkerComposition.ProvisionedResources = .init(),
        durableObjectClasses: [WorkerDurableObjectClass] = [], featureIDs: Set<String> = [],
        hasWebdavPasswords: Bool = false, actorSlug: String? = nil, problem: Problem? = nil
    ) {
        self.name = name
        self.hostnames = hostnames
        self.resources = resources
        self.durableObjectClasses = durableObjectClasses
        self.featureIDs = featureIDs
        self.hasWebdavPasswords = hasWebdavPasswords
        self.actorSlug = actorSlug
        self.problem = problem
    }

    /// One binding from a Worker's settings, as Cloudflare's API reports it.
    struct Binding: Decodable, Sendable, Equatable {
        let type: String
        let name: String
        var id: String?
        /// The same as `id`. Cloudflare sends both.
        var database_id: String?
        var bucket_name: String?
        var namespace_id: String?
        var queue_name: String?
        var text: String?
    }

    /// The database of each feature, by the name its package reads it under. `DB` isn't one: every
    /// kind of Worker can have a binding of that name, an EmDash site's among them.
    private static let databaseFeatures = [
        "AUTH_DB": WorkerComposition.indieauthWorkerID,
        "MICROPUB_DB": WorkerComposition.micropubWorkerID,
        "WEBMENTION_INBOX": WorkerComposition.webmentionWorkerID,
        "WEBSUB_DB": WorkerComposition.websubWorkerID,
        "MICROSUB_DB": WorkerComposition.microsubWorkerID,
    ]

    /// Reads `bindings` as the site's Worker would have them. The database comes with its ID only:
    /// a binding doesn't have its name. Throws for a binding that doesn't say what it binds, because
    /// the site would then get an empty one in its place.
    init(
        name: String, hostnames: [String], bindings: [Binding], durableObjectClasses: [WorkerDurableObjectClass],
        accountID: String
    ) throws {
        func binding(_ name: String, _ type: String) -> Binding? {
            bindings.first { $0.name == name && $0.type == type }
        }
        func bound(_ name: String, _ type: String, to resource: (Binding) -> String?) throws -> String? {
            guard let found = binding(name, type) else { return nil }
            guard let value = resource(found), !value.isEmpty else { throw CloudflareError.malformedResponse }
            return value
        }
        func queue(_ name: String, suffix: String) throws -> String? {
            try bound(name, "queue", to: \.queue_name).flatMap { $0.hasSuffix(suffix) ? $0 : nil }
        }
        var databaseIDs: Set<String> = []
        var features: Set<String> = []
        for (name, feature) in Self.databaseFeatures {
            guard let id = try bound(name, "d1", to: { $0.id ?? $0.database_id }) else { continue }
            databaseIDs.insert(id)
            features.insert(feature)
        }
        let classes = Set(durableObjectClasses.map(\.name))
        if classes.contains("ActivityPubObject") { features.insert(WorkerComposition.activitypubWorkerID) }
        if classes.contains("SolidPodObject") { features.insert(WorkerComposition.solidPodWorkerID) }
        let inbox = try bound("INBOX_KV", "kv_namespace", to: \.namespace_id)

        let problem: Problem? = if databaseIDs.count > 1 {
            .severalDatabases
        } else if durableObjectClasses.contains(where: { !$0.usesSQLite || !CloudflareConfigScript.isClassName($0.name) }) {
            .objectsNotKept
        } else {
            nil
        }
        try self.init(
            name: name, hostnames: hostnames.map { $0.lowercased() }.sorted(),
            resources: .init(
                d1DatabaseID: databaseIDs.count == 1 ? databaseIDs.first : nil,
                kvNamespaceID: bound("SOCIAL_KV", "kv_namespace", to: \.namespace_id),
                r2BucketName: bound("MEDIA", "r2_bucket", to: \.bucket_name),
                // The ends that `queue()` in the template's worker.ts looks for.
                queueName: queue("WEBMENTION_QUEUE", suffix: "-webmention"),
                websubQueueName: queue("WEBSUB_QUEUE", suffix: "-websub"),
                microsubQueueName: queue("MICROSUB_QUEUE", suffix: "-microsub"),
                podBlobsR2BucketName: bound("BLOBS", "r2_bucket", to: \.bucket_name),
                inboxKVNamespaceID: inbox, inboxAccountID: inbox == nil ? nil : accountID),
            durableObjectClasses: durableObjectClasses, featureIDs: features,
            hasWebdavPasswords: binding("WEBDAV_PEPPER", "secret_text") != nil,
            actorSlug: binding(ActivityPubActor.slugKey, "plain_text")?.text, problem: problem)
    }

    /// The same Worker with the name of its database.
    func namingDatabase(_ databaseName: String) -> ExistingWorker {
        var resources = resources
        resources.d1DatabaseName = databaseName
        return ExistingWorker(
            name: name, hostnames: hostnames, resources: resources, durableObjectClasses: durableObjectClasses,
            featureIDs: featureIDs, hasWebdavPasswords: hasWebdavPasswords, actorSlug: actorSlug, problem: problem)
    }
}

extension HTTPCloudflareClient {
    /// Reads the Worker `name` (#2685). Throws when any part of it can't be read: a class or a
    /// database that is missing from the answer would be missing from the next publish too.
    public func existingWorker(name: String, apiToken: String) async throws -> ExistingWorker {
        struct Settings: Decodable, Sendable { let bindings: [ExistingWorker.Binding]? }
        struct Domain: Decodable, Sendable { let hostname: String; let service: String }
        struct Database: Decodable, Sendable { let name: String }
        let accountID = try await core.resolveAccountID(apiToken: apiToken)
        let script = Self.pathComponent(name)
        async let settings = core.get(
            "/accounts/\(accountID)/workers/scripts/\(script)/settings", apiToken: apiToken, as: Settings.self)
        async let classes = durableObjectClasses(accountID: accountID, scriptName: name, apiToken: apiToken)
        async let domains = core.get(
            "/accounts/\(accountID)/workers/domains?service=\(script)", apiToken: apiToken, as: [Domain].self)
        let worker = try await ExistingWorker(
            name: name, hostnames: domains.filter { $0.service == name }.map(\.hostname),
            bindings: settings.bindings ?? [], durableObjectClasses: classes, accountID: accountID)
        guard let databaseID = worker.resources.d1DatabaseID else { return worker }
        let database = try await core.get(
            "/accounts/\(accountID)/d1/database/\(Self.pathComponent(databaseID))", apiToken: apiToken, as: Database.self)
        return worker.namingDatabase(database.name)
    }
}

/// The question whether an ``ExistingWorker`` is this site, and what a yes means for the owner (#2685).
public struct WorkerTakeoverOffer: Sendable, Equatable {
    /// The Fediverse account that answers at an address on the site.
    public struct FediverseActor: Sendable, Equatable {
        /// The last part of its address.
        public let slug: String
        public let username: String
        /// Whether other servers deliver to the site's `/inbox` (#2684).
        public let hasSharedInbox: Bool

        public init(slug: String, username: String, hasSharedInbox: Bool = false) {
            self.slug = slug
            self.username = username
            self.hasSharedInbox = hasSharedInbox
        }
    }

    /// The Worker's Fediverse account.
    public enum FediverseAccount: Sendable, Equatable {
        /// The Worker has none.
        case none
        case found(FediverseActor)
        /// The Worker has one, and it isn't at `address`. Published there, the site would have a new
        /// account with no followers. `nil` when the site's own address isn't known.
        case notFound(address: String?)
    }

    public let worker: ExistingWorker
    public internal(set) var fediverseAccount: FediverseAccount
    /// Whether this publish has the site's Fediverse account on. If not, the Worker's stops
    /// answering, and keeps its followers.
    public let isFediverseOn: Bool
    /// The names of the features the Worker has and the site has off, sorted. They stop, and keep
    /// their data.
    public let stoppingFeatures: [String]
    /// Whether the passwords for opening the site's files over WebDAV stop working.
    public let replacesWebdavPasswords: Bool
    /// The site's own domain, when the Worker already answers there and `.site-config` doesn't say so.
    let domainToRecord: String?
    /// The address the site has with that domain recorded.
    let siteAddress: URL?

    public init(
        worker: ExistingWorker, fediverseAccount: FediverseAccount = .none, isFediverseOn: Bool = false,
        stoppingFeatures: [String] = [], replacesWebdavPasswords: Bool = false
    ) {
        self.init(
            worker: worker, fediverseAccount: fediverseAccount, isFediverseOn: isFediverseOn,
            stoppingFeatures: stoppingFeatures, replacesWebdavPasswords: replacesWebdavPasswords,
            domainToRecord: nil, siteAddress: nil)
    }

    init(
        worker: ExistingWorker, fediverseAccount: FediverseAccount, isFediverseOn: Bool, stoppingFeatures: [String],
        replacesWebdavPasswords: Bool, domainToRecord: String?, siteAddress: URL?
    ) {
        self.worker = worker
        self.fediverseAccount = fediverseAccount
        self.isFediverseOn = isFediverseOn
        self.stoppingFeatures = stoppingFeatures
        self.replacesWebdavPasswords = replacesWebdavPasswords
        self.domainToRecord = domainToRecord
        self.siteAddress = siteAddress
    }

    /// The offer for `worker`, or `nil` when nothing suggests that it is the site's own: a new site
    /// whose name is taken gets another name without a question (#2291). The app gives each site that
    /// it makes a Worker name, so a site with none comes from elsewhere and can have a Worker (#2771).
    ///
    /// - Parameters:
    ///   - worker: The Worker that has the site's name.
    ///   - siteDirectory: The site's `Source/`. Its `.site-config` says where the site was published.
    ///   - catalog: Every worker the site can turn on, for their names.
    ///   - activeIDs: The ones that this publish has on.
    ///   - actorTransport: Reads the Worker's Fediverse account.
    public static func offer(
        for worker: ExistingWorker, siteDirectory: URL, catalog: [WorkerDescriptor], activeIDs: Set<String>,
        actorTransport: @escaping ActorProfileFetcher.Transport = ActorProfileFetcher.defaultTransport
    ) async -> WorkerTakeoverOffer? {
        var config = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory)) ?? ""
        guard SiteAddress.homePage(in: config) != nil || !worker.featureIDs.isEmpty
                || SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: config) == nil
        else { return nil }

        var domainToRecord: String?
        if SiteAddress.confirmedDomain(in: config) == nil, let domain = ownDomain(of: worker, config: config) {
            domainToRecord = domain
            config = recording(domain: domain, in: config)
        }
        var offer = WorkerTakeoverOffer(
            worker: worker, fediverseAccount: .none,
            isFediverseOn: activeIDs.contains(WorkerComposition.activitypubWorkerID),
            stoppingFeatures: worker.featureIDs.subtracting(activeIDs)
                .map { id in catalog.first { $0.id == id }?.displayName ?? id }.sorted(),
            replacesWebdavPasswords: worker.hasWebdavPasswords && activeIDs.contains(WorkerComposition.webdavWorkerID),
            domainToRecord: domainToRecord, siteAddress: SiteAddress.homePage(in: config).flatMap(URL.init(string:)))
        guard worker.featureIDs.contains(WorkerComposition.activitypubWorkerID) else { return offer }

        let slug = ActivityPubActor.slug(siteDirectory: siteDirectory)
        offer.fediverseAccount = .notFound(
            address: offer.siteAddress.map { ActivityPubActor.actorURL(siteURL: $0, slug: slug).absoluteString })
        for candidate in [slug, worker.actorSlug].compactMap({ $0 }) {
            if let actor = await offer.account(slug: candidate, transport: actorTransport) {
                offer.fediverseAccount = .found(actor)
                break
            }
        }
        return offer
    }

    /// The same offer with the account that the owner named, or `nil` when the site has none there.
    ///
    /// - Parameters:
    ///   - text: Its address or its handle: `https://example.com/users/me`, `@me@example.com` or `me`.
    ///   - transport: Reads the account.
    public func findingAccount(
        _ text: String, transport: @escaping ActorProfileFetcher.Transport = ActorProfileFetcher.defaultTransport
    ) async -> WorkerTakeoverOffer? {
        let last = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/").last ?? ""
        guard let slug = last.split(separator: "@").first.map(String.init),
              let actor = await account(slug: slug, transport: transport) else { return nil }
        var offer = self
        offer.fediverseAccount = .found(actor)
        return offer
    }

    /// The account at `/users/<slug>` on the site. Its own `id` must be that address: a Worker can
    /// answer on more than one host, and followers follow the `id`.
    private func account(slug: String, transport: ActorProfileFetcher.Transport) async -> FediverseActor? {
        struct Document: Decodable {
            struct Endpoints: Decodable { let sharedInbox: String? }
            let id: String
            let preferredUsername: String
            let endpoints: Endpoints?
        }
        guard let siteAddress, DeployCoordinator.isValidActivityPubUsername(slug) else { return nil }
        let address = ActivityPubActor.actorURL(siteURL: siteAddress, slug: slug)
        guard ActorProfileFetcher.isHTTPS(address) else { return nil }
        var request = URLRequest(url: address)
        request.setValue(ActivityPubFollowersClient.acceptHeader, forHTTPHeaderField: "Accept")
        request.timeoutInterval = ActorProfileFetcher.timeout
        guard let (data, response) = try? await transport(request), (200..<300).contains(response.statusCode),
              let document = try? JSONDecoder().decode(Document.self, from: data),
              document.id == address.absoluteString, !document.preferredUsername.isEmpty else { return nil }
        return FediverseActor(
            slug: slug, username: DisplayString.safe(document.preferredUsername),
            hasSharedInbox: document.endpoints?.sharedInbox == siteAddress.appendingPathComponent("inbox").absoluteString)
    }

    /// The domain of the site that `worker` answers on: the one that `.site-config` names, else the
    /// one its address is on, else the only one there is. A `www.` host counts as its domain.
    private static func ownDomain(of worker: ExistingWorker, config: String) -> String? {
        func domain(of host: String) -> String {
            let parent = String(host.dropFirst(4))
            return host.hasPrefix("www.") && worker.hostnames.contains(parent) ? parent : host
        }
        if let named = SiteConfigFile.value(forKey: "DOMAIN", in: config)?.lowercased(), !named.isEmpty {
            return worker.hostnames.contains(named) ? named : nil
        }
        if let host = SiteAddress.homePage(in: config).flatMap(URL.init(string:))?.host {
            return worker.hostnames.contains(host) ? domain(of: host) : nil
        }
        let domains = Set(worker.hostnames.map(domain(of:)))
        return domains.count == 1 ? domains.first : nil
    }

    private static func recording(domain: String, in config: String) -> String {
        SiteConfigFile.upsert([
            ("DOMAIN_CHOICE", NewSiteDomainChoice.transfer.rawValue), ("DOMAIN", domain), ("CF_DOMAIN_ATTACHED", domain),
        ], into: config)
    }

    /// Records the Worker as the site's own, after the owner's yes.
    ///
    /// The domain goes into `.site-config` as an attached one. Without that, the publish would record
    /// the workers.dev address as the site's (`CloudflareDeployTarget.persistSiteURL`), and the
    /// followers' account isn't there. The account's address and handle go in as those of the last
    /// publish, so that a later change to either is stopped or asked about, as on any published site.
    /// The Worker's name goes in when the site has none, so that a new display name can't change it.
    public func record(siteDirectory: URL, configDirectory: URL) async throws {
        let configURL = siteDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath)
        let existing = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        var config = existing
        if let domainToRecord { config = Self.recording(domain: domainToRecord, in: config) }
        if case .found(let actor) = fediverseAccount {
            if actor.slug != ActivityPubActor.slug(siteDirectory: siteDirectory) {
                config = SiteConfigFile.upsert([(ActivityPubActor.slugKey, actor.slug)], into: config)
            }
            if actor.hasSharedInbox {
                config = SiteConfigFile.upsert([(ActivityPubActor.sharedInboxKey, "true")], into: config)
            }
        }
        if config != existing { try config.write(to: configURL, atomically: true, encoding: .utf8) }
        try WorkerNameRename.recordIfMissing(worker.name, siteDirectory: siteDirectory)

        try await SiteConfigStore(configDirectory: configDirectory).update { settings in
            settings.provisionedWorkerResources = worker.resources
            settings.workerProvisioned = true
            if case .found(let actor) = fediverseAccount {
                settings.lastDeployedAPActorSlug = actor.slug
                settings.lastDeployedAPUsername = actor.username
            }
        }
    }
}
