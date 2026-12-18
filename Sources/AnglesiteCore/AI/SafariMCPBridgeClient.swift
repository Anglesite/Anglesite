import Foundation
// URLSession lives in FoundationNetworking on non-Darwin platforms (swift-corelibs-foundation);
// this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import MCP

/// A client for a standard (sessionful) MCP Streamable HTTP server, such as `mcp-proxy`-wrapped
/// `safaridriver --mcp`, built on the official Swift MCP SDK's `Client` and
/// `HTTPClientTransport` (#2548). The SDK runs the real `initialize` → `Mcp-Session-Id` →
/// `notifications/initialized` flow and negotiates the protocol version: it offers the newest
/// handshake revision it knows and accepts any older one the server answers with, where this
/// client used to ask only for `2024-11-05`. See
/// docs/superpowers/specs/2026-09-04-safari-mcp-transport-spike.md for why a sessionful server
/// needs this flow at all.
///
/// Deliberately separate from `MCPClient`: that client speaks the container sidecar's stateless
/// 2026-07-28 dialect, with `server/discover` as its readiness probe, which a sessionful server
/// does not recognize. This client pins the SDK to its `initialize` handshake, so it never sends
/// `server/discover` to the bridge.
///
/// The public surface (``ServerInfo``, ``ToolDescriptor``, ``ToolCallResult``, ``ClientError``,
/// and the per-call `timeout` parameters) is unchanged from the hand-built client it replaces,
/// so `SafariMCPBridgeDetector` and `SafariVerificationPass` did not change.
public actor SafariMCPBridgeClient {
    /// One tool advertised by the connected server's `tools/list` response.
    public struct ToolDescriptor: Sendable, Equatable {
        public let name: String
        public let description: String?
    }

    /// The server's `initialize` response — enough to show "Connected to Safari" in Settings.
    public struct ServerInfo: Sendable, Equatable {
        public let name: String
        public let version: String?
        public let protocolVersion: String
    }

    /// The result of a `tools/call`. Unlike `MCPClient.ToolCallResult`, a tool-level failure
    /// (`isError: true`) never reaches this type — ``callTool(name:arguments:timeout:)`` throws
    /// ``ClientError/toolError(message:)`` instead, since every caller in this client
    /// (`SafariVerificationPass`) wants tool failures raised, not branched on.
    public struct ToolCallResult: Sendable, Equatable {
        /// The content items, in server order.
        public let content: [Content]

        /// Memberwise init — public so tests can fabricate results without a live server.
        public init(content: [Content]) {
            self.content = content
        }

        /// One content item. `text` and `data`/`mimeType` are mutually exclusive in practice
        /// (MCP's `text` vs `image`/`audio` content block kinds). Richer kinds this client
        /// doesn't unpack keep their `type` with every payload field nil.
        public struct Content: Sendable, Equatable {
            /// The MCP content type (e.g. `"text"`, `"image"`).
            public let type: String
            /// The text payload for `text` content; nil for other kinds.
            public let text: String?
            /// The base64-encoded payload for `image` and `audio` content; nil for other kinds.
            public let data: String?
            /// The `image` or `audio` content's declared MIME type; nil for other kinds.
            public let mimeType: String?

            /// Memberwise init — public so tests can fabricate content items.
            public init(type: String, text: String?, data: String?, mimeType: String?) {
                self.type = type
                self.text = text
                self.data = data
                self.mimeType = mimeType
            }
        }
    }

    /// Failures this client reports. A JSON-RPC error becomes ``rpcError(code:message:)``. That is usually an
    /// error response the server sent, but the SDK can also raise a JSON-RPC-coded error itself
    /// (for example, `internalError` when the server picks a protocol version the SDK doesn't
    /// speak), and the SDK doesn't mark which is which. A result the SDK can't decode becomes
    /// ``invalidResponse(_:)``. A transport failure (connection refused, an HTTP error status) passes
    /// through as the SDK's `MCPError` unchanged.
    public enum ClientError: Error, Sendable, Equatable {
        case invalidResponse(String)
        case rpcError(code: Int, message: String)
        case timeout
        /// The tool ran but its result reported `isError: true` — MCP's tool-level failure
        /// signal, distinct from a JSON-RPC error. `message` is the first text content block,
        /// or a generic fallback when the result carried none.
        case toolError(message: String)
    }

    private let endpoint: URL
    private let sessionConfiguration: URLSessionConfiguration
    private let logCenter: LogCenter
    private var client: MCP.Client?

    /// Creates a client for one sessionful `/mcp` endpoint. The SDK's transport makes its own
    /// `URLSession`, so only `urlSession`'s configuration is used — which is how tests inject a
    /// `URLProtocol` stub (`configuration.protocolClasses`). `logCenter` is injectable so tests
    /// can assert on logged diagnostics without touching the shared singleton the Debug pane
    /// reads from.
    public init(endpoint: URL, urlSession: URLSession = .shared, logCenter: LogCenter = .shared) {
        self.endpoint = endpoint
        self.sessionConfiguration = urlSession.configuration
        self.logCenter = logCenter
    }

    /// Connects: the SDK sends `initialize`, checks the server's protocol version, and sends
    /// `notifications/initialized`. Logs the outcome to `LogCenter` (source `"safari-mcp"`) either
    /// way, so the Debug pane shows every probe without new UI plumbing. Returns the negotiated
    /// ``ServerInfo``.
    ///
    /// Each instance supports exactly one `connect()` attempt — a failed connect closes the
    /// client internally; create a fresh instance to retry.
    public func connect(
        clientName: String = "Anglesite",
        clientVersion: String = "0.1.0",
        timeout: TimeInterval = NetworkTimeouts.safariMCPBridgeProbe
    ) async throws -> ServerInfo {
        var configuration = MCP.Client.Configuration.default
        // A sessionful bridge speaks only the `initialize` handshake; `.automatic` would first try
        // `server/discover` and spend a round trip (or the discovery timeout) falling back.
        configuration.protocolMode = .handshake
        let client = MCP.Client(name: clientName, version: clientVersion, configuration: configuration)
        // No standalone SSE GET stream: this client only sends requests and reads their replies.
        // The bridge has nothing to push, and an idle GET would hold a connection open for the
        // life of the client.
        let transport = HTTPClientTransport(
            endpoint: endpoint,
            configuration: sessionConfiguration,
            opensStandaloneStream: false
        )
        do {
            let connection = try await Self.withTimeout(timeout) {
                try await client.connect(transport: transport)
            }
            // Publish the client only once the handshake is done, so a request that arrives
            // during it (the actor is re-entrant across the await) can't use a half-set-up client.
            self.client = client
            let version = connection.serverInfo.map { Self.sanitize($0.version) }
            let info = ServerInfo(
                name: connection.serverInfo.map { Self.sanitize($0.name) } ?? "MCP server",
                version: version?.isEmpty == false ? version : nil,
                protocolVersion: connection.protocolVersion
            )
            await logCenter.append(
                source: "safari-mcp", stream: .stdout,
                text: "Connected to \(info.name)\(info.version.map { " \($0)" } ?? "") at \(endpoint.absoluteString) (MCP \(info.protocolVersion))"
            )
            return info
        } catch {
            await logCenter.append(
                source: "safari-mcp", stream: .stderr,
                text: "Failed to connect to Safari MCP bridge at \(endpoint.absoluteString): \(error)"
            )
            self.client = nil
            await client.disconnect()
            throw error
        }
    }

    /// The most `tools/list` pages ``listTools(timeout:)`` follows before it gives up.
    static let maxToolPages = 50

    /// Fetches the server's tool catalog, following `nextCursor` until the last page. Requires a
    /// prior successful ``connect(clientName:clientVersion:timeout:)``. `timeout` covers every
    /// page together and is injectable like `connect`'s, so tests can outlast CI scheduling
    /// contention. The bridge is unauthenticated and user-configured, so a cursor that repeats,
    /// or more than `maxToolPages` pages, ends with ``ClientError/invalidResponse(_:)`` rather
    /// than paging until the timeout.
    public func listTools(timeout: TimeInterval = NetworkTimeouts.mcpToolsListRequest) async throws -> [ToolDescriptor] {
        let client = try connectedClient()
        return try await Self.withTimeout(timeout) {
            var tools: [ToolDescriptor] = []
            var cursor: String?
            var seenCursors: Set<String> = []
            var pages = 0
            repeat {
                pages += 1
                guard pages <= Self.maxToolPages else {
                    throw ClientError.invalidResponse("tools/list pagination did not terminate")
                }
                let page = try await client.listTools(cursor: cursor)
                tools += page.tools.map { ToolDescriptor(name: $0.name, description: $0.description) }
                cursor = page.nextCursor
                if let next = cursor, !seenCursors.insert(next).inserted {
                    throw ClientError.invalidResponse("tools/list pagination did not terminate")
                }
            } while cursor != nil
            return tools
        }
    }

    /// Invokes a server tool and decodes its result content blocks. Requires a prior successful
    /// ``connect(clientName:clientVersion:timeout:)``; the SDK's transport replays the session's
    /// `Mcp-Session-Id`. A result with `isError: true` is thrown as
    /// ``ClientError/toolError(message:)`` rather than returned.
    public func callTool(
        name: String,
        arguments: JSONValue = .object([:]),
        timeout: TimeInterval = NetworkTimeouts.mcpToolCallRequest
    ) async throws -> ToolCallResult {
        guard case .object(let fields) = arguments else {
            throw ClientError.invalidResponse("tools/call arguments must be a JSON object")
        }
        let client = try connectedClient()
        let sdkArguments = fields.mapValues(Self.sdkValue)
        let result = try await Self.withTimeout(timeout) {
            try await client.callTool(name: name, arguments: sdkArguments)
        }
        let contents = result.content.map(Self.content)
        if result.isError {
            let message = contents.first(where: { $0.type == "text" })?.text ?? "tool call failed"
            throw ClientError.toolError(message: message)
        }
        return ToolCallResult(content: contents)
    }

    /// Disconnects the SDK client, which fails every still-pending request. Safe to call more
    /// than once.
    public func close() async {
        guard let client else { return }
        self.client = nil
        await client.disconnect()
    }

    private func connectedClient() throws -> MCP.Client {
        guard let client else { throw MCPError.notConnected }
        return client
    }

    /// Runs `operation` under the SDK's structured timeout and maps the SDK's errors onto
    /// ``ClientError``: its timeout becomes ``ClientError/timeout``, a result it can't decode
    /// becomes ``ClientError/invalidResponse(_:)``, and a JSON-RPC-coded error becomes
    /// ``ClientError/rpcError(code:message:)`` (see ``ClientError`` for why that is not always
    /// one the server sent).
    private static func withTimeout<T: Sendable>(
        _ timeout: TimeInterval,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        do {
            return try await MCP.Client.withTimeout(.milliseconds(Int64(max(timeout, 0) * 1000)), operation: operation)
        } catch is RequestTimeoutError {
            throw ClientError.timeout
        } catch let error as ResultDecodingError {
            throw ClientError.invalidResponse(error.description)
        } catch let error as MCPError {
            throw rpcError(from: error) ?? error
        }
    }

    /// The ``ClientError/rpcError(code:message:)`` for an `MCPError` that carries a JSON-RPC
    /// error code, or nil for the SDK's connection and transport failures, which pass through.
    private static func rpcError(from error: MCPError) -> ClientError? {
        switch error {
        case .connectionClosed, .transportError, .notConnected, .alreadyConnected, .requestFinished:
            return nil
        case .serverError(let code, let message, _):
            return .rpcError(code: code.rawValue, message: message)
        default:
            return .rpcError(code: error.code.rawValue, message: error.errorDescription ?? "\(error)")
        }
    }

    private static func sdkValue(_ value: JSONValue) -> MCP.Value {
        switch value {
        case .null: return .null
        case .bool(let b): return .bool(b)
        case .int(let i): return .int(i)
        case .double(let d): return .double(d)
        case .string(let s): return .string(s)
        case .array(let a): return .array(a.map(sdkValue))
        case .object(let o): return .object(o.mapValues(sdkValue))
        }
    }

    private static func content(_ block: MCP.Tool.Content) -> ToolCallResult.Content {
        switch block {
        case .text(let text, _, _):
            return .init(type: "text", text: text, data: nil, mimeType: nil)
        case .image(let data, let mimeType, _, _):
            return .init(type: "image", text: nil, data: data.base64EncodedString(), mimeType: mimeType)
        case .audio(let data, let mimeType, _, _):
            return .init(type: "audio", text: nil, data: data.base64EncodedString(), mimeType: mimeType)
        case .resource:
            return .init(type: "resource", text: nil, data: nil, mimeType: nil)
        case .resourceLink:
            return .init(type: "resource_link", text: nil, data: nil, mimeType: nil)
        case .unknown(let type, _):
            return .init(type: type, text: nil, data: nil, mimeType: nil)
        }
    }

    /// Strips control characters and caps the length of a field the (unauthenticated,
    /// user-configured) remote bridge self-reports in its `initialize` response — `serverInfo`'s
    /// `name`/`version` flow straight into a `LogCenter` line and the Settings UI's "Connected to
    /// …" label, so a hostile or malformed bridge shouldn't be able to inject newlines/control
    /// characters or blow out either surface's layout with an unbounded string.
    private static func sanitize(_ value: String) -> String {
        let stripped = value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        return String(String.UnicodeScalarView(stripped)).prefix(100).description
    }
}
