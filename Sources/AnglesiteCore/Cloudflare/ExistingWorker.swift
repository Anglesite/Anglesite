import Foundation

/// A Worker that was in the owner's Cloudflare account before Anglesite published the site to it
/// (#2685): the site can come with one, with followers and stored data. The owner says whether it
/// is the site's own; ``WorkerTakeoverOffer/record(configDirectory:)`` then saves what it uses as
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
    public let problem: Problem?

    public init(
        name: String, hostnames: [String] = [], resources: WorkerComposition.ProvisionedResources = .init(),
        durableObjectClasses: [WorkerDurableObjectClass] = [], featureIDs: Set<String> = [],
        hasWebdavPasswords: Bool = false, problem: Problem? = nil
    ) {
        self.name = name
        self.hostnames = hostnames
        self.resources = resources
        self.durableObjectClasses = durableObjectClasses
        self.featureIDs = featureIDs
        self.hasWebdavPasswords = hasWebdavPasswords
        self.problem = problem
    }

    /// One binding from a Worker's settings, as Cloudflare's API reports it.
    struct Binding: Decodable, Sendable, Equatable {
        let type: String
        let name: String
        var id: String?
        var bucket_name: String?
        var namespace_id: String?
        var queue_name: String?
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
    /// a binding doesn't have its name.
    init(
        name: String, hostnames: [String], bindings: [Binding], durableObjectClasses: [WorkerDurableObjectClass],
        accountID: String
    ) {
        func binding(_ name: String, _ type: String) -> Binding? {
            bindings.first { $0.name == name && $0.type == type }
        }
        func queue(_ name: String, suffix: String) -> String? {
            binding(name, "queue")?.queue_name.flatMap { $0.hasSuffix(suffix) ? $0 : nil }
        }
        let databases = bindings.filter { $0.type == "d1" && Self.databaseFeatures[$0.name] != nil }
        let databaseIDs = Set(databases.compactMap(\.id))
        var features = Set(databases.compactMap { Self.databaseFeatures[$0.name] })
        let classes = Set(durableObjectClasses.map(\.name))
        if classes.contains("ActivityPubObject") { features.insert(WorkerComposition.activitypubWorkerID) }
        if classes.contains("SolidPodObject") { features.insert(WorkerComposition.solidPodWorkerID) }
        let inbox = binding("INBOX_KV", "kv_namespace")?.namespace_id

        let problem: Problem? = if databaseIDs.count > 1 {
            .severalDatabases
        } else if durableObjectClasses.contains(where: { !$0.usesSQLite || !CloudflareConfigScript.isClassName($0.name) }) {
            .objectsNotKept
        } else {
            nil
        }
        self.init(
            name: name, hostnames: hostnames.sorted(),
            resources: .init(
                d1DatabaseID: databaseIDs.count == 1 ? databaseIDs.first : nil,
                kvNamespaceID: binding("SOCIAL_KV", "kv_namespace")?.namespace_id,
                r2BucketName: binding("MEDIA", "r2_bucket")?.bucket_name,
                // The ends that `queue()` in the template's worker.ts looks for.
                queueName: queue("WEBMENTION_QUEUE", suffix: "-webmention"),
                websubQueueName: queue("WEBSUB_QUEUE", suffix: "-websub"),
                microsubQueueName: queue("MICROSUB_QUEUE", suffix: "-microsub"),
                podBlobsR2BucketName: binding("BLOBS", "r2_bucket")?.bucket_name,
                inboxKVNamespaceID: inbox, inboxAccountID: inbox == nil ? nil : accountID),
            durableObjectClasses: durableObjectClasses, featureIDs: features,
            hasWebdavPasswords: binding("WEBDAV_PEPPER", "secret_text") != nil, problem: problem)
    }

    /// The same Worker with the name of its database.
    func namingDatabase(_ databaseName: String) -> ExistingWorker {
        var resources = resources
        resources.d1DatabaseName = databaseName
        return ExistingWorker(
            name: name, hostnames: hostnames, resources: resources, durableObjectClasses: durableObjectClasses,
            featureIDs: featureIDs, hasWebdavPasswords: hasWebdavPasswords, problem: problem)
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
    /// The Worker's Fediverse account, looked for at the address where the site will have its own.
    public enum FediverseAccount: Sendable, Equatable {
        /// The Worker has none.
        case none
        case found(slug: String, username: String)
        /// The Worker has one, and nothing answers at `address`. Published there, the site would
        /// have a new account with no followers. `nil` when the site's own address isn't known.
        case notFound(address: String?)
    }

    public let worker: ExistingWorker
    public let fediverseAccount: FediverseAccount
    /// The names of the features the Worker has and the site has off, sorted. They stop, and keep
    /// their data.
    public let stoppingFeatures: [String]
    /// Whether the passwords for opening the site's files over WebDAV stop working.
    public let replacesWebdavPasswords: Bool

    public init(
        worker: ExistingWorker, fediverseAccount: FediverseAccount = .none, stoppingFeatures: [String] = [],
        replacesWebdavPasswords: Bool = false
    ) {
        self.worker = worker
        self.fediverseAccount = fediverseAccount
        self.stoppingFeatures = stoppingFeatures
        self.replacesWebdavPasswords = replacesWebdavPasswords
    }

    /// The offer for `worker`, or `nil` when nothing suggests that it is the site's own: a new site
    /// whose name is taken gets another name without a question (#2291).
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
        let config = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory)) ?? ""
        let address = SiteAddress.homePage(in: config).flatMap(URL.init(string:))
        guard address != nil || !worker.featureIDs.isEmpty else { return nil }

        var account = FediverseAccount.none
        if worker.featureIDs.contains(WorkerComposition.activitypubWorkerID) {
            let slug = ActivityPubActor.slug(siteDirectory: siteDirectory)
            let actor = address.map { ActivityPubActor.actorURL(siteURL: $0, slug: slug) }
            account = .notFound(address: actor?.absoluteString)
            if let actor, let username = try? await ActorProfileFetcher(transport: actorTransport)
                .profile(for: actor).preferredUsername, !username.isEmpty {
                account = .found(slug: slug, username: username)
            }
        }
        return WorkerTakeoverOffer(
            worker: worker, fediverseAccount: account,
            stoppingFeatures: worker.featureIDs.subtracting(activeIDs)
                .map { id in catalog.first { $0.id == id }?.displayName ?? id }.sorted(),
            replacesWebdavPasswords: worker.hasWebdavPasswords && activeIDs.contains(WorkerComposition.webdavWorkerID))
    }

    /// Records the Worker as the site's own, after the owner's yes. The account's address and handle
    /// go in as those of the last publish, so that a later change to either is stopped or asked
    /// about, as on any published site.
    public func record(configDirectory: URL) async throws {
        try await SiteConfigStore(configDirectory: configDirectory).update { settings in
            settings.provisionedWorkerResources = worker.resources
            settings.workerProvisioned = true
            if case .found(let slug, let username) = fediverseAccount {
                settings.lastDeployedAPActorSlug = slug
                settings.lastDeployedAPUsername = username
            }
        }
    }
}
