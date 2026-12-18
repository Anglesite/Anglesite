import Foundation
import MCP
// URLSession/URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin
// platforms (swift-corelibs-foundation); this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Minimal JSON value used at the MCP boundary so request/response shapes stay `Sendable` and
/// `Equatable` without forcing every caller to define a `Codable` model.
public indirect enum JSONValue: Sendable, Equatable {
    /// JSON `null`.
    case null
    /// A JSON boolean.
    case bool(Bool)
    /// A JSON number that arrived as an integer — see ``from(_:)`` for how the int/double
    /// split is decided.
    case int(Int)
    /// A JSON number that arrived with a floating-point representation.
    case double(Double)
    /// A JSON string.
    case string(String)
    /// A JSON array.
    case array([JSONValue])
    /// A JSON object.
    case object([String: JSONValue])

    /// Convert to a `JSONSerialization`-friendly value tree.
    public var rawValue: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .int(let i): return i
        case .double(let d): return d
        case .string(let s): return s
        case .array(let a): return a.map(\.rawValue)
        case .object(let o): return o.mapValues(\.rawValue)
        }
    }

    /// Convert a `JSONSerialization` result tree into a `JSONValue`. Returns `nil` for shapes
    /// containing unsupported types (e.g. dictionary keys that aren't strings).
    public static func from(_ value: Any) -> JSONValue? {
        if value is NSNull { return .null }
        if let s = value as? String { return .string(s) }
        // NSNumber must be checked BEFORE Bool/Int/Double casts — `NSNumber(1) as? Bool`
        // succeeds, which would silently turn integer 1 into .bool(true).
        if let n = value as? NSNumber {
            #if canImport(Darwin)
            let isBool = CFGetTypeID(n) == CFBooleanGetTypeID()
            #else
            // CFGetTypeID/CFBooleanGetTypeID (CoreFoundation) don't exist off Darwin. Empirically,
            // swift-corelibs-foundation's JSONSerialization boxes JSON booleans with objCType "c"
            // and every JSON number (int or double) with "i"/"q"/"d"/"f" — never "c" — so the
            // objCType check just below already distinguishes them; this only names that branch.
            let isBool = String(cString: n.objCType) == "c"
            #endif
            if isBool { return .bool(n.boolValue) }
            // JSONSerialization uses NSNumber for both ints and doubles; pick based on the
            // CFNumber type so 1.0 stays a double and 1 stays an int.
            let typeChar = String(cString: n.objCType)
            if typeChar == "d" || typeChar == "f" {
                return .double(n.doubleValue)
            }
            return .int(n.intValue)
        }
        if let a = value as? [Any] {
            var out: [JSONValue] = []
            for v in a { guard let jv = JSONValue.from(v) else { return nil }; out.append(jv) }
            return .array(out)
        }
        if let o = value as? [String: Any] {
            var out: [String: JSONValue] = [:]
            for (k, v) in o { guard let jv = JSONValue.from(v) else { return nil }; out[k] = jv }
            return .object(out)
        }
        return nil
    }
}

/// Encodes each case as the JSON value it represents (a bare string/number/array/object), not a
/// tagged-case wrapper — needed so a `JSONValue` nested inside an `Encodable` type (e.g.
/// `EditReply.inverseComponent`) round-trips as ordinary JSON on the wire, matching how
/// ``rawValue``/``from(_:)`` already treat it.
extension JSONValue: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

