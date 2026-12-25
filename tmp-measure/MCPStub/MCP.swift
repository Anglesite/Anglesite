import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Logging
// Local stand-in, only so AnglesiteCore type-checks here without the SDK. Every call traps.
public enum Value: Codable, Hashable, Sendable {
    case null, bool(Bool), int(Int), double(Double), string(String), array([Value]), object([String: Value])
}
public struct TransportSendOptions: Sendable {}
public protocol Transport: Actor {
    nonisolated var logger: Logger { get }
    func connect() async throws
    func disconnect() async
    func send(_ data: Data, options: TransportSendOptions) async throws
    func receive() async -> AsyncThrowingStream<Data, Error>
}
public struct Code: RawRepresentable, Sendable { public var rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue } }
public enum MCPError: Error, Sendable {
    case parseError(String?), invalidRequest(String?), methodNotFound(String?), invalidParams(String?), internalError(String?)
    case serverError(code: Code, message: String, data: Value?), resourceNotFound(String?, String?)
    case connectionClosed, transportError(Error), notConnected, alreadyConnected, requestFinished
    public var code: Code { .init(rawValue: 0) }
    public var errorDescription: String? { nil }
}
public struct RequestTimeoutError: Error {}
public struct ResultDecodingError: Error { public var description: String }
public enum Version { public static var stateless: [String] { [] } }
public protocol Method { associatedtype Parameters: Sendable; associatedtype Result: Codable & Sendable; static var name: String { get } }
public struct Request<M: Method>: Sendable {}
extension Method { public static func request(_ p: Parameters) -> Request<Self> { fatalError() } }
public struct Tool: Sendable {
    public var name: String; public var description: String?
    public enum Content: Sendable {
        case text(String, Int?, Int?), image(Data, String, Int?, Int?), audio(Data, String, Int?, Int?), resource, resourceLink, unknown(String, Int?)
    }
}
public enum ListTools: Method {
    public static let name = "tools/list"
    public struct Parameters: Sendable { public init(cursor: String? = nil) {} }
    public struct Result: Codable, Sendable {}
}
public struct ResultType: RawRepresentable, Equatable, Sendable { public var rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }; public static let complete = ResultType(rawValue: "complete") }
public struct CallResult: Sendable { public var resultType: ResultType; public var content: [Tool.Content]; public var isError: Bool }
public struct ToolPage: Sendable { public var tools: [Tool]; public var nextCursor: String? }
public struct Info: Sendable { public var name: String; public var version: String }
public struct Connection: Sendable { public var serverInfo: Info?; public var protocolVersion: String }
public actor Client {
    public struct Configuration: Sendable {
        public static let `default` = Configuration()
        public enum Mode: Sendable { case automatic, handshake }
        public enum Trip: Sendable { case disabled }
        public var protocolMode = Mode.automatic, discoveryTimeout = Duration.zero, connectTimeout = Duration.zero, multiRoundTrip = Trip.disabled
        public init() {}
    }
    public init(name: String, version: String, configuration: Configuration) {}
    public func connect(transport: any Transport) async throws -> Connection { fatalError() }
    public func ping() async throws {}
    public func disconnect() async {}
    public func perform<M: Method>(_ r: Request<M>) async throws -> M.Result { fatalError() }
    public func listTools(cursor: String?) async throws -> ToolPage { fatalError() }
    public func callTool(name: String, arguments: [String: Value]) async throws -> CallResult { fatalError() }
    public func startToolCall(name: String, arguments: [String: Value]) throws -> Task<CallResult, Error> { fatalError() }
    public static func withTimeout<T: Sendable>(_ d: Duration, operation: @escaping @Sendable () async throws -> T) async throws -> T { fatalError() }
}
public actor HTTPClientTransport: Transport {
    public nonisolated let logger = Logger(label: "")
    public init(endpoint: URL, configuration: URLSessionConfiguration, opensStandaloneStream: Bool) {}
    public func connect() async throws {}
    public func disconnect() async {}
    public func send(_ data: Data, options: TransportSendOptions) async throws {}
    public func receive() async -> AsyncThrowingStream<Data, Error> { fatalError() }
}
