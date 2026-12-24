/// The `cf` commands that find and make a Worker's resources, as deploy steps (#2081).
extension DeployStep {
    static func createDatabase(named name: String) -> DeployStep {
        .cfSubcommand(args: ["d1", "create", "--name", name])
    }

    static func listDatabases(named name: String) -> DeployStep {
        .cfSubcommand(args: ["d1", "list", "--name", name])
    }

    static func createBucket(named name: String) -> DeployStep {
        .cfSubcommand(args: ["r2", "buckets", "create", "--name", name])
    }

    static func getBucket(named name: String) -> DeployStep {
        .cfSubcommand(args: ["r2", "buckets", "get", name])
    }

    static func createNamespace(titled title: String) -> DeployStep {
        .cfSubcommand(args: ["kv", "namespaces", "create", "--title", title])
    }

    /// Namespaces `cf` asks for at a time; Cloudflare's own default is 20.
    static let namespacesPerPage = 100

    static func listNamespaces(page: Int) -> DeployStep {
        .cfSubcommand(args: ["kv", "namespaces", "list", "--per-page", "\(namespacesPerPage)", "--page", "\(page)"])
    }

    static func createQueue(named name: String) -> DeployStep {
        .cfSubcommand(args: ["queues", "create", "--queue-name", name])
    }

    static func listQueues(named name: String) -> DeployStep {
        .cfSubcommand(args: ["queues", "list", "--name", name])
    }

    static func listSecrets(worker: String) -> DeployStep {
        .cfSubcommand(args: ["workers", "secrets", "list", "--worker", worker])
    }
}
