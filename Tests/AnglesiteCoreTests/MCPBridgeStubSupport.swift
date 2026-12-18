import Foundation

/// Shared request handling for the Safari MCP bridge suites' `URLProtocol` stubs
/// (`SafariMCPBridgeClientTests`, `SafariMCPBridgeDetectorTests`, `SafariVerificationPassTests`).
/// Each suite keeps its own stub type, so their static queues never race when Swift Testing runs
/// suites concurrently; this only holds the logic they share.
///
/// The bridge client runs on the official Swift MCP SDK (#2548), which picks its own JSON-RPC ids
/// (UUID strings) and sends a session `DELETE` when it disconnects. So a queued reply's `"id"` is
/// a placeholder that ``reply(to:message:queue:)`` replaces with the id of the request it answers, and
/// only requests that carry an id take from the queue: a notification (such as
/// `notifications/initialized`) gets `202 Accepted` and the `DELETE` gets `204`. A test queues one
/// reply per request it makes.
enum MCPBridgeStub {
    struct Response: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    /// A `200` JSON reply. `object`'s `"id"` is a placeholder; the stub fills in the real one.
    static func json(_ object: [String: Any], sessionID: String? = nil) -> Response {
        var headers = ["Content-Type": "application/json"]
        if let sessionID { headers["Mcp-Session-Id"] = sessionID }
        return Response(status: 200, headers: headers, body: try! JSONSerialization.data(withJSONObject: object))
    }

    /// A complete `initialize` result, as a real bridge (`mcp-proxy` around `safaridriver --mcp`)
    /// sends it. The SDK requires `capabilities` and both `serverInfo` fields.
    static func initialize(
        protocolVersion: String = "2024-11-05",
        serverName: String = "Safari",
        sessionID: String = "sess-1"
    ) -> Response {
        json([
            "jsonrpc": "2.0", "id": 0,
            "result": [
                "protocolVersion": protocolVersion,
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": serverName, "version": "1.0.0"],
            ],
        ], sessionID: sessionID)
    }

    /// A `tools/list` result advertising `names`, each with the empty object schema the SDK
    /// requires.
    static func toolsList(_ names: [String]) -> Response {
        json(["jsonrpc": "2.0", "id": 0, "result": ["tools": names.map { ["name": $0, "inputSchema": ["type": "object"]] }]])
    }

    /// The decoded JSON-RPC message `request` carries, or nil (a `DELETE`, an empty body). Read
    /// it once per request: it drains the body stream.
    static func message(of request: URLRequest) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: body(of: request))) as? [String: Any]
    }

    /// The reply to `request`, whose decoded body is `message`: `204` for a `DELETE`, `202` for a
    /// notification, otherwise the next queued reply (or `500` when the queue is empty) with its
    /// `"id"` set to the request's.
    static func reply(to request: URLRequest, message: [String: Any]?, queue: inout [Response]) -> Response {
        if request.httpMethod == "DELETE" { return Response(status: 204, headers: [:], body: Data()) }
        guard let id = message?["id"] else {
            return Response(status: message == nil ? 500 : 202, headers: [:], body: Data())
        }
        guard !queue.isEmpty else { return Response(status: 500, headers: [:], body: Data()) }
        let queued = queue.removeFirst()
        guard !queued.body.isEmpty,
              var object = (try? JSONSerialization.jsonObject(with: queued.body)) as? [String: Any]
        else { return queued }
        object["id"] = id
        let body = (try? JSONSerialization.data(withJSONObject: object)) ?? queued.body
        return Response(status: queued.status, headers: queued.headers, body: body)
    }

    /// Answers `request` on `protocolInstance` with `response`.
    static func send(_ response: Response, for request: URLRequest, on protocolInstance: URLProtocol) {
        let http = HTTPURLResponse(url: request.url!, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: response.headers)!
        protocolInstance.client?.urlProtocol(protocolInstance, didReceive: http, cacheStoragePolicy: .notAllowed)
        if !response.body.isEmpty { protocolInstance.client?.urlProtocol(protocolInstance, didLoad: response.body) }
        protocolInstance.client?.urlProtocolDidFinishLoading(protocolInstance)
    }

    /// URL loading moves a request's body into `httpBodyStream` before a protocol sees it.
    private static func body(of request: URLRequest) -> Data {
        guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