/// The app's Model Context Protocol client (2026-07-28, stateless), built on the Swift MCP SDK's
/// `MCP.Client`.
///
/// The surface is intentionally narrow: `start(executable:…)` spawns a server over stdio (a
/// ``StdioTransport``) or `connect(httpEndpoint:)` reaches one over Streamable HTTP (an
/// ``HTTPTransport``, carried by `MCPTransportBridge`); `listTools()` and
/// `callTool(name:arguments:)` cover what the app needs. `start`/`connect` make one
/// `server/discover` call, so they still fail when the server isn't answering. A server that
/// answers it gets the stateless protocol: no `initialize` handshake and no session, and every
/// request carries the protocol version, client identity and client capabilities in its `_meta`
/// envelope. A server that answers it with a JSON-RPC error gets the `initialize` handshake
/// instead (the SDK's `ProtocolMode.automatic` fallback): the sidecar's stdio server answers
/// `server/discover` with -32601 and serves `initialize`, while its HTTP server serves
/// `server/discover`.
///
/// This type keeps what the SDK doesn't know about: the app's error cases, per-call deadlines,
/// the crash-restart contract (calls in flight when the stdio server crashes fail with
/// ``MCPError/reconnecting``), the `apply_edit` op gate, and the stale-sidecar diagnostic. Values
/// cross the boundary as ``JSONValue``; the SDK's `Value` stays inside.
public actor MCPClient {
    /// Failures the client layer itself produces (a server-reported JSON-RPC error surfaces as
    /// ``rpcError(code:message:)``, passed through rather than reinterpreted).
    public enum MCPError: Error, Sendable, Equatable {
        /// No usable transport — `start(...)`/`connect(...)` hasn't run, failed, or a
        /// post-crash respawn hasn't come back up yet. (The case name predates the stateless
        /// protocol; it means "not started", whether or not the server took an `initialize`.)
        case notInitialized
        /// `start(...)`/`connect(...)` was called while a transport is already up; call
        /// ``MCPClient/stop()`` first.
        case alreadyRunning
        /// The server replied with JSON the client can't interpret, or a `tools/call` was given
        /// arguments that aren't a JSON object; carries a description of what was wrong.
        case invalidResponse(String)
        /// The server answered with a JSON-RPC error object, forwarded verbatim.
        case rpcError(code: Int, message: String)
        /// The stdio server process exited before the client finished becoming ready.
        case exitedBeforeReady(ProcessSupervisor.ExitReason)
        /// No response arrived within the per-request deadline; the pending request is failed
        /// so a caller never hangs on a wedged server.
        case timeout
        /// In-flight request failed because the server process crashed and is being restarted;
        /// the fresh process serves statelessly once up. Retry the call.
        case reconnecting
        /// The HTTP transport's server answered a stateless request with a rejection that reads
        /// as a pre-2026-07-28 sessionful server (see
        /// ``HTTPTransport/HTTPError/staleSidecarProtocol(detail:)``) — most likely a container
        /// image vendored from a sidecar checkout older than v1.9.0 (#1277). `detail` carries the
        /// server's own error message for diagnostics; the client also logs it to `LogCenter`.
        case staleSidecarProtocol(detail: String)
        /// `callTool(name:arguments:)` refused to send an `apply_edit` call because `op` isn't in
        /// the set the connected sidecar's `tools/list` advertises for that tool (`apply_edit`'s
        /// JSON-Schema `inputSchema.properties.op.enum` — see `cachedApplyEditOps()`). The
        /// sibling failure mode to ``staleSidecarProtocol(detail:)``: same root cause (a vendored
        /// container image older than a paired app/sidecar PR), but a per-op *schema* mismatch
        /// rather than a transport-*protocol-version* one, so it surfaces on one specific edit
        /// instead of at connect time — see #1415, where a stale image predating sidecar PR #439
        /// made every `insert-image` call fail as an opaque zod "Invalid params" RPC error.
        case unsupportedOp(op: String)
    }

    /// One tool advertised by the server's `tools/list` response.
    public struct ToolDescriptor: Sendable, Equatable {
        /// The tool's wire name — the value passed to ``MCPClient/callTool(name:arguments:)``.
        public let name: String
        /// The server's human-readable description, when it provides one.
        public let description: String?
        /// The tool's declared JSON-Schema input, kept as raw ``JSONValue`` rather than a
        /// typed model — the app has no need to validate against it. `nil` when omitted.
        public let inputSchema: JSONValue?
    }

    /// The result of a `tools/call`. MCP separates transport success from tool-level failure:
    /// a failed tool still resolves normally here with ``isError`` true rather than throwing.
    public struct ToolCallResult: Sendable, Equatable {
        /// The content items, in server order. Non-text items keep their `type` with a nil
        /// `text` rather than being dropped.
        public let content: [Content]
        /// MCP's tool-level failure flag — the RPC itself succeeded even when this is true;
        /// consumers (e.g. `MCPApplyEditRouter`) branch on it to build a failure reply.
        public let isError: Bool

        /// Memberwise init — public so tests can fabricate results without a live server.
        public init(content: [Content], isError: Bool) {
            self.content = content
            self.isError = isError
        }

        /// One content item. Only `type` and `text` are decoded — the app consumes text
        /// content exclusively, so richer content kinds are preserved as type-only stubs.
        public struct Content: Sendable, Equatable {
            /// The MCP content type (e.g. `text`).
            public let type: String
            /// The text payload for `text` content; nil for other kinds.
            public let text: String?

            /// Memberwise init — public so tests can fabricate content items.
            public init(type: String, text: String?) {
                self.type = type
                self.text = text
            }
        }
    }

    // Stdio construction inputs retained so `start(...)` can build a StdioTransport.
    private let supervisor: ProcessSupervisor
    private let logCenter: LogCenter

    /// The SDK client for the current connection; nil before `start`/`connect` and after `stop`.
    private var client: MCP.Client?
    /// True once the server answered `server/discover`; false again while a respawned stdio
    /// server is being re-probed (calls then throw ``MCPError/notInitialized``).
    private var started: Bool = false
    /// Bumped by every respawn. A call whose request was in flight across a bump fails with
    /// ``MCPError/reconnecting``.
    private var respawnEpoch: Int = 0
    /// Bumped by every teardown. A call in flight across a bump fails with
    /// ``MCPError/notInitialized``.
    private var connectionEpoch: Int = 0
    /// Cancels the in-flight calls, keyed per call, so a respawn or `stop()` can end them.
    private var inFlight: [UUID: @Sendable () -> Void] = [:]

    /// Cache for `cachedApplyEditOps()` — the `apply_edit` tool's advertised `op` enum, fetched
    /// at most once per connection and cleared on `teardown()` so a reconnect (possibly to a
    /// different container image) re-fetches rather than trusting a stale set.
    private var applyEditOpsCache: Set<String>?

    /// The MCP protocol revision this client speaks, and the one source of it in the app: the SDK
    /// client offers it in `server/discover` and sends it in every stateless request's `_meta`
    /// envelope; over HTTP, ``HTTPTransport`` also sends it in the
    /// `MCP-Protocol-Version` header. `scripts/lib/mcp-protocol-version.sh` reads this line to
    /// stamp and check the vendored container image, so keep it a plain string literal.
    public static let protocolVersion = "2026-07-28"

    /// Whether the linked Swift MCP SDK offers ``protocolVersion`` first. `ProtocolMode.automatic`
    /// offers the SDK's newest stateless revision, so this must be it. A test asserts it, so an
    /// SDK update that adds or drops a revision fails there rather than at connect.
    static var sdkServesProtocolVersion: Bool { MCP.Version.stateless.first == protocolVersion }

    private var readyTimeout: TimeInterval = 10

    /// The deadline for one `tools/call`: `NetworkTimeouts.mcpToolCallRequest`. A test that
    /// cancels a call raises it, so a slow test runner can't turn the cancel into a timeout.
    private(set) var toolCallTimeout: TimeInterval = NetworkTimeouts.mcpToolCallRequest

    func setToolCallTimeout(_ timeout: TimeInterval) { toolCallTimeout = timeout }

    /// `supervisor`/`logCenter` are retained for the stdio path only — `start(...)` needs them
    /// to build a ``StdioTransport``. They're taken at construction even for an HTTP-only
    /// client because the transport choice isn't known until `start`/`connect` is called.
    public init(supervisor: ProcessSupervisor, logCenter: LogCenter = .shared) {
        self.supervisor = supervisor
        self.logCenter = logCenter
    }

    /// Whether a connection is currently held — set by a successful open, cleared by ``stop()``
    /// (a failed `start`/`connect` tears down before throwing, so this never reads true for a
    /// client whose startup failed).
    public var isRunning: Bool { client != nil }

    /// Spawn the MCP server and probe it with `server/discover`. Returns once the server has
    /// answered. If the server later crashes, `ProcessSupervisor` restarts it per
    /// `restartPolicy` and the client re-probes the fresh process; calls that were in flight at
    /// the moment of the crash fail with `MCPError.reconnecting`.
    public func start(
        executable: URL,
        arguments: [String],
        environment: [String: String] = [:],
        source: String = "mcp",
        currentDirectoryURL: URL? = nil,
        restartPolicy: ProcessSupervisor.RestartPolicy = .onCrash(maxAttempts: 3, baseBackoff: 1.0),
        readyTimeout: TimeInterval = 10,
        clientName: String = "Anglesite",
        clientVersion: String = "0.1.0"
    ) async throws {
        let t = StdioTransport(
            supervisor: supervisor,
            logCenter: logCenter,
            source: source,
            executable: executable,
            arguments: arguments,
            environment: environment,
            currentDirectoryURL: currentDirectoryURL,
            restartPolicy: restartPolicy,
            onReconnect: { [weak self] in await self?.handleRespawn() }
        )
        try await startWithSDKTransport(t, readyTimeout: readyTimeout, clientName: clientName, clientVersion: clientVersion)
    }

    /// Connect to an MCP server over Streamable HTTP at `httpEndpoint` (the full `…/mcp` URL) and
    /// probe it with `server/discover`. Mirrors `start(...)` but for the HTTP transport.
    public func connect(
        httpEndpoint: URL,
        bearerToken: SessionToken? = nil,
        urlSession: URLSession = .shared,
        readyTimeout: TimeInterval = 10,
        clientName: String = "Anglesite",
        clientVersion: String = "0.1.0"
    ) async throws {
        let t = HTTPTransport(endpoint: httpEndpoint, bearerToken: bearerToken, urlSession: urlSession)
        try await startWithTransport(t, readyTimeout: readyTimeout, clientName: clientName, clientVersion: clientVersion)
    }

    /// Start path for an app ``MCPTransport`` (``HTTPTransport`` and the tests' fakes): the
    /// transport is carried to the SDK by `MCPTransportBridge`.
    func startWithTransport(
        _ t: any MCPTransport,
        readyTimeout: TimeInterval,
        clientName: String,
        clientVersion: String
    ) async throws {
        try await startWithSDKTransport(
            MCPTransportBridge(t), readyTimeout: readyTimeout, clientName: clientName, clientVersion: clientVersion)
    }

    /// Shared start path: connect the SDK client, which sends one `server/discover` and fails
    /// unless the server answers it within `readyTimeout`. A JSON-RPC error answer makes the SDK
    /// fall back to the `initialize` handshake.
    func startWithSDKTransport(
        _ t: any MCP.Transport,
        readyTimeout: TimeInterval,
        clientName: String,
        clientVersion: String
    ) async throws {
        if client != nil { throw MCPError.alreadyRunning }
        var configuration = MCP.Client.Configuration()
        configuration.protocolMode = .automatic
        configuration.discoveryTimeout = Self.duration(readyTimeout)
        // An input-required result is a flow this client doesn't drive; it surfaces as
        // `invalidResponse` from `callTool` (see `requireComplete`).
        configuration.multiRoundTrip = .disabled
        configuration.connectTimeout = Self.duration(readyTimeout)
        let c = MCP.Client(name: clientName, version: clientVersion, configuration: configuration)
        client = c
        self.readyTimeout = readyTimeout
        let epoch = connectionEpoch
        do {
            _ = try await c.connect(transport: t)
            guard connectionEpoch == epoch else { throw MCPError.notInitialized }
            started = true
        } catch {
            let mapped = await translate(error)
            if connectionEpoch == epoch { await teardown() }
            throw mapped
        }
    }

    /// Fired by `ProcessSupervisor` after it restarts the crashed server. Requests in flight
    /// can never be answered: cancel them (they fail with ``MCPError/reconnecting``), then
    /// re-probe the fresh process. The SDK connection stays up across the restart, because
    /// ``StdioTransport`` keeps one stream for every process it runs. The probe is `ping`
    /// (`server/discover` on a stateless connection); a JSON-RPC error answer still proves a live
    /// server. The fresh process gets no new `initialize`: the sidecar serves every method
    /// without one.
    private func handleRespawn() async {
        guard let client else { return }
        respawnEpoch += 1
        started = false
        let cancels = inFlight.values
        inFlight.removeAll()
        for cancel in cancels { cancel() }
        let epoch = respawnEpoch
        let connection = connectionEpoch
        do {
            do {
                try await MCP.Client.withTimeout(Self.duration(readyTimeout)) { try await client.ping() }
            } catch let error as MCP.MCPError where Self.isServerAnswer(error) {
                // A live server rejecting the probe is still a live server.
            }
            if respawnEpoch == epoch, connectionEpoch == connection { started = true }
        } catch {
            // Re-probe failed; stays stopped. The next call throws `.notInitialized`.
        }
    }

    /// Whether `error` is a JSON-RPC error the server sent, rather than a transport failure.
    static func isServerAnswer(_ error: MCP.MCPError) -> Bool {
        switch error {
        case .parseError, .invalidRequest, .methodNotFound, .invalidParams, .internalError, .serverError:
            return true
        default:
            return false
        }
    }

    /// The most `tools/list` pages ``listTools()`` follows before it gives up.
    static let maxToolPages = 50

    /// `tools/list` with each tool kept as a raw value. The SDK's ``MCP/ListTools`` decodes every
    /// entry as ``MCP/Tool``, which needs `name` and `inputSchema`, so one malformed entry would
    /// fail the whole catalog (and with it the `apply_edit` op gate). Decoding the entries one by
    /// one keeps the old client's behavior: a bad entry is dropped, the rest are kept.
    enum LenientListTools: MCP.Method {
        static let name = ListTools.name
        typealias Parameters = ListTools.Parameters

        struct Result: Codable, Hashable, Sendable {
            var tools: [MCP.Value]
            var nextCursor: String?
        }
    }

    /// One `tools/list` entry as a ``ToolDescriptor``, or `nil` when it has no string `name`.
    /// `description` must be a string to be kept; `inputSchema` may be absent.
    static func toolDescriptor(_ entry: MCP.Value) -> ToolDescriptor? {
        guard case .object(let fields) = entry, case .string(let name)? = fields["name"] else { return nil }
        let description: String? = {
            if case .string(let text)? = fields["description"] { return text }
            return nil
        }()
        return ToolDescriptor(name: name, description: description, inputSchema: fields["inputSchema"].map { JSONValue($0) })
    }

    /// Fetches the server's tool catalog, following `nextCursor` pages. An entry without a string
    /// `name` is dropped rather than failing the catalog. A cursor that repeats, or more than
    /// `maxToolPages` pages, throws ``MCPError/invalidResponse(_:)`` rather than paging until
    /// the timeout.
    public func listTools() async throws -> [ToolDescriptor] {
        try await perform(timeout: NetworkTimeouts.mcpToolsListRequest) { client in
            var tools: [ToolDescriptor] = []
            var cursor: String?
            var seenCursors: Set<String> = []
            var pages = 0
            repeat {
                pages += 1
                guard pages <= Self.maxToolPages else {
                    throw MCPError.invalidResponse("tools/list pagination did not terminate")
                }
                let page = try await client.perform(LenientListTools.request(.init(cursor: cursor)))
                tools += page.tools.compactMap(Self.toolDescriptor)
                cursor = page.nextCursor
                if let next = cursor, !seenCursors.insert(next).inserted {
                    throw MCPError.invalidResponse("tools/list pagination did not terminate")
                }
            } while cursor != nil
            return tools
        }
    }

    /// Lazily fetches and caches the connected sidecar's advertised `apply_edit` op set, read
    /// straight out of `tools/list`'s standard JSON-Schema `inputSchema` — no bespoke capability
    /// protocol needed, since the MCP tool catalog already carries this (zod's `editOps` enum,
    /// converted to `{"properties": {"op": {"enum": [...]}}}` server-side). Returns `nil` — meaning
    /// "unknown, don't gate on this" — when the server has no `apply_edit` tool, its schema
    /// doesn't shape up as expected (e.g. a very old sidecar predating this check), or the fetch
    /// itself fails; callers must treat `nil` as "fail open," not "no ops supported."
    private func cachedApplyEditOps() async -> Set<String>? {
        if let applyEditOpsCache { return applyEditOpsCache }
        guard let tools = try? await listTools(),
              let tool = tools.first(where: { $0.name == "apply_edit" }),
              case .object(let schema)? = tool.inputSchema,
              case .object(let properties)? = schema["properties"],
              case .object(let opSchema)? = properties["op"],
              case .array(let values)? = opSchema["enum"]
        else { return nil }
        let ops = Set(values.compactMap { value -> String? in
            if case .string(let s) = value { return s }
            return nil
        })
        applyEditOpsCache = ops
        return ops
    }

    /// Invokes a server tool and normalizes its result. Tool-level failure comes back as
    /// ``ToolCallResult/isError``, not a throw — only client/transport-layer problems throw,
    /// including ``MCPError/timeout`` after `NetworkTimeouts.mcpToolCallRequest` (deliberately
    /// longer than the other calls' deadlines; tool work is open-ended). Cancellation is checked
    /// before sending so an already-cancelled task never reaches the wire; a cancel while
    /// awaiting surfaces as `CancellationError`.
    public func callTool(name: String, arguments: JSONValue = .object([:])) async throws -> ToolCallResult {
        guard started else { throw MCPError.notInitialized }
        // MCP `tools/call` arguments are a JSON object. Refuse anything else here rather than
        // send the call with no arguments, which would run the tool with its defaults.
        guard case .object(let fields) = arguments else {
            throw MCPError.invalidResponse("tools/call arguments must be a JSON object")
        }
        try Task.checkCancellation()   // pre-call guard: never send for an already-cancelled task
        if name == "apply_edit", case .string(let op)? = fields["op"] {
            if let supportedOps = await cachedApplyEditOps(), !supportedOps.contains(op) {
                throw MCPError.unsupportedOp(op: op)
            }
        }
        let sdkArguments = fields.mapValues(\.mcpValue)
        let result = try await perform(timeout: toolCallTimeout) { client in
            try await client.startToolCall(name: name, arguments: sdkArguments).value
        }
        // 2026-07-28 results carry a `resultType` discriminator (absent reads as "complete").
        // Anything else — "input_required" (the MRTR elicitation interim) or "task" — is a flow
        // this client doesn't drive.
        guard result.resultType == .complete else {
            throw MCPError.invalidResponse("unsupported resultType '\(result.resultType.rawValue)'")
        }
        return ToolCallResult(content: result.content.map(Self.content), isError: result.isError)
    }

    /// Disconnects and fails every still-pending call with ``MCPError/notInitialized`` so no
    /// caller is left hanging. Safe to call when not running.
    public func stop() async {
        await teardown()
    }

    // MARK: Internals

    /// Runs one request against the current SDK client under the app's per-call deadline, and
    /// turns the SDK's failures into ``MCPError`` cases. The request runs in its own task so a
    /// respawn or `stop()` can end it; the caller's own cancellation reaches it too.
    private func perform<Output: Sendable>(
        timeout: TimeInterval,
        _ operation: @escaping @Sendable (MCP.Client) async throws -> Output
    ) async throws -> Output {
        guard started, let client else { throw MCPError.notInitialized }
        let respawn = respawnEpoch
        let connection = connectionEpoch
        let id = UUID()
        let task = Task {
            try await MCP.Client.withTimeout(Self.duration(timeout)) { try await operation(client) }
        }
        inFlight[id] = { task.cancel() }
        defer { inFlight[id] = nil }
        do {
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if connectionEpoch != connection { throw MCPError.notInitialized }
            if respawnEpoch != respawn { throw MCPError.reconnecting }
            throw await translate(error)
        }
    }

    /// Maps an error from the SDK (or a transport under it) onto the app's vocabulary. A
    /// JSON-RPC error from the server becomes ``MCPError/rpcError(code:message:)`` with the
    /// server's own message, as far as the SDK keeps it.
    private func translate(_ error: Error) async -> Error {
        switch error {
        case is MCPError, is CancellationError:
            return error
        case is MCP.RequestTimeoutError:
            return MCPError.timeout
        case is StdioTransport.WriteError:
            // The stdin pipe is gone: the process exited and hasn't been restarted (yet).
            return MCPError.notInitialized
        case HTTPTransport.HTTPError.staleSidecarProtocol(let detail):
            await logCenter.append(
                source: "mcp",
                stream: .stderr,
                text: """
                MCP sidecar rejected a request with a pre-2026-07-28 (sessionful) error: \
                "\(detail)". The container's vendored MCP sidecar likely predates v1.9.0 (#1277) \
                — update the sidecar checkout and re-run scripts/vendor-container-image.sh (or \
                build-podman-image.sh).
                """
            )
            return MCPError.staleSidecarProtocol(detail: detail)
        case let error as MCP.ResultDecodingError:
            return MCPError.invalidResponse(error.description)
        case is DecodingError:
            return MCPError.invalidResponse(String(describing: error))
        case let error as MCP.MCPError:
            switch error {
            case .transportError(let inner):
                return await translate(inner)
            case .notConnected, .connectionClosed:
                return MCPError.notInitialized
            case .alreadyConnected:
                return MCPError.alreadyRunning
            case .requestFinished:
                return MCPError.invalidResponse("the request finished without a result")
            case .parseError(let detail):
                return MCPError.rpcError(code: error.code.rawValue, message: detail ?? "Parse error: Invalid JSON")
            case .invalidRequest(let detail):
                return MCPError.rpcError(code: error.code.rawValue, message: detail ?? "Invalid Request")
            case .methodNotFound(let detail):
                return MCPError.rpcError(code: error.code.rawValue, message: detail ?? "Method not found")
            case .invalidParams(let detail):
                return MCPError.rpcError(code: error.code.rawValue, message: detail ?? "Invalid params")
            case .internalError(let detail):
                return MCPError.rpcError(code: error.code.rawValue, message: detail ?? "Internal error")
            case .serverError(let code, let message, _):
                return MCPError.rpcError(code: code.rawValue, message: message)
            case .resourceNotFound(_, let message?):
                return MCPError.rpcError(code: error.code.rawValue, message: message)
            default:
                return MCPError.rpcError(
                    code: error.code.rawValue, message: error.errorDescription ?? String(describing: error))
            }
        default:
            return error
        }
    }

    /// The app reads only text; other content kinds keep their wire `type` with no text.
    private static func content(_ block: MCP.Tool.Content) -> ToolCallResult.Content {
        switch block {
        case .text(let text, _, _): return .init(type: "text", text: text)
        case .image: return .init(type: "image", text: nil)
        case .audio: return .init(type: "audio", text: nil)
        case .resource: return .init(type: "resource", text: nil)
        case .resourceLink: return .init(type: "resource_link", text: nil)
        case .unknown(let type, _): return .init(type: type, text: nil)
        }
    }

    private static func duration(_ seconds: TimeInterval) -> Duration {
        .milliseconds(Int64((max(seconds, 0) * 1000).rounded()))
    }

    private func teardown() async {
        connectionEpoch += 1
        started = false
        applyEditOpsCache = nil
        let cancels = inFlight.values
        inFlight.removeAll()
        for cancel in cancels { cancel() }
        let c = client
        client = nil
        await c?.disconnect()
    }
}
