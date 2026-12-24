import Foundation

/// A Durable Object class for which Cloudflare holds a Worker's objects (#2081).
///
/// A Worker that declares its classes in `exports` must keep declaring each one Cloudflare holds
/// objects for, also when nothing binds it any more: Cloudflare
/// [refuses](https://developers.cloudflare.com/durable-objects/reference/durable-objects-migrations/#error-reference)
/// a version that leaves one out. Only a `deleted` entry ends that, and it erases the objects, so
/// the app never writes one.
public struct WorkerDurableObjectClass: Sendable, Equatable {
    /// The class's name in the Worker's code.
    public let name: String
    /// Whether its objects use SQLite storage. The other kind is Cloudflare's older one.
    public let usesSQLite: Bool

    public init(name: String, usesSQLite: Bool = true) {
        self.name = name
        self.usesSQLite = usesSQLite
    }

    /// The `exports` of an upload that keeps `classes`, or `nil` for none.
    static func uploadExports(_ classes: [WorkerDurableObjectClass]) -> JSONValue? {
        guard !classes.isEmpty else { return nil }
        return .object(Dictionary(classes.map {
            ($0.name, .object([
                "type": .string("durable-object"), "storage": .string($0.usesSQLite ? "sqlite" : "legacy-kv"),
            ]))
        }, uniquingKeysWith: { first, _ in first }))
    }
}

extension HTTPCloudflareClient {
    /// The Durable Object classes Cloudflare holds objects for in the Worker `scriptName`, sorted by
    /// name. None for a Worker that has none, or that doesn't exist.
    public func durableObjectClasses(
        accountID: String, scriptName: String, apiToken: String
    ) async throws -> [WorkerDurableObjectClass] {
        struct Preview: Decodable, Sendable {
            init(from decoder: any Decoder) {}
        }
        struct Namespace: Decodable, Sendable {
            let script: String?
            let `class`: String?
            let use_sqlite: Bool?
            /// Set for a preview's own objects, and for a Worker in a dispatch namespace.
            let preview: Preview?
            let dispatch_namespace: String?
        }
        return try await core.paginated(
            "/accounts/\(accountID)/workers/durable_objects/namespaces?per_page=1000", apiToken: apiToken, as: Namespace.self)
            .filter { $0.script == scriptName && $0.preview == nil && $0.dispatch_namespace == nil }
            .compactMap { namespace in
                namespace.class.map { WorkerDurableObjectClass(name: $0, usesSQLite: namespace.use_sqlite ?? true) }
            }
            .sorted { $0.name < $1.name }
    }
}
