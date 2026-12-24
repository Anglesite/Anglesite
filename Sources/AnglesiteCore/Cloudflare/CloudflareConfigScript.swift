import Foundation

/// The bindings, queue consumers and Durable Object classes a composed Worker needs, kept as data
/// so they can be written as `cloudflare.config.ts` as well as `wrangler.toml` (#2081,
/// `docs/specs/2026-12-16-emdash-cloudflare-config-decision.md`).
public struct WorkerBindingSet: Sendable, Equatable {
    /// One entry of the Worker's `env`.
    public enum Binding: Sendable, Equatable {
        /// A D1 database. `id` is `nil` until provisioning creates it.
        case d1(databaseName: String, id: String?)
        /// A KV namespace. `id` is `nil` until provisioning creates it.
        case kv(id: String?)
        case r2(bucketName: String)
        /// A queue producer.
        case queue(queueName: String)
        /// A Durable Object class that this Worker exports.
        case durableObject(className: String)
        case sendEmail(destinationAddress: String)
        case text(String)
        case workerLoader
        /// The site's published files, for a Worker that runs before them.
        case assets
    }

    public struct NamedBinding: Sendable, Equatable {
        public let name: String
        public let binding: Binding

        public init(name: String, binding: Binding) {
            self.name = name
            self.binding = binding
        }
    }

    /// A queue this Worker consumes.
    public struct QueueConsumer: Sendable, Equatable {
        public let queueName: String
        public let maxBatchSize: Int
        public let maxBatchTimeout: Int
        public let maxRetries: Int

        public init(queueName: String, maxBatchSize: Int, maxBatchTimeout: Int, maxRetries: Int) {
            self.queueName = queueName
            self.maxBatchSize = maxBatchSize
            self.maxBatchTimeout = maxBatchTimeout
            self.maxRetries = maxRetries
        }
    }

    /// The Worker's `env`, in the order the bindings were added.
    public var env: [NamedBinding]
    public var queueConsumers: [QueueConsumer]
    /// Durable Object classes the Worker exports. All of them use SQLite storage.
    public var durableObjectClasses: [String]
    /// D1 migration directories by binding name. `cloudflare.config.ts` has no place for them;
    /// the `cf d1 migrations` call takes the directory instead.
    public var d1MigrationsDirectories: [String: String]

    public init(
        env: [NamedBinding] = [], queueConsumers: [QueueConsumer] = [],
        durableObjectClasses: [String] = [], d1MigrationsDirectories: [String: String] = [:]
    ) {
        self.env = env
        self.queueConsumers = queueConsumers
        self.durableObjectClasses = durableObjectClasses
        self.d1MigrationsDirectories = d1MigrationsDirectories
    }

    public mutating func add(_ name: String, _ binding: Binding) {
        env.append(NamedBinding(name: name, binding: binding))
    }

    /// `other`'s entries after this set's own.
    public func merged(with other: WorkerBindingSet) -> WorkerBindingSet {
        WorkerBindingSet(
            env: env + other.env,
            queueConsumers: queueConsumers + other.queueConsumers,
            durableObjectClasses: durableObjectClasses + other.durableObjectClasses,
            d1MigrationsDirectories: d1MigrationsDirectories.merging(other.d1MigrationsDirectories) { own, _ in own })
    }
}

/// Writes a Worker's `cloudflare.config.ts` (#2081).
///
/// The file holds data only: one import from `cf/config` and one `defineConfig` call whose values
/// are all literals. Every string goes through `literal(_:)`, so no value can end its string
/// early, and binding and class names must be plain identifiers.
public enum CloudflareConfigScript {
    /// The file name `cf` and `@astrojs/cloudflare` 15 read from the project root.
    public static let filename = "cloudflare.config.ts"

    /// What Cloudflare records about the Worker's requests.
    public struct Observability: Sendable, Equatable {
        /// Whether every request is recorded, written out as a sampling rate of 1. When `false`
        /// the file leaves the rate out, and Cloudflare's default applies.
        public var recordsEveryRequest: Bool
        /// Whether Workers Issues is on (#2095). A deploy whose file leaves it out turns it off.
        public var issuesEnabled: Bool

        public init(recordsEveryRequest: Bool = false, issuesEnabled: Bool = false) {
            self.recordsEveryRequest = recordsEveryRequest
            self.issuesEnabled = issuesEnabled
        }
    }

    /// The Worker to write.
    public struct Worker: Sendable, Equatable {
        public var name: String
        public var compatibilityDate: String
        public var compatibilityFlags: [String]
        /// The Worker's code, relative to the file. `nil` for a site that has only files.
        public var entrypoint: String?
        /// The paths that reach the Worker's code before a published file of the same name.
        public var workerFirstRoutes: [String]
        /// `nil` when Cloudflare records nothing, which is so for a site that has only files.
        public var observability: Observability?
        /// Whether Workers Caching is on. `nil` leaves the setting out of the file.
        public var cacheEnabled: Bool?
        public var cronSchedules: [String]
        public var bindings: WorkerBindingSet

        public init(
            name: String, compatibilityDate: String, compatibilityFlags: [String], entrypoint: String?,
            workerFirstRoutes: [String] = [], observability: Observability?, cacheEnabled: Bool?,
            cronSchedules: [String], bindings: WorkerBindingSet
        ) {
            self.name = name
            self.compatibilityDate = compatibilityDate
            self.compatibilityFlags = compatibilityFlags
            self.entrypoint = entrypoint
            self.workerFirstRoutes = workerFirstRoutes
            self.observability = observability
            self.cacheEnabled = cacheEnabled
            self.cronSchedules = cronSchedules
            self.bindings = bindings
        }
    }

    public enum RenderError: Error, Equatable, CustomStringConvertible {
        /// A D1 or KV binding has no resource ID yet. `cf` would create a new resource for it on
        /// deploy, so the file is not written until provisioning has set every ID.
        case missingResourceID(binding: String)
        case duplicateName(String)
        case invalidName(String)

        public var description: String {
            switch self {
            case .missingResourceID(let binding):
                return "the Worker's \(binding) binding has no resource ID yet"
            case .duplicateName(let name):
                return "the Worker's configuration names \(name) twice"
            case .invalidName(let name):
                return "unexpected name in the Worker's configuration: \(name)"
            }
        }
    }

    /// The whole file, ending in a newline. `header` lines are written as `//` comments first.
    public static func render(_ worker: Worker, header: [String] = []) throws -> String {
        var seen: Set<String> = []
        for entry in worker.bindings.env {
            guard isBindingName(entry.name) else { throw RenderError.invalidName(entry.name) }
            guard seen.insert(entry.name).inserted else { throw RenderError.duplicateName(entry.name) }
        }
        var classes: Set<String> = []
        for className in worker.bindings.durableObjectClasses {
            guard isClassName(className) else { throw RenderError.invalidName(className) }
            guard classes.insert(className).inserted else { throw RenderError.duplicateName(className) }
        }

        var triggerLines: [String] = worker.cronSchedules.map {
            "triggers.scheduled({ schedule: \(literal($0)) }),"
        }
        triggerLines += worker.bindings.queueConsumers.map { consumer in
            "triggers.queue({ name: \(literal(consumer.queueName)), maxBatchSize: \(consumer.maxBatchSize), "
                + "maxBatchTimeout: \(consumer.maxBatchTimeout), maxRetries: \(consumer.maxRetries) }),"
        }

        var envLines: [String] = []
        for entry in worker.bindings.env {
            let value = try expression(for: entry, workerName: worker.name)
            envLines.append("\(entry.name): \(value),")
        }

        let exportLines = worker.bindings.durableObjectClasses.map {
            "\($0): exports.durableObject({ storage: \"sqlite\" }),"
        }

        var imports = ["defineConfig"]
        if !envLines.isEmpty { imports.append("bindings") }
        if !exportLines.isEmpty { imports.append("exports") }
        if !triggerLines.isEmpty { imports.append("triggers") }

        var lines = header.map { $0.isEmpty ? "//" : "// \($0)" }
        lines.append("import { \(imports.sorted().joined(separator: ", ")) } from \"cf/config\";")
        lines.append("")
        lines.append("export default defineConfig({")
        lines.append("  worker: {")
        lines.append("    name: \(literal(worker.name)),")
        lines.append("    compatibilityDate: \(literal(worker.compatibilityDate)),")
        lines.append("    compatibilityFlags: [\(worker.compatibilityFlags.map(literal).joined(separator: ", "))],")
        if let entrypoint = worker.entrypoint {
            lines.append("    entrypoint: \(literal(entrypoint)),")
        }
        if !worker.workerFirstRoutes.isEmpty {
            lines.append("    assets: { runWorkerFirst: [\(worker.workerFirstRoutes.map(literal).joined(separator: ", "))] },")
        }
        if let observability = worker.observability {
            var settings = ["enabled: true"]
            if observability.recordsEveryRequest { settings.append("headSamplingRate: 1") }
            if observability.issuesEnabled { settings.append("issues: { enabled: true }") }
            lines.append("    observability: { \(settings.joined(separator: ", ")) },")
        }
        if let cacheEnabled = worker.cacheEnabled {
            lines.append("    cache: { enabled: \(cacheEnabled) },")
        }
        appendBlock(&lines, key: "triggers", open: "[", close: "]", entries: triggerLines)
        appendBlock(&lines, key: "env", open: "{", close: "}", entries: envLines)
        appendBlock(&lines, key: "exports", open: "{", close: "}", entries: exportLines)
        lines.append("  },")
        lines.append("});")
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private static func appendBlock(
        _ lines: inout [String], key: String, open: String, close: String, entries: [String]
    ) {
        guard !entries.isEmpty else { return }
        lines.append("    \(key): \(open)")
        lines.append(contentsOf: entries.map { "      \($0)" })
        lines.append("    \(close),")
    }

    private static func expression(for entry: WorkerBindingSet.NamedBinding, workerName: String) throws -> String {
        switch entry.binding {
        case .d1(let databaseName, let id):
            guard let id, !id.isEmpty else { throw RenderError.missingResourceID(binding: entry.name) }
            return "bindings.d1({ name: \(literal(databaseName)), id: \(literal(id)) })"
        case .kv(let id):
            guard let id, !id.isEmpty else { throw RenderError.missingResourceID(binding: entry.name) }
            return "bindings.kv({ id: \(literal(id)) })"
        case .r2(let bucketName):
            return "bindings.r2({ name: \(literal(bucketName)) })"
        case .queue(let queueName):
            return "bindings.queue({ name: \(literal(queueName)) })"
        case .durableObject(let className):
            guard isClassName(className) else { throw RenderError.invalidName(className) }
            return "bindings.durableObject({ worker: \(literal(workerName)), exportName: \(literal(className)) })"
        case .sendEmail(let destinationAddress):
            return "bindings.sendEmail({ destinationAddress: \(literal(destinationAddress)) })"
        case .text(let value):
            return "bindings.text(\(literal(value)))"
        case .workerLoader:
            return "bindings.workerLoader()"
        case .assets:
            return "bindings.assets()"
        }
    }

    /// `value` as a double-quoted TypeScript string literal. Quotes, backslashes, control
    /// characters and the two line separators are escaped, so the literal always ends where the
    /// writer ends it.
    static func literal(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F || scalar.value == 0x2028 || scalar.value == 0x2029 {
                    out += String(format: "\\u%04X", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    /// Upper-case letters, digits and underscores, not starting with a digit: every binding name
    /// Anglesite writes, and a valid unquoted object key.
    static func isBindingName(_ value: String) -> Bool {
        guard let first = value.unicodeScalars.first, !(("0"..."9").contains(first)) else { return false }
        return value.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "_" }
    }

    /// An ASCII letter, then ASCII letters and digits: a Durable Object class name, usable as an
    /// unquoted object key.
    static func isClassName(_ value: String) -> Bool {
        guard let first = value.unicodeScalars.first,
              ("A"..."Z").contains(first) || ("a"..."z").contains(first) else { return false }
        return value.unicodeScalars.allSatisfy {
            ("A"..."Z").contains($0) || ("a"..."z").contains($0) || ("0"..."9").contains($0)
        }
    }
}
